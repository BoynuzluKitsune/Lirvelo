import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';

Future<T?> showMotionBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  bool useSafeArea = false,
  bool? showDragHandle,
  bool enableDrag = true,
  bool isDismissible = true,
  Color? backgroundColor,
  ShapeBorder? shape,
}) {
  final motion = LirveloMotionSpec.of(context);
  final navigator = Navigator.of(context, rootNavigator: true);
  final labels = MaterialLocalizations.of(context);
  final duration = motion.fadeDuration(motion.durationContainer);
  return navigator.push(
    _MotionSheetRoute<T>(
      motion: motion,
      builder: (context) {
        final theme = Theme.of(context);
        final sheetTheme = theme.bottomSheetTheme;
        final handle =
            showDragHandle ?? (enableDrag && sheetTheme.showDragHandle == true);
        return _SheetDrag(
          motion: motion,
          enabled: enableDrag || handle,
          showHandle: handle,
          color:
              backgroundColor ??
              sheetTheme.modalBackgroundColor ??
              sheetTheme.backgroundColor ??
              theme.colorScheme.surfaceContainerLow,
          shape:
              shape ??
              sheetTheme.shape ??
              const RoundedRectangleBorder(
                borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
              ),
          child: Builder(builder: builder),
        );
      },
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      barrierLabel: labels.scrimLabel,
      barrierOnTapHint: labels.scrimOnTapHint(labels.bottomSheetLabel),
      modalBarrierColor: Theme.of(context).bottomSheetTheme.modalBarrierColor,
      isScrollControlled: isScrollControlled,
      useSafeArea: useSafeArea,
      showDragHandle: false,
      enableDrag: false,
      isDismissible: isDismissible,
      backgroundColor: Colors.transparent,
      sheetAnimationStyle: AnimationStyle(
        duration: duration,
        reverseDuration: duration,
        curve: motion.reduceMotion
            ? const Threshold(0)
            : LirveloMotionSpec.curveEnter,
        reverseCurve: motion.reduceMotion
            ? const Threshold(0)
            : LirveloMotionSpec.curveEnter,
      ),
    ),
  );
}

class _SheetDrag extends StatefulWidget {
  const _SheetDrag({
    required this.motion,
    required this.enabled,
    required this.showHandle,
    required this.color,
    required this.shape,
    required this.child,
  });

  final LirveloMotionSpec motion;
  final bool enabled;
  final bool showHandle;
  final Color color;
  final ShapeBorder shape;
  final Widget child;

  @override
  State<_SheetDrag> createState() => _SheetDragState();
}

class _SheetDragState extends State<_SheetDrag>
    with SingleTickerProviderStateMixin {
  late final _offset = AnimationController.unbounded(
    vsync: this,
    animationBehavior: LirveloMotionSpec.animationBehavior,
  );
  int? _pointer;
  VelocityTracker? _velocity;
  bool _scrollDragging = false;
  bool _closing = false;

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  void _move(double delta) {
    if (_closing) return;
    _offset.value = math.max(0, _offset.value + delta);
  }

  // Scrollables keep their own recognizer (including any reorder handles).
  // Transfer only the part that would pull past the leading scroll boundary.
  double _consumeScrollDrag(ScrollMetrics position, double delta) {
    if (_pointer == null ||
        _closing ||
        position.axisDirection != AxisDirection.down) {
      return delta;
    }
    final consumed = delta > 0
        ? math.max(0.0, delta - (position.pixels - position.minScrollExtent))
        : math.max(delta, -_offset.value);
    if (consumed != 0) {
      _scrollDragging = true;
      _move(consumed);
    }
    return delta - consumed;
  }

  void _finish(double velocity) {
    if (_closing || _offset.value == 0) return;
    final route = ModalRoute.of(context);
    final distance = math.min(120.0, (context.size?.height ?? 0) * 0.4);
    if (route?.isCurrent == true &&
        route?.popDisposition == RoutePopDisposition.pop &&
        (_offset.value >= distance ||
            (_offset.value >= 18 && velocity >= 700))) {
      _closing = true;
      Navigator.of(context).pop();
    } else {
      final duration = widget.motion.spatialMotionEnabled
          ? widget.motion.durationControl
          : Duration.zero;
      _offset.animateTo(
        0,
        duration: duration,
        curve: LirveloMotionSpec.curveStandard,
      );
    }
  }

  void _release(PointerEvent event, {required bool cancelled}) {
    if (_pointer != event.pointer) return;
    final velocity = _velocity?.getVelocity().pixelsPerSecond.dy ?? 0;
    _pointer = null;
    _velocity = null;
    if (_scrollDragging) {
      _scrollDragging = false;
      if (cancelled) {
        _offset.value = 0;
      } else {
        _finish(velocity);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final content = widget.showHandle
        ? Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: 24,
                child: Center(
                  child: Container(
                    width: 32,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ),
              Flexible(child: widget.child),
            ],
          )
        : widget.child;
    final child = Material(
      color: widget.color,
      shape: widget.shape,
      child: content,
    );
    if (!widget.enabled) return child;
    final behavior = ScrollConfiguration.of(context);
    return Listener(
      onPointerDown: (event) {
        if (_pointer != null || _closing) return;
        _pointer = event.pointer;
        _velocity = VelocityTracker.withKind(event.kind)
          ..addPosition(event.timeStamp, event.position);
      },
      onPointerMove: (event) {
        if (_pointer == event.pointer) {
          _velocity?.addPosition(event.timeStamp, event.position);
        }
      },
      onPointerUp: (event) => _release(event, cancelled: false),
      onPointerCancel: (event) => _release(event, cancelled: true),
      child: AnimatedBuilder(
        animation: _offset,
        builder: (_, child) =>
            Transform.translate(offset: Offset(0, _offset.value), child: child),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onVerticalDragUpdate: (details) => _move(details.delta.dy),
          onVerticalDragEnd: (details) => _finish(details.primaryVelocity ?? 0),
          onVerticalDragCancel: () => _offset.value = 0,
          child: ScrollConfiguration(
            behavior: behavior.copyWith(
              physics: _SheetScrollPhysics(
                consume: _consumeScrollDrag,
                parent: const AlwaysScrollableScrollPhysics(
                  parent: ClampingScrollPhysics(),
                ),
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _SheetScrollPhysics extends ScrollPhysics {
  const _SheetScrollPhysics({required this.consume, super.parent});

  final double Function(ScrollMetrics, double) consume;

  @override
  _SheetScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _SheetScrollPhysics(consume: consume, parent: buildParent(ancestor));

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    final remaining = consume(position, offset);
    return remaining == 0
        ? 0
        : super.applyPhysicsToUserOffset(position, remaining);
  }
}

class _MotionSheetRoute<T> extends ModalBottomSheetRoute<T> {
  _MotionSheetRoute({
    required this.motion,
    required super.builder,
    required super.isScrollControlled,
    super.capturedThemes,
    super.barrierLabel,
    super.barrierOnTapHint,
    super.modalBarrierColor,
    super.useSafeArea,
    super.showDragHandle,
    super.enableDrag,
    super.isDismissible,
    super.backgroundColor,
    super.shape,
    super.sheetAnimationStyle,
  });

  final LirveloMotionSpec motion;

  @override
  AnimationController createAnimationController() => AnimationController(
    vsync: navigator!,
    duration: transitionDuration,
    reverseDuration: reverseTransitionDuration,
    animationBehavior: LirveloMotionSpec.animationBehavior,
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return motion.reduceMotion
        ? FadeTransition(opacity: animation, child: child)
        : child;
  }
}
