import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';

/// Keep keyboard and pointer feedback local to one item of a virtual list.
class DesktopHover extends StatefulWidget {
  const DesktopHover({super.key, required this.builder, this.lift = false});
  final Widget Function(BuildContext, bool) builder;
  final bool lift;

  @override
  State<DesktopHover> createState() => _DesktopHoverState();
}

class _DesktopHoverState extends State<DesktopHover> {
  bool _hover = false;
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final active = _hover || _focus;
    final motion = LirveloMotionSpec.of(context);
    final child = widget.builder(context, active);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Focus(
        canRequestFocus: false,
        onFocusChange: (value) => setState(() => _focus = value),
        child: widget.lift
            ? AnimatedSlide(
                duration: motion.spatialMotionEnabled
                    ? motion.durationControl
                    : Duration.zero,
                curve: LirveloMotionSpec.curveEnter,
                offset: active && motion.spatialMotionEnabled
                    ? const Offset(0, -0.012)
                    : Offset.zero,
                child: child,
              )
            : child,
      ),
    );
  }
}
