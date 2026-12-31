import 'dart:ui' as ui;

import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/motion_tween.dart';
import 'package:lirvelo/ui/now_playing/now_playing_scrim.dart';
import 'package:material_ui/material_ui.dart';

/// Performance-gated organic luminous aura backdrop (3D).
///
/// - Zero continuous ticker or periodic animation during steady playback/idle.
/// - Zero per-frame `BackdropFilter`: scales a cached ultra-low-res (`42x42`)
///   cover image with `FilterQuality.high` hardware bilinear filtering over a
///   multi-stop diagonal gradient and adaptive contrast veil.
/// - Animates ONLY on track/spec/image change when visible and
///   [LirveloMotionSpec.spatialMotionEnabled] is active; otherwise snaps
///   instantly (`Duration.zero`).
class AmbientMeshBackdrop extends StatelessWidget {
  const AmbientMeshBackdrop({
    super.key,
    required this.spec,
    required this.isForeground,
    this.auraImage,
    this.center,
  });

  final AmbientMeshColorSpec spec;
  final bool isForeground;
  final ui.Image? auraImage;
  final Alignment? center;

  @override
  Widget build(BuildContext context) {
    final motion = LirveloMotionSpec.of(context);
    final visible = isForeground && TickerMode.valuesOf(context).enabled;
    final duration = (!visible || !motion.spatialMotionEnabled)
        ? Duration.zero
        : motion.artworkAtmosphere;
    final highContrast = MediaQuery.highContrastOf(context);
    final target = _AmbientAuraFrame(
      spec: spec,
      currImage: highContrast || spec.deepBase == Colors.black
          ? null
          : auraImage,
      prevImage: null,
      mix: 1.0,
    );

    return RepaintBoundary(
      child: MotionTween<_AmbientAuraFrame>(
        duration: duration,
        curve: LirveloMotionSpec.curveStandard,
        tween: _AmbientAuraTween(end: target),
        builder: (_, frame, _) => MotionTween<Alignment>(
          tween: AlignmentTween(end: center ?? const Alignment(-.12, -.5)),
          duration: duration == Duration.zero ? Duration.zero : motion.panel,
          curve: LirveloMotionSpec.curveStandard,
          builder: (_, anchor, _) => CustomPaint(
            key: const Key('ambient_mesh_canvas'),
            painter: AmbientMeshPainter(
              frame.spec,
              center: anchor,
              currImage: frame.currImage,
              prevImage: frame.prevImage,
              imageMix: frame.mix,
            ),
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
  }
}

@immutable
class _AmbientAuraFrame {
  const _AmbientAuraFrame({
    required this.spec,
    required this.currImage,
    required this.prevImage,
    required this.mix,
  });

  final AmbientMeshColorSpec spec;
  final ui.Image? currImage;
  final ui.Image? prevImage;
  final double mix;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _AmbientAuraFrame &&
          other.spec == spec &&
          identical(other.currImage, currImage) &&
          identical(other.prevImage, prevImage) &&
          other.mix == mix;

  @override
  int get hashCode => Object.hash(
    spec,
    identityHashCode(currImage),
    identityHashCode(prevImage),
    mix,
  );
}

class _AmbientAuraTween extends Tween<_AmbientAuraFrame> {
  _AmbientAuraTween({required super.end});

  @override
  _AmbientAuraFrame lerp(double t) {
    final target = end ?? begin!;
    if (t >= 1.0 || begin == null) return target;
    final start = begin!;
    final changingImage = !identical(start.currImage, target.currImage);
    return _AmbientAuraFrame(
      spec: AmbientMeshColorSpec.lerp(start.spec, target.spec, t),
      prevImage: changingImage ? start.currImage : null,
      currImage: target.currImage,
      mix: changingImage ? t.clamp(0.0, 1.0) : 1.0,
    );
  }
}

class AmbientMeshPainter extends CustomPainter {
  AmbientMeshPainter(
    this.spec, {
    this.currImage,
    this.prevImage,
    this.imageMix = 1.0,
    this.center = const Alignment(-.12, -.5),
  });

  final AmbientMeshColorSpec spec;
  final ui.Image? currImage;
  final ui.Image? prevImage;
  final double imageMix;
  final Alignment center;

  @visibleForTesting
  static int paintCountForTest = 0;

  void _drawAuraImage(
    Canvas canvas,
    Rect rect,
    ui.Image image,
    double opacity,
  ) {
    if (opacity <= 0.004) return;
    final imgW = image.width.toDouble();
    final imgH = image.height.toDouble();
    if (imgW <= 0 || imgH <= 0) return;

    final fitted = applyBoxFit(BoxFit.cover, Size(imgW, imgH), rect.size);
    final src = Alignment.center.inscribe(
      fitted.source,
      Rect.fromLTWH(0, 0, imgW, imgH),
    );
    // Slight overscan smooths perimeter bilinear edge clamp across viewport.
    final dst = Rect.fromCenter(
      center: rect.center,
      width: rect.width * 1.12,
      height: rect.height * 1.12,
    );
    final alpha = (0.12 * opacity).clamp(0.0, 0.12);
    final paint = Paint()
      ..filterQuality = FilterQuality.high
      ..isAntiAlias = true
      ..color = Color.fromRGBO(255, 255, 255, alpha);

    canvas.save();
    canvas.clipRect(rect);
    canvas.drawImageRect(image, src, dst, paint);
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    paintCountForTest++;
    final rect = Offset.zero & size;
    if (rect.isEmpty) return;

    canvas.drawRect(rect, Paint()..color = spec.deepBase);

    final wide = size.width >= 560;
    canvas.save();
    canvas.clipRect(rect);
    void drawEllipticalWash(
      Alignment alignment,
      Color color,
      double radiusScale,
      double scaleX,
      double scaleY,
    ) {
      final center = alignment.alongSize(size);
      final radius = size.longestSide * radiusScale;
      if (radius <= 0) return;
      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.scale(scaleX, scaleY);
      final localRect = Rect.fromCircle(center: Offset.zero, radius: radius);
      final paint = Paint()
        ..shader = RadialGradient(
          colors: [color, color.withValues(alpha: 0.0)],
          stops: const [0.0, 1.0],
        ).createShader(localRect);
      canvas.drawRect(localRect, paint);
      canvas.restore();
    }

    drawEllipticalWash(
      center,
      spec.orbPrimary.withValues(alpha: .32),
      .38,
      1.05,
      .92,
    );
    drawEllipticalWash(
      wide ? const Alignment(.42, .12) : const Alignment(.52, -.16),
      spec.orbSecondary.withValues(alpha: .12),
      .26,
      .90,
      1.0,
    );
    drawEllipticalWash(
      const Alignment(-.52, -.04),
      spec.orbTertiary.withValues(alpha: .10),
      .24,
      1.0,
      .86,
    );
    canvas.restore();

    // Hardware bilinear upscaling of 42x42 cover image creates seamless aura.
    if (prevImage != null && imageMix < 1.0) {
      _drawAuraImage(canvas, rect, prevImage!, 1.0 - imageMix);
    }
    if (currImage != null) {
      _drawAuraImage(
        canvas,
        rect,
        currImage!,
        prevImage != null ? imageMix : 1.0,
      );
    }

    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: wide ? Alignment.centerLeft : Alignment.topCenter,
          end: wide ? Alignment.centerRight : Alignment.bottomCenter,
          stops: wide ? const [0, .30, .46, 1] : const [0, .34, .47, 1],
          colors: [
            spec.veil.withValues(alpha: .08),
            spec.veil.withValues(alpha: .16),
            spec.veil.withValues(alpha: .38),
            spec.veil.withValues(alpha: .60),
          ],
        ).createShader(rect),
    );
    if (spec.deepBase == Colors.black) {
      canvas.drawRect(
        rect,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.transparent, Colors.black],
            stops: [.6, .93],
          ).createShader(rect),
      );
    }
    const top = AmbientMeshColorSpec.topBarScrim;
    final bar = Rect.fromLTWH(0, 0, size.width, 160);
    canvas.drawRect(
      bar,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0, .60, 1],
          colors: [top, top, top.withValues(alpha: 0)],
        ).createShader(bar),
    );
  }

  @override
  bool shouldRepaint(covariant AmbientMeshPainter oldDelegate) =>
      oldDelegate.center != center ||
      oldDelegate.spec != spec ||
      !identical(oldDelegate.currImage, currImage) ||
      !identical(oldDelegate.prevImage, prevImage) ||
      oldDelegate.imageMix != imageMix;
}

/// A static halo behind the timeline, independent of playback progress.
class AmbientTimelineGlow extends StatelessWidget {
  const AmbientTimelineGlow({
    super.key,
    required this.color,
    required this.child,
  });
  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.center,
    children: [
      Positioned(
        left: 24,
        right: 24,
        child: DecoratedBox(
          decoration: BoxDecoration(
            boxShadow: [
              BoxShadow(
                color: color.withValues(alpha: .23),
                blurRadius: 16,
                spreadRadius: 1,
              ),
            ],
          ),
          child: const SizedBox(height: 2),
        ),
      ),
      child,
    ],
  );
}
