import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';

/// Stagger only the initial visible items. Never delay a row reached by scrolling.
class DesktopEntrance extends StatelessWidget {
  const DesktopEntrance({
    super.key,
    required this.child,
    this.index = 0,
    this.offset = 12,
  });
  final Widget child;
  final int index;
  final double offset;

  @override
  Widget build(BuildContext context) {
    final spec = LirveloMotionSpec.of(context);
    final delay = spec.staggerMicro * index.clamp(0, 8);
    final duration = spec.fadeDuration(spec.durationContent) + delay;
    if (duration == Duration.zero || index >= 12) return child;
    final start = delay.inMicroseconds / duration.inMicroseconds;
    return TweenAnimationBuilder<double>(
      duration: duration,
      curve: Interval(start, 1, curve: LirveloMotionSpec.curveEnter),
      tween: Tween(begin: 0, end: 1),
      child: child,
      builder: (_, t, child) => Transform.translate(
        offset: Offset(0, spec.spatialMotionEnabled ? (1 - t) * offset : 0),
        child: Opacity(opacity: .18 + .82 * t, child: child),
      ),
    );
  }
}

/// Reverse the same timeline on quick toggles. Keep the child mounted until
/// dismissal so playback, scroll position and keyboard focus survive reversal.
class DesktopReveal extends StatefulWidget {
  const DesktopReveal({
    super.key,
    required this.visible,
    required this.child,
    this.docked = false,
    this.vertical = false,
    this.flight,
    this.onFullyVisibleChanged,
  });
  final bool visible;
  final bool docked;
  final bool vertical;
  final Widget Function(double, Widget)? flight;
  final ValueChanged<bool>? onFullyVisibleChanged;
  final Widget child;

  @override
  State<DesktopReveal> createState() => _DesktopRevealState();
}

class _DesktopRevealState extends State<DesktopReveal>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    value: widget.visible ? 1 : 0,
    animationBehavior: LirveloMotionSpec.animationBehavior,
  );
  late LirveloMotionSpec _motion;
  bool _lastReportedFullyVisible = false;

  late bool _wasDismissed = !widget.visible && _controller.isDismissed;

  @override
  void initState() {
    super.initState();
    _lastReportedFullyVisible = widget.visible && _controller.isCompleted;
    _controller.addStatusListener(_handleStatusChanged);
  }

  void _handleStatusChanged(AnimationStatus status) {
    final dismissed = status == AnimationStatus.dismissed;
    if (dismissed != _wasDismissed) {
      _wasDismissed = dismissed;
      if (mounted) setState(() {});
    }
    _syncFullyVisible();
  }

  void _syncFullyVisible() {
    final settled = widget.visible && _controller.isCompleted;
    if (settled == _lastReportedFullyVisible) return;
    _lastReportedFullyVisible = settled;
    final callback = widget.onFullyVisibleChanged;
    if (callback == null) return;
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final current = widget.visible && _controller.isCompleted;
        if (current == _lastReportedFullyVisible) {
          callback(current);
        }
      });
    } else {
      callback(settled);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motion = LirveloMotionSpec.of(context);
    _controller.duration = widget.vertical
        ? _motion.playerExpansion
        : _motion.panel;
    _controller.reverseDuration = widget.vertical
        ? _motion.playerCollapse
        : _motion.panel;
    if (_controller.duration == Duration.zero ||
        _controller.reverseDuration == Duration.zero) {
      _controller.value = widget.visible ? 1 : 0;
    }
    _syncFullyVisible();
  }

  @override
  void didUpdateWidget(DesktopReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible != oldWidget.visible) {
      if (widget.visible) {
        if (_controller.duration == Duration.zero) {
          _controller.value = 1;
        } else {
          _controller.animateTo(1, curve: LirveloMotionSpec.curveStandard);
        }
      } else {
        if (_controller.reverseDuration == Duration.zero ||
            !TickerMode.valuesOf(context).enabled) {
          _controller.value = 0;
        } else {
          _controller.animateBack(0, curve: LirveloMotionSpec.curveStandard);
        }
      }
    }
    _syncFullyVisible();
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_handleStatusChanged);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.docked && widget.flight == null) {
      if (_controller.isDismissed && !widget.visible) {
        return const SizedBox.shrink();
      }
      final spatial = _motion.spatialMotionEnabled;
      final body = IgnorePointer(
        ignoring: !widget.visible,
        child: ExcludeFocus(
          excluding: !widget.visible,
          child: TickerMode(
            enabled: widget.visible,
            child: RepaintBoundary(child: widget.child),
          ),
        ),
      );
      if (!spatial) {
        return FadeTransition(opacity: _controller, child: body);
      }
      final beginOffset = widget.vertical
          ? const Offset(0, 0.18)
          : const Offset(0.14, 0);
      return FadeTransition(
        opacity: _controller,
        child: SlideTransition(
          position: _controller.drive(
            Tween<Offset>(begin: beginOffset, end: Offset.zero),
          ),
          child: body,
        ),
      );
    }
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        if (_controller.isDismissed && !widget.visible) {
          return const SizedBox.shrink();
        }
        final t = _controller.value;
        final spatial = _motion.spatialMotionEnabled;
        final body = IgnorePointer(
          ignoring: !widget.visible,
          child: ExcludeFocus(
            excluding: !widget.visible,
            child: Opacity(
              opacity:
                  (widget.vertical && spatial
                          ? const Interval(
                              .50,
                              1,
                              curve: Curves.easeOut,
                            ).transform(t)
                          : t)
                      .clamp(0.0, 1.0),
              child: child,
            ),
          ),
        );
        if (widget.docked) {
          return ClipRect(
            child: Align(
              alignment: Alignment.centerLeft,
              widthFactor: spatial ? t : 1,
              child: body,
            ),
          );
        }
        return widget.flight!(spatial ? t : 1, body);
      },
    );
  }
}

