import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/playback/replay_gain_controller.dart';

void main() {
  group('ReplayGainController positive boost & clipping protection', () {
    test('Positive ReplayGain produces multiplier > 1.0 up to 4.0', () {
      const state = ReplayGainState(
        mode: ReplayGainMode.track,
        preAmpGainDb: 0.0,
        preventClipping: false,
      );

      // +6 dB => 10^(6/20) ~ 1.99526
      final boost6 = state.computeVolumeMultiplier(trackGainDb: 6.0);
      expect(boost6, greaterThan(1.0));
      expect(boost6, closeTo(1.995, 0.01));

      // +12 dB => 10^(12/20) ~ 3.98107
      final boost12 = state.computeVolumeMultiplier(trackGainDb: 12.0);
      expect(boost12, closeTo(3.981, 0.01));

      // +20 dB => clamped at 4.0
      final boost20 = state.computeVolumeMultiplier(trackGainDb: 20.0);
      expect(boost20, equals(4.0));
    });

    test('Positive Pre-Amp with null track gain produces multiplier > 1.0', () {
      const state = ReplayGainState(
        mode: ReplayGainMode.track,
        preAmpGainDb: 6.0,
        preventClipping: false,
      );

      final mult = state.computeVolumeMultiplier(trackGainDb: null);
      expect(mult, greaterThan(1.0));
      expect(mult, closeTo(1.995, 0.01));
    });

    test('preventClipping caps positive boost at 1.0 / trackPeak when peak would clip', () {
      const state = ReplayGainState(
        mode: ReplayGainMode.track,
        preAmpGainDb: 6.0,
        preventClipping: true,
      );

      // Desired +6 dB (~1.995), but trackPeak = 0.8 => max allowed is 1.0 / 0.8 = 1.25.
      final capped = state.computeVolumeMultiplier(
        trackGainDb: 0.0,
        trackPeak: 0.8,
      );
      expect(capped, closeTo(1.25, 0.001));

      // Desired +6 dB (~1.995), trackPeak = 0.25 => max allowed is 4.0, so 1.995 is allowed.
      final uncapped = state.computeVolumeMultiplier(
        trackGainDb: 0.0,
        trackPeak: 0.25,
      );
      expect(uncapped, closeTo(1.995, 0.01));
    });

    test('preAmpGainDb applies even when ReplayGainMode.off, respecting 4.0 clamp and preventClipping', () {
      const offZero = ReplayGainState(
        mode: ReplayGainMode.off,
        preAmpGainDb: 0.0,
        preventClipping: true,
      );
      expect(offZero.computeVolumeMultiplier(trackGainDb: -8.0), equals(1.0));

      const offBoost = ReplayGainState(
        mode: ReplayGainMode.off,
        preAmpGainDb: 6.0,
        preventClipping: false,
      );
      // Track RG tag (-8.0) is ignored in off mode, only +6 dB preAmp applies.
      expect(
        offBoost.computeVolumeMultiplier(trackGainDb: -8.0),
        closeTo(1.995, 0.01),
      );

      const offClipped = ReplayGainState(
        mode: ReplayGainMode.off,
        preAmpGainDb: 6.0,
        preventClipping: true,
      );
      expect(
        offClipped.computeVolumeMultiplier(trackGainDb: -8.0, trackPeak: 0.8),
        closeTo(1.25, 0.001),
      );
    });
  });
}
