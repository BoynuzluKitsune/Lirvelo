import 'package:lirvelo/ui/components/action_icons.dart';

import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/core/online_consent.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/theme/dynamic_cover_theme_service.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/components/playback_motion.dart';
import 'package:lirvelo/ui/components/waveform_seekbar.dart';
import 'package:lirvelo/ui/navigation/desktop_sleeve.dart';
import 'package:lirvelo/ui/now_playing/ambient_mesh_backdrop.dart';
import 'package:lirvelo/ui/now_playing/lyrics_search_sheet.dart';
import 'package:lirvelo/ui/now_playing/now_playing_controls.dart';
import 'package:lirvelo/ui/now_playing/now_playing_palette.dart';
import 'package:lirvelo/ui/now_playing/now_playing_scrim.dart';
import 'package:lirvelo/ui/now_playing/synced_lyrics_view.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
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

Color _ensureContrastOn(
  Color foreground,
  Color background, {
  required double minRatio,
  required bool lighten,
}) {
  if (wcagContrastRatio(foreground, background) >= minRatio) return foreground;
  final hct = Hct.fromInt(foreground.toARGB32());
  var tone = hct.tone;
  while (lighten ? tone <= 100.0 : tone >= 0.0) {
    final candidate = Color(Hct.from(hct.hue, hct.chroma, tone).toInt());
    if (wcagContrastRatio(candidate, background) >= minRatio) return candidate;
    tone += lighten ? 2.0 : -2.0;
  }
  return lighten ? const Color(0xFFF8FAFC) : const Color(0xFF111317);
}

