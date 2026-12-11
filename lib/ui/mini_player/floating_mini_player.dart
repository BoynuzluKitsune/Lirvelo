import 'package:lirvelo/ui/components/playback_motion.dart';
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
  });
  final VoidCallback? onOpen;
  final GlobalKey? artworkAnchor;
  final GlobalKey? dockAnchor;

  @override
  ConsumerState<FloatingMiniPlayer> createState() => _FloatingMiniPlayerState();
}

class _FloatingMiniPlayerState extends ConsumerState<FloatingMiniPlayer> {
  double _dragDx = 0.0;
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
    final radius = tokens.radiusLg;
    final spatial = LirveloMotionSpec.of(context).spatialMotionEnabled;

    return GestureDetector(
      key: const Key('floating_mini_player_bar'),
      behavior: HitTestBehavior.opaque,
      onTap: widget.onOpen,
      onHorizontalDragStart: (_) => _dragDx = 0.0,
      onHorizontalDragUpdate: (details) {
        setState(() {
          _dragDx += details.delta.dx;
        });
      },
      onHorizontalDragCancel: () {
        if (_dragDx != 0.0) {
          setState(() => _dragDx = 0.0);
        }
      },
      onHorizontalDragEnd: (details) {
        final dx = _dragDx;
        final velocity = details.primaryVelocity ?? 0.0;
        if (_dragDx != 0.0) {
          setState(() => _dragDx = 0.0);
        }
        if (dx < -42 || velocity < -180) {
          HapticFeedback.selectionClick();
          controller.next();
        } else if (dx > 42 || velocity > 180) {
          HapticFeedback.selectionClick();
          controller.previous();
        }
      },
      child: RepaintBoundary(
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          decoration: BoxDecoration(
            color: Color.alphaBlend(
              tokens.surfaceColor,
              tokens.backgroundColor,
            ),
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(
              color: tokens.borderColor.withValues(alpha: 0.72),
              width: 0.75,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(
                  alpha: tokens.isLight ? 0.06 : 0.16,
                ),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: ClipRRect(
            key: widget.dockAnchor,
            borderRadius: BorderRadius.circular(radius),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: radius),
                  child: const RepaintBoundary(
                    child: _MiniPlayerProgressLine(),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Transform.translate(
                          offset: Offset(
                            spatial ? (_dragDx * 0.25).clamp(-24.0, 24.0) : 0,
                            0,
                          ),
                          child: Row(
                            children: [
                              if (widget.artworkAnchor != null)
                                SizedBox.square(
                                  key: widget.artworkAnchor,
                                  dimension: 44,
                                )
                              else
                                ArtworkThumbnail(
                                  cacheRevision:
                                      track?.fileModified.toInt() ?? 0,
                                  coverPath: track?.coverPath,
                                  size: 44,
                                  tokens: tokens,
                                  radius: tokens.radiusSm,
                                  cacheWidth: 96,
                                ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                        fontSize: 14,
                                        letterSpacing: -0.1,
                                        color: tokens.textColor,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      artist,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: tokens.subtextColor,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      SizedBox(
                        width: 36,
                        height: 36,
                        child: IconButton(
                          padding: EdgeInsets.zero,
                          iconSize: 22,
                          icon: Icon(
                            Icons.skip_previous_rounded,
                            color: tokens.textColor,
                          ),
                          onPressed: () {
                            HapticFeedback.lightImpact();
                            controller.previous();
                          },
                          tooltip: strings.tooltipPrevious,
                        ),
                      ),
                      SizedBox(
                        width: 38,
                        height: 38,
                        child: isLoading
                            ? Padding(
                                padding: const EdgeInsets.all(9),
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: tokens.accentColor,
                                ),
                              )
                            : PlaybackMotion(
                                child: IconButton(
                                  padding: EdgeInsets.zero,
                                  iconSize: 26,
                                  icon: PlayPauseIcon(
                                    playing: isPlaying,
                                    color: tokens.accentColor,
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
                      SizedBox(
                        width: 36,
                        height: 36,
                        child: IconButton(
                          padding: EdgeInsets.zero,
                          iconSize: 22,
                          icon: Icon(
                            Icons.skip_next_rounded,
                            color: tokens.textColor,
                          ),
                          onPressed: () {
                            HapticFeedback.lightImpact();
                            controller.next();
                          },
                          tooltip: strings.tooltipNext,
                        ),
                      ),
                    ],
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

class _MiniPlayerProgressLine extends ConsumerWidget {
  const _MiniPlayerProgressLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isForeground = ref.watch(appForegroundProvider);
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
