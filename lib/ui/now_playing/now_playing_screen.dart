import 'package:lirvelo/ui/components/record_print.dart';
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/components/motion_tween.dart';
import 'package:lirvelo/ui/components/playback_motion.dart';
import 'package:lirvelo/ui/components/motion_bottom_sheet.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:lirvelo/ui/components/lirvelo_toast.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart'
    show libraryJumpTargetProvider, libraryProvider;
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/playback/sleep_timer_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/add_to_playlist_sheet.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/components/equalizer_dialog.dart';
import 'package:lirvelo/ui/components/waveform_seekbar.dart';
import 'package:lirvelo/ui/library/metadata_editor_dialog.dart';
import 'package:lirvelo/ui/navigation/navigation_back_controller.dart';
import 'package:lirvelo/ui/now_playing/synced_lyrics_view.dart';
import 'package:lirvelo/library/library_refresh.dart';

class NowPlayingScreen extends ConsumerStatefulWidget {
  const NowPlayingScreen({
    super.key,
    this.onClose,
    this.artworkAnchor,
    this.onArtworkLayoutChanged,
    this.onDragStart,
    this.onDragUpdate,
    this.onDragEnd,
    this.onDragCancel,
  });
  final VoidCallback? onClose;
  final VoidCallback? onArtworkLayoutChanged;
  final GlobalKey? artworkAnchor;
  final GestureDragStartCallback? onDragStart;
  final GestureDragUpdateCallback? onDragUpdate;
  final GestureDragEndCallback? onDragEnd;
  final GestureDragCancelCallback? onDragCancel;

  @override
  ConsumerState<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _SleepTimerBadge extends ConsumerWidget {
  const _SleepTimerBadge({
    super.key,
    required this.strings,
    required this.tokens,
  });

  final AppStrings strings;
  final LirveloThemeTokens tokens;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final timer = ref.watch(sleepTimerControllerProvider);
    if (!timer.isActive) return const SizedBox.shrink();
    final remaining = timer.remainingSeconds ?? 0;
    final minutes = remaining ~/ 60;
    final seconds = remaining % 60;
    return Semantics(
      key: const Key('sleep_timer_countdown'),
      label: timer.isEndOfTrack
          ? strings.sleepEndOfTrack
          : strings.sleepTimerRemaining(minutes, seconds),
      excludeSemantics: true,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 56, maxHeight: 18),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: tokens.accentColor,
          borderRadius: BorderRadius.circular(tokens.radiusPill),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            timer.isEndOfTrack
                ? '♪'
                : '$minutes:${seconds.toString().padLeft(2, '0')}',
            style: TextStyle(
              color: tokens.onAccentColor,
              fontSize: 11,
              fontFeatures: kTabularFigures,
            ),
          ),
        ),
      ),
    );
  }
}

const int _kMaxGlowCacheEntries = 64;
final Map<(String, Object?), Future<Color?>> _glowColorCache = {};

Future<Color?> albumAmbientColor((String, Object?) revision) {
  final cached = _glowColorCache.remove(revision);
  final result = cached ?? _readDominantColor(revision.$1);
  if (_glowColorCache.length >= _kMaxGlowCacheEntries) {
    _glowColorCache.remove(_glowColorCache.keys.first);
  }
  _glowColorCache[revision] = result;
  return result;
}

Future<Color?> _readDominantColor(String path) async {
  ui.Codec? codec;
  ui.Image? image;
  try {
    final file = File(path);
    if (!await file.exists()) return null;
    final bytes = await file.readAsBytes();
    codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: 24,
      targetHeight: 24,
    );
    final frame = await codec.getNextFrame();
    image = frame.image;
    final byteData = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (byteData == null) return null;

    Color bestColor = Colors.transparent;
    double maxSat = -1.0;

    for (int i = 0; i < byteData.lengthInBytes; i += 4) {
      final r = byteData.getUint8(i);
      final g = byteData.getUint8(i + 1);
      final b = byteData.getUint8(i + 2);

      final hsv = HSVColor.fromColor(Color.fromARGB(255, r, g, b));
      if (hsv.value > 0.20 && hsv.saturation > maxSat) {
        maxSat = hsv.saturation;
        final boostedSat = hsv.saturation.clamp(0.45, 0.85);
        final boostedVal = hsv.value.clamp(0.45, 0.78);
        bestColor = HSVColor.fromAHSV(
          1.0,
          hsv.hue,
          boostedSat,
          boostedVal,
        ).toColor();
      }
    }

    if (maxSat <= 0.05) {
      bestColor = Colors.transparent;
    }

    return bestColor;
  } catch (e) {
    appLog('NowPlaying', 'dominant color extraction failed', e);
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
  }
}

class _NowPlayingScreenState extends ConsumerState<NowPlayingScreen> {
  int _topTab = 0; // 0 = Cover, 1 = Lyrics
  bool _isFavorite = false;
  int _favoriteChanges = 0;
  Future<void> _favoriteWrites = Future.value();
  int? _lastCheckedTrackId;
  (String, Object?)? _lastCoverRevision;
  int _coverGeneration = 0;
  Color? _dynamicGlowColor;
  double _artworkDragDx = 0.0;
  double _verticalDelta = 0;

