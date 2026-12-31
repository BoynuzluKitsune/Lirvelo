import 'package:lirvelo/ui/components/motion_tween.dart';

import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';

/// Shared pure seekbar math & formatting helpers used by mobile & desktop.
bool canSeekDuration(int durationMs) => durationMs > 0;

double clampProgressFraction(double value) =>
    value.isFinite ? value.clamp(0.0, 1.0) : 0.0;

double progressFractionForMs({
  required int positionMs,
  required int durationMs,
}) => durationMs <= 0 ? 0.0 : clampProgressFraction(positionMs / durationMs);

double fractionForLocalDx({required double dx, required double width}) =>
    (width <= 0 || !dx.isFinite) ? 0.0 : clampProgressFraction(dx / width);

int durationMsForFraction({
  required double fraction,
  required int durationMs,
}) => durationMs <= 0
    ? 0
    : (durationMs * clampProgressFraction(fraction)).round().clamp(
        0,
        durationMs,
      );

double semanticSeekStepFraction({
  required int durationMs,
  required int stepMs,
}) => (durationMs <= 0 || stepMs <= 0)
    ? 0.0
    : clampProgressFraction(stepMs / durationMs);

String formatSeekbarDurationMs(int ms) {
  final safeMs = ms < 0 ? 0 : ms;
  final totalSeconds = safeMs ~/ 1000;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    final mm = minutes.toString().padLeft(2, '0');
    return '$hours:$mm:$ss';
  }
  return '$minutes:$ss';
}

String formatSeekbarDuration(Duration d) =>
    formatSeekbarDurationMs(d.inMilliseconds);

abstract final class AnalogRulerTickGeometry {
  static const double defaultSpacing = 7.0;

  static int tickCountForWidth(
    double width, {
    double spacing = defaultSpacing,
  }) => width <= 0 ? 1 : math.max(1, (width / spacing).floor());

  static bool isMajorTick(int index) => index % 5 == 0;

  static double tickX({
    required int index,
    required int tickCount,
    required double width,
    double inset = 0.0,
  }) {
    if (tickCount <= 0 || width <= 0) return inset;
    final usable = math.max(0.0, width - inset * 2);
    return inset + (index * usable / tickCount);
  }

  static int majorTickIndexForFraction({
    required double fraction,
    required int tickCount,
  }) => tickCount <= 0 ? -1 : (clampProgressFraction(fraction) * tickCount).round() ~/ 5;
}

/// Shared Analog Ruler painter used by both mobile `WaveformSeekbar` and
/// `DesktopProgressTrack` (distinguishes played vs remaining by tone, stroke
/// weight, and playhead cursor — never color alone).
void paintAnalogRuler({
  required Canvas canvas,
  required Size size,
  required double fraction,
  required Color playedColor,
  required Color remainingColor,
  required Color cursorColor,
  double emphasis = 0.0,
  bool enabled = true,
  bool focused = false,
  double inset = 1.5,
}) {
  if (size.width <= 0 || size.height <= 0) return;
  final cy = size.height / 2;
  final clamped = enabled ? clampProgressFraction(fraction) : 0.0;
  final usableWidth = math.max(0.0, size.width - inset * 2);
  final activeX = inset + usableWidth * clamped;
  final tickCount = AnalogRulerTickGeometry.tickCountForWidth(usableWidth);
  final paint = Paint()..strokeCap = StrokeCap.round;

  for (var i = 0; i <= tickCount; i++) {
    final x = AnalogRulerTickGeometry.tickX(
      index: i,
      tickCount: tickCount,
      width: size.width,
      inset: inset,
    );
    final isMajor = AnalogRulerTickGeometry.isMajorTick(i);
    final isPlayed = enabled && x <= activeX;
    final halfHeight = (isMajor ? 6.5 : 3.2) + emphasis * (isMajor ? 1.0 : 0.6);
    paint
      ..color = isPlayed
          ? playedColor
          : remainingColor.withValues(alpha: enabled ? remainingColor.a : 0.22)
      ..strokeWidth = isPlayed
          ? (isMajor ? 1.55 : 1.25)
          : (isMajor ? 1.2 : 1.0);
    canvas.drawLine(Offset(x, cy - halfHeight), Offset(x, cy + halfHeight), paint);
  }

  if (enabled) {
    final cursorHalfHeight = 10.5 + emphasis * 1.5;
    paint
      ..color = cursorColor
      ..strokeWidth = 2.2 + emphasis * 0.6;
    canvas.drawLine(
      Offset(activeX, cy - cursorHalfHeight),
      Offset(activeX, cy + cursorHalfHeight),
      paint,
    );
  }

  if (focused) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        (Offset.zero & size).deflate(1),
        const Radius.circular(6),
      ),
      paint
        ..color = cursorColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }
}

