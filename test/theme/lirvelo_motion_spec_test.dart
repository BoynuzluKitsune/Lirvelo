import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:material_ui/material_ui.dart';

List<SpringDescription?> springs(LirveloMotionSpec spec) => [
  spec.springControl,
  spec.springInteractive,
  spec.springContainer,
  spec.springDismiss,
  spec.springEffects,
];

void main() {
  const scales = {
    AnimationSpeed.fast: 0.72,
    AnimationSpeed.normal: 1.0,
    AnimationSpeed.relaxed: 1.35,
    AnimationSpeed.off: 0.0,
  };

  for (final entry in scales.entries) {
    final spec = LirveloMotionSpec(speed: entry.key);
    test('timeline and stagger durations at ${entry.key}', () {
      final durations = [
        spec.durationInstant,
        spec.durationFast,
        spec.durationControl,
        spec.durationContent,
        spec.durationContainer,
        spec.durationAmbient,
        spec.staggerMicro,
        spec.staggerContent,
      ];
      expect(durations, [
        for (final ms in [100, 160, 200, 280, 360, 650, 16, 32])
          Duration(microseconds: (ms * 1000 * entry.value).round()),
      ]);
    });

    test('effective policy at ${entry.key}', () {
      final reduced = LirveloMotionSpec(speed: entry.key, reduceMotion: true);
      expect(spec.spatialMotionEnabled, entry.key != AnimationSpeed.off);
      expect(reduced.spatialMotionEnabled, isFalse);
      expect(reduced.staggerMicro, Duration.zero);
      expect(reduced.staggerContent, Duration.zero);
      expect(springs(reduced), everyElement(isNull));
      if (entry.key == AnimationSpeed.off) {
        expect(springs(spec), everyElement(isNull));
      }
      for (final duration in [
        reduced.durationInstant,
        reduced.durationAmbient,
      ]) {
        expect(
          reduced.reducedDissolve(duration),
          Duration(microseconds: math.min(180000, duration.inMicroseconds)),
        );
      }
      if (entry.key == AnimationSpeed.off) {
        expect(
          reduced.reducedDissolve(const Duration(seconds: 1)),
          Duration.zero,
        );
      }
    });

    if (entry.value > 0) {
      test('resting springs follow the scaled clock at ${entry.key}', () {
        final scaled = springs(spec);
        const presets = [
          (520.0, .90),
          (320.0, .88),
          (260.0, .90),
          (340.0, .98),
          (900.0, 1.0),
        ];
        for (var i = 0; i < presets.length; i++) {
          final (k, ratio) = presets[i];
          final spring = scaled[i]!;
          final expectedK = k / (entry.value * entry.value);
          expect(spring.mass, 1.0);
          expect(spring.stiffness, closeTo(expectedK, 1e-9));
          expect(
            spring.damping,
            closeTo(2 * ratio * math.sqrt(expectedK), 1e-9),
          );
          final baseline = SpringSimulation(
            SpringDescription.withDampingRatio(
              mass: 1,
              stiffness: k,
              ratio: ratio,
            ),
            0,
            1,
            0,
          );
          final simulation = SpringSimulation(spring, 0, 1, 0);
          for (final t in [0.0, .016, .08, .18, .36, .65]) {
            expect(simulation.x(entry.value * t), closeTo(baseline.x(t), 1e-6));
          }
        }
      });
    }
  }

  test(
    'release target uses inclusive flicks then 180 ms of measured velocity',
    () {
      final target = LirveloMotionSpec.resolvePlayerTarget;
      expect(target(0, 1.5), 1);
      expect(target(1, -1.5), 0);
      expect(target(0, 1.499), 0);
      expect(target(1, -1.499), 1);
      expect(target(.319, 1), 0);
      expect(target(.321, 1), 1);
      expect(target(.681, -1), 1);
      expect(target(.679, -1), 0);
      expect(target(.5, 0), 1);
    },
  );

  test('timeline curves and controller behavior', () {
    expect(LirveloMotionSpec.curveStandard, const Cubic(.20, 0, 0, 1));
    expect(LirveloMotionSpec.curveEnter, const Cubic(.16, 1, .30, 1));
    expect(LirveloMotionSpec.curveExit, const Cubic(.40, 0, 1, 1));
    expect(LirveloMotionSpec.animationBehavior, AnimationBehavior.preserve);
  });

  testWidgets('context policy follows MediaQuery and the configured speed', (
    tester,
  ) async {
    for (final disable in [false, true]) {
      late LirveloMotionSpec spec;
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(disableAnimations: disable),
          child: Theme(
            data: ThemeData(
              extensions: [
                LirveloThemeTokens.defaultFallback.copyWith(
                  animationSpeed: AnimationSpeed.fast,
                ),
              ],
            ),
            child: Builder(
              builder: (context) {
                spec = LirveloMotionSpec.of(context);
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      expect(spec.durationInstant, const Duration(milliseconds: 72));
      expect(spec.spatialMotionEnabled, !disable);
    }
  });

  test('legacy timeline and spring tokens retain their calibration', () {
    final tokens = LirveloThemeTokens.defaultFallback;
    for (final entry in {
      AnimationSpeed.fast: [98, 156, 208],
      AnimationSpeed.normal: [150, 240, 320],
      AnimationSpeed.relaxed: [203, 324, 432],
      AnimationSpeed.off: [0, 0, 0],
    }.entries) {
      final legacy = tokens.copyWith(animationSpeed: entry.key);
      expect(
        [
          legacy.motionFast,
          legacy.motionMedium,
          legacy.motionSlow,
        ].map((d) => d.inMilliseconds),
        entry.value,
      );
    }
    expect(tokens.motionCurve, const Cubic(.22, 1, .36, 1));
    for (final (spring, k, ratio) in [
      (LirveloThemeTokens.spatialOpenSpring, 380.0, .8),
      (LirveloThemeTokens.spatialDismissSpring, 500.0, 1.0),
      (LirveloThemeTokens.effectsSpring, 1600.0, 1.0),
    ]) {
      expect(spring.mass, 1);
      expect(spring.stiffness, k);
      expect(spring.damping, closeTo(2 * ratio * math.sqrt(k), 1e-9));
    }
  });
}
