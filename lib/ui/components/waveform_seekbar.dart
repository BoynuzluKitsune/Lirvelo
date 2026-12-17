import 'package:lirvelo/ui/components/motion_tween.dart';

import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';

class IsolatedSeekBar extends ConsumerStatefulWidget {
  const IsolatedSeekBar({super.key, this.hairline = false});

  final bool hairline;

  @override
  ConsumerState<IsolatedSeekBar> createState() => _IsolatedSeekBarState();
}

class _IsolatedSeekBarState extends ConsumerState<IsolatedSeekBar> {
  double? _preview;

  String _formatDuration(Duration d) {
    final minutes = d.inMinutes;
    final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    final isForeground = ref.watch(appForegroundProvider);
    final position = isForeground
        ? ref.watch(
            playbackControllerProvider.select(
              (s) => s.value?.position ?? Duration.zero,
            ),
          )
        : (ref.read(playbackControllerProvider).value?.position ??
              Duration.zero);
    final duration = isForeground
        ? ref.watch(
            playbackControllerProvider.select(
              (s) => s.value?.duration ?? Duration.zero,
            ),
          )
        : (ref.read(playbackControllerProvider).value?.duration ??
              Duration.zero);
    final isPlaying =
        isForeground &&
        ref.watch(
          playbackControllerProvider.select((s) => s.value?.isPlaying ?? false),
        );
    final controller = ref.read(playbackControllerProvider.notifier);
    final tokens = LirveloThemeTokens.of(context);

    final posMs = position.inMilliseconds.toDouble();
    final durMs = duration.inMilliseconds.toDouble();
    final maxMs = durMs > 0 && durMs >= posMs
        ? durMs
        : (posMs > 0 ? posMs : 1.0);
    final safePos = (_preview ?? posMs).clamp(0.0, maxMs);
    final motion = LirveloMotionSpec.of(context);
    final progress = (safePos / maxMs).clamp(0.0, 1.0);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (tokens.progressBarStyle == ProgressBarStyle.thinLine)
          MotionTween<double>(
            tween: Tween(
              end: motion.spatialMotionEnabled && _preview != null ? 1.15 : 1,
            ),
            duration: motion.spatialMotionEnabled
                ? motion.durationInstant
                : Duration.zero,
            builder: (context, scale, child) => SliderTheme(
              data: widget.hairline
                  ? SliderTheme.of(context).copyWith(
                      trackHeight: 1.5,
                      trackShape: const RectangularSliderTrackShape(),
                      thumbShape: RoundSliderThumbShape(
                        enabledThumbRadius: 3.5 * scale,
                      ),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 11,
                      ),
                      activeTrackColor: tokens.textColor,
                      inactiveTrackColor:
                          tokens.borderColor.withValues(alpha: 0.75),
                      thumbColor: tokens.accentColor,
                    )
                  : SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      thumbShape: RoundSliderThumbShape(
                        enabledThumbRadius: 6 * scale,
                      ),
                      activeTrackColor: tokens.accentColor,
                      inactiveTrackColor:
                          tokens.subtextColor.withValues(alpha: 0.25),
                      thumbColor: tokens.accentColor,
                    ),
              child: Slider(
                value: safePos,
                min: 0.0,
                max: maxMs,
                onChangeStart: (value) => setState(() => _preview = value),
                onChanged: (value) {
                  if (_preview == null) {
                    controller.seek(Duration(milliseconds: value.toInt()));
                  } else {
                    setState(() => _preview = value);
                  }
                },
                onChangeEnd: (value) {
                  setState(() => _preview = null);
                  controller.seek(Duration(milliseconds: value.toInt()));
                },
              ),
            ),
          )
        else
          WaveformSeekbar(
            progress: progress,
            duration: Duration(milliseconds: durMs > 0 ? maxMs.toInt() : 0),
            seekStep: Duration(
              seconds: ref.watch(
                appSettingsProvider.select((s) => s.skipSeconds),
              ),
            ),
            strings: ref.watch(stringsProvider),
            style: tokens.progressBarStyle,
            isPlaying: isPlaying,
            tokens: tokens,
            onSeek: (ratio) {
              controller.seek(Duration(milliseconds: (maxMs * ratio).round()));
            },
          ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: widget.hairline ? 2 : 16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                _formatDuration(Duration(milliseconds: safePos.toInt())),
                style: TextStyle(
                  fontSize: widget.hairline ? 11 : 12,
                  fontWeight: FontWeight.w500,
                  letterSpacing: widget.hairline ? 0.6 : null,
                  color: tokens.subtextColor,
                  fontFeatures: kTabularFigures,
                ),
              ),
              Text(
                _formatDuration(duration),
                style: TextStyle(
                  fontSize: widget.hairline ? 11 : 12,
                  fontWeight: FontWeight.w500,
                  letterSpacing: widget.hairline ? 0.6 : null,
                  color: tokens.subtextColor,
                  fontFeatures: kTabularFigures,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class WaveformSeekbar extends StatefulWidget {
  const WaveformSeekbar({
    super.key,
    required this.progress,
    required this.style,
    required this.isPlaying,
    required this.tokens,
    required this.onSeek,
    this.duration,
    this.onPreview,
    this.seekStep = const Duration(seconds: 10),
    this.strings = const AppStrings(AppLanguage.en),
  });

  final ValueChanged<double?>? onPreview;
  final double progress;
  final ProgressBarStyle style;
  final bool isPlaying;
  final LirveloThemeTokens tokens;
  final ValueChanged<double> onSeek;
  final Duration? duration;
  final Duration seekStep;
  final AppStrings strings;

  @override
  State<WaveformSeekbar> createState() => _WaveformSeekbarState();
}

class _WaveformSeekbarState extends State<WaveformSeekbar> {
  double? _preview;

  void _previewAt(Offset localPosition) {
    final width = context.size?.width ?? 0;
    if (width > 0) {
      setState(() => _preview = (localPosition.dx / width).clamp(0.0, 1.0));
      widget.onPreview?.call(_preview);
    }
  }

  void _finish({required bool commit}) {
    final preview = _preview;
    setState(() => _preview = null);
    widget.onPreview?.call(null);
    if (preview != null && commit) widget.onSeek(preview);
  }

  String _spokenValue(double ratio) {
    final duration = widget.duration;
    return duration != null && duration > Duration.zero
        ? widget.strings.seekbarPosition(
            Duration(milliseconds: (duration.inMilliseconds * ratio).round()),
            duration,
          )
        : widget.strings.seekbarPercentage((ratio * 100).round());
  }

  @override
  Widget build(BuildContext context) {
    final clampedProgress = (_preview ?? widget.progress).clamp(0.0, 1.0);
    final tokens = widget.tokens;
    final motion = LirveloMotionSpec.of(context);
    final Widget painterChild = switch (widget.style) {
      ProgressBarStyle.squiggly => MotionTween<double>(
        tween: Tween(
          end: motion.spatialMotionEnabled && _preview != null ? 1.15 : 1,
        ),
        duration: motion.spatialMotionEnabled
            ? motion.durationInstant
            : Duration.zero,
        builder: (context, scale, _) => _SquigglySeekbar(
          thumbScale: scale,
          progress: clampedProgress,
          isPlaying: widget.isPlaying,
          tokens: tokens,
        ),
      ),
      ProgressBarStyle.segmented => CustomPaint(
        key: const Key('seekbar_segmented_paint'),
        painter: SegmentedProgressPainter(
          progress: clampedProgress,
          activeColor: tokens.accentColor,
          inactiveColor: tokens.borderColor.withValues(alpha: 0.75),
        ),
      ),
      ProgressBarStyle.waveform || ProgressBarStyle.thinLine => CustomPaint(
        key: const Key('seekbar_waveform_paint'),
        painter: WaveformPainter(
          progress: clampedProgress,
          activeColor: tokens.accentColor,
          inactiveColor: tokens.subtextColor.withValues(alpha: 0.3),
        ),
      ),
    };

    final durationMs = widget.duration?.inMilliseconds;
    final step = durationMs == null
        ? .05
        : durationMs > 0
        ? widget.seekStep.inMilliseconds / durationMs
        : 0.0;
    final increased = (clampedProgress + step).clamp(0.0, 1.0);
    final decreased = (clampedProgress - step).clamp(0.0, 1.0);
    return Semantics(
      container: true,
      slider: true,
      enabled: step > 0,
      label: widget.strings.seekbarLabel,
      value: _spokenValue(clampedProgress),
      increasedValue: increased > clampedProgress
          ? _spokenValue(increased)
          : null,
      decreasedValue: decreased < clampedProgress
          ? _spokenValue(decreased)
          : null,
      onIncrease: increased > clampedProgress
          ? () => widget.onSeek(increased)
          : null,
      onDecrease: decreased < clampedProgress
          ? () => widget.onSeek(decreased)
          : null,
      child: GestureDetector(
        excludeFromSemantics: true,
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (d) => _previewAt(d.localPosition),
        onHorizontalDragUpdate: (d) => _previewAt(d.localPosition),
        onHorizontalDragEnd: (_) => _finish(commit: true),
        onHorizontalDragCancel: () => _finish(commit: false),
        onTapDown: (d) => _previewAt(d.localPosition),
        onTapUp: (d) {
          _previewAt(d.localPosition);
          _finish(commit: true);
        },
        onTapCancel: () => _finish(commit: false),
        child: SizedBox(
          height: 48,
          width: double.infinity,
          child: Center(
            child: SizedBox(
              height: 36,
              width: double.infinity,
              child: painterChild,
            ),
          ),
        ),
      ),
    );
  }
}

class _SquigglySeekbar extends StatefulWidget {
  const _SquigglySeekbar({
    required this.progress,
    required this.thumbScale,
    required this.isPlaying,
    required this.tokens,
  });

  final double progress;
  final double thumbScale;
  final bool isPlaying;
  final LirveloThemeTokens tokens;

  @override
  State<_SquigglySeekbar> createState() => _SquigglySeekbarState();
}

class _SquigglySeekbarState extends State<_SquigglySeekbar>
    with TickerProviderStateMixin {
  late final AnimationController _phaseController;
  late final AnimationController _amplitudeController;

  bool get _shouldAnimate =>
      widget.isPlaying && LirveloMotionSpec.of(context).spatialMotionEnabled;

  @override
  void initState() {
    super.initState();
    _phaseController = AnimationController(
      vsync: this,
      animationBehavior: LirveloMotionSpec.animationBehavior,
      duration: const Duration(milliseconds: 1400),
    );
    _amplitudeController = AnimationController(
      vsync: this,
      animationBehavior: LirveloMotionSpec.animationBehavior,
      duration: widget.tokens.motionSlow,
      value: 0,
    );
  }

  @override
  void didUpdateWidget(covariant _SquigglySeekbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncMotion();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncMotion();
  }

  void _syncMotion() {
    final motion = LirveloMotionSpec.of(context);
    _amplitudeController.duration = motion.durationContent;
    if (_shouldAnimate) {
      if (!_phaseController.isAnimating) {
        _phaseController.repeat();
      }
      _amplitudeController.forward();
    } else {
      _phaseController.stop();
      if (!motion.spatialMotionEnabled) {
        _amplitudeController.value = 0.0;
      } else {
        _amplitudeController.reverse();
      }
    }
  }

  @override
  void dispose() {
    _phaseController.dispose();
    _amplitudeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: CustomPaint(
        key: const Key('seekbar_squiggly_paint'),
        painter: SquigglyProgressPainter(
          progress: widget.progress,
          thumbScale: widget.thumbScale,
          phaseListenable: _phaseController,
          amplitudeListenable: _amplitudeController,
          activeColor: widget.tokens.accentColor,
          inactiveColor: widget.tokens.subtextColor.withValues(alpha: 0.28),
        ),
      ),
    );
  }
}

class SquigglyProgressPainter extends CustomPainter {
  static const _amplitude = 3.6;
  static const _strokeWidth = 3.0;
  static const _verticalPadding = 2.0;
  static const _thumbHeight = 16.0;

  static double minimumHeight({double thumbScale = 1}) =>
      math.max(2 * _amplitude + _strokeWidth, _thumbHeight * thumbScale) +
      2 * _verticalPadding;

  SquigglyProgressPainter({
    this.thumbScale = 1,
    required this.progress,
    this.phase = 0.0,
    this.amplitudeFactor = 0.0,
    this.phaseListenable,
    this.amplitudeListenable,
    required this.activeColor,
    required this.inactiveColor,
  }) : super(
         repaint: (phaseListenable != null || amplitudeListenable != null)
             ? Listenable.merge([?phaseListenable, ?amplitudeListenable])
             : null,
       );

  final double progress;
  final double thumbScale;
  final double phase;
  final double amplitudeFactor;
  final Animation<double>? phaseListenable;
  final Animation<double>? amplitudeListenable;
  final Color activeColor;
  final Color inactiveColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final centerY = size.height / 2;
    const horizontalPad = 4.0;
    final trackWidth = math.max(1.0, size.width - horizontalPad * 2);
    final activeEndX = horizontalPad + trackWidth * progress.clamp(0.0, 1.0);
    final trackEndX = horizontalPad + trackWidth;

    final inactivePaint = Paint()
      ..color = inactiveColor
      ..strokeWidth = _strokeWidth
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    if (activeEndX < trackEndX) {
      canvas.drawLine(
        Offset(activeEndX, centerY),
        Offset(trackEndX, centerY),
        inactivePaint,
      );
    }

    final activePaint = Paint()
      ..color = activeColor
      ..strokeWidth = _strokeWidth
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    final effectivePhase = phaseListenable != null
        ? phaseListenable!.value * math.pi * 2
        : phase;
    final effectiveAmplitude = amplitudeListenable?.value ?? amplitudeFactor;
    final waveAmp = _amplitude * effectiveAmplitude.clamp(0.0, 1.0);
    if (activeEndX > horizontalPad) {
      if (waveAmp <= 0.05) {
        canvas.drawLine(
          Offset(horizontalPad, centerY),
          Offset(activeEndX, centerY),
          activePaint,
        );
      } else {
        const wavelength = 24.0;
        const step = 2.0;
        final path = Path()..moveTo(horizontalPad, centerY);
        for (double x = horizontalPad + step; x <= activeEndX; x += step) {
          final dy =
              math.sin(
                ((x - horizontalPad) / wavelength) * math.pi * 2 -
                    effectivePhase,
              ) *
              waveAmp;
          path.lineTo(x, centerY + dy);
        }
        final endDy =
            math.sin(
              ((activeEndX - horizontalPad) / wavelength) * math.pi * 2 -
                  effectivePhase,
            ) *
            waveAmp;
        path.lineTo(activeEndX, centerY + endDy);
        canvas.drawPath(path, activePaint);
      }
    }

    // Rounded vertical pill thumb
    final thumbRect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(activeEndX, centerY),
        width: 4.5 * thumbScale,
        height: _thumbHeight * thumbScale,
      ),
      const Radius.circular(2.25),
    );
    canvas.drawRRect(thumbRect, Paint()..color = activeColor);
  }

  @override
  bool shouldRepaint(covariant SquigglyProgressPainter oldDelegate) {
    return oldDelegate.thumbScale != thumbScale ||
        oldDelegate.progress != progress ||
        oldDelegate.phase != phase ||
        oldDelegate.amplitudeFactor != amplitudeFactor ||
        oldDelegate.phaseListenable != phaseListenable ||
        oldDelegate.amplitudeListenable != amplitudeListenable ||
        oldDelegate.activeColor != activeColor ||
        oldDelegate.inactiveColor != inactiveColor;
  }
}

