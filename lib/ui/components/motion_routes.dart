import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';

mixin _PreserveMotion<T> on TransitionRoute<T> {
  @override
  AnimationController createAnimationController() => AnimationController(
    vsync: navigator!,
    duration: transitionDuration,
    reverseDuration: reverseTransitionDuration,
    animationBehavior: LirveloMotionSpec.animationBehavior,
  );
}

class MotionMaterialPageRoute<T> extends MaterialPageRoute<T>
    with _PreserveMotion<T> {
  MotionMaterialPageRoute({required super.builder});
}

Future<T?> showMotionDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  return navigator.push(
    _MotionDialogRoute<T>(
      context: context,
      builder: builder,
      animationStyle: LirveloMotionSpec.of(context).dialogStyle,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierColor:
          DialogTheme.of(context).barrierColor ??
          Theme.of(context).dialogTheme.barrierColor ??
          Colors.black54,
    ),
  );
}

class _MotionDialogRoute<T> extends DialogRoute<T> with _PreserveMotion<T> {
  _MotionDialogRoute({
    required super.context,
    required super.builder,
    required super.animationStyle,
    required super.themes,
    required super.barrierColor,
  }) : super(traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop);
}
