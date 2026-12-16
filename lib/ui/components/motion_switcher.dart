import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';

/// Cross-fades keyed children on the app timeline, including rapid replacements.
class MotionSwitcher extends StatefulWidget {
  const MotionSwitcher({
    super.key,
    required this.duration,
    required this.child,
  });

  final Duration duration;
  final Widget child;

  @override
  State<MotionSwitcher> createState() => _MotionSwitcherState();
}

class _MotionSwitcherState extends State<MotionSwitcher>
    with TickerProviderStateMixin {
  final _outgoing = <AnimationController, Widget>{};
  late AnimationController _current = _controller(1);

  AnimationController _controller(double value) => AnimationController(
    vsync: this,
    value: value,
    duration: widget.duration,
    animationBehavior: LirveloMotionSpec.animationBehavior,
  );

  @override
  void didUpdateWidget(MotionSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    _current.duration = widget.duration;
    if (widget.duration == Duration.zero) {
      for (final controller in _outgoing.keys) {
        controller.dispose();
      }
      _outgoing.clear();
      _current.value = 1;
      return;
    }
    if (Widget.canUpdate(oldWidget.child, widget.child)) return;
    final previous = _current;
    _outgoing[previous] = oldWidget.child;
    previous.animateBack(0, curve: LirveloMotionSpec.curveExit).then((_) {
      if (!mounted || !_outgoing.containsKey(previous)) return;
      setState(() => _outgoing.remove(previous));
      previous.dispose();
    });
    _current = _controller(0)
      ..animateTo(1, curve: LirveloMotionSpec.curveEnter);
  }

  @override
  void dispose() {
    for (final controller in _outgoing.keys) {
      controller.dispose();
    }
    _current.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.center,
    children: [
      for (final entry in _outgoing.entries)
        IgnorePointer(
          key: ObjectKey(entry.key),
          child: FadeTransition(opacity: entry.key, child: entry.value),
        ),
      FadeTransition(
        key: ObjectKey(_current),
        opacity: _current,
        child: widget.child,
      ),
    ],
  );
}
