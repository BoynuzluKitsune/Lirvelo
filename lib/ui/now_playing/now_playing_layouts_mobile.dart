import 'package:lirvelo/ui/components/action_icons.dart';

import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/components/playback_motion.dart';
import 'package:lirvelo/ui/components/waveform_seekbar.dart';
import 'package:lirvelo/ui/navigation/desktop_sleeve.dart';
import 'package:lirvelo/ui/now_playing/ambient_mesh_backdrop.dart';
import 'package:lirvelo/ui/now_playing/now_playing_controls.dart';
import 'package:lirvelo/ui/now_playing/now_playing_palette.dart';
import 'package:lirvelo/ui/now_playing/now_playing_scrim.dart';
import 'package:lirvelo/ui/now_playing/synced_lyrics_view.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;

/// Formats zero-padded Swiss studio queue coordinates (e.g. `03 / 14`).
String formatSwissQueueIndex(int currentIndex, int queueLength) {
  if (queueLength <= 0) return '00 / 00';
  final pos = (currentIndex + 1).clamp(1, queueLength);
  final width = queueLength >= 100 ? 3 : 2;
  return '${pos.toString().padLeft(width, '0')} / ${queueLength.toString().padLeft(width, '0')}';
}

/// Calibrated matte OLED-dark or warm archival-light ground for Minimal Focus.
Color minimalStudioGround(LirveloThemeTokens tokens) {
  return tokens.isLight ? const Color(0xFFF6F4EF) : Colors.black;
}

/// Mobile `Full-Bleed` layout (3B): Apple Music / Tidal editorial poster
/// composition — upper razor-sharp cover art dissolving smoothly via a
/// multi-stop gradient into a palette-matched lower editorial stage.
class FullBleedNowPlayingMobile extends StatefulWidget {
  const FullBleedNowPlayingMobile({
    super.key,
    required this.topTab,
    required this.coverPath,
    required this.title,
    required this.artist,
    required this.album,
    required this.formatInfo,
    required this.track,
    required this.isPlaying,
    required this.isLoading,
    required this.isShuffleEnabled,
    required this.repeatMode,
    required this.isFavorite,
    required this.isForeground,
    required this.errorMessage,
    required this.palette,
    required this.controller,
    required this.strings,
    required this.tokens,
    required this.actions,
  });

  final int topTab;
  final String? coverPath;
  final String title;
  final String artist;
  final String album;
  final String formatInfo;
  final rust_lib.Track? track;
  final bool isPlaying;
  final bool isLoading;
  final bool isShuffleEnabled;
  final RepeatMode repeatMode;
  final bool isFavorite;
  final bool isForeground;
  final String? errorMessage;
  final NowPlayingMeshPalette? palette;
  final PlaybackController controller;
  final AppStrings strings;
  final LirveloThemeTokens tokens;
  final NowPlayingViewActions actions;

  @override
  State<FullBleedNowPlayingMobile> createState() =>
      _FullBleedNowPlayingMobileState();
}

class _FullBleedNowPlayingMobileState extends State<FullBleedNowPlayingMobile> {
  double _dragDx = 0.0;

