import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/playback/equalizer_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/src/rust/api/library.dart';

class _AppliedEqCall {
  const _AppliedEqCall({required this.enabled, required this.bandGainsDb});
  final bool enabled;
  final List<double> bandGainsDb;
}

class _FakeEqPlaybackBackend extends PlaybackBackend {
  _FakeEqPlaybackBackend({this.deviceInfo});

  final EqualizerDeviceInfo? deviceInfo;
  final List<_AppliedEqCall> applyCalls = [];
  final _stateController = StreamController<PlaybackStateData>.broadcast();

  @override
  Stream<PlaybackStateData> get playbackStateStream => _stateController.stream;

  @override
  PlaybackStateData get currentState => const PlaybackStateData();

  @override
  Future<EqualizerDeviceInfo?> getEqualizerInfo() async => deviceInfo;

  @override
  Future<void> applyEqualizer({
    required bool enabled,
    required List<double> bandGainsDb,
  }) async {
    applyCalls.add(
      _AppliedEqCall(
        enabled: enabled,
        bandGainsDb: List<double>.unmodifiable(bandGainsDb),
      ),
    );
  }

  @override
  Future<void> setQueue(
    List<Track> tracks, {
    int initialIndex = 0,
    Duration initialPosition = Duration.zero,
    bool playImmediately = true,
    bool? shuffle,
    bool pickRandomStart = false,
    bool preserveOrderWhenShuffled = false,
  }) async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<void> next() async {}

  @override
  Future<void> previous() async {}

  @override
  Future<void> jumpToIndex(int index) async {}

  @override
  Future<void> playNext(Track track) async {}

  @override
  Future<void> addToQueue(Track track) async {}

  @override
  Future<void> addAllToQueue(List<Track> tracks) async {}

  @override
  Future<void> reorderQueue(int oldIndex, int newIndex) async {}

  @override
  Future<void> removeFromQueue(int index) async {}

  @override
  Future<void> setShuffleMode(bool enabled) async {}

  @override
  Future<void> setRepeatMode(RepeatMode mode) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setMuted(bool muted) async {}

  @override
  Future<void> setReplayGainMultiplier(double multiplier) async {}

  @override
  Future<void> setPlaybackSpeed(double speed) async {}

  @override
  void setAudioBehavior({
    bool? pauseOnNoisy,
    bool? duckOnInterruption,
    bool? autoContinue,
  }) {}

  @override
  void clearError() {}

