import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:lirvelo/core/online_consent.dart';
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/components/online_consent_dialog.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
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

typedef LyricWordSpan = ({int timeMs, String text});

int? _parseInlineTimestampMs(String tag) {
  final inner = tag.substring(1, tag.length - 1);
  final parts = inner.split(':');
  if (parts.length != 2) return null;
  final mins = int.tryParse(parts[0]);
  final secParts = parts[1].split(RegExp(r'[.,]'));
  final secs = int.tryParse(secParts[0]);
  if (mins == null || secs == null) return null;
  var fracMs = 0;
  if (secParts.length == 2) {
    final raw = secParts[1];
    final padded = raw.length >= 3
        ? raw.substring(0, 3)
        : raw.padRight(3, '0');
    fracMs = int.tryParse(padded) ?? 0;
  }
  return mins * 60000 + secs * 1000 + fracMs;
}

/// Extracts real inline word timestamps (`<mm:ss.xx>`) from enhanced LRC text.
/// Returns `null` when no real inline word timestamps are present (never invents
/// timings).
List<LyricWordSpan>? parseEnhancedWordSpans(String rawText) {
  if (!rawText.contains('<')) return null;
  final matches = _kInlineWordTimestampRe.allMatches(rawText).toList();
  if (matches.isEmpty) return null;

  final spans = <LyricWordSpan>[];
  String cleanChunk(String s) => s.replaceAll(_kMultiWhitespaceRe, ' ');

  if (matches.first.start > 0) {
    final leading = cleanChunk(rawText.substring(0, matches.first.start))
        .trimLeft();
    if (leading.isNotEmpty) {
      spans.add((timeMs: 0, text: leading));
    }
  }

  for (var i = 0; i < matches.length; i++) {
    final match = matches[i];
    final timeMs = _parseInlineTimestampMs(match.group(0)!);
    if (timeMs == null) continue;
    final nextStart = i + 1 < matches.length
        ? matches[i + 1].start
        : rawText.length;
    var chunk = cleanChunk(rawText.substring(match.end, nextStart));
    if (i == matches.length - 1) chunk = chunk.trimRight();
    if (spans.isEmpty) chunk = chunk.trimLeft();
    if (chunk.isEmpty) continue;
    // Normalize single space boundary when adjacent tags had no space.
    if (spans.isNotEmpty &&
        !spans.last.text.endsWith(' ') &&
        !chunk.startsWith(' ')) {
      chunk = ' $chunk';
    }
    spans.add((timeMs: timeMs, text: chunk));
  }
  return spans.isEmpty ? null : List<LyricWordSpan>.unmodifiable(spans);
}

typedef _PreparedLyricLine = ({
  String text,
  String? transliterated,
  List<LyricWordSpan>? wordSpans,
});

class SyncedLyricsView extends ConsumerStatefulWidget {
  const SyncedLyricsView({
    super.key,
    this.desktopExpanded = false,
    this.forceLeftAlign = false,
  });

  final bool desktopExpanded;
  final bool forceLeftAlign;

  @override
  ConsumerState<SyncedLyricsView> createState() => _SyncedLyricsViewState();
}

class _SyncedLyricsViewState extends ConsumerState<SyncedLyricsView> {
  final ScrollController _scrollController = ScrollController();

  int? _lastTrackId;
  int _lastScrolledIndex = -1;
  bool _userScrolling = false;
  final Map<int, BuildContext> _mountedLineContexts = {};
  final Map<int, double> _measuredHeights = {};
  rust_lyrics.LyricsResult? _cachedLyricsRef;
  List<_PreparedLyricLine> _preparedLines = const [];
  bool _cachedHasNonLatin = false;
  int _scrollGeneration = 0;

  @override
  void dispose() {
    _mountedLineContexts.clear();
    _measuredHeights.clear();
    _scrollController.dispose();
    super.dispose();
  }

