import 'package:lirvelo/ui/components/action_icons.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart' show libraryProvider;
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/playback/sleep_timer_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/add_to_playlist_sheet.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/components/equalizer_dialog.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';
import 'package:lirvelo/ui/components/motion_bottom_sheet.dart';
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/components/motion_tween.dart';
import 'package:lirvelo/ui/components/playback_motion.dart';
import 'package:lirvelo/ui/components/record_print.dart';
import 'package:lirvelo/ui/components/waveform_seekbar.dart';
import 'package:lirvelo/ui/library/metadata_editor_dialog.dart';
import 'package:lirvelo/ui/settings/now_playing_style_picker.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;

/// Responsive cover side for Classic vinyl layout (`VISUAL_IDENTITY.md` §5):
/// `min((width - 48) / 1.14, 0.46 * safeHeight, 440)`.
double nowPlayingVinylCoverSide({
  required double width,
  required double safeHeight,
  double minSide = 96.0,
}) {
  final widthBound = math.max(48.0, (width - 48.0) / 1.14);
  final raw = math.min(widthBound, math.min(0.46 * safeHeight, 440.0));
  return raw.clamp(math.min(minSide, widthBound), 440.0);
}

/// Returns true when the viewport height is tight or text scaling is large
/// enough that cover+info should scroll while keeping core transport pinned.
bool isShortNowPlayingViewport(double safeHeight, double textScale) =>
    safeHeight < 600.0 || textScale >= 1.4;

/// Format metadata chip helper shared across mobile & desktop layouts.
String formatTrackAudioSpecs(rust_lib.Track? track) {
  if (track == null) return '';
  return [
    if (track.format != null && track.format!.isNotEmpty) track.format,
    if (track.sampleRate != null && track.sampleRate! > 0)
      '${(track.sampleRate! / 1000).toStringAsFixed(1)} kHz',
    if (track.bitDepth != null && track.bitDepth! > 0) '${track.bitDepth}-bit',
  ].join(' • ');
}

/// Shared playback & menu callbacks passed by `NowPlayingScreen` to layouts.
class NowPlayingViewActions {
  const NowPlayingViewActions({
    required this.onClose,
    required this.onSelectTopTab,
    required this.onToggleFavorite,
    required this.onNavigateToAlbum,
    required this.onNavigateToArtist,
    required this.onShowSleepTimerSheet,
    required this.onShowQueueSheet,
    required this.onShowMoreMenu,
    required this.onShowLyricsSearch,
    required this.onTriggerSwipeUpAction,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    this.onDragCancel,
    this.onArtworkLayoutChanged,
    this.artworkAnchor,
  });

  final VoidCallback onClose;
  final ValueChanged<int> onSelectTopTab;
  final ValueChanged<int> onToggleFavorite;
  final ValueChanged<rust_lib.Track> onNavigateToAlbum;
  final ValueChanged<rust_lib.Track> onNavigateToArtist;
  final VoidCallback onShowSleepTimerSheet;
  final VoidCallback onShowQueueSheet;
  final VoidCallback onShowMoreMenu;
  final VoidCallback onShowLyricsSearch;
  final VoidCallback onTriggerSwipeUpAction;
  final GestureDragStartCallback onDragStart;
  final GestureDragUpdateCallback onDragUpdate;
  final GestureDragEndCallback onDragEnd;
  final GestureDragCancelCallback? onDragCancel;
  final VoidCallback? onArtworkLayoutChanged;
  final GlobalKey? artworkAnchor;
}