  @override
  Future<void> dispose() async {
    await _stateController.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'EqualizerController migrates legacy preset names to stable IDs',
    () async {
      SharedPreferences.setMockInitialValues({
        'eq_enabled': true,
        'eq_preset': 'Bass Boost',
        'eq_band_gains': ['6.0', '4.0', '0.0', '1.0', '2.0'],
      });

      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(equalizerControllerProvider);
      final ctrl = container.read(equalizerControllerProvider.notifier);
      await ctrl.waitForPendingIo();

      final state = container.read(equalizerControllerProvider);
      expect(state.enabled, isTrue);
      expect(state.presetName, EqualizerController.presetBassBoost);
      expect(state.bandGains, [6.0, 4.0, 0.0, 1.0, 2.0]);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('eq_preset'), EqualizerController.presetBassBoost);
    },
  );

  test(
    'EqualizerController clamps band gains and switches to custom preset',
    () async {
      SharedPreferences.setMockInitialValues({});

      final container = ProviderContainer();
      addTearDown(container.dispose);

      final ctrl = container.read(equalizerControllerProvider.notifier);
      await ctrl.waitForPendingIo();

      ctrl.setEnabled(true);
      ctrl.setBandGain(0, 25.0);
      ctrl.setBandGain(4, -30.0);
      ctrl.setBandGain(99, 5.0); // invalid index ignored
      await ctrl.waitForPendingIo();

      final state = container.read(equalizerControllerProvider);
      expect(state.enabled, isTrue);
      expect(state.presetName, EqualizerController.presetCustom);
      expect(state.bandGains[0], 12.0);
      expect(state.bandGains[4], -12.0);
    },
  );

  test('EqualizerController persists preset selection and band gains across restarts', () async {
    SharedPreferences.setMockInitialValues({});

    final c1 = ProviderContainer();
    final ctrl1 = c1.read(equalizerControllerProvider.notifier);
    await ctrl1.waitForPendingIo();

    ctrl1.setEnabled(true);
    ctrl1.selectPreset(EqualizerController.presetRock);
    await ctrl1.waitForPendingIo();
    c1.dispose();

    final c2 = ProviderContainer();
    addTearDown(c2.dispose);
    c2.read(equalizerControllerProvider);
    await c2.read(equalizerControllerProvider.notifier).waitForPendingIo();

    final loaded = c2.read(equalizerControllerProvider);
    expect(loaded.enabled, isTrue);
    expect(loaded.presetName, EqualizerController.presetRock);
    expect(loaded.bandGains, [4.0, 2.0, -1.0, 3.0, 5.0]);
  });

  test('EqualizerController calls applyEqualizer on setEnabled, selectPreset, setBandGain, and resetFlat', () async {
    SharedPreferences.setMockInitialValues({});
    final fakeBackend = _FakeEqPlaybackBackend(
      deviceInfo: const EqualizerDeviceInfo(
        bandCount: 5,
        centerFrequenciesHz: [60, 230, 910, 3600, 14000],
        minDecibels: -12.0,
        maxDecibels: 12.0,
      ),
    );

    final container = ProviderContainer();
    addTearDown(() async {
      container.dispose();
      await fakeBackend.dispose();
    });

    container
        .read(activePlaybackBackendProvider.notifier)
        .setBackend(fakeBackend);
    final ctrl = container.read(equalizerControllerProvider.notifier);
    await ctrl.waitForPendingIo();
    expect(fakeBackend.applyCalls.length, 1);
    expect(fakeBackend.applyCalls.last.enabled, isFalse);

    ctrl.setEnabled(true);
    await ctrl.waitForPendingIo();
    expect(fakeBackend.applyCalls.length, 2);
    expect(fakeBackend.applyCalls.last.enabled, isTrue);

    ctrl.selectPreset(EqualizerController.presetBassBoost);
    await ctrl.waitForPendingIo();
    expect(fakeBackend.applyCalls.length, 3);
    expect(fakeBackend.applyCalls.last.bandGainsDb, [6.0, 4.0, 0.0, 1.0, 2.0]);

    ctrl.setBandGain(2, 3.5);
    await ctrl.waitForPendingIo();
    expect(fakeBackend.applyCalls.length, 4);
    expect(fakeBackend.applyCalls.last.bandGainsDb[2], 3.5);

    ctrl.resetFlat();
    await ctrl.waitForPendingIo();
    expect(fakeBackend.applyCalls.length, 5);
    expect(fakeBackend.applyCalls.last.bandGainsDb, [0.0, 0.0, 0.0, 0.0, 0.0]);
    expect(
      container.read(equalizerControllerProvider).presetName,
      EqualizerController.presetFlat,
    );
  });

  test('EqualizerController adapts to device min/max dB and non-default band count', () async {
    SharedPreferences.setMockInitialValues({});
    final fakeBackend = _FakeEqPlaybackBackend(
      deviceInfo: const EqualizerDeviceInfo(
        bandCount: 7,
        centerFrequenciesHz: [50, 125, 315, 750, 2000, 6000, 14000],
        minDecibels: -10.0,
        maxDecibels: 5.0,
      ),
    );

    final container = ProviderContainer();
    addTearDown(() async {
      container.dispose();
      await fakeBackend.dispose();
    });

    container
        .read(activePlaybackBackendProvider.notifier)
        .setBackend(fakeBackend);
    final ctrl = container.read(equalizerControllerProvider.notifier);
    await ctrl.waitForPendingIo();

    var state = container.read(equalizerControllerProvider);
    expect(state.bandGains.length, 7);
    expect(state.minDecibels, -10.0);
    expect(state.maxDecibels, 5.0);
    expect(state.centerFrequenciesHz, [50, 125, 315, 750, 2000, 6000, 14000]);

    ctrl.selectPreset(EqualizerController.presetBassBoost);
    await ctrl.waitForPendingIo();
    state = container.read(equalizerControllerProvider);
    expect(state.bandGains.length, 7);
    // Bass boost starts at 6.0 dB, clamped to device maxDecibels (5.0).
    expect(state.bandGains.first, 5.0);

    ctrl.setBandGain(0, 9.0);
    ctrl.setBandGain(6, -15.0);
    await ctrl.waitForPendingIo();
    state = container.read(equalizerControllerProvider);
    expect(state.bandGains[0], 5.0);
    expect(state.bandGains[6], -10.0);
  });
}
