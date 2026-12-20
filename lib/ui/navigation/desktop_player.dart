import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';

import 'desktop_sleeve.dart';

import 'package:lirvelo/ui/components/artwork_flow.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart' show libraryProvider;
import 'package:lirvelo/library/library_refresh.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/playback/sleep_timer_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/add_to_playlist_sheet.dart';
import 'package:lirvelo/ui/components/equalizer_dialog.dart';
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/components/track_info_dialog.dart';
import 'package:lirvelo/ui/library/metadata_editor_dialog.dart';
import 'package:lirvelo/ui/now_playing/lyrics_search_sheet.dart';
import 'package:lirvelo/ui/now_playing/synced_lyrics_view.dart';

import 'desktop_brand.dart';
import 'desktop_hover.dart';
import 'desktop_motion.dart';

import 'package:lirvelo/ui/components/waveform_seekbar.dart';
import 'package:lirvelo/ui/now_playing/now_playing_controls.dart'
    show
        AlbumAmbientBackground,
        MarqueeTitleText,
        NowPlayingStyleButton,
        showNowPlayingQueueSheet;
import 'package:lirvelo/ui/now_playing/now_playing_layouts_desktop.dart';
import 'package:lirvelo/ui/now_playing/now_playing_layouts_mobile.dart'
    show minimalStudioGround;
import 'package:lirvelo/ui/now_playing/now_playing_palette.dart';

import 'package:lirvelo/ui/components/playback_motion.dart';
import 'package:lirvelo/ui/components/record_print.dart';

// A position tick must not rebuild artwork, lyrics and transport controls.
final _transport = playbackControllerProvider.select((async) {
  final state = async.value ?? const PlaybackStateData();
  return (
    currentTrack: state.currentTrack,
    isPlaying: state.isPlaying,
    isShuffleEnabled: state.isShuffleEnabled,
    repeatMode: state.repeatMode,
    volume: state.volume,
    isMuted: state.isMuted,
  );
});

enum DesktopRightTab { nowPlaying, lyrics, queue }

final desktopFavoriteProvider = FutureProvider.autoDispose.family<bool, int>((
  ref,
  id,
) async {
  ref.watch(libraryRefreshProvider.select((event) => event.playlists));
  try {
    return await rust_lib.isFavorite(
      dbPath: await AppPaths.databasePath(),
      trackId: id,
    );
  } catch (_) {
    return false;
  }
});

class DesktopPlayerBar extends ConsumerStatefulWidget {
  const DesktopPlayerBar({
    super.key,
    required this.artworkKey,
    required this.panelOpen,
    required this.showingCover,
    required this.onToggleCover,
    required this.activePanelTab,
    required this.onToggleQueue,
    required this.onToggleLyrics,
  });

  final GlobalKey artworkKey;
  final bool panelOpen;
  final bool showingCover;
  final VoidCallback onToggleCover;
  final DesktopRightTab activePanelTab;
  final VoidCallback onToggleQueue;
  final VoidCallback onToggleLyrics;

  @override
  ConsumerState<DesktopPlayerBar> createState() => _DesktopPlayerBarState();
}

class _DesktopPlayerBarState extends ConsumerState<DesktopPlayerBar> {
  Future<void> _toggleFavorite(int trackId) async {
    final refresh = ref.read(libraryRefreshProvider.notifier);
    try {
      final dbPath = await AppPaths.databasePath();
      await rust_lib.toggleFavorite(dbPath: dbPath, trackId: trackId);
      if (mounted) refresh.playlistsChanged();
    } catch (_) {
      if (mounted) {
        LirveloToast.show(
          ToastMessage(
            content: Text(ref.read(stringsProvider).favoriteChangeFailed),
          ),
        );
      }
    }
  }

  Future<void> _showSleepMenu(BuildContext context, AppStrings strings) =>
      _showDesktopSleepMenu(
        context,
        ref,
        strings,
        LirveloThemeTokens.of(context),
        aboveAnchor: true,
      );

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    final strings = ref.watch(stringsProvider);
    final state = ref.watch(_transport);
    final ctrl = ref.read(playbackControllerProvider.notifier);
    final sleepState = ref.watch(sleepTimerControllerProvider);
    final track = state.currentTrack;

    final isFavorite =
        track != null &&
        (ref.watch(desktopFavoriteProvider(track.id)).value ?? false);

    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 960;
    final showVolSlider = width >= 860;
    final sideWidth = wide
        ? 308.0
        : showVolSlider
        ? 274.0
        : 210.0;

    void expandNowPlaying() =>
        ref.read(widgetOpenNowPlayingProvider.notifier).requestOpen();

    final formatLabel = track == null
        ? ''
        : [
            if (track.format != null && track.format!.isNotEmpty)
              track.format!.toUpperCase(),
            if (track.bitrate != null && track.bitrate! > 0)
              '${track.bitrate} kbps',
          ].join(' · ');