class SegmentedProgressPainter extends CustomPainter {
  SegmentedProgressPainter({
    required this.progress,
    required this.activeColor,
    required this.inactiveColor,
  });

  final double progress;
  final Color activeColor;
  final Color inactiveColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    const segmentCount = 26;
    const gap = 4.0;
    final totalGaps = (segmentCount - 1) * gap;
    final segWidth = (size.width - totalGaps) / segmentCount;
    if (segWidth <= 0) return;

    final clamped = progress.clamp(0.0, 1.0);
    final activeIdx = (clamped * segmentCount).floor().clamp(
      0,
      segmentCount - 1,
    );
    final centerY = size.height / 2;

    final activePaint = Paint()..color = activeColor;
    final inactivePaint = Paint()..color = inactiveColor;

    for (var i = 0; i < segmentCount; i++) {
      final left = i * (segWidth + gap);
      final isPlayed = clamped > 0 && i <= activeIdx;
      final isCurrent = clamped > 0 && i == activeIdx;
      final segHeight = isCurrent ? 9.0 : 5.0;
      final rect = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(left + segWidth / 2, centerY),
          width: segWidth,
          height: segHeight,
        ),
        const Radius.circular(99),
      );
      canvas.drawRRect(rect, isPlayed ? activePaint : inactivePaint);
    }
  }

  @override
  bool shouldRepaint(covariant SegmentedProgressPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.activeColor != activeColor ||
        oldDelegate.inactiveColor != inactiveColor;
  }
}

