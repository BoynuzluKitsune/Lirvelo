import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:lirvelo/ui/components/lirvelo_glass_surface.dart';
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
import 'package:lirvelo/library/playlist_sort_mode.dart'
    show FavoritesCustomOrderPrefs;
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
import 'desktop_geometry.dart';

import 'package:lirvelo/ui/components/lirvelo_logo_mark.dart';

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

class DesktopListeningArea extends ConsumerStatefulWidget {
  const DesktopListeningArea({
    super.key,
    required this.artworkKey,
    required this.mode,
  });
  final GlobalKey artworkKey;
  final DesktopMode mode;
  @override
  ConsumerState<DesktopListeningArea> createState() => _ListeningState();
}

class _ListeningState extends ConsumerState<DesktopListeningArea> {
  Future<void> _toggleFavorite(int trackId) async {
    final refresh = ref.read(libraryRefreshProvider.notifier);
    try {
      final dbPath = await AppPaths.databasePath();
      final isFav = await rust_lib.toggleFavorite(
        dbPath: dbPath,
        trackId: trackId,
      );
      if (isFav) {
        unawaited(FavoritesCustomOrderPrefs.prependIds([trackId]));
      } else {
        unawaited(FavoritesCustomOrderPrefs.removeIds([trackId]));
      }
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

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    final strings = ref.watch(stringsProvider);
    final (track, playing) = ref.watch(
      playbackControllerProvider.select(
        (s) => (s.value?.currentTrack, s.value?.isPlaying == true),
      ),
    );
    final favorite =
        track != null &&
        (ref.watch(desktopFavoriteProvider(track.id)).value ?? false);
    final jump = ref.read(desktopLibraryJumpProvider.notifier);
    final accent = tokens.foregroundOn(tokens.backgroundColor);
    void open() =>
        ref.read(widgetOpenNowPlayingProvider.notifier).requestOpen();
    final pad = widget.mode.pad;
    return LayoutBuilder(
      builder: (context, box) {
        final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
        final edge = math
            .min(
              widget.mode.cover,
              math.min(
                (box.maxWidth - 2 * pad) / 1.14,
                box.maxHeight - 2 * pad - 104 * scale,
              ),
            )
            .clamp(64.0, widget.mode.cover);
        final style = tokens.textStyleFor(LirveloType.metadata, desktop: true);
        final titleStyle = tokens
            .textStyleFor(LirveloType.currentTrack, desktop: true)
            .copyWith(fontSize: box.maxWidth < 320 ? 18 : 24);
        final metaWidth = math.min(box.maxWidth - 2 * pad, edge * 1.14);
        return AnimatedContainer(
          duration: tokens.atmosphereDuration(context),
          curve: LirveloMotionSpec.curveStandard,
          decoration: BoxDecoration(
            gradient: tokens.artworkLight(
              context,
              base: tokens.backgroundColor,
              strength: .14,
              center: const Alignment(-.16, -.3),
            ),
          ),
          alignment: Alignment.center,
          child: SingleChildScrollView(
            primary: false,
            padding: EdgeInsets.all(pad),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(tokens.radiusLg),
                  onTap: open,
                  child: SizedBox(
                    width: edge * 1.14,
                    height: edge,
                    child: track == null
                        ? RepaintBoundary(
                            key: widget.artworkKey,
                            child: Container(
                              width: edge,
                              height: edge,
                              decoration: BoxDecoration(
                                color: tokens.surfaceColor,
                                borderRadius: BorderRadius.circular(
                                  tokens.radiusLg,
                                ),
                                border: Border.all(color: tokens.borderColor),
                              ),
                              child: Center(
                                child: LirveloLogoMark(
                                  size: edge * .32,
                                  upperColor: tokens.textColor,
                                  lowerColor: accent,
                                ),
                              ),
                            ),
                          )
                        : VinylRecordSleeve(
                            width: edge * 1.14,
                            coverSize: edge,
                            isPlaying: playing,
                            labelColor: tokens.accentColor,
                            spin: false,
                            pausedPeek: 0.5,
                            cover: RepaintBoundary(
                              key: widget.artworkKey,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(
                                    tokens.radiusLg,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withValues(
                                        alpha: 0.42,
                                      ),
                                      blurRadius: 24,
                                      offset: const Offset(4, 10),
                                    ),
                                  ],
                                ),
                                child: DesktopArtwork(
                                  key: ValueKey((
                                    track.id,
                                    track.coverPath,
                                    track.fileModified,
                                  )),
                                  coverPath: track.coverPath,
                                  cacheRevision: track.fileModified.toInt(),
                                  size: edge,
                                  radius: tokens.radiusLg,
                                  seed: track.album ?? track.title,
                                ),
                              ),
                            ),
                          ),
                  ),
                ),
                SizedBox(height: widget.mode == DesktopMode.short ? 14 : 22),
                SizedBox(
                  width: math.max(0.0, metaWidth),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (track != null) ...[
                        Row(
                          children: [
                            LirveloLogoMark(
                              size: 15,
                              upperColor: accent,
                              lowerColor: accent,
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                strings.desktopPlayerLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: tokens
                                    .textStyleFor(
                                      LirveloType.playerLabel,
                                      desktop: true,
                                    )
                                    .copyWith(color: accent),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                      ],
                      Row(
                        children: [
                          Expanded(
                            child: InkWell(
                              key: const Key('desktop_expand_title'),
                              borderRadius: BorderRadius.circular(
                                tokens.radiusSm,
                              ),
                              onTap: open,
                              child:
                                  !playing &&
                                      track != null &&
                                      widget.mode == DesktopMode.short
                                  ? Text(
                                      track.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: titleStyle,
                                    )
                                  : MarqueeTitleText(
                                      text:
                                          track?.title ??
                                          strings.desktopNothingPlaying,
                                      enabled: track != null && playing,
                                      style: titleStyle,
                                    ),
                            ),
                          ),
                          if (track != null)
                            IconButton(
                              tooltip: favorite
                                  ? strings.desktopFavoriteRemove
                                  : strings.desktopFavoriteAdd,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints.tightFor(
                                width: 36,
                                height: 36,
                              ),
                              icon: Icon(
                                favorite
                                    ? ActionIcons.favoriteOn
                                    : ActionIcons.favoriteOff,
                                size: 20,
                                color: favorite ? accent : tokens.textColor,
                              ),
                              onPressed: () => _toggleFavorite(track.id),
                            ),
                        ],
                      ),
                      if (track != null) ...[
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Flexible(
                              child: DesktopMetaLink(
                                text: track.artist ?? strings.unknownArtist,
                                style: style,
                                onTap: track.artist == null
                                    ? null
                                    : () => jump.jumpToArtist(track.artist!),
                              ),
                            ),
                            if (track.album?.isNotEmpty == true) ...[
                              Text(' · ', style: style),
                              Flexible(
                                child: DesktopMetaLink(
                                  text: track.album!,
                                  style: style,
                                  onTap: () => jump.jumpToAlbum(track.album!),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                      if (tokens.showFormatBadges && track?.format != null)
                        Text(
                          track!.format!.toUpperCase(),
                          style: style,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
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
  }
}

class DesktopPlayerBar extends ConsumerWidget {
  const DesktopPlayerBar({
    super.key,
    required this.artworkKey,
    required this.panelOpen,
    required this.activePanelTab,
    required this.onToggleQueue,
    required this.onToggleLyrics,
    this.compact = false,
  });
  final GlobalKey artworkKey;
  final bool panelOpen, compact;
  final DesktopRightTab activePanelTab;
  final VoidCallback onToggleQueue, onToggleLyrics;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = LirveloThemeTokens.of(context);
    final strings = ref.watch(stringsProvider);
    final state = ref.watch(_transport);
    final track = state.currentTrack;
    final ctrl = ref.read(playbackControllerProvider.notifier);
    void expand() =>
        ref.read(widgetOpenNowPlayingProvider.notifier).requestOpen();
    return LayoutBuilder(
      builder: (context, box) {
        final tiny = box.maxWidth < 720;
        final ultraNarrow = box.maxWidth < 430;
        final diameter = tiny
            ? 32.0
            : box.maxHeight >= 84
            ? 56.0
            : 44.0;
        final controls = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!ultraNarrow) ...[
              _TransportIcon(
                tooltip: strings.desktopShuffleAction,
                icon: ActionIcons.shuffle,
                active: state.isShuffleEnabled,
                onPressed: track == null ? null : ctrl.toggleShuffle,
                tokens: tokens,
              ),
              const SizedBox(width: 4),
            ],
            _TransportIcon(
              tooltip: strings.desktopPreviousAction,
              icon: ActionIcons.previous,
              onPressed: track == null ? null : ctrl.previous,
              tokens: tokens,
            ),
            SizedBox(width: ultraNarrow ? 4 : 8),
            PlaybackMotion(
              child: FilledButton(
                onPressed: track == null ? null : ctrl.togglePlayPause,
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.transparent,
                  side: BorderSide(
                    color: tokens.focusOn(tokens.surfaceColor),
                    width: 1.4,
                  ),
                  iconSize: ActionIcons.desktopPrimaryPlayback,
                  foregroundColor: tokens.focusOn(tokens.surfaceColor),
                  disabledBackgroundColor: tokens.elevatedSurfaceColor,
                  disabledForegroundColor: tokens.subtextColor,
                  shape: const CircleBorder(),
                  padding: EdgeInsets.zero,
                  minimumSize: Size.square(diameter),
                  maximumSize: Size.square(diameter),
                ),
                child: PlayPauseIcon(
                  playing: state.isPlaying,
                  color: track == null
                      ? tokens.subtextColor
                      : tokens.focusOn(tokens.surfaceColor),
                ),
              ),
            ),
            SizedBox(width: ultraNarrow ? 4 : 8),
            _TransportIcon(
              tooltip: strings.desktopNextAction,
              icon: ActionIcons.next,
              onPressed: track == null ? null : ctrl.next,
              tokens: tokens,
            ),
            if (!ultraNarrow) ...[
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
          ],
        );
        final trailing = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!tiny)
              DesktopNowPlayingVolumeControl(
                tokens: tokens,
                strings: strings,
                compact: box.maxWidth < 980,
              )
            else
              _TransportIcon(
                tooltip: strings.desktopVolumeTooltip,
                icon: state.isMuted ? ActionIcons.mute : ActionIcons.volume,
                tokens: tokens,
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => AlertDialog(
                    content: DesktopNowPlayingVolumeControl(
                      tokens: tokens,
                      strings: strings,
                    ),
                  ),
                ),
              ),
            if (!tiny)
              _TransportIcon(
                tooltip: strings.desktopLyricsTab,
                icon: ActionIcons.lyrics,
                tokens: tokens,
                active: panelOpen && activePanelTab == DesktopRightTab.lyrics,
                onPressed: onToggleLyrics,
              ),
            _TransportIcon(
              tooltip: strings.desktopQueueTitle,
              icon: ActionIcons.queue,
              tokens: tokens,
              active: panelOpen && activePanelTab == DesktopRightTab.queue,
              onPressed: onToggleQueue,
            ),
            _TransportIcon(
              tooltip: strings.desktopNowPlayingTooltip,
              icon: Icons.fullscreen_rounded,
              tokens: tokens,
              onPressed: expand,
            ),
            PopupMenuButton<int>(
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 156),
              iconSize: 18,
              style: IconButton.styleFrom(
                minimumSize: const Size.square(32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onSelected: (v) {
                switch (v) {
                  case 0:
                    showEqualizerSheet(context);
                  case 1:
                    showDesktopSleepMenu(
                      context,
                      ref,
                      strings,
                      tokens,
                      aboveAnchor: true,
                    );
                  case 2:
                    onToggleLyrics();
                  case 3:
                    if (track != null) ctrl.toggleShuffle();
                  case 4:
                    if (track != null) ctrl.toggleRepeat();
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(value: 0, child: Text(strings.equalizerTitle)),
                PopupMenuItem(value: 1, child: Text(strings.sleepTimerTitle)),
                if (tiny)
                  PopupMenuItem(
                    value: 2,
                    child: Text(strings.desktopLyricsTab),
                  ),
                if (ultraNarrow) ...[
                  CheckedPopupMenuItem(
                    value: 3,
                    checked: state.isShuffleEnabled,
                    child: Text(strings.desktopShuffleAction),
                  ),
                  CheckedPopupMenuItem(
                    value: 4,
                    checked: state.repeatMode != RepeatMode.off,
                    child: Text(strings.desktopRepeatAction),
                  ),
                ],
              ],
            ),
          ],
        );
        final leading = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (compact)
              InkWell(
                key: artworkKey,
                onTap: expand,
                child: DesktopArtwork(
                  size: tiny ? 32 : 40,
                  radius: tokens.radiusSm,
                  coverPath: track?.coverPath,
                  cacheRevision: track?.fileModified.toInt() ?? 0,
                  seed: track?.title ?? strings.desktopNothingPlaying,
                ),
              ),
            controls,
          ],
        );
        return Padding(
          padding: EdgeInsets.symmetric(horizontal: tiny ? 4 : 16),
          child: tiny
              ? Column(
                  children: [
                    SizedBox(
                      height: 32,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [leading, trailing],
                      ),
                    ),
                    const Expanded(
                      child: Center(child: _PlaybackTimeline(ruler: true)),
                    ),
                  ],
                )
              : Row(
                  children: [
                    leading,
                    const SizedBox(width: 16),
                    const Expanded(child: _PlaybackTimeline(ruler: true)),
                    const SizedBox(width: 16),
                    trailing,
                  ],
                ),
        );
      },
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
    final btn = IconButton(
      tooltip: tooltip,
      style: IconButton.styleFrom(shape: const CircleBorder()),
      onPressed: onPressed,
      icon: Icon(icon, size: ActionIcons.desktopStandard),
      color: active ? tokens.focusOn(tokens.backgroundColor) : tokens.textColor,
      disabledColor: tokens.subtextColor.withValues(alpha: 0.4),
      constraints: const BoxConstraints.tightFor(
        width: ActionIcons.desktopTarget,
        height: ActionIcons.desktopTarget,
      ),
      padding: EdgeInsets.zero,
    );
    return PlaybackMotion(
      child: active
          ? DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.elevatedSurfaceColor,
                borderRadius: BorderRadius.circular(tokens.radiusSm),
                border: Border.all(
                  color: tokens.borderColor.withValues(alpha: 0.8),
                ),
              ),
              child: btn,
            )
          : btn,
    );
  }
}