LirveloThemeTokens _resolveMinimalTokens(
  LirveloThemeTokens tokens,
  Color studioBg,
) {
  final lighten = studioBg.computeLuminance() < 0.5;
  final primaryFg = _ensureContrastOn(
    tokens.textColor,
    studioBg,
    minRatio: 7.0,
    lighten: lighten,
  );
  final secondaryFg = _ensureContrastOn(
    tokens.subtextColor,
    studioBg,
    minRatio: 4.5,
    lighten: lighten,
  );
  final accentFg = _ensureContrastOn(
    tokens.accentColor,
    studioBg,
    minRatio: 4.5,
    lighten: lighten,
  );
  final onAccentFg =
      wcagContrastRatio(const Color(0xFF0A0D12), accentFg) >=
          wcagContrastRatio(const Color(0xFFF8FAFC), accentFg)
      ? const Color(0xFF0A0D12)
      : const Color(0xFFF8FAFC);
  final hairline = lighten ? const Color(0x2EFFFFFF) : const Color(0x29111317);
  return tokens.copyWith(
    backgroundColor: studioBg,
    surfaceColor: lighten ? const Color(0xFF121418) : const Color(0xFFECEAE4),
    textColor: primaryFg,
    subtextColor: secondaryFg,
    accentColor: accentFg,
    onAccentColorOverride: onAccentFg,
    borderColor: hairline,
  );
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
    final safeHeight =
        MediaQuery.sizeOf(context).height -
        MediaQuery.paddingOf(context).vertical;
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final isShort =
        isShortNowPlayingViewport(safeHeight, textScale) ||
        constraints.maxHeight < 500;

    if (isLyrics) {
      return Column(
        children: [
          const Expanded(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: SyncedLyricsView(),
            ),
          ),
          ColoredBox(
            color: scrimSpec.canvasColor,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 20, vertical: 2),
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
                  playButtonBackground: overlayTokens.accentColor,
                  playButtonForeground: overlayTokens.onAccentColor,
                  inactiveControlColor: scrimSpec.inactiveIconFg,
                ),
                if (!isShort)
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
      );
    }

    if (isShort) {
      final windowHeight = math.max(96.0, constraints.maxHeight * 0.24);
      return Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: windowHeight,
                    child: _buildOpenCoverGestureZone(96),
                  ),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          scrimSpec.deckScrimStart,
                          scrimSpec.canvasColor,
                        ],
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.only(top: 6, bottom: 4),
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
                            isPlaying: widget.isPlaying,
                            strings: widget.strings,
                            tokens: overlayTokens,
                            actions: widget.actions,
                            titleFontSize: 22,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          ColoredBox(
            color: scrimSpec.canvasColor,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 20, vertical: 2),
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
                  playButtonBackground: overlayTokens.accentColor,
                  playButtonForeground: overlayTokens.onAccentColor,
                  inactiveControlColor: scrimSpec.inactiveIconFg,
                ),
                if (constraints.maxHeight >= 460)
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
      );
    }

    return Column(
      children: [
        Expanded(child: _buildOpenCoverGestureZone(96)),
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
                      isPlaying: widget.isPlaying,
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
                      playButtonBackground: overlayTokens.accentColor,
                      playButtonForeground: overlayTokens.onAccentColor,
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
                  isPlaying: widget.isPlaying,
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
                  playButtonBackground: overlayTokens.accentColor,
                  playButtonForeground: overlayTokens.onAccentColor,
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
    final studioBg = minimalStudioGround(tokens);
    final minimalTokens = _resolveMinimalTokens(tokens, studioBg);

    return Theme(
      data: minimalTokens.toThemeDataFor(
        tokens.isLight ? Brightness.light : Brightness.dark,
      ),
      child: RepaintBoundary(
        child: Container(
          color: studioBg,
          child: Scaffold(
            backgroundColor: Colors.transparent,
            body: SafeArea(
              child: Column(
                children: [
                  NowPlayingTopBar(
                    topTab: topTab,
                    strings: strings,
                    tokens: minimalTokens,
                    actions: actions,
                  ),
                  if (errorMessage != null)
                    NowPlayingErrorBanner(
                      message: errorMessage!,
                      controller: controller,
                      tokens: minimalTokens,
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
                            minimalTokens,
                          );
                        }
                        return _buildPortrait(
                          context,
                          constraints,
                          minimalTokens,
                        );
                      },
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

  Widget _buildGalleryArtwork(
    double artworkSize,
    LirveloThemeTokens minimalTokens,
  ) {
    return KeyedSubtree(
      key: const Key('minimal_focus_gallery_frame'),
      child: NowPlayingCoverGestureStage(
        artworkSize: artworkSize,
        coverPath: coverPath,
        cacheRevision: track?.fileModified.toInt() ?? 0,
        isPlaying: isPlaying,
        controller: controller,
        tokens: minimalTokens,
        actions: actions,
        showVinyl: false,
        scaleWhenPaused: false,
        highRes: true,
        onLongPress: actions.onShowMoreMenu,
        artworkRadius: minimalTokens.cardRadius,
        artworkBorderColor: Colors.transparent,
        artworkBorderWidth: 0,
        artworkShadows: [
          BoxShadow(
            color: Colors.black.withValues(
              alpha: minimalTokens.isLight ? 0.12 : 0.34,
            ),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
    );
  }

  Widget _buildCenteredFavorite(LirveloThemeTokens minimalTokens) => Center(
    child: PlaybackMotion(
      key: ValueKey(track?.id),
      favorite: isFavorite,
      child: IconButton(
        key: const Key('minimal_focus_favorite_btn'),
        style: IconButton.styleFrom(minimumSize: const Size.square(48)),
        icon: Icon(
          isFavorite ? ActionIcons.favoriteOn : ActionIcons.favoriteOff,
          size: 22,
          color: isFavorite
              ? minimalTokens.accentColor
              : minimalTokens.subtextColor,
        ),
        onPressed: track != null
            ? () => actions.onToggleFavorite(track!.id.toInt())
            : null,
        tooltip: isFavorite
            ? strings.desktopFavoriteRemove
            : strings.desktopFavoriteAdd,
      ),
    ),
  );

  Widget _buildTransport(LirveloThemeTokens minimalTokens) =>
      NowPlayingTransportRow(
        isPlaying: isPlaying,
        isLoading: isLoading,
        isShuffleEnabled: isShuffleEnabled,
        repeatMode: repeatMode,
        controller: controller,
        strings: strings,
        tokens: minimalTokens,
      );

  Widget _buildPortrait(
    BuildContext context,
    BoxConstraints constraints,
    LirveloThemeTokens minimalTokens,
  ) {
    final safeHeight =
        MediaQuery.sizeOf(context).height -
        MediaQuery.paddingOf(context).vertical;
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final isShort =
        isShortNowPlayingViewport(safeHeight, textScale) ||
        constraints.maxHeight < 500;
    final artworkSize = math
        .min(constraints.maxWidth * 0.62, constraints.maxHeight * 0.36)
        .clamp(112.0, 240.0);

    if (topTab == 1) {
      return Column(
        children: [
          const Expanded(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 24),
              child: SyncedLyricsView(),
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 20, vertical: 2),
            child: RepaintBoundary(child: IsolatedSeekBar()),
          ),
          _buildTransport(minimalTokens),
          if (!isShort)
            NowPlayingSwipeUpHint(
              plain: true,
              strings: strings,
              tokens: minimalTokens,
              onTapQueue: actions.onShowQueueSheet,
              onTriggerSwipeUp: actions.onTriggerSwipeUpAction,
            ),
          const SizedBox(height: 6),
        ],
      );
    }

    if (isShort) {
      final shortSize = math.min(
        artworkSize,
        math.max(108.0, constraints.maxHeight * 0.32),
      );
      return Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 36),
                    child: _buildGalleryArtwork(shortSize, minimalTokens),
                  ),
                  const SizedBox(height: 8),
                  NowPlayingTrackMetaRow(
                    title: title,
                    artist: artist,
                    album: album,
                    track: track,
                    isFavorite: isFavorite,
                    isForeground: isForeground,
                    isPlaying: isPlaying,
                    strings: strings,
                    tokens: minimalTokens,
                    actions: actions,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 28,
                      vertical: 4,
                    ),
                    titleFontSize: 20,
                    centered: true,
                    showTrailingActions: false,
                  ),
                  _buildCenteredFavorite(minimalTokens),
                ],
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 20, vertical: 2),
            child: RepaintBoundary(child: IsolatedSeekBar()),
          ),
          _buildTransport(minimalTokens),
          const SizedBox(height: 6),
        ],
      );
    }

    return Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 36),
            child: _buildGalleryArtwork(artworkSize, minimalTokens),
          ),
        ),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: math.max(0.0, constraints.maxHeight * 0.56),
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                NowPlayingTrackMetaRow(
                  title: title,
                  artist: artist,
                  album: album,
                  track: track,
                  isFavorite: isFavorite,
                  isForeground: isForeground,
                  isPlaying: isPlaying,
                  strings: strings,
                  tokens: minimalTokens,
                  actions: actions,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 28,
                    vertical: 4,
                  ),
                  titleFontSize: 22,
                  centered: true,
                  showTrailingActions: false,
                ),
                _buildCenteredFavorite(minimalTokens),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                  child: RepaintBoundary(
                    child: IsolatedSeekBar(),
                  ),
                ),
                _buildTransport(minimalTokens),
                NowPlayingSwipeUpHint(
                  plain: true,
                  strings: strings,
                  tokens: minimalTokens,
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
    LirveloThemeTokens minimalTokens,
  ) {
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
                : _buildGalleryArtwork(artworkSize, minimalTokens),
          ),
        ),
        Container(
          width: 1,
          height: math.max(100.0, constraints.maxHeight - 40),
          color: minimalTokens.borderColor.withValues(alpha: 0.45),
        ),
        Expanded(
          flex: 6,
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                NowPlayingTrackMetaRow(
                  title: title,
                  artist: artist,
                  album: album,
                  track: track,
                  isFavorite: isFavorite,
                  isForeground: isForeground,
                  isPlaying: isPlaying,
                  strings: strings,
                  tokens: minimalTokens,
                  actions: actions,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 28,
                    vertical: 4,
                  ),
                  titleFontSize: 20,
                  centered: true,
                  showTrailingActions: false,
                ),
                _buildCenteredFavorite(minimalTokens),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 20, vertical: 2),
                  child: RepaintBoundary(
                    child: IsolatedSeekBar(),
                  ),
                ),
                _buildTransport(minimalTokens),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Mobile `Lyrics-First` layout (3C): compact top track strip, left-aligned