  Widget _buildPosterCover(BuildContext context, Alignment alignment) {
    final trimmed = widget.coverPath?.trim();
    final seed = ArtworkThumbnail.sleeveFor(
      widget.track?.album,
      widget.track?.title ?? widget.title,
    );
    final mq = MediaQuery.of(context);
    final decodePx =
        (math.max(mq.size.width, mq.size.height * 0.76) * mq.devicePixelRatio)
            .ceil()
            .clamp(720, 1440);
    final sleeveFallback = FittedBox(
      fit: BoxFit.cover,
      alignment: alignment,
      child: DesktopSleeve(name: seed, size: 640, radius: 0),
    );
    if (trimmed != null && ArtworkThumbnail.isValidCoverFile(trimmed)) {
      return Image(
        image: highResArtworkImage(
          trimmed,
          decodePx,
          widget.track?.fileModified.toInt() ?? 0,
        ),
        key: Key(
          'full_bleed_cover_${trimmed}_${widget.track?.fileModified ?? 0}',
        ),
        fit: BoxFit.cover,
        alignment: alignment,
        filterQuality: FilterQuality.high,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) {
          ArtworkThumbnail.markCoverInvalid(trimmed);
          return sleeveFallback;
        },
      );
    }
    return sleeveFallback;
  }

  @override
  Widget build(BuildContext context) {
    final scrimSpec = FullBleedScrimSpec.resolve(widget.tokens, widget.palette);
    final overlayTokens = scrimSpec.toOverlayTokens(widget.tokens);
    final isLyrics = widget.topTab == 1;
    final size = MediaQuery.sizeOf(context);
    final isLandscapeViewport = size.width > size.height && size.width >= 560;
    final posterHeight = isLyrics ? size.height : size.height * 0.74;

    return Theme(
      data: overlayTokens.toThemeData(),
      child: ColoredBox(
        color: scrimSpec.canvasColor,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (isLandscapeViewport && !isLyrics) ...[
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: size.width * 0.50,
                child: RepaintBoundary(
                  child: _buildPosterCover(context, Alignment.center),
                ),
              ),
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: size.width * 0.50,
                child: ColoredBox(color: scrimSpec.tintWash),
              ),
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: size.width * 0.50,
                child: DecoratedBox(
                  key: const Key('full_bleed_scrim_overlay'),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      stops: const [0.0, 0.52, 0.80, 1.0],
                      colors: [
                        Colors.transparent,
                        Colors.transparent,
                        scrimSpec.canvasColor.withValues(alpha: 0.68),
                        scrimSpec.canvasColor,
                      ],
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: 100 + MediaQuery.paddingOf(context).top,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0, .76, 1],
                      colors: [
                        scrimSpec.topBarScrim,
                        scrimSpec.topBarScrim,
                        Colors.transparent,
                      ],
                    ),
                  ),
                ),
              ),
            ] else ...[
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: posterHeight,
                child: RepaintBoundary(
                  child: _buildPosterCover(context, Alignment.topCenter),
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: posterHeight,
                child: ColoredBox(color: scrimSpec.tintWash),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: posterHeight,
                child: DecoratedBox(
                  key: const Key('full_bleed_scrim_overlay'),
                  decoration: BoxDecoration(
                    gradient: isLyrics
                        ? LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              scrimSpec.lyricsScrim,
                              scrimSpec.lyricsScrim,
                              scrimSpec.canvasColor,
                            ],
                          )
                        : LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            stops: const [
                              0,
                              .19,
                              .34,
                              .48,
                              .55,
                              .64,
                              .74,
                              .86,
                              .95,
                              1,
                            ],
                            colors: [
                              scrimSpec.topBarScrim,
                              scrimSpec.topBarScrim,
                              scrimSpec.midWindowScrim,
                              scrimSpec.midWindowScrim,
                              for (final t in [.06, .26, .62, .9, .99, 1.0])
                                Color.lerp(
                                  scrimSpec.midWindowScrim,
                                  scrimSpec.canvasColor,
                                  t,
                                )!,
                            ],
                          ),
                  ),
                ),
              ),
            ],
            Scaffold(
              backgroundColor: Colors.transparent,
              body: SafeArea(
                child: Column(
                  children: [
                    NowPlayingTopBar(
                      topTab: widget.topTab,
                      strings: widget.strings,
                      tokens: overlayTokens,
                      actions: widget.actions,
                      pillSurfaceColor: scrimSpec.surfaceOverlay,
                      pillBorderColor: scrimSpec.borderOverlay,
                    ),
                    if (widget.errorMessage != null)
                      NowPlayingErrorBanner(
                        message: widget.errorMessage!,
                        controller: widget.controller,
                        tokens: overlayTokens,
                      ),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final isLandscape =
                              constraints.maxWidth > constraints.maxHeight &&
                              constraints.maxWidth >= 560;
                          if (isLandscape) {
                            return _buildLandscape(
                              constraints,
                              overlayTokens,
                              scrimSpec,
                            );
                          }
                          return _buildPortrait(
                            constraints,
                            overlayTokens,
                            scrimSpec,
                            isLyrics,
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

  Widget _buildOpenCoverGestureZone(double minHeight) {
    return GestureDetector(
      key: const Key('now_playing_cover_swipe_area'),
      behavior: HitTestBehavior.opaque,
      dragStartBehavior: DragStartBehavior.down,
      onVerticalDragStart: widget.actions.onDragStart,
      onVerticalDragUpdate: widget.actions.onDragUpdate,
      onVerticalDragEnd: widget.actions.onDragEnd,
      onVerticalDragCancel: widget.actions.onDragCancel,
      onHorizontalDragStart: (_) => _dragDx = 0.0,
      onHorizontalDragUpdate: (d) => _dragDx += d.delta.dx,
      onHorizontalDragCancel: () => _dragDx = 0.0,
      onHorizontalDragEnd: (details) {
        final dx = _dragDx;
        final velocity = details.primaryVelocity ?? 0.0;
        _dragDx = 0.0;
        if (dx < -48 || velocity < -180) {
          HapticFeedback.selectionClick();
          widget.controller.next();
        } else if (dx > 48 || velocity > 180) {
          HapticFeedback.selectionClick();
          widget.controller.previous();
        }
      },
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: minHeight),
        child: const SizedBox.expand(),
      ),
    );
  }

  Widget _buildPortrait(
    BoxConstraints constraints,
    LirveloThemeTokens overlayTokens,
    FullBleedScrimSpec scrimSpec,
    bool isLyrics,
  ) {
    return Column(
      children: [
        Expanded(
          child: isLyrics
              ? const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: SyncedLyricsView(),
                )
              : _buildOpenCoverGestureZone(96),
        ),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: math.max(0.0, constraints.maxHeight * 0.62),
          ),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                top: -64,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0.0, 0.10, 1.0],
                      colors: [
                        Colors.transparent,
                        scrimSpec.deckScrimStart,
                        scrimSpec.canvasColor,
                      ],
                    ),
                  ),
                ),
              ),
              SingleChildScrollView(
                padding: const EdgeInsets.only(top: 8, bottom: 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (widget.formatInfo.isNotEmpty &&
                        overlayTokens.showFormatBadges)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: NowPlayingFormatBadge(
                            formatInfo: widget.formatInfo,
                            tokens: overlayTokens,
                            surfaceColor: scrimSpec.surfaceOverlay,
                            borderColor: scrimSpec.borderOverlay,
                            textColor: scrimSpec.secondaryFg,
                          ),
                        ),
                      ),
                    NowPlayingTrackMetaRow(
                      title: widget.title,
                      artist: widget.artist,
                      album: widget.album,
                      track: widget.track,
                      isFavorite: widget.isFavorite,
                      isForeground: widget.isForeground,
                      strings: widget.strings,
                      tokens: overlayTokens,
                      actions: widget.actions,
                      titleFontSize: 26,
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 2,
                      ),
                      child: RepaintBoundary(child: IsolatedSeekBar()),
                    ),
                    NowPlayingTransportRow(
                      isPlaying: widget.isPlaying,
                      isLoading: widget.isLoading,
                      isShuffleEnabled: widget.isShuffleEnabled,
                      repeatMode: widget.repeatMode,
                      controller: widget.controller,
                      strings: widget.strings,
                      tokens: overlayTokens,
                      playButtonBackground: scrimSpec.primaryFg,
                      playButtonForeground: const Color(0xFF0A0D12),
                      inactiveControlColor: scrimSpec.inactiveIconFg,
                    ),
                    const SizedBox(height: 2),
                    Center(
                      child: NowPlayingSwipeUpHint(
                        plain: true,
                        strings: widget.strings,
                        tokens: overlayTokens,
                        onTapQueue: widget.actions.onShowQueueSheet,
                        onTriggerSwipeUp: widget.actions.onTriggerSwipeUpAction,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildLandscape(
    BoxConstraints constraints,
    LirveloThemeTokens overlayTokens,
    FullBleedScrimSpec scrimSpec,
  ) {
    return Row(
      children: [
        Expanded(
          flex: 5,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: widget.topTab == 1
                ? const SyncedLyricsView()
                : _buildOpenCoverGestureZone(96),
          ),
        ),
        Expanded(
          flex: 6,
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.formatInfo.isNotEmpty &&
                    overlayTokens.showFormatBadges)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: NowPlayingFormatBadge(
                        formatInfo: widget.formatInfo,
                        tokens: overlayTokens,
                        surfaceColor: scrimSpec.surfaceOverlay,
                        borderColor: scrimSpec.borderOverlay,
                        textColor: scrimSpec.secondaryFg,
                      ),
                    ),
                  ),
                NowPlayingTrackMetaRow(
                  title: widget.title,
                  artist: widget.artist,
                  album: widget.album,
                  track: widget.track,
                  isFavorite: widget.isFavorite,
                  isForeground: widget.isForeground,
                  strings: widget.strings,
                  tokens: overlayTokens,
                  actions: widget.actions,
                  titleFontSize: 22,
                ),
                const SizedBox(height: 4),
                const RepaintBoundary(child: IsolatedSeekBar()),
                NowPlayingTransportRow(
                  isPlaying: widget.isPlaying,
                  isLoading: widget.isLoading,
                  isShuffleEnabled: widget.isShuffleEnabled,
                  repeatMode: widget.repeatMode,
                  controller: widget.controller,
                  strings: widget.strings,
                  tokens: overlayTokens,
                  playButtonBackground: scrimSpec.primaryFg,
                  playButtonForeground: const Color(0xFF0A0D12),
                  inactiveControlColor: scrimSpec.inactiveIconFg,
                ),
                const SizedBox(height: 4),
                Center(
                  child: NowPlayingSwipeUpHint(
                    plain: true,
                    strings: widget.strings,
                    tokens: overlayTokens,
                    onTapQueue: widget.actions.onShowQueueSheet,
                    onTriggerSwipeUp: widget.actions.onTriggerSwipeUpAction,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Mobile `Minimal Focus` layout (3B): Swiss / Dieter Rams / Teenage
/// Matte artwork view with a hairline timeline and separated utility actions.
class MinimalFocusNowPlayingMobile extends ConsumerWidget {
  const MinimalFocusNowPlayingMobile({
    super.key,
    required this.topTab,
    required this.coverPath,
    required this.title,
    required this.artist,
    required this.album,
    required this.track,
    required this.isPlaying,
    required this.isLoading,
    required this.isShuffleEnabled,
    required this.repeatMode,
    required this.isFavorite,
    required this.isForeground,
    required this.errorMessage,
    required this.controller,
    required this.strings,
    required this.tokens,
    required this.actions,
  });

  final int topTab;
  final String? coverPath;
  final String title;
  final String artist;
  final String album;
  final rust_lib.Track? track;
  final bool isPlaying;
  final bool isLoading;
  final bool isShuffleEnabled;
  final RepeatMode repeatMode;
  final bool isFavorite;
  final bool isForeground;
  final String? errorMessage;
  final PlaybackController controller;
  final AppStrings strings;
  final LirveloThemeTokens tokens;
  final NowPlayingViewActions actions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (currentIndex, queueLength) = ref.watch(
      playbackControllerProvider.select(
        (s) => (s.value?.currentIndex ?? 0, s.value?.queue.length ?? 0),
      ),
    );
    final studioBg = minimalStudioGround(tokens);
    final indexLabel = formatSwissQueueIndex(currentIndex, queueLength);
    final formatSpecs = formatTrackAudioSpecs(track).toUpperCase();
    final technicalStrip = (formatSpecs.isNotEmpty && tokens.showFormatBadges)
        ? formatSpecs
        : '';

    return RepaintBoundary(
      child: Container(
        color: studioBg,
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: SafeArea(
            child: Column(
              children: [
                GestureDetector(
                  key: const Key('now_playing_dismiss_handle'),
                  behavior: HitTestBehavior.translucent,
                  dragStartBehavior: DragStartBehavior.down,
                  onVerticalDragStart: actions.onDragStart,
                  onVerticalDragUpdate: actions.onDragUpdate,
                  onVerticalDragEnd: actions.onDragEnd,
                  onVerticalDragCancel: actions.onDragCancel,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                    child: Row(
                      children: [
                        IconButton(
                          icon: Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 28,
                            color: tokens.textColor,
                          ),
                          onPressed: actions.onClose,
                          tooltip: strings.close,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                child: Text(
                                  indexLabel,
                                  key: const Key('minimal_focus_index_datum'),
                                  style: tokens.bodyStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: 1.5,
                                    color: tokens.subtextColor,
                                    fontFeatures: kTabularFigures,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        SleepTimerBadge(
                          key: const Key('sleep_timer_badge'),
                          strings: strings,
                          tokens: tokens,
                        ),
                        NowPlayingStyleButton(strings: strings, tokens: tokens),
                        IconButton(
                          icon: Icon(
                            topTab == 1
                                ? ActionIcons.albumInactive
                                : ActionIcons.lyricsOff,
                            size: 20,
                            color: topTab == 1
                                ? tokens.accentColor
                                : tokens.subtextColor,
                          ),
                          onPressed: () =>
                              actions.onSelectTopTab(topTab == 1 ? 0 : 1),
                          tooltip: topTab == 1
                              ? strings.coverTab
                              : strings.lyricsTab,
                        ),
                        IconButton(
                          icon: Icon(ActionIcons.more, color: tokens.textColor),
                          onPressed: actions.onShowMoreMenu,
                          tooltip: strings.tooltipMore,
                        ),
                      ],
                    ),
                  ),
                ),
                if (errorMessage != null)
                  NowPlayingErrorBanner(
                    message: errorMessage!,
                    controller: controller,
                    tokens: tokens,
                  ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final isLandscape =
                          constraints.maxWidth > constraints.maxHeight &&
                          constraints.maxWidth >= 560;
                      if (isLandscape) {
                        return _buildLandscape(constraints, technicalStrip);
                      }
                      return _buildPortrait(constraints, technicalStrip);
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGalleryArtwork(double artworkSize) {
    return KeyedSubtree(
      key: const Key('minimal_focus_gallery_frame'),
      child: NowPlayingCoverGestureStage(
        artworkSize: artworkSize,
        coverPath: coverPath,
        cacheRevision: track?.fileModified.toInt() ?? 0,
        isPlaying: isPlaying,
        controller: controller,
        tokens: tokens,
        actions: actions,
        showVinyl: false,
        scaleWhenPaused: false,
        highRes: true,
        artworkRadius: math.min(tokens.radiusMd, 8.0),
        artworkBorderWidth: 0,
      ),
    );
  }

  Widget _buildTechnicalStrip(String technicalStrip) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (technicalStrip.isNotEmpty) ...[
            Text(
              technicalStrip,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tokens.bodyStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.4,
                color: tokens.subtextColor,
                fontFeatures: kTabularFigures,
              ),
            ),
            const SizedBox(height: 6),
          ],
          Container(
            height: 1,
            color: tokens.borderColor.withValues(alpha: 0.45),
          ),
        ],
      ),
    );
  }

  Widget _buildTransport() => MinimalTransport(
    queue: actions.onShowQueueSheet,
    favorite: PlaybackMotion(
      key: ValueKey(track?.id),
      favorite: isFavorite,
      child: IconButton(
        icon: Icon(
          isFavorite ? ActionIcons.favoriteOn : ActionIcons.favoriteOff,
          size: 20,
          color: isFavorite ? tokens.accentColor : tokens.subtextColor,
        ),
        onPressed: track != null
            ? () => actions.onToggleFavorite(track!.id.toInt())
            : null,
        tooltip: strings.tooltipFavorite,
      ),
    ),

    isPlaying: isPlaying,
    isLoading: isLoading,
    isShuffleEnabled: isShuffleEnabled,
    repeatMode: repeatMode,
    controller: controller,
    strings: strings,
    tokens: tokens,
  );

  Widget _buildPortrait(BoxConstraints constraints, String technicalStrip) {
    final artworkSize = math
        .min(constraints.maxWidth - 72, constraints.maxHeight * 0.44)
        .clamp(112.0, 310.0);

    return Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 36),
            child: topTab == 1
                ? const SyncedLyricsView()
                : _buildGalleryArtwork(artworkSize),
          ),
        ),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: math.max(0.0, constraints.maxHeight * 0.54),
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildTechnicalStrip(technicalStrip),
                const SizedBox(height: 6),
                NowPlayingTrackMetaRow(
                  title: title,
                  artist: artist,
                  album: album,
                  track: track,
                  isFavorite: isFavorite,
                  isForeground: isForeground,
                  strings: strings,
                  tokens: tokens,
                  actions: actions,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 28,
                    vertical: 4,
                  ),
                  titleFontSize: 22,
                  centered: true,
                  showTrailingActions: false,
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 26, vertical: 2),
                  child: RepaintBoundary(
                    child: IsolatedSeekBar(hairline: true),
                  ),
                ),
                const SizedBox(height: 4),
                _buildTransport(),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildLandscape(BoxConstraints constraints, String technicalStrip) {
    final artworkSize = math
        .min(constraints.maxWidth * 0.34, constraints.maxHeight - 28)
        .clamp(112.0, 232.0);

    return Row(
      children: [
        Expanded(
          flex: 5,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: topTab == 1
                ? const SyncedLyricsView()
                : _buildGalleryArtwork(artworkSize),
          ),
        ),
        Container(
          width: 1,
          height: math.max(100.0, constraints.maxHeight - 40),
          color: tokens.borderColor.withValues(alpha: 0.45),
        ),
        Expanded(
          flex: 6,
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildTechnicalStrip(technicalStrip),
                const SizedBox(height: 4),
                NowPlayingTrackMetaRow(
                  title: title,
                  artist: artist,
                  album: album,
                  track: track,
                  isFavorite: isFavorite,
                  isForeground: isForeground,
                  strings: strings,
                  tokens: tokens,
                  actions: actions,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 28,
                    vertical: 4,
                  ),
                  titleFontSize: 20,
                  centered: true,
                  showTrailingActions: false,
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 26, vertical: 2),
                  child: RepaintBoundary(
                    child: IsolatedSeekBar(hairline: true),
                  ),
                ),
                _buildTransport(),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Mobile `Lyrics-First` layout (3C): compact top track strip, expansive
/// synchronized lyrics stage (~70% viewport), and slim bottom scrub + transport deck.
class LyricsFirstNowPlayingMobile extends StatelessWidget {
  const LyricsFirstNowPlayingMobile({
    super.key,
    required this.coverPath,
    required this.title,
    required this.artist,
    required this.album,
    required this.track,
    required this.isPlaying,
    required this.isLoading,
    required this.isShuffleEnabled,
    required this.repeatMode,
    required this.isFavorite,
    required this.errorMessage,
    required this.showGlow,
    required this.richGlow,
    required this.glowColor,
    required this.hasGlow,
    required this.controller,
    required this.strings,
    required this.tokens,
    required this.actions,
  });

  final String? coverPath;
  final String title;
  final String artist;
  final String album;
  final rust_lib.Track? track;
  final bool isPlaying;
  final bool isLoading;
  final bool isShuffleEnabled;
  final RepeatMode repeatMode;
  final bool isFavorite;
  final String? errorMessage;
  final bool showGlow;
  final bool richGlow;
  final Color glowColor;
  final bool hasGlow;
  final PlaybackController controller;
  final AppStrings strings;
  final LirveloThemeTokens tokens;
  final NowPlayingViewActions actions;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: Container(
        color: tokens.backgroundColor,
        child: Stack(
          children: [
            if (showGlow)
              Positioned.fill(
                child: RepaintBoundary(
                  child: AlbumAmbientBackground(
                    rich: richGlow,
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
                    GestureDetector(
                      key: const Key('now_playing_dismiss_handle'),
                      behavior: HitTestBehavior.translucent,
                      dragStartBehavior: DragStartBehavior.down,
                      onVerticalDragStart: actions.onDragStart,
                      onVerticalDragUpdate: actions.onDragUpdate,
                      onVerticalDragEnd: actions.onDragEnd,
                      onVerticalDragCancel: actions.onDragCancel,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                        child: Row(
                          children: [
                            IconButton(
                              constraints: const BoxConstraints.tightFor(
                                width: 40,
                                height: 40,
                              ),
                              padding: EdgeInsets.zero,
                              icon: Icon(
                                Icons.keyboard_arrow_down_rounded,
                                size: 28,
                                color: tokens.textColor,
                              ),
                              onPressed: actions.onClose,
                              tooltip: strings.close,
                            ),
                            const SizedBox(width: 4),
                            ArtworkThumbnail(
                              coverPath: coverPath,
                              cacheRevision: track?.fileModified.toInt() ?? 0,
                              sleeveName:
                                  defaultTargetPlatform ==
                                      TargetPlatform.android
                                  ? ArtworkThumbnail.sleeveFor(album, title)
                                  : null,
                              size: 40,
                              tokens: tokens,
                              radius: tokens.radiusSm,
                              cacheWidth: 128,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: tokens.displayStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.textColor,
                                    ),
                                  ),
                                  InkWell(
                                    key: const Key('now_playing_artist_tap'),
                                    borderRadius: BorderRadius.circular(4),
                                    onTap: track != null
                                        ? () =>
                                              actions.onNavigateToArtist(track!)
                                        : null,
                                    child: Text(
                                      '$artist • $album',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: tokens.subtextColor,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            SleepTimerBadge(
                              key: const Key('sleep_timer_badge'),
                              strings: strings,
                              tokens: tokens,
                            ),
                            NowPlayingStyleButton(
                              strings: strings,
                              tokens: tokens,
                            ),
                            PlaybackMotion(
                              key: ValueKey(track?.id),
                              favorite: isFavorite,
                              child: IconButton(
                                constraints: const BoxConstraints.tightFor(
                                  width: 38,
                                  height: 38,
                                ),
                                padding: EdgeInsets.zero,
                                icon: Icon(
                                  isFavorite
                                      ? ActionIcons.favoriteOn
                                      : ActionIcons.favoriteOff,
                                  size: 20,
                                  color: isFavorite
                                      ? tokens.accentColor
                                      : tokens.subtextColor,
                                ),
                                onPressed: track != null
                                    ? () => actions.onToggleFavorite(
                                        track!.id.toInt(),
                                      )
                                    : null,
                                tooltip: strings.tooltipFavorite,
                              ),
                            ),
                            IconButton(
                              constraints: const BoxConstraints.tightFor(
                                width: 38,
                                height: 38,
                              ),
                              padding: EdgeInsets.zero,
                              icon: Icon(
                                ActionIcons.more,
                                size: 21,
                                color: tokens.textColor,
                              ),
                              onPressed: actions.onShowMoreMenu,
                              tooltip: strings.tooltipMore,
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (errorMessage != null)
                      NowPlayingErrorBanner(
                        message: errorMessage!,
                        controller: controller,
                        tokens: tokens,
                      ),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final isLandscape =
                              constraints.maxWidth > constraints.maxHeight &&
                              constraints.maxWidth >= 560;
                          final transport = NowPlayingTransportRow(
                            isPlaying: isPlaying,
                            isLoading: isLoading,
                            isShuffleEnabled: isShuffleEnabled,
                            repeatMode: repeatMode,
                            controller: controller,
                            strings: strings,
                            tokens: tokens,
                            compact: true,
                          );
                          final seekRow = Row(
                            children: [
                              const Expanded(
                                child: RepaintBoundary(
                                  child: IsolatedSeekBar(),
                                ),
                              ),
                              IconButton(
                                icon: Icon(
                                  ActionIcons.queue,
                                  size: 20,
                                  color: tokens.subtextColor,
                                ),
                                onPressed: actions.onShowQueueSheet,
                                tooltip: strings.menuQueue,
                              ),
                            ],
                          );
                          if (isLandscape) {
                            return Column(
                              children: [
                                Expanded(
                                  child: Row(
                                    children: [
                                      Expanded(
                                        flex: 5,
                                        child: SingleChildScrollView(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 8,
                                          ),
                                          child: Column(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            children: [
                                              NowPlayingCoverGestureStage(
                                                artworkSize: math
                                                    .min(
                                                      constraints.maxWidth *
                                                          0.28,
                                                      constraints.maxHeight *
                                                          0.44,
                                                    )
                                                    .clamp(96.0, 170.0),
                                                coverPath: coverPath,
                                                cacheRevision:
                                                    track?.fileModified
                                                        .toInt() ??
                                                    0,
                                                isPlaying: isPlaying,
                                                controller: controller,
                                                tokens: tokens,
                                                actions: actions,
                                                showVinyl: false,
                                                scaleWhenPaused: false,
                                              ),
                                              const SizedBox(height: 8),
                                              seekRow,
                                            ],
                                          ),
                                        ),
                                      ),
                                      const Expanded(
                                        flex: 6,
                                        child: Padding(
                                          padding: EdgeInsets.only(right: 12),
                                          child: SyncedLyricsView(),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                transport,
                              ],
                            );
                          }

                          return Column(
                            children: [
                              const Expanded(
                                child: Padding(
                                  padding: EdgeInsets.symmetric(horizontal: 8),
                                  child: SyncedLyricsView(),
                                ),
                              ),
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxHeight: math.max(
                                    0.0,
                                    constraints.maxHeight * 0.36,
                                  ),
                                ),
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: tokens.surfaceColor.withValues(
                                      alpha: 0.92,
                                    ),
                                    border: Border(
                                      top: BorderSide(
                                        color: tokens.borderColor.withValues(
                                          alpha: 0.55,
                                        ),
                                      ),
                                    ),
                                  ),
                                  child: SingleChildScrollView(
                                    padding: const EdgeInsets.fromLTRB(
                                      12,
                                      4,
                                      12,
                                      8,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [seekRow, transport],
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
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Mobile `Ambient Mesh` layout (3D): performance-gated organic luminous
/// aura backdrop paired with glowing floating artwork and a 1px luminous
/// rimmed translucent tonal control deck (zero `BackdropFilter`).
class AmbientMeshNowPlayingMobile extends StatelessWidget {
  const AmbientMeshNowPlayingMobile({
    super.key,
    required this.topTab,
    required this.coverPath,
    required this.title,
    required this.artist,
    required this.album,
    required this.formatInfo,
    required this.track,
    required this.isPlaying,
    required this.isLoading,
    required this.isShuffleEnabled,
    required this.repeatMode,
    required this.isFavorite,
    required this.isForeground,
    required this.errorMessage,
    required this.palette,
    required this.controller,
    required this.strings,
    required this.tokens,
    required this.actions,
  });

  final int topTab;
  final String? coverPath;
  final String title;
  final String artist;
  final String album;
  final String formatInfo;
  final rust_lib.Track? track;
  final bool isPlaying;
  final bool isLoading;
  final bool isShuffleEnabled;
  final RepeatMode repeatMode;
  final bool isFavorite;
  final bool isForeground;
  final String? errorMessage;
  final NowPlayingMeshPalette? palette;
  final PlaybackController controller;
  final AppStrings strings;
  final LirveloThemeTokens tokens;
  final NowPlayingViewActions actions;

  @override
  Widget build(BuildContext context) {
    final fallbackSpot = tokens.dynamicCoverTheme && track != null
        ? DesktopSleeve.spotColor(
            ArtworkThumbnail.sleeveFor(track!.album, track!.title),
          )
        : null;
    final meshSpec = AmbientMeshColorSpec.fromPalette(
      tokens: tokens,
      palette: palette,
      fallbackSpotColor: fallbackSpot,
    );
    final trimmedPath = coverPath?.trim();
    final auraImage =
        (tokens.dynamicCoverTheme &&
            trimmedPath != null &&
            trimmedPath.isNotEmpty)
        ? NowPlayingPaletteService.peekAuraImage((
            trimmedPath,
            track?.fileModified,
          ))
        : null;
    final overlayTokens = meshSpec.toOverlayTokens(tokens);

    return Theme(
      data: overlayTokens.toThemeData(),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: AmbientMeshBackdrop(
              key: ValueKey(tokens.dynamicCoverTheme),
              spec: meshSpec,
              isForeground: isForeground,
              auraImage: auraImage,
            ),
          ),
          Scaffold(
            backgroundColor: Colors.transparent,
            body: SafeArea(
              child: Column(
                children: [
                  NowPlayingTopBar(
                    topTab: topTab,
                    strings: strings,
                    tokens: overlayTokens,
                    actions: actions,
                    pillSurfaceColor: meshSpec.cardSurface,
                    pillBorderColor: meshSpec.rimColor,
                  ),
                  if (errorMessage != null)
                    NowPlayingErrorBanner(
                      message: errorMessage!,
                      controller: controller,
                      tokens: overlayTokens,
                    ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final isLandscape =
                            constraints.maxWidth > constraints.maxHeight &&
                            constraints.maxWidth >= 560;
                        if (isLandscape) {
                          return _buildLandscape(
                            constraints,
                            overlayTokens,
                            meshSpec,
                          );
                        }
                        return _buildPortrait(
                          constraints,
                          overlayTokens,
                          meshSpec,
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
    );
  }

  List<BoxShadow> _artworkGlowShadows(AmbientMeshColorSpec meshSpec) => [
    BoxShadow(
      color: meshSpec.ambientGlowColor.withValues(alpha: 0.42),
      blurRadius: 44,
      spreadRadius: 1,
      offset: const Offset(0, 14),
    ),
    BoxShadow(
      color: Colors.black.withValues(alpha: 0.38),
      blurRadius: 24,
      offset: const Offset(0, 10),
    ),
  ];

  Widget _buildPortrait(
    BoxConstraints constraints,
    LirveloThemeTokens overlayTokens,
    AmbientMeshColorSpec meshSpec,
  ) {
    final artworkSize = math
        .min(constraints.maxWidth - 64, constraints.maxHeight * 0.44)
        .clamp(110.0, 320.0);

    return Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: topTab == 1
                ? const SyncedLyricsView()
                : NowPlayingCoverGestureStage(
                    artworkSize: artworkSize,
                    coverPath: coverPath,
                    cacheRevision: track?.fileModified.toInt() ?? 0,
                    isPlaying: isPlaying,
                    controller: controller,
                    tokens: overlayTokens,
                    actions: actions,
                    showVinyl: false,
                    scaleWhenPaused: false,
                    highRes: true,
                    artworkBorderWidth: 0,
                    artworkShadows: _artworkGlowShadows(meshSpec),
                  ),
          ),
        ),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: math.max(0.0, constraints.maxHeight * 0.58),
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                NowPlayingTrackMetaRow(
                  centered: true,
                  title: title,
                  artist: artist,
                  album: album,
                  track: track,
                  isFavorite: isFavorite,
                  isForeground: isForeground,
                  strings: strings,
                  tokens: overlayTokens,
                  actions: actions,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 4,
                  ),
                  titleFontSize: 21,
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 2,
                  ),
                  child: AmbientTimelineGlow(
                    color: meshSpec.accentFg,
                    child: const RepaintBoundary(child: IsolatedSeekBar()),
                  ),
                ),
                NowPlayingTransportRow(
                  isPlaying: isPlaying,
                  isLoading: isLoading,
                  isShuffleEnabled: isShuffleEnabled,
                  repeatMode: repeatMode,
                  controller: controller,
                  strings: strings,
                  tokens: overlayTokens,
                  inactiveControlColor: meshSpec.inactiveIconFg,
                ),
                if (formatInfo.isNotEmpty &&
                    overlayTokens.showFormatBadges) ...[
                  const SizedBox(height: 2),
                  NowPlayingFormatBadge(
                    formatInfo: formatInfo,
                    tokens: overlayTokens,
                    surfaceColor: meshSpec.cardSurface,
                    borderColor: meshSpec.rimColor,
                    textColor: meshSpec.secondaryFg,
                  ),
                ],
                const SizedBox(height: 4),
                NowPlayingSwipeUpHint(
                  plain: true,
                  strings: strings,
                  tokens: overlayTokens,
                  onTapQueue: actions.onShowQueueSheet,
                  onTriggerSwipeUp: actions.onTriggerSwipeUpAction,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildLandscape(
    BoxConstraints constraints,
    LirveloThemeTokens overlayTokens,
    AmbientMeshColorSpec meshSpec,
  ) {
    final artworkSize = math
        .min(constraints.maxWidth * 0.34, constraints.maxHeight - 32)
        .clamp(110.0, 240.0);

    return Row(
      children: [
        Expanded(
          flex: 5,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: topTab == 1
                ? const SyncedLyricsView()
                : NowPlayingCoverGestureStage(
                    artworkSize: artworkSize,
                    coverPath: coverPath,
                    cacheRevision: track?.fileModified.toInt() ?? 0,
                    isPlaying: isPlaying,
                    controller: controller,
                    tokens: overlayTokens,
                    actions: actions,
                    showVinyl: false,
                    scaleWhenPaused: false,
                    highRes: true,
                    artworkBorderWidth: 0,
                    artworkShadows: _artworkGlowShadows(meshSpec),
                  ),
          ),
        ),
        Expanded(
          flex: 6,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(8, 18, 16, 18),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                NowPlayingTrackMetaRow(
                  centered: true,
                  title: title,
                  artist: artist,
                  album: album,
                  track: track,
                  isFavorite: isFavorite,
                  isForeground: isForeground,
                  strings: strings,
                  tokens: overlayTokens,
                  actions: actions,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 4,
                  ),
                  titleFontSize: 20,
                ),
                AmbientTimelineGlow(
                  color: meshSpec.accentFg,
                  child: const RepaintBoundary(child: IsolatedSeekBar()),
                ),
                NowPlayingTransportRow(
                  isPlaying: isPlaying,
                  isLoading: isLoading,
                  isShuffleEnabled: isShuffleEnabled,
                  repeatMode: repeatMode,
                  controller: controller,
                  strings: strings,
                  tokens: overlayTokens,
                  inactiveControlColor: meshSpec.inactiveIconFg,
                ),
                if (formatInfo.isNotEmpty && overlayTokens.showFormatBadges)
                  NowPlayingFormatBadge(
                    formatInfo: formatInfo,
                    tokens: overlayTokens,
                    surfaceColor: meshSpec.cardSurface,
                    borderColor: meshSpec.rimColor,
                    textColor: meshSpec.secondaryFg,
                  ),
                const SizedBox(height: 4),
                NowPlayingSwipeUpHint(
                  plain: true,
                  strings: strings,
                  tokens: overlayTokens,
                  onTapQueue: actions.onShowQueueSheet,
                  onTriggerSwipeUp: actions.onTriggerSwipeUpAction,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