class IsolatedSeekBar extends ConsumerStatefulWidget {
  const IsolatedSeekBar({super.key, this.hairline = false});

  final bool hairline;

  @override
  ConsumerState<IsolatedSeekBar> createState() => _IsolatedSeekBarState();
}

class _IsolatedSeekBarState extends ConsumerState<IsolatedSeekBar> {
  double? _previewMs;
  double? _previewRatio;
  int? _lastTrackId;
  bool _sliderAborted = false;

  @override
  Widget build(BuildContext context) {
    final isForeground =
        ref.watch(appForegroundProvider) && TickerMode.valuesOf(context).enabled;
    final trackId = isForeground
        ? ref.watch(
            playbackControllerProvider.select(
              (s) => s.value?.currentTrack?.id,
            ),
          )
        : ref.read(playbackControllerProvider).value?.currentTrack?.id;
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

    if (_lastTrackId != trackId) {
      if (_previewMs != null || _previewRatio != null) {
        _sliderAborted = true;
      }
      _lastTrackId = trackId;
      _previewMs = null;
      _previewRatio = null;
    }

    final durMs = duration.inMilliseconds;
    final canSeek = canSeekDuration(durMs);
    final posMs = position.inMilliseconds;
    final maxMs = canSeek ? durMs.toDouble() : 1.0;
    final displayMs = canSeek
        ? (_previewRatio != null
              ? durationMsForFraction(fraction: _previewRatio!, durationMs: durMs)
              : (_previewMs?.round().clamp(0, durMs) ?? posMs.clamp(0, durMs)))
        : 0;
    final progress = canSeek
        ? progressFractionForMs(positionMs: posMs, durationMs: durMs)
        : 0.0;
    final motion = LirveloMotionSpec.of(context);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (tokens.progressBarStyle == ProgressBarStyle.thinLine)
          MotionTween<double>(
            tween: Tween(
              end: motion.spatialMotionEnabled && _previewMs != null ? 1.15 : 1,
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
                value: displayMs.toDouble().clamp(0.0, maxMs),
                min: 0.0,
                max: maxMs,
                onChangeStart: canSeek
                    ? (value) {
                        _sliderAborted = false;
                        setState(() => _previewMs = value);
                      }
                    : null,
                onChanged: canSeek
                    ? (value) {
                        if (_sliderAborted) return;
                        if (_previewMs == null) {
                          controller.seek(Duration(milliseconds: value.toInt()));
                        } else {
                          setState(() => _previewMs = value);
                        }
                      }
                    : null,
                onChangeEnd: canSeek
                    ? (value) {
                        final aborted = _sliderAborted;
                        _sliderAborted = false;
                        setState(() => _previewMs = null);
                        if (!aborted) {
                          controller.seek(Duration(milliseconds: value.toInt()));
                        }
                      }
                    : null,
              ),
            ),
          )
        else
          WaveformSeekbar(
            progress: progress,
            enabled: canSeek,
            trackKey: trackId,
            duration: Duration(milliseconds: canSeek ? durMs : 0),
            seekStep: Duration(
              seconds: ref.watch(
                appSettingsProvider.select((s) => s.skipSeconds),
              ),
            ),
            strings: ref.watch(stringsProvider),
            style: tokens.progressBarStyle,
            isPlaying: isPlaying,
            tokens: tokens,
            onPreview: (ratio) {
              if (!mounted) return;
              setState(() => _previewRatio = ratio);
            },
            onSeek: (ratio) {
              if (!canSeek) return;
              controller.seek(
                Duration(
                  milliseconds: durationMsForFraction(
                    fraction: ratio,
                    durationMs: durMs,
                  ),
                ),
              );
            },
          ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: widget.hairline ? 2 : 16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                formatSeekbarDurationMs(displayMs),
                style: TextStyle(
                  fontSize: widget.hairline ? 11 : 12,
                  fontWeight: FontWeight.w500,
                  letterSpacing: widget.hairline ? 0.6 : null,
                  color: tokens.subtextColor,
                  fontFeatures: kTabularFigures,
                ),
              ),
              Text(
                formatSeekbarDurationMs(canSeek ? durMs : 0),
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
    this.enabled = true,
    this.trackKey,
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
  final bool enabled;
  final Object? trackKey;
  final Duration seekStep;
  final AppStrings strings;

  @override
  State<WaveformSeekbar> createState() => _WaveformSeekbarState();
}

class _WaveformSeekbarState extends State<WaveformSeekbar> {
  double? _preview;
  bool _scrubAborted = false;
  int? _lastMajorTick;

