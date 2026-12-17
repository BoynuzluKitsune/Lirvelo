import 'package:lirvelo/core/online_consent.dart';
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/components/online_consent_dialog.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';

import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/src/rust/api/lyrics.dart' as rust_lyrics;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/lirvelo_logo_mark.dart';
import 'package:lirvelo/ui/library/metadata_editor_dialog.dart';
import 'package:lirvelo/ui/now_playing/lyrics_search_sheet.dart';

final RegExp _kInlineWordTimestampRe = RegExp(
  r'<\d{1,3}:\d{2}(?:[.,]\d{1,3})?>',
);
final RegExp _kMultiWhitespaceRe = RegExp(r'\s{2,}');
final RegExp _kNonLatinScriptRe = RegExp(
  r'[\u0370-\u03FF\u1F00-\u1FFF\u0400-\u052F\u1100-\u11FF\u3040-\u30FF\u3130-\u318F\u31F0-\u31FF\u3400-\u4DBF\u4E00-\u9FFF\uAC00-\uD7AF]',
);

@visibleForTesting
int stripEnhancedLrcTagsCallsForTest = 0;

/// Returns true when [text] contains non-Latin script characters eligible for
/// transliteration/Romaji display (Greek, Cyrillic, Japanese, Korean, or CJK).
bool hasNonLatinScript(String text) => _kNonLatinScriptRe.hasMatch(text);

/// Strips enhanced-LRC inline word timestamps (`<mm:ss.xx>`) cleanly so raw
/// angle-bracket timestamps never leak into rendered karaoke lines.
String stripEnhancedLrcTags(String text) {
  stripEnhancedLrcTagsCallsForTest++;
  if (!text.contains('<')) return text;
  return text
      .replaceAll(_kInlineWordTimestampRe, ' ')
      .replaceAll(_kMultiWhitespaceRe, ' ')
      .trim();
}

/// Computes the active lyric line index for [positionMs] using binary search.
///
/// Adds [lookaheadMs] (+120ms default) for audio latency compensation.
/// When [lines] is non-empty and playback hasn't reached the first timestamp
/// yet (e.g. during an intro at 0:00), returns `0` so the opening line is
/// immediately highlighted and kept centered without requiring user input.
int findActiveLyricIndex(
  List<rust_lyrics.LyricLine> lines,
  int positionMs, {
  int lookaheadMs = 120,
}) {
  if (lines.isEmpty) return -1;
  final target = positionMs + lookaheadMs;
  if (target < lines.first.timeMs) return 0;

  int low = 0;
  int high = lines.length - 1;
  int result = 0;
  while (low <= high) {
    final mid = (low + high) >> 1;
    if (lines[mid].timeMs <= target) {
      result = mid;
      low = mid + 1;
    } else {
      high = mid - 1;
    }
  }
  return result;
}

typedef _PreparedLyricLine = ({String text, String? transliterated});

class SyncedLyricsView extends ConsumerStatefulWidget {
  const SyncedLyricsView({super.key, this.desktopExpanded = false});

  final bool desktopExpanded;

  @override
  ConsumerState<SyncedLyricsView> createState() => _SyncedLyricsViewState();
}

class _SyncedLyricsViewState extends ConsumerState<SyncedLyricsView> {
  final ScrollController _scrollController = ScrollController();

  int? _lastTrackId;
  int _lastScrolledIndex = -1;
  bool _userScrolling = false;
  Timer? _userScrollResumeTimer;
  List<GlobalKey> _lineKeys = const [];
  int? _lineKeysTrackId;
  int _lineKeysCount = 0;
  rust_lyrics.LyricsResult? _cachedLyricsRef;
  List<_PreparedLyricLine> _preparedLines = const [];
  bool _cachedHasNonLatin = false;

