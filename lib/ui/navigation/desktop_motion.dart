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
  });
  final bool visible;
  final bool docked;
  final bool vertical;
  final Widget Function(double, Widget)? flight;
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

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motion = LirveloMotionSpec.of(context);
    _controller.duration = _motion.fadeDuration(
      widget.vertical ? _motion.durationContainer : _motion.durationContent,
    );
    _controller.reverseDuration = _motion.controlFade;
    if (_controller.duration == Duration.zero ||
        _controller.reverseDuration == Duration.zero) {
      _controller.value = widget.visible ? 1 : 0;
    }
  }

  @override
  void didUpdateWidget(DesktopReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible != oldWidget.visible) {
      if (widget.visible) {
        if (_controller.duration == Duration.zero) {
          _controller.value = 1;
        } else {
          _controller.forward();
        }
      } else {
        if (_controller.reverseDuration == Duration.zero ||
            !TickerMode.valuesOf(context).enabled) {
          _controller.value = 0;
        } else {
          _controller.reverse();
        }
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        if (_controller.isDismissed && !widget.visible) {
          return const SizedBox.shrink();
        }
        final t = LirveloMotionSpec.curveStandard
            .transform(_controller.value)
            .clamp(0.0, 1.0);
        final spatial = _motion.spatialMotionEnabled;
        final body = IgnorePointer(
          ignoring: !widget.visible,
          child: ExcludeFocus(
            excluding: !widget.visible,
            child: Opacity(
              opacity: (widget.vertical && spatial
                      ? const Interval(.50, 1, curve: Curves.easeOut).transform(t)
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
        if (widget.flight != null) return widget.flight!(spatial ? t : 1, body);
        return FractionalTranslation(
          translation: !spatial
              ? Offset.zero
              : widget.vertical
              ? Offset(0, (1 - t) * .18)
              : Offset((1 - t) * .14, 0),
          child: body,
        );
      },
    );
  }
}
