import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:lirvelo/ui/components/lirvelo_glass_surface.dart';
import 'package:lirvelo/ui/components/playback_motion.dart';
import 'package:flutter/physics.dart' show SpringDescription, SpringSimulation;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';

class FloatingMiniPlayer extends ConsumerStatefulWidget {
  const FloatingMiniPlayer({
    super.key,
    this.onOpen,
    this.dockAnchor,
    this.artworkAnchor,
    this.margin = const EdgeInsets.fromLTRB(12, 0, 12, 0),
  });
  final VoidCallback? onOpen;
  final GlobalKey? artworkAnchor;
  final GlobalKey? dockAnchor;
  final EdgeInsetsGeometry margin;

  @override
  ConsumerState<FloatingMiniPlayer> createState() => _FloatingMiniPlayerState();
}

class _FloatingMiniPlayerState extends ConsumerState<FloatingMiniPlayer>
    with SingleTickerProviderStateMixin {
  double _dragDx = 0.0;
  late final AnimationController _swipeOffset = AnimationController.unbounded(
    vsync: this,
    animationBehavior: LirveloMotionSpec.animationBehavior,
  );

  @override
  void dispose() {
    _swipeOffset.dispose();
    super.dispose();
  }

  void _settleSwipe(LirveloMotionSpec motion, {double velocity = 0.0}) {
    _dragDx = 0.0;
    if (!motion.spatialMotionEnabled ||
        motion.speed == AnimationSpeed.off ||
        _swipeOffset.value.abs() < 0.01) {
      _swipeOffset.stop();
      _swipeOffset.value = 0.0;
      return;
    }
    final spring =
        motion.springDismiss ??
        const SpringDescription(mass: 1, stiffness: 320, damping: 28);
    _swipeOffset.animateWith(
      SpringSimulation(
        spring,
        _swipeOffset.value,
        0.0,
        (velocity * 0.25).clamp(-600.0, 600.0),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final track = ref.watch(
      playbackControllerProvider.select((s) => s.value?.currentTrack),
    );
    final hasQueue = ref.watch(
      playbackControllerProvider.select(
        (s) => s.value?.queue.isNotEmpty ?? false,
      ),
    );
    final isPlaying = ref.watch(
      playbackControllerProvider.select((s) => s.value?.isPlaying ?? false),
    );
    final isLoading = ref.watch(
      playbackControllerProvider.select((s) => s.value?.isLoading ?? false),
    );
    final controller = ref.read(playbackControllerProvider.notifier);
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);

    if (track == null && !hasQueue) {
      return const SizedBox.shrink();
    }

    final title = track?.title ?? strings.noTrackSelected;
    final artist = (track?.artist != null && track!.artist!.isNotEmpty)
        ? track.artist!
        : strings.unknownArtist;
    final surface = tokens.elevatedSurfaceColor;
    final radius = tokens.cardRadius;
    final light = tokens.artworkLight(
      context,
      base: surface,
      strength: .06,
      center: const Alignment(-.78, 0),
      radius: 3,
    );
    final motion = LirveloMotionSpec.of(context);
    final spatial = motion.spatialMotionEnabled;
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;

    return GestureDetector(
      key: const Key('floating_mini_player_bar'),
      behavior: HitTestBehavior.opaque,
      onTap: widget.onOpen,
      onHorizontalDragStart: (_) {
        _swipeOffset.stop();
        _dragDx = 0.0;
      },
      onHorizontalDragUpdate: (details) {
        _dragDx += details.delta.dx;
        if (spatial) {
          _swipeOffset.value = (_dragDx * 0.25).clamp(-24.0, 24.0);
        }
      },
      onHorizontalDragCancel: () => _settleSwipe(motion),
      onHorizontalDragEnd: (details) {
        final dx = _dragDx;
        final velocity = details.primaryVelocity ?? 0.0;
        _settleSwipe(motion, velocity: velocity);
        if (dx < -42 || velocity < -180) {
          HapticFeedback.selectionClick();
          controller.next();
        } else if (dx > 42 || velocity > 180) {
          HapticFeedback.selectionClick();
          controller.previous();
        }
      },
      child: RepaintBoundary(
        child: LirveloGlassSurface(
          enabled: tokens.useLiquidGlass,
          grouped: true,
          tokens: tokens,
          margin: widget.margin,
          borderRadius: BorderRadius.circular(radius),
          clipKey: widget.dockAnchor,
          animationDuration: tokens.atmosphereDuration(context),
          matteColor: surface,
          matteGradient: light,
          matteBorder: Border.all(
            color: tokens.borderColor.withValues(alpha: 0.7),
            width: 0.75,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(
                alpha: tokens.isLight ? 0.08 : 0.28,
              ),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
          child: Builder(
            builder: (innerContext) {
              final surfaceTokens = LirveloThemeTokens.of(innerContext);
              final activeGlass =
                  tokens.useLiquidGlass &&
                  !MediaQuery.highContrastOf(innerContext);
              final titleColor = activeGlass
                  ? surfaceTokens.textColor
                  : surfaceTokens.foregroundOn(
                      surface,
                      preferred: surfaceTokens.textColor,
                    );
              final artistColor = activeGlass
                  ? surfaceTokens.subtextColor
                  : surfaceTokens.foregroundOn(
                      surface,
                      preferred: surfaceTokens.subtextColor,
                    );
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final showSecondaryControls =
                            constraints.maxWidth >= 290 && textScale < 1.5;
                        return Row(
                          children: [
                            Expanded(
                              child: AnimatedBuilder(
                                animation: _swipeOffset,
                                child: Row(
                                  children: [
                                    if (widget.artworkAnchor != null)
                                      SizedBox.square(
                                        key: widget.artworkAnchor,
                                        dimension: 42,
                                      )
                                    else
                                      ArtworkThumbnail(
                                        cacheRevision:
                                            track?.fileModified.toInt() ?? 0,
                                        coverPath: track?.coverPath,
                                        size: 42,
                                        tokens: surfaceTokens,
                                        radius: surfaceTokens.radiusSm,
                                        cacheWidth: 96,
                                      ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: surfaceTokens
                                                .textStyleFor(
                                                  LirveloType.rowTitle,
                                                )
                                                .copyWith(color: titleColor),
                                          ),
                                          const SizedBox(height: 1),
                                          Text(
                                            artist,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: surfaceTokens
                                                .textStyleFor(
                                                  LirveloType.metadata,
                                                )
                                                .copyWith(color: artistColor),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                                builder: (_, child) => Transform.translate(
                                  offset: Offset(
                                    spatial ? _swipeOffset.value : 0,
                                    0,
                                  ),
                                  child: child,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            if (showSecondaryControls)
                              SizedBox(
                                width: 38,
                                height: 42,
                                child: IconButton(
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 38,
                                    minHeight: 42,
                                  ),
                                  iconSize: 21,
                                  icon: Icon(
                                    ActionIcons.previous,
                                    color: surfaceTokens.textColor,
                                  ),
                                  onPressed: () {
                                    HapticFeedback.lightImpact();
                                    controller.previous();
                                  },
                                  tooltip: strings.tooltipPrevious,
                                ),
                              ),
                            SizedBox.square(
                              key: const Key('mini_player_play_button'),
                              dimension: 42,
                              child: Stack(
                                alignment: Alignment.center,
                                children: [
                                  Container(
                                    key: const Key('mini_player_play_disc'),
                                    width: 42,
                                    height: 42,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: surfaceTokens.accentColor,
                                    ),
                                  ),
                                  isLoading
                                      ? Padding(
                                          padding: const EdgeInsets.all(8),
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: surfaceTokens.onAccentColor,
                                          ),
                                        )
                                      : PlaybackMotion(
                                          child: IconButton(
                                            style: IconButton.styleFrom(
                                              shape: const CircleBorder(),
                                            ),
                                            padding: EdgeInsets.zero,
                                            constraints: const BoxConstraints(
                                              minWidth: 42,
                                              minHeight: 42,
                                            ),
                                            iconSize: 22,
                                            icon: PlayPauseIcon(
                                              playing: isPlaying,
                                              color:
                                                  surfaceTokens.onAccentColor,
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
                                ],
                              ),
                            ),
                            if (showSecondaryControls)
                              SizedBox(
                                width: 38,
                                height: 42,
                                child: IconButton(
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 38,
                                    minHeight: 42,
                                  ),
                                  iconSize: 21,
                                  icon: Icon(
                                    ActionIcons.next,
                                    color: surfaceTokens.textColor,
                                  ),
                                  onPressed: () {
                                    HapticFeedback.lightImpact();
                                    controller.next();
                                  },
                                  tooltip: strings.tooltipNext,
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ),
                  const RepaintBoundary(child: _MiniPlayerProgressLine()),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _MiniPlayerProgressLine extends ConsumerWidget {
  const _MiniPlayerProgressLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isForeground =
        ref.watch(appForegroundProvider) &&
        TickerMode.valuesOf(context).enabled;
    final posMs = isForeground
        ? ref.watch(
            playbackControllerProvider.select(
              (s) => s.value?.position.inMilliseconds ?? 0,
            ),
          )
        : (ref
                  .read(playbackControllerProvider)
                  .value
                  ?.position
                  .inMilliseconds ??
              0);
    final durMs = isForeground
        ? ref.watch(
            playbackControllerProvider.select(
              (s) => s.value?.duration.inMilliseconds ?? 0,
            ),
          )
        : (ref
                  .read(playbackControllerProvider)
                  .value
                  ?.duration
                  .inMilliseconds ??
              0);
    final tokens = LirveloThemeTokens.of(context);
    final progress = (durMs > 0 ? posMs / durMs : 0.0).clamp(0.0, 1.0);

    return LinearProgressIndicator(
      value: progress,
      minHeight: 2,
      backgroundColor: tokens.borderColor.withValues(alpha: 0.4),
      valueColor: AlwaysStoppedAnimation<Color>(tokens.accentColor),
    );
  }
}