  void _close() {
    if (widget.onClose != null) {
      widget.onClose!();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  void _triggerSwipeUpAction(AppStrings strings) {
    HapticFeedback.lightImpact();
    final action = ref.read(appSettingsProvider).nowPlayingSwipeUpAction;
    if (action == NowPlayingSwipeUpAction.lyrics) {
      if (mounted) {
        _selectTopTab(_topTab == 1 ? 0 : 1);
      }
    } else {
      if (mounted) {
        _showQueueSheet(context, strings);
      }
    }
  }

  void _selectTopTab(int tab) {
    setState(() => _topTab = tab);
    widget.onArtworkLayoutChanged?.call();
  }

  void _startDrag(DragStartDetails details) {
    _verticalDelta = 0;
    widget.onDragStart?.call(details);
  }

  void _updateDrag(DragUpdateDetails details) {
    _verticalDelta += details.delta.dy;
    widget.onDragUpdate?.call(details);
  }

  void _endDrag(DragEndDetails details) {
    widget.onDragEnd?.call(details);
    if (_verticalDelta < -52) _triggerSwipeUpAction(ref.read(stringsProvider));
  }

  Future<void> _checkFavorite(int trackId, {bool refresh = false}) async {
    if (_lastCheckedTrackId == trackId && !refresh) return;
    if (_lastCheckedTrackId != trackId) _isFavorite = false;
    _lastCheckedTrackId = trackId;
    final changes = _favoriteChanges;
    await _favoriteWrites;
    try {
      final dbPath = await AppPaths.databasePath();
      final isFav = await rust_lib.isFavorite(dbPath: dbPath, trackId: trackId);
      if (mounted &&
          _lastCheckedTrackId == trackId &&
          changes == _favoriteChanges) {
        setState(() => _isFavorite = isFav);
      }
    } catch (e) {
      appLog('NowPlaying', '_checkFavorite failed', e);
    }
  }

  Future<void> _toggleFavorite(int trackId) {
    _favoriteChanges++;
    return _favoriteWrites = _favoriteWrites.then(
      (_) => _writeFavorite(trackId),
    );
  }

  Future<void> _writeFavorite(int trackId) async {
    try {
      final dbPath = await AppPaths.databasePath();
      final isFav = await rust_lib.toggleFavorite(
        dbPath: dbPath,
        trackId: trackId,
      );
      if (!mounted) return;
      ref.read(libraryRefreshProvider.notifier).playlistsChanged();
      if (_lastCheckedTrackId == trackId && _isFavorite != isFav) {
        setState(() => _isFavorite = isFav);
        unawaited(HapticFeedback.lightImpact());
      }
    } catch (e) {
      appLog('NowPlaying', '_toggleFavorite failed', e);
    }
  }

  void _navigateToAlbum(rust_lib.Track track, AppStrings strings) {
    final albumName = (track.album != null && track.album!.trim().isNotEmpty)
        ? track.album!.trim()
        : strings.unknownAlbum;
    if (!mounted) return;
    HapticFeedback.selectionClick();
    ref.read(navigationBackProvider.notifier).selectTab(0);
    ref.read(libraryJumpTargetProvider.notifier).jumpToAlbum(albumName);
    _close();
  }

  void _navigateToArtist(rust_lib.Track track, AppStrings strings) {
    final artistName = (track.artist != null && track.artist!.trim().isNotEmpty)
        ? track.artist!.trim()
        : strings.unknownArtist;
    if (!mounted) return;
    HapticFeedback.selectionClick();
    ref.read(navigationBackProvider.notifier).selectTab(0);
    ref.read(libraryJumpTargetProvider.notifier).jumpToArtist(artistName);
    _close();
  }

  Widget _buildSheetGrabber(LirveloThemeTokens tokens) {
    return Center(
      child: Container(
        width: 36,
        height: 4,
        margin: const EdgeInsets.only(bottom: 12),
        decoration: BoxDecoration(
          color: tokens.borderColor.withValues(alpha: 0.9),
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }

  Widget _buildMenuGroup({
    required String title,
    required List<Widget> items,
    required LirveloThemeTokens tokens,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
          child: Text(
            title.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
              color: tokens.subtextColor,
            ),
          ),
        ),
        Material(
          color: tokens.elevatedSurfaceColor.withValues(alpha: 0.55),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(tokens.radiusMd),
            side: BorderSide(
              color: tokens.borderColor.withValues(alpha: 0.55),
              width: 0.75,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (int i = 0; i < items.length; i++) ...[
                if (i > 0)
                  Divider(
                    height: 1,
                    indent: 14,
                    endIndent: 14,
                    color: tokens.borderColor.withValues(alpha: 0.4),
                  ),
                items[i],
              ],
            ],
          ),
        ),
      ],
    );
  }

  void _showSleepTimerSheet(BuildContext context, AppStrings strings) {
    final timerController = ref.read(sleepTimerControllerProvider.notifier);
    showMotionBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Consumer(
          builder: (context, ref, _) {
            final isActive = ref.watch(
              sleepTimerControllerProvider.select((state) => state.isActive),
            );
            return ListView(
              shrinkWrap: true,
              children: [
                ListTile(title: Text(strings.sleepTimerTitle)),
                for (final mins in const [15, 30, 45, 60])
                  ListTile(
                    title: Text(strings.sleepMinutes(mins)),
                    onTap: () {
                      timerController.startTimer(mins);
                      Navigator.pop(context);
                    },
                  ),
                ListTile(
                  title: Text(strings.sleepCustom),
                  onTap: () {
                    Navigator.pop(context);
                    unawaited(_showCustomSleepTimer(strings));
                  },
                ),
                ListTile(
                  title: Text(strings.sleepEndOfTrack),
                  onTap: () {
                    timerController.setEndOfTrack();
                    Navigator.pop(context);
                  },
                ),
                if (isActive)
                  ListTile(
                    title: Text(
                      strings.cancelTimer,
                      style: const TextStyle(color: Colors.redAccent),
                    ),
                    onTap: () {
                      timerController.cancelTimer();
                      Navigator.pop(context);
                    },
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _showCustomSleepTimer(AppStrings strings) async {
    int? minutes;
    final selected = await showMotionDialog<int>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) {
          final valid = minutes != null && minutes! >= 1 && minutes! <= 240;
          return AlertDialog(
            title: Text(strings.sleepCustom),
            content: TextField(
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(labelText: strings.sleepCustomHint),
              onChanged: (value) =>
                  setState(() => minutes = int.tryParse(value)),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(strings.cancel),
              ),
              FilledButton(
                onPressed: valid ? () => Navigator.pop(context, minutes) : null,
                child: Text(strings.sleepStart),
              ),
            ],
          );
        },
      ),
    );
    if (mounted && selected != null) {
      ref.read(sleepTimerControllerProvider.notifier).startTimer(selected);
    }
  }

  String _formatFileSize(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '$bytes B';
  }

  void _showTrackInfoDialog(
    BuildContext context,
    rust_lib.Track track,
    AppStrings strings,
    LirveloThemeTokens tokens,
  ) {
    final durationStr = track.durationMs != null && track.durationMs! > 0
        ? '${track.durationMs! ~/ 60000}:${((track.durationMs! ~/ 1000) % 60).toString().padLeft(2, '0')}'
        : '-';
    final rows = <(String, String)>[
      (strings.fieldTitle, track.title),
      (
        strings.fieldArtist,
        track.artist?.isNotEmpty == true
            ? track.artist!
            : strings.unknownArtist,
      ),
      (
        strings.fieldAlbum,
        track.album?.isNotEmpty == true ? track.album! : strings.unknownAlbum,
      ),
      if (track.year != null) (strings.infoYear, '${track.year}'),
      (strings.infoDuration, durationStr),
      if (track.format != null && track.format!.isNotEmpty)
        (strings.infoFormat, track.format!),
      if (track.bitrate != null && track.bitrate! > 0)
        (strings.infoBitrate, '${track.bitrate} kbps'),
      if (track.sampleRate != null && track.sampleRate! > 0)
        (
          strings.infoSampleRate,
          '${(track.sampleRate! / 1000).toStringAsFixed(1)} kHz',
        ),
      if (track.bitDepth != null && track.bitDepth! > 0)
        (strings.infoBitDepth, '${track.bitDepth}-bit'),
      if (track.channels != null && track.channels! > 0)
        (strings.infoChannels, '${track.channels} ch'),
      if (track.fileSize != null && track.fileSize! > 0)
        (strings.infoFileSize, _formatFileSize(track.fileSize!.toInt())),
      if (track.replaygainTrackGain != null)
        (
          strings.infoReplayGain,
          '${track.replaygainTrackGain!.toStringAsFixed(2)} dB',
        ),
      if (track.replaygainAlbumGain != null)
        (
          strings.infoReplayGainAlbum,
          '${track.replaygainAlbumGain!.toStringAsFixed(2)} dB',
        ),
      if (track.replaygainTrackPeak != null)
        (
          strings.infoReplayGainPeak,
          track.replaygainTrackPeak!.toStringAsFixed(4),
        ),
    ];

    showMotionBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: tokens.surfaceColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(tokens.radiusLg),
        ),
      ),
      builder: (sheetContext) => SafeArea(
        child: FractionallySizedBox(
          heightFactor: 0.62,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                child: Column(
                  children: [
                    _buildSheetGrabber(tokens),
                    Row(
                      children: [
                        Icon(
                          Icons.graphic_eq_rounded,
                          size: 20,
                          color: tokens.accentColor,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            strings.menuTrackInfo,
                            style: tokens.displayStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: tokens.textColor,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: Icon(
                            Icons.close_rounded,
                            color: tokens.subtextColor,
                          ),
                          onPressed: () => Navigator.pop(sheetContext),
                          tooltip: strings.close,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        color: tokens.elevatedSurfaceColor,
                        borderRadius: BorderRadius.circular(tokens.radiusMd),
                        border: Border.all(
                          color: tokens.borderColor.withValues(alpha: 0.7),
                          width: 0.75,
                        ),
                      ),
                      child: Column(
                        children: [
                          for (int i = 0; i < rows.length; i++) ...[
                            if (i > 0)
                              Divider(
                                height: 1,
                                thickness: 0.5,
                                color: tokens.borderColor.withValues(
                                  alpha: 0.5,
                                ),
                              ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SizedBox(
                                    width: 120,
                                    child: Text(
                                      rows[i].$1,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: tokens.subtextColor,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      rows[i].$2,
                                      textAlign: TextAlign.end,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500,
                                        fontFeatures: kTabularFigures,
                                        color: tokens.textColor,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                      decoration: BoxDecoration(
                        color: tokens.elevatedSurfaceColor,
                        borderRadius: BorderRadius.circular(tokens.radiusMd),
                        border: Border.all(
                          color: tokens.borderColor.withValues(alpha: 0.7),
                          width: 0.75,
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  strings.infoPath,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: tokens.subtextColor,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  track.path,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: tokens.textColor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            key: const Key('audio_info_copy_path_btn'),
                            icon: Icon(
                              Icons.copy_rounded,
                              size: 19,
                              color: tokens.accentColor,
                            ),
                            tooltip: strings.copyPathTooltip,
                            onPressed: () {
                              unawaited(
                                Clipboard.setData(
                                  ClipboardData(text: track.path),
                                ),
                              );
                              LirveloToast.show(
                                ToastMessage(content: Text(strings.pathCopied)),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showQueueSheet(BuildContext parentContext, AppStrings strings) {
    if (!parentContext.mounted) return;
    final tokens = LirveloThemeTokens.of(parentContext);

    showMotionBottomSheet<void>(
      context: parentContext,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) {
        return Consumer(
          builder: (context, sheetRef, _) {
            final queue = sheetRef.watch(
              playbackControllerProvider.select(
                (s) => s.value?.queue ?? const <rust_lib.Track>[],
              ),
            );
            final currentIdx = sheetRef.watch(
              playbackControllerProvider.select(
                (s) => s.value?.currentIndex ?? 0,
              ),
            );
            final controller = sheetRef.read(
              playbackControllerProvider.notifier,
            );

            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildSheetGrabber(tokens),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            '${strings.menuQueue} (${queue.length})',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: tokens.displayStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                              color: tokens.textColor,
                            ),
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.close_rounded, size: 20),
                          onPressed: () => Navigator.pop(context),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (queue.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 32),
                        child: Center(
                          child: Text(
                            strings.noTrackSelected,
                            style: TextStyle(color: tokens.subtextColor),
                          ),
                        ),
                      )
                    else
                      Flexible(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 360),
                          child: ReorderableListView.builder(
                            buildDefaultDragHandles: false,
                            itemCount: queue.length,
                            onReorderStart: (_) =>
                                HapticFeedback.selectionClick(),
                            onReorderItem: (oldIndex, newIndex) {
                              controller.reorderQueue(oldIndex, newIndex);
                            },
                            itemBuilder: (context, index) {
                              final item = queue[index];
                              final isCurrent = index == currentIdx;

                              return Padding(
                                key: ValueKey('queue_item_${item.id}_$index'),
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Material(
                                  color: isCurrent
                                      ? tokens.accentColor.withValues(
                                          alpha: 0.12,
                                        )
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(10),
                                  clipBehavior: Clip.antiAlias,
                                  child: ListTile(
                                    dense: true,
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2,
                                    ),
                                    onTap: () => controller.skipTo(index),
                                    leading: ArtworkThumbnail(
                                      coverPath: item.coverPath,
                                      sleeveName:
                                          defaultTargetPlatform ==
                                              TargetPlatform.android
                                          ? ArtworkThumbnail.sleeveFor(
                                              item.album,
                                              item.title,
                                            )
                                          : null,
                                      size: 44,
                                      tokens: tokens,
                                      radius: 8,
                                      cacheWidth: 128,
                                    ),
                                    title: Row(
                                      children: [
                                        if (isCurrent) ...[
                                          Icon(
                                            Icons.equalizer_rounded,
                                            size: 15,
                                            color: tokens.accentColor,
                                          ),
                                          const SizedBox(width: 5),
                                        ],
                                        Expanded(
                                          child: Text(
                                            item.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: isCurrent
                                                  ? tokens.accentColor
                                                  : tokens.textColor,
                                              fontWeight: isCurrent
                                                  ? FontWeight.w600
                                                  : FontWeight.w500,
                                              fontSize: 14,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    subtitle: Text(
                                      item.artist?.isNotEmpty == true
                                          ? item.artist!
                                          : strings.unknownArtist,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: tokens.subtextColor,
                                        fontSize: 12,
                                      ),
                                    ),
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconButton(
                                          visualDensity: VisualDensity.compact,
                                          icon: Icon(
                                            Icons.close_rounded,
                                            size: 18,
                                            color: tokens.subtextColor,
                                          ),
                                          onPressed: () =>
                                              controller.removeFromQueue(index),
                                        ),
                                        ReorderableDragStartListener(
                                          index: index,
                                          child: SizedBox.square(
                                            dimension: 40,
                                            child: ColoredBox(
                                              color: Colors.transparent,
                                              child: Icon(
                                                Icons.drag_handle_rounded,
                                                size: 20,
                                                color: tokens.subtextColor,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showMoreMenu(
    BuildContext parentContext,
    AppStrings strings,
    LirveloThemeTokens tokens,
  ) {
    if (!parentContext.mounted) return;
    final activeTrack = ref
        .read(playbackControllerProvider)
        .value
        ?.currentTrack;

    showMotionBottomSheet<void>(
      context: parentContext,
      isScrollControlled: true,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(tokens.radiusLg),
        ),
      ),
      builder: (sheetContext) {
        final headerArtist = activeTrack?.artist?.trim().isNotEmpty == true
            ? activeTrack!.artist!.trim()
            : strings.unknownArtist;
        final headerAlbum = activeTrack?.album?.trim().isNotEmpty == true
            ? activeTrack!.album!.trim()
            : strings.unknownAlbum;

        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildSheetGrabber(tokens),
                if (activeTrack != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 2, 4, 14),
                    child: Row(
                      children: [
                        ArtworkThumbnail(
                          coverPath: activeTrack.coverPath,
                          sleeveName:
                              defaultTargetPlatform == TargetPlatform.android
                              ? ArtworkThumbnail.sleeveFor(
                                  activeTrack.album,
                                  activeTrack.title,
                                )
                              : null,
                          size: 48,
                          tokens: tokens,
                          radius: 10,
                          cacheWidth: 128,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                activeTrack.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: tokens.displayStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.textColor,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '$headerArtist · $headerAlbum',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: tokens.subtextColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                _buildMenuGroup(
                  title: strings.moreMenuGroupLibrary,
                  tokens: tokens,
                  items: [
                    if (activeTrack != null) ...[
                      ListTile(
                        key: const Key('now_playing_menu_add_playlist'),
                        dense: true,
                        leading: const Icon(Icons.playlist_add_rounded),
                        title: Text(strings.addToPlaylist),
                        onTap: () {
                          Navigator.pop(sheetContext);
                          if (mounted) {
                            unawaited(
                              showAddToPlaylistSheet(
                                context,
                                tracks: [activeTrack],
                              ),
                            );
                          }
                        },
                      ),
                      ListTile(
                        key: const Key('now_playing_menu_go_album'),
                        dense: true,
                        leading: const Icon(Icons.album_rounded),
                        title: Text(strings.goToAlbum),
                        onTap: () {
                          Navigator.pop(sheetContext);
                          _navigateToAlbum(activeTrack, strings);
                        },
                      ),
                      ListTile(
                        key: const Key('now_playing_menu_go_artist'),
                        dense: true,
                        leading: const Icon(Icons.person_rounded),
                        title: Text(strings.goToArtist),
                        onTap: () {
                          Navigator.pop(sheetContext);
                          _navigateToArtist(activeTrack, strings);
                        },
                      ),
                    ],
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.queue_music_rounded),
                      title: Text(strings.menuQueue),
                      onTap: () {
                        Navigator.pop(sheetContext);
                        if (mounted) _showQueueSheet(context, strings);
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _buildMenuGroup(
                  title: strings.moreMenuGroupAudio,
                  tokens: tokens,
                  items: [
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.graphic_eq_rounded),
                      title: Text(strings.equalizerTitle),
                      onTap: () {
                        Navigator.pop(sheetContext);
                        if (!mounted) return;
                        showEqualizerSheet(context);
                      },
                    ),
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.access_time_rounded),
                      title: Text(strings.menuSleepTimer),
                      trailing: _SleepTimerBadge(
                        strings: strings,
                        tokens: tokens,
                      ),
                      onTap: () {
                        Navigator.pop(sheetContext);
                        if (mounted) _showSleepTimerSheet(context, strings);
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _buildMenuGroup(
                  title: strings.moreMenuGroupTrack,
                  tokens: tokens,
                  items: [
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.edit_note_rounded),
                      title: Text(strings.editMetadataTitle),
                      onTap: () async {
                        Navigator.pop(sheetContext);
                        if (!mounted) return;
                        final track = ref
                            .read(playbackControllerProvider)
                            .value
                            ?.currentTrack;
                        if (track != null) {
                          final updated =
                              await showMotionDialog<rust_lib.Track>(
                                context: context,
                                builder: (dialogContext) =>
                                    MetadataEditorDialog(track: track),
                              );
                          if (updated != null && mounted) {
                            ref.invalidate(libraryProvider);
                            LirveloToast.show(
                              ToastMessage(
                                content: Text(strings.metadataUpdated),
                              ),
                            );
                          }
                        }
                      },
                    ),
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.info_outline_rounded),
                      title: Text(strings.menuTrackInfo),
                      onTap: () {
                        Navigator.pop(sheetContext);
                        if (!mounted) return;
                        final track = ref
                            .read(playbackControllerProvider)
                            .value
                            ?.currentTrack;
                        if (track != null) {
                          _showTrackInfoDialog(context, track, strings, tokens);
                        }
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(libraryRefreshProvider.select((event) => event.backup), (_, _) {
      final id = ref.read(playbackControllerProvider).value?.currentTrack?.id;
      if (id != null) {
        _favoriteChanges++;
        unawaited(_checkFavorite(id.toInt(), refresh: true));
      }
    });
    final track = ref.watch(
      playbackControllerProvider.select((s) => s.value?.currentTrack),
    );
    final isPlaying = ref.watch(
      playbackControllerProvider.select((s) => s.value?.isPlaying ?? false),
    );
    final isLoading = ref.watch(
      playbackControllerProvider.select((s) => s.value?.isLoading ?? false),
    );
    final isShuffleEnabled = ref.watch(
      playbackControllerProvider.select(
        (s) => s.value?.isShuffleEnabled ?? false,
      ),
    );
    final repeatMode = ref.watch(
      playbackControllerProvider.select(
        (s) => s.value?.repeatMode ?? RepeatMode.off,
      ),
    );
    final volume = ref.watch(
      playbackControllerProvider.select((s) => s.value?.volume ?? 1.0),
    );
    final isMuted = ref.watch(
      playbackControllerProvider.select((s) => s.value?.isMuted ?? false),
    );
    final errorMessage = ref.watch(
      playbackControllerProvider.select((s) => s.value?.errorMessage),
    );

    final controller = ref.read(playbackControllerProvider.notifier);
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);
    final isForeground = ref.watch(appForegroundProvider);

    final title = track?.title ?? strings.noTrackSelected;
    final artist = (track?.artist != null && track!.artist!.isNotEmpty)
        ? track.artist!
        : strings.unknownArtist;
    final album = (track?.album != null && track!.album!.isNotEmpty)
        ? track.album!
        : strings.unknownAlbum;
    final coverPath = track?.coverPath;

    if (track != null) {
      unawaited(_checkFavorite(track.id.toInt()));
    }

    final effect = ref.watch(
      appSettingsProvider.select((s) => s.nowPlayingBgEffect),
    );
    final showGlow =
        tokens.useDynamicCoverGlow && effect != NowPlayingBgEffect.off;
    final revision = showGlow && coverPath != null && coverPath.isNotEmpty
        ? (coverPath, track?.fileModified)
        : null;
    if (revision != _lastCoverRevision && (isForeground || revision == null)) {
      _lastCoverRevision = revision;
      final generation = ++_coverGeneration;
      if (revision == null) {
        _dynamicGlowColor = null;
      } else {
        albumAmbientColor(revision).then((color) {
          if (mounted && generation == _coverGeneration) {
            setState(() => _dynamicGlowColor = color);
          }
        });
      }
    }

    final hasGlow =
        showGlow &&
        _dynamicGlowColor != null &&
        _dynamicGlowColor != Colors.transparent;
    final glowColor = hasGlow ? _dynamicGlowColor! : tokens.accentColor;

    final formatInfo = [
      if (track?.format != null && track!.format!.isNotEmpty) track.format,
      if (track?.sampleRate != null && track!.sampleRate! > 0)
        '${(track.sampleRate! / 1000).toStringAsFixed(1)} kHz',
      if (track?.bitDepth != null && track!.bitDepth! > 0)
        '${track.bitDepth}-bit',
    ].join(' • ');

    return RepaintBoundary(
      child: Container(
        color: tokens.backgroundColor,
        child: Stack(
          children: [
            if (showGlow)
              Positioned.fill(
                child: RepaintBoundary(
                  child: AlbumAmbientBackground(
                    rich: effect == NowPlayingBgEffect.rich,
                    color: glowColor,
                    hasGlow: hasGlow,
                  ),
                ),
              ),
            Scaffold(
              backgroundColor: Colors.transparent,
              body: SafeArea(
                child: Column(
                  children: [
                    _buildTopBar(context, strings, tokens),
                    if (errorMessage != null)
                      _buildErrorBanner(errorMessage, controller, tokens),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          if (defaultTargetPlatform == TargetPlatform.windows &&
                              constraints.maxWidth >= 860) {
                            return _buildDesktopBody(
                              constraints: constraints,
                              coverPath: coverPath,
                              title: title,
                              artist: artist,
                              album: album,
                              formatInfo: formatInfo,
                              track: track,
                              isPlaying: isPlaying,
                              isLoading: isLoading,
                              isShuffleEnabled: isShuffleEnabled,
                              repeatMode: repeatMode,
                              volume: volume,
                              isMuted: isMuted,
                              isForeground: isForeground,
                              controller: controller,
                              strings: strings,
                              tokens: tokens,
                            );
                          }
                          final isLandscape =
                              constraints.maxWidth > constraints.maxHeight &&
                              constraints.maxWidth >= 560;
                          if (isLandscape) {
                            return _buildLandscapeBody(
                              constraints: constraints,
                              coverPath: coverPath,
                              title: title,
                              artist: artist,
                              album: album,
                              formatInfo: formatInfo,
                              track: track,
                              isPlaying: isPlaying,
                              isLoading: isLoading,
                              isShuffleEnabled: isShuffleEnabled,
                              repeatMode: repeatMode,
                              volume: volume,
                              isMuted: isMuted,
                              isForeground: isForeground,
                              controller: controller,
                              strings: strings,
                              tokens: tokens,
                            );
                          }
                          return _buildPortraitBody(
                            constraints: constraints,
                            coverPath: coverPath,
                            title: title,
                            artist: artist,
                            album: album,
                            formatInfo: formatInfo,
                            track: track,
                            isPlaying: isPlaying,
                            isLoading: isLoading,
                            isShuffleEnabled: isShuffleEnabled,
                            repeatMode: repeatMode,
                            volume: volume,
                            isMuted: isMuted,
                            isForeground: isForeground,
                            controller: controller,
                            strings: strings,
                            tokens: tokens,
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(
    BuildContext context,
    AppStrings strings,
    LirveloThemeTokens tokens,
  ) {
    return GestureDetector(
      key: const Key('now_playing_dismiss_handle'),
      behavior: HitTestBehavior.translucent,
      dragStartBehavior: DragStartBehavior.down,
      onVerticalDragStart: _startDrag,
      onVerticalDragUpdate: _updateDrag,
      onVerticalDragEnd: _endDrag,
      onVerticalDragCancel: widget.onDragCancel,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            IconButton(
              icon: Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 28,
                color: tokens.textColor,
              ),
              onPressed: _close,
            ),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Container(
                  decoration: BoxDecoration(
                    color: tokens.surfaceColor,
                    borderRadius: BorderRadius.circular(tokens.radiusPill),
                    border: Border.all(
                      color: tokens.borderColor.withValues(alpha: 0.6),
                      width: 0.75,
                    ),
                  ),
                  padding: const EdgeInsets.all(3),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildTabPill(
                        label: strings.coverTab,
                        selected: _topTab == 0,
                        tokens: tokens,
                        onTap: () => _selectTopTab(0),
                      ),
                      _buildTabPill(
                        label: strings.lyricsTab,
                        selected: _topTab == 1,
                        tokens: tokens,
                        onTap: () => _selectTopTab(1),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            IconButton(
              icon: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.timer_outlined, color: tokens.textColor),
                  _SleepTimerBadge(
                    key: const Key('sleep_timer_badge'),
                    strings: strings,
                    tokens: tokens,
                  ),
                ],
              ),
              onPressed: () => _showSleepTimerSheet(context, strings),
              tooltip: strings.menuSleepTimer,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabPill({
    required String label,
    required bool selected,
    required LirveloThemeTokens tokens,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: MotionSelectionSurface(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? tokens.accentColor : Colors.transparent,
          borderRadius: BorderRadius.circular(tokens.radiusPill),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: selected ? tokens.onAccentColor : tokens.subtextColor,
          ),
        ),
      ),
    );
  }

  Widget _buildErrorBanner(
    String message,
    PlaybackController controller,
    LirveloThemeTokens tokens,
  ) {
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.error.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: Theme.of(context).colorScheme.error.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.error_outline_rounded,
            size: 18,
            color: Theme.of(context).colorScheme.error,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: tokens.textColor),
            ),
          ),
          IconButton(
            constraints: const BoxConstraints(),
            padding: EdgeInsets.zero,
            icon: Icon(
              Icons.close_rounded,
              size: 16,
              color: tokens.subtextColor,
            ),
            onPressed: controller.clearError,
          ),
        ],
      ),
    );
  }

  Widget _buildArtworkOrLyrics({
    required double artworkSize,
    required String? coverPath,
    required int cacheRevision,
    required bool isPlaying,
    required PlaybackController controller,
    required LirveloThemeTokens tokens,
  }) {
    if (_topTab == 1) {
      return const SyncedLyricsView();
    }
    final motion = LirveloMotionSpec.of(context);
    return Center(
      child: GestureDetector(
        key: const Key('now_playing_cover_swipe_area'),
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onVerticalDragStart: _startDrag,
        onVerticalDragUpdate: _updateDrag,
        onVerticalDragEnd: _endDrag,
        onVerticalDragCancel: widget.onDragCancel,
        onHorizontalDragStart: (_) => _artworkDragDx = 0.0,
        onHorizontalDragUpdate: (details) {
          setState(() {
            _artworkDragDx += details.delta.dx;
          });
        },
        onHorizontalDragCancel: () {
          if (_artworkDragDx != 0.0) {
            setState(() => _artworkDragDx = 0.0);
          }
        },
        onHorizontalDragEnd: (details) {
          final dx = _artworkDragDx;
          final velocity = details.primaryVelocity ?? 0.0;
          if (_artworkDragDx != 0.0) {
            setState(() => _artworkDragDx = 0.0);
          }
          if (dx < -48 || velocity < -180) {
            HapticFeedback.selectionClick();
            controller.next();
          } else if (dx > 48 || velocity > 180) {
            HapticFeedback.selectionClick();
            controller.previous();
          }
        },
        child: Transform.translate(
          offset: Offset(
            motion.spatialMotionEnabled
                ? (_artworkDragDx * 0.28).clamp(-36.0, 36.0)
                : 0,
            0,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final available = math.min(
                artworkSize,
                math.min(constraints.maxWidth, constraints.maxHeight),
              );
              final showRecord =
                  defaultTargetPlatform == TargetPlatform.android &&
                  available >= 180;
              final size = showRecord ? available * .86 : available;
              final duration = motion.spatialMotionEnabled
                  ? motion.durationControl
                  : Duration.zero;
              final cover = AnimatedScale(
                scale: motion.spatialMotionEnabled && !isPlaying ? .95 : 1,
                duration: duration,
                curve: LirveloMotionSpec.curveStandard,
                child: widget.artworkAnchor != null
                    ? SizedBox.square(
                        key: widget.artworkAnchor,
                        dimension: size,
                      )
                    : PlayerArtwork(
                        cacheRevision: cacheRevision,
                        coverPath: coverPath,
                        size: size,
                        tokens: tokens,
                        radius: tokens.radiusLg,
                        cacheWidth: 720,
                      ),
              );
              if (!showRecord) return cover;
              return SizedBox(
                width: available,
                height: size,
                child: MotionTween<double>(
                  tween: Tween(end: isPlaying ? 1.0 : 0.0),
                  duration: duration,
                  curve: LirveloMotionSpec.curveStandard,
                  child: cover,
                  builder: (_, progress, child) {
                    widget.onArtworkLayoutChanged?.call();
                    return Stack(
                      children: [
                        Align(
                          alignment: Alignment(progress, 0),
                          child: RecordPrint(
                            size: size * .94,
                            label: tokens.accentColor,
                          ),
                        ),
                        Align(alignment: Alignment(-progress, 0), child: child),
                      ],
                    );
                  },
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildPortraitBody({
    required BoxConstraints constraints,
    required String? coverPath,
    required String title,
    required String artist,
    required String album,
    required String formatInfo,
    required rust_lib.Track? track,
    required bool isPlaying,
    required bool isLoading,
    required bool isShuffleEnabled,
    required RepeatMode repeatMode,
    required double volume,
    required bool isMuted,
    required bool isForeground,
    required PlaybackController controller,
    required AppStrings strings,
    required LirveloThemeTokens tokens,
  }) {
    final artworkSize = math
        .min(constraints.maxWidth - 48, constraints.maxHeight * .54)
        .clamp(120.0, 440.0);

    return Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: _buildArtworkOrLyrics(
              artworkSize: artworkSize,
              coverPath: coverPath,
              cacheRevision: track?.fileModified.toInt() ?? 0,
              isPlaying: isPlaying,
              controller: controller,
              tokens: tokens,
            ),
          ),
        ),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: math.max(
              0.0,
              constraints.maxHeight -
                  math.min(140.0, constraints.maxHeight * .34),
            ),
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildTrackMetaRow(
                  title: title,
                  artist: artist,
                  album: album,
                  track: track,
                  isForeground: isForeground,
                  strings: strings,
                  tokens: tokens,
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                  child: RepaintBoundary(child: IsolatedSeekBar()),
                ),
                _buildTransportRow(
                  isPlaying: isPlaying,
                  isLoading: isLoading,
                  isShuffleEnabled: isShuffleEnabled,
                  repeatMode: repeatMode,
                  controller: controller,
                  strings: strings,
                  tokens: tokens,
                ),
                _buildVolumeRow(
                  volume: volume,
                  isMuted: isMuted,
                  controller: controller,
                  strings: strings,
                  tokens: tokens,
                ),
                if (formatInfo.isNotEmpty && tokens.showFormatBadges)
                  _buildFormatBadge(formatInfo, tokens),
                const SizedBox(height: 4),
                _buildSwipeUpHint(strings, tokens),
                const SizedBox(height: 10),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSwipeUpHint(AppStrings strings, LirveloThemeTokens tokens) {
    double localDy = 0.0;

    return GestureDetector(
      key: const Key('now_playing_swipe_up_hint'),
      behavior: HitTestBehavior.opaque,
      onTap: () => _showQueueSheet(context, strings),
      onVerticalDragStart: (_) => localDy = 0.0,
      onVerticalDragUpdate: (d) => localDy += d.delta.dy,
      onVerticalDragEnd: (d) {
        final velocity = d.primaryVelocity ?? 0.0;
        if (localDy < -24 || velocity < -200) {
          _triggerSwipeUpAction(strings);
        }
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: tokens.surfaceColor.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(tokens.radiusPill),
            border: Border.all(
              color: tokens.borderColor.withValues(alpha: 0.65),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.keyboard_arrow_up_rounded,
                size: 16,
                color: tokens.subtextColor,
              ),
              const SizedBox(width: 4),
              Text(
                strings.nowPlayingSwipeUpShortQueue,
                style: tokens.bodyStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: tokens.subtextColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopBody({
    required BoxConstraints constraints,
    required String? coverPath,
    required String title,
    required String artist,
    required String album,
    required String formatInfo,
    required rust_lib.Track? track,
    required bool isPlaying,
    required bool isLoading,
    required bool isShuffleEnabled,
    required RepeatMode repeatMode,
    required double volume,
    required bool isMuted,
    required bool isForeground,
    required PlaybackController controller,
    required AppStrings strings,
    required LirveloThemeTokens tokens,
  }) {
    final artworkSize = math
        .min(constraints.maxWidth * 0.30, constraints.maxHeight * 0.44)
        .clamp(200.0, 360.0);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1200),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(32, 8, 32, 24),
          child: Row(
            children: [
              Expanded(
                flex: 5,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Center(
                        child: SizedBox.square(
                          dimension: artworkSize,
                          child: widget.artworkAnchor != null
                              ? SizedBox.square(
                                  key: widget.artworkAnchor,
                                  dimension: artworkSize,
                                )
                              : PlayerArtwork(
                                  cacheRevision:
                                      track?.fileModified.toInt() ?? 0,
                                  coverPath: coverPath,
                                  size: artworkSize,
                                  tokens: tokens,
                                  radius: tokens.radiusLg,
                                  cacheWidth: 720,
                                ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    _buildTrackMetaRow(
                      title: title,
                      artist: artist,
                      album: album,
                      track: track,
                      isForeground: isForeground,
                      strings: strings,
                      tokens: tokens,
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 4,
                      ),
                      child: RepaintBoundary(child: IsolatedSeekBar()),
                    ),
                    _buildTransportRow(
                      isPlaying: isPlaying,
                      isLoading: isLoading,
                      isShuffleEnabled: isShuffleEnabled,
                      repeatMode: repeatMode,
                      controller: controller,
                      strings: strings,
                      tokens: tokens,
                    ),
                    _buildVolumeRow(
                      volume: volume,
                      isMuted: isMuted,
                      controller: controller,
                      strings: strings,
                      tokens: tokens,
                    ),
                    if (formatInfo.isNotEmpty && tokens.showFormatBadges)
                      _buildFormatBadge(formatInfo, tokens),
                  ],
                ),
              ),
              const SizedBox(width: 28),
              Expanded(
                flex: 6,
                child: Container(
                  decoration: BoxDecoration(
                    color: tokens.surfaceColor.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(tokens.cardRadius),
                    border: Border.all(
                      color: tokens.borderColor.withValues(alpha: 0.7),
                    ),
                  ),
                  padding: const EdgeInsets.all(16),
                  child: const SyncedLyricsView(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLandscapeBody({
    required BoxConstraints constraints,
    required String? coverPath,
    required String title,
    required String artist,
    required String album,
    required String formatInfo,
    required rust_lib.Track? track,
    required bool isPlaying,
    required bool isLoading,
    required bool isShuffleEnabled,
    required RepeatMode repeatMode,
    required double volume,
    required bool isMuted,
    required bool isForeground,
    required PlaybackController controller,
    required AppStrings strings,
    required LirveloThemeTokens tokens,
  }) {
    final artworkSize = math
        .min(constraints.maxWidth * 0.36, constraints.maxHeight - 32)
        .clamp(140.0, 260.0);

    return Row(
      children: [
        Expanded(
          flex: 5,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: _buildArtworkOrLyrics(
              artworkSize: artworkSize,
              coverPath: coverPath,
              cacheRevision: track?.fileModified.toInt() ?? 0,
              isPlaying: isPlaying,
              controller: controller,
              tokens: tokens,
            ),
          ),
        ),
        Expanded(
          flex: 6,
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _buildTrackMetaRow(
                  title: title,
                  artist: artist,
                  album: album,
                  track: track,
                  isForeground: isForeground,
                  strings: strings,
                  tokens: tokens,
                ),
                const SizedBox(height: 4),
                const RepaintBoundary(child: IsolatedSeekBar()),
                _buildTransportRow(
                  isPlaying: isPlaying,
                  isLoading: isLoading,
                  isShuffleEnabled: isShuffleEnabled,
                  repeatMode: repeatMode,
                  controller: controller,
                  strings: strings,
                  tokens: tokens,
                ),
                _buildVolumeRow(
                  volume: volume,
                  isMuted: isMuted,
                  controller: controller,
                  strings: strings,
                  tokens: tokens,
                ),
                if (formatInfo.isNotEmpty && tokens.showFormatBadges)
                  _buildFormatBadge(formatInfo, tokens),
                const SizedBox(height: 4),
                _buildSwipeUpHint(strings, tokens),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTrackMetaRow({
    required String title,
    required String artist,
    required String album,
    required rust_lib.Track? track,
    required bool isForeground,
    required AppStrings strings,
    required LirveloThemeTokens tokens,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                MarqueeTitleText(
                  text: title,
                  enabled: !tokens.reduceMotion && isForeground,
                  style: tokens.displayStyle(
                    fontSize: defaultTargetPlatform == TargetPlatform.android
                        ? 24
                        : 20,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.5,
                    color: tokens.textColor,
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Flexible(
                      child: InkWell(
                        key: const Key('now_playing_artist_tap'),
                        borderRadius: BorderRadius.circular(6),
                        onTap: track != null
                            ? () => _navigateToArtist(track, strings)
                            : null,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(
                            artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                              color: tokens.subtextColor,
                            ),
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text(
                        '•',
                        style: TextStyle(
                          fontSize: 13.5,
                          color: tokens.subtextColor.withValues(alpha: 0.7),
                        ),
                      ),
                    ),
                    Flexible(
                      child: InkWell(
                        key: const Key('now_playing_album_tap'),
                        borderRadius: BorderRadius.circular(6),
                        onTap: track != null
                            ? () => _navigateToAlbum(track, strings)
                            : null,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(
                            album,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              color: tokens.subtextColor,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          PlaybackMotion(
            key: ValueKey(track?.id),
            favorite: _isFavorite,
            child: IconButton(
              icon: Icon(
                _isFavorite
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                color: _isFavorite ? tokens.accentColor : tokens.subtextColor,
              ),
              onPressed: track != null
                  ? () => _toggleFavorite(track.id.toInt())
                  : null,
              tooltip: strings.tooltipFavorite,
            ),
          ),
          IconButton(
            icon: Icon(Icons.more_vert_rounded, color: tokens.textColor),
            onPressed: () => _showMoreMenu(context, strings, tokens),
            tooltip: strings.tooltipMore,
          ),
        ],
      ),
    );
  }

  Widget _buildTransportRow({
    required bool isPlaying,
    required bool isLoading,
    required bool isShuffleEnabled,
    required RepeatMode repeatMode,
    required PlaybackController controller,
    required AppStrings strings,
    required LirveloThemeTokens tokens,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // The landscape column can be much narrower than the device.
        final width = constraints.maxWidth;
        final inset = ((width - 260) / 2).clamp(0.0, 20.0);
        final playWidth = (width - inset * 2 - 200).clamp(48.0, 88.0);
        return Padding(
          padding: EdgeInsets.symmetric(horizontal: inset, vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              IconButton(
                icon: Icon(
                  Icons.shuffle_rounded,
                  color: isShuffleEnabled
                      ? tokens.accentColor
                      : tokens.subtextColor.withValues(alpha: 0.55),
                ),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  controller.toggleShuffle();
                },
                tooltip: strings.tooltipShuffle,
              ),
              IconButton(
                icon: Icon(
                  Icons.skip_previous_rounded,
                  size: 34,
                  color: tokens.textColor,
                ),
                onPressed: () {
                  HapticFeedback.lightImpact();
                  controller.previous();
                },
                tooltip: strings.tooltipPrevious,
              ),
              Container(
                width: defaultTargetPlatform == TargetPlatform.android
                    ? playWidth
                    : 60,
                height: 60,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(30),
                  color: tokens.accentColor,
                ),
                child: isLoading
                    ? Padding(
                        padding: const EdgeInsets.all(16),
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          color: tokens.onAccentColor,
                        ),
                      )
                    : PlaybackMotion(
                        child: IconButton(
                          iconSize: 34,
                          icon: PlayPauseIcon(
                            playing: isPlaying,
                            color: tokens.onAccentColor,
                          ),
                          onPressed: () {
                            HapticFeedback.lightImpact();
                            controller.togglePlayPause();
                          },
                          tooltip: isPlaying
                              ? strings.tooltipPause
                              : strings.tooltipPlay,
                        ),
                      ),
              ),
              IconButton(
                icon: Icon(
                  Icons.skip_next_rounded,
                  size: 34,
                  color: tokens.textColor,
                ),
                onPressed: () {
                  HapticFeedback.lightImpact();
                  controller.next();
                },
                tooltip: strings.tooltipNext,
              ),
              IconButton(
                icon: Icon(
                  repeatMode == RepeatMode.one
                      ? Icons.repeat_one_rounded
                      : Icons.repeat_rounded,
                  color: repeatMode != RepeatMode.off
                      ? tokens.accentColor
                      : tokens.subtextColor.withValues(alpha: 0.55),
                ),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  controller.toggleRepeat();
                },
                tooltip: strings.tooltipRepeat,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildVolumeRow({
    required double volume,
    required bool isMuted,
    required PlaybackController controller,
    required AppStrings strings,
    required LirveloThemeTokens tokens,
  }) {
    final effectiveDisplay = isMuted ? 0.0 : volume;
    final volumeIcon = isMuted || effectiveDisplay == 0
        ? Icons.volume_off_rounded
        : (effectiveDisplay < 0.5
              ? Icons.volume_down_rounded
              : Icons.volume_up_rounded);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 2),
      child: Row(
        children: [
          IconButton(
            iconSize: 20,
            visualDensity: VisualDensity.compact,
            icon: Icon(
              volumeIcon,
              color: isMuted ? tokens.accentColor : tokens.subtextColor,
            ),
            onPressed: controller.toggleMute,
            tooltip: isMuted ? strings.tooltipUnmute : strings.tooltipMute,
          ),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 2.5,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                activeTrackColor: tokens.accentColor.withValues(alpha: 0.85),
                inactiveTrackColor: tokens.subtextColor.withValues(alpha: 0.22),
                thumbColor: tokens.accentColor,
              ),
              child: Slider(
                value: effectiveDisplay.clamp(0.0, 1.0),
                min: 0.0,
                max: 1.0,
                onChanged: controller.setVolume,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFormatBadge(String formatInfo, LirveloThemeTokens tokens) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: tokens.surfaceColor,
          borderRadius: BorderRadius.circular(tokens.radiusSm),
          border: Border.all(
            color: tokens.borderColor.withValues(alpha: 0.6),
            width: 0.75,
          ),
        ),
        child: Text(
          formatInfo,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            fontFeatures: kTabularFigures,
            color: tokens.subtextColor,
          ),
        ),
      ),
    );
  }
}

class AlbumAmbientBackground extends StatelessWidget {
  const AlbumAmbientBackground({
    super.key,
    required this.color,
    required this.hasGlow,
    this.rich = false,
  });

  final Color color;
  final bool hasGlow;
  final bool rich;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    final motion = LirveloMotionSpec.of(context);
    return MotionTween<Decoration>(
      duration: motion.fadeDuration(motion.durationAmbient),
      curve: LirveloMotionSpec.curveStandard,
      builder: (_, decoration, _) => DecoratedBox(decoration: decoration),
      tween: DecorationTween(
        end: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0, -.35),
            radius: 1.15,
            colors: [
              Color.alphaBlend(
                color.withValues(
                  alpha: hasGlow
                      ? (tokens.isLight
                            ? (rich ? .30 : .18)
                            : (rich ? .46 : .28))
                      : 0,
                ),
                tokens.backgroundColor,
              ),
              tokens.backgroundColor,
              tokens.backgroundColor,
            ],
            stops: const [0, .6, 1],
          ),
        ),
      ),
    );
  }
}

class MarqueeTitleText extends StatefulWidget {
  const MarqueeTitleText({
    super.key,
    required this.text,
    required this.style,
    this.enabled = true,
  });

  final String text;
  final TextStyle style;
  final bool enabled;

  @override
  State<MarqueeTitleText> createState() => _MarqueeTitleTextState();
}

class _MarqueeTitleTextState extends State<MarqueeTitleText>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    animationBehavior: LirveloMotionSpec.animationBehavior,
  );
  TextPainter? _text;
  BoxConstraints? _constraints;
  bool _resumed = true;
  bool _running = false;
  int _cycleGeneration = 0;
  Timer? _pause;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final currentState =
        WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
    _resumed = uiIsVisible(
      currentState,
      windows: defaultTargetPlatform == TargetPlatform.windows,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    setState(
      () => _resumed = uiIsVisible(
        state,
        windows: defaultTargetPlatform == TargetPlatform.windows,
      ),
    );
  }

  void _startCycle(double travel) {
    final gen = ++_cycleGeneration;
    _pause?.cancel();
    _pause = Timer(const Duration(seconds: 2), () {
      if (!mounted || !_running || gen != _cycleGeneration) return;
      final ms = math.max(250, (travel / 30 * 1000).round());
      _controller
          .animateTo(1, duration: Duration(milliseconds: ms))
          .then((_) {
            if (!mounted || !_running || gen != _cycleGeneration) return;
            _pause = Timer(const Duration(seconds: 2), () {
              if (!mounted || !_running || gen != _cycleGeneration) return;
              _controller.value = 0;
              _startCycle(travel);
            });
          });
    });
  }

  @override
  void dispose() {
    _cycleGeneration++;
    WidgetsBinding.instance.removeObserver(this);
    _pause?.cancel();
    _controller.dispose();
    _text?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final span = TextSpan(
      text: widget.text,
      style: DefaultTextStyle.of(context).style.merge(widget.style),
    );
    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final enabled =
        widget.enabled &&
        _resumed &&
        TickerMode.valuesOf(context).enabled &&
        !MediaQuery.disableAnimationsOf(context) &&
        (ModalRoute.isCurrentOf(context) ?? true);

    return LayoutBuilder(
      builder: (context, constraints) {
        var text = _text;
        final changed =
            text == null ||
            text.text != span ||
            text.textDirection != direction ||
            text.textScaler != scaler;
        if (changed) {
          text?.dispose();
          text = _text = TextPainter(
            text: span,
            textDirection: direction,
            textScaler: scaler,
            maxLines: 1,
          )..layout();
        }
        final width = constraints.constrainWidth(text.width);
        final overflow = text.width - width;
        final running = enabled && overflow > 0;
        if (running != _running || changed || constraints != _constraints) {
          _cycleGeneration++;
          _pause?.cancel();
          _controller.stop();
          _controller.value = 0;
          _running = running;
          if (running) _startCycle(overflow);
          _constraints = constraints;
        }
        if (!running) {
          return Text(
            widget.text,
            style: widget.style,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          );
        }
        return Semantics(
          label: widget.text,
          child: RepaintBoundary(
            child: CustomPaint(
              size: Size(width, text.height),
              painter: _MarqueePainter(
                text,
                _controller,
                Theme.of(context).scaffoldBackgroundColor,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _MarqueePainter extends CustomPainter {
  _MarqueePainter(this.text, this.animation, this.surface)
    : super(repaint: animation);

  final TextPainter text;
  final Animation<double> animation;
  final Color surface;

  @override
  void paint(Canvas canvas, Size size) {
    final travel = text.width - size.width;
    final offset = animation.value * travel;
    final rtl = text.textDirection == TextDirection.rtl;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    text.paint(canvas, Offset(rtl ? offset - travel : -offset, 0));
    if (offset < travel) {
      final width = size.width.clamp(0.0, 16.0);
      final rect = Rect.fromLTWH(
        rtl ? 0 : size.width - width,
        0,
        width,
        size.height,
      );
      canvas.drawRect(
        rect,
        Paint()
          ..shader = LinearGradient(
            begin: rtl ? Alignment.centerRight : Alignment.centerLeft,
            end: rtl ? Alignment.centerLeft : Alignment.centerRight,
            colors: [surface.withValues(alpha: 0), surface],
          ).createShader(rect),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MarqueePainter oldDelegate) =>
      oldDelegate.text != text || oldDelegate.surface != surface;
}