  bool get _canSeek =>
      widget.enabled &&
      (widget.duration == null ||
          canSeekDuration(widget.duration!.inMilliseconds));

  @override
  void didUpdateWidget(covariant WaveformSeekbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final trackChanged = widget.trackKey != oldWidget.trackKey;
    if ((trackChanged || !_canSeek) &&
        (_preview != null || _lastMajorTick != null)) {
      _preview = null;
      _lastMajorTick = null;
      _scrubAborted = trackChanged;
      final onPreview = widget.onPreview;
      if (onPreview != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) onPreview(null);
        });
      }
    }
  }

  void _previewAt(Offset localPosition, {required bool triggerHaptic}) {
    if (!_canSeek || _scrubAborted) return;
    final width = context.size?.width ?? 0;
    if (width <= 0) return;
    final next = fractionForLocalDx(dx: localPosition.dx, width: width);
    if (triggerHaptic &&
        widget.style == ProgressBarStyle.analogRuler &&
        defaultTargetPlatform == TargetPlatform.android) {
      final tickCount = AnalogRulerTickGeometry.tickCountForWidth(width);
      final major = AnalogRulerTickGeometry.majorTickIndexForFraction(
        fraction: next,
        tickCount: tickCount,
      );
      if (_lastMajorTick != null && major != _lastMajorTick) {
        HapticFeedback.selectionClick();
      }
      _lastMajorTick = major;
    }
    setState(() => _preview = next);
    widget.onPreview?.call(next);
  }

  void _startScrub(Offset localPosition) {
    if (!_canSeek) return;
    _scrubAborted = false;
    final width = context.size?.width ?? 0;
    if (width > 0 && widget.style == ProgressBarStyle.analogRuler) {
      final tickCount = AnalogRulerTickGeometry.tickCountForWidth(width);
      final initial = fractionForLocalDx(dx: localPosition.dx, width: width);
      _lastMajorTick = AnalogRulerTickGeometry.majorTickIndexForFraction(
        fraction: initial,
        tickCount: tickCount,
      );
    } else {
      _lastMajorTick = null;
    }
    _previewAt(localPosition, triggerHaptic: false);
  }

  void _finish({required bool commit}) {
    final preview = _preview;
    final aborted = _scrubAborted;
    _scrubAborted = false;
    _lastMajorTick = null;
    if (_preview != null) {
      setState(() => _preview = null);
    }
    widget.onPreview?.call(null);
    if (preview != null && commit && !aborted && _canSeek) {
      widget.onSeek(preview);
    }
  }

  String _spokenValue(double ratio) {
    final duration = widget.duration;
    return duration != null && canSeekDuration(duration.inMilliseconds)
        ? widget.strings.seekbarPosition(
            Duration(
              milliseconds: durationMsForFraction(
                fraction: ratio,
                durationMs: duration.inMilliseconds,
              ),
            ),
            duration,
          )
        : widget.strings.seekbarPercentage((ratio * 100).round());
  }

  @override
  Widget build(BuildContext context) {
    final clampedProgress = _canSeek
        ? clampProgressFraction(_preview ?? widget.progress)
        : 0.0;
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
        builder: (context, scale, _) => SquigglySeekbarView(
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
      ProgressBarStyle.analogRuler => CustomPaint(
        key: const Key('seekbar_analog_ruler_paint'),
        painter: AnalogRulerProgressPainter(
          progress: clampedProgress,
          playedColor: tokens.accentColor,
          remainingColor: tokens.subtextColor.withValues(alpha: 0.36),
          cursorColor: tokens.accentColor,
          emphasis: _preview != null ? 1.0 : 0.0,
          enabled: _canSeek,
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
    final step = !_canSeek
        ? 0.0
        : durationMs == null
        ? 0.05
        : semanticSeekStepFraction(
            durationMs: durationMs,
            stepMs: widget.seekStep.inMilliseconds,
          );
    final increased = clampProgressFraction(clampedProgress + step);
    final decreased = clampProgressFraction(clampedProgress - step);
    final showScrubPill =
        _preview != null &&
        _canSeek &&
        widget.style == ProgressBarStyle.analogRuler &&
        durationMs != null &&
        canSeekDuration(durationMs);

    return Semantics(
      container: true,
      slider: true,
      enabled: _canSeek && step > 0,
      label: widget.strings.seekbarLabel,
      value: _spokenValue(clampedProgress),
      increasedValue: _canSeek && increased > clampedProgress
          ? _spokenValue(increased)
          : null,
      decreasedValue: _canSeek && decreased < clampedProgress
          ? _spokenValue(decreased)
          : null,
      onIncrease: _canSeek && increased > clampedProgress
          ? () => widget.onSeek(increased)
          : null,
      onDecrease: _canSeek && decreased < clampedProgress
          ? () => widget.onSeek(decreased)
          : null,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerCancel: (_) => _finish(commit: false),
        child: GestureDetector(
          excludeFromSemantics: true,
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: _canSeek
              ? (d) => _startScrub(d.localPosition)
              : null,
          onHorizontalDragUpdate: _canSeek
              ? (d) => _previewAt(d.localPosition, triggerHaptic: true)
              : null,
          onHorizontalDragEnd: _canSeek ? (_) => _finish(commit: true) : null,
          onHorizontalDragCancel: _canSeek ? () => _finish(commit: false) : null,
          onTapDown: _canSeek ? (d) => _startScrub(d.localPosition) : null,
          onTapUp: _canSeek
              ? (d) {
                  _previewAt(d.localPosition, triggerHaptic: false);
                  _finish(commit: true);
                }
              : null,
          onTapCancel: _canSeek ? () => _finish(commit: false) : null,
          child: SizedBox(
            height: 48,
            width: double.infinity,
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                SizedBox(
                  height: 36,
                  width: double.infinity,
                  child: painterChild,
                ),
                if (showScrubPill)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: -26,
                    child: IgnorePointer(
                      child: Align(
                        alignment: Alignment(
                          (clampedProgress * 2 - 1).clamp(-0.92, 0.92),
                          0,
                        ),
                        child: DecoratedBox(
                          key: const Key('seekbar_scrub_time_pill'),
                          decoration: BoxDecoration(
                            color: tokens.elevatedSurfaceColor,
                            borderRadius: BorderRadius.circular(tokens.radiusSm),
                            border: Border.all(
                              color: tokens.borderColor.withValues(alpha: 0.75),
                              width: 0.75,
                            ),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            child: Text(
                              formatSeekbarDurationMs(
                                durationMsForFraction(
                                  fraction: clampedProgress,
                                  durationMs: durationMs,
                                ),
                              ),
                              style: tokens.bodyStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: tokens.textColor,
                                fontFeatures: kTabularFigures,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class AnalogRulerProgressPainter extends CustomPainter {
  const AnalogRulerProgressPainter({
    required this.progress,
    required this.playedColor,
    required this.remainingColor,
    required this.cursorColor,
    this.emphasis = 0.0,
    this.enabled = true,
    this.focused = false,
  });

  final double progress;
  final Color playedColor;
  final Color remainingColor;
  final Color cursorColor;
  final double emphasis;
  final bool enabled;
  final bool focused;

  @override
  void paint(Canvas canvas, Size size) => paintAnalogRuler(
    canvas: canvas,
    size: size,
    fraction: progress,
    playedColor: playedColor,
    remainingColor: remainingColor,
    cursorColor: cursorColor,
    emphasis: emphasis,
    enabled: enabled,
    focused: focused,
  );

  @override
  bool shouldRepaint(covariant AnalogRulerProgressPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.playedColor != playedColor ||
      oldDelegate.remainingColor != remainingColor ||
      oldDelegate.cursorColor != cursorColor ||
      oldDelegate.emphasis != emphasis ||
      oldDelegate.enabled != enabled ||
      oldDelegate.focused != focused;
}

class SquigglySeekbarView extends StatefulWidget {
  const SquigglySeekbarView({
    super.key,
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
  State<SquigglySeekbarView> createState() => _SquigglySeekbarViewState();
}

class _SquigglySeekbarViewState extends State<SquigglySeekbarView>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _phaseController;
  late final AnimationController _amplitudeController;
  bool _appVisible = true;

  bool get _shouldAnimate =>
      widget.isPlaying &&
      _appVisible &&
      TickerMode.valuesOf(context).enabled &&
      LirveloMotionSpec.of(context).spatialMotionEnabled;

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
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = uiIsVisible(
      state,
      windows: defaultTargetPlatform == TargetPlatform.windows,
    );
    if (visible != _appVisible) {
      _appVisible = visible;
      _syncMotion();
    }
  }

  @override
  void didUpdateWidget(covariant SquigglySeekbarView oldWidget) {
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
    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    _amplitudeController.duration = motion.durationContent;
    if (_shouldAnimate) {
      if (!_phaseController.isAnimating) {
        _phaseController.repeat();
      }
      _amplitudeController.forward();
    } else {
      _phaseController.stop();
      if (!_appVisible || !tickerEnabled || !motion.spatialMotionEnabled) {
        _amplitudeController.stop();
        _amplitudeController.value = 0.0;
      } else {
        _amplitudeController.reverse();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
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

/// Shared thin-line / hairline progress painter used across desktop and
/// static previews so `ProgressBarStyle.thinLine` matches Android's look.
class ThinLineProgressPainter extends CustomPainter {
  const ThinLineProgressPainter({
    required this.progress,
    required this.activeColor,
    required this.inactiveColor,
    required this.thumbColor,
    this.emphasis = 0.0,
    this.hairline = false,
    this.enabled = true,
  });

  final double progress;
  final Color activeColor;
  final Color inactiveColor;
  final Color thumbColor;
  final double emphasis;
  final bool hairline;
  final bool enabled;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final cy = size.height / 2;
    final clamped = enabled ? clampProgressFraction(progress) : 0.0;
    final activeX = (size.width * clamped).clamp(0.0, size.width);
    final stroke = hairline ? (1.5 + emphasis * 0.6) : (3.0 + emphasis * 0.8);
    final cap = hairline ? StrokeCap.butt : StrokeCap.round;

    canvas.drawLine(
      Offset(0, cy),
      Offset(size.width, cy),
      Paint()
        ..color = inactiveColor
        ..strokeWidth = stroke
        ..strokeCap = cap,
    );
    if (activeX > 0) {
      canvas.drawLine(
        Offset(0, cy),
        Offset(activeX, cy),
        Paint()
          ..color = activeColor
          ..strokeWidth = stroke
          ..strokeCap = cap,
      );
    }
    if (enabled) {
      final radius = hairline ? (3.5 + emphasis * 1.0) : (4.5 + emphasis * 2.0);
      canvas.drawCircle(
        Offset(activeX, cy),
        radius,
        Paint()..color = thumbColor,
      );
    }
  }

  @override
  bool shouldRepaint(covariant ThinLineProgressPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.activeColor != activeColor ||
      oldDelegate.inactiveColor != inactiveColor ||
      oldDelegate.thumbColor != thumbColor ||
      oldDelegate.emphasis != emphasis ||
      oldDelegate.hairline != hairline ||
      oldDelegate.enabled != enabled;
}
