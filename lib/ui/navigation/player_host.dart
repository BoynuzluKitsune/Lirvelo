import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/mini_player/floating_mini_player.dart';
import 'package:lirvelo/ui/now_playing/now_playing_screen.dart';

class PlayerHost extends ConsumerStatefulWidget {
  const PlayerHost({
    super.key,
    required this.shellBuilder,
    required this.shellCanPop,
    required this.onShellBack,
  });

  final Widget Function(Widget mini) shellBuilder;
  final bool shellCanPop;
  final VoidCallback onShellBack;

  @override
  ConsumerState<PlayerHost> createState() => _PlayerHostState();
}

class _PlayerHostState extends ConsumerState<PlayerHost>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _stack = GlobalKey();
  final _dock = GlobalKey();
  final _miniArt = GlobalKey();
  final _fullArt = GlobalKey();
  final _artworkLayout = ValueNotifier(0);
  late final _progress = AnimationController(
    vsync: this,
    animationBehavior: LirveloMotionSpec.animationBehavior,
  );
  LirveloMotionSpec _motion = const LirveloMotionSpec(
    speed: AnimationSpeed.normal,
  );
  int _generation = 0;
  bool _dragging = false;
  int? _heldPointer;
  bool _back = false;
  double _dragStartTarget = 0;
  double _target = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ref.listenManual(widgetOpenNowPlayingProvider, (previous, next) {
      if (next == 0 || previous == next) return;
      void open() {
        if (!mounted) return;
        final route = ModalRoute.of(context);
        if (route == null) return;
        Navigator.of(context).popUntil((r) => r == route || r.isFirst);
        _settle(1);
      }

      if (previous == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => open());
      } else {
        open();
      }
    }, fireImmediately: true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final previous = _motion;
    _motion = LirveloMotionSpec.of(context);
    if (_motion.speed == AnimationSpeed.off) {
      _interrupt();
      _progress.value = _target;
    } else if (_progress.isAnimating &&
        (previous.spatialMotionEnabled != _motion.spatialMotionEnabled ||
            previous.speed != _motion.speed)) {
      _settle(_target);
    }
  }

  @override
  void didChangeMetrics() {
    // The keyboard can relayout the artwork slots without resizing the host.
    // Invalidate Flow's paint so it reads the new slots after layout.
    _artworkLayout.value++;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _artworkLayout.dispose();
    _progress.dispose();
    super.dispose();
  }

  void _interrupt() {
    _generation++;
    _progress.stop();
  }

  Future<void> _settle(double target, {double? velocity}) async {
    _interrupt();
    _target = target;
    _heldPointer = null;
    _dragging = _back = false;
    final generation = _generation;
    if (_motion.speed == AnimationSpeed.off || _progress.value == target) {
      _progress.value = target;
      return;
    }
    final spring = target == 1
        ? _motion.springContainer
        : _motion.springDismiss;
    try {
      if (velocity != null && spring != null) {
        await _progress
            .animateWith(
              SpringSimulation(
                spring,
                _progress.value,
                target,
                velocity,
                tolerance: const Tolerance(distance: .001, velocity: .01),
              ),
            )
            .orCancel;
      } else {
        final duration = _motion.durationContainer;
        await _progress
            .animateTo(
              target,
              duration: _motion.spatialMotionEnabled
                  ? duration
                  : _motion.reducedDissolve(duration),
              curve: !_motion.spatialMotionEnabled
                  ? Curves.linear
                  : target == 1
                  ? LirveloMotionSpec.curveEnter
                  : LirveloMotionSpec.curveStandard,
            )
            .orCancel;
      }
      if (mounted && generation == _generation) _progress.value = target;
    } on TickerCanceled {
      // A newer gesture, target, or disposal owns the controller.
    }
  }

  Rect? _bounds(GlobalKey key) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    final root = _stack.currentContext?.findRenderObject() as RenderBox?;
    if (root == null || box == null || !box.hasSize || !box.attached) {
      return null;
    }
    return MatrixUtils.transformRect(
      box.getTransformTo(root),
      Offset.zero & box.size,
    );
  }

  double get _travel {
    final dock = _bounds(_dock);
    final root = _stack.currentContext!.size!;
    // SafeArea has already positioned the dock. The expanded container fills
    // the host, including the system insets.
    final center = root.height / 2;
    return math.max(1, (dock?.center.dy ?? root.height) - center);
  }

  void _start(DragStartDetails details) {
    if (_back) return;
    _heldPointer = null;
    _interrupt();
    _offDragProgress = 0;
    _dragStartTarget = _target;
    _dragging = true;
  }

  double _offDragProgress = 0;
  void _update(DragUpdateDetails details) {
    if (!_dragging) return;
    final delta = -details.delta.dy / _travel;
    if (_motion.speed == AnimationSpeed.off) {
      _offDragProgress = (_offDragProgress + delta).clamp(-1, 1);
    } else {
      _progress.value = (_progress.value + delta).clamp(0, 1);
    }
  }

  void _end(DragEndDetails details) {
    if (!_dragging) return;
    final velocity = -details.velocity.pixelsPerSecond.dy / _travel;
    final p = (_progress.value + _offDragProgress).clamp(0.0, 1.0);
    _offDragProgress = 0;
    _settle(
      LirveloMotionSpec.resolvePlayerTarget(p, velocity),
      velocity: velocity,
    );
  }

  void _cancel() {
    if (!_dragging) return;
    _offDragProgress = 0;
    _settle(_dragStartTarget, velocity: 0);
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent event) {
    if (_progress.value <= 0 ||
        ModalRoute.of(context)?.isCurrent != true ||
        _dragging ||
        _heldPointer != null ||
        event.isButtonEvent) {
      return false;
    }
    _interrupt();
    _back = true;
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent event) {
    if (_back && _motion.speed != AnimationSpeed.off) {
      _progress.value = (1 - event.progress).clamp(0, 1);
    }
  }

  @override
  void handleCommitBackGesture() {
    if (_back) _settle(0, velocity: 0);
  }

  @override
  void handleCancelBackGesture() {
    if (_back) _settle(1, velocity: 0);
  }

  void _releaseHold(PointerEvent event) {
    if (_heldPointer == event.pointer) _settle(_target, velocity: 0);
  }

  Widget _gesture(Widget child) => Listener(
    onPointerDown: (event) {
      if (_progress.isAnimating && _heldPointer == null) {
        _interrupt();
        _heldPointer = event.pointer;
      }
    },
    onPointerUp: _releaseHold,
    onPointerCancel: _releaseHold,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      dragStartBehavior: DragStartBehavior.down,
      onVerticalDragStart: _start,
      onVerticalDragUpdate: _update,
      onVerticalDragEnd: _end,
      onVerticalDragCancel: _cancel,
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final track = ref.watch(
      playbackControllerProvider.select((s) => s.value?.currentTrack),
    );
    final tokens = LirveloThemeTokens.of(context);
    final mini = AnimatedBuilder(
      animation: _progress,
      child: _gesture(
        FloatingMiniPlayer(
          dockAnchor: _dock,
          artworkAnchor: _miniArt,
          onOpen: () => _settle(1),
        ),
      ),
      builder: (_, child) => Opacity(
        opacity:
            1 -
            (_motion.spatialMotionEnabled
                ? const Interval(.15, .50).transform(_progress.value)
                : _progress.value),
        child: child,
      ),
    );
    final screen = RepaintBoundary(
      child: NowPlayingScreen(
        onClose: () => _settle(0),
        onArtworkLayoutChanged: () => _artworkLayout.value++,
        artworkAnchor: _fullArt,
        onDragStart: _start,
        onDragUpdate: _update,
        onDragEnd: _end,
        onDragCancel: _cancel,
      ),
    );
    final shell = widget.shellBuilder(mini);
    final art = PlayerArtwork(
      coverPath: track?.coverPath,
      cacheRevision: track?.fileModified.toInt() ?? 0,
      size: 320,
      tokens: tokens,
      cacheWidth: 720,
      radius: 0,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final full = Offset.zero & constraints.biggest;
        return AnimatedBuilder(
          animation: _progress,
          child: screen,
          builder: (context, child) {
            final p = _progress.value;
            final active =
                p > 0 || _back || (_dragging && _dragStartTarget == 1);
            final spatial = _motion.spatialMotionEnabled;
            final dock =
                _bounds(_dock) ?? Rect.fromLTWH(0, full.bottom, full.width, 0);
            final container = spatial ? Rect.lerp(dock, full, p)! : full;
            final surfaceRadius = spatial ? tokens.radiusLg * (1 - p) : 0.0;
            final opacity = spatial ? const Interval(.30, .85).transform(p) : p;
            return PopScope(
              canPop: !active && widget.shellCanPop,
              onPopInvokedWithResult: (didPop, _) {
                if (didPop || ModalRoute.of(context)?.isCurrent != true) return;
                if (active) {
                  _settle(0);
                } else {
                  widget.onShellBack();
                }
              },
              child: Stack(
                key: _stack,
                fit: StackFit.expand,
                children: [
                  ExcludeSemantics(
                    excluding: active,
                    child: IgnorePointer(ignoring: active, child: shell),
                  ),
                  if (active) ...[
                    ColoredBox(
                      color: Colors.black.withValues(
                        alpha:
                            .24 *
                            (spatial ? const Interval(0, .15).transform(p) : p),
                      ),
                    ),
                    Positioned.fromRect(
                      key: const Key('player_host_surface'),
                      rect: container,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: tokens.backgroundColor.withValues(alpha: p),
                          borderRadius: BorderRadius.circular(surfaceRadius),
                        ),
                      ),
                    ),
                  ],
                  if (active)
                    _gesture(
                      ExcludeSemantics(
                        excluding: opacity < 1,
                        child: IgnorePointer(
                          ignoring: opacity < 1,
                          child: ClipRRect(
                            clipper: _PlayerClip(container, surfaceRadius),
                            child: Opacity(
                              opacity: opacity,
                              child: Transform.translate(
                                offset: Offset(
                                  0,
                                  spatial ? 14 * (1 - opacity) : 0,
                                ),
                                child: child,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  Positioned.fill(
                    child: IgnorePointer(
                      child: ExcludeSemantics(
                        child: Flow(
                          delegate: _ArtworkFlow(
                            repaint: _artworkLayout,
                            mini: () => _bounds(_miniArt),
                            full: () => _bounds(_fullArt),
                            progress: p,
                            spatial: spatial,
                          ),
                          children: [
                            ClipRRect(
                              key: const Key('persistent_player_artwork'),
                              clipper: _ArtworkClip(
                                reclip: _artworkLayout,
                                mini: () => _bounds(_miniArt),
                                full: () => _bounds(_fullArt),
                                progress: p,
                                spatial: spatial,
                                smallRadius: tokens.radiusSm,
                                largeRadius: tokens.radiusLg,
                              ),
                              child: art,
                            ),
                            // Two stationary paint locations for the reduced dissolve share
                            // one thumbnail configuration and the same cached image stream.
                            if (!spatial && p > 0 && p < 1)
                              ClipRRect(
                                clipper: _ArtworkClip(
                                  reclip: _artworkLayout,
                                  mini: () => _bounds(_miniArt),
                                  full: () => null,
                                  progress: 0,
                                  spatial: false,
                                  smallRadius: tokens.radiusSm,
                                  largeRadius: tokens.radiusLg,
                                ),
                                child: art,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _PlayerClip extends CustomClipper<RRect> {
  const _PlayerClip(this.rect, this.radius);
  final Rect rect;
  final double radius;

  @override
  RRect getClip(Size size) => RRect.fromRectXY(rect, radius, radius);

  @override
  bool shouldReclip(_PlayerClip oldClipper) =>
      oldClipper.rect != rect || oldClipper.radius != radius;
}

class _ArtworkClip extends CustomClipper<RRect> {
  const _ArtworkClip({
    required super.reclip,
    required this.mini,
    required this.full,
    required this.progress,
    required this.spatial,
    required this.smallRadius,
    required this.largeRadius,
  });

  final Rect? Function() mini, full;
  final double progress;
  final bool spatial;
  final double smallRadius, largeRadius;

  @override
  RRect getClip(Size size) {
    final from = mini();
    final to = progress > 0 ? full() : null;
    final t = to == null || to.isEmpty ? 0.0 : (spatial ? progress : 1.0);
    final destination = Rect.lerp(from ?? to, to ?? from, t);
    final radius = smallRadius + (largeRadius - smallRadius) * t;
    // Flow scales this fixed-size texture after clipping it. Convert the
    // desired logical radius into the texture's coordinate space.
    final width = destination?.width ?? 0;
    final scale = width > 0 ? size.width / width : 1.0;
    return RRect.fromRectXY(Offset.zero & size, radius * scale, radius * scale);
  }

  @override
  bool shouldReclip(_ArtworkClip oldClipper) => true;
}

/// Reads the slots after layout so safe areas, lyrics, and rotation are reflected
/// in the same painted frame. The artwork itself keeps fixed decode constraints.
class _ArtworkFlow extends FlowDelegate {
  const _ArtworkFlow({
    required super.repaint,
    required this.mini,
    required this.full,
    required this.progress,
    required this.spatial,
  });
  final Rect? Function() mini, full;
  final double progress;
  final bool spatial;
  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      BoxConstraints.tight(const Size.square(320));

  @override
  void paintChildren(FlowPaintingContext context) {
    final from = mini();
    final to = progress > 0 ? full() : null;
    void paint(int i, Rect rect, double opacity) {
      context.paintChild(
        i,
        opacity: opacity,
        transform: Matrix4.identity()
          ..translateByDouble(rect.left, rect.top, 0, 1)
          ..scaleByDouble(rect.width / 320, rect.height / 320, 1, 1),
      );
    }

    if (progress == 0) {
      if (from != null && !from.isEmpty) paint(0, from, 1);
    } else if (to == null || to.isEmpty) {
      if (from != null) paint(0, from, 1 - progress);
    } else if (spatial) {
      paint(0, Rect.lerp(from ?? to, to, progress)!, 1);
    } else {
      paint(0, to, progress);
      if (context.childCount > 1 && from != null) paint(1, from, 1 - progress);
    }
  }

  @override
  bool shouldRepaint(_ArtworkFlow oldDelegate) => true;
}