/// Isolated sleep timer countdown badge so 1s timer ticks never rebuild parent screens.
class SleepTimerBadge extends ConsumerWidget {
  const SleepTimerBadge({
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

class NowPlayingStyleButton extends ConsumerWidget {
  final bool desktop;

  const NowPlayingStyleButton({
    this.desktop = false,
    super.key,
    required this.strings,
    required this.tokens,
  });

  final AppStrings strings;
  final LirveloThemeTokens tokens;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!desktop) {
      return IconButton(
        key: const Key('mobile_np_style_btn'),
        tooltip: strings.nowPlayingStyleTitle,
        icon: Icon(ActionIcons.style, color: tokens.textColor, size: 22),
        onPressed: () => showNowPlayingStyleSheet(
          context: context,
          ref: ref,
          strings: strings,
          tokens: tokens,
        ),
      );
    }
    final current = ref.watch(
      appSettingsProvider.select((s) => s.nowPlayingStyle),
    );
    return PopupMenuButton<NowPlayingStyle>(
      key: const Key('desktop_np_style_btn'),
      tooltip: strings.nowPlayingStyleTitle,
      color: tokens.elevatedSurfaceColor.withValues(alpha: 1.0),
      elevation: 8,
      position: PopupMenuPosition.under,
      offset: const Offset(0, 6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        side: BorderSide(
          color: tokens.borderColor.withValues(alpha: 0.75),
          width: 0.75,
        ),
      ),
      icon: Icon(ActionIcons.style, color: tokens.textColor, size: 22),
      onSelected: (style) =>
          ref.read(appSettingsProvider.notifier).setNowPlayingStyle(style),
      itemBuilder: (_) => [
        for (final style in NowPlayingStyle.values)
          CheckedPopupMenuItem<NowPlayingStyle>(
            key: desktop ? Key('desktop_np_style_opt_${style.name}') : null,
            value: style,
            checked: current == style,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                NowPlayingStylePreviewThumbnail(
                  style: style,
                  tokens: tokens,
                  width: 36,
                  height: 24,
                  selected: current == style,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    strings.nowPlayingStyleName(style),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class NowPlayingTopBar extends StatelessWidget {
  const NowPlayingTopBar({
    super.key,
    required this.topTab,
    required this.strings,
    required this.tokens,
    required this.actions,
    this.pillSurfaceColor,
    this.pillBorderColor,
  });

  final int topTab;
  final AppStrings strings;
  final LirveloThemeTokens tokens;
  final NowPlayingViewActions actions;
  final Color? pillSurfaceColor;
  final Color? pillBorderColor;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const Key('now_playing_dismiss_handle'),
      behavior: HitTestBehavior.translucent,
      dragStartBehavior: DragStartBehavior.down,
      onVerticalDragStart: actions.onDragStart,
      onVerticalDragUpdate: actions.onDragUpdate,
      onVerticalDragEnd: actions.onDragEnd,
      onVerticalDragCancel: actions.onDragCancel,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: SizedBox(
          height: 48,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: IconButton(
                  style: IconButton.styleFrom(
                    minimumSize: const Size.square(48),
                  ),
                  icon: Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 28,
                    color: tokens.textColor,
                  ),
                  onPressed: actions.onClose,
                  tooltip: strings.close,
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 96),
                child: Center(
                  child: FittedBox(
                    key: const Key('now_playing_tab_pill'),
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _TabPill(
                          label: strings.coverTab,
                          selected: topTab == 0,
                          tokens: tokens,
                          onTap: () => actions.onSelectTopTab(0),
                        ),
                        const SizedBox(width: 20),
                        _TabPill(
                          label: strings.lyricsTab,
                          selected: topTab == 1,
                          tokens: tokens,
                          onTap: () => actions.onSelectTopTab(1),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 48,
                      height: 48,
                      child: NowPlayingStyleButton(
                        strings: strings,
                        tokens: tokens,
                      ),
                    ),
                    SizedBox(
                      width: 48,
                      height: 48,
                      child: IconButton(
                        padding: EdgeInsets.zero,
                        icon: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              ActionIcons.sleepTimer,
                              color: tokens.textColor,
                            ),
                            SleepTimerBadge(
                              key: const Key('sleep_timer_badge'),
                              strings: strings,
                              tokens: tokens,
                            ),
                          ],
                        ),
                        onPressed: actions.onShowSleepTimerSheet,
                        tooltip: strings.menuSleepTimer,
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
}

class _TabPill extends StatelessWidget {
  const _TabPill({
    required this.label,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final LirveloThemeTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final motion = LirveloMotionSpec.of(context);
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
          child: IntrinsicWidth(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  label,
                  style: tokens.bodyStyle(
                    fontSize: 13.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? tokens.textColor : tokens.subtextColor,
                  ),
                ),
                const SizedBox(height: 5),
                AnimatedContainer(
                  key: ValueKey('now_playing_tab_underline_$label'),
                  duration: motion.tabSelection,
                  curve: LirveloMotionSpec.curveStandard,
                  height: 2,
                  decoration: BoxDecoration(
                    color: selected ? tokens.accentColor : Colors.transparent,
                    borderRadius: BorderRadius.circular(1),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class NowPlayingErrorBanner extends ConsumerWidget {
  const NowPlayingErrorBanner({
    super.key,
    required this.message,
    required this.controller,
    required this.tokens,
  });

  final String message;
  final PlaybackController controller;
  final LirveloThemeTokens tokens;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(stringsProvider);
    final errColor = Theme.of(context).colorScheme.error;
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: errColor.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: errColor.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: errColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: tokens.textColor),
            ),
          ),
          TextButton(
            key: const Key('now_playing_error_rescan_btn'),
            style: TextButton.styleFrom(
              foregroundColor: tokens.accentColor,
              visualDensity: VisualDensity.compact,
              minimumSize: const Size(48, 40),
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            onPressed: () {
              unawaited(ref.read(libraryProvider.notifier).scan());
              controller.clearError();
            },
            child: Text(
              strings.rescanLibraryAction,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
          IconButton(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            padding: EdgeInsets.zero,
            tooltip: strings.close,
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
}

/// Interactive cover stage supporting horizontal track skip and vertical drag-to-dismiss / swipe-up.
class NowPlayingCoverGestureStage extends StatefulWidget {
  const NowPlayingCoverGestureStage({
    super.key,
    required this.artworkSize,
    required this.coverPath,
    required this.cacheRevision,
    required this.isPlaying,
    required this.controller,
    required this.tokens,
    required this.actions,
    this.showVinyl = true,
    this.artworkBorderColor,
    this.artworkBorderWidth = 0.9,
    this.artworkRadius,
    this.framePadding = EdgeInsets.zero,
    this.frameColor,
    this.artworkShadows,
    this.scaleWhenPaused = true,
    this.highRes = false,
    this.onLongPress,
  });

  final double artworkSize;
  final String? coverPath;
  final int cacheRevision;
  final bool isPlaying;
  final PlaybackController controller;
  final LirveloThemeTokens tokens;
  final NowPlayingViewActions actions;
  final bool showVinyl;
  final Color? artworkBorderColor;
  final double artworkBorderWidth;
  final double? artworkRadius;
  final EdgeInsets framePadding;
  final Color? frameColor;
  final List<BoxShadow>? artworkShadows;
  final bool scaleWhenPaused;
  final bool highRes;
  final VoidCallback? onLongPress;

  @override
  State<NowPlayingCoverGestureStage> createState() =>
      _NowPlayingCoverGestureStageState();
}

class _NowPlayingCoverGestureStageState
    extends State<NowPlayingCoverGestureStage> {
  double _artworkDragDx = 0.0;

  @override
  Widget build(BuildContext context) {
    final motion = LirveloMotionSpec.of(context);
    return Center(
      child: GestureDetector(
        key: const Key('now_playing_cover_swipe_area'),
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onVerticalDragStart: widget.actions.onDragStart,
        onVerticalDragUpdate: widget.actions.onDragUpdate,
        onVerticalDragEnd: widget.actions.onDragEnd,
        onVerticalDragCancel: widget.actions.onDragCancel,
        onLongPress: widget.onLongPress != null
            ? () {
                HapticFeedback.mediumImpact();
                widget.onLongPress!();
              }
            : null,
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
            widget.controller.next();
          } else if (dx > 48 || velocity > 180) {
            HapticFeedback.selectionClick();
            widget.controller.previous();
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
              final vinylPlatform =
                  widget.showVinyl &&
                  defaultTargetPlatform == TargetPlatform.android;
              final coverSide = vinylPlatform
                  ? math
                        .min(
                          widget.artworkSize,
                          math.min(
                            constraints.maxWidth / 1.14,
                            constraints.maxHeight,
                          ),
                        )
                        .clamp(48.0, 440.0)
                  : math
                        .min(
                          widget.artworkSize,
                          math.min(constraints.maxWidth, constraints.maxHeight),
                        )
                        .clamp(48.0, 440.0);
              final showRecord = vinylPlatform && coverSide >= 120.0;
              final size = coverSide;
              final sleeveWidth = showRecord ? coverSide * 1.14 : coverSide;
              final duration = motion.spatialMotionEnabled
                  ? motion.durationControl
                  : Duration.zero;
              final outerRadius =
                  widget.artworkRadius ?? widget.tokens.radiusLg;
              final innerSize = math.max(
                48.0,
                size - widget.framePadding.horizontal,
              );
              final innerRadius = widget.framePadding == EdgeInsets.zero
                  ? outerRadius
                  : (outerRadius - widget.framePadding.left * 0.4).clamp(
                      2.0,
                      outerRadius,
                    );
              final rawCover = widget.actions.artworkAnchor != null
                  ? SizedBox.square(
                      key: widget.actions.artworkAnchor,
                      dimension: innerSize,
                    )
                  : PlayerArtwork(
                      cacheRevision: widget.cacheRevision,
                      coverPath: widget.coverPath,
                      size: innerSize,
                      tokens: widget.tokens,
                      radius: innerRadius,
                      cacheWidth: widget.highRes ? 1080 : 720,
                      filterQuality: widget.highRes
                          ? FilterQuality.high
                          : FilterQuality.low,
                      preserveAspectDecode: widget.highRes,
                    );
              final hasFrame =
                  widget.artworkBorderColor != null ||
                  widget.artworkShadows != null ||
                  widget.framePadding != EdgeInsets.zero ||
                  widget.frameColor != null;
              final framedCover = hasFrame
                  ? Container(
                      padding: widget.framePadding,
                      decoration: BoxDecoration(
                        color: widget.frameColor,
                        borderRadius: BorderRadius.circular(outerRadius),
                        border: widget.artworkBorderColor != null
                            ? Border.all(
                                color: widget.artworkBorderColor!,
                                width: widget.artworkBorderWidth,
                              )
                            : null,
                        boxShadow: widget.artworkShadows,
                      ),
                      child: rawCover,
                    )
                  : rawCover;
              final cover = widget.scaleWhenPaused
                  ? AnimatedScale(
                      scale: motion.spatialMotionEnabled && !widget.isPlaying
                          ? .95
                          : 1,
                      duration: duration,
                      curve: LirveloMotionSpec.curveStandard,
                      child: framedCover,
                    )
                  : framedCover;
              if (!showRecord) return cover;
              return VinylRecordSleeve(
                width: sleeveWidth,
                coverSize: size,
                isPlaying: widget.isPlaying,
                labelColor: widget.tokens.accentColor,
                spin: true,
                onSlideTick: widget.actions.onArtworkLayoutChanged,
                cover: cover,
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Returns true when [album] is non-empty and differs from [artist].
bool shouldShowAlbumInSubtitle(String artist, String album) {
  final a = artist.trim().toLowerCase();
  final b = album.trim().toLowerCase();
  return b.isNotEmpty && a != b;
}

class NowPlayingTrackMetaRow extends StatelessWidget {
  const NowPlayingTrackMetaRow({
    super.key,
    required this.title,
    required this.artist,
    required this.album,
    required this.track,
    required this.isFavorite,
    required this.isForeground,
    required this.strings,
    required this.tokens,
    required this.actions,
    this.isPlaying = true,
    this.padding = const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
    this.titleFontSize,
    this.centered = false,
    this.showTrailingActions = true,
  });

  final String title;
  final String artist;
  final String album;
  final rust_lib.Track? track;
  final bool isFavorite;
  final bool isForeground;
  final bool isPlaying;
  final AppStrings strings;
  final LirveloThemeTokens tokens;
  final NowPlayingViewActions actions;
  final EdgeInsetsGeometry padding;
  final double? titleFontSize;
  final bool centered;
  final bool showTrailingActions;

  @override
  Widget build(BuildContext context) {
    final effectiveTitleSize =
        titleFontSize ??
        (defaultTargetPlatform == TargetPlatform.android ? 24.0 : 20.0);

    final metaColumn = Column(
      crossAxisAlignment: centered
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (centered)
          Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: tokens.displayStyle(
              fontSize: effectiveTitleSize,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.45,
              color: tokens.textColor,
            ),
          )
        else
          MarqueeTitleText(
            text: title,
            enabled: isPlaying && isForeground && !tokens.reduceMotion,
            style: tokens.displayStyle(
              fontSize: effectiveTitleSize,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.5,
              color: tokens.textColor,
            ),
          ),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: centered
              ? MainAxisAlignment.center
              : MainAxisAlignment.start,
          children: [
            Flexible(
              child: InkWell(
                key: const Key('now_playing_artist_tap'),
                borderRadius: BorderRadius.circular(6),
                onTap: track != null
                    ? () => actions.onNavigateToArtist(track!)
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
            if (shouldShowAlbumInSubtitle(artist, album)) ...[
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
                      ? () => actions.onNavigateToAlbum(track!)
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
          ],
        ),
      ],
    );

    return Padding(
      padding: padding,
      child: Row(
        children: [
          if (!showTrailingActions) Expanded(child: metaColumn),
          if (showTrailingActions) ...[
            PlaybackMotion(
              key: ValueKey(track?.id),
              favorite: isFavorite,
              child: IconButton(
                style: IconButton.styleFrom(
                  minimumSize: const Size.square(48),
                ),
                icon: Icon(
                  isFavorite ? ActionIcons.favoriteOn : ActionIcons.favoriteOff,
                  color: isFavorite ? tokens.accentColor : tokens.subtextColor,
                ),
                onPressed: track != null
                    ? () => actions.onToggleFavorite(track!.id.toInt())
                    : null,
                tooltip: isFavorite
                    ? strings.desktopFavoriteRemove
                    : strings.desktopFavoriteAdd,
              ),
            ),
            const SizedBox(width: 4),
            Expanded(child: metaColumn),
            const SizedBox(width: 8),
            IconButton(
              style: IconButton.styleFrom(minimumSize: const Size.square(48)),
              icon: Icon(ActionIcons.more, color: tokens.textColor),
              onPressed: actions.onShowMoreMenu,
              tooltip: strings.tooltipMore,
            ),
          ],
        ],
      ),
    );
  }
}

class NowPlayingTransportRow extends StatelessWidget {
  const NowPlayingTransportRow({
    super.key,
    required this.isPlaying,
    required this.isLoading,
    required this.isShuffleEnabled,
    required this.repeatMode,
    required this.controller,
    required this.strings,
    required this.tokens,
    this.compact = false,
    this.playButtonBackground,
    this.playButtonForeground,
    this.inactiveControlColor,
    this.coreOnly = false,
    this.ringedPlayButton = false,
  });

  final bool isPlaying;
  final bool isLoading;
  final bool isShuffleEnabled;
  final RepeatMode repeatMode;
  final PlaybackController controller;
  final AppStrings strings;
  final LirveloThemeTokens tokens;
  final bool compact;
  final Color? playButtonBackground;
  final Color? playButtonForeground;
  final Color? inactiveControlColor;
  final bool coreOnly;
  final bool ringedPlayButton;

  @override
  Widget build(BuildContext context) {
    final playBg = playButtonBackground ?? tokens.accentColor;
    final playFg = playButtonForeground ?? tokens.onAccentColor;
    final mutedCtrl =
        inactiveControlColor ?? tokens.subtextColor.withValues(alpha: 0.72);
    final playHeight = compact ? 54.0 : 64.0;
    final skipSize = compact ? 26.0 : 32.0;
    final playIconSize = compact ? 26.0 : 32.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final narrow = width < 268;
        final inset = narrow ? 0.0 : ((width - 272) / 2).clamp(0.0, 20.0);
        final buttonConstraints = narrow
            ? const BoxConstraints.tightFor(width: 40, height: 40)
            : const BoxConstraints(minWidth: 48, minHeight: 48);
        final buttonPadding = narrow ? EdgeInsets.zero : null;

        final buttonStyle = narrow
            ? IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                minimumSize: const Size(40, 40),
                padding: EdgeInsets.zero,
              )
            : IconButton.styleFrom(minimumSize: const Size(48, 48));

        return Padding(
          padding: EdgeInsets.symmetric(
            horizontal: inset,
            vertical: compact ? 2 : 8,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              if (!coreOnly)
                IconButton(
                  style: buttonStyle,
                  constraints: buttonConstraints,
                  padding: buttonPadding,
                  icon: Icon(
                    ActionIcons.shuffle,
                    size: compact ? 20 : 24,
                    color: isShuffleEnabled ? tokens.accentColor : mutedCtrl,
                  ),
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    controller.toggleShuffle();
                  },
                  tooltip: strings.tooltipShuffle,
                ),
              IconButton(
                style: buttonStyle,
                constraints: buttonConstraints,
                padding: buttonPadding,
                icon: Icon(
                  ActionIcons.previous,
                  size: skipSize,
                  color: tokens.textColor,
                ),
                onPressed: () {
                  HapticFeedback.lightImpact();
                  controller.previous();
                },
                tooltip: strings.tooltipPrevious,
              ),
              SizedBox.square(
                key: const Key('now_playing_play_button'),
                dimension: playHeight,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: playBg,
                    border: ringedPlayButton
                        ? Border.all(
                            color: tokens.onAccentColor.withValues(alpha: 0.14),
                            width: 1.0,
                          )
                        : null,
                    boxShadow: ringedPlayButton
                        ? [
                            BoxShadow(
                              color: Colors.black.withValues(
                                alpha: tokens.isLight ? 0.14 : 0.28,
                              ),
                              blurRadius: 16,
                              offset: const Offset(0, 6),
                            ),
                          ]
                        : null,
                  ),
                  child: isLoading
                      ? Padding(
                          padding: EdgeInsets.all(compact ? 12 : 16),
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: playFg,
                          ),
                        )
                      : PlaybackMotion(
                          child: IconButton(
                            style: IconButton.styleFrom(
                              shape: const CircleBorder(),
                            ),
                            padding: EdgeInsets.zero,
                            iconSize: playIconSize,
                            icon: PlayPauseIcon(
                              playing: isPlaying,
                              color: playFg,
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
              ),
              IconButton(
                style: buttonStyle,
                constraints: buttonConstraints,
                padding: buttonPadding,
                icon: Icon(
                  ActionIcons.next,
                  size: skipSize,
                  color: tokens.textColor,
                ),
                onPressed: () {
                  HapticFeedback.lightImpact();
                  controller.next();
                },
                tooltip: strings.tooltipNext,
              ),
              if (!coreOnly)
                IconButton(
                  style: buttonStyle,
                  constraints: buttonConstraints,
                  padding: buttonPadding,
                  icon: Icon(
                    repeatMode == RepeatMode.one
                        ? ActionIcons.repeatOne
                        : ActionIcons.repeat,
                    size: compact ? 20 : 24,
                    color: repeatMode != RepeatMode.off
                        ? tokens.accentColor
                        : mutedCtrl,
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
}

class MinimalTransport extends StatelessWidget {
  const MinimalTransport({
    super.key,
    required this.isPlaying,
    required this.isShuffleEnabled,
    required this.repeatMode,
    required this.controller,
    required this.strings,
    required this.tokens,
    required this.favorite,
    required this.queue,
    this.isLoading = false,
  });
  final bool isPlaying, isShuffleEnabled, isLoading;
  final RepeatMode repeatMode;
  final PlaybackController controller;
  final AppStrings strings;
  final LirveloThemeTokens tokens;
  final Widget favorite;
  final VoidCallback queue;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      NowPlayingTransportRow(
        isPlaying: isPlaying,
        isLoading: isLoading,
        isShuffleEnabled: isShuffleEnabled,
        repeatMode: repeatMode,
        controller: controller,
        strings: strings,
        tokens: tokens,
        coreOnly: true,
        playButtonBackground: tokens.accentColor,
        playButtonForeground: tokens.onAccentColor,
      ),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          favorite,
          IconButton(
            tooltip: strings.tooltipShuffle,
            onPressed: controller.toggleShuffle,
            icon: Icon(
              ActionIcons.shuffle,
              color: isShuffleEnabled
                  ? tokens.accentColor
                  : tokens.subtextColor,
            ),
          ),
          IconButton(
            tooltip: strings.tooltipRepeat,
            onPressed: controller.toggleRepeat,
            icon: Icon(
              repeatMode == RepeatMode.one
                  ? ActionIcons.repeatOne
                  : ActionIcons.repeat,
              color: repeatMode != RepeatMode.off
                  ? tokens.accentColor
                  : tokens.subtextColor,
            ),
          ),
          IconButton(
            tooltip: strings.menuQueue,
            onPressed: queue,
            icon: Icon(ActionIcons.queue, color: tokens.subtextColor),
          ),
        ],
      ),
    ],
  );
}

class NowPlayingVolumeRow extends StatelessWidget {
  const NowPlayingVolumeRow({
    super.key,
    required this.volume,
    required this.isMuted,
    required this.controller,
    required this.strings,
    required this.tokens,
  });

  final double volume;
  final bool isMuted;
  final PlaybackController controller;
  final AppStrings strings;
  final LirveloThemeTokens tokens;

  @override
  Widget build(BuildContext context) {
    final effectiveDisplay = isMuted ? 0.0 : volume;
    final volumeIcon = isMuted || effectiveDisplay == 0
        ? ActionIcons.mute
        : (effectiveDisplay < 0.5
              ? ActionIcons.volumeDown
              : ActionIcons.volume);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 2),
      child: Row(
        children: [
          IconButton(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            style: IconButton.styleFrom(minimumSize: const Size(48, 48)),
            iconSize: 20,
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
                semanticFormatterCallback: (v) => '${(v * 100).round()}%',
                onChanged: controller.setVolume,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class NowPlayingFormatBadge extends StatelessWidget {
  const NowPlayingFormatBadge({
    super.key,
    required this.formatInfo,
    required this.tokens,
    this.surfaceColor,
    this.borderColor,
    this.textColor,
  });

  final String formatInfo;
  final LirveloThemeTokens tokens;
  final Color? surfaceColor;
  final Color? borderColor;
  final Color? textColor;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: surfaceColor ?? tokens.surfaceColor,
          borderRadius: BorderRadius.circular(tokens.radiusSm),
          border: Border.all(
            color: borderColor ?? tokens.borderColor.withValues(alpha: 0.6),
            width: 0.75,
          ),
        ),
        child: Text(
          formatInfo,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            fontFeatures: kTabularFigures,
            color: textColor ?? tokens.subtextColor,
          ),
        ),
      ),
    );
  }
}

class NowPlayingSwipeUpHint extends StatefulWidget {
  const NowPlayingSwipeUpHint({
    super.key,
    required this.strings,
    required this.tokens,
    this.plain = false,
    required this.onTapQueue,
    required this.onTriggerSwipeUp,
  });

  final AppStrings strings;
  final LirveloThemeTokens tokens;
  final bool plain;
  final VoidCallback onTapQueue;
  final VoidCallback onTriggerSwipeUp;

  @override
  State<NowPlayingSwipeUpHint> createState() => _NowPlayingSwipeUpHintState();
}

class _NowPlayingSwipeUpHintState extends State<NowPlayingSwipeUpHint> {
  double _localDy = 0.0;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const Key('now_playing_swipe_up_hint'),
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTapQueue,
      onVerticalDragStart: (_) => _localDy = 0.0,
      onVerticalDragUpdate: (d) => _localDy += d.delta.dy,
      onVerticalDragEnd: (d) {
        final velocity = d.primaryVelocity ?? 0.0;
        if (_localDy < -24 || velocity < -200) {
          widget.onTriggerSwipeUp();
        }
      },
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              decoration: widget.plain
                  ? null
                  : BoxDecoration(
                      color: widget.tokens.surfaceColor.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(
                        widget.tokens.radiusPill,
                      ),
                      border: Border.all(
                        color: widget.tokens.borderColor.withValues(alpha: 0.65),
                      ),
                    ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.keyboard_arrow_up_rounded,
                    size: 16,
                    color: widget.tokens.subtextColor,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    widget.strings.nowPlayingSwipeUpShortQueue,
                    style: widget.tokens.bodyStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: widget.tokens.subtextColor,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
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

Widget _buildFramelessSectionHeader(String title, LirveloThemeTokens tokens) {
  return Padding(
    padding: const EdgeInsets.fromLTRB(4, 16, 4, 4),
    child: Text(
      title.toUpperCase(),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: tokens.bodyStyle(
        fontSize: 11.5,
        fontWeight: FontWeight.w600,
        letterSpacing: 1.6,
        color: tokens.accentColor,
      ),
    ),
  );
}

void showNowPlayingSleepTimerSheet(
  BuildContext context,
  WidgetRef ref,
  AppStrings strings,
) {
  final timerController = ref.read(sleepTimerControllerProvider.notifier);
  showMotionBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetCtx) => SafeArea(
      child: Consumer(
        builder: (sheetCtx, sheetRef, _) {
          final isActive = sheetRef.watch(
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
                    Navigator.pop(sheetCtx);
                  },
                ),
              ListTile(
                title: Text(strings.sleepCustom),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  unawaited(_showCustomSleepTimer(context, ref, strings));
                },
              ),
              ListTile(
                title: Text(strings.sleepEndOfTrack),
                onTap: () {
                  timerController.setEndOfTrack();
                  Navigator.pop(sheetCtx);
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
                    Navigator.pop(sheetCtx);
                  },
                ),
            ],
          );
        },
      ),
    ),
  );
}

Future<void> _showCustomSleepTimer(
  BuildContext context,
  WidgetRef ref,
  AppStrings strings,
) async {
  if (!context.mounted) return;
  int? minutes;
  final selected = await showMotionDialog<int>(
    context: context,
    builder: (dialogCtx) => StatefulBuilder(
      builder: (dialogCtx, setState) {
        final valid = minutes != null && minutes! >= 1 && minutes! <= 240;
        return AlertDialog(
          title: Text(strings.sleepCustom),
          content: TextField(
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: InputDecoration(labelText: strings.sleepCustomHint),
            onChanged: (value) => setState(() => minutes = int.tryParse(value)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: Text(strings.cancel),
            ),
            FilledButton(
              onPressed: valid ? () => Navigator.pop(dialogCtx, minutes) : null,
              child: Text(strings.sleepStart),
            ),
          ],
        );
      },
    ),
  );
  if (context.mounted && selected != null) {
    ref.read(sleepTimerControllerProvider.notifier).startTimer(selected);
  }
}

void showNowPlayingQueueSheet(BuildContext parentContext, AppStrings strings) {
  if (!parentContext.mounted) return;
  final tokens = LirveloThemeTokens.of(parentContext);

  showMotionBottomSheet<void>(
    context: parentContext,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: tokens.backgroundColor,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (sheetCtx) {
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
          final isPlaying = sheetRef.watch(
            playbackControllerProvider.select(
              (s) => s.value?.isPlaying ?? false,
            ),
          );
          final isLoading = sheetRef.watch(
            playbackControllerProvider.select(
              (s) => s.value?.isLoading ?? false,
            ),
          );
          final isShuffleEnabled = sheetRef.watch(
            playbackControllerProvider.select(
              (s) => s.value?.isShuffleEnabled ?? false,
            ),
          );
          final repeatMode = sheetRef.watch(
            playbackControllerProvider.select(
              (s) => s.value?.repeatMode ?? RepeatMode.off,
            ),
          );
          final controller = sheetRef.read(playbackControllerProvider.notifier);

          final activeTrack =
              (queue.isNotEmpty && currentIdx >= 0 && currentIdx < queue.length)
              ? queue[currentIdx]
              : null;
          final upcomingStart = activeTrack != null ? currentIdx + 1 : 0;
          final upcoming = upcomingStart < queue.length
              ? queue.sublist(upcomingStart)
              : const <rust_lib.Track>[];
          final hairline = Divider(
            height: 1,
            thickness: 0.6,
            color: tokens.borderColor.withValues(alpha: 0.35),
          );
          final safeHeight =
              MediaQuery.sizeOf(sheetCtx).height -
              MediaQuery.paddingOf(sheetCtx).top;

          return SafeArea(
            top: false,
            child: SizedBox(
              height: safeHeight,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Top bar: [v], Sıradaki, add-to-playlist, ⋮
                  Padding(
                    key: const Key('queue_sheet_header'),
                    padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
                    child: SizedBox(
                      height: 48,
                      child: Row(
                        children: [
                          IconButton(
                            style: IconButton.styleFrom(
                              minimumSize: const Size.square(48),
                            ),
                            tooltip: strings.close,
                            icon: Icon(
                              Icons.keyboard_arrow_down_rounded,
                              size: 28,
                              color: tokens.textColor,
                            ),
                            onPressed: () => Navigator.pop(sheetCtx),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              strings.nowPlayingSwipeUpShortQueue,
                              key: const Key('queue_sheet_title'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tokens.displayStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.3,
                                color: tokens.textColor,
                              ),
                            ),
                          ),
                          if (queue.isNotEmpty)
                            IconButton(
                              key: const Key('queue_add_to_playlist_btn'),
                              style: IconButton.styleFrom(
                                minimumSize: const Size.square(48),
                              ),
                              tooltip: strings.addToPlaylist,
                              icon: Icon(
                                ActionIcons.addToPlaylist,
                                color: tokens.textColor,
                              ),
                              onPressed: () => unawaited(
                                showAddToPlaylistSheet(context, tracks: queue),
                              ),
                            ),
                          PopupMenuButton<String>(
                            key: const Key('queue_more_btn'),
                            tooltip: strings.tooltipMore,
                            icon: Icon(
                              ActionIcons.more,
                              color: tokens.textColor,
                            ),
                            onSelected: (action) {
                              if (action == 'add_all' && queue.isNotEmpty) {
                                unawaited(
                                  showAddToPlaylistSheet(
                                    context,
                                    tracks: queue,
                                  ),
                                );
                              } else if (action == 'clear_upcoming' &&
                                  upcoming.isNotEmpty) {
                                for (
                                  var i = queue.length - 1;
                                  i >= upcomingStart;
                                  i--
                                ) {
                                  controller.removeFromQueue(i);
                                }
                              }
                            },
                            itemBuilder: (_) => [
                              if (queue.isNotEmpty)
                                PopupMenuItem(
                                  value: 'add_all',
                                  child: Text(strings.addToPlaylist),
                                ),
                              if (upcoming.isNotEmpty)
                                PopupMenuItem(
                                  value: 'clear_upcoming',
                                  child: Text(strings.queueClearUpcoming),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  hairline,
                  // Pinned non-draggable active track at top
                  if (activeTrack != null) ...[
                    Container(
                      key: const Key('queue_pinned_active_track'),
                      color: tokens.accentColor.withValues(alpha: 0.09),
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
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
                            size: 46,
                            tokens: tokens,
                            radius: tokens.radiusSm,
                            borderWidth: 0,
                            borderColor: Colors.transparent,
                            cacheWidth: 128,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  activeTrack.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: tokens
                                      .textStyleFor(LirveloType.rowTitle)
                                      .copyWith(
                                        fontWeight: FontWeight.w700,
                                        color: tokens.accentColor,
                                      ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  activeTrack.artist?.isNotEmpty == true
                                      ? activeTrack.artist!
                                      : strings.unknownArtist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: tokens.textStyleFor(
                                    LirveloType.metadata,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          Icon(
                            ActionIcons.equalizer,
                            key: const Key('queue_active_eq_indicator'),
                            size: 20,
                            color: tokens.accentColor,
                          ),
                        ],
                      ),
                    ),
                    hairline,
                  ],
                  // Upcoming tracks (reorderable)
                  Expanded(
                    child: queue.isEmpty
                        ? Center(
                            child: Text(
                              strings.noTrackSelected,
                              style: TextStyle(color: tokens.subtextColor),
                            ),
                          )
                        : upcoming.isEmpty
                        ? Center(
                            child: Text(
                              strings.queueEmptyUpcoming,
                              style: TextStyle(color: tokens.subtextColor),
                            ),
                          )
                        : ReorderableListView.builder(
                            key: const Key('queue_upcoming_list'),
                            buildDefaultDragHandles: false,
                            itemCount: upcoming.length,
                            onReorderStart: (_) =>
                                HapticFeedback.selectionClick(),
                            onReorderItem: (oldRel, newRel) {
                              controller.reorderQueue(
                                upcomingStart + oldRel,
                                upcomingStart + newRel,
                              );
                            },
                            itemBuilder: (context, relIndex) {
                              final absIndex = upcomingStart + relIndex;
                              final item = upcoming[relIndex];
                              return Container(
                                key: ValueKey(
                                  'queue_item_${item.id}_$absIndex',
                                ),
                                decoration: BoxDecoration(
                                  border: Border(
                                    bottom: BorderSide(
                                      color: tokens.borderColor.withValues(
                                        alpha: 0.35,
                                      ),
                                      width: 0.6,
                                    ),
                                  ),
                                ),
                                child: InkWell(
                                  onTap: () => controller.skipTo(absIndex),
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      16,
                                      8,
                                      4,
                                      8,
                                    ),
                                    child: Row(
                                      children: [
                                        ArtworkThumbnail(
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
                                          radius: tokens.radiusSm,
                                          borderWidth: 0,
                                          borderColor: Colors.transparent,
                                          cacheWidth: 128,
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                item.title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: tokens
                                                    .textStyleFor(
                                                      LirveloType.rowTitle,
                                                    )
                                                    .copyWith(
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                item.artist?.isNotEmpty == true
                                                    ? item.artist!
                                                    : strings.unknownArtist,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: tokens.textStyleFor(
                                                  LirveloType.metadata,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        IconButton(
                                          visualDensity: VisualDensity.compact,
                                          tooltip:
                                              strings.desktopRemoveFromQueue,
                                          icon: Icon(
                                            Icons.close_rounded,
                                            size: 18,
                                            color: tokens.subtextColor,
                                          ),
                                          onPressed: () => controller
                                              .removeFromQueue(absIndex),
                                        ),
                                        ReorderableDragStartListener(
                                          key: ValueKey(
                                            'queue_drag_handle_$absIndex',
                                          ),
                                          index: relIndex,
                                          child: SizedBox.square(
                                            dimension: 44,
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
                  // Persistent bottom transport zone
                  hairline,
                  Container(
                    key: const Key('queue_bottom_transport'),
                    color: tokens.backgroundColor,
                    padding: const EdgeInsets.only(top: 4),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 20),
                          child: RepaintBoundary(child: IsolatedSeekBar()),
                        ),
                        NowPlayingTransportRow(
                          isPlaying: isPlaying,
                          isLoading: isLoading,
                          isShuffleEnabled: isShuffleEnabled,
                          repeatMode: repeatMode,
                          controller: controller,
                          strings: strings,
                          tokens: tokens,
                          compact: true,
                        ),
                        NowPlayingSwipeUpHint(
                          plain: true,
                          strings: strings,
                          tokens: tokens,
                          onTapQueue: () => Navigator.pop(sheetCtx),
                          onTriggerSwipeUp: () => Navigator.pop(sheetCtx),
                        ),
                      ],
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

String _formatFileSize(int bytes) {
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
  if (bytes >= 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '$bytes B';
}

void showNowPlayingTrackInfoSheet(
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
      track.artist?.isNotEmpty == true ? track.artist! : strings.unknownArtist,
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
                        ActionIcons.waveform,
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
                      color: tokens.elevatedSurfaceColor.withValues(alpha: 1.0),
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
                              color: tokens.borderColor.withValues(alpha: 0.5),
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
                      color: tokens.elevatedSurfaceColor.withValues(alpha: 1.0),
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

void showNowPlayingMoreMenu({
  required BuildContext parentContext,
  required WidgetRef ref,
  required AppStrings strings,
  required LirveloThemeTokens tokens,
  required VoidCallback onNavigateAlbum,
  required VoidCallback onNavigateArtist,
  required VoidCallback onShowQueue,
  required VoidCallback onShowSleepTimer,
  bool includeLyricsToggle = false,
  int activeTopTab = 0,
  ValueChanged<int>? onSelectTopTab,
  bool includeStyleSwitcher = true,
}) {
  if (!parentContext.mounted) return;
  final activeTrack = ref.read(playbackControllerProvider).value?.currentTrack;

  showMotionBottomSheet<void>(
    context: parentContext,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: tokens.surfaceColor,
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
      final headerSubtitle = shouldShowAlbumInSubtitle(headerArtist, headerAlbum)
          ? '$headerArtist · $headerAlbum'
          : headerArtist;
      final hairline = Divider(
        height: 1,
        thickness: 0.6,
        color: tokens.borderColor.withValues(alpha: 0.35),
      );
      final maxHeight = MediaQuery.sizeOf(sheetContext).height * 0.85;

      return SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SingleChildScrollView(
            key: const Key('now_playing_more_menu_sheet'),
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (activeTrack != null) ...[
                  Padding(
                    key: const Key('now_playing_menu_header'),
                    padding: const EdgeInsets.fromLTRB(4, 2, 4, 12),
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
                          size: 44,
                          tokens: tokens,
                          radius: 8,
                          borderWidth: 0,
                          borderColor: Colors.transparent,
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
                                headerSubtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: tokens.bodyStyle(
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
                  hairline,
                ],
                if (includeLyricsToggle && onSelectTopTab != null) ...[
                  ListTile(
                    key: const Key('now_playing_menu_toggle_lyrics'),
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    leading: Icon(
                      activeTopTab == 1
                          ? ActionIcons.albumInactive
                          : ActionIcons.lyricsOff,
                    ),
                    title: Text(
                      activeTopTab == 1 ? strings.coverTab : strings.lyricsTab,
                    ),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      onSelectTopTab(activeTopTab == 1 ? 0 : 1);
                    },
                  ),
                  hairline,
                ],
                if (activeTrack != null) ...[
                  ListTile(
                    key: const Key('now_playing_menu_add_playlist'),
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    leading: const Icon(ActionIcons.addToPlaylist),
                    title: Text(strings.addToPlaylist),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      if (parentContext.mounted) {
                        unawaited(
                          showAddToPlaylistSheet(
                            parentContext,
                            tracks: [activeTrack],
                          ),
                        );
                      }
                    },
                  ),
                  hairline,
                  ListTile(
                    key: const Key('now_playing_menu_go_album'),
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    leading: const Icon(ActionIcons.albumActive),
                    title: Text(strings.goToAlbum),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      onNavigateAlbum();
                    },
                  ),
                  hairline,
                  ListTile(
                    key: const Key('now_playing_menu_go_artist'),
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    leading: const Icon(Icons.person_rounded),
                    title: Text(strings.goToArtist),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      onNavigateArtist();
                    },
                  ),
                  hairline,
                ],
                ListTile(
                  key: const Key('now_playing_menu_queue'),
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const Icon(ActionIcons.queue),
                  title: Text(strings.menuQueue),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    if (parentContext.mounted) onShowQueue();
                  },
                ),
                hairline,
                _buildFramelessSectionHeader(strings.moreMenuGroupAudio, tokens),
                ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const Icon(ActionIcons.equalizer),
                  title: Text(strings.equalizerTitle),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    if (!parentContext.mounted) return;
                    showEqualizerSheet(parentContext);
                  },
                ),
                hairline,
                Consumer(
                  builder: (_, speedRef, _) {
                    final currentSpeed = speedRef.watch(
                      appSettingsProvider.select((s) => s.playbackSpeed),
                    );
                    final speedText = strings.formatPlaybackSpeedBadge(
                      currentSpeed,
                    );
                    return ListTile(
                      key: const Key('now_playing_menu_speed'),
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                      leading: const Icon(ActionIcons.speed),
                      title: Text(strings.defaultPlaybackSpeedTitle),
                      trailing: PopupMenuButton<double>(
                        onSelected: (v) => unawaited(
                          speedRef
                              .read(appSettingsProvider.notifier)
                              .setPlaybackSpeed(v),
                        ),
                        itemBuilder: (_) => [
                          for (final s in const [
                            0.75,
                            1.0,
                            1.25,
                            1.5,
                            1.75,
                            2.0,
                          ])
                            CheckedPopupMenuItem<double>(
                              value: s,
                              checked: (currentSpeed - s).abs() < 0.01,
                              child: Text(strings.formatPlaybackSpeedBadge(s)),
                            ),
                        ],
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 4,
                          ),
                          child: Text(
                            speedText,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              fontFeatures: kTabularFigures,
                              color: (currentSpeed - 1.0).abs() > 0.01
                                  ? tokens.accentColor
                                  : tokens.subtextColor,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
                hairline,
                ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const Icon(ActionIcons.sleepTimer),
                  title: Text(strings.menuSleepTimer),
                  trailing: SleepTimerBadge(strings: strings, tokens: tokens),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    if (parentContext.mounted) onShowSleepTimer();
                  },
                ),
                hairline,
                _buildFramelessSectionHeader(strings.moreMenuGroupTrack, tokens),
                ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const Icon(Icons.edit_note_rounded),
                  title: Text(strings.editMetadataTitle),
                  onTap: () async {
                    Navigator.pop(sheetContext);
                    if (!parentContext.mounted) return;
                    final track = ref
                        .read(playbackControllerProvider)
                        .value
                        ?.currentTrack;
                    if (track != null) {
                      final updated = await showMotionDialog<rust_lib.Track>(
                        context: parentContext,
                        builder: (dialogContext) =>
                            MetadataEditorDialog(track: track),
                      );
                      if (updated != null && parentContext.mounted) {
                        ref.invalidate(libraryProvider);
                        LirveloToast.show(
                          ToastMessage(content: Text(strings.metadataUpdated)),
                        );
                      }
                    }
                  },
                ),
                hairline,
                ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: const Icon(ActionIcons.info),
                  title: Text(strings.menuTrackInfo),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    if (!parentContext.mounted) return;
                    final track = ref
                        .read(playbackControllerProvider)
                        .value
                        ?.currentTrack;
                    if (track != null) {
                      showNowPlayingTrackInfoSheet(
                        parentContext,
                        track,
                        strings,
                        tokens,
                      );
                    }
                  },
                ),
                if (includeStyleSwitcher) ...[
                  hairline,
                  Consumer(
                    builder: (_, styleRef, _) {
                      final currentStyle = styleRef.watch(
                        appSettingsProvider.select((s) => s.nowPlayingStyle),
                      );
                      return ListTile(
                        key: const Key('now_playing_menu_style_row'),
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 4,
                        ),
                        leading: NowPlayingStylePreviewThumbnail(
                          style: currentStyle,
                          tokens: tokens,
                          width: 38,
                          height: 26,
                          selected: true,
                        ),
                        title: Text(
                          strings.playerStyleSheetTitle,
                          style: tokens.textStyleFor(LirveloType.rowTitle),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              strings.nowPlayingStyleName(currentStyle),
                              style: tokens.bodyStyle(
                                fontSize: 12.5,
                                color: tokens.subtextColor,
                              ),
                            ),
                            const SizedBox(width: 2),
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 20,
                              color: tokens.subtextColor,
                            ),
                          ],
                        ),
                        onTap: () {
                          Navigator.pop(sheetContext);
                          if (!parentContext.mounted) return;
                          showNowPlayingStyleSheet(
                            context: parentContext,
                            ref: ref,
                            strings: strings,
                            tokens: tokens,
                          );
                        },
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}

class AlbumAmbientBackground extends StatelessWidget {
  const AlbumAmbientBackground({
    super.key,
    required this.color,
    required this.hasGlow,
    this.rich = false,
    this.center = const Alignment(0, -.42),
  });

  final Color color;
  final bool hasGlow;
  final bool rich;
  final Alignment center;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    final motion = LirveloMotionSpec.of(context);
    return MotionTween<Decoration>(
      key: ValueKey(tokens.dynamicCoverTheme),
      duration: motion.spatialMotionEnabled
          ? motion.artworkAtmosphere
          : Duration.zero,
      curve: LirveloMotionSpec.curveStandard,
      builder: (_, decoration, _) => DecoratedBox(decoration: decoration),
      tween: DecorationTween(
        end: BoxDecoration(
          color: tokens.backgroundColor,
          gradient: hasGlow
              ? tokens.artworkLight(
                  context,
                  source: color,
                  base: tokens.backgroundColor,
                  strength: rich ? .20 : .12,
                  center: center,
                  radius: 1.12,
                )
              : null,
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

  void _stopCycle() {
    _cycleGeneration++;
    _pause?.cancel();
    _pause = null;
    _controller.stop();
    _controller.value = 0;
    _running = false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = uiIsVisible(
      state,
      windows: defaultTargetPlatform == TargetPlatform.windows,
    );
    if (visible == _resumed) return;
    _resumed = visible;
    if (!visible) _stopCycle();
    if (mounted) setState(() {});
  }

  void _startCycle(double travel) {
    final gen = ++_cycleGeneration;
    _pause?.cancel();
    _pause = Timer(const Duration(seconds: 2), () {
      if (!mounted || !_running || gen != _cycleGeneration) return;
      final ms = math.max(250, (travel / 30 * 1000).round());
      _controller.animateTo(1, duration: Duration(milliseconds: ms)).then((_) {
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
  void deactivate() {
    _stopCycle();
    super.deactivate();
  }

  @override
  void dispose() {
    _stopCycle();
    WidgetsBinding.instance.removeObserver(this);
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
    final locale = Localizations.maybeLocaleOf(context);
    final motion = LirveloMotionSpec.of(context);
    final enabled =
        widget.enabled &&
        _resumed &&
        TickerMode.valuesOf(context).enabled &&
        motion.spatialMotionEnabled &&
        (ModalRoute.isCurrentOf(context) ?? true);

    return LayoutBuilder(
      builder: (context, constraints) {
        var text = _text;
        final changed =
            text == null ||
            text.text != span ||
            text.textDirection != direction ||
            text.textScaler != scaler ||
            text.locale != locale;
        if (changed) {
          text?.dispose();
          text = _text = TextPainter(
            text: span,
            textDirection: direction,
            textScaler: scaler,
            locale: locale,
            maxLines: 1,
          )..layout();
        }
        final width = constraints.constrainWidth(text.width);
        final overflow = text.width - width;
        final running = enabled && overflow > 0.5;
        if (running != _running || changed || constraints != _constraints) {
          _stopCycle();
          _running = running;
          if (running) _startCycle(overflow);
          _constraints = constraints;
        }
        if (!running) {
          if (overflow > 0.5) {
            return Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Text(
                widget.text,
                style: widget.style,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.fade,
              ),
            );
          }
          return Text(
            widget.text,
            style: widget.style,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          );
        }
        final rtl = direction == TextDirection.rtl;
        return Semantics(
          label: widget.text,
          child: RepaintBoundary(
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (bounds) => LinearGradient(
                begin: rtl ? Alignment.centerRight : Alignment.centerLeft,
                end: rtl ? Alignment.centerLeft : Alignment.centerRight,
                stops: [1 - math.min(16.0 / width, .25), 1],
                colors: const [Colors.white, Colors.transparent],
              ).createShader(bounds),
              child: ClipRect(
                child: CustomPaint(
                  size: Size(width, text.height),
                  painter: _MarqueePainter(text, _controller),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _MarqueePainter extends CustomPainter {
  _MarqueePainter(this.text, this.animation) : super(repaint: animation);

  final TextPainter text;
  final Animation<double> animation;

  @override
  void paint(Canvas canvas, Size size) {
    final travel = text.width - size.width;
    final offset = animation.value * travel;
    final rtl = text.textDirection == TextDirection.rtl;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    text.paint(canvas, Offset(rtl ? offset - travel : -offset, 0));
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MarqueePainter oldDelegate) =>
      oldDelegate.text != text;
}
