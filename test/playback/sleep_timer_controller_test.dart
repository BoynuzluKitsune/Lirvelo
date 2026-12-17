import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/playback_session.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/playback/sleep_timer_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;

class _SpyPlaybackBackend extends PlaybackBackend {
  final _ctrl = StreamController<PlaybackStateData>.broadcast();
  PlaybackStateData _state = const PlaybackStateData(
    isPlaying: true,
    volume: 0.8,
    isMuted: true,
  );
  int pauseCalls = 0;

  @override
  PlaybackStateData get currentState => _state;

  @override
  Stream<PlaybackStateData> get playbackStateStream => _ctrl.stream;

  @override
  Future<void> pause() async {
    pauseCalls++;
    _state = _state.copyWith(isPlaying: false);
    _ctrl.add(_state);
  }

  @override
  Future<void> play() async {}

  @override
  Future<void> setVolume(double volume) async {
    _state = _state.copyWith(volume: volume);
    _ctrl.add(_state);
  }

  @override
  Future<void> setMuted(bool muted) async {
    _state = _state.copyWith(isMuted: muted);
    _ctrl.add(_state);
  }

  @override
  Future<void> setQueue(
    List<rust.Track> tracks, {
    int initialIndex = 0,
    Duration initialPosition = Duration.zero,
    bool playImmediately = true,
    bool? shuffle,
    bool pickRandomStart = false,
    bool preserveOrderWhenShuffled = false,
  }) async {}

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<void> next() async {}

  @override
  Future<void> previous() async {}

  @override
  Future<void> jumpToIndex(int index) async {}

  @override
  Future<void> playNext(rust.Track track) async {}

  @override
  Future<void> addToQueue(rust.Track track) async {}

  @override
  Future<void> addAllToQueue(List<rust.Track> tracks) async {}

  @override
  Future<void> reorderQueue(int oldIndex, int newIndex) async {}

  @override
  Future<void> removeFromQueue(int index) async {}

  @override
  Future<void> setShuffleMode(bool enabled) async {}

  @override
  Future<void> setRepeatMode(RepeatMode mode) async {}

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
  void setAutoContinueTrackFetcher(
    Future<List<rust.Track>> Function(Set<int> excludeIds)? fetcher,
  ) {}

  @override
  void clearError() {}

  @override
  Future<void> dispose() async {
    await _ctrl.close();
  }
}

class _TestPlaybackController extends PlaybackController {
  _TestPlaybackController(this.backend);
  final _SpyPlaybackBackend backend;

  @override
  Future<String> resolveDatabasePath() async => ':memory:';

  @override
  Future<PlaybackBackend> createBackend(String dbPath) async => backend;

  @override
  Future<rust.SavedPlaybackState?> loadSavedSessionFromStore(
    String dbPath,
  ) async => null;

  @override
  Future<List<rust.Track>> resolveSessionTracks(
    String dbPath,
    List<int> ids,
  ) async => const [];

  @override
  Future<PlaybackSession?> readSessionSnapshot() async => null;