  @override
  void dispose() {
    _userScrollResumeTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  void _resetForNewTrack(int? trackId) {
    if (_lastTrackId == trackId) return;
    _lastTrackId = trackId;
    _lastScrolledIndex = -1;
    _userScrolling = false;
    _userScrollResumeTimer?.cancel();
    _lineKeys = const [];
    _lineKeysTrackId = trackId;
    _lineKeysCount = 0;
    _cachedLyricsRef = null;
    _preparedLines = const [];
    _cachedHasNonLatin = false;
  }

  void _ensurePreparedLyrics(rust_lyrics.LyricsResult lyrics) {
    if (identical(_cachedLyricsRef, lyrics)) return;
    _cachedLyricsRef = lyrics;
    final prepared = <_PreparedLyricLine>[];
    var hasNonLatin = false;
    for (final line in lyrics.lines) {
      if (!hasNonLatin && hasNonLatinScript(line.text)) {
        hasNonLatin = true;
      }
      prepared.add((
        text: stripEnhancedLrcTags(line.text),
        transliterated: line.transliterated != null
            ? stripEnhancedLrcTags(line.transliterated!)
            : null,
      ));
    }
    _preparedLines = List<_PreparedLyricLine>.unmodifiable(prepared);
    _cachedHasNonLatin = hasNonLatin;
  }

  void _ensureLineKeys(int? trackId, int count) {
    if (_lineKeysTrackId == trackId && _lineKeysCount == count) return;
    _lineKeysTrackId = trackId;
    _lineKeysCount = count;
    _lineKeys = List<GlobalKey>.generate(
      count,
      (index) => GlobalKey(debugLabel: 'lyric_${trackId ?? 0}_$index'),
      growable: false,
    );
  }

  void _onUserScrollStart() {
    _userScrolling = true;
    _userScrollResumeTimer?.cancel();
    _userScrollResumeTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) {
        _userScrolling = false;
      }
    });
  }

  /// Centers the active lyric line via `Scrollable.ensureVisible` using stable
  /// per-line [GlobalKey]s so multi-line wrapped lyrics never drift too high.
  void _scheduleScrollToActive(
    int index,
    int totalLines, {
    bool force = false,
  }) {
    if (index < 0 || totalLines <= 0) return;
    if (!force && (_userScrolling || index == _lastScrolledIndex)) return;

    final animate = _lastScrolledIndex != -1;
    _lastScrolledIndex = index;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      if (!force && _userScrolling) return;
      if (index < 0 || index >= _lineKeys.length) return;

      final ctx = _lineKeys[index].currentContext;
      if (ctx == null || !ctx.mounted) return;

      try {
        final motion = LirveloMotionSpec.of(context);
        unawaited(
          Scrollable.ensureVisible(
            ctx,
            alignment: 0.42,
            alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
            duration: motion.spatialMotionEnabled
                ? (animate ? motion.durationControl : motion.durationFast)
                : Duration.zero,
            curve: LirveloMotionSpec.curveStandard,
          ).catchError((Object _) {}),
        );
      } catch (_) {}
    });
  }

  Future<void> _openManualSearch(
    rust_lib.Track track,
    AppStrings strings, {
    int initialTab = 0,
  }) async {
    if (!mounted) return;
    final applied = await showLyricsSearchSheet(
      context,
      track: track,
      initialTab: initialTab,
    );
    if (applied && mounted) {
      _lastScrolledIndex = -1;
      LirveloToast.show(
        ToastMessage(content: Text(strings.searchLyricsApplied)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final motion = LirveloMotionSpec.of(context);
    final lyricsState = ref.watch(lyricsControllerProvider);
    final lyricsController = ref.read(lyricsControllerProvider.notifier);
    final controller = ref.read(playbackControllerProvider.notifier);
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);

    final currentTrack = ref.watch(
      playbackControllerProvider.select((s) => s.value?.currentTrack),
    );
    final currentTrackId = currentTrack?.id.toInt();

    if (_lastTrackId != currentTrackId) {
      _resetForNewTrack(currentTrackId);
    }

    final lyrics = lyricsState.lyrics;
    if (widget.desktopExpanded) {
      final hasLyricsContent =
          lyrics != null &&
          (lyrics.isInstrumental ||
              lyrics.lines.isNotEmpty ||
              (lyrics.plainText?.isNotEmpty ?? false));
      if (lyricsState.isLoading ||
          !hasLyricsContent ||
          lyrics.isInstrumental) {
        return ValueListenableBuilder<bool>(
          valueListenable: onlineConsent,
          builder: (context, consentGranted, _) => _buildDesktopExpandedEmptyState(
            context: context,
            tokens: tokens,
            strings: strings,
            lyricsState: lyricsState,
            lyricsController: lyricsController,
            currentTrack: currentTrack,
            consentGranted: consentGranted,
          ),
        );
      }
    }

    if (lyricsState.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (lyrics != null && lyrics.isInstrumental) {
      return Center(
        key: const Key('lyrics_instrumental_view'),
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: tokens.accentColor.withValues(alpha: 0.14),
                  border: Border.all(
                    color: tokens.accentColor.withValues(alpha: 0.35),
                  ),
                ),
                child: Icon(
                  Icons.piano_rounded,
                  size: 36,
                  color: tokens.accentColor,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                strings.instrumentalTrackTitle,
                textAlign: TextAlign.center,
                style: tokens.displayStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: tokens.textColor,
                ),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: Text(
                  strings.instrumentalTrackSubtitle,
                  textAlign: TextAlign.center,
                  style: tokens.bodyStyle(
                    fontSize: 13.5,
                    height: 1.5,
                    color: tokens.subtextColor,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              _buildSourcePill(
                label:
                    '${strings.instrumentalBadge} • ${strings.lyricsSourceLabel(lyrics.source)}',
                tokens: tokens,
              ),
              if (currentTrack != null) ...[
                const SizedBox(height: 20),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      key: const Key('lyrics_instrumental_search_btn'),
                      onPressed: () =>
                          unawaited(_openManualSearch(currentTrack, strings)),
                      icon: const Icon(Icons.manage_search_rounded, size: 17),
                      label: Text(strings.searchLyricsAnyway),
                    ),
                    OutlinedButton.icon(
                      key: const Key('lyrics_instrumental_paste_btn'),
                      onPressed: () => unawaited(
                        _openManualSearch(currentTrack, strings, initialTab: 1),
                      ),
                      icon: const Icon(Icons.content_paste_rounded, size: 16),
                      label: Text(strings.pasteLyricsShort),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (lyrics == null ||
        (lyrics.lines.isEmpty && (lyrics.plainText?.isEmpty ?? true))) {
      if (lyricsState.error != null && lyricsState.error!.trim().isNotEmpty) {
        return Center(
          key: const Key('lyrics_error_view'),
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.cloud_off_rounded,
                  size: 38,
                  color: tokens.subtextColor,
                ),
                const SizedBox(height: 12),
                Text(
                  strings.lyricsLoadErrorTitle,
                  textAlign: TextAlign.center,
                  style: tokens.displayStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: tokens.textColor,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  strings.lyricsLoadErrorSubtitle,
                  textAlign: TextAlign.center,
                  style: tokens.bodyStyle(
                    fontSize: 13,
                    color: tokens.subtextColor,
                  ),
                ),
                const SizedBox(height: 14),
                OutlinedButton.icon(
                  key: const Key('lyrics_error_retry_btn'),
                  onPressed: () async {
                    if (await requestOnlineConsent(context, strings) &&
                        context.mounted) {
                      await lyricsController.refreshLyrics();
                    }
                  },
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(strings.retryLyrics),
                ),
              ],
            ),
          ),
        );
      }
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
            LirveloLogoMark(
              size: 48,
              upperColor: tokens.textColor.withValues(alpha: 0.65),
              lowerColor: tokens.accentColor.withValues(alpha: 0.85),
            ),
            const SizedBox(height: 12),
            Text(
              strings.noLyricsSaved,
              style: TextStyle(color: tokens.subtextColor, fontSize: 15),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                OutlinedButton.icon(
                  key: const Key('lyrics_retry_empty_btn'),
                  onPressed: () async {
                    if (await requestOnlineConsent(context, strings) &&
                        context.mounted) {
                      await lyricsController.refreshLyrics();
                    }
                  },
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(strings.retryLyrics),
                ),
                if (currentTrack != null)
                  FilledButton.tonalIcon(
                    key: const Key('lyrics_search_empty_btn'),
                    style: FilledButton.styleFrom(
                      backgroundColor: tokens.accentColor.withValues(
                        alpha: 0.16,
                      ),
                      foregroundColor: tokens.accentColor,
                    ),
                    onPressed: () =>
                        unawaited(_openManualSearch(currentTrack, strings)),
                    icon: const Icon(Icons.manage_search_rounded, size: 18),
                    label: Text(strings.searchLyrics),
                  ),
                if (currentTrack != null)
                  OutlinedButton.icon(
                    key: const Key('lyrics_paste_empty_btn'),
                    onPressed: () => unawaited(
                      _openManualSearch(currentTrack, strings, initialTab: 1),
                    ),
                    icon: const Icon(Icons.content_paste_rounded, size: 17),
                    label: Text(strings.pasteLyricsAction),
                  ),
                if (currentTrack != null)
                  OutlinedButton.icon(
                    key: const Key('lyrics_mark_instrumental_btn'),
                    onPressed: () async {
                      await lyricsController.markTrackInstrumental(
                        currentTrack.id.toInt(),
                      );
                      if (!mounted) return;
                      LirveloToast.show(
                        ToastMessage(
                          content: Text(strings.markedAsInstrumental),
                        ),
                      );
                    },
                    icon: const Icon(Icons.piano_rounded, size: 17),
                    label: Text(strings.markAsInstrumental),
                  ),
                if (currentTrack != null)
                  OutlinedButton.icon(
                    onPressed: () {
                      if (!mounted) return;
                      showMotionDialog<void>(
                        context: this.context,
                        builder: (dialogContext) =>
                            MetadataEditorDialog(track: currentTrack),
                      );
                    },
                    icon: const Icon(Icons.edit_note_rounded, size: 18),
                    label: Text(strings.editMetadataTitle),
                  ),
              ],
            ),
          ],
          ),
        ),
      );
    }

    final mode = lyricsState.mode;
    final lines = lyrics.lines;

    if (!lyrics.isSynced || lines.isEmpty) {
      return Column(
        children: [
          _buildCompactLyricsHeader(
            sourceLabel:
                '${strings.lyricsSourceLabel(lyrics.source)} • ${strings.lyricsPlainBadge}',
            showRomajiToggle: false,
            mode: mode,
            strings: strings,
            tokens: tokens,
            lyricsController: lyricsController,
            currentTrack: currentTrack,
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              child: Text(
                lyrics.plainText ?? '',
                style: tokens.bodyStyle(
                  fontSize: 15.5,
                  height: 1.65,
                  color: tokens.textColor,
                ),
              ),
            ),
          ),
        ],
      );
    }

    // Only rebuild this view when the active lyric line index actually changes.
    final activeIdx = ref.watch(
      playbackControllerProvider.select((s) {
        final posMs = s.value?.position.inMilliseconds ?? 0;
        return findActiveLyricIndex(lines, posMs);
      }),
    );

    _ensurePreparedLyrics(lyrics);
    final showRomajiToggle = _cachedHasNonLatin;
    _ensureLineKeys(currentTrackId, lines.length);

    return Column(
      children: [
        _buildCompactLyricsHeader(
          sourceLabel: strings.lyricsSourceLabel(lyrics.source),
          showRomajiToggle: showRomajiToggle,
          mode: mode,
          strings: strings,
          tokens: tokens,
          lyricsController: lyricsController,
          currentTrack: currentTrack,
        ),

        // Synced Lines View — per-line GlobalKey centering with viewport fade.
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final appSettings = ref.watch(appSettingsProvider);
              final textAlign =
                  appSettings.lyricsAlignment == LyricsAlignment.left
                  ? TextAlign.left
                  : TextAlign.center;
              final crossAlign =
                  appSettings.lyricsAlignment == LyricsAlignment.left
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.center;
              final verticalPad = (constraints.maxHeight * 0.35).clamp(
                48.0,
                260.0,
              );

              if (activeIdx >= 0 && appSettings.lyricsAutoScroll) {
                _scheduleScrollToActive(activeIdx, lines.length);
              }

              return RepaintBoundary(
                child: ShaderMask(
                  shaderCallback: (bounds) {
                    return const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.white,
                        Colors.white,
                        Colors.transparent,
                      ],
                      stops: [0.0, 0.12, 0.88, 1.0],
                    ).createShader(bounds);
                  },
                  blendMode: BlendMode.dstIn,
                  child: NotificationListener<UserScrollNotification>(
                    onNotification: (notification) {
                      if (notification.direction != ScrollDirection.idle) {
                        _onUserScrollStart();
                      }
                      return false;
                    },
                    child: SingleChildScrollView(
                      controller: _scrollController,
                      padding: EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: verticalPad,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: List.generate(lines.length, (index) {
                          final line = lines[index];
                          final prepared = _preparedLines[index];
                          final isActive = index == activeIdx;
                          final isPast = activeIdx >= 0 && index < activeIdx;
                          final translit = prepared.transliterated;

                          String mainText = prepared.text;
                          String? subText;

                          if (mode == TransliterationMode.under &&
                              translit != null) {
                            subText = translit;
                          } else if (mode == TransliterationMode.latin &&
                              translit != null) {
                            mainText = translit;
                          }

                          final inactiveAlpha = isPast ? 0.48 : 0.72;

                          return RepaintBoundary(
                            key: _lineKeys[index],
                            child: GestureDetector(
                              onTap: () {
                                _userScrolling = false;
                                _userScrollResumeTimer?.cancel();
                                controller.seek(
                                  Duration(milliseconds: line.timeMs.toInt()),
                                );
                                _scheduleScrollToActive(
                                  index,
                                  lines.length,
                                  force: true,
                                );
                              },
                              behavior: HitTestBehavior.opaque,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 9,
                                  horizontal: 6,
                                ),
                                child: AnimatedOpacity(
                                  opacity: isActive ? 1.0 : inactiveAlpha,
                                  duration: motion.controlFade,
                                  curve: LirveloMotionSpec.curveStandard,
                                  child: AnimatedScale(
                                    scale: isActive ? 1.03 : 1.0,
                                    alignment:
                                        appSettings.lyricsAlignment ==
                                            LyricsAlignment.left
                                        ? Alignment.centerLeft
                                        : Alignment.center,
                                    duration: motion.spatialMotionEnabled
                                        ? motion.durationControl
                                        : Duration.zero,
                                    curve: LirveloMotionSpec.curveStandard,
                                    child: Column(
                                      crossAxisAlignment: crossAlign,
                                      children: [
                                        Text(
                                          mainText,
                                          textAlign: textAlign,
                                          style: isActive
                                              ? tokens.displayStyle(
                                                  fontSize: appSettings
                                                      .lyricsActiveFontSize,
                                                  height: 1.35,
                                                  fontWeight: FontWeight.w700,
                                                  color: tokens.accentColor,
                                                  fontFeatures: kTabularFigures,
                                                )
                                              : tokens.bodyStyle(
                                                  fontSize: appSettings
                                                      .lyricsInactiveFontSize,
                                                  height: 1.35,
                                                  fontWeight: FontWeight.w400,
                                                  color: tokens.textColor,
                                                  fontFeatures: kTabularFigures,
                                                ),
                                        ),
                                        if (subText != null) ...[
                                          const SizedBox(height: 3),
                                          Text(
                                            subText,
                                            textAlign: textAlign,
                                            style: TextStyle(
                                              fontSize: isActive ? 14 : 12,
                                              fontWeight: isActive
                                                  ? FontWeight.w600
                                                  : FontWeight.w400,
                                              color: isActive
                                                  ? tokens.accentColor
                                                        .withValues(alpha: 0.85)
                                                  : tokens.subtextColor,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        }),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildCompactLyricsHeader({
    required String sourceLabel,
    required bool showRomajiToggle,
    required TransliterationMode mode,
    required AppStrings strings,
    required LirveloThemeTokens tokens,
    required LyricsController lyricsController,
    required rust_lib.Track? currentTrack,
  }) {
    final isRomajiActive = mode != TransliterationMode.off;
    final romajiLabel = switch (mode) {
      TransliterationMode.off => strings.modeOff,
      TransliterationMode.under => strings.modeUnder,
      TransliterationMode.latin => strings.modeLatin,
    };

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              sourceLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: tokens.subtextColor.withValues(alpha: 0.85),
              ),
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showRomajiToggle)
                Padding(
                  padding: const EdgeInsets.only(right: 2),
                  child: Tooltip(
                    message: strings.lyricsRomajiCycleTooltip(romajiLabel),
                    child: InkWell(
                      key: const Key('lyrics_romaji_cycle_btn'),
                      borderRadius: BorderRadius.circular(14),
                      onTap: () {
                        final next = switch (mode) {
                          TransliterationMode.off => TransliterationMode.under,
                          TransliterationMode.under =>
                            TransliterationMode.latin,
                          TransliterationMode.latin => TransliterationMode.off,
                        };
                        lyricsController.setMode(next);
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: isRomajiActive
                              ? tokens.accentColor.withValues(alpha: 0.16)
                              : tokens.surfaceColor,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: isRomajiActive
                                ? tokens.accentColor.withValues(alpha: 0.65)
                                : tokens.borderColor.withValues(alpha: 0.6),
                          ),
                        ),
                        child: Text(
                          mode == TransliterationMode.latin ? 'Aa' : 'Aあ',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: isRomajiActive
                                ? tokens.accentColor
                                : tokens.subtextColor,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              IconButton(
                key: const Key('lyrics_retry_header_btn'),
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.refresh_rounded,
                  size: 19,
                  color: tokens.subtextColor,
                ),
                tooltip: strings.retryLyrics,
                onPressed: () async {
                  if (await requestOnlineConsent(context, strings) &&
                      context.mounted) {
                    await lyricsController.refreshLyrics();
                  }
                },
              ),
              if (currentTrack != null)
                IconButton(
                  key: const Key('lyrics_search_header_btn'),
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.search_rounded,
                    size: 19,
                    color: tokens.accentColor,
                  ),
                  tooltip: strings.searchLyrics,
                  onPressed: () =>
                      unawaited(_openManualSearch(currentTrack, strings)),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopExpandedEmptyState({
    required BuildContext context,
    required LirveloThemeTokens tokens,
    required AppStrings strings,
    required LyricsState lyricsState,
    required LyricsController lyricsController,
    required rust_lib.Track? currentTrack,
    required bool consentGranted,
  }) {
    final lyrics = lyricsState.lyrics;
    final hasError =
        lyricsState.error != null && lyricsState.error!.trim().isNotEmpty;
    final isInstrumental = lyrics != null && lyrics.isInstrumental;

    Future<void> handleRetry() async {
      if (await requestOnlineConsent(context, strings) && context.mounted) {
        await lyricsController.refreshLyrics();
      }
    }

    Widget stateBody;
    if (lyricsState.isLoading) {
      stateBody = Column(
        key: const Key('lyrics_loading_view'),
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(
              strokeWidth: 2.5,
              color: tokens.accentColor,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            strings.lyricsLoadingLabel,
            textAlign: TextAlign.center,
            style: tokens.bodyStyle(fontSize: 13.5, color: tokens.subtextColor),
          ),
        ],
      );
    } else if (isInstrumental) {
      stateBody = Column(
        key: const Key('lyrics_instrumental_view'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 60,
            height: 60,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: tokens.accentColor.withValues(alpha: 0.12),
              border: Border.all(
                color: tokens.accentColor.withValues(alpha: 0.30),
              ),
            ),
            child: Icon(
              Icons.piano_rounded,
              size: 28,
              color: tokens.accentColor,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            strings.instrumentalTrackTitle,
            textAlign: TextAlign.center,
            style: tokens.displayStyle(
              fontSize: 19,
              fontWeight: FontWeight.w700,
              color: tokens.textColor,
            ),
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 300),
            child: Text(
              strings.instrumentalTrackSubtitle,
              textAlign: TextAlign.center,
              style: tokens.bodyStyle(
                fontSize: 13,
                height: 1.45,
                color: tokens.subtextColor,
              ),
            ),
          ),
          const SizedBox(height: 10),
          _buildSourcePill(
            label:
                '${strings.instrumentalBadge} • ${strings.lyricsSourceLabel(lyrics.source)}',
            tokens: tokens,
          ),
        ],
      );
    } else if (hasError) {
      stateBody = Column(
        key: const Key('lyrics_error_view'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.cloud_off_rounded, size: 36, color: tokens.subtextColor),
          const SizedBox(height: 12),
          Text(
            strings.lyricsLoadErrorTitle,
            textAlign: TextAlign.center,
            style: tokens.displayStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: tokens.textColor,
            ),
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 300),
            child: Text(
              strings.lyricsLoadErrorSubtitle,
              textAlign: TextAlign.center,
              style: tokens.bodyStyle(
                fontSize: 13,
                height: 1.45,
                color: tokens.subtextColor,
              ),
            ),
          ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            key: const Key('lyrics_error_retry_btn'),
            onPressed: handleRetry,
            icon: const Icon(Icons.refresh_rounded, size: 17),
            label: Text(strings.retryLyrics),
          ),
        ],
      );
    } else if (!consentGranted) {
      stateBody = Column(
        key: const Key('lyrics_consent_required_view'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.cloud_outlined, size: 36, color: tokens.subtextColor),
          const SizedBox(height: 12),
          Text(
            strings.lyricsOnlineConsentTitle,
            textAlign: TextAlign.center,
            style: tokens.displayStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: tokens.textColor,
            ),
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 300),
            child: Text(
              strings.lyricsOnlineConsentSubtitle,
              textAlign: TextAlign.center,
              style: tokens.bodyStyle(
                fontSize: 13,
                height: 1.45,
                color: tokens.subtextColor,
              ),
            ),
          ),
          const SizedBox(height: 14),
          FilledButton.tonalIcon(
            key: const Key('lyrics_enable_consent_btn'),
            onPressed: handleRetry,
            icon: const Icon(Icons.cloud_done_outlined, size: 17),
            label: Text(strings.onlineConsentAllow),
          ),
        ],
      );
    } else {
      stateBody = Column(
        key: const Key('lyrics_not_found_view'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.lyrics_outlined,
            size: 36,
            color: tokens.subtextColor.withValues(alpha: 0.78),
          ),
          const SizedBox(height: 12),
          Text(
            strings.lyricsNotFoundTitle,
            textAlign: TextAlign.center,
            style: tokens.displayStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: tokens.subtextColor,
            ),
          ),
        ],
      );
    }

    return Stack(
      children: [
        Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
            child: stateBody,
          ),
        ),
        if (currentTrack != null)
          Positioned(
            top: 4,
            right: 4,
            child: PopupMenuButton<String>(
              key: const Key('lyrics_desktop_actions_menu'),
              tooltip: strings.lyricsActionsMenuTooltip,
              icon: Icon(
                Icons.more_horiz_rounded,
                size: 20,
                color: tokens.subtextColor,
              ),
              onSelected: (action) async {
                switch (action) {
                  case 'search':
                    await _openManualSearch(currentTrack, strings);
                  case 'paste':
                    await _openManualSearch(
                      currentTrack,
                      strings,
                      initialTab: 1,
                    );
                  case 'retry':
                    await handleRetry();
                  case 'mark_instrumental':
                    await lyricsController.markTrackInstrumental(
                      currentTrack.id.toInt(),
                    );
                    if (!mounted) return;
                    LirveloToast.show(
                      ToastMessage(content: Text(strings.markedAsInstrumental)),
                    );
                  case 'metadata':
                    if (!mounted) return;
                    await showMotionDialog<void>(
                      context: this.context,
                      builder: (_) =>
                          MetadataEditorDialog(track: currentTrack),
                    );
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'search',
                  child: Text(strings.searchLyrics),
                ),
                PopupMenuItem(
                  value: 'paste',
                  child: Text(strings.pasteLyricsTab),
                ),
                PopupMenuItem(
                  value: 'retry',
                  child: Text(strings.retryLyrics),
                ),
                if (!isInstrumental)
                  PopupMenuItem(
                    value: 'mark_instrumental',
                    child: Text(strings.markAsInstrumental),
                  ),
                PopupMenuItem(
                  value: 'metadata',
                  child: Text(strings.editMetadataTitle),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildSourcePill({
    required String label,
    required LirveloThemeTokens tokens,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: tokens.surfaceColor,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: tokens.borderColor.withValues(alpha: 0.6)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: tokens.subtextColor,
        ),
      ),
    );
  }
}