class WaveformPainter extends CustomPainter {
  WaveformPainter({
    required this.progress,
    required this.activeColor,
    required this.inactiveColor,
  });

  final double progress;
  final Color activeColor;
  final Color inactiveColor;

  static final List<double> _seedHeights = List.generate(48, (i) {
    return 0.2 + 0.8 * math.sin((i * 0.4) + (i % 3) * 0.5).abs();
  });

  @override
  void paint(Canvas canvas, Size size) {
    const barWidth = 3.0;
    const gap = 3.0;
    final totalBars = (size.width / (barWidth + gap)).floor();
    if (totalBars <= 0) return;

    final activeCutoff = size.width * progress;
    final activePaint = Paint()
      ..color = activeColor
      ..strokeCap = StrokeCap.round
      ..strokeWidth = barWidth;
    final inactivePaint = Paint()
      ..color = inactiveColor
      ..strokeCap = StrokeCap.round
      ..strokeWidth = barWidth;

    for (int i = 0; i < totalBars; i++) {
      final x = i * (barWidth + gap) + gap / 2;
      final seedIdx = i % _seedHeights.length;
      final normalizedHeight = _seedHeights[seedIdx];
      final barHeight = (size.height * 0.75) * normalizedHeight;
      final yTop = (size.height - barHeight) / 2;

      canvas.drawLine(
        Offset(x, yTop),
        Offset(x, yTop + barHeight),
        x <= activeCutoff ? activePaint : inactivePaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant WaveformPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.activeColor != activeColor ||
        oldDelegate.inactiveColor != inactiveColor;
  }
}