class _PlaybackTimeline extends ConsumerWidget {
  const _PlaybackTimeline({this.hairline = false, this.ruler = false});

  final bool hairline;
  final bool ruler;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final live =
        ref.watch(appForegroundProvider) &&
        TickerMode.valuesOf(context).enabled;
    final (position, duration) = live
        ? ref.watch(
            playbackControllerProvider.select((async) {
              final state = async.value;
              final length = state?.duration.inMilliseconds ?? 0;
              return (
                state?.position.inMilliseconds ?? 0,
                length > 0 ? length : (state?.currentTrack?.durationMs ?? 0),
              );
            }),
          )
        : () {
            final state = ref.read(playbackControllerProvider).value;
            final length = state?.duration.inMilliseconds ?? 0;
            return (
              state?.position.inMilliseconds ?? 0,
              length > 0 ? length : (state?.currentTrack?.durationMs ?? 0),
            );
          }();
    return RepaintBoundary(
      child: _DesktopSeekBar(
        positionMs: position,
        durationMs: duration,
        hairline: hairline,
        ruler: ruler,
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
    required this.ruler,
  });

  final int positionMs;
  final int durationMs;
  final ValueChanged<int> onSeek;
  final bool hairline;
  final bool ruler;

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
        ? durationMsForFraction(fraction: _dragFraction!, durationMs: total)
        : widget.positionMs;
    final showThumb = _hovered || _dragFraction != null;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: SizedBox(
        height: widget.ruler ? 32 : 20,
        child: Row(
          children: [
            SizedBox(
              width: widget.ruler
                  ? MediaQuery.textScalerOf(context)
                        .scale(total >= 3600000 ? 62 : 42)
                  : 42,
              child: Text(
                formatDesktopDuration(displayMs),
                textAlign: TextAlign.right,
                maxLines: 1,
                style: widget.ruler
                    ? tokens.textStyleFor(LirveloType.timestamp, desktop: true)
                    : tokens.bodyStyle(
                        color: tokens.subtextColor,
                        fontSize: 11,
                        fontFeatures: kTabularFigures,
                      ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: DesktopProgressTrack(
                value: value,
                enabled: canSeekDuration(total),
                showThumb: showThumb,
                isPlaying: ref.watch(
                  playbackControllerProvider.select(
                    (v) => v.value?.isPlaying ?? false,
                  ),
                ),
                tokens: tokens,
                hairline: widget.hairline,
                ruler: widget.ruler,
                label: ref.watch(stringsProvider).seekbarLabel,
                step: semanticSeekStepFraction(
                  durationMs: total,
                  stepMs: 5000,
                ),
                onChangeStart: (v) => setState(() => _dragFraction = v),
                onChanged: (v) => setState(() => _dragFraction = v),
                onCancel: () => setState(() => _dragFraction = null),
                onChangeEnd: (v) {
                  final position = _dragFraction ?? v;
                  setState(() => _dragFraction = null);
                  widget.onSeek(
                    durationMsForFraction(
                      fraction: position,
                      durationMs: total,
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: widget.ruler
                  ? MediaQuery.textScalerOf(context)
                        .scale(total >= 3600000 ? 62 : 42)
                  : 42,
              child: Text(
                formatDesktopDuration(total),
                maxLines: 1,
                style: widget.ruler
                    ? tokens.textStyleFor(LirveloType.timestamp, desktop: true)
                    : tokens.bodyStyle(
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
    this.isOverlay = false,
  });

  final double width;
  final DesktopRightTab activeTab;
  final ValueChanged<DesktopRightTab> onSelectTab;
  final VoidCallback onClose;
  final VoidCallback? onToggleCollapse;
  final bool isOverlay;

  @override
  ConsumerState<DesktopRightPanel> createState() => _DesktopRightPanelState();
}

class _DesktopRightPanelState extends ConsumerState<DesktopRightPanel> {
  bool _hadCoverColors = false;
  (NowPlayingCoverKey?, Object?)? _lastCoverKey;
  int _paletteGen = 0;
  NowPlayingMeshPalette? _palette;

  void _syncPalette(rust_lib.Track? track, bool needsPalette) {
    final coverPath = track?.coverPath?.trim();
    final NowPlayingCoverKey? key =
        needsPalette && coverPath != null && coverPath.isNotEmpty
        ? (coverPath, track?.fileModified)
        : null;
    final request = (key, track?.id);
    if (request == _lastCoverKey) return;
    _lastCoverKey = request;
    final gen = ++_paletteGen;
    if (key == null) {
      _palette = null;
      return;
    }
    _palette = NowPlayingPaletteService.peekCached(key);
    NowPlayingPaletteService.extract(key).then((extracted) {
      if (mounted &&
          gen == _paletteGen &&
          request == _lastCoverKey &&
          extracted != _palette) {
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
        : motion.trackTransition;

    Widget wrapAtmosphere(Widget child) {
      final gradient =
          tokens.artworkLight(
            context,
            base: atmosphere.baseColor,
            strength: style == NowPlayingStyle.minimalFocus ? .04 : .13,
            center: const Alignment(.32, -.64),
            radius: 1.4,
          ) ??
          atmosphere.gradient;
      final matteBorder = Border(
        left: BorderSide(color: atmosphere.dividerColor, width: 1),
      );
      if (tokens.useLiquidGlass) {
        final glassSpec = LirveloGlassSpec.resolve(
          tokens,
          matteSurface: atmosphere.baseColor,
        );
        return LirveloGlassSurface(
          key: const Key('desktop_right_panel_atmosphere'),
          enabled: true,
          grouped: false,
          tokens: tokens,
          matteColor: atmosphere.baseColor,
          matteGradient: gradient,
          matteBorder: matteBorder,
          glassBorder: Border(
            left: BorderSide(color: glassSpec.specularBorderColor, width: 1.0),
          ),
          child: child,
        );
      }
      return AnimatedContainer(
        key: const Key('desktop_right_panel_atmosphere'),
        duration: transitionDuration,
        curve: LirveloMotionSpec.curveStandard,
        decoration: BoxDecoration(
          color: atmosphere.baseColor,
          gradient: gradient,
          border: matteBorder,
        ),
        child: child,
      );
    }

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
                padding: const EdgeInsets.fromLTRB(14, 4, 4, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        strings.desktopQueueTitle,
                        style: tokens.textStyleFor(
                          LirveloType.currentTrack,
                          desktop: true,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (widget.activeTab == DesktopRightTab.lyrics &&
                        current != null)
                      IconButton(
                        tooltip: strings.desktopSearchLyricsAction,
                        icon: const Icon(ActionIcons.searchLyrics, size: 19),
                        onPressed: () =>
                            showLyricsSearchSheet(context, track: current),
                      )
                    else if (queue.isNotEmpty) ...[
                      IconButton(
                        tooltip: strings.desktopSaveQueueAsPlaylist,
                        icon: const Icon(ActionIcons.addToPlaylist, size: 19),
                        onPressed: () =>
                            showAddToPlaylistSheet(context, tracks: queue),
                      ),
                      if (queue.length > 1)
                        IconButton(
                          tooltip: strings.desktopClearQueue,
                          icon: const Icon(
                            Icons.cleaning_services_outlined,
                            size: 18,
                          ),
                          onPressed: () =>
                              unawaited(ctrl.clearQueueKeepingCurrent()),
                        ),
                    ],
                    IconButton(
                      tooltip: strings.desktopCloseLabel,
                      onPressed: widget.onClose,
                      icon: const Icon(Icons.close, size: 18),
                    ),
                  ],
                ),
              ),
              Row(
                key: const Key('desktop_queue_tabs'),
                children: [
                  for (final tab in [
                    DesktopRightTab.queue,
                    DesktopRightTab.lyrics,
                  ])
                    Flexible(
                      child: Semantics(
                        button: true,
                        selected:
                            widget.activeTab == tab ||
                            (tab == DesktopRightTab.queue &&
                                widget.activeTab ==
                                    DesktopRightTab.nowPlaying),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(tokens.radiusSm),
                          onTap: () => widget.onSelectTab(tab),
                          child: AnimatedContainer(
                            duration: motion.tabSelection,
                            curve: LirveloMotionSpec.curveStandard,
                            margin: const EdgeInsets.symmetric(horizontal: 14),
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            decoration: BoxDecoration(
                              border: Border(
                                bottom: BorderSide(
                                  width: 2,
                                  color:
                                      (widget.activeTab == tab ||
                                          (tab == DesktopRightTab.queue &&
                                              widget.activeTab ==
                                                  DesktopRightTab.nowPlaying))
                                      ? tokens.focusOn(tokens.surfaceColor)
                                      : Colors.transparent,
                                ),
                              ),
                            ),
                            child: Text(
                              tab == DesktopRightTab.queue
                                  ? strings.desktopUpNextPreview
                                  : strings.desktopTabLyricsShort,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tokens.bodyStyle(
                                fontSize: 14,
                                color:
                                    (widget.activeTab == tab ||
                                        (tab == DesktopRightTab.queue &&
                                            widget.activeTab ==
                                                DesktopRightTab.nowPlaying))
                                    ? tokens.foregroundOn(tokens.surfaceColor)
                                    : tokens.subtextColor,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              Divider(height: 1, color: tokens.borderColor),
              if (widget.activeTab == DesktopRightTab.lyrics)
                const Expanded(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 12),
                    child: SyncedLyricsView(key: Key('desktop_inline_lyrics')),
                  ),
                )
              else ...[
                if (queue.isEmpty)
                  Expanded(
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            ActionIcons.queue,
                            size: 32,
                            color: tokens.subtextColor.withValues(alpha: 0.55),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            strings.desktopQueueEmpty,
                            textAlign: TextAlign.center,
                            style: tokens.bodyStyle(
                              color: tokens.subtextColor,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  Expanded(
                    child: RepaintBoundary(
                      child: ReorderableListView.builder(
                        primary: false,
                        buildDefaultDragHandles: false,
                        itemExtent:
                            (52.0 *
                                    MediaQuery.textScalerOf(context).scale(14) /
                                    14)
                                .clamp(52.0, 96.0),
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
                                        size: 38,
                                        radius: tokens.radiusSm,
                                        seed: t.album ?? t.artist ?? t.title,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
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
                                                fontSize: 13.5,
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
                                                fontSize: 12,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      if (isHovered)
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
                                                width: 32,
                                                height: 32,
                                              ),
                                          padding: EdgeInsets.zero,
                                          onPressed: () =>
                                              ctrl.removeFromQueue(i),
                                        )
                                      else if (isCurrent)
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
                                            fontSize: 11.5,
                                            fontFeatures: kTabularFigures,
                                          ),
                                        ),
                                      const SizedBox(width: 4),
                                      ReorderableDragStartListener(
                                        index: i,
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 2,
                                          ),
                                          child: Icon(
                                            Icons.drag_handle_rounded,
                                            color: tokens.subtextColor
                                                .withValues(alpha: 0.7),
                                            size: 17,
                                          ),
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
    final spatial = LirveloMotionSpec.of(context).spatialMotionEnabled;
    Widget buildArt(Key key) => DesktopArtwork(
      key: key,
      coverPath: track.coverPath,
      cacheRevision: track.fileModified.toInt(),
      seed: track.album ?? track.artist ?? track.title,
      size: 320,
      radius: 16,
    );
    return Flow(
      delegate: ArtworkFlow(
        repaint: null,
        mini: mini,
        full: full,
        progress: progress,
        spatial: spatial,
      ),
      children: [
        buildArt(ValueKey((track.id, track.coverPath, track.fileModified))),
        if (!spatial && progress > 0 && progress < 1)
          buildArt(
            ValueKey((track.id, track.coverPath, track.fileModified, 'fade')),
          ),
      ],
    );
  }
}

/// Scope broadcasting whether the expanded player chrome is gently dimmed.
class DesktopQuietChromeScope extends InheritedWidget {
  const DesktopQuietChromeScope({
    super.key,
    required this.dimmed,
    required super.child,
  });
  final bool dimmed;

  static bool isDimmed(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<DesktopQuietChromeScope>()
          ?.dimmed ??
      false;

  @override
  bool updateShouldNotify(DesktopQuietChromeScope oldWidget) =>
      dimmed != oldWidget.dimmed;
}

/// Fades chrome softly to 0.42 during quiet listening and restores in 160ms.
class DesktopQuietChromeFade extends StatelessWidget {
  const DesktopQuietChromeFade({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dimmed = DesktopQuietChromeScope.isDimmed(context);
    final motion = LirveloMotionSpec.of(context);
    final duration = !motion.spatialMotionEnabled
        ? Duration.zero
        : (dimmed ? motion.durationContent : motion.durationFast);
    return AnimatedOpacity(
      opacity: dimmed ? 0.42 : 1.0,
      duration: duration,
      curve: LirveloMotionSpec.curveStandard,
      child: child,
    );
  }
}

/// Isolated 1 Hz sleep timer button so countdown ticks never rebuild the overlay or bar.
class _DesktopSleepTimerButton extends ConsumerWidget {
  const _DesktopSleepTimerButton({
    required this.strings,
    required this.tokens,
    required this.iconColor,
  });

  final AppStrings strings;
  final LirveloThemeTokens tokens;
  final Color iconColor;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sleepState = ref.watch(sleepTimerControllerProvider);
    final remain = sleepState.remainingSeconds ?? 0;
    final badgeText = sleepState.isEndOfTrack
        ? '♪'
        : '${remain ~/ 60}:${(remain % 60).toString().padLeft(2, '0')}';

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          key: const Key('desktop_np_sleep_btn'),
          tooltip: strings.sleepTimerTitle,
          onPressed: () => _showDesktopSleepMenu(context, ref, strings, tokens),
          icon: Icon(
            ActionIcons.sleepTimer,
            color: sleepState.isActive ? tokens.accentColor : iconColor,
          ),
        ),
        if (sleepState.isActive)
          Container(
            key: const Key('desktop_sleep_timer_countdown'),
            margin: const EdgeInsets.only(right: 4),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: tokens.accentColor,
              borderRadius: BorderRadius.circular(tokens.radiusPill),
            ),
            child: Text(
              badgeText,
              style: tokens.bodyStyle(
                color: tokens.onAccentColor,
                fontSize: 11,
                fontWeight: FontWeight.w700,
                fontFeatures: kTabularFigures,
              ),
            ),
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
    this.fullscreen = false,
  });

  final GlobalKey artworkKey;
  final VoidCallback onClose;
  final bool fullscreen;

  @override
  ConsumerState<DesktopNowPlayingOverlay> createState() =>
      _DesktopNowPlayingOverlayState();
}

class _DesktopNowPlayingOverlayState
    extends ConsumerState<DesktopNowPlayingOverlay> {
  final _lyricsVisible = <NowPlayingStyle, bool>{};
  (NowPlayingCoverKey?, Object?)? _lastCoverKey;
  int _paletteGen = 0;
  NowPlayingMeshPalette? _palette;
  bool _chromeDimmed = false;
  Timer? _quietTimer;
  final FocusNode _overlayFocusNode = FocusNode(
    debugLabel: 'desktop_now_playing_overlay',
  );

  void _cancelQuietTimer({bool restore = false}) {
    _quietTimer?.cancel();
    _quietTimer = null;
    if (restore && _chromeDimmed && mounted) {
      setState(() => _chromeDimmed = false);
    } else if (restore) {
      _chromeDimmed = false;
    }
  }

  void _scheduleQuietTimer() {
    _quietTimer?.cancel();
    _quietTimer = null;
    if (!mounted) return;
    final motion = LirveloMotionSpec.of(context);
    final isPlaying =
        ref.read(playbackControllerProvider).value?.isPlaying == true;
    final canDim =
        isPlaying &&
        motion.spatialMotionEnabled &&
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.of(context)?.isCurrent != false &&
        !isDesktopTextInputFocused(context);
    if (!canDim) {
      if (_chromeDimmed) setState(() => _chromeDimmed = false);
      return;
    }
    _quietTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted) return;
      final stillPlaying =
          ref.read(playbackControllerProvider).value?.isPlaying == true;
      final stillEligible =
          stillPlaying &&
          LirveloMotionSpec.of(context).spatialMotionEnabled &&
          TickerMode.valuesOf(context).enabled &&
          ModalRoute.of(context)?.isCurrent != false &&
          !isDesktopTextInputFocused(context);
      if (stillEligible && !_chromeDimmed) {
        setState(() => _chromeDimmed = true);
      }
    });
  }

  void _recordActivity([Object? _]) {
    if (_chromeDimmed && mounted) {
      setState(() => _chromeDimmed = false);
    }
    _scheduleQuietTimer();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ModalRoute.of(context)?.isCurrent != false) {
        _overlayFocusNode.requestFocus();
      }
      _scheduleQuietTimer();
    });
  }

  @override
  void dispose() {
    _quietTimer?.cancel();
    _quietTimer = null;
    _overlayFocusNode.dispose();
    super.dispose();
  }

  bool _shouldIgnoreShortcut() => isDesktopTextInputFocused(context);

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    _recordActivity();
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
      if (focused != null &&
          !_overlayFocusNode.hasPrimaryFocus &&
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
    final request = (key, track?.id);
    if (request == _lastCoverKey) return;
    _lastCoverKey = request;
    final gen = ++_paletteGen;
    if (key == null) {
      _palette = null;
      return;
    }
    _palette = NowPlayingPaletteService.peekCached(key);
    NowPlayingPaletteService.extract(key).then((extracted) {
      if (mounted &&
          gen == _paletteGen &&
          request == _lastCoverKey &&
          extracted != _palette) {
        setState(() => _palette = extracted);
      }
    });
  }

  Future<void> _toggleFavorite(rust_lib.Track track) async {
    final refresh = ref.read(libraryRefreshProvider.notifier);
    try {
      final dbPath = await AppPaths.databasePath();
      final isFav = await rust_lib.toggleFavorite(
        dbPath: dbPath,
        trackId: track.id,
      );
      if (isFav) {
        unawaited(FavoritesCustomOrderPrefs.prependIds([track.id.toInt()]));
      } else {
        unawaited(FavoritesCustomOrderPrefs.removeIds([track.id.toInt()]));
      }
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
    Color? iconColorOverride,
    Color? favoriteColorOverride,
    bool showBrand = true,
    Widget? extraAction,
  }) {
    final speedLabel = speed == speed.roundToDouble()
        ? '${speed.toStringAsFixed(1)}x'
        : '${speed.toStringAsFixed(2)}x';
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
                  _DesktopSleepTimerButton(
                    strings: strings,
                    tokens: tokens,
                    iconColor: utilColor,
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
        DesktopQuietChromeFade(
          key: const Key('desktop_np_top_chrome_fade'),
          child: _buildUtilityBar(
            context: context,
            tokens: effectiveTokens,
            strings: strings,
            track: track,
            isFavorite: isFavorite,
            speed: speed,
            activeStyle: style,
            iconColorOverride: style == NowPlayingStyle.classic
                ? null
                : effectiveTokens.subtextColor,
            favoriteColorOverride: style == NowPlayingStyle.classic
                ? null
                : effectiveTokens.accentColor,
            extraAction: track == null ? null : lyricsButton(effectiveTokens),
          ),
        );

    final tickerActive = TickerMode.valuesOf(context).enabled;
    final motion = LirveloMotionSpec.of(context);
    if (!state.isPlaying || !tickerActive || !motion.spatialMotionEnabled) {
      if (_quietTimer != null || _chromeDimmed) {
        _cancelQuietTimer(restore: true);
      }
    } else if (_quietTimer == null && !_chromeDimmed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _quietTimer == null && !_chromeDimmed) {
          _scheduleQuietTimer();
        }
      });
    }

    Widget wrapOverlayFocus(Widget child) => DesktopQuietChromeScope(
      dimmed: _chromeDimmed,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerHover: _recordActivity,
        onPointerMove: _recordActivity,
        onPointerDown: _recordActivity,
        onPointerSignal: _recordActivity,
        child: Focus(
          focusNode: _overlayFocusNode,
          autofocus: true,
          onKeyEvent: _handleKeyEvent,
          child: child,
        ),
      ),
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
          fullscreen: widget.fullscreen,
          tokens: tokens,
          strings: strings,
          track: track,
          isFavorite: isFavorite,
          isPlaying: state.isPlaying,
          isShuffleEnabled: state.isShuffleEnabled,
          repeatMode: state.repeatMode,
          isForeground: ref.watch(appForegroundProvider),
          palette: _palette,
          ctrl: ctrl,
          artworkKey: widget.artworkKey,
          onClose: widget.onClose,
          onToggleFavorite: () {
            if (track != null) unawaited(_toggleFavorite(track));
          },
          buildUtilityBar: buildUtilityBarForStyle,
        ),
      );
    }

    return wrapOverlayFocus(
      Material(
        color: tokens.backgroundColor,
        child: Stack(
          children: [
            if (showGlow && track != null)
              Positioned.fill(
                child: DesktopArtworkLight(
                  artworkKey: widget.artworkKey,
                  revision: track.id,
                  lyrics: showLyrics,
                  slidingPanel: true,
                  builder: (center) => AlbumAmbientBackground(
                    center: center,
                    rich: effect == NowPlayingBgEffect.rich,
                    color: (track.coverPath?.isEmpty ?? true)
                        ? DesktopSleeve.spotColor(
                            track.album ?? track.artist ?? track.title,
                          )
                        : hasFileGlow
                        ? glowColor
                        : tokens.accentColor,
                    hasGlow: (track.coverPath?.isEmpty ?? true) || hasFileGlow,
                  ),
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
                                final wide =
                                    constraints.maxWidth >=
                                    DesktopArtworkLight.splitWidth;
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
                                            spin: true,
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
                                final paneWidth = DesktopArtworkLight.paneWidth(
                                  constraints.maxWidth,
                                );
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
                                    DesktopReveal(
                                      visible: showLyrics,
                                      docked: true,
                                      child: SizedBox(
                                        width:
                                            paneWidth + DesktopArtworkLight.gap,
                                        child: OverflowBox(
                                          alignment: Alignment.centerRight,
                                          minWidth: paneWidth,
                                          maxWidth: paneWidth,
                                          child: Container(
                                            padding: const EdgeInsets.all(18),
                                            decoration: BoxDecoration(
                                              color: tokens.surfaceColor
                                                  .withValues(alpha: 0.78),
                                              borderRadius:
                                                  BorderRadius.circular(14),
                                              border: Border.all(
                                                color: tokens.borderColor
                                                    .withValues(alpha: 0.7),
                                              ),
                                            ),
                                            child: const SyncedLyricsView(),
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
    this.isPlaying = false,
    this.hairline = false,
    this.ruler = false,
    this.step = .05,
    this.label,
    this.onCancel,
    this.onChangeStart,
    this.onChanged,
    this.onChangeEnd,
  });

  final double value;
  final bool enabled;
  final bool showThumb;
  final bool isPlaying;
  final LirveloThemeTokens tokens;
  final bool hairline, ruler;
  final double step;
  final String? label;
  final VoidCallback? onCancel;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;

  double _fractionFor(Offset localPos, double width) =>
      fractionForLocalDx(dx: localPos.dx, width: width);

  @override
  Widget build(BuildContext context) {
    final style = tokens.progressBarStyle;
    final clamped = enabled ? clampProgressFraction(value) : 0.0;
    final activeColor = hairline ? tokens.textColor : tokens.accentColor;
    final inactiveColor = hairline
        ? tokens.borderColor.withValues(alpha: 0.72)
        : tokens.subtextColor.withValues(alpha: 0.30);

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        void adjust(double delta) {
          if (enabled) onChangeEnd?.call((value + delta).clamp(0, 1));
        }

        return Semantics(
          slider: true,
          label: label,
          enabled: enabled,
          value: '${(value * 100).round()}%',
          increasedValue: '${((value + step).clamp(0, 1) * 100).round()}%',
          decreasedValue: '${((value - step).clamp(0, 1) * 100).round()}%',
          onIncrease: enabled ? () => adjust(step) : null,
          onDecrease: enabled ? () => adjust(-step) : null,
          child: Focus(
            canRequestFocus: enabled,
            onKeyEvent: (_, event) {
              if (event is KeyUpEvent ||
                  HardwareKeyboard.instance.isControlPressed ||
                  HardwareKeyboard.instance.isShiftPressed) {
                return KeyEventResult.ignored;
              }
              if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                adjust(-step);
              } else if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                adjust(step);
              } else {
                return KeyEventResult.ignored;
              }
              return KeyEventResult.handled;
            },
            child: Builder(
              builder: (context) {
                final focused = Focus.of(context).hasFocus;
                return GestureDetector(
                  onTapDown: enabled
                      ? (_) => Focus.of(context).requestFocus()
                      : null,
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
                      : (d) => onChangeStart?.call(
                          _fractionFor(d.localPosition, w),
                        ),
                  onHorizontalDragUpdate: !enabled
                      ? null
                      : (d) => onChanged?.call(
                          _fractionFor(d.localPosition, w),
                        ),
                  onHorizontalDragCancel: onCancel,
                  onHorizontalDragEnd: !enabled
                      ? null
                      : (_) => onChangeEnd?.call(value),
                  child: SizedBox(
                    height: (ruler || style != ProgressBarStyle.thinLine)
                        ? 32
                        : 20,
                    width: double.infinity,
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(end: showThumb ? 1.0 : 0.0),
                      curve: LirveloMotionSpec.curveStandard,
                      duration: LirveloMotionSpec.of(context)
                              .spatialMotionEnabled
                          ? LirveloMotionSpec.of(context).durationFast
                          : Duration.zero,
                      builder: (context, emphasis, _) {
                        final Widget track = switch (style) {
                          ProgressBarStyle.thinLine => CustomPaint(
                            key: const Key('desktop_progress_thin_line_paint'),
                            painter: ThinLineProgressPainter(
                              progress: clamped,
                              activeColor: activeColor,
                              inactiveColor: inactiveColor,
                              thumbColor: tokens.accentColor,
                              emphasis: emphasis,
                              hairline: hairline,
                              enabled: enabled,
                            ),
                          ),
                          ProgressBarStyle.waveform => CustomPaint(
                            key: const Key('desktop_progress_waveform_paint'),
                            painter: WaveformPainter(
                              progress: clamped,
                              activeColor: activeColor,
                              inactiveColor: inactiveColor,
                            ),
                          ),
                          ProgressBarStyle.squiggly => SquigglySeekbarView(
                            key: const Key('desktop_progress_squiggly_view'),
                            progress: clamped,
                            thumbScale: 1.0 + emphasis * 0.15,
                            isPlaying: enabled && isPlaying,
                            tokens: tokens,
                          ),
                          ProgressBarStyle.segmented => CustomPaint(
                            key: const Key('desktop_progress_segmented_paint'),
                            painter: SegmentedProgressPainter(
                              progress: clamped,
                              activeColor: activeColor,
                              inactiveColor: tokens.borderColor.withValues(
                                alpha: 0.75,
                              ),
                            ),
                          ),
                          ProgressBarStyle.analogRuler => CustomPaint(
                            key: const Key(
                              'desktop_progress_analog_ruler_paint',
                            ),
                            painter: AnalogRulerProgressPainter(
                              progress: clamped,
                              playedColor: activeColor,
                              remainingColor: tokens.subtextColor.withValues(
                                alpha: 0.36,
                              ),
                              cursorColor: activeColor,
                              emphasis: emphasis,
                              enabled: enabled,
                              focused: focused,
                            ),
                          ),
                        };
                        if (focused && style != ProgressBarStyle.analogRuler) {
                          return DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: activeColor, width: 2),
                            ),
                            child: track,
                          );
                        }
                        return track;
                      },
                    ),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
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
  const DesktopPlaybackTimeline({
    super.key,
    this.hairline = false,
    this.ruler = false,
  });

  final bool hairline;
  final bool ruler;

  @override
  Widget build(BuildContext context) =>
      _PlaybackTimeline(hairline: hairline, ruler: ruler);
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
          constraints: const BoxConstraints.tightFor(width: 32, height: 32),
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
              thumbColor: hairline ? tokens.textColor : tokens.accentColor,
              overlayShape: SliderComponentShape.noOverlay,
              thumbShape: RoundSliderThumbShape(
                enabledThumbRadius: hairline ? 4.0 : 5.0,
              ),
            ),
            child: Slider(
              key: const Key('desktop_np_volume_slider'),
              value: effectiveValue,
              semanticFormatterCallback: (v) => '${(v * 100).round()}%',
              onChanged: ctrl.setVolume,
            ),
          ),
        ),
      ],
    );
  }
}