/// Read the laid-out cover only when its host changes configuration. Neither
/// the light tween nor the panel's animation ticks schedule measurements.
class DesktopArtworkLight extends StatefulWidget {
  const DesktopArtworkLight({
    super.key,
    required this.artworkKey,
    required this.lyrics,
    required this.builder,
    this.slidingPanel = false,
    this.revision,
  });

  final GlobalKey artworkKey;
  final bool lyrics;
  final bool slidingPanel;
  final Object? revision;
  final Widget Function(Alignment center) builder;

  static const inset = 28.0;
  static const gap = 24.0;
  static const splitWidth = 720.0;
  static double paneWidth(double width) => (width - gap) / 2;

  @override
  State<DesktopArtworkLight> createState() => _DesktopArtworkLightState();
}

class _DesktopArtworkLightState extends State<DesktopArtworkLight> {
  Alignment _center = const Alignment(0, -.35);
  Object? _layout;
  int _revision = 0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final size = box.biggest;
      final padding = MediaQuery.paddingOf(context);
      final layout = (
        size,
        padding,
        widget.lyrics,
        widget.artworkKey,
        widget.slidingPanel,
        widget.revision,
      );
      if (_layout != layout && !size.isEmpty) {
        _layout = layout;
        final revision = ++_revision;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || revision != _revision) return;
          final cover = widget.artworkKey.currentContext?.findRenderObject();
          final host = context.findRenderObject();
          if (cover is! RenderBox ||
              host is! RenderBox ||
              !cover.attached ||
              !cover.hasSize ||
              !host.attached) {
            return;
          }
          final point = host.globalToLocal(
            cover.localToGlobal(cover.size.center(Offset.zero)),
          );
          var x = point.dx;
          // Classic's pane is still at its old width on this frame. Target
          // the final sleeve center with the very same split as the panel.
          if (widget.slidingPanel) {
            final width =
                size.width - padding.horizontal - 2 * DesktopArtworkLight.inset;
            final split =
                widget.lyrics && width >= DesktopArtworkLight.splitWidth;
            x =
                padding.left +
                DesktopArtworkLight.inset +
                (split ? DesktopArtworkLight.paneWidth(width) : width) / 2;
          }
          final target = Alignment(
            (2 * x / size.width - 1).clamp(-1.0, 1.0),
            (2 * point.dy / size.height - 1).clamp(-1.0, 1.0),
          );
          if (target != _center) setState(() => _center = target);
        });
      }
      return RepaintBoundary(child: widget.builder(_center));
    },
  );
}