  void _resetForNewTrack(int? trackId) {
    if (_lastTrackId == trackId) return;
    _lastTrackId = trackId;
    _lastScrolledIndex = -1;
    _userScrolling = false;
    _scrollGeneration++;
    _mountedLineContexts.clear();
    _measuredHeights.clear();
    _cachedLyricsRef = null;
    _preparedLines = const [];
    _cachedHasNonLatin = false;
    if (_scrollController.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scrollController.hasClients && _lastScrolledIndex < 0) {
          _scrollController.jumpTo(0.0);
        }
      });
    }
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
        wordSpans: parseEnhancedWordSpans(line.text),
      ));
    }
    _preparedLines = List<_PreparedLyricLine>.unmodifiable(prepared);
    _cachedHasNonLatin = hasNonLatin;
  }

  void _onUserScrollStart() {
    if (!_userScrolling) {
      setState(() => _userScrolling = true);
    }
  }

  double _estimateOffsetBefore(
    int targetIndex, {
    required double contentWidth,
    required double activeFontSize,
    required TransliterationMode mode,
  }) {
    final charsPerLine = math.max(12, (contentWidth / (activeFontSize * 0.56)).floor());
    final lineHeight = activeFontSize * 1.35;
    var offset = 0.0;
    for (var i = 0; i < targetIndex && i < _preparedLines.length; i++) {
      final measured = _measuredHeights[i];
      if (measured != null) {
        offset += measured;
        continue;
      }
      final prepared = _preparedLines[i];
      final mainText = (mode == TransliterationMode.latin &&
              prepared.transliterated != null)
          ? prepared.transliterated!
          : prepared.text;
      final wrappedLines = math.max(1, (mainText.length / charsPerLine).ceil());
      var est = wrappedLines * lineHeight + 18.0; // vertical padding 9*2
      if (mode == TransliterationMode.under && prepared.transliterated != null) {
        est += 22.0;
      }
      offset += est;
    }
    return offset;
  }

  /// Virtualized two-phase centering: reveals the mounted line directly via
  /// [RenderAbstractViewport.getOffsetToReveal] or jumps to an estimated offset
  /// first and refines once the target item is mounted.
  void _scheduleScrollToActive(
    int index,
    int totalLines, {
    required double viewportHeight,
    required double verticalPad,
    required double contentWidth,
    required double activeFontSize,
    required TransliterationMode mode,
    bool force = false,
  }) {
    if (index < 0 || totalLines <= 0) return;
    if (!force && (_userScrolling || index == _lastScrolledIndex)) return;

    final animate = _lastScrolledIndex != -1;
    _lastScrolledIndex = index;
    final generation = ++_scrollGeneration;

    void revealMounted(bool useAnimation, {int refineLeft = 0}) {
      if (!mounted || generation != _scrollGeneration) return;
      if (!_scrollController.hasClients) return;
      if (!force && _userScrolling) return;

      final position = _scrollController.position;
      final ctx = _mountedLineContexts[index];
      final motion = LirveloMotionSpec.of(context);
      final duration = motion.spatialMotionEnabled
          ? (useAnimation ? motion.durationContent : Duration.zero)
          : Duration.zero;

      if (ctx != null && ctx.mounted) {
        final renderObj = ctx.findRenderObject();
        if (renderObj is RenderBox && renderObj.hasSize) {
          final viewport = RenderAbstractViewport.maybeOf(renderObj);
          if (viewport != null) {
            final target = viewport
                .getOffsetToReveal(renderObj, 0.42)
                .offset
                .clamp(position.minScrollExtent, position.maxScrollExtent);
            if ((target - position.pixels).abs() < 1.0) return;
            if (duration == Duration.zero) {
              _scrollController.jumpTo(target);
            } else {
              unawaited(
                _scrollController
                    .animateTo(
                      target,
                      duration: duration,
                      curve: LirveloMotionSpec.curveStandard,
                    )
                    .catchError((Object _) {}),
              );
            }
            return;
          }
        }
      }

      // Target item is outside the current virtualized window: jump to an
      // estimated offset first, then refine after it mounts.
      final estimated =
          verticalPad +
          _estimateOffsetBefore(
            index,
            contentWidth: contentWidth,
            activeFontSize: activeFontSize,
            mode: mode,
          ) -
          viewportHeight * 0.42;
      final clamped = estimated.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      _scrollController.jumpTo(clamped);
      if (refineLeft > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          revealMounted(false, refineLeft: refineLeft - 1);
        });
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      revealMounted(animate, refineLeft: 2);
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

    final lyricsMatchesTrack =
        currentTrackId != null &&
        (lyricsState.trackId == null || lyricsState.trackId == currentTrackId) &&
        (lyricsState.lyrics == null ||
            lyricsState.lyrics!.trackId.toInt() == currentTrackId);
    final lyrics = lyricsMatchesTrack ? lyricsState.lyrics : null;
    final effectiveError = lyricsMatchesTrack ? lyricsState.error : null;
    final effectiveLoading = lyricsState.isLoading;

    final hasLyricsContent =
        lyrics != null &&
        (lyrics.isInstrumental ||
            lyrics.lines.isNotEmpty ||
            (lyrics.plainText?.isNotEmpty ?? false));
    if (effectiveLoading || !hasLyricsContent || lyrics.isInstrumental) {
      return ValueListenableBuilder<bool>(
        valueListenable: onlineConsent,
        builder: (context, consentGranted, _) => _buildLyricsState(
          context: context,
          tokens: tokens,
          strings: strings,
          lyricsState: lyricsState,
          lyricsOverride: lyrics,
          isLoadingOverride: effectiveLoading,
          errorOverride: effectiveError,
          lyricsController: lyricsController,
          currentTrack: currentTrack,
          consentGranted: consentGranted,
        ),
      );
    }

    final mode = lyricsState.mode;
    final lines = lyrics.lines;

    if (!lyrics.isSynced || lines.isEmpty) {
      final appSettings = ref.watch(appSettingsProvider);
      final maxMeasure = (widget.desktopExpanded || widget.forceLeftAlign)
          ? 15.5 * 36.0
          : double.infinity;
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
          const SizedBox(height: 2),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
              child: Align(
                alignment: (widget.forceLeftAlign ||
                        appSettings.lyricsAlignment == LyricsAlignment.left)
                    ? Alignment.topLeft
                    : Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxMeasure),
                  child: Text(
                    lyrics.plainText ?? '',
                    textAlign: (widget.forceLeftAlign ||
                            appSettings.lyricsAlignment == LyricsAlignment.left)
                        ? TextAlign.left
                        : TextAlign.center,
                    style: tokens.bodyStyle(
                      fontSize: 15.5,
                      height: 1.65,
                      color: tokens.textColor,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    // Only rebuild this view when the active lyric line index actually changes.
    if (!ref.watch(appForegroundProvider)) return const SizedBox.shrink();
    final live = TickerMode.valuesOf(context).enabled;
    final activeIdx = live
        ? ref.watch(
            playbackControllerProvider.select((s) {
              final posMs = s.value?.position.inMilliseconds ?? 0;
              return findActiveLyricIndex(lines, posMs);
            }),
          )
        : findActiveLyricIndex(
            lines,
            ref
                    .read(playbackControllerProvider)
                    .value
                    ?.position
                    .inMilliseconds ??
                0,
          );

    _ensurePreparedLyrics(lyrics);
    final showRomajiToggle = _cachedHasNonLatin;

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

        const SizedBox(height: 2),
        // Virtualized Synced Lines View — bold-reserved heights prevent neighbor jump.
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final appSettings = ref.watch(appSettingsProvider);
              final isLeftAligned =
                  widget.forceLeftAlign ||
                  appSettings.lyricsAlignment == LyricsAlignment.left;
              final activeFontSize = appSettings.lyricsActiveFontSize;
              final inactiveFontSize = appSettings.lyricsInactiveFontSize;
              final horizontalPad = 20.0;
              final innerWidth = math.max(
                48.0,
                constraints.maxWidth - horizontalPad * 2 - 12.0,
              );
              final maxMeasure =
                  (widget.desktopExpanded || widget.forceLeftAlign)
                  ? math.min(innerWidth, activeFontSize * 36.0)
                  : innerWidth;
              final verticalPad = (constraints.maxHeight * 0.35).clamp(
                48.0,
                260.0,
              );

              if (live && activeIdx >= 0 && appSettings.lyricsAutoScroll) {
                _scheduleScrollToActive(
                  activeIdx,
                  lines.length,
                  viewportHeight: constraints.maxHeight,
                  verticalPad: verticalPad,
                  contentWidth: maxMeasure,
                  activeFontSize: activeFontSize,
                  mode: mode,
                );
              }

              return Stack(
                children: [
                  RepaintBoundary(
                    child: ShaderMask(
                      key: const Key('lyrics_edge_fade_mask'),
                      blendMode: BlendMode.dstIn,
                      shaderCallback: (bounds) => const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: [0.0, 0.06, 0.94, 1.0],
                        colors: [
                          Colors.transparent,
                          Colors.white,
                          Colors.white,
                          Colors.transparent,
                        ],
                      ).createShader(bounds),
                      child: NotificationListener<UserScrollNotification>(
                        onNotification: (notification) {
                          if (notification.direction != ScrollDirection.idle) {
                            _onUserScrollStart();
                          }
                          return false;
                        },
                        child: ListView.builder(
                      key: const Key('synced_lyrics_list'),
                      controller: _scrollController,
                      scrollCacheExtent: const ScrollCacheExtent.pixels(140.0),
                      padding: EdgeInsets.fromLTRB(
                        horizontalPad,
                        verticalPad,
                        horizontalPad,
                        math.max(verticalPad, 64.0),
                      ),
                      itemCount: lines.length,
                      itemBuilder: (context, index) {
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

                        final wordSpans =
                            (isActive &&
                                mode != TransliterationMode.latin &&
                                prepared.wordSpans != null)
                            ? prepared.wordSpans
                            : null;

                        return _LyricsLineTile(
                          key: ValueKey('lyric_line_$index'),
                          index: index,
                          mainText: mainText,
                          subText: subText,
                          wordSpans: wordSpans,
                          isActive: isActive,
                          isPast: isPast,
                          isLeftAligned: isLeftAligned,
                          maxMeasure: maxMeasure,
                          activeFontSize: activeFontSize,
                          inactiveFontSize: inactiveFontSize,
                          tokens: tokens,
                          motion: motion,
                          onMount: (ctx) => _mountedLineContexts[index] = ctx,
                          onUnmount: () => _mountedLineContexts.remove(index),
                          onMeasured: (h) => _measuredHeights[index] = h,
                          onTap: () {
                            if (_userScrolling) {
                              setState(() => _userScrolling = false);
                            }
                            controller.seek(
                              Duration(milliseconds: line.timeMs.toInt()),
                            );
                            _scheduleScrollToActive(
                              index,
                              lines.length,
                              viewportHeight: constraints.maxHeight,
                              verticalPad: verticalPad,
                              contentWidth: maxMeasure,
                              activeFontSize: activeFontSize,
                              mode: mode,
                              force: true,
                            );
                          },
                        );
                      },
                    ),
                  ),
                  ),
                  ),
                  if (_userScrolling && activeIdx >= 0)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 8,
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Material(
                          color: tokens.elevatedSurfaceColor,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              tokens.radiusPill,
                            ),
                            side: BorderSide(
                              color: tokens.borderColor.withValues(alpha: 0.8),
                              width: 0.75,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            key: const Key('lyrics_return_to_active_btn'),
                            onTap: () {
                              setState(() => _userScrolling = false);
                              _scheduleScrollToActive(
                                activeIdx,
                                lines.length,
                                viewportHeight: constraints.maxHeight,
                                verticalPad: verticalPad,
                                contentWidth: maxMeasure,
                                activeFontSize: activeFontSize,
                                mode: mode,
                                force: true,
                              );
                            },
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                minHeight:
                                    defaultTargetPlatform ==
                                        TargetPlatform.android
                                    ? 48
                                    : 36,
                                minWidth: 48,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.my_location_rounded,
                                      size: 15,
                                      color: tokens.accentColor,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      strings.lyricsReturnToActive,
                                      style: tokens.bodyStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: tokens.textColor,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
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
                    ActionIcons.search,
                    size: 19,
                    color: tokens.subtextColor,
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

  Widget _buildLyricsState({
    required BuildContext context,
    required LirveloThemeTokens tokens,
    required AppStrings strings,
    required LyricsState lyricsState,
    required rust_lyrics.LyricsResult? lyricsOverride,
    required bool isLoadingOverride,
    required String? errorOverride,
    required LyricsController lyricsController,
    required rust_lib.Track? currentTrack,
    required bool consentGranted,
  }) {
    final lyrics = lyricsOverride;
    final hasError = errorOverride != null && errorOverride.trim().isNotEmpty;
    final isInstrumental = lyrics != null && lyrics.isInstrumental;

    Future<void> handleRetry() async {
      if (await requestOnlineConsent(context, strings) && context.mounted) {
        await lyricsController.refreshLyrics();
      }
    }

    Widget stateBody;
    if (isLoadingOverride) {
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
          if (widget.desktopExpanded) ...[
            const SizedBox(height: 14),
            FilledButton.tonalIcon(
              key: const Key('lyrics_enable_consent_btn'),
              onPressed: handleRetry,
              icon: const Icon(Icons.cloud_done_outlined, size: 17),
              label: Text(strings.onlineConsentAllow),
            ),
          ],
        ],
      );
    } else {
      stateBody = Column(
        key: const Key('lyrics_not_found_view'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            ActionIcons.lyrics,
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

    if (!widget.desktopExpanded) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              stateBody,
              if (!isLoadingOverride &&
                  isInstrumental &&
                  currentTrack != null) ...[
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
                      icon: const Icon(ActionIcons.searchLyrics, size: 17),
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
              if (!isLoadingOverride && !isInstrumental && !hasError) ...[
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      key: const Key('lyrics_retry_empty_btn'),
                      onPressed: handleRetry,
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
                        icon: const Icon(ActionIcons.searchLyrics, size: 18),
                        label: Text(strings.searchLyrics),
                      ),
                    if (currentTrack != null)
                      OutlinedButton.icon(
                        key: const Key('lyrics_paste_empty_btn'),
                        onPressed: () => unawaited(
                          _openManualSearch(
                            currentTrack,
                            strings,
                            initialTab: 1,
                          ),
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
            ],
          ),
        ),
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
                ActionIcons.horizontalMenu,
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
                      builder: (_) => MetadataEditorDialog(track: currentTrack),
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
                PopupMenuItem(value: 'retry', child: Text(strings.retryLyrics)),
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

class _LyricsLineTile extends StatefulWidget {
  const _LyricsLineTile({
    super.key,
    required this.index,
    required this.mainText,
    required this.subText,
    required this.wordSpans,
    required this.isActive,
    required this.isPast,
    required this.isLeftAligned,
    required this.maxMeasure,
    required this.activeFontSize,
    required this.inactiveFontSize,
    required this.tokens,
    required this.motion,
    required this.onMount,
    required this.onUnmount,
    required this.onMeasured,
    required this.onTap,
  });

  final int index;
  final String mainText;
  final String? subText;
  final List<LyricWordSpan>? wordSpans;
  final bool isActive;
  final bool isPast;
  final bool isLeftAligned;
  final double maxMeasure;
  final double activeFontSize;
  final double inactiveFontSize;
  final LirveloThemeTokens tokens;
  final LirveloMotionSpec motion;
  final ValueChanged<BuildContext> onMount;
  final VoidCallback onUnmount;
  final ValueChanged<double> onMeasured;
  final VoidCallback onTap;

  @override
  State<_LyricsLineTile> createState() => _LyricsLineTileState();
}

class _LyricsLineTileState extends State<_LyricsLineTile> {
  String? _cachedMainText;
  double? _cachedWidth;
  double? _cachedFontSize;
  TextScaler? _cachedScaler;
  double _reservedMainHeight = 0.0;
  String? _cachedSubText;
  double _reservedSubHeight = 0.0;
  bool? _cachedLeftAligned;

  @override
  void initState() {
    super.initState();
    widget.onMount(context);
  }

  @override
  void dispose() {
    widget.onUnmount();
    super.dispose();
  }

  double _measureBoldHeight({
    required String text,
    required TextStyle style,
    required double maxWidth,
    required TextDirection direction,
    required TextScaler scaler,
  }) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: direction,
      textScaler: scaler,
      textAlign: widget.isLeftAligned ? TextAlign.left : TextAlign.center,
    )..layout(maxWidth: maxWidth);
    final h = painter.height.ceilToDouble();
    painter.dispose();
    return h;
  }

  @override
  Widget build(BuildContext context) {
    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final tokens = widget.tokens;
    final activeStyle = tokens.displayStyle(
      fontSize: widget.activeFontSize,
      height: 1.35,
      fontWeight: FontWeight.w700,
      color: tokens.accentColor,
      fontFeatures: kTabularFigures,
    );
    final inactiveStyle = tokens.bodyStyle(
      fontSize: widget.inactiveFontSize,
      height: 1.35,
      fontWeight: FontWeight.w400,
      color: tokens.textColor,
      fontFeatures: kTabularFigures,
    );

    if (_cachedMainText != widget.mainText ||
        _cachedWidth != widget.maxMeasure ||
        _cachedFontSize != widget.activeFontSize ||
        _cachedScaler != scaler ||
        _cachedSubText != widget.subText ||
        _cachedLeftAligned != widget.isLeftAligned) {
      _cachedMainText = widget.mainText;
      _cachedWidth = widget.maxMeasure;
      _cachedFontSize = widget.activeFontSize;
      _cachedScaler = scaler;
      _cachedSubText = widget.subText;
      _cachedLeftAligned = widget.isLeftAligned;
      _reservedMainHeight = _measureBoldHeight(
        text: widget.mainText,
        style: activeStyle,
        maxWidth: widget.maxMeasure,
        direction: direction,
        scaler: scaler,
      );
      if (widget.subText != null) {
        _reservedSubHeight = _measureBoldHeight(
          text: widget.subText!,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          maxWidth: widget.maxMeasure,
          direction: direction,
          scaler: scaler,
        );
      } else {
        _reservedSubHeight = 0.0;
      }
      widget.onMeasured(
        _reservedMainHeight +
            (widget.subText != null ? _reservedSubHeight + 3.0 : 0.0) +
            18.0,
      );
    }

    final textAlign = widget.isLeftAligned ? TextAlign.left : TextAlign.center;
    final crossAlign = widget.isLeftAligned
        ? CrossAxisAlignment.start
        : CrossAxisAlignment.center;
    final alignment = widget.isLeftAligned
        ? Alignment.centerLeft
        : Alignment.center;
    final inactiveAlpha = widget.isPast ? 0.48 : 0.72;

    return GestureDetector(
      onTap: widget.onTap,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 6),
        child: Align(
          alignment: widget.isLeftAligned
              ? Alignment.centerLeft
              : Alignment.center,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: widget.maxMeasure),
            child: AnimatedOpacity(
              opacity: widget.isActive ? 1.0 : inactiveAlpha,
              duration: widget.motion.controlFade,
              curve: LirveloMotionSpec.curveStandard,
              child: Column(
                crossAxisAlignment: crossAlign,
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    height: _reservedMainHeight,
                    width: double.infinity,
                    child: Align(
                      alignment: alignment,
                      child: widget.wordSpans != null
                          ? _WordTimedActiveLine(
                              spans: widget.wordSpans!,
                              style: activeStyle,
                              textAlign: textAlign,
                              accentColor: tokens.accentColor,
                            )
                          : Text(
                              widget.mainText,
                              textAlign: textAlign,
                              style: widget.isActive
                                  ? activeStyle
                                  : inactiveStyle,
                            ),
                    ),
                  ),
                  if (widget.subText != null) ...[
                    const SizedBox(height: 3),
                    SizedBox(
                      height: _reservedSubHeight,
                      width: double.infinity,
                      child: Align(
                        alignment: alignment,
                        child: Text(
                          widget.subText!,
                          textAlign: textAlign,
                          style: TextStyle(
                            fontSize: widget.isActive ? 14 : 12,
                            fontWeight: widget.isActive
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: widget.isActive
                                ? tokens.accentColor.withValues(alpha: 0.85)
                                : tokens.subtextColor,
                          ),
                        ),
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
  }
}

class _WordTimedActiveLine extends ConsumerWidget {
  const _WordTimedActiveLine({
    required this.spans,
    required this.style,
    required this.textAlign,
    required this.accentColor,
  });

  final List<LyricWordSpan> spans;
  final TextStyle style;
  final TextAlign textAlign;
  final Color accentColor;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final posMs = ref.watch(
      playbackControllerProvider.select(
        (s) => s.value?.position.inMilliseconds ?? 0,
      ),
    );
    final effectiveMs = posMs + 120;
    return Text.rich(
      TextSpan(
        style: style,
        children: [
          for (final span in spans)
            TextSpan(
              text: span.text,
              style: TextStyle(
                color: span.timeMs <= effectiveMs
                    ? accentColor
                    : accentColor.withValues(alpha: 0.42),
              ),
            ),
        ],
      ),
      textAlign: textAlign,
    );
  }
}
