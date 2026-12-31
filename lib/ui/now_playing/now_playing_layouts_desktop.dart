import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:lirvelo/theme/dynamic_cover_theme_service.dart';

import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/components/lirvelo_logo_mark.dart';
import 'package:lirvelo/ui/components/playback_motion.dart';
import 'package:lirvelo/ui/components/record_print.dart';
import 'package:lirvelo/ui/navigation/desktop_brand.dart';
import 'package:lirvelo/ui/navigation/desktop_geometry.dart';
import 'package:lirvelo/ui/navigation/desktop_motion.dart';
import 'package:lirvelo/ui/navigation/desktop_player.dart'
    show
        DesktopFlightScope,
        DesktopNowPlayingVolumeControl,
        DesktopPlaybackTimeline,
        DesktopQuietChromeFade,
        DesktopTransportIcon;
import 'package:lirvelo/ui/navigation/desktop_sleeve.dart';
import 'package:lirvelo/ui/now_playing/ambient_mesh_backdrop.dart';
import 'package:lirvelo/ui/now_playing/now_playing_controls.dart'
    show
        MinimalTransport,
        showNowPlayingQueueSheet,
        AlbumAmbientBackground,
        NowPlayingFormatBadge,
        formatTrackAudioSpecs;
import 'package:lirvelo/ui/now_playing/now_playing_layouts_mobile.dart'
    show formatSwissQueueIndex, minimalStudioGround;
import 'package:lirvelo/ui/now_playing/now_playing_palette.dart';
import 'package:lirvelo/ui/now_playing/now_playing_scrim.dart';
import 'package:lirvelo/ui/now_playing/synced_lyrics_view.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;

typedef DesktopUtilityBarBuilder = Widget Function(
  LirveloThemeTokens effectiveTokens,
);

Widget _buildDesktopTrackTitleAndLinks({
  required rust_lib.Track track,
  required LirveloThemeTokens tokens,
  required AppStrings strings,
  required VoidCallback onClose,
  required TextAlign textAlign,
  required double titleSize,
  int maxLines = 2,
}) {
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: textAlign == TextAlign.center
        ? CrossAxisAlignment.center
        : CrossAxisAlignment.start,
    children: [
      Text(
        track.title,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        textAlign: textAlign,
        style: tokens.displayStyle(
          color: tokens.textColor,
          fontSize: titleSize,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.4,
        ),
      ),
      const SizedBox(height: 4),
      Wrap(
        alignment: textAlign == TextAlign.center
            ? WrapAlignment.center
            : WrapAlignment.start,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 6,
        children: [
          Builder(
            builder: (linkCtx) => DesktopMetaLink(
              text: track.artist ?? strings.unknownArtist,
              style: tokens.bodyStyle(
                color: tokens.subtextColor,
                fontSize: 13.5,
              ),
              onTap: track.artist != null && track.artist!.trim().isNotEmpty
                  ? () {
                      ProviderScope.containerOf(linkCtx)
                          .read(desktopLibraryJumpProvider.notifier)
                          .jumpToArtist(track.artist!);
                      onClose();
                    }
                  : null,
            ),
          ),
          if (track.album != null && track.album!.isNotEmpty) ...[
            Text(
              '·',
              style: tokens.bodyStyle(
                color: tokens.subtextColor,
                fontSize: 13.5,
              ),
            ),
            Builder(
              builder: (linkCtx) => DesktopMetaLink(
                text: track.album!,
                style: tokens.bodyStyle(
                  color: tokens.subtextColor,
                  fontSize: 13.5,
                ),
                onTap: () {
                  ProviderScope.containerOf(linkCtx)
                      .read(desktopLibraryJumpProvider.notifier)
                      .jumpToAlbum(track.album!);
                  onClose();
                },
              ),
            ),
          ],
        ],
      ),
    ],
  );
}

Widget _buildDesktopTransportRow({
  required bool isPlaying,
  required bool isShuffleEnabled,
  required RepeatMode repeatMode,
  required PlaybackController ctrl,
  required LirveloThemeTokens tokens,
  required AppStrings strings,
  Color? playButtonBg,
  Color? playButtonFg,
  double playSize = 68,
}) {
  final effectiveBg = playButtonBg ?? tokens.textColor;
  final effectiveFg = playButtonFg ?? tokens.backgroundColor;
  return Row(
    mainAxisAlignment: MainAxisAlignment.center,
    mainAxisSize: MainAxisSize.min,
    children: [
      DesktopTransportIcon(
        tooltip: strings.desktopShuffleAction,
        icon: ActionIcons.shuffle,
        active: isShuffleEnabled,
        onPressed: ctrl.toggleShuffle,
        tokens: tokens,
      ),
      const SizedBox(width: 6),
      DesktopTransportIcon(
        tooltip: strings.desktopPreviousAction,
        icon: ActionIcons.previous,
        onPressed: ctrl.previous,
        tokens: tokens,
      ),
      const SizedBox(width: 10),
      PlaybackMotion(
        child: FilledButton(
          onPressed: ctrl.togglePlayPause,
          style: FilledButton.styleFrom(
            backgroundColor: effectiveBg,
            foregroundColor: effectiveFg,
            shape: const CircleBorder(),
            minimumSize: Size.zero,
            fixedSize: Size.square(playSize),
            padding: EdgeInsets.zero,
          ),
          child: PlayPauseIcon(playing: isPlaying, color: effectiveFg),
        ),
      ),
      const SizedBox(width: 10),
      DesktopTransportIcon(
        tooltip: strings.desktopNextAction,
        icon: ActionIcons.next,
        onPressed: ctrl.next,
        tokens: tokens,
      ),
      const SizedBox(width: 6),
      DesktopTransportIcon(
        tooltip: strings.desktopRepeatAction,
        icon: repeatMode == RepeatMode.one
            ? ActionIcons.repeatOne
            : ActionIcons.repeat,
        active: repeatMode != RepeatMode.off,
        onPressed: ctrl.toggleRepeat,
        tokens: tokens,
      ),
    ],
  );
}