  @override
  Future<void> writeSessionSnapshot(PlaybackSession session) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('sleep fade is linear in decibels over a 60 dB range', () {
    expect(sleepFadeGain(0), 1);
    expect(sleepFadeGain(0.5), closeTo(0.0316228, 0.0000001));
    expect(sleepFadeGain(1), 0.001);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('SleepTimerController computes remaining from absolute _endsAt without drift', () async {
    var fakeNow = DateTime(2026, 12, 9, 12, 0, 0);
    final spy = _SpyPlaybackBackend();
    final container = ProviderContainer(
      overrides: [
        playbackControllerProvider.overrideWith(
          () => _TestPlaybackController(spy),
        ),
        sleepTimerClockProvider.overrideWithValue(() => fakeNow),
      ],
    );
    addTearDown(container.dispose);

    await container.read(playbackControllerProvider.future);
    final ctrl = container.read(sleepTimerControllerProvider.notifier);

    ctrl.startTimer(5);
    expect(ctrl.endsAt, DateTime(2026, 12, 9, 12, 5, 0));
    expect(container.read(sleepTimerControllerProvider).remainingSeconds, 300);

    // Simulate OS/background suspension jumping clock ahead by 3m 45s.
    fakeNow = fakeNow.add(const Duration(minutes: 3, seconds: 45));
    ctrl.onTick();
    expect(container.read(sleepTimerControllerProvider).remainingSeconds, 75);
    expect(spy.pauseCalls, 0);

    // Advance past deadline -> expires cleanly and pauses playback.
    fakeNow = fakeNow.add(const Duration(seconds: 75));
    ctrl.onTick();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(spy.pauseCalls, 1);
    ctrl.startTimer(137);
    expect(container.read(sleepTimerControllerProvider).remainingSeconds, 8220);
    ctrl.cancelTimer();
    expect(ctrl.endsAt, isNull);
    expect(container.read(sleepTimerControllerProvider).isActive, isFalse);
  });

  test(
    'SleepTimerController cancelTimer clears deadline and prevents pause',
    () async {
      var fakeNow = DateTime(2026, 12, 9, 12, 0, 0);
      final spy = _SpyPlaybackBackend();
      final container = ProviderContainer(
        overrides: [
          playbackControllerProvider.overrideWith(
            () => _TestPlaybackController(spy),
          ),
          sleepTimerClockProvider.overrideWithValue(() => fakeNow),
        ],
      );
      addTearDown(container.dispose);

      await container.read(playbackControllerProvider.future);
      final ctrl = container.read(sleepTimerControllerProvider.notifier);

      ctrl.startTimer(2);
      expect(container.read(sleepTimerControllerProvider).isActive, isTrue);

      ctrl.cancelTimer();
      expect(ctrl.endsAt, isNull);
      expect(container.read(sleepTimerControllerProvider).isActive, isFalse);
      expect(
        container.read(sleepTimerControllerProvider).remainingSeconds,
        isNull,
      );

      fakeNow = fakeNow.add(const Duration(minutes: 5));
      ctrl.onTick();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(spy.pauseCalls, 0);
    },
  );

  test('SleepTimerController addMinutes extends active deadline and starts when inactive', () async {
    var fakeNow = DateTime(2026, 12, 9, 12, 0, 0);
    final spy = _SpyPlaybackBackend();
    final container = ProviderContainer(
      overrides: [
        playbackControllerProvider.overrideWith(
          () => _TestPlaybackController(spy),
        ),
        sleepTimerClockProvider.overrideWithValue(() => fakeNow),
      ],
    );
    addTearDown(container.dispose);

    await container.read(playbackControllerProvider.future);
    final ctrl = container.read(sleepTimerControllerProvider.notifier);

    // Inactive -> starts a new timer.
    ctrl.addMinutes(3);
    expect(ctrl.endsAt, DateTime(2026, 12, 9, 12, 3, 0));
    expect(container.read(sleepTimerControllerProvider).remainingSeconds, 180);

    // Active -> extends existing _endsAt.
    fakeNow = fakeNow.add(const Duration(seconds: 30));
    ctrl.addMinutes(2);
    expect(ctrl.endsAt, DateTime(2026, 12, 9, 12, 5, 0));
    expect(container.read(sleepTimerControllerProvider).remainingSeconds, 270);
  });

  test(
    'SleepTimerController setEndOfTrack clears countdown deadline',
    () async {
      final fakeNow = DateTime(2026, 12, 9, 12, 0, 0);
      final spy = _SpyPlaybackBackend();
      final container = ProviderContainer(
        overrides: [
          playbackControllerProvider.overrideWith(
            () => _TestPlaybackController(spy),
          ),
          sleepTimerClockProvider.overrideWithValue(() => fakeNow),
        ],
      );
      addTearDown(container.dispose);

      await container.read(playbackControllerProvider.future);
      final ctrl = container.read(sleepTimerControllerProvider.notifier);

      ctrl.startTimer(10);
      ctrl.setEndOfTrack();
      expect(ctrl.endsAt, isNull);
      final st = container.read(sleepTimerControllerProvider);
      expect(st.isEndOfTrack, isTrue);
      expect(st.remainingSeconds, isNull);
      expect(st.isActive, isTrue);
    },
  );

  test(
    'SleepTimerController uses coarse 1s foreground, single-shot background, 250ms fade, and 0 periodic timers for end-of-track',
    () async {
      var fakeNow = DateTime(2026, 12, 16, 12, 0, 0);
      final spy = _SpyPlaybackBackend();
      final container = ProviderContainer(
        overrides: [
          playbackControllerProvider.overrideWith(
            () => _TestPlaybackController(spy),
          ),
          sleepTimerClockProvider.overrideWithValue(() => fakeNow),
        ],
      );
      addTearDown(container.dispose);

      await container.read(playbackControllerProvider.future);
      final ctrl = container.read(sleepTimerControllerProvider.notifier);

      // Foreground countdown schedules coarse 1s delay (not 250ms).
      ctrl.startTimer(5);
      expect(ctrl.lastScheduledDelay, const Duration(seconds: 1));

      // Background transitions to single-shot directly to the 2.5s fade window.
      container.read(appForegroundProvider.notifier).setForeground(false);
      expect(
        ctrl.lastScheduledDelay,
        const Duration(minutes: 5) - const Duration(milliseconds: 2500),
      );

      // Entering final 2.5s switches to <=250ms fade cadence.
      container.read(appForegroundProvider.notifier).setForeground(true);
      fakeNow = fakeNow.add(
        const Duration(minutes: 4, seconds: 58),
      ); // 2000ms left
      ctrl.onTick();
      expect(ctrl.lastScheduledDelay, const Duration(milliseconds: 250));

      // Adding minutes exits fade window and returns to 1s coarse cadence.
      ctrl.addMinutes(2);
      expect(ctrl.lastScheduledDelay, const Duration(seconds: 1));

      // End-of-track mode uses 0 periodic timers.
      ctrl.setEndOfTrack();
      expect(ctrl.lastScheduledDelay, isNull);
      ctrl.cancelTimer();
    },
  );
}
