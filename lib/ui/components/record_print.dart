import 'package:material_ui/material_ui.dart';

/// Printed grooves and centre label shared by the player and collection.
class RecordPrint extends StatelessWidget {
  const RecordPrint({
    super.key,
    required this.size,
    required this.label,
    this.child,
  });
  final double size;
  final Color label;
  final Widget? child;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(
      painter: _Grooves(label),
      child: Center(child: child),
    ),
  );
}

class _Grooves extends CustomPainter {
  const _Grooves(this.label);
  final Color label;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    final ink = Paint()
      ..shader = const SweepGradient(
        colors: [
          Color(0xff14151b),
          Color(0xff44454c),
          Color(0xff111218),
          Color(0xff14151b),
          Color(0xff44454c),
          Color(0xff111218),
          Color(0xff14151b),
        ],
        stops: [0, .14, .23, .5, .64, .73, 1],
      ).createShader(Offset.zero & size);
    canvas.drawCircle(center, radius, ink);
    ink
      ..shader = null
      ..style = PaintingStyle.stroke
      ..strokeWidth = .8;
    final bands = radius > 55 ? 24 : 6;
    for (var i = 0; i < bands; i++) {
      ink.color = i % 6 == 0
          ? const Color(0x45ffffff)
          : const Color(0x20ffffff);
      canvas.drawCircle(center, radius * (.985 - .54 * i / bands), ink);
    }
    ink
      ..style = PaintingStyle.fill
      ..color = label;
    canvas.drawCircle(center, radius * .44, ink);
  }

  @override
  bool shouldRepaint(_Grooves oldDelegate) => oldDelegate.label != label;
}
