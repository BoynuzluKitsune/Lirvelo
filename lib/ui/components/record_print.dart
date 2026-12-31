import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/motion_tween.dart';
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
      painter: _Grooves(label, showSpindle: child == null),
      child: Center(child: child),
    ),
  );
}

/// Continuously rotates a [RecordPrint] while playing, preserving angle on pause
/// and gating ticks on lifecycle, [TickerMode], and [LirveloMotionSpec].
class SpinningRecord extends StatefulWidget {
  const SpinningRecord({
    super.key,
    required this.size,
    required this.label,
    required this.isPlaying,
    this.revolutionDuration = const Duration(seconds: 19),
    this.child,
  });

  final double size;
  final Color label;
  final bool isPlaying;
  final Duration revolutionDuration;
  final Widget? child;

  @override
  State<SpinningRecord> createState() => _SpinningRecordState();
}

class _SpinningRecordState extends State<SpinningRecord>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.revolutionDuration,
    animationBehavior: LirveloMotionSpec.animationBehavior,
  );
  double _phaseOffset = 0.0;
  bool _appVisible = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle =
        WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
    _appVisible = uiIsVisible(
      lifecycle,
      windows: defaultTargetPlatform == TargetPlatform.windows,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = uiIsVisible(
      state,
      windows: defaultTargetPlatform == TargetPlatform.windows,
    );
    if (visible != _appVisible) {
      _appVisible = visible;
      _syncSpin();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncSpin();
  }

  @override
  void didUpdateWidget(SpinningRecord oldWidget) {
    super.didUpdateWidget(oldWidget);
    final durationChanged =
        oldWidget.revolutionDuration != widget.revolutionDuration;
    if (durationChanged && _controller.isAnimating) {
      _phaseOffset = (_phaseOffset + _controller.value) % 1.0;
      _controller.stop(canceled: false);
      _controller.value = 0.0;
    }
    _controller.duration = widget.revolutionDuration;
    if (oldWidget.isPlaying != widget.isPlaying || durationChanged) {
      _syncSpin();
    }
  }

  bool _canSpin() =>
      widget.isPlaying &&
      _appVisible &&
      TickerMode.valuesOf(context).enabled &&
      LirveloMotionSpec.of(context).spatialMotionEnabled;

  void _syncSpin() {
    if (_canSpin()) {
      if (!_controller.isAnimating) {
        _controller.duration = widget.revolutionDuration;
        _controller.repeat(period: widget.revolutionDuration);
      }
    } else if (_controller.isAnimating) {
      _phaseOffset = (_phaseOffset + _controller.value) % 1.0;
      _controller.stop(canceled: false);
      _controller.value = 0.0;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final disc = RepaintBoundary(
      child: RecordPrint(
        size: widget.size,
        label: widget.label,
        child: widget.child,
      ),
    );
    return AnimatedBuilder(
      animation: _controller,
      child: disc,
      builder: (_, child) => Transform.rotate(
        key: const Key('spinning_record_rotation'),
        angle: (_phaseOffset + _controller.value) * math.pi * 2,
        child: child,
      ),
    );
  }
}

/// Shared vinyl-in-sleeve stage that peeks the disc out when playing and gently
/// retracts when paused. Uses GPU translation with optional continuous [spin].
class VinylRecordSleeve extends StatelessWidget {
  const VinylRecordSleeve({
    super.key,
    required this.width,
    required this.coverSize,
    required this.isPlaying,
    required this.labelColor,
    required this.cover,
    this.showRecord = true,
    this.spin = false,
    this.pausedPeek = 0.5,
    this.onSlideTick,
  });

  final double width;
  final double coverSize;
  final bool isPlaying;
  final Color labelColor;
  final Widget cover;
  final bool showRecord;
  final bool spin;
  final double pausedPeek;
  final VoidCallback? onSlideTick;

  @override
  Widget build(BuildContext context) {
    final motion = LirveloMotionSpec.of(context);
    final duration = motion.spatialMotionEnabled
        ? motion.durationContent
        : Duration.zero;
    final discSize = coverSize * 0.94;
    final maxPeek = math.max(0.0, width - coverSize);
    final targetPeek = !showRecord ? 0.0 : (isPlaying ? 1.0 : pausedPeek);
    final disc = ExcludeSemantics(
      child: RepaintBoundary(
        child: spin
            ? SpinningRecord(
                size: discSize,
                label: labelColor,
                isPlaying: isPlaying && showRecord,
              )
            : RecordPrint(size: discSize, label: labelColor),
      ),
    );
    return SizedBox(
      width: width,
      height: coverSize,
      child: MotionTween<double>(
        tween: Tween(end: targetPeek),
        duration: duration,
        curve: LirveloMotionSpec.curveStandard,
        child: cover,
        builder: (_, progress, child) {
          onSlideTick?.call();
          return Stack(
            clipBehavior: Clip.none,
            children: [
              if (showRecord)
                Positioned(
                  left: coverSize - discSize,
                  top: (coverSize - discSize) / 2,
                  child: Transform.translate(
                    key: const Key('vinyl_sleeve_disc_translate'),
                    offset: Offset(progress * maxPeek, 0),
                    child: disc,
                  ),
                ),
              Positioned(left: 0, top: 0, child: child!),
            ],
          );
        },
      ),
    );
  }
}

class _Grooves extends CustomPainter {
  const _Grooves(this.label, {required this.showSpindle});
  final Color label;
  final bool showSpindle;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    final ink = Paint()
      ..shader = const SweepGradient(
        colors: [
          Color(0xff101116),
          Color(0xff3d4049),
          Color(0xff13151b),
          Color(0xff101116),
          Color(0xff32353d),
          Color(0xff13151b),
          Color(0xff101116),
        ],
        stops: [0, .14, .24, .5, .64, .74, 1],
      ).createShader(Offset.zero & size);
    canvas.drawCircle(center, radius, ink);
    ink
      ..shader = null
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.9
      ..color = const Color(0x28ffffff);
    canvas.drawCircle(center, radius * 0.992, ink);

    ink.strokeWidth = 0.8;
    final bands = radius > 55 ? 24 : 6;
    for (var i = 0; i < bands; i++) {
      ink.color = i % 6 == 0
          ? const Color(0x36ffffff)
          : const Color(0x1affffff);
      canvas.drawCircle(center, radius * (.985 - .54 * i / bands), ink);
    }

    if (radius > 40) {
      ink
        ..strokeWidth = 1.1
        ..strokeCap = StrokeCap.round;
      const arcSpan = 0.34;
      for (final (factor, start, alpha) in const [
        (0.89, -0.52, 0x34ffffff),
        (0.78, -0.44, 0x20ffffff),
        (0.67, -0.36, 0x34ffffff),
        (0.89, math.pi - 0.52, 0x20ffffff),
        (0.78, math.pi - 0.44, 0x34ffffff),
        (0.67, math.pi - 0.36, 0x20ffffff),
      ]) {
        ink.color = Color(alpha);
        canvas.drawArc(
          Rect.fromCircle(center: center, radius: radius * factor),
          start,
          arcSpan,
          false,
          ink,
        );
      }
      ink.strokeCap = StrokeCap.butt;
    }

    ink
      ..style = PaintingStyle.fill
      ..color = label;
    canvas.drawCircle(center, radius * .44, ink);

    ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.9
      ..color = const Color(0x26000000);
    canvas.drawCircle(center, radius * .38, ink);

    if (radius > 40) {
      ink
        ..strokeWidth = 1.2
        ..strokeCap = StrokeCap.round
        ..color = const Color(0x30000000);
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius * 0.30),
        -0.9,
        1.1,
        false,
        ink,
      );
      ink.strokeCap = StrokeCap.butt;
    }

    if (showSpindle) {
      ink
        ..style = PaintingStyle.fill
        ..color = const Color(0xff121318);
      canvas.drawCircle(center, radius * 0.075, ink);
      ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8
        ..color = const Color(0x28ffffff);
      canvas.drawCircle(center, radius * 0.075, ink);
    }
  }

  @override
  bool shouldRepaint(_Grooves oldDelegate) =>
      oldDelegate.label != label || oldDelegate.showSpindle != showSpindle;
}