    return SizedBox(
      height: 86,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: wide ? 16 : 12),
        child: Row(
          children: [
            // Left: Track Artwork + Metadata + Favorite
            SizedBox(
              width: sideWidth,
              child: Row(
                children: [
                  DesktopHover(
                    builder: (context, artworkHover) => InkWell(
                      borderRadius: BorderRadius.circular(tokens.radiusSm),
                      onTap: track == null ? null : expandNowPlaying,
                      child: Stack(
                        key: widget.artworkKey,
                        alignment: Alignment.center,
                        children: [
                          DesktopArtwork(
                            key: ValueKey((
                              track?.id,
                              track?.coverPath,
                              track?.fileModified,
                            )),
                            coverPath: track?.coverPath,
                            cacheRevision: track?.fileModified.toInt() ?? 0,
                            size: 52,
                            radius: tokens.radiusSm,
                            seed: track?.album ?? track?.artist ?? track?.title,
                          ),
                          if (track != null && artworkHover)
                            Container(
                              width: 52,
                              height: 52,
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.45),
                                borderRadius: BorderRadius.circular(
                                  tokens.radiusSm,
                                ),
                              ),
                              child: const Icon(
                                Icons.open_in_full_rounded,
                                size: 18,
                                color: Colors.white,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        GestureDetector(
                          onTap: track == null ? null : expandNowPlaying,
                          child: MarqueeTitleText(
                            text: track?.title ?? strings.desktopNothingPlaying,
                            style: tokens.bodyStyle(
                              color: track != null
                                  ? tokens.textColor
                                  : tokens.subtextColor,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (track != null) ...[
                          const SizedBox(height: 2),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: DesktopMetaLink(
                                  text: track.artist ?? strings.unknownArtist,
                                  style: tokens.bodyStyle(
                                    color: tokens.subtextColor,
                                    fontSize: 12,
                                  ),
                                  onTap:
                                      track.artist != null &&
                                          track.artist!.trim().isNotEmpty
                                      ? () => ref
                                            .read(
                                              desktopLibraryJumpProvider
                                                  .notifier,
                                            )
                                            .jumpToArtist(track.artist!)
                                      : null,
                                ),
                              ),
                              if (tokens.showFormatBadges &&
                                  formatLabel.isNotEmpty) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: tokens.elevatedSurfaceColor,
                                    borderRadius: BorderRadius.circular(4),
                                    border: Border.all(
                                      color: tokens.borderColor,
                                      width: 0.75,
                                    ),
                                  ),
                                  child: Text(
                                    formatLabel,
                                    style: tokens.bodyStyle(
                                      color: tokens.subtextColor,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                      fontFeatures: kTabularFigures,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (track != null) ...[
                    const SizedBox(width: 6),
                    PlaybackMotion(
                      favorite: isFavorite,
                      child: IconButton(
                        tooltip: isFavorite
                            ? strings.desktopFavoriteRemove
                            : strings.desktopFavoriteAdd,
                        onPressed: () => _toggleFavorite(track.id),
                        icon: Icon(
                          isFavorite
                              ? ActionIcons.favoriteOn
                              : ActionIcons.favoriteOff,
                          size: 17,
                          color: isFavorite
                              ? tokens.accentColor
                              : tokens.subtextColor,
                        ),
                        constraints: const BoxConstraints.tightFor(
                          width: 30,
                          height: 30,
                        ),
                        padding: EdgeInsets.zero,
                      ),
                    ),
                  ],
                ],
              ),
            ),

            // Center: Perfectly Centered Transport + Seekbar
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 540),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _TransportIcon(
                            tooltip: strings.desktopShuffleAction,
                            icon: ActionIcons.shuffle,
                            active: state.isShuffleEnabled,
                            onPressed: track == null
                                ? null
                                : ctrl.toggleShuffle,
                            tokens: tokens,
                          ),
                          const SizedBox(width: 4),
                          _TransportIcon(
                            tooltip: strings.desktopPreviousAction,
                            icon: ActionIcons.previous,
                            onPressed: track == null ? null : ctrl.previous,
                            tokens: tokens,
                          ),
                          const SizedBox(width: 8),
                          PlaybackMotion(
                            child: FilledButton(
                              onPressed: track == null
                                  ? null
                                  : ctrl.togglePlayPause,
                              style: FilledButton.styleFrom(
                                backgroundColor: tokens.accentColor,
                                foregroundColor: tokens.onAccentColor,
                                disabledBackgroundColor:
                                    tokens.elevatedSurfaceColor,
                                disabledForegroundColor: tokens.subtextColor,
                                shape: const CircleBorder(),
                                padding: EdgeInsets.zero,
                                minimumSize: const Size(42, 42),
                                maximumSize: const Size(42, 42),
                              ),
                              child: PlayPauseIcon(
                                playing: state.isPlaying,
                                color: track == null
                                    ? tokens.subtextColor
                                    : tokens.onAccentColor,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          _TransportIcon(
                            tooltip: strings.desktopNextAction,
                            icon: ActionIcons.next,
                            onPressed: track == null ? null : ctrl.next,
                            tokens: tokens,
                          ),
                          const SizedBox(width: 4),
                          _TransportIcon(
                            tooltip: strings.desktopRepeatAction,
                            icon: state.repeatMode == RepeatMode.one
                                ? ActionIcons.repeatOne
                                : ActionIcons.repeat,
                            active: state.repeatMode != RepeatMode.off,
                            onPressed: track == null ? null : ctrl.toggleRepeat,
                            tokens: tokens,
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      const _PlaybackTimeline(),
                    ],
                  ),
                ),
              ),
            ),

            // Right: Utility Controls + Volume + Expand
            SizedBox(
              width: sideWidth,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Builder(
                    builder: (btnCtx) {
                      final sleepTooltip = sleepState.isActive
                          ? (sleepState.isEndOfTrack
                                ? '${strings.sleepTimerTitle} (${strings.sleepEndOfTrack})'
                                : '${strings.sleepTimerTitle} (${strings.sleepTimerRemaining((sleepState.remainingSeconds ?? 0) ~/ 60, (sleepState.remainingSeconds ?? 0) % 60)})')
                          : strings.sleepTimerTitle;
                      return Stack(
                        clipBehavior: Clip.none,
                        children: [
                          _TransportIcon(
                            tooltip: sleepTooltip,
                            icon: ActionIcons.sleepTimer,
                            active: sleepState.isActive,
                            onPressed: () => _showSleepMenu(btnCtx, strings),
                            tokens: tokens,
                          ),
                          if (sleepState.isActive)
                            Positioned(
                              top: 4,
                              right: 4,
                              child: IgnorePointer(
                                child: Container(
                                  width: 6,
                                  height: 6,
                                  decoration: BoxDecoration(
                                    color: tokens.accentColor,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                  _TransportIcon(
                    tooltip: strings.equalizerTitle,
                    icon: ActionIcons.equalizer,
                    onPressed: () => showEqualizerSheet(context),
                    tokens: tokens,
                  ),
                  _TransportIcon(
                    tooltip: strings.desktopLyricsTab,
                    icon: ActionIcons.lyrics,
                    active:
                        widget.panelOpen &&
                        widget.activePanelTab == DesktopRightTab.lyrics,
                    onPressed: widget.onToggleLyrics,
                    tokens: tokens,
                  ),
                  _TransportIcon(
                    tooltip: strings.desktopQueueTitle,
                    icon: ActionIcons.queue,
                    active:
                        widget.panelOpen &&
                        widget.activePanelTab == DesktopRightTab.queue,
                    onPressed: widget.onToggleQueue,
                    tokens: tokens,
                  ),
                  _TransportIcon(
                    tooltip: state.isMuted
                        ? strings.desktopMuteTooltip
                        : strings.desktopVolumeTooltip,
                    icon: state.isMuted || state.volume == 0
                        ? ActionIcons.mute
                        : state.volume < 0.5
                        ? ActionIcons.volumeDown
                        : ActionIcons.volume,
                    onPressed: ctrl.toggleMute,
                    tokens: tokens,
                  ),
                  if (showVolSlider)
                    SizedBox(
                      width: 76,
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 3,
                          activeTrackColor: tokens.accentColor,
                          inactiveTrackColor: tokens.borderColor,
                          thumbColor: tokens.textColor,
                          overlayShape: SliderComponentShape.noOverlay,
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 4.5,
                          ),
                        ),
                        child: Slider(
                          value: (state.isMuted ? 0.0 : state.volume).clamp(
                            0.0,
                            1.0,
                          ),
                          onChanged: ctrl.setVolume,
                        ),
                      ),
                    ),
                  _TransportIcon(
                    tooltip: widget.showingCover
                        ? strings.desktopHidePlayingPanel
                        : strings.desktopOpenPlayingPanel,
                    icon: Icons.view_sidebar_outlined,
                    active: widget.showingCover,
                    onPressed: widget.onToggleCover,
                    tokens: tokens,
                  ),
                  if (wide)
                    _TransportIcon(
                      tooltip: strings.desktopNowPlayingTooltip,
                      icon: Icons.open_in_full_rounded,
                      onPressed: track == null ? null : expandNowPlaying,
                      tokens: tokens,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TransportIcon extends StatelessWidget {
  const _TransportIcon({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    required this.tokens,
    this.active = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final LirveloThemeTokens tokens;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return PlaybackMotion(
      child: IconButton(
        tooltip: tooltip,
        style: IconButton.styleFrom(shape: const CircleBorder()),
        onPressed: onPressed,
        icon: Icon(icon, size: 20),
        color: active ? tokens.accentColor : tokens.textColor,
        disabledColor: tokens.subtextColor.withValues(alpha: 0.4),
        constraints: const BoxConstraints.tightFor(width: 32, height: 32),
        padding: EdgeInsets.zero,
      ),
    );
  }
}

class _PlaybackTimeline extends ConsumerWidget {
  const _PlaybackTimeline({this.hairline = false});

  final bool hairline;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(appForegroundProvider)) return const SizedBox.shrink();
    final (position, duration) = ref.watch(
      playbackControllerProvider.select((async) {
        final state = async.value;
        final length = state?.duration.inMilliseconds ?? 0;
        return (
          state?.position.inMilliseconds ?? 0,
          length > 0 ? length : (state?.currentTrack?.durationMs ?? 0),
        );
      }),
    );
    return RepaintBoundary(
      child: _DesktopSeekBar(
        positionMs: position,
        durationMs: duration,
        hairline: hairline,
        onSeek: (ms) => ref
            .read(playbackControllerProvider.notifier)
            .seek(Duration(milliseconds: ms)),
      ),
    );
  }
}

class _DesktopSeekBar extends ConsumerStatefulWidget {
  const _DesktopSeekBar({
    required this.positionMs,
    required this.durationMs,
    required this.onSeek,
    this.hairline = false,
  });

  final int positionMs;
  final int durationMs;
  final ValueChanged<int> onSeek;
  final bool hairline;

  @override
  ConsumerState<_DesktopSeekBar> createState() => _DesktopSeekBarState();
}

class _DesktopSeekBarState extends ConsumerState<_DesktopSeekBar> {
  double? _dragFraction;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    final total = widget.durationMs;
    final liveFraction = total <= 0
        ? 0.0
        : (widget.positionMs / total).clamp(0.0, 1.0);
    final value = _dragFraction ?? liveFraction;
    final displayMs = _dragFraction != null
        ? (_dragFraction! * total).round()
        : widget.positionMs;
    final showThumb = _hovered || _dragFraction != null;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: SizedBox(
        height: 20,
        child: Row(
          children: [
            SizedBox(
              width: 42,
              child: Text(
                formatDesktopDuration(displayMs),
                textAlign: TextAlign.right,
                style: tokens.bodyStyle(
                  color: tokens.subtextColor,
                  fontSize: 11,
                  fontFeatures: kTabularFigures,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child:
                  total > 0 &&
                      tokens.progressBarStyle != ProgressBarStyle.thinLine
                  ? WaveformSeekbar(
                      progress: liveFraction,
                      tokens: tokens,
                      isPlaying: ref.watch(
                        playbackControllerProvider.select(
                          (v) => v.value?.isPlaying ?? false,
                        ),
                      ),
                      style: tokens.progressBarStyle,
                      duration: Duration(milliseconds: total),
                      strings: ref.watch(stringsProvider),
                      onPreview: (v) => setState(() => _dragFraction = v),
                      onSeek: (v) => widget.onSeek((v * total).round()),
                    )
                  : DesktopProgressTrack(
                      value: value,
                      enabled: total > 0,
                      showThumb: showThumb,
                      tokens: tokens,
                      hairline: widget.hairline,
                      onChangeStart: (v) => setState(() => _dragFraction = v),
                      onChanged: (v) => setState(() => _dragFraction = v),
                      onCancel: () => setState(() => _dragFraction = null),
                      onChangeEnd: (v) {
                        final position = _dragFraction ?? v;
                        setState(() => _dragFraction = null);
                        widget.onSeek((position * total).round());
                      },
                    ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 42,
              child: Text(
                formatDesktopDuration(total),
                style: tokens.bodyStyle(
                  color: tokens.subtextColor,
                  fontSize: 11,
                  fontFeatures: kTabularFigures,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

typedef DesktopSidebarAtmosphereSpec = ({
  Color baseColor,
  LinearGradient? gradient,
  Color dividerColor,
  Color worstCompositedBg,
});

/// Resolves a subtle, static atmospheric background for [DesktopRightPanel]
/// matching the active [NowPlayingStyle] without competing with text contrast.
DesktopSidebarAtmosphereSpec resolveDesktopSidebarAtmosphere({
  required LirveloThemeTokens tokens,
  required NowPlayingStyle style,
  required NowPlayingMeshPalette? palette,
  Color? fallbackSpotColor,
  required bool highContrast,
}) {
  if (highContrast) {
    return (
      baseColor: tokens.surfaceColor,
      gradient: null,
      dividerColor: tokens.borderColor,
      worstCompositedBg: tokens.surfaceColor,
    );
  }

  final isLight = tokens.isLight;
  final primarySource =
      palette?.orbPrimary ?? fallbackSpotColor ?? tokens.accentColor;
  final secondarySource = palette?.orbSecondary ?? tokens.secondaryAccentColor;

  switch (style) {
    case NowPlayingStyle.ambientMesh:
      final topAlpha = isLight ? 0.10 : 0.13;
      final midAlpha = isLight ? 0.045 : 0.06;
      final topOverlay = primarySource.withValues(alpha: topAlpha);
      final midOverlay = secondarySource.withValues(alpha: midAlpha);
      return (
        baseColor: tokens.surfaceColor,
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          stops: const [0.0, 0.52, 1.0],
          colors: [
            Color.alphaBlend(topOverlay, tokens.surfaceColor),
            Color.alphaBlend(midOverlay, tokens.surfaceColor),
            tokens.surfaceColor,
          ],
        ),
        dividerColor: Color.alphaBlend(
          primarySource.withValues(alpha: isLight ? 0.18 : 0.24),
          tokens.borderColor,
        ),
        worstCompositedBg: Color.alphaBlend(topOverlay, tokens.surfaceColor),
      );
    case NowPlayingStyle.fullBleed:
      final tintSource = palette?.deepBase ?? primarySource;
      final topOverlay = tintSource.withValues(alpha: isLight ? 0.08 : 0.10);
      return (
        baseColor: tokens.surfaceColor,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0.0, 0.65, 1.0],
          colors: [
            Color.alphaBlend(topOverlay, tokens.surfaceColor),
            Color.alphaBlend(
              tintSource.withValues(alpha: isLight ? 0.03 : 0.04),
              tokens.surfaceColor,
            ),
            tokens.surfaceColor,
          ],
        ),
        dividerColor: Color.alphaBlend(
          tintSource.withValues(alpha: isLight ? 0.16 : 0.22),
          tokens.borderColor,
        ),
        worstCompositedBg: Color.alphaBlend(topOverlay, tokens.surfaceColor),
      );
    case NowPlayingStyle.minimalFocus:
      final studioSurface = Color.lerp(
        tokens.surfaceColor,
        minimalStudioGround(tokens),
        0.35,
      )!;
      return (
        baseColor: studioSurface,
        gradient: null,
        dividerColor: tokens.borderColor.withValues(alpha: 0.65),
        worstCompositedBg: studioSurface,
      );
    case NowPlayingStyle.lyricsFirst:
      final topOverlay = tokens.accentColor.withValues(
        alpha: isLight ? 0.06 : 0.08,
      );
      return (
        baseColor: tokens.surfaceColor,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0.0, 0.55, 1.0],
          colors: [
            Color.alphaBlend(topOverlay, tokens.surfaceColor),
            tokens.surfaceColor,
            tokens.surfaceColor,
          ],
        ),
        dividerColor: tokens.borderColor.withValues(alpha: 0.72),
        worstCompositedBg: Color.alphaBlend(topOverlay, tokens.surfaceColor),
      );
    case NowPlayingStyle.classic:
      final topOverlay = tokens.accentColor.withValues(
        alpha: isLight ? 0.05 : 0.07,
      );
      return (
        baseColor: tokens.surfaceColor,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          stops: const [0.0, 0.5, 1.0],
          colors: [
            Color.alphaBlend(topOverlay, tokens.surfaceColor),
            tokens.surfaceColor,
            tokens.surfaceColor,
          ],
        ),
        dividerColor: tokens.borderColor.withValues(alpha: 0.72),
        worstCompositedBg: Color.alphaBlend(topOverlay, tokens.surfaceColor),
      );
  }
}

class DesktopRightPanel extends ConsumerStatefulWidget {
  const DesktopRightPanel({
    super.key,
    required this.width,
    required this.activeTab,
    required this.onSelectTab,
    required this.onClose,
    this.onToggleCollapse,
  });

  final double width;
  final DesktopRightTab activeTab;
  final ValueChanged<DesktopRightTab> onSelectTab;
  final VoidCallback onClose;
  final VoidCallback? onToggleCollapse;

  @override
  ConsumerState<DesktopRightPanel> createState() => _DesktopRightPanelState();
}

class _DesktopRightPanelState extends ConsumerState<DesktopRightPanel> {
  bool _inlineLyrics = false;
  bool _hadCoverColors = false;
  NowPlayingCoverKey? _lastCoverKey;
  int _paletteGen = 0;
  NowPlayingMeshPalette? _palette;

  void _syncPalette(rust_lib.Track? track, bool needsPalette) {
    final coverPath = track?.coverPath?.trim();
    final NowPlayingCoverKey? key =
        needsPalette && coverPath != null && coverPath.isNotEmpty
        ? (coverPath, track?.fileModified)
        : null;
    if (key == _lastCoverKey) return;
    _lastCoverKey = key;
    final gen = ++_paletteGen;
    if (key == null) {
      _palette = null;
      return;
    }
    final cached = NowPlayingPaletteService.peekCached(key);
    if (cached != null) {
      _palette = cached;
      return;
    }
    _palette = null;
    NowPlayingPaletteService.extract(key).then((extracted) {
      if (mounted && gen == _paletteGen && key == _lastCoverKey) {
        setState(() => _palette = extracted);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    final strings = ref.watch(stringsProvider);
    final style = ref.watch(
      appSettingsProvider.select((s) => s.nowPlayingStyle),
    );
    final current = ref.watch(
      playbackControllerProvider.select((a) => a.value?.currentTrack),
    );
    final queue = ref.watch(
      playbackControllerProvider.select((v) => v.value?.queue ?? const []),
    );
    final currentIndex = ref.watch(
      playbackControllerProvider.select((v) => v.value?.currentIndex),
    );
    final isPlaying = ref.watch(
      playbackControllerProvider.select((v) => v.value?.isPlaying ?? false),
    );
    final ctrl = ref.read(playbackControllerProvider.notifier);

    final needsPalette =
        style == NowPlayingStyle.ambientMesh ||
        style == NowPlayingStyle.fullBleed;
    _syncPalette(current, tokens.dynamicCoverTheme && needsPalette);

    final fallbackSpot = tokens.dynamicCoverTheme && current != null
        ? DesktopSleeve.spotColor(
            current.album ?? current.artist ?? current.title,
          )
        : null;
    final mq = MediaQuery.maybeOf(context);
    final highContrast = mq?.highContrast ?? false;
    final motion = LirveloMotionSpec.of(context);
    final disableAnimations =
        motion.reduceMotion ||
        tokens.animationSpeed == AnimationSpeed.off ||
        (mq?.disableAnimations ?? false);
    final atmosphere = resolveDesktopSidebarAtmosphere(
      tokens: tokens,
      style: style,
      palette: _palette,
      fallbackSpotColor: fallbackSpot,
      highContrast: highContrast,
    );
    final resetCover = _hadCoverColors && !tokens.dynamicCoverTheme;
    _hadCoverColors = tokens.dynamicCoverTheme;
    final transitionDuration = resetCover || disableAnimations
        ? Duration.zero
        : const Duration(milliseconds: 240);

    Widget wrapAtmosphere(Widget child) => AnimatedContainer(
      key: const Key('desktop_right_panel_atmosphere'),
      duration: transitionDuration,
      curve: LirveloMotionSpec.curveStandard,
      decoration: BoxDecoration(
        color: atmosphere.baseColor,
        gradient: atmosphere.gradient,
        border: Border(
          left: BorderSide(color: atmosphere.dividerColor, width: 1),
        ),
      ),
      child: child,
    );

    if (widget.width <= 96) {
      return Material(
        color: Colors.transparent,
        child: wrapAtmosphere(
          SizedBox(
            width: widget.width,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                children: [
                  if (widget.onToggleCollapse != null)
                    IconButton(
                      tooltip: strings.desktopExpandPanel,
                      color: tokens.subtextColor,
                      onPressed: widget.onToggleCollapse,
                      icon: const Icon(Icons.chevron_left_rounded, size: 20),
                      constraints: const BoxConstraints.tightFor(
                        width: 36,
                        height: 36,
                      ),
                      padding: EdgeInsets.zero,
                    ),
                  const SizedBox(height: 6),
                  GestureDetector(
                    onTap: () {
                      widget.onSelectTab(DesktopRightTab.nowPlaying);
                      widget.onToggleCollapse?.call();
                    },
                    child: DesktopArtwork(
                      key: ValueKey((
                        current?.id,
                        current?.coverPath,
                        current?.fileModified,
                      )),
                      coverPath: current?.coverPath,
                      cacheRevision: current?.fileModified.toInt() ?? 0,
                      size: 36,
                      radius: tokens.radiusSm,
                      seed: current?.album ?? current?.artist ?? current?.title,
                    ),
                  ),
                  const SizedBox(height: 12),
                  _MiniRailTabButton(
                    icon: ActionIcons.albumActive,
                    tooltip: strings.desktopTabNowPlaying,
                    active: widget.activeTab == DesktopRightTab.nowPlaying,
                    tokens: tokens,
                    onTap: () {
                      widget.onSelectTab(DesktopRightTab.nowPlaying);
                      widget.onToggleCollapse?.call();
                    },
                  ),
                  const SizedBox(height: 4),
                  _MiniRailTabButton(
                    icon: ActionIcons.lyrics,
                    tooltip: strings.desktopLyricsTab,
                    active: widget.activeTab == DesktopRightTab.lyrics,
                    tokens: tokens,
                    onTap: () {
                      widget.onSelectTab(DesktopRightTab.lyrics);
                      widget.onToggleCollapse?.call();
                    },
                  ),
                  const SizedBox(height: 4),
                  _MiniRailTabButton(
                    icon: ActionIcons.queue,
                    tooltip: strings.desktopQueueTitle,
                    active: widget.activeTab == DesktopRightTab.queue,
                    tokens: tokens,
                    onTap: () {
                      widget.onSelectTab(DesktopRightTab.queue);
                      widget.onToggleCollapse?.call();
                    },
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: strings.desktopCloseLabel,
                    color: tokens.subtextColor,
                    onPressed: widget.onClose,
                    icon: const Icon(Icons.close_rounded, size: 18),
                    constraints: const BoxConstraints.tightFor(
                      width: 32,
                      height: 32,
                    ),
                    padding: EdgeInsets.zero,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Material(
      color: Colors.transparent,
      child: wrapAtmosphere(
        SizedBox(
          width: widget.width,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 7, 6, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          for (final tab in DesktopRightTab.values)
                            Expanded(
                              child: Semantics(
                                selected: widget.activeTab == tab,
                                child: InkWell(
                                  onTap: () => widget.onSelectTab(tab),
                                  borderRadius: BorderRadius.circular(
                                    tokens.radiusSm,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 10,
                                        ),
                                        child: Text(
                                          switch (tab) {
                                            DesktopRightTab.nowPlaying =>
                                              strings.desktopTabNowPlaying,
                                            DesktopRightTab.lyrics =>
                                              strings.desktopTabLyricsShort,
                                            DesktopRightTab.queue =>
                                              widget.width >= 360 &&
                                                      queue.isNotEmpty
                                                  ? '${strings.desktopTabQueueShort} (${queue.length})'
                                                  : strings
                                                        .desktopTabQueueShort,
                                          },
                                          style: tokens.bodyStyle(
                                            fontSize: 13,
                                            fontWeight: widget.activeTab == tab
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                            color: widget.activeTab == tab
                                                ? tokens.textColor
                                                : tokens.subtextColor,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      AnimatedContainer(
                                        duration:
                                            LirveloMotionSpec.of(context)
                                                .spatialMotionEnabled
                                            ? LirveloMotionSpec.of(context)
                                                  .durationControl
                                            : Duration.zero,
                                        curve: LirveloMotionSpec.curveEnter,
                                        width: widget.activeTab == tab ? 30 : 0,
                                        height: 2,
                                        color: tokens.accentColor,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 4),
                    if (widget.onToggleCollapse != null)
                      IconButton(
                        tooltip: strings.desktopCollapsePanel,
                        color: tokens.subtextColor,
                        onPressed: widget.onToggleCollapse,
                        icon: const Icon(Icons.chevron_right_rounded, size: 18),
                        constraints: const BoxConstraints.tightFor(
                          width: 28,
                          height: 28,
                        ),
                        padding: EdgeInsets.zero,
                      ),
                    IconButton(
                      tooltip: strings.desktopCloseLabel,
                      color: tokens.subtextColor,
                      onPressed: widget.onClose,
                      icon: const Icon(Icons.close_rounded, size: 17),
                      constraints: const BoxConstraints.tightFor(
                        width: 28,
                        height: 28,
                      ),
                      padding: EdgeInsets.zero,
                    ),
                  ],
                ),
              ),
              Divider(
                height: 1,
                color: tokens.borderColor.withValues(alpha: 0.6),
              ),

              if (widget.activeTab == DesktopRightTab.nowPlaying)
                Expanded(
                  child: DesktopEntrance(
                    child: _NowPlayingSidebarContent(
                      width: widget.width,
                      current: current,
                      isPlaying: isPlaying,
                      queue: queue,
                      currentIndex: currentIndex,
                      tokens: tokens,
                      strings: strings,
                      onOpenFullNowPlaying: () => ref
                          .read(widgetOpenNowPlayingProvider.notifier)
                          .requestOpen(),
                      onSelectTab: widget.onSelectTab,
                      onJumpToIndex: ctrl.jumpToIndex,
                      showLyrics: _inlineLyrics,
                      onPreviewChanged: (value) =>
                          setState(() => _inlineLyrics = value),
                    ),
                  ),
                )
              else if (widget.activeTab == DesktopRightTab.lyrics)
                const Expanded(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 12),
                    child: DesktopEntrance(child: SyncedLyricsView()),
                  ),
                )
              else ...[
                if (current != null || queue.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 8, 8),
                    child: Row(
                      children: [
                        if (current != null) ...[
                          DesktopArtwork(
                            key: ValueKey((
                              current.id,
                              current.coverPath,
                              current.fileModified,
                            )),
                            coverPath: current.coverPath,
                            cacheRevision: current.fileModified.toInt(),
                            size: 38,
                            radius: tokens.radiusSm,
                            seed:
                                current.album ??
                                current.artist ??
                                current.title,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  current.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: tokens.bodyStyle(
                                    color: tokens.textColor,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  current.artist ?? strings.unknownArtist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: tokens.bodyStyle(
                                    color: tokens.subtextColor,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ] else
                          const Spacer(),
                        if (queue.isNotEmpty) ...[
                          IconButton(
                            tooltip: strings.desktopSaveQueueAsPlaylist,
                            color: tokens.subtextColor,
                            icon: const Icon(
                              ActionIcons.addToPlaylist,
                              size: 18,
                            ),
                            constraints: const BoxConstraints.tightFor(
                              width: 28,
                              height: 28,
                            ),
                            padding: EdgeInsets.zero,
                            onPressed: () =>
                                showAddToPlaylistSheet(context, tracks: queue),
                          ),
                          if (queue.length > 1)
                            IconButton(
                              tooltip: strings.desktopClearQueue,
                              color: tokens.subtextColor,
                              icon: const Icon(
                                Icons.cleaning_services_outlined,
                                size: 16,
                              ),
                              constraints: const BoxConstraints.tightFor(
                                width: 28,
                                height: 28,
                              ),
                              padding: EdgeInsets.zero,
                              onPressed: () =>
                                  unawaited(ctrl.clearQueueKeepingCurrent()),
                            ),
                        ],
                      ],
                    ),
                  ),
                  Divider(
                    height: 1,
                    color: tokens.borderColor.withValues(alpha: 0.6),
                  ),
                ],
                if (queue.isEmpty)
                  Expanded(
                    child: Center(
                      child: Text(
                        strings.desktopQueueEmpty,
                        style: tokens.bodyStyle(
                          color: tokens.subtextColor,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  )
                else
                  Expanded(
                    child: DesktopEntrance(
                      child: ReorderableListView.builder(
                        primary: false,
                        buildDefaultDragHandles: false,
                        padding: const EdgeInsets.symmetric(
                          vertical: 6,
                          horizontal: 6,
                        ),
                        itemCount: queue.length,
                        onReorderItem: ctrl.reorderQueue,
                        itemBuilder: (context, i) {
                          final t = queue[i];
                          final isCurrent = i == currentIndex;

                          return DesktopHover(
                            key: ValueKey('$i-${t.id}'),
                            builder: (context, isHovered) => Material(
                              color: isCurrent
                                  ? tokens.accentColor.withValues(alpha: 0.12)
                                  : isHovered
                                  ? tokens.elevatedSurfaceColor
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(
                                tokens.radiusSm,
                              ),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(
                                  tokens.radiusSm,
                                ),
                                onTap: () => ctrl.jumpToIndex(i),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 5,
                                  ),
                                  child: Row(
                                    children: [
                                      DesktopArtwork(
                                        key: ValueKey((
                                          t.id,
                                          t.coverPath,
                                          t.fileModified,
                                        )),
                                        coverPath: t.coverPath,
                                        cacheRevision: t.fileModified.toInt(),
                                        size: 34,
                                        radius: tokens.radiusSm,
                                        seed: t.album ?? t.artist ?? t.title,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                              t.title,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: tokens.bodyStyle(
                                                color: isCurrent
                                                    ? tokens.accentColor
                                                    : tokens.textColor,
                                                fontSize: 12.5,
                                                fontWeight: isCurrent
                                                    ? FontWeight.w600
                                                    : FontWeight.w500,
                                              ),
                                            ),
                                            Text(
                                              t.artist ?? strings.unknownArtist,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: tokens.bodyStyle(
                                                color: tokens.subtextColor,
                                                fontSize: 11,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      if (isHovered) ...[
                                        IconButton(
                                          tooltip:
                                              strings.desktopRemoveFromQueue,
                                          icon: Icon(
                                            Icons.close_rounded,
                                            color: tokens.subtextColor,
                                            size: 16,
                                          ),
                                          constraints:
                                              const BoxConstraints.tightFor(
                                                width: 26,
                                                height: 26,
                                              ),
                                          padding: EdgeInsets.zero,
                                          onPressed: () =>
                                              ctrl.removeFromQueue(i),
                                        ),
                                        ReorderableDragStartListener(
                                          index: i,
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 2,
                                            ),
                                            child: Icon(
                                              Icons.drag_indicator_rounded,
                                              color: tokens.subtextColor,
                                              size: 16,
                                            ),
                                          ),
                                        ),
                                      ] else if (isCurrent)
                                        Icon(
                                          ActionIcons.waveform,
                                          size: 16,
                                          color: tokens.accentColor,
                                        )
                                      else
                                        Text(
                                          formatDesktopDuration(
                                            t.durationMs ?? 0,
                                          ),
                                          style: tokens.bodyStyle(
                                            color: tokens.subtextColor,
                                            fontSize: 11,
                                            fontFeatures: kTabularFigures,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniRailTabButton extends StatelessWidget {
  const _MiniRailTabButton({
    required this.icon,
    required this.tooltip,
    required this.active,
    required this.tokens,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final bool active;
  final LirveloThemeTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 38,
          height: 36,
          decoration: BoxDecoration(
            color: active
                ? tokens.accentColor.withValues(alpha: 0.16)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            icon,
            size: 19,
            color: active ? tokens.accentColor : tokens.subtextColor,
          ),
        ),
      ),
    );
  }
}

class _NowPlayingSidebarContent extends StatelessWidget {
  const _NowPlayingSidebarContent({
    required this.width,
    required this.current,
    required this.isPlaying,
    required this.queue,
    required this.currentIndex,
    required this.tokens,
    required this.strings,
    required this.onOpenFullNowPlaying,
    required this.onSelectTab,
    required this.onJumpToIndex,
    required this.showLyrics,
    required this.onPreviewChanged,
  });

  final double width;
  final rust_lib.Track? current;
  final bool isPlaying;
  final List<rust_lib.Track> queue;
  final int? currentIndex;
  final LirveloThemeTokens tokens;
  final AppStrings strings;
  final VoidCallback onOpenFullNowPlaying;
  final ValueChanged<DesktopRightTab> onSelectTab;
  final ValueChanged<int> onJumpToIndex;
  final bool showLyrics;
  final ValueChanged<bool> onPreviewChanged;

  @override
  Widget build(BuildContext context) {
    final track = current;
    if (track == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 72,
                height: 72,
                child: DesktopVinylEmblem(),
              ),
              const SizedBox(height: 12),
              Text(
                strings.desktopNothingPlaying,
                textAlign: TextAlign.center,
                style: tokens.bodyStyle(
                  color: tokens.subtextColor,
                  fontSize: 14,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxHeight < 520;
        final artSize = math.min(
          (width - 32).clamp(150.0, 290.0),
          constraints.maxHeight * (compact ? .32 : .42),
        );

        final showVinyl = artSize >= 180;
        final coverSize = showVinyl ? artSize * 0.86 : artSize;
        final formatLabel = [
          if (track.format != null && track.format!.isNotEmpty)
            track.format!.toUpperCase(),
          if (track.bitrate != null && track.bitrate! > 0)
            '${track.bitrate} kbps',
        ].join(' · ');

        final startIdx = (currentIndex ?? -1) + 1;
        final upNext = startIdx < queue.length
            ? queue.sublist(startIdx, (startIdx + 2).clamp(0, queue.length))
            : const <rust_lib.Track>[];

        final sidebarCover = Container(
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            boxShadow: [
              BoxShadow(
                color: tokens.accentColor.withValues(alpha: 0.16),
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: DesktopEntrance(
            key: ValueKey((track.id, track.coverPath)),
            offset: 18,
            child: DesktopArtwork(
              key: ValueKey((track.id, track.coverPath, track.fileModified)),
              coverPath: track.coverPath,
              cacheRevision: track.fileModified.toInt(),
              size: coverSize,
              radius: 12,
              seed: track.album ?? track.artist ?? track.title,
            ),
          ),
        );

        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: GestureDetector(
                  onTap: onOpenFullNowPlaying,
                  child: showVinyl
                      ? VinylRecordSleeve(
                          width: artSize,
                          coverSize: coverSize,
                          isPlaying: isPlaying,
                          labelColor: tokens.accentColor,
                          cover: sidebarCover,
                        )
                      : sidebarCover,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                track.title,
                maxLines: compact ? 1 : 2,
                overflow: TextOverflow.ellipsis,
                style: tokens.displayStyle(
                  color: tokens.textColor,
                  fontSize: compact ? 17 : 21,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 3),
              DesktopMetaLink(
                text: track.artist ?? strings.unknownArtist,
                style: tokens.bodyStyle(
                  color: tokens.subtextColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
                onTap: track.artist != null && track.artist!.trim().isNotEmpty
                    ? () =>
                          ProviderScope.containerOf(context)
                              .read(desktopLibraryJumpProvider.notifier)
                              .jumpToArtist(track.artist!)
                    : null,
              ),
              if (track.album != null && track.album!.isNotEmpty) ...[
                const SizedBox(height: 2),
                DesktopMetaLink(
                  text: track.album!,
                  style: tokens.bodyStyle(
                    color: tokens.subtextColor.withValues(alpha: 0.8),
                    fontSize: 12,
                  ),
                  onTap: () =>
                      ProviderScope.containerOf(context)
                          .read(desktopLibraryJumpProvider.notifier)
                          .jumpToAlbum(track.album!),
                ),
              ],
              if (!compact &&
                  tokens.showFormatBadges &&
                  formatLabel.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  formatLabel,
                  style: tokens.bodyStyle(
                    color: tokens.subtextColor,
                    fontSize: 12,
                    fontFeatures: kTabularFigures,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: DesktopPillTabs<bool>(
                        key: const Key('desktop_now_preview_tabs'),
                        compact: true,
                        items: [
                          (false, strings.desktopUpNextPreview),
                          (true, strings.desktopTabLyricsShort),
                        ],
                        selected: showLyrics,
                        onSelected: onPreviewChanged,
                      ),
                    ),
                  ),
                  if (!showLyrics && upNext.isNotEmpty)
                    IconButton(
                      tooltip: strings.desktopSeeAllQueue,
                      onPressed: () => onSelectTab(DesktopRightTab.queue),
                      icon: Icon(
                        ActionIcons.queue,
                        color: tokens.subtextColor,
                        size: 18,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Expanded(
                child: showLyrics
                    ? const SyncedLyricsView(key: Key('desktop_inline_lyrics'))
                    : upNext.isEmpty
                    ? Align(
                        alignment: Alignment.topLeft,
                        child: TextButton(
                          onPressed: () => onSelectTab(DesktopRightTab.queue),
                          child: Text(strings.desktopSeeAllQueue),
                        ),
                      )
                    : ListView(
                        primary: false,
                        padding: EdgeInsets.zero,
                        children: [
                          for (var i = 0; i < upNext.length; i++)
                            InkWell(
                              onTap: () => onJumpToIndex(startIdx + i),
                              borderRadius: BorderRadius.circular(7),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 5,
                                ),
                                child: Row(
                                  children: [
                                    DesktopArtwork(
                                      key: ValueKey((
                                        upNext[i].id,
                                        upNext[i].coverPath,
                                        upNext[i].fileModified,
                                      )),
                                      coverPath: upNext[i].coverPath,
                                      cacheRevision: upNext[i].fileModified
                                          .toInt(),
                                      size: 32,
                                      radius: 6,
                                      seed:
                                          upNext[i].album ??
                                          upNext[i].artist ??
                                          upNext[i].title,
                                    ),
                                    const SizedBox(width: 9),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            upNext[i].title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: tokens.bodyStyle(
                                              color: tokens.textColor,
                                              fontSize: 12,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                          Text(
                                            upNext[i].artist ??
                                                strings.unknownArtist,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: tokens.bodyStyle(
                                              color: tokens.subtextColor,
                                              fontSize: 11,
                                            ),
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
              ),
            ],
          ),
        );
      },
    );
  }
}

class DesktopFlightScope extends InheritedWidget {
  const DesktopFlightScope({
    super.key,
    required this.flying,
    required super.child,
  });
  final bool flying;
  static bool active(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<DesktopFlightScope>()
          ?.flying ??
      false;
  @override
  bool updateShouldNotify(DesktopFlightScope oldWidget) =>
      flying != oldWidget.flying;
}

class DesktopCoverFlight extends ConsumerWidget {
  const DesktopCoverFlight({
    super.key,
    required this.progress,
    required this.mini,
    required this.full,
  });
  final double progress;
  final Rect? Function() mini, full;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(
      playbackControllerProvider.select((v) => v.value?.currentTrack),
    );
    if (track == null) return const SizedBox.shrink();
    return Flow(
      delegate: ArtworkFlow(
        repaint: null,
        mini: mini,
        full: full,
        progress: progress,
        spatial: true,
      ),
      children: [
        DesktopArtwork(
          key: ValueKey((track.id, track.coverPath, track.fileModified)),
          coverPath: track.coverPath,
          cacheRevision: track.fileModified.toInt(),
          seed: track.album ?? track.artist ?? track.title,
          size: 320,
          radius: 16,
        ),
      ],
    );
  }
}

class DesktopNowPlayingOverlay extends ConsumerStatefulWidget {
  const DesktopNowPlayingOverlay({
    super.key,
    required this.onClose,
    required this.artworkKey,
  });

  final GlobalKey artworkKey;
  final VoidCallback onClose;

  @override
  ConsumerState<DesktopNowPlayingOverlay> createState() =>
      _DesktopNowPlayingOverlayState();
}

class _DesktopNowPlayingOverlayState
    extends ConsumerState<DesktopNowPlayingOverlay> {
  final _lyricsVisible = <NowPlayingStyle, bool>{};
  NowPlayingCoverKey? _lastCoverKey;
  int _paletteGen = 0;
  NowPlayingMeshPalette? _palette;
  final FocusNode _overlayFocusNode = FocusNode(
    debugLabel: 'desktop_now_playing_overlay',
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ModalRoute.of(context)?.isCurrent != false) {
        _overlayFocusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _overlayFocusNode.dispose();
    super.dispose();
  }

  bool _shouldIgnoreShortcut() {
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return true;
    final primary = FocusManager.instance.primaryFocus;
    final focusCtx = primary?.context;
    if (focusCtx == null) return false;
    if (focusCtx.widget is EditableText || focusCtx.widget is Slider) {
      return true;
    }
    return focusCtx.findAncestorWidgetOfExactType<EditableText>() != null ||
        focusCtx.findAncestorWidgetOfExactType<Slider>() != null;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (_shouldIgnoreShortcut()) return KeyEventResult.ignored;
    final kb = HardwareKeyboard.instance;
    if (kb.isControlPressed ||
        kb.isMetaPressed ||
        kb.isAltPressed ||
        kb.isShiftPressed) {
      return KeyEventResult.ignored;
    }

    final ctrl = ref.read(playbackControllerProvider.notifier);
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.arrowLeft) {
      if (event is KeyRepeatEvent) return KeyEventResult.handled;
      unawaited(ctrl.previous());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (event is KeyRepeatEvent) return KeyEventResult.handled;
      unawaited(ctrl.next());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      final vol = ref.read(playbackControllerProvider).value?.volume ?? 1.0;
      final next = (((vol + 0.05) * 100).round() / 100.0).clamp(0.0, 1.0);
      unawaited(ctrl.setVolume(next));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      final vol = ref.read(playbackControllerProvider).value?.volume ?? 1.0;
      final next = (((vol - 0.05) * 100).round() / 100.0).clamp(0.0, 1.0);
      unawaited(ctrl.setVolume(next));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM) {
      if (event is KeyRepeatEvent) return KeyEventResult.handled;
      unawaited(ctrl.toggleMute());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.space) {
      if (event is KeyRepeatEvent) return KeyEventResult.handled;
      // Activate the focused control here before the shell's Space shortcut.
      final focused = FocusManager.instance.primaryFocus?.context;
      if (focused != null && !_overlayFocusNode.hasPrimaryFocus &&
          Actions.maybeFind<ActivateIntent>(focused) != null) {
        Actions.invoke(focused, const ActivateIntent());
      } else {
        unawaited(ctrl.togglePlayPause());
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (event is KeyRepeatEvent) return KeyEventResult.handled;
      widget.onClose();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _syncPalette(rust_lib.Track? track, bool needsPalette) {
    final coverPath = track?.coverPath?.trim();
    final NowPlayingCoverKey? key =
        needsPalette && coverPath != null && coverPath.isNotEmpty
        ? (coverPath, track?.fileModified)
        : null;
    if (key == _lastCoverKey) return;
    _lastCoverKey = key;
    final gen = ++_paletteGen;
    if (key == null) {
      _palette = null;
      return;
    }
    final cached = NowPlayingPaletteService.peekCached(key);
    if (cached != null) {
      _palette = cached;
      return;
    }
    _palette = null;
    NowPlayingPaletteService.extract(key).then((extracted) {
      if (mounted && gen == _paletteGen && key == _lastCoverKey) {
        setState(() => _palette = extracted);
      }
    });
  }

  Future<void> _toggleFavorite(rust_lib.Track track) async {
    final refresh = ref.read(libraryRefreshProvider.notifier);
    try {
      final dbPath = await AppPaths.databasePath();
      await rust_lib.toggleFavorite(dbPath: dbPath, trackId: track.id);
      refresh.playlistsChanged();
    } catch (_) {}
  }

  Widget _buildUtilityBar({
    required BuildContext context,
    required LirveloThemeTokens tokens,
    required AppStrings strings,
    required rust_lib.Track? track,
    required bool isFavorite,
    required double speed,
    required NowPlayingStyle activeStyle,
    required SleepTimerState sleepState,
    Color? iconColorOverride,
    Color? favoriteColorOverride,
    bool showBrand = true,
    Widget? extraAction,
  }) {
    final speedLabel = speed == speed.roundToDouble()
        ? '${speed.toStringAsFixed(1)}x'
        : '${speed.toStringAsFixed(2)}x';
    final sleepRemain = sleepState.remainingSeconds ?? 0;
    final sleepBadgeText = sleepState.isEndOfTrack
        ? '♪'
        : '${sleepRemain ~/ 60}:${(sleepRemain % 60).toString().padLeft(2, '0')}';
    final utilColor = iconColorOverride ?? tokens.subtextColor;

    return Row(
      children: [
        if (showBrand)
          DesktopBrand(
            compact: MediaQuery.sizeOf(context).width < 900,
            colors: tokens,
          ),
        if (showBrand) const SizedBox(width: 8),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (track != null) ...[
                    if (activeStyle != NowPlayingStyle.minimalFocus)
                      PlaybackMotion(
                        favorite: isFavorite,
                        child: IconButton(
                          key: const Key('desktop_np_favorite_btn'),
                          tooltip: isFavorite
                              ? strings.desktopFavoriteRemove
                              : strings.desktopFavoriteAdd,
                          onPressed: () => _toggleFavorite(track),
                          icon: Icon(
                            isFavorite
                                ? ActionIcons.favoriteOn
                                : ActionIcons.favoriteOff,
                            color: isFavorite
                                ? (favoriteColorOverride ??
                                      tokens.secondaryAccentColor)
                                : utilColor,
                          ),
                        ),
                      ),
                    IconButton(
                      key: const Key('desktop_np_add_playlist_btn'),
                      tooltip: strings.addToPlaylist,
                      onPressed: () =>
                          showAddToPlaylistSheet(context, tracks: [track]),
                      icon: Icon(ActionIcons.addToPlaylist, color: utilColor),
                    ),
                    IconButton(
                      key: const Key('desktop_np_edit_metadata_btn'),
                      tooltip: strings.editMetadataTitle,
                      onPressed: () => showMotionDialog<void>(
                        context: context,
                        builder: (_) => MetadataEditorDialog(
                          track: track,
                          onTrackUpdated: (_) =>
                              ref.read(libraryProvider.notifier).scan(),
                        ),
                      ),
                      icon: Icon(Icons.edit_note_rounded, color: utilColor),
                    ),
                    IconButton(
                      key: const Key('desktop_np_track_info_btn'),
                      tooltip: strings.menuTrackInfo,
                      onPressed: () => showTrackInfoDialog(
                        context,
                        track: track,
                        strings: strings,
                        tokens: tokens,
                      ),
                      icon: Icon(ActionIcons.info, color: utilColor),
                    ),
                  ],
                  PopupMenuButton<double>(
                    key: const Key('desktop_np_speed_btn'),
                    tooltip: strings.defaultPlaybackSpeedTitle,
                    onSelected: (v) => unawaited(
                      ref
                          .read(appSettingsProvider.notifier)
                          .setPlaybackSpeed(v),
                    ),
                    itemBuilder: (_) => [
                      for (final s in const [0.75, 1.0, 1.25, 1.5, 1.75, 2.0])
                        CheckedPopupMenuItem<double>(
                          key: Key('desktop_np_speed_${(s * 100).round()}'),
                          value: s,
                          checked: (speed - s).abs() < 0.01,
                          child: Text(
                            s == s.roundToDouble()
                                ? '${s.toStringAsFixed(1)}x'
                                : '${s.toStringAsFixed(2)}x',
                          ),
                        ),
                    ],
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: activeStyle == NowPlayingStyle.minimalFocus
                            ? tokens.surfaceColor
                            : (speed - 1.0).abs() > 0.01
                            ? tokens.accentColor.withValues(alpha: 0.16)
                            : tokens.surfaceColor.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(tokens.radiusPill),
                        border: Border.all(
                          color: (speed - 1.0).abs() > 0.01
                              ? tokens.accentColor
                              : tokens.borderColor,
                        ),
                      ),
                      child: Text(
                        speedLabel,
                        style: tokens.bodyStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          fontFeatures: kTabularFigures,
                          color: (speed - 1.0).abs() > 0.01
                              ? tokens.accentColor
                              : (iconColorOverride ?? tokens.textColor),
                        ),
                      ),
                    ),
                  ),
                  Builder(
                    builder: (btnCtx) => Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          key: const Key('desktop_np_sleep_btn'),
                          tooltip: strings.sleepTimerTitle,
                          onPressed: () => _showDesktopSleepMenu(
                            btnCtx,
                            ref,
                            strings,
                            tokens,
                          ),
                          icon: Icon(
                            ActionIcons.sleepTimer,
                            color: sleepState.isActive
                                ? tokens.accentColor
                                : utilColor,
                          ),
                        ),
                        if (sleepState.isActive)
                          Container(
                            key: const Key('desktop_sleep_timer_countdown'),
                            margin: const EdgeInsets.only(right: 4),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.accentColor,
                              borderRadius: BorderRadius.circular(
                                tokens.radiusPill,
                              ),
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
                      ],
                    ),
                  ),
                  IconButton(
                    key: const Key('desktop_np_eq_btn'),
                    tooltip: strings.equalizerTitle,
                    onPressed: () => showEqualizerSheet(context),
                    icon: Icon(ActionIcons.equalizer, color: utilColor),
                  ),
                  ?extraAction,
                  if (track != null)
                    IconButton(
                      tooltip: strings.desktopSearchLyricsAction,
                      onPressed: () =>
                          showLyricsSearchSheet(context, track: track),
                      icon: Icon(ActionIcons.lyrics, color: utilColor),
                    ),
                  if (activeStyle == NowPlayingStyle.minimalFocus)
                    IconButton(
                      key: const Key('desktop_np_queue_btn'),
                      tooltip: strings.menuQueue,
                      onPressed: () =>
                          showNowPlayingQueueSheet(context, strings),
                      icon: Icon(ActionIcons.queue, color: utilColor),
                    ),
                  NowPlayingStyleButton(
                    strings: strings,
                    tokens: tokens,
                    desktop: true,
                  ),
                  IconButton(
                    tooltip: strings.desktopCloseLabel,
                    onPressed: widget.onClose,
                    icon: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 28,
                      color: iconColorOverride ?? tokens.textColor,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    final strings = ref.watch(stringsProvider);
    final state = ref.watch(_transport);
    final ctrl = ref.read(playbackControllerProvider.notifier);
    final effect = ref.watch(
      appSettingsProvider.select((s) => s.nowPlayingBgEffect),
    );
    final speed = ref.watch(appSettingsProvider.select((s) => s.playbackSpeed));
    final style = ref.watch(
      appSettingsProvider.select((s) => s.nowPlayingStyle),
    );
    final sleepState = ref.watch(sleepTimerControllerProvider);
    final showGlow =
        tokens.dynamicCoverTheme &&
        tokens.useDynamicCoverGlow &&
        effect != NowPlayingBgEffect.off;
    final track = state.currentTrack;
    final needsPalette =
        showGlow ||
        style == NowPlayingStyle.ambientMesh ||
        style == NowPlayingStyle.fullBleed;
    _syncPalette(track, tokens.dynamicCoverTheme && needsPalette);
    final isFavorite =
        track != null &&
        (ref.watch(desktopFavoriteProvider(track.id)).value ?? false);

    final glowColor = _palette?.dominantGlow;
    final hasFileGlow = glowColor != null && glowColor != Colors.transparent;
    final showLyrics =
        _lyricsVisible[style] ??
        (style != NowPlayingStyle.fullBleed &&
            style != NowPlayingStyle.minimalFocus);
    Widget lyricsButton(LirveloThemeTokens palette) => IconButton(
      key: const Key('desktop_np_toggle_lyrics_btn'),
      tooltip: strings.lyricsTab,
      style: IconButton.styleFrom(shape: const CircleBorder()),
      isSelected: showLyrics,
      icon: Icon(ActionIcons.lyricsOff, color: palette.subtextColor),
      selectedIcon: Icon(ActionIcons.lyricsOn, color: palette.accentColor),
      onPressed: () => setState(() => _lyricsVisible[style] = !showLyrics),
    );

    Widget buildUtilityBarForStyle(LirveloThemeTokens effectiveTokens) =>
        _buildUtilityBar(
          context: context,
          tokens: effectiveTokens,
          strings: strings,
          track: track,
          isFavorite: isFavorite,
          speed: speed,
          activeStyle: style,
          sleepState: sleepState,
          iconColorOverride: style == NowPlayingStyle.classic
              ? null
              : effectiveTokens.subtextColor,
          favoriteColorOverride: style == NowPlayingStyle.classic
              ? null
              : effectiveTokens.accentColor,
          extraAction: track == null ? null : lyricsButton(effectiveTokens),
        );

    Widget wrapOverlayFocus(Widget child) => Focus(
      focusNode: _overlayFocusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: child,
    );

    if (style == NowPlayingStyle.fullBleed) {
      return wrapOverlayFocus(
        DesktopFullBleedNowPlaying(
          showLyrics: showLyrics,
          tokens: tokens,
          strings: strings,
          track: track,
          isPlaying: state.isPlaying,
          isShuffleEnabled: state.isShuffleEnabled,
          repeatMode: state.repeatMode,
          palette: _palette,
          ctrl: ctrl,
          artworkKey: widget.artworkKey,
          onClose: widget.onClose,
          buildUtilityBar: buildUtilityBarForStyle,
        ),
      );
    }

    if (style == NowPlayingStyle.minimalFocus) {
      return wrapOverlayFocus(
        DesktopMinimalFocusNowPlaying(
          showLyrics: showLyrics,
          buildUtilityBar: buildUtilityBarForStyle,
          tokens: tokens,
          strings: strings,
          track: track,
          isFavorite: isFavorite,
          isPlaying: state.isPlaying,
          isShuffleEnabled: state.isShuffleEnabled,
          repeatMode: state.repeatMode,
          ctrl: ctrl,
          artworkKey: widget.artworkKey,
          onClose: widget.onClose,
          onToggleFavorite: () {
            if (track != null) unawaited(_toggleFavorite(track));
          },
        ),
      );
    }

    if (style == NowPlayingStyle.lyricsFirst) {
      final hasTrackSleeve =
          track != null && (track.coverPath?.isEmpty ?? true);
      final lyricsGlow = hasTrackSleeve
          ? DesktopSleeve.spotColor(track.album ?? track.artist ?? track.title)
          : (hasFileGlow ? glowColor : tokens.accentColor);
      return wrapOverlayFocus(
        DesktopLyricsFirstNowPlaying(
          showLyrics: showLyrics,
          tokens: tokens,
          strings: strings,
          track: track,
          isPlaying: state.isPlaying,
          isShuffleEnabled: state.isShuffleEnabled,
          repeatMode: state.repeatMode,
          showGlow: showGlow,
          richGlow: effect == NowPlayingBgEffect.rich,
          glowColor: lyricsGlow,
          hasGlow: hasTrackSleeve || hasFileGlow,
          ctrl: ctrl,
          artworkKey: widget.artworkKey,
          onClose: widget.onClose,
          buildUtilityBar: buildUtilityBarForStyle,
        ),
      );
    }

    if (style == NowPlayingStyle.ambientMesh) {
      return wrapOverlayFocus(
        DesktopAmbientMeshNowPlaying(
          showLyrics: showLyrics,
          tokens: tokens,
          strings: strings,
          track: track,
          isPlaying: state.isPlaying,
          isShuffleEnabled: state.isShuffleEnabled,
          repeatMode: state.repeatMode,
          isForeground: ref.watch(appForegroundProvider),
          palette: _palette,
          ctrl: ctrl,
          artworkKey: widget.artworkKey,
          onClose: widget.onClose,
          buildUtilityBar: buildUtilityBarForStyle,
        ),
      );
    }

    return wrapOverlayFocus(
      Material(
        color: tokens.backgroundColor,
        child: Stack(
          children: [
            if (showGlow && track != null && (track.coverPath?.isEmpty ?? true))
              Positioned.fill(
                child: AlbumAmbientBackground(
                  rich: effect == NowPlayingBgEffect.rich,
                  color: DesktopSleeve.spotColor(
                    track.album ?? track.artist ?? track.title,
                  ),
                  hasGlow: true,
                ),
              ),
            if (showGlow && track?.coverPath?.isNotEmpty == true)
              Positioned.fill(
                child: AlbumAmbientBackground(
                  rich: effect == NowPlayingBgEffect.rich,
                  color: hasFileGlow ? glowColor : tokens.accentColor,
                  hasGlow: hasFileGlow,
                ),
              ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(28, 18, 28, 24),
                child: Column(
                  children: [
                    buildUtilityBarForStyle(tokens),
                    const SizedBox(height: 16),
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
                                    strings.desktopNothingPlaying,
                                    style: tokens.bodyStyle(
                                      color: tokens.subtextColor,
                                      fontSize: 15,
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : LayoutBuilder(
                              builder: (context, constraints) {
                                final wide = constraints.maxWidth >= 720;
                                final compact = constraints.maxHeight < 520;
                                final artSize =
                                    (constraints.maxHeight *
                                            (compact ? .42 : .56))
                                        .clamp(180.0, 380.0);

                                final showVinyl = artSize >= 180;
                                final coverSize = showVinyl
                                    ? artSize * 0.86
                                    : artSize;
                                // This is the permanent flight destination. Never hide it behind the
                                // transient Flow copy, even when the layout or track changes mid-flight.
                                final coverWidget = Container(
                                  key: widget.artworkKey,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(16),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Colors.black.withValues(
                                          alpha: 0.45,
                                        ),
                                        blurRadius: 36,
                                        offset: const Offset(0, 14),
                                      ),
                                    ],
                                  ),
                                  child: RepaintBoundary(
                                    key: const Key('desktop_classic_cover'),
                                    child: Stack(
                                      alignment: Alignment.center,
                                      children: [
                                        if (track.coverPath?.isNotEmpty ??
                                            false)
                                          DesktopSleeve(
                                            name:
                                                track.album ??
                                                track.artist ??
                                                track.title,
                                            size: coverSize,
                                            radius: 16,
                                          ),
                                        DesktopArtwork(
                                          key: ValueKey((
                                            track.id,
                                            track.coverPath,
                                            track.fileModified,
                                          )),
                                          coverPath: track.coverPath,
                                          cacheRevision: track.fileModified
                                              .toInt(),
                                          size: coverSize,
                                          radius: 16,
                                          seed:
                                              track.album ??
                                              track.artist ??
                                              track.title,
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                                final leftStage = Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    showVinyl
                                        ? VinylRecordSleeve(
                                            width: artSize,
                                            coverSize: coverSize,
                                            isPlaying: state.isPlaying,
                                            labelColor: tokens.accentColor,

                                            cover: coverWidget,
                                          )
                                        : coverWidget,
                                    SizedBox(height: compact ? 10 : 20),
                                    ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 460,
                                      ),
                                      child: Column(
                                        children: [
                                          Text(
                                            track.title,
                                            maxLines: compact ? 1 : 2,
                                            overflow: TextOverflow.ellipsis,
                                            textAlign: TextAlign.center,
                                            style: tokens.displayStyle(
                                              color: tokens.textColor,
                                              fontSize: compact ? 21 : 28,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          Wrap(
                                            alignment: WrapAlignment.center,
                                            crossAxisAlignment:
                                                WrapCrossAlignment.center,
                                            spacing: 6,
                                            children: [
                                              DesktopMetaLink(
                                                text:
                                                    track.artist ??
                                                    strings.unknownArtist,
                                                style: tokens.bodyStyle(
                                                  color: tokens.subtextColor,
                                                  fontSize: 14,
                                                ),
                                                onTap:
                                                    track.artist != null &&
                                                        track.artist!
                                                            .trim()
                                                            .isNotEmpty
                                                    ? () {
                                                        ref
                                                            .read(
                                                              desktopLibraryJumpProvider
                                                                  .notifier,
                                                            )
                                                            .jumpToArtist(
                                                              track.artist!,
                                                            );
                                                        widget.onClose();
                                                      }
                                                    : null,
                                              ),
                                              if (track.album != null &&
                                                  track.album!.isNotEmpty) ...[
                                                Text(
                                                  '·',
                                                  style: tokens.bodyStyle(
                                                    color: tokens.subtextColor,
                                                    fontSize: 14,
                                                  ),
                                                ),
                                                DesktopMetaLink(
                                                  text: track.album!,
                                                  style: tokens.bodyStyle(
                                                    color: tokens.subtextColor,
                                                    fontSize: 14,
                                                  ),
                                                  onTap: () {
                                                    ref
                                                        .read(
                                                          desktopLibraryJumpProvider
                                                              .notifier,
                                                        )
                                                        .jumpToAlbum(
                                                          track.album!,
                                                        );
                                                    widget.onClose();
                                                  },
                                                ),
                                              ],
                                            ],
                                          ),
                                          const SizedBox(height: 16),
                                          const _PlaybackTimeline(),
                                          const SizedBox(height: 12),
                                          Row(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            children: [
                                              _TransportIcon(
                                                tooltip: strings
                                                    .desktopShuffleAction,
                                                icon: ActionIcons.shuffle,
                                                active: state.isShuffleEnabled,
                                                onPressed: ctrl.toggleShuffle,
                                                tokens: tokens,
                                              ),
                                              const SizedBox(width: 8),
                                              _TransportIcon(
                                                tooltip: strings
                                                    .desktopPreviousAction,
                                                icon: ActionIcons.previous,
                                                onPressed: ctrl.previous,
                                                tokens: tokens,
                                              ),
                                              const SizedBox(width: 12),
                                              PlaybackMotion(
                                                child: FilledButton(
                                                  onPressed:
                                                      ctrl.togglePlayPause,
                                                  style: FilledButton.styleFrom(
                                                    backgroundColor:
                                                        tokens.textColor,
                                                    foregroundColor:
                                                        tokens.backgroundColor,
                                                    shape: const CircleBorder(),
                                                    fixedSize:
                                                        const Size.square(68),
                                                    padding: EdgeInsets.zero,
                                                  ),
                                                  child: PlayPauseIcon(
                                                    playing: state.isPlaying,
                                                    color:
                                                        tokens.backgroundColor,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 12),
                                              _TransportIcon(
                                                tooltip:
                                                    strings.desktopNextAction,
                                                icon: ActionIcons.next,
                                                onPressed: ctrl.next,
                                                tokens: tokens,
                                              ),
                                              const SizedBox(width: 8),
                                              _TransportIcon(
                                                tooltip:
                                                    strings.desktopRepeatAction,
                                                icon:
                                                    state.repeatMode ==
                                                        RepeatMode.one
                                                    ? ActionIcons.repeatOne
                                                    : ActionIcons.repeat,
                                                active:
                                                    state.repeatMode !=
                                                    RepeatMode.off,
                                                onPressed: ctrl.toggleRepeat,
                                                tokens: tokens,
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 8),
                                          DesktopNowPlayingVolumeControl(
                                            tokens: tokens,
                                            strings: strings,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                );

                                if (!wide) {
                                  return SingleChildScrollView(
                                    primary: false,
                                    child: Column(
                                      children: [
                                        leftStage,
                                        if (showLyrics) ...[
                                          const SizedBox(height: 24),
                                          SizedBox(
                                            height: constraints.maxHeight * .85,
                                            child: const SyncedLyricsView(
                                              desktopExpanded: true,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  );
                                }
                                final motion = LirveloMotionSpec.of(context);
                                final paneWidth =
                                    (constraints.maxWidth - 24) / 2;
                                return Row(
                                  children: [
                                    Expanded(
                                      flex: 5,
                                      child: LayoutBuilder(
                                        builder: (_, area) =>
                                            SingleChildScrollView(
                                              primary: false,
                                              child: ConstrainedBox(
                                                constraints: BoxConstraints(
                                                  minHeight: area.maxHeight,
                                                ),
                                                child: leftStage,
                                              ),
                                            ),
                                      ),
                                    ),
                                    TweenAnimationBuilder<double>(
                                      tween: Tween(end: showLyrics ? 1.0 : 0.0),
                                      duration: motion.spatialMotionEnabled
                                          ? motion.durationContent
                                          : Duration.zero,
                                      curve: LirveloMotionSpec.curveStandard,
                                      builder: (_, fraction, child) => SizedBox(
                                        width: (paneWidth + 24) * fraction,
                                        child: child,
                                      ),
                                      child: !showLyrics
                                          ? null
                                          : ClipRect(
                                              child: OverflowBox(
                                                alignment:
                                                    Alignment.centerRight,
                                                minWidth: paneWidth,
                                                maxWidth: paneWidth,
                                                child: Container(
                                                  padding: const EdgeInsets.all(
                                                    18,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: tokens.surfaceColor
                                                        .withValues(
                                                          alpha: 0.78,
                                                        ),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          14,
                                                        ),
                                                    border: Border.all(
                                                      color: tokens.borderColor
                                                          .withValues(
                                                            alpha: 0.7,
                                                          ),
                                                    ),
                                                  ),
                                                  child:
                                                      const SyncedLyricsView(),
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

class DesktopProgressTrack extends StatelessWidget {
  const DesktopProgressTrack({
    super.key,
    required this.value,
    required this.enabled,
    required this.showThumb,
    required this.tokens,
    this.hairline = false,
    this.onCancel,
    this.onChangeStart,
    this.onChanged,
    this.onChangeEnd,
  });

  final double value;
  final bool enabled;
  final bool showThumb;
  final LirveloThemeTokens tokens;
  final bool hairline;
  final VoidCallback? onCancel;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;

  double _fractionFor(Offset localPos, double width) {
    if (width <= 0) return 0;
    return (localPos.dx / width).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: !enabled
              ? null
              : (d) {
                  final f = _fractionFor(d.localPosition, w);
                  onChangeStart?.call(f);
                  onChangeEnd?.call(f);
                },
          onHorizontalDragStart: !enabled
              ? null
              : (d) => onChangeStart?.call(_fractionFor(d.localPosition, w)),
          onHorizontalDragUpdate: !enabled
              ? null
              : (d) => onChanged?.call(_fractionFor(d.localPosition, w)),
          onHorizontalDragCancel: onCancel,
          onHorizontalDragEnd: !enabled
              ? null
              : (_) => onChangeEnd?.call(value),
          child: SizedBox(
            height: 20,
            width: double.infinity,
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: showThumb ? 1.0 : 0.0),
              curve: LirveloMotionSpec.curveStandard,
              duration: LirveloMotionSpec.of(context).spatialMotionEnabled
                  ? LirveloMotionSpec.of(context).durationFast
                  : Duration.zero,
              builder: (context, emphasis, _) => CustomPaint(
                painter: _DesktopProgressPainter(
                  fraction: value.clamp(0.0, 1.0),
                  style: tokens.progressBarStyle,
                  activeColor: hairline ? tokens.textColor : tokens.accentColor,
                  inactiveColor: hairline
                      ? tokens.borderColor.withValues(alpha: 0.72)
                      : tokens.borderColor.withValues(alpha: 0.8),
                  thumbColor: hairline ? tokens.accentColor : tokens.textColor,
                  emphasis: emphasis,
                  hairline: hairline,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DesktopProgressPainter extends CustomPainter {
  const _DesktopProgressPainter({
    required this.fraction,
    required this.style,
    required this.activeColor,
    required this.inactiveColor,
    required this.thumbColor,
    required this.emphasis,
    this.hairline = false,
  });

  final double fraction;
  final ProgressBarStyle style;
  final Color activeColor;
  final Color inactiveColor;
  final Color thumbColor;
  final double emphasis;
  final bool hairline;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final activeX = (size.width * fraction).clamp(0.0, size.width);

    switch (style) {
      case ProgressBarStyle.thinLine:
        final stroke = hairline ? (1.5 + emphasis * 0.6) : (3.0 + emphasis);
        final cap = hairline ? StrokeCap.butt : StrokeCap.round;
        final bgPaint = Paint()
          ..color = inactiveColor
          ..strokeWidth = stroke
          ..strokeCap = cap;
        final fgPaint = Paint()
          ..color = activeColor
          ..strokeWidth = stroke
          ..strokeCap = cap;
        canvas.drawLine(Offset(0, cy), Offset(size.width, cy), bgPaint);
        if (activeX > 0) {
          canvas.drawLine(Offset(0, cy), Offset(activeX, cy), fgPaint);
        }
        if (hairline && emphasis == 0) {
          canvas.drawCircle(
            Offset(activeX, cy),
            2.5,
            Paint()..color = thumbColor,
          );
        }

      case ProgressBarStyle.waveform:
        const step = 4.5;
        final count = math.max(12, (size.width / step).floor());
        final barPaint = Paint()..strokeCap = StrokeCap.round;
        for (var i = 0; i < count; i++) {
          final x = (i + 0.5) * (size.width / count);
          final amp =
              0.28 +
              0.68 *
                  (0.5 + 0.5 * math.sin(i * 0.85) * math.cos(i * 0.37 + 0.5));
          final h = (size.height * 0.72 * amp).clamp(3.0, size.height - 4);
          barPaint
            ..color = x <= activeX ? activeColor : inactiveColor
            ..strokeWidth = 2.2;
          canvas.drawLine(
            Offset(x, cy - h / 2),
            Offset(x, cy + h / 2),
            barPaint,
          );
        }

      case ProgressBarStyle.squiggly:
        final bgPaint = Paint()
          ..color = inactiveColor
          ..strokeWidth = 2.5
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round;
        final fgPaint = Paint()
          ..color = activeColor
          ..strokeWidth = 2.8
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round;
        if (activeX < size.width) {
          canvas.drawLine(Offset(activeX, cy), Offset(size.width, cy), bgPaint);
        }
        if (activeX > 0) {
          final path = Path()..moveTo(0, cy);
          const waveLen = 14.0;
          const amp = 3.2;
          for (double x = 0; x <= activeX; x += 2.0) {
            final y = cy + math.sin((x / waveLen) * math.pi * 2) * amp;
            path.lineTo(x, y);
          }
          canvas.drawPath(path, fgPaint);
        }

      case ProgressBarStyle.segmented:
        const segments = 24;
        const gap = 3.0;
        final segW = math.max(
          2.0,
          (size.width - gap * (segments - 1)) / segments,
        );
        final segPaint = Paint()..style = PaintingStyle.fill;
        for (var i = 0; i < segments; i++) {
          final x = i * (segW + gap);
          segPaint.color = (x + segW * 0.5) <= activeX
              ? activeColor
              : inactiveColor;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x, cy - 2.2, segW, 4.4),
              const Radius.circular(2),
            ),
            segPaint,
          );
        }
    }

    if (emphasis > 0) {
      canvas.drawCircle(
        Offset(activeX, cy),
        (hairline ? 3.5 : 5.0) * emphasis,
        Paint()..color = thumbColor,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _DesktopProgressPainter old) =>
      old.fraction != fraction ||
      old.style != style ||
      old.activeColor != activeColor ||
      old.inactiveColor != inactiveColor ||
      old.thumbColor != thumbColor ||
      old.emphasis != emphasis ||
      old.hairline != hairline;
}

Future<void> showDesktopCustomSleepTimerDialog(
  BuildContext context,
  WidgetRef ref,
  AppStrings strings,
  LirveloThemeTokens tokens,
) async {
  final controller = TextEditingController(text: '25');
  final mins = await showMotionDialog<int>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      backgroundColor: tokens.surfaceColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        side: BorderSide(color: tokens.borderColor),
      ),
      title: Text(
        strings.sleepCustom,
        style: tokens.displayStyle(
          fontSize: 17,
          fontWeight: FontWeight.w700,
          color: tokens.textColor,
        ),
      ),
      content: TextField(
        controller: controller,
        autofocus: true,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(
          hintText: strings.sleepCustomHint,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(tokens.controlRadius),
          ),
        ),
        onSubmitted: (raw) {
          final parsed = int.tryParse(raw.trim());
          if (parsed != null && parsed >= 1 && parsed <= 240) {
            Navigator.pop(dialogContext, parsed);
          }
        },
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(strings.cancel),
        ),
        FilledButton(
          onPressed: () {
            final parsed = int.tryParse(controller.text.trim());
            if (parsed != null && parsed >= 1 && parsed <= 240) {
              Navigator.pop(dialogContext, parsed);
            }
          },
          child: Text(strings.sleepStart),
        ),
      ],
    ),
  );
  controller.dispose();
  if (mins != null) {
    ref.read(sleepTimerControllerProvider.notifier).startTimer(mins);
  }
}

Future<void> _showDesktopSleepMenu(
  BuildContext context,
  WidgetRef ref,
  AppStrings strings,
  LirveloThemeTokens tokens, {
  bool aboveAnchor = false,
}) async {
  final timer = ref.read(sleepTimerControllerProvider.notifier);
  final isActive = ref.read(sleepTimerControllerProvider).isActive;
  final box = context.findRenderObject() as RenderBox?;
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  if (box == null || overlay == null) return;
  final pos = box.localToGlobal(Offset.zero, ancestor: overlay);
  final top = aboveAnchor ? pos.dy - 245 : pos.dy + box.size.height;
  final selected = await showMenu<int>(
    context: context,
    position: RelativeRect.fromLTRB(
      pos.dx,
      top,
      overlay.size.width - pos.dx - box.size.width,
      overlay.size.height - top,
    ),
    items: [
      for (final mins in const [15, 30, 45, 60])
        PopupMenuItem<int>(
          value: mins,
          child: Text(strings.sleepMinutes(mins)),
        ),
      PopupMenuItem<int>(value: 0, child: Text(strings.sleepEndOfTrack)),
      PopupMenuItem<int>(
        key: const Key('desktop_sleep_custom_item'),
        value: -2,
        child: Text(strings.sleepCustom),
      ),
      if (isActive)
        PopupMenuItem<int>(
          value: -1,
          child: Text(
            strings.cancelTimer,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
    ],
  );
  if (selected == null) return;
  if (selected == -1) {
    timer.cancelTimer();
  } else if (selected == -2) {
    if (context.mounted) {
      await showDesktopCustomSleepTimerDialog(context, ref, strings, tokens);
    }
  } else if (selected == 0) {
    timer.setEndOfTrack();
  } else {
    timer.startTimer(selected);
  }
}

/// Public desktop playback timeline & transport helpers shared with Phase 3 desktop styles.
class DesktopPlaybackTimeline extends StatelessWidget {
  const DesktopPlaybackTimeline({super.key, this.hairline = false});

  final bool hairline;

  @override
  Widget build(BuildContext context) => _PlaybackTimeline(hairline: hairline);
}

class DesktopTransportIcon extends StatelessWidget {
  const DesktopTransportIcon({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    required this.tokens,
    this.active = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final LirveloThemeTokens tokens;
  final bool active;

  @override
  Widget build(BuildContext context) => _TransportIcon(
    tooltip: tooltip,
    icon: icon,
    onPressed: onPressed,
    tokens: tokens,
    active: active,
  );
}

Future<void> showDesktopSleepMenu(
  BuildContext context,
  WidgetRef ref,
  AppStrings strings,
  LirveloThemeTokens tokens, {
  bool aboveAnchor = false,
}) => _showDesktopSleepMenu(
  context,
  ref,
  strings,
  tokens,
  aboveAnchor: aboveAnchor,
);

/// Shared in-app volume slider and mute toggle used across all 5 desktop Now Playing styles.
class DesktopNowPlayingVolumeControl extends ConsumerWidget {
  const DesktopNowPlayingVolumeControl({
    super.key,
    required this.tokens,
    required this.strings,
    this.hairline = false,
    this.compact = false,
  });

  final LirveloThemeTokens tokens;
  final AppStrings strings;
  final bool hairline;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (volume, isMuted) = ref.watch(
      playbackControllerProvider.select(
        (async) => (async.value?.volume ?? 1.0, async.value?.isMuted ?? false),
      ),
    );
    final ctrl = ref.read(playbackControllerProvider.notifier);
    final effectiveValue = (isMuted ? 0.0 : volume).clamp(0.0, 1.0);
    final icon = isMuted || volume == 0
        ? ActionIcons.mute
        : volume < 0.5
        ? ActionIcons.volumeDown
        : ActionIcons.volume;

    return Row(
      key: const Key('desktop_np_volume_control'),
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          key: const Key('desktop_np_volume_mute_btn'),
          tooltip: isMuted ? strings.tooltipUnmute : strings.tooltipMute,
          onPressed: ctrl.toggleMute,
          icon: Icon(
            icon,
            size: 18,
            color: isMuted ? tokens.accentColor : tokens.subtextColor,
          ),
          constraints: const BoxConstraints.tightFor(width: 30, height: 30),
          padding: EdgeInsets.zero,
        ),
        SizedBox(
          width: compact ? 84 : 112,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: hairline ? 2.0 : 3.0,
              activeTrackColor: hairline
                  ? tokens.textColor
                  : tokens.accentColor,
              inactiveTrackColor: tokens.borderColor.withValues(alpha: 0.72),
              thumbColor: tokens.textColor,
              overlayShape: SliderComponentShape.noOverlay,
              thumbShape: RoundSliderThumbShape(
                enabledThumbRadius: hairline ? 4.0 : 5.0,
              ),
            ),
            child: Slider(
              key: const Key('desktop_np_volume_slider'),
              value: effectiveValue,
              onChanged: ctrl.setVolume,
            ),
          ),
        ),
      ],
    );
  }
}