/// Desktop `Full-Bleed` layout (3B): cinematic asymmetric split poster —
/// full-height razor-sharp cover on the left feathering seamlessly into a
/// deep palette-matched editorial studio canvas on the right.
class DesktopFullBleedNowPlaying extends StatefulWidget {
  final bool showLyrics;
  const DesktopFullBleedNowPlaying({
    required this.showLyrics,
    super.key,
    required this.tokens,
    required this.strings,
    required this.track,
    required this.isPlaying,
    required this.isShuffleEnabled,
    required this.repeatMode,
    required this.palette,
    required this.ctrl,
    required this.artworkKey,
    required this.onClose,
    required this.buildUtilityBar,
  });

  final LirveloThemeTokens tokens;
  final AppStrings strings;
  final rust_lib.Track? track;
  final bool isPlaying;
  final bool isShuffleEnabled;
  final RepeatMode repeatMode;
  final NowPlayingMeshPalette? palette;
  final PlaybackController ctrl;
  final GlobalKey artworkKey;
  final VoidCallback onClose;
  final DesktopUtilityBarBuilder buildUtilityBar;

  @override
  State<DesktopFullBleedNowPlaying> createState() =>
      _DesktopFullBleedNowPlayingState();
}

class _DesktopFullBleedNowPlayingState
    extends State<DesktopFullBleedNowPlaying> {
  Widget _buildPoster(
    BuildContext context,
    rust_lib.Track? track,
    double posterW,
  ) {
    final trimmed = track?.coverPath?.trim();
    final seed = track == null
        ? 'Lirvelo'
        : ArtworkThumbnail.sleeveFor(track.album, track.title);
    final mq = MediaQuery.of(context);
    final decodePx = (math.max(posterW, mq.size.height) * mq.devicePixelRatio)
        .ceil()
        .clamp(900, 1440);
    final sleeve = FittedBox(
      fit: BoxFit.cover,
      child: DesktopSleeve(name: seed, size: 640, radius: 0),
    );
    if (trimmed != null && ArtworkThumbnail.isValidCoverFile(trimmed)) {
      return Image(
        image: highResArtworkImage(
          trimmed,
          decodePx,
          track?.fileModified.toInt() ?? 0,
        ),
        key: Key(
          'desktop_full_bleed_cover_${trimmed}_${track?.fileModified ?? 0}',
        ),
        fit: BoxFit.cover,
        filterQuality: FilterQuality.high,
        gaplessPlayback: false,
        errorBuilder: (_, _, _) {
          ArtworkThumbnail.markCoverInvalid(trimmed);
          return sleeve;
        },
      );
    }
    return sleeve;
  }

  @override
  Widget build(BuildContext context) {
    final scrimSpec = FullBleedScrimSpec.resolve(widget.tokens, widget.palette);
    final overlayTokens = scrimSpec.toOverlayTokens(widget.tokens);
    final track = widget.track;
    final formatInfo = formatTrackAudioSpecs(track);
    final screenSize = MediaQuery.sizeOf(context);
    final posterWidth = track == null
        ? 0.0
        : math.min(screenSize.height * 1.04, screenSize.width * 0.56);

    return Theme(
      data: overlayTokens.toThemeData(),
      child: Material(
        color: scrimSpec.canvasColor,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (track != null && posterWidth > 0) ...[
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: posterWidth,
                child: RepaintBoundary(
                  key: ValueKey((
                    track.id,
                    track.coverPath,
                    track.fileModified,
                  )),
                  child: ShaderMask(
                    key: const Key('desktop_full_bleed_scrim'),
                    blendMode: BlendMode.dstIn,
                    // Fade both layers to the continuous canvas before the fractional edge.
                    shaderCallback: const LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      stops: [0, .36, .46, .56, .66, .76, .86, .96, 1],
                      colors: [
                        Colors.white,
                        Colors.white,
                        Color(0xECFFFFFF),
                        Color(0xBDFFFFFF),
                        Color(0x80FFFFFF),
                        Color(0x42FFFFFF),
                        Color(0x13FFFFFF),
                        Color(0x00FFFFFF),
                        Color(0x00FFFFFF),
                      ],
                    ).createShader,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        _buildPoster(context, track, posterWidth),
                        ColoredBox(color: scrimSpec.tintWash),
                      ],
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: 104,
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
            ] else
              const SizedBox.shrink(key: Key('desktop_full_bleed_scrim')),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(28, 18, 28, 22),
                child: Column(
                  children: [
                    widget.buildUtilityBar(overlayTokens),

                    const SizedBox(height: 12),
                    Expanded(
                      child: track == null
                          ? Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const SizedBox(
                                    width: 96,
                                    height: 96,
                                    child: DesktopVinylEmblem(),
                                  ),
                                  const SizedBox(height: 16),
                                  Text(
                                    widget.strings.desktopNothingPlaying,
                                    style: overlayTokens.bodyStyle(
                                      color: overlayTokens.subtextColor,
                                      fontSize: 15,
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : DesktopLyricsStage(
                              visible: widget.showLyrics,
                              builder: (context, constraints) {
                                final wide = constraints.maxWidth >= 900;
                                final flightSize =
                                    (constraints.maxHeight * 0.56).clamp(
                                      180.0,
                                      380.0,
                                    );
                                return Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      flex: 5,
                                      child: Center(
                                        child: Opacity(
                                          key: widget.artworkKey,
                                          opacity: 0,
                                          child: SizedBox.square(
                                            dimension: flightSize,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 24),
                                    Expanded(
                                      flex: 6,
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.end,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          if (widget.showLyrics) ...[
                                            Expanded(
                                              child: Container(
                                                padding: const EdgeInsets.all(
                                                  16,
                                                ),
                                                decoration: BoxDecoration(
                                                  color:
                                                      scrimSpec.surfaceOverlay,
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                        overlayTokens
                                                            .cardRadius,
                                                      ),
                                                  border: Border.all(
                                                    color:
                                                        scrimSpec.borderOverlay,
                                                  ),
                                                ),
                                                child: const SyncedLyricsView(
                                                  desktopExpanded: true,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(height: 14),
                                          ],
                                          Flexible(
                                            flex: widget.showLyrics ? 0 : 1,
                                            child: Center(
                                              heightFactor: widget.showLyrics
                                                  ? 1
                                                  : null,
                                              child: SingleChildScrollView(
                                                primary: false,
                                                child: ConstrainedBox(
                                                  constraints:
                                                      const BoxConstraints(
                                                        maxWidth: 520,
                                                      ),
                                                  child: Column(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      if (formatInfo
                                                              .isNotEmpty &&
                                                          overlayTokens
                                                              .showFormatBadges) ...[
                                                        NowPlayingFormatBadge(
                                                          formatInfo:
                                                              formatInfo,
                                                          tokens: overlayTokens,
                                                          surfaceColor: scrimSpec
                                                              .surfaceOverlay,
                                                          borderColor: scrimSpec
                                                              .borderOverlay,
                                                          textColor: scrimSpec
                                                              .secondaryFg,
                                                        ),
                                                        const SizedBox(
                                                          height: 10,
                                                        ),
                                                      ],
                                                      _buildDesktopTrackTitleAndLinks(
                                                        track: track,
                                                        tokens: overlayTokens,
                                                        strings: widget.strings,
                                                        onClose: widget.onClose,
                                                        textAlign:
                                                            TextAlign.start,
                                                        titleSize: wide
                                                            ? 32
                                                            : 24,
                                                      ),
                                                      const SizedBox(
                                                        height: 16,
                                                      ),
                                                      const DesktopPlaybackTimeline(),
                                                      const SizedBox(
                                                        height: 10,
                                                      ),
                                                      Center(
                                                        child: _buildDesktopTransportRow(
                                                          isPlaying:
                                                              widget.isPlaying,
                                                          isShuffleEnabled: widget
                                                              .isShuffleEnabled,
                                                          repeatMode:
                                                              widget.repeatMode,
                                                          ctrl: widget.ctrl,
                                                          tokens: overlayTokens,
                                                          strings:
                                                              widget.strings,
                                                          playButtonBg:
                                                              scrimSpec
                                                                  .primaryFg,
                                                          playButtonFg:
                                                              const Color(
                                                                0xFF0A0D12,
                                                              ),
                                                        ),
                                                      ),
                                                      const SizedBox(height: 8),
                                                      Center(
                                                        child:
                                                            DesktopNowPlayingVolumeControl(
                                                              tokens:
                                                                  overlayTokens,
                                                              strings: widget
                                                                  .strings,
                                                            ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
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

/// Desktop `Minimal Focus` layout (3B): balanced Swiss / Dieter Rams
/// architectural diptych — framed gallery print on left, 1px hairline rule,
/// and structured typographic monograph + hairline timeline on right.
class DesktopMinimalFocusNowPlaying extends ConsumerWidget {
  final bool showLyrics;
  final DesktopUtilityBarBuilder buildUtilityBar;
  const DesktopMinimalFocusNowPlaying({
    required this.showLyrics,
    required this.buildUtilityBar,
    super.key,
    required this.tokens,
    required this.strings,
    required this.track,
    required this.isFavorite,
    required this.isPlaying,
    required this.isShuffleEnabled,
    required this.repeatMode,

    required this.ctrl,
    required this.artworkKey,
    required this.onClose,
    required this.onToggleFavorite,
  });

  final LirveloThemeTokens tokens;
  final AppStrings strings;
  final rust_lib.Track? track;
  final bool isFavorite;
  final bool isPlaying;
  final bool isShuffleEnabled;
  final RepeatMode repeatMode;

  final PlaybackController ctrl;
  final GlobalKey artworkKey;
  final VoidCallback onClose;
  final VoidCallback onToggleFavorite;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final flying = DesktopFlightScope.active(context);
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
    final ink = tokens.isLight ? Colors.black : Colors.white;
    final accent =
        MediaQuery.highContrastOf(context) ||
            wcagContrastRatio(tokens.accentColor, studioBg) < 4.5
        ? ink
        : tokens.accentColor;
    final barTokens = tokens.copyWith(
      textColor: ink,
      subtextColor: ink,
      surfaceColor: studioBg,
      accentColor: accent,
    );

    return Material(
      color: studioBg,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 18, 28, 24),
          child: Column(
            children: [
              Material(
                key: const Key('minimal_toolbar'),
                color: studioBg,
                child: Row(
                  children: [
                    Text(
                      indexLabel,
                      key: const Key('desktop_minimal_index_datum'),
                      style: barTokens.bodyStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 1.6,
                        color: barTokens.textColor,
                        fontFeatures: kTabularFigures,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: buildUtilityBar(barTokens)),
                  ],
                ),
              ),
              Expanded(
                child: track == null
                    ? Center(
                        child: Text(
                          strings.desktopNothingPlaying,
                          style: tokens.bodyStyle(
                            color: tokens.subtextColor,
                            fontSize: 15,
                          ),
                        ),
                      )
                    : DesktopLyricsStage(
                        visible: showLyrics,
                        builder: (context, constraints) {
                          final wide = constraints.maxWidth >= 960;
                          final artSize = math
                              .min(
                                constraints.maxHeight * 0.72,
                                constraints.maxWidth * 0.36,
                              )
                              .clamp(160.0, 360.0);
                          final innerRadius = math.min(tokens.radiusSm, 4.0);
                          final galleryFrame = KeyedSubtree(
                            key: const Key('desktop_minimal_gallery_frame'),
                            child: Opacity(
                              key: artworkKey,
                              opacity: flying ? 0 : 1,
                              child: DesktopEntrance(
                                key: ValueKey((track!.id, track!.coverPath)),
                                offset: 10,
                                child: ArtworkThumbnail(
                                  coverPath: track!.coverPath,
                                  cacheRevision: track!.fileModified.toInt(),
                                  size: artSize,
                                  tokens: tokens,
                                  radius: innerRadius,
                                  cacheWidth: 1080,
                                  filterQuality: FilterQuality.high,
                                  preserveAspectDecode: true,
                                  borderWidth: 0,
                                  borderColor: Colors.transparent,
                                  sleeveName:
                                      track!.album ??
                                      track!.artist ??
                                      track!.title,
                                ),
                              ),
                            ),
                          );

                          final infoBlock = ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 460),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                if (technicalStrip.isNotEmpty) ...[
                                  Text(
                                    technicalStrip,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: tokens.bodyStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: 1.4,
                                      color: tokens.subtextColor,
                                      fontFeatures: kTabularFigures,
                                    ),
                                  ),
                                  const SizedBox(height: 16),
                                ],
                                _buildDesktopTrackTitleAndLinks(
                                  track: track!,
                                  tokens: tokens,
                                  strings: strings,
                                  onClose: onClose,
                                  textAlign: TextAlign.center,
                                  titleSize: wide ? 30 : 23,
                                ),
                                const SizedBox(height: 18),
                                const DesktopPlaybackTimeline(hairline: true),
                                const SizedBox(height: 12),
                                MinimalTransport(
                                  favorite: PlaybackMotion(
                                    favorite: isFavorite,
                                    child: IconButton(
                                      key: const Key('desktop_np_favorite_btn'),
                                      tooltip: isFavorite
                                          ? strings.desktopFavoriteRemove
                                          : strings.desktopFavoriteAdd,
                                      onPressed: onToggleFavorite,
                                      icon: Icon(
                                        isFavorite
                                            ? ActionIcons.favoriteOn
                                            : ActionIcons.favoriteOff,
                                        color: isFavorite
                                            ? tokens.accentColor
                                            : tokens.subtextColor,
                                      ),
                                    ),
                                  ),
                                  queue: () => showNowPlayingQueueSheet(
                                    context,
                                    strings,
                                  ),
                                  isPlaying: isPlaying,
                                  isShuffleEnabled: isShuffleEnabled,
                                  repeatMode: repeatMode,
                                  controller: ctrl,
                                  tokens: tokens,
                                  strings: strings,
                                ),
                                const SizedBox(height: 8),
                                DesktopNowPlayingVolumeControl(
                                  tokens: tokens,
                                  strings: strings,
                                  hairline: true,
                                ),
                              ],
                            ),
                          );

                          return Row(
                            children: [
                              Expanded(
                                flex: 5,
                                child: showLyrics
                                    ? const SyncedLyricsView(
                                        desktopExpanded: true,
                                      )
                                    : Center(child: galleryFrame),
                              ),
                              const SizedBox(width: 20),
                              Container(
                                width: 1,
                                height: (artSize * 0.88).clamp(120.0, 320.0),
                                color: MediaQuery.highContrastOf(context)
                                    ? tokens.textColor
                                    : tokens.borderColor,
                              ),
                              const SizedBox(width: 28),
                              Expanded(
                                flex: 6,
                                child: Center(
                                  child: SingleChildScrollView(
                                    primary: false,
                                    child: infoBlock,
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
    );
  }
}

class DesktopLyricsFirstNowPlaying extends StatelessWidget {
  final bool showLyrics;
  const DesktopLyricsFirstNowPlaying({
    required this.showLyrics,
    super.key,
    required this.tokens,
    required this.strings,
    required this.track,
    required this.isPlaying,
    required this.isShuffleEnabled,
    required this.repeatMode,
    required this.showGlow,
    required this.richGlow,
    required this.glowColor,
    required this.hasGlow,
    required this.ctrl,
    required this.artworkKey,
    required this.onClose,
    required this.buildUtilityBar,
  });

  final LirveloThemeTokens tokens;
  final AppStrings strings;
  final rust_lib.Track? track;
  final bool isPlaying;
  final bool isShuffleEnabled;
  final RepeatMode repeatMode;
  final bool showGlow;
  final bool richGlow;
  final Color glowColor;
  final bool hasGlow;
  final PlaybackController ctrl;
  final GlobalKey artworkKey;
  final VoidCallback onClose;
  final DesktopUtilityBarBuilder buildUtilityBar;

  @override
  Widget build(BuildContext context) {
    final flying = DesktopFlightScope.active(context);
    final formatInfo = formatTrackAudioSpecs(track);

    return Material(
      color: tokens.backgroundColor,
      child: Stack(
        children: [
          if (showGlow && track != null)
            Positioned.fill(
              child: DesktopArtworkLight(
                artworkKey: artworkKey,
                revision: track!.id,
                lyrics: showLyrics,
                builder: (center) => AlbumAmbientBackground(
                  center: center,
                  rich: richGlow,
                  color: glowColor,
                  hasGlow: hasGlow,
                ),
              ),
            ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(28, 16, 28, 18),
              child: Column(
                children: [
                  buildUtilityBar(tokens),
                  const SizedBox(height: 12),
                  Expanded(
                    child: track == null
                        ? Center(
                            child: Text(
                              strings.desktopNothingPlaying,
                              style: tokens.bodyStyle(
                                color: tokens.subtextColor,
                                fontSize: 15,
                              ),
                            ),
                          )
                        : DesktopLyricsStage(
                            visible: showLyrics,
                            builder: (context, constraints) {
                              final wide = constraints.maxWidth >= 900;
                              if (wide || !showLyrics) {
                                return Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: showLyrics
                                      ? CrossAxisAlignment.stretch
                                      : CrossAxisAlignment.center,
                                  children: [
                                    SizedBox(
                                      width: showLyrics ? 248 : 420,
                                      child: SingleChildScrollView(
                                        primary: false,
                                        child: Container(
                                          padding: const EdgeInsets.all(16),
                                          decoration: BoxDecoration(
                                            color: tokens.surfaceColor
                                                .withValues(alpha: 0.78),
                                            borderRadius: BorderRadius.circular(
                                              tokens.cardRadius,
                                            ),
                                            border: Border.all(
                                              color: tokens.borderColor
                                                  .withValues(alpha: 0.65),
                                            ),
                                          ),
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Opacity(
                                                key: artworkKey,
                                                opacity: flying ? 0 : 1,
                                                child: DesktopArtwork(
                                                  key: ValueKey((
                                                    track!.id,
                                                    track!.coverPath,
                                                    track!.fileModified,
                                                  )),
                                                  coverPath: track!.coverPath,
                                                  cacheRevision: track!
                                                      .fileModified
                                                      .toInt(),
                                                  size: showLyrics
                                                      ? 168
                                                      : (constraints.maxHeight *
                                                                .58)
                                                            .clamp(
                                                              120.0,
                                                              328.0,
                                                            ),
                                                  radius: tokens.radiusLg,
                                                  seed:
                                                      track!.album ??
                                                      track!.artist ??
                                                      track!.title,
                                                ),
                                              ),
                                              const SizedBox(height: 14),
                                              _buildDesktopTrackTitleAndLinks(
                                                track: track!,
                                                tokens: tokens,
                                                strings: strings,
                                                onClose: onClose,
                                                textAlign: TextAlign.center,
                                                titleSize: 18,
                                              ),
                                              if (formatInfo.isNotEmpty &&
                                                  tokens.showFormatBadges) ...[
                                                const SizedBox(height: 8),
                                                NowPlayingFormatBadge(
                                                  formatInfo: formatInfo,
                                                  tokens: tokens,
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (showLyrics) ...[
                                      const SizedBox(width: 24),
                                      Expanded(
                                        child: Center(
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(
                                              maxWidth: 760,
                                            ),
                                            child: const SyncedLyricsView(),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                );
                              }

                              return Column(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 10,
                                    ),
                                    decoration: BoxDecoration(
                                      color: tokens.surfaceColor.withValues(
                                        alpha: 0.78,
                                      ),
                                      borderRadius: BorderRadius.circular(
                                        tokens.cardRadius,
                                      ),
                                      border: Border.all(
                                        color: tokens.borderColor.withValues(
                                          alpha: 0.65,
                                        ),
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        Opacity(
                                          key: artworkKey,
                                          opacity: flying ? 0 : 1,
                                          child: DesktopArtwork(
                                            key: ValueKey((
                                              track!.id,
                                              track!.coverPath,
                                              track!.fileModified,
                                            )),
                                            coverPath: track!.coverPath,
                                            cacheRevision: track!.fileModified
                                                .toInt(),
                                            size: 52,
                                            radius: tokens.radiusSm,
                                            seed:
                                                track!.album ??
                                                track!.artist ??
                                                track!.title,
                                          ),
                                        ),
                                        const SizedBox(width: 14),
                                        Expanded(
                                          child:
                                              _buildDesktopTrackTitleAndLinks(
                                                track: track!,
                                                tokens: tokens,
                                                strings: strings,
                                                onClose: onClose,
                                                textAlign: TextAlign.start,
                                                titleSize: 18,
                                                maxLines: 1,
                                              ),
                                        ),
                                        if (formatInfo.isNotEmpty &&
                                            tokens.showFormatBadges) ...[
                                          const SizedBox(width: 12),
                                          NowPlayingFormatBadge(
                                            formatInfo: formatInfo,
                                            tokens: tokens,
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  const Expanded(
                                    child: SyncedLyricsView(
                                      desktopExpanded: true,
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.surfaceColor.withValues(alpha: 0.88),
                      borderRadius: BorderRadius.circular(tokens.cardRadius),
                      border: Border.all(
                        color: tokens.borderColor.withValues(alpha: 0.65),
                      ),
                    ),
                    child: Row(
                      children: [
                        if (track != null)
                          _buildDesktopTransportRow(
                            isPlaying: isPlaying,
                            isShuffleEnabled: isShuffleEnabled,
                            repeatMode: repeatMode,
                            ctrl: ctrl,
                            tokens: tokens,
                            strings: strings,
                            playSize: 56,
                          ),
                        if (track != null) const SizedBox(width: 16),
                        const Expanded(child: DesktopPlaybackTimeline()),
                        const SizedBox(width: 12),
                        DesktopNowPlayingVolumeControl(
                          tokens: tokens,
                          strings: strings,
                          compact: true,
                        ),
                      ],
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
}

/// Desktop `Ambient Mesh` layout (Ref 4): performance-gated organic luminous
/// aura canvas with left cover+vinyl stage, left-aligned lyrics, and bottom transport.
class DesktopAmbientMeshNowPlaying extends StatefulWidget {
  final bool showLyrics;
  final bool fullscreen;
  const DesktopAmbientMeshNowPlaying({
    required this.showLyrics,
    this.fullscreen = false,
    super.key,
    required this.tokens,
    required this.strings,
    required this.track,
    this.isFavorite = false,
    required this.isPlaying,
    required this.isShuffleEnabled,
    required this.repeatMode,
    required this.isForeground,
    required this.palette,
    required this.ctrl,
    required this.artworkKey,
    required this.onClose,
    this.onToggleFavorite,
    required this.buildUtilityBar,
  });

  final LirveloThemeTokens tokens;
  final AppStrings strings;
  final rust_lib.Track? track;
  final bool isFavorite;
  final bool isPlaying;
  final bool isShuffleEnabled;
  final RepeatMode repeatMode;
  final bool isForeground;
  final NowPlayingMeshPalette? palette;
  final PlaybackController ctrl;
  final GlobalKey artworkKey;
  final VoidCallback onClose;
  final VoidCallback? onToggleFavorite;
  final DesktopUtilityBarBuilder buildUtilityBar;

  @override
  State<DesktopAmbientMeshNowPlaying> createState() =>
      _DesktopAmbientMeshNowPlayingState();
}

class _DesktopAmbientMeshNowPlayingState
    extends State<DesktopAmbientMeshNowPlaying> {
  late int _compactTab = widget.showLyrics ? 1 : 0; // 0 = cover, 1 = lyrics

  @override
  void didUpdateWidget(DesktopAmbientMeshNowPlaying oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.showLyrics != oldWidget.showLyrics) {
      _compactTab = widget.showLyrics ? 1 : 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = widget.tokens;
    final strings = widget.strings;
    final track = widget.track;
    final showLyrics = widget.showLyrics;
    final fullscreen = widget.fullscreen;
    final isPlaying = widget.isPlaying;
    final ctrl = widget.ctrl;
    final fallbackSpot = tokens.dynamicCoverTheme && track != null
        ? DesktopSleeve.spotColor(
            ArtworkThumbnail.sleeveFor(track.album, track.title),
          )
        : null;
    final meshSpec = AmbientMeshColorSpec.fromPalette(
      tokens: tokens,
      palette: widget.palette,
      fallbackSpotColor: fallbackSpot,
      desktop: true,
    );
    final trimmedPath = track?.coverPath?.trim();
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
    final flying = DesktopFlightScope.active(context);
    final formatInfo = formatTrackAudioSpecs(track);
    final viewport = MediaQuery.sizeOf(context);
    final lyricsFontSize = 30.0;

    return Theme(
      data: overlayTokens.toThemeData(),
      child: Material(
        color: meshSpec.deepBase,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: DesktopArtworkLight(
                artworkKey: widget.artworkKey,
                revision: track?.id,
                slidingPanel: true,
                lyrics: showLyrics,
                builder: (center) => AmbientMeshBackdrop(
                  center: center,
                  key: ValueKey(tokens.dynamicCoverTheme),
                  spec: meshSpec,
                  isForeground: widget.isForeground,
                  auraImage: auraImage,
                ),
              ),
            ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(28, 16, 28, 18),
                child: Column(
                  children: [
                    widget.buildUtilityBar(overlayTokens),
                    const SizedBox(height: 12),
                    Expanded(
                      child: track == null
                          ? Center(
                              child: Text(
                                strings.desktopNothingPlaying,
                                style: overlayTokens.bodyStyle(
                                  color: overlayTokens.subtextColor,
                                  fontSize: 15,
                                ),
                              ),
                            )
                          : DesktopLyricsStage(
                              visible: showLyrics,
                              retainStage: true,
                              builder: (context, constraints) {
                                final geo = DesktopExpandedGeometry.resolve(
                                  viewport: viewport,
                                  bodyHeight: constraints.maxHeight,
                                  fullscreen: fullscreen,
                                  lyricsFontSize: lyricsFontSize,
                                );
                                final artSize = geo.split
                                    ? geo.coverSquare
                                    : math
                                          .min(
                                            constraints.maxHeight * 0.56,
                                            (constraints.maxWidth - 48) / 1.14,
                                          )
                                          .clamp(120.0, 320.0);

                                final artBox = Opacity(
                                  key: widget.artworkKey,
                                  opacity: flying ? 0 : 1,
                                  child: VinylRecordSleeve(
                                    width: artSize * 1.14,
                                    coverSize: artSize,
                                    isPlaying: isPlaying,
                                    labelColor: overlayTokens.accentColor,
                                    spin: false,
                                    pausedPeek: 0.5,
                                    cover: Container(
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(
                                          overlayTokens.radiusLg,
                                        ),
                                        boxShadow: [
                                          BoxShadow(
                                            color: meshSpec.ambientGlowColor
                                                .withValues(alpha: 0.40),
                                            blurRadius: 42,
                                            spreadRadius: 1,
                                            offset: const Offset(0, 14),
                                          ),
                                          BoxShadow(
                                            color: Colors.black.withValues(
                                              alpha: 0.38,
                                            ),
                                            blurRadius: 26,
                                            offset: const Offset(0, 10),
                                          ),
                                        ],
                                      ),
                                      child: DesktopEntrance(
                                        key: ValueKey((
                                          track.id,
                                          track.coverPath,
                                        )),
                                        offset: 12,
                                        child: ArtworkThumbnail(
                                          coverPath: track.coverPath,
                                          cacheRevision: track.fileModified
                                              .toInt(),
                                          size: artSize,
                                          tokens: overlayTokens,
                                          radius: overlayTokens.radiusLg,
                                          cacheWidth: 1080,
                                          filterQuality: FilterQuality.high,
                                          preserveAspectDecode: true,
                                          borderWidth: 0,
                                          borderColor: Colors.transparent,
                                          sleeveName:
                                              track.album ??
                                              track.artist ??
                                              track.title,
                                        ),
                                      ),
                                    ),
                                  ),
                                );

                                final metaBlock = ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: artSize * 1.14,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          LirveloLogoMark(
                                            size: 15,
                                            upperColor:
                                                overlayTokens.accentColor,
                                            lowerColor:
                                                overlayTokens.accentColor,
                                          ),
                                          const SizedBox(width: 8),
                                          Flexible(
                                            child: Text(
                                              strings.desktopPlayerLabel,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: overlayTokens
                                                  .textStyleFor(
                                                    LirveloType.playerLabel,
                                                    desktop: true,
                                                  )
                                                  .copyWith(
                                                    color: overlayTokens
                                                        .accentColor,
                                                  ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 6),
                                      Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.center,
                                        children: [
                                          Expanded(
                                            child:
                                                _buildDesktopTrackTitleAndLinks(
                                                  track: track,
                                                  tokens: overlayTokens,
                                                  strings: strings,
                                                  onClose: widget.onClose,
                                                  textAlign: TextAlign.start,
                                                  titleSize: geo.split
                                                      ? 24
                                                      : 20,
                                                ),
                                          ),
                                          if (widget.onToggleFavorite != null)
                                            IconButton(
                                              tooltip: widget.isFavorite
                                                  ? strings
                                                        .desktopFavoriteRemove
                                                  : strings.desktopFavoriteAdd,
                                              onPressed:
                                                  widget.onToggleFavorite,
                                              icon: Icon(
                                                widget.isFavorite
                                                    ? ActionIcons.favoriteOn
                                                    : ActionIcons.favoriteOff,
                                                color: widget.isFavorite
                                                    ? overlayTokens.accentColor
                                                    : overlayTokens.textColor,
                                              ),
                                            ),
                                        ],
                                      ),
                                      if (formatInfo.isNotEmpty &&
                                          overlayTokens.showFormatBadges) ...[
                                        const SizedBox(height: 6),
                                        NowPlayingFormatBadge(
                                          formatInfo: formatInfo,
                                          tokens: overlayTokens,
                                          surfaceColor: meshSpec.cardSurface,
                                          borderColor: meshSpec.rimColor,
                                          textColor: meshSpec.secondaryFg,
                                        ),
                                      ],
                                    ],
                                  ),
                                );

                                final leftColumn = Center(
                                  child: SingleChildScrollView(
                                    primary: false,
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        artBox,
                                        const SizedBox(height: 18),
                                        metaBlock,
                                      ],
                                    ),
                                  ),
                                );

                                if (!geo.split) {
                                  return Column(
                                    children: [
                                      DesktopPillTabs<int>(
                                        compact: true,
                                        items: [
                                          (0, strings.desktopCoverTab),
                                          (1, strings.desktopTabLyricsShort),
                                        ],
                                        selected: _compactTab,
                                        onSelected: (v) =>
                                            setState(() => _compactTab = v),
                                      ),
                                      const SizedBox(height: 10),
                                      Expanded(
                                        child: _compactTab == 1
                                            ? Column(
                                                children: [
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                          bottom: 8,
                                                        ),
                                                    child: Row(
                                                      children: [
                                                        ArtworkThumbnail(
                                                          coverPath:
                                                              track.coverPath,
                                                          cacheRevision: track
                                                              .fileModified
                                                              .toInt(),
                                                          size: 36,
                                                          tokens: overlayTokens,
                                                          radius: overlayTokens
                                                              .radiusSm,
                                                          sleeveName:
                                                              track.album ??
                                                              track.artist ??
                                                              track.title,
                                                        ),
                                                        const SizedBox(
                                                          width: 10,
                                                        ),
                                                        Expanded(
                                                          child: Column(
                                                            crossAxisAlignment:
                                                                CrossAxisAlignment
                                                                    .start,
                                                            mainAxisSize:
                                                                MainAxisSize
                                                                    .min,
                                                            children: [
                                                              Text(
                                                                track.title,
                                                                maxLines: 1,
                                                                overflow:
                                                                    TextOverflow
                                                                        .ellipsis,
                                                                style: overlayTokens.bodyStyle(
                                                                  color: overlayTokens
                                                                      .textColor,
                                                                  fontSize:
                                                                      13.5,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w600,
                                                                ),
                                                              ),
                                                              Text(
                                                                track.artist ??
                                                                    strings
                                                                        .unknownArtist,
                                                                maxLines: 1,
                                                                overflow:
                                                                    TextOverflow
                                                                        .ellipsis,
                                                                style: overlayTokens
                                                                    .bodyStyle(
                                                                      color: overlayTokens
                                                                          .subtextColor,
                                                                      fontSize:
                                                                          12,
                                                                    ),
                                                              ),
                                                            ],
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                  const Expanded(
                                                    child: SyncedLyricsView(
                                                      desktopExpanded: true,
                                                    ),
                                                  ),
                                                ],
                                              )
                                            : leftColumn,
                                      ),
                                    ],
                                  );
                                }

                                return Center(
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxWidth: geo.stageMaxWidth,
                                    ),
                                    child: Row(
                                      key: const Key(
                                        'desktop_expanded_split_row',
                                      ),
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Expanded(
                                          flex: fullscreen ? 38 : 40,
                                          child: leftColumn,
                                        ),
                                        if (showLyrics) ...[
                                          if (fullscreen)
                                            const Expanded(
                                              flex: 6,
                                              child: SizedBox.shrink(),
                                            )
                                          else
                                            const SizedBox(width: 24),
                                          Expanded(
                                            flex: fullscreen ? 56 : 60,
                                            child: Align(
                                              alignment: Alignment.centerLeft,
                                              child: ConstrainedBox(
                                                constraints: BoxConstraints(
                                                  maxWidth:
                                                      geo.lyricsMaxLineWidth,
                                                ),
                                                child: const SyncedLyricsView(
                                                  desktopExpanded: true,
                                                  forceLeftAlign: true,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                    const SizedBox(height: 12),
                    DesktopQuietChromeFade(
                      key: const Key('desktop_np_bottom_chrome_fade'),
                      child: AmbientTimelineGlow(
                        color: meshSpec.accentFg,
                        child: Row(
                          children: [
                            if (track != null)
                              _buildDesktopTransportRow(
                                isPlaying: isPlaying,
                                isShuffleEnabled: widget.isShuffleEnabled,
                                repeatMode: widget.repeatMode,
                                ctrl: ctrl,
                                tokens: overlayTokens,
                                strings: strings,
                                playButtonBg: Colors.transparent,
                                playButtonFg: meshSpec.accentFg,
                              ),
                            if (track != null) const SizedBox(width: 16),
                            const Expanded(
                              child: DesktopPlaybackTimeline(ruler: true),
                            ),
                            const SizedBox(width: 16),
                            DesktopNowPlayingVolumeControl(
                              tokens: overlayTokens,
                              strings: strings,
                              compact: viewport.width < 980,
                            ),
                          ],
                        ),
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

/// Animate only the stage so toolbar focus survives a visibility change.
class DesktopLyricsStage extends StatelessWidget {
  const DesktopLyricsStage({
    super.key,
    required this.visible,
    this.retainStage = false,
    required this.builder,
  });

  final bool visible;
  final bool retainStage;
  final LayoutWidgetBuilder builder;

  @override
  Widget build(BuildContext context) => DesktopEntrance(
    key: retainStage ? null : ValueKey(visible),
    offset: 6,
    child: LayoutBuilder(builder: builder),
  );
}
