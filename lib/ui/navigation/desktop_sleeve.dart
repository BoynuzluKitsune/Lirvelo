import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// A small edition of two-ink record sleeves for releases without embedded art.
/// The album name determines the print, independent of sorting and theme.
class DesktopSleeve extends StatelessWidget {
  const DesktopSleeve({
    super.key,
    required this.name,
    required this.size,
    required this.radius,
  });

  final String name;
  final double size;
  final double radius;

  static int _seed(String name) {
    var seed = 5381;
    for (final unit in name.trim().toLowerCase().codeUnits) {
      seed = (seed * 33 ^ unit) & 0x7fffffff;
    }
    return seed;
  }

  static Color spotColor(String name) {
    final editions = _SleevePrint.editions;
    return Color(
      editions[math.Random(_seed(name)).nextInt(editions.length)].$3,
    );
  }

  @override
  Widget build(BuildContext context) {
    final seed = _seed(name);
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: CustomPaint(size: Size.square(size), painter: _SleevePrint(seed)),
    );
  }
}

class _SleevePrint extends CustomPainter {
  const _SleevePrint(this.seed);
  final int seed;

  // Paper, ink, spot colour.
  static const editions = [
    (0xffefe1c2, 0xff202f40, 0xffe45d40),
    (0xff253c48, 0xff9fccc0, 0xfff8d688),
    (0xffa4bbd9, 0xff233364, 0xfff6e6c1),
    (0xff5e3645, 0xffe99179, 0xfffbd7a3),
    (0xffe7bf63, 0xff37312b, 0xfffaedd3),
    (0xffccd1a1, 0xff2a5047, 0xffd76a43),
    (0xffbcb0cf, 0xff463853, 0xfffee1b3),
    (0xffcc6149, 0xff372635, 0xffffd5a9),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final random = math.Random(seed);
    final (paper, ink, spot) = editions[random.nextInt(editions.length)];
    final pen = Paint()..color = Color(paper);
    canvas.save();
    canvas.scale(size.width / 100, size.height / 100);
    canvas.drawRect(const Rect.fromLTWH(0, 0, 100, 100), pen);
    final delta = random.nextDouble() * 18;
    final count = size.width < 70 ? 6 : 13;
    final step = 66 / count;
    switch (random.nextInt(4)) {
      case 0:
        canvas.drawCircle(Offset(64 - delta, 38), 29, pen..color = Color(spot));
        pen
          ..color = Color(ink)
          ..style = PaintingStyle.stroke
          ..strokeWidth = step * .64;
        for (var i = 0; i < count; i++) {
          final y = 38 + step * i;
          canvas.drawPath(
            Path()
              ..moveTo(-5, y - 18)
              ..cubicTo(25, y + 48, 61, y - 46, 110, y + 4),
            pen,
          );
        }
      case 1:
        canvas.drawRect(
          Rect.fromLTWH(0, 50 + delta, 100, 60),
          pen..color = Color(spot),
        );
        canvas.translate(50, 50);
        canvas.rotate(-.52);
        pen
          ..color = Color(ink)
          ..style = PaintingStyle.stroke
          ..strokeWidth = step * .36;
        for (var i = 0; i < count; i++) {
          final r = 5 + i * step * .55;
          canvas.drawPath(
            Path()
              ..moveTo(-r, 85)
              ..lineTo(-r, -6)
              ..arcToPoint(Offset(r, -6), radius: Radius.circular(r))
              ..lineTo(r, 85),
            pen,
          );
        }
      case 2:
        canvas.drawCircle(Offset(72 - delta, 28), 18, pen..color = Color(spot));
        pen
          ..color = Color(ink)
          ..style = PaintingStyle.stroke
          ..strokeWidth = step * .54;
        for (var i = 0; i < count; i++) {
          canvas.drawCircle(const Offset(28, 86), 10 + i * step, pen);
        }
      default:
        canvas.translate(50, 50);
        canvas.rotate(delta / 20);
        pen.color = Color(ink);
        for (var i = 0; i < count; i++) {
          canvas.rotate(math.pi * 2 / count);
          canvas.drawOval(Rect.fromLTWH(-step * .9, -60, step * 1.8, 54), pen);
        }
        canvas.drawCircle(Offset.zero, 15, pen..color = Color(spot));
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SleevePrint oldDelegate) => seed != oldDelegate.seed;
}