/// `Sözler · Kapak` underline tabs, expansive synchronized lyrics stage, and
/// frameless bottom scrub + transport deck.
class LyricsFirstNowPlayingMobile extends ConsumerStatefulWidget {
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
  ConsumerState<LyricsFirstNowPlayingMobile> createState() =>
      _LyricsFirstNowPlayingMobileState();
}

class _LyricsFirstNowPlayingMobileState
    extends ConsumerState<LyricsFirstNowPlayingMobile> {
  int _activeTab = 0; // 0 = Sözler, 1 = Kapak

  Widget _buildTabButton({
    required String label,
    required bool selected,
    required VoidCallback onTap,
    required LirveloThemeTokens tokens,
  }) {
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
          constraints: const BoxConstraints(minHeight: 40, minWidth: 48),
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

  Widget _buildEmptyLyricsStage(
    BuildContext context, {
    required BoxConstraints constraints,
    required bool showCover,
  }) {
    final coverSize = (constraints.maxHeight * 0.30).clamp(88.0, 156.0);
    final tokens = widget.tokens;
    final strings = widget.strings;
    final track = widget.track;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showCover) ...[
              KeyedSubtree(
                key: const Key('lyrics_first_empty_cover'),
                child: ArtworkThumbnail(
                  coverPath: widget.coverPath,
                  cacheRevision: track?.fileModified.toInt() ?? 0,
                  sleeveName: defaultTargetPlatform == TargetPlatform.android
                      ? ArtworkThumbnail.sleeveFor(widget.album, widget.title)
                      : null,
                  size: coverSize,
                  tokens: tokens,
                  radius: tokens.radiusMd,
                  cacheWidth: 384,
                ),
              ),
              const SizedBox(height: 16),
            ],
            Text(
              widget.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: tokens.displayStyle(
                fontSize: 19,
                fontWeight: FontWeight.w700,
                color: tokens.textColor,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              widget.artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: tokens.bodyStyle(
                fontSize: 13.5,
                color: tokens.subtextColor,
              ),
            ),
            const SizedBox(height: 14),
            ValueListenableBuilder<bool>(
              valueListenable: onlineConsent,
              builder: (_, consentGranted, _) => Text(
                consentGranted
                    ? strings.lyricsNotFoundTitle
                    : strings.lyricsOnlineConsentTitle,
                textAlign: TextAlign.center,
                style: tokens.bodyStyle(
                  fontSize: 13,
                  color: tokens.subtextColor,
                ),
              ),
            ),
            if (track != null) ...[
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 10,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    key: const Key('lyrics_search_empty_btn'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                      backgroundColor: tokens.accentColor.withValues(
                        alpha: 0.16,
                      ),
                      foregroundColor: tokens.accentColor,
                    ),
                    onPressed: () {
                      showLyricsSearchSheet(context, track: track);
                    },
                    icon: const Icon(ActionIcons.searchLyrics, size: 18),
                    label: Text(strings.searchLyrics),
                  ),
                  OutlinedButton.icon(
                    key: const Key('lyrics_paste_empty_btn'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: () {
                      showLyricsSearchSheet(
                        context,
                        track: track,
                        initialTab: 1,
                      );
                    },
                    icon: const Icon(Icons.content_paste_rounded, size: 17),
                    label: Text(strings.pasteLyricsAction),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = widget.tokens;
    final strings = widget.strings;
    final track = widget.track;
    final actions = widget.actions;
    final lyricsState = ref.watch(lyricsControllerProvider);
    final activeTrackId = track?.id.toInt();
    final rawLyrics = lyricsState.lyrics;
    final lyricsMatchesTrack =
        activeTrackId != null &&
        (lyricsState.trackId == null || lyricsState.trackId == activeTrackId) &&
        (rawLyrics == null || rawLyrics.trackId.toInt() == activeTrackId);
    final lyrics = lyricsMatchesTrack ? rawLyrics : null;
    final hasLyricsContent =
        lyrics != null &&
        (lyrics.isInstrumental ||
            lyrics.lines.isNotEmpty ||
            (lyrics.plainText?.isNotEmpty ?? false));
    final hasError =
        lyricsMatchesTrack &&
        lyricsState.error != null &&
        lyricsState.error!.trim().isNotEmpty;
    final isLoading = lyricsState.isLoading;
    final showEmptyStage = !isLoading && !hasLyricsContent && !hasError;
    final narrowHeader = MediaQuery.sizeOf(context).width < 360;

    return RepaintBoundary(
      child: Container(
        color: tokens.backgroundColor,
        child: Stack(
          children: [
            if (widget.showGlow)
              Positioned.fill(
                child: RepaintBoundary(
                  child: AlbumAmbientBackground(
                    rich: widget.richGlow,
                    color: widget.glowColor,
                    hasGlow: widget.hasGlow,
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
                        padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                        child: Row(
                          children: [
                            IconButton(
                              constraints: const BoxConstraints(
                                minWidth: 48,
                                minHeight: 48,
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
                            ArtworkThumbnail(
                              coverPath: widget.coverPath,
                              cacheRevision: track?.fileModified.toInt() ?? 0,
                              sleeveName:
                                  defaultTargetPlatform ==
                                      TargetPlatform.android
                                  ? ArtworkThumbnail.sleeveFor(
                                      widget.album,
                                      widget.title,
                                    )
                                  : null,
                              size: narrowHeader ? 36 : 40,
                              tokens: tokens,
                              radius: tokens.radiusSm,
                              borderWidth: 0,
                              borderColor: Colors.transparent,
                              cacheWidth: 128,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    widget.title,
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.fade,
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
                                              actions.onNavigateToArtist(track)
                                        : null,
                                    child: Text(
                                      shouldShowAlbumInSubtitle(
                                            widget.artist,
                                            widget.album,
                                          )
                                          ? '${widget.artist} · ${widget.album}'
                                          : widget.artist,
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
                            const SizedBox(width: 6),
                            SleepTimerBadge(
                              key: const Key('sleep_timer_badge'),
                              strings: strings,
                              tokens: tokens,
                            ),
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
                                icon: Icon(
                                  ActionIcons.more,
                                  size: 21,
                                  color: tokens.textColor,
                                ),
                                onPressed: actions.onShowMoreMenu,
                                tooltip: strings.tooltipMore,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    // Left-aligned Sözler · Kapak underline tabs
                    Padding(
                      key: const Key('lyrics_first_tab_bar'),
                      padding: const EdgeInsets.fromLTRB(18, 0, 18, 4),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _buildTabButton(
                                label: strings.lyricsTab,
                                selected: _activeTab == 0,
                                tokens: tokens,
                                onTap: () => setState(() => _activeTab = 0),
                              ),
                              const SizedBox(width: 20),
                              _buildTabButton(
                                label: strings.coverTab,
                                selected: _activeTab == 1,
                                tokens: tokens,
                                onTap: () => setState(() => _activeTab = 1),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (widget.errorMessage != null)
                      NowPlayingErrorBanner(
                        message: widget.errorMessage!,
                        controller: widget.controller,
                        tokens: tokens,
                      ),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final isLandscape =
                              constraints.maxWidth > constraints.maxHeight &&
                              constraints.maxWidth >= 560;
                          final safeHeight =
                              MediaQuery.sizeOf(context).height -
                              MediaQuery.paddingOf(context).vertical;
                          final textScale =
                              MediaQuery.textScalerOf(context).scale(14) / 14;
                          final isShort =
                              isShortNowPlayingViewport(safeHeight, textScale) ||
                              constraints.maxHeight < 460;
                          final transport = NowPlayingTransportRow(
                            isPlaying: widget.isPlaying,
                            isLoading: widget.isLoading,
                            isShuffleEnabled: widget.isShuffleEnabled,
                            repeatMode: widget.repeatMode,
                            controller: widget.controller,
                            strings: strings,
                            tokens: tokens,
                            compact: true,
                          );
                          const seekRow = Padding(
                            padding: EdgeInsets.symmetric(horizontal: 20),
                            child: RepaintBoundary(child: IsolatedSeekBar()),
                          );
                          final stageContent = _activeTab == 1
                              ? Center(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 32,
                                      vertical: 12,
                                    ),
                                    child: NowPlayingCoverGestureStage(
                                      artworkSize: math
                                          .min(
                                            constraints.maxWidth - 64,
                                            constraints.maxHeight * 0.78,
                                          )
                                          .clamp(120.0, 320.0),
                                      coverPath: widget.coverPath,
                                      cacheRevision:
                                          track?.fileModified.toInt() ?? 0,
                                      isPlaying: widget.isPlaying,
                                      controller: widget.controller,
                                      tokens: tokens,
                                      actions: actions,
                                      showVinyl: false,
                                      scaleWhenPaused: false,
                                      highRes: true,
                                    ),
                                  ),
                                )
                              : Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                  child: showEmptyStage
                                      ? _buildEmptyLyricsStage(
                                          context,
                                          constraints: constraints,
                                          showCover: !isLandscape,
                                        )
                                      : const SyncedLyricsView(),
                                );

                          if (isLandscape) {
                            return Column(
                              children: [
                                Expanded(
                                  child: Row(
                                    children: [
                                      Expanded(
                                        flex: 5,
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 8,
                                          ),
                                          child: Center(
                                            child: NowPlayingCoverGestureStage(
                                              artworkSize: math
                                                  .min(
                                                    constraints.maxWidth * 0.28,
                                                    constraints.maxHeight *
                                                        0.44,
                                                  )
                                                  .clamp(96.0, 170.0),
                                              coverPath: widget.coverPath,
                                              cacheRevision:
                                                  track?.fileModified.toInt() ??
                                                  0,
                                              isPlaying: widget.isPlaying,
                                              controller: widget.controller,
                                              tokens: tokens,
                                              actions: actions,
                                              showVinyl: false,
                                              scaleWhenPaused: false,
                                            ),
                                          ),
                                        ),
                                      ),
                                      Expanded(
                                        flex: 6,
                                        child: Padding(
                                          padding: const EdgeInsets.only(
                                            right: 12,
                                          ),
                                          child: showEmptyStage
                                              ? _buildEmptyLyricsStage(
                                                  context,
                                                  constraints: constraints,
                                                  showCover: false,
                                                )
                                              : const SyncedLyricsView(),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                seekRow,
                                transport,
                              ],
                            );
                          }

                          return Column(
                            children: [
                              Expanded(child: stageContent),
                              seekRow,
                              transport,
                              if (!isShort)
                                NowPlayingSwipeUpHint(
                                  plain: true,
                                  strings: strings,
                                  tokens: tokens,
                                  onTapQueue: actions.onShowQueueSheet,
                                  onTriggerSwipeUp:
                                      actions.onTriggerSwipeUpAction,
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
      child: LayoutBuilder(
        builder: (context, viewport) {
          final isLandscape =
              viewport.maxWidth > viewport.maxHeight &&
              viewport.maxWidth >= 560;
          final safeHeight =
              MediaQuery.sizeOf(context).height -
              MediaQuery.paddingOf(context).vertical;
          final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
          final isShort = isShortNowPlayingViewport(safeHeight, textScale);
          final auraCenter = isLandscape
              ? (topTab == 1
                    ? const Alignment(-0.20, -0.06)
                    : const Alignment(-0.46, 0.0))
              : (topTab == 1
                    ? const Alignment(0.0, -0.10)
                    : Alignment(0.0, isShort ? -0.44 : -0.36));

          return Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: AmbientMeshBackdrop(
                  key: ValueKey(tokens.dynamicCoverTheme),
                  spec: meshSpec,
                  isForeground: isForeground,
                  auraImage: auraImage,
                  center: auraCenter,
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
                            final bodyLandscape =
                                constraints.maxWidth > constraints.maxHeight &&
                                constraints.maxWidth >= 560;
                            if (bodyLandscape) {
                              return _buildLandscape(
                                constraints,
                                overlayTokens,
                                meshSpec,
                              );
                            }
                            return _buildPortrait(
                              context,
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
          );
        },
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
    BuildContext context,
    BoxConstraints constraints,
    LirveloThemeTokens overlayTokens,
    AmbientMeshColorSpec meshSpec,
  ) {
    final safeHeight =
        MediaQuery.sizeOf(context).height -
        MediaQuery.paddingOf(context).vertical;
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final isShort =
        isShortNowPlayingViewport(safeHeight, textScale) ||
        constraints.maxHeight < 500;
    final artworkSize = math
        .min(constraints.maxWidth - 64, constraints.maxHeight * 0.44)
        .clamp(110.0, 320.0);

    if (topTab == 1) {
      return Column(
        children: [
          const Expanded(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 24),
              child: SyncedLyricsView(),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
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
                if (!isShort)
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
        ],
      );
    }

    if (isShort) {
      final shortSize = math.min(
        artworkSize,
        math.max(108.0, constraints.maxHeight * 0.34),
      );
      return Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: NowPlayingCoverGestureStage(
                      artworkSize: shortSize,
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
                  const SizedBox(height: 8),
                  NowPlayingTrackMetaRow(
                    title: title,
                    artist: artist,
                    album: album,
                    track: track,
                    isFavorite: isFavorite,
                    isForeground: isForeground,
                    isPlaying: isPlaying,
                    strings: strings,
                    tokens: overlayTokens,
                    actions: actions,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 4,
                    ),
                    titleFontSize: 20,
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
                  const SizedBox(height: 2),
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
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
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
              ],
            ),
          ),
        ],
      );
    }

    return Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: NowPlayingCoverGestureStage(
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
                  title: title,
                  artist: artist,
                  album: album,
                  track: track,
                  isFavorite: isFavorite,
                  isForeground: isForeground,
                  isPlaying: isPlaying,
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
                  isPlaying: isPlaying,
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
