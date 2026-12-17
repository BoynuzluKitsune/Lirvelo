import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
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
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/components/playback_motion.dart';
import 'package:lirvelo/ui/components/track_info_dialog.dart';
import 'package:lirvelo/ui/library/metadata_editor_dialog.dart';
import 'package:lirvelo/ui/navigation/desktop_brand.dart';
import 'package:lirvelo/ui/navigation/desktop_motion.dart';
import 'package:lirvelo/ui/navigation/desktop_player.dart'
    show
        DesktopFlightScope,
        DesktopNowPlayingVolumeControl,
        DesktopPlaybackTimeline,
        DesktopTransportIcon,
        showDesktopSleepMenu;
import 'package:lirvelo/ui/navigation/desktop_sleeve.dart';
import 'package:lirvelo/ui/now_playing/ambient_mesh_backdrop.dart';
import 'package:lirvelo/ui/now_playing/lyrics_search_sheet.dart';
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
  LirveloThemeTokens effectiveTokens, {
  Widget? extraAction,
});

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
        icon: Icons.shuffle_rounded,
        active: isShuffleEnabled,
        onPressed: ctrl.toggleShuffle,
        tokens: tokens,
      ),
      const SizedBox(width: 6),
      DesktopTransportIcon(
        tooltip: strings.desktopPreviousAction,
        icon: Icons.skip_previous_rounded,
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
        icon: Icons.skip_next_rounded,
        onPressed: ctrl.next,
        tokens: tokens,
      ),
      const SizedBox(width: 6),
      DesktopTransportIcon(
        tooltip: strings.desktopRepeatAction,
        icon: repeatMode == RepeatMode.one
            ? Icons.repeat_one_rounded
            : Icons.repeat_rounded,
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
  const DesktopFullBleedNowPlaying({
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
  bool _showLyricsDrawer = false;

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
        errorBuilder: (_, _, _) => sleeve,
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
                    widget.buildUtilityBar(
                      overlayTokens,
                      extraAction: IconButton(
                        key: const Key('desktop_np_toggle_lyrics_btn'),
                        tooltip: widget.strings.lyricsTab,
                        onPressed: () => setState(
                          () => _showLyricsDrawer = !_showLyricsDrawer,
                        ),
                        icon: Icon(
                          Icons.subtitles_outlined,
                          color: _showLyricsDrawer
                              ? overlayTokens.accentColor
                              : scrimSpec.inactiveIconFg,
                        ),
                      ),
                    ),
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
                          : LayoutBuilder(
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
                                          if (_showLyricsDrawer) ...[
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
                                            flex: _showLyricsDrawer ? 0 : 1,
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
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    if (formatInfo.isNotEmpty &&
                                                        overlayTokens
                                                            .showFormatBadges) ...[
                                                      NowPlayingFormatBadge(
                                                        formatInfo: formatInfo,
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
                                                      titleSize: wide ? 32 : 24,
                                                    ),
                                                    const SizedBox(height: 16),
                                                    const DesktopPlaybackTimeline(),
                                                    const SizedBox(height: 10),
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
                                                        strings: widget.strings,
                                                        playButtonBg:
                                                            scrimSpec.primaryFg,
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
                                                            strings:
                                                                widget.strings,
                                                          ),
                                                    ),
                                                  ],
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
  const DesktopMinimalFocusNowPlaying({
    super.key,
    required this.tokens,
    required this.strings,
    required this.track,
    required this.isFavorite,
    required this.isPlaying,
    required this.isShuffleEnabled,
    required this.repeatMode,
    required this.speed,
    required this.sleepState,
    required this.ctrl,
    required this.artworkKey,
    required this.onClose,
    required this.onToggleFavorite,
    required this.styleButton,
  });

  final LirveloThemeTokens tokens;
  final AppStrings strings;
  final rust_lib.Track? track;
  final bool isFavorite;
  final bool isPlaying;
  final bool isShuffleEnabled;
  final RepeatMode repeatMode;
  final double speed;
  final SleepTimerState sleepState;
  final PlaybackController ctrl;
  final GlobalKey artworkKey;
  final VoidCallback onClose;
  final VoidCallback onToggleFavorite;
  final Widget styleButton;

  Future<void> _showSpeedPicker(BuildContext context, WidgetRef ref) async {
    final chosen = await showMotionDialog<double>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: tokens.surfaceColor,
        title: Text(strings.defaultPlaybackSpeedTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final s in const [0.75, 1.0, 1.25, 1.5, 1.75, 2.0])
              ListTile(
                dense: true,
                title: Text(
                  s == s.roundToDouble()
                      ? '${s.toStringAsFixed(1)}x'
                      : '${s.toStringAsFixed(2)}x',
                ),
                trailing: (speed - s).abs() < 0.01
                    ? Icon(Icons.check_rounded, color: tokens.accentColor)
                    : null,
                onTap: () => Navigator.pop(dialogCtx, s),
              ),
          ],
        ),
      ),
    );
    if (chosen != null) {
      await ref.read(appSettingsProvider.notifier).setPlaybackSpeed(chosen);
    }
  }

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
    final sleepRemain = sleepState.remainingSeconds ?? 0;
    final sleepBadgeText = sleepState.isEndOfTrack
        ? '♪'
        : '${sleepRemain ~/ 60}:${(sleepRemain % 60).toString().padLeft(2, '0')}';

    return Material(
      color: studioBg,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 18, 28, 24),
          child: Column(
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 3.5,
                    ),
                    child: Text(
                      indexLabel,
                      key: const Key('desktop_minimal_index_datum'),
                      style: tokens.bodyStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 1.6,
                        color: tokens.subtextColor,
                        fontFeatures: kTabularFigures,
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (sleepState.isActive)
                    Container(
                      key: const Key('desktop_sleep_timer_countdown'),
                      margin: const EdgeInsets.only(right: 6),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.accentColor,
                        borderRadius: BorderRadius.circular(tokens.radiusPill),
                      ),
                      child: Text(
                        sleepBadgeText,
                        style: tokens.bodyStyle(
                          color: tokens.onAccentColor,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          fontFeatures: kTabularFigures,
                        ),
                      ),
                    ),
                  if (track != null)
                    IconButton(
                      tooltip: strings.lyricsTab,
                      icon: Icon(
                        Icons.lyrics_outlined,
                        color: tokens.subtextColor,
                      ),
                      onPressed: () => showMotionDialog<void>(
                        context: context,
                        builder: (context) => const Dialog(
                          child: SizedBox(
                            width: 520,
                            child: Column(
                              children: [
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: CloseButton(),
                                ),
                                Expanded(
                                  child: SyncedLyricsView(desktopExpanded: true),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  Builder(
                    builder: (menuBtnCtx) => PopupMenuButton<String>(
                      key: const Key('desktop_np_more_btn'),
                      tooltip: strings.tooltipMore,
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        color: tokens.subtextColor,
                      ),
                      onSelected: (value) {
                        switch (value) {
                          case 'add_playlist':
                            if (track != null) {
                              unawaited(
                                showAddToPlaylistSheet(
                                  context,
                                  tracks: [track!],
                                ),
                              );
                            }
                          case 'lyrics':
                            if (track != null) {
                              unawaited(
                                showLyricsSearchSheet(context, track: track!),
                              );
                            }
                          case 'speed':
                            unawaited(_showSpeedPicker(context, ref));
                          case 'sleep':
                            unawaited(
                              showDesktopSleepMenu(
                                menuBtnCtx,
                                ref,
                                strings,
                                tokens,
                              ),
                            );
                          case 'eq':
                            showEqualizerSheet(context);
                          case 'metadata':
                            if (track != null) {
                              unawaited(
                                showMotionDialog<void>(
                                  context: context,
                                  builder: (_) => MetadataEditorDialog(
                                    track: track!,
                                    onTrackUpdated: (_) => ref
                                        .read(libraryProvider.notifier)
                                        .scan(),
                                  ),
                                ),
                              );
                            }
                          case 'info':
                            if (track != null) {
                              unawaited(
                                showTrackInfoDialog(
                                  context,
                                  track: track!,
                                  strings: strings,
                                  tokens: tokens,
                                ),
                              );
                            }
                        }
                      },
                      itemBuilder: (_) => [
                        if (track != null) ...[
                          PopupMenuItem(
                            value: 'add_playlist',
                            child: Text(strings.addToPlaylist),
                          ),
                          PopupMenuItem(
                            value: 'lyrics',
                            child: Text(strings.desktopSearchLyricsAction),
                          ),
                        ],
                        PopupMenuItem(
                          value: 'speed',
                          child: Text(strings.defaultPlaybackSpeedTitle),
                        ),
                        PopupMenuItem(
                          value: 'sleep',
                          child: Text(strings.sleepTimerTitle),
                        ),
                        PopupMenuItem(
                          value: 'eq',
                          child: Text(strings.equalizerTitle),
                        ),
                        if (track != null) ...[
                          PopupMenuItem(
                            value: 'metadata',
                            child: Text(strings.editMetadataTitle),
                          ),
                          PopupMenuItem(
                            value: 'info',
                            child: Text(strings.menuTrackInfo),
                          ),
                        ],
                      ],
                    ),
                  ),
                  styleButton,
                  IconButton(
                    tooltip: strings.desktopCloseLabel,
                    onPressed: onClose,
                    icon: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 28,
                      color: tokens.textColor,
                    ),
                  ),
                ],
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
                    : LayoutBuilder(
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
                                  const SizedBox(height: 8),
                                ],
                                Container(
                                  height: 1,
                                  color: tokens.borderColor.withValues(
                                    alpha: 0.45,
                                  ),
                                ),
                                const SizedBox(height: 16),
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
                                            ? Icons.favorite_rounded
                                            : Icons.favorite_border_rounded,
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
                                child: Center(child: galleryFrame),
                              ),
                              const SizedBox(width: 20),
                              Container(
                                width: 1,
                                height: (artSize * 0.88).clamp(120.0, 320.0),
                                color: tokens.borderColor.withValues(
                                  alpha: 0.48,
                                ),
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
  const DesktopLyricsFirstNowPlaying({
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
              child: AlbumAmbientBackground(
                rich: richGlow,
                color: glowColor,
                hasGlow: hasGlow,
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
                        : LayoutBuilder(
                            builder: (context, constraints) {
                              final wide = constraints.maxWidth >= 900;
                              if (wide) {
                                return Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    SizedBox(
                                      width: 248,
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
                                                  size: 168,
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

/// Desktop `Ambient Mesh` layout (3D): performance-gated organic luminous
/// aura canvas with floating artwork and a borderless synced lyrics pane.
class DesktopAmbientMeshNowPlaying extends StatelessWidget {
  const DesktopAmbientMeshNowPlaying({
    super.key,
    required this.tokens,
    required this.strings,
    required this.track,
    required this.isPlaying,
    required this.isShuffleEnabled,
    required this.repeatMode,
    required this.isForeground,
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
  final bool isForeground;
  final NowPlayingMeshPalette? palette;
  final PlaybackController ctrl;
  final GlobalKey artworkKey;
  final VoidCallback onClose;
  final DesktopUtilityBarBuilder buildUtilityBar;

  @override
  Widget build(BuildContext context) {
    final fallbackSpot = track != null
        ? DesktopSleeve.spotColor(
            ArtworkThumbnail.sleeveFor(track!.album, track!.title),
          )
        : null;
    final meshSpec = AmbientMeshColorSpec.fromPalette(
      tokens: tokens,
      palette: palette,
      fallbackSpotColor: fallbackSpot,
      desktop: true,
    );
    final trimmedPath = track?.coverPath?.trim();
    final auraImage = (trimmedPath != null && trimmedPath.isNotEmpty)
        ? NowPlayingPaletteService.peekAuraImage((
            trimmedPath,
            track?.fileModified,
          ))
        : null;
    final overlayTokens = meshSpec.toOverlayTokens(tokens);
    final flying = DesktopFlightScope.active(context);
    final formatInfo = formatTrackAudioSpecs(track);

    return Theme(
      data: overlayTokens.toThemeData(),
      child: Material(
        color: meshSpec.deepBase,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: AmbientMeshBackdrop(
                spec: meshSpec,
                isForeground: isForeground,
                auraImage: auraImage,
              ),
            ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(28, 18, 28, 22),
                child: Column(
                  children: [
                    buildUtilityBar(overlayTokens),
                    const SizedBox(height: 14),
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
                          : LayoutBuilder(
                              builder: (context, constraints) {
                                final wide = constraints.maxWidth >= 720;
                                final compact = constraints.maxHeight < 520;
                                final artSize =
                                    (constraints.maxHeight *
                                            (compact ? .33 : .44))
                                        .clamp(136.0, 300.0);

                                final artBox = Opacity(
                                  key: artworkKey,
                                  opacity: flying ? 0 : 1,
                                  child: Container(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(
                                        overlayTokens.radiusLg,
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: meshSpec.ambientGlowColor
                                              .withValues(alpha: 0.42),
                                          blurRadius: 44,
                                          spreadRadius: 1,
                                          offset: const Offset(0, 14),
                                        ),
                                        BoxShadow(
                                          color: Colors.black.withValues(
                                            alpha: 0.38,
                                          ),
                                          blurRadius: 28,
                                          offset: const Offset(0, 10),
                                        ),
                                      ],
                                    ),
                                    child: DesktopEntrance(
                                      key: ValueKey((
                                        track!.id,
                                        track!.coverPath,
                                      )),
                                      offset: 14,
                                      child: ArtworkThumbnail(
                                        coverPath: track!.coverPath,
                                        cacheRevision: track!.fileModified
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
                                            track!.album ??
                                            track!.artist ??
                                            track!.title,
                                      ),
                                    ),
                                  ),
                                );

                                final console = Padding(
                                  padding: compact
                                      ? EdgeInsets.zero
                                      : const EdgeInsets.symmetric(
                                          horizontal: 20,
                                          vertical: 16,
                                        ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      _buildDesktopTrackTitleAndLinks(
                                        track: track!,
                                        tokens: overlayTokens,
                                        strings: strings,
                                        onClose: onClose,
                                        textAlign: TextAlign.center,
                                        titleSize: compact ? 19 : 24,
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
                                      const SizedBox(height: 12),
                                      AmbientTimelineGlow(
                                        color: meshSpec.accentFg,
                                        child: const DesktopPlaybackTimeline(),
                                      ),
                                      const SizedBox(height: 8),
                                      _buildDesktopTransportRow(
                                        isPlaying: isPlaying,
                                        isShuffleEnabled: isShuffleEnabled,
                                        repeatMode: repeatMode,
                                        ctrl: ctrl,
                                        tokens: overlayTokens,
                                        strings: strings,
                                        playButtonBg: meshSpec.primaryFg,
                                        playButtonFg: const Color(0xFF0A0D12),
                                      ),
                                      const SizedBox(height: 8),
                                      DesktopNowPlayingVolumeControl(
                                        tokens: overlayTokens,
                                        strings: strings,
                                      ),
                                    ],
                                  ),
                                );

                                if (!wide) {
                                  return SingleChildScrollView(
                                    primary: false,
                                    child: Column(
                                      children: [
                                        artBox,
                                        const SizedBox(height: 16),
                                        ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            maxWidth: 480,
                                          ),
                                          child: console,
                                        ),
                                        const SizedBox(height: 18),
                                        Container(
                                          height: constraints.maxHeight * 0.72,
                                          padding: const EdgeInsets.all(16),
                                          child: const SyncedLyricsView(),
                                        ),
                                      ],
                                    ),
                                  );
                                }

                                return Row(
                                  children: [
                                    Expanded(
                                      flex: 5,
                                      child: SingleChildScrollView(
                                        primary: false,
                                        child: Column(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            artBox,
                                            const SizedBox(height: 18),
                                            ConstrainedBox(
                                              constraints: const BoxConstraints(
                                                maxWidth: 460,
                                              ),
                                              child: console,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 24),
                                    Expanded(
                                      flex: 5,
                                      child: const Padding(
                                        padding: EdgeInsets.all(18),
                                        child: SyncedLyricsView(
                                          desktopExpanded: true,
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
