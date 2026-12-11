import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';

/// Retargets from the displayed value using the app's timing policy.
class MotionTween<T extends Object> extends ImplicitlyAnimatedWidget {
  const MotionTween({
    super.key,
    required super.duration,
    super.curve,
    required this.tween,
    required this.builder,
    this.child,
  });

  final Tween<T> tween;
  final ValueWidgetBuilder<T> builder;
  final Widget? child;

  @override
  ImplicitlyAnimatedWidgetState<MotionTween<T>> createState() =>
      _MotionTweenState<T>();
}

class _MotionTweenState<T extends Object>
    extends AnimatedWidgetBaseState<MotionTween<T>> {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
    animationBehavior: LirveloMotionSpec.animationBehavior,
  );

  @override
  AnimationController get controller => _controller;

  Tween<T>? _tween;

  @override
  void forEachTween(TweenVisitor<dynamic> visitor) {
    _tween = visitor(_tween, widget.tween.end, (dynamic value) {
      widget.tween.begin = value as T;
      return widget.tween;
    }) as Tween<T>?;
  }

  @override
  void didUpdateWidget(MotionTween<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.duration == Duration.zero) controller.value = 1;
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _tween!.evaluate(animation), widget.child);
}

/// Interpolates selection decoration without shortening accessibility dissolves.
class MotionSelectionSurface extends StatelessWidget {
  const MotionSelectionSurface({
    super.key,
    required this.decoration,
    this.padding,
    this.alignment,
    this.width,
    this.height,
    this.child,
  });

  final BoxDecoration decoration;
  final EdgeInsetsGeometry? padding;
  final AlignmentGeometry? alignment;
  final double? width;
  final double? height;
  final Widget? child;

  @override
  Widget build(BuildContext context) => MotionTween<BoxDecoration>(
    duration: LirveloMotionSpec.of(context).fastFade,
    curve: LirveloMotionSpec.curveStandard,
    tween: _BoxDecorationTween(end: decoration),
    child: child,
    builder: (_, value, child) => Container(
      decoration: value,
      padding: padding,
      alignment: alignment,
      width: width,
      height: height,
      child: child,
    ),
  );
}

class _BoxDecorationTween extends Tween<BoxDecoration> {
  _BoxDecorationTween({required super.end});

  @override
  BoxDecoration lerp(double t) => BoxDecoration.lerp(begin, end, t)!;
}
