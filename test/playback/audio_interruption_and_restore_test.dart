import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/playback/audio_interruption_coordinator.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;

rust.Track _track(int id) => rust.Track(
  id: id,
  path: '/music/t$id.flac',
  title: 'Track $id',
  artist: 'Artist $id',
  album: 'Album $id',
  durationMs: 180000,
  format: 'FLAC',
  fileModified: 1000,
  addedAt: 1000,
  playCount: 0,
);

class _SpyPlaybackBackend extends PlaybackBackend {
  final _ctrl = StreamController<PlaybackStateData>.broadcast();
  PlaybackStateData _state = const PlaybackStateData();
  int setQueueCalls = 0;

  void simulateExternalPlay(rust.Track track) {
    _state = _state.copyWith(
      currentTrack: track,
      queue: [track],
      currentIndex: 0,
      isPlaying: true,
    );
    _ctrl.add(_state);
  }

  @override
  PlaybackStateData get currentState => _state;

  @override
  Stream<PlaybackStateData> get playbackStateStream => _ctrl.stream;

  @override
  Future<void> setQueue(
    List<rust.Track> tracks, {
    int initialIndex = 0,
    Duration initialPosition = Duration.zero,
    bool playImmediately = true,
    bool? shuffle,
    bool pickRandomStart = false,
    bool preserveOrderWhenShuffled = false,
  }) async {
    setQueueCalls++;
    _state = _state.copyWith(
      queue: tracks,
      currentIndex: initialIndex,
      currentTrack: tracks.isNotEmpty ? tracks[initialIndex] : null,
      position: initialPosition,
      isPlaying: playImmediately,
    );
    _ctrl.add(_state);
  }

  @override
  Future<void> play() async {
    _state = _state.copyWith(isPlaying: true);
    _ctrl.add(_state);
  }

  @override
  Future<void> pause() async {
    _state = _state.copyWith(isPlaying: false);
    _ctrl.add(_state);
  }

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

class _RaceTestPlaybackController extends PlaybackController {
  _RaceTestPlaybackController({
    required this.backend,
    required this.savedState,
    required this.resolvedTracks,
    this.onBeforeLoadCompleter,
  });

  final _SpyPlaybackBackend backend;
  final rust.SavedPlaybackState? savedState;
  final List<rust.Track> resolvedTracks;
  final Completer<void>? onBeforeLoadCompleter;
  int loadCalls = 0;

  @override
  Future<String> resolveDatabasePath() async => ':memory:';

  @override
  Future<PlaybackBackend> createBackend(String dbPath) async => backend;

  @override
  Future<rust.SavedPlaybackState?> loadSavedSessionFromStore(
    String dbPath,
  ) async {
    loadCalls++;
    if (onBeforeLoadCompleter != null) {
      await onBeforeLoadCompleter!.future;
    }
    return savedState;
  }

  @override
  Future<List<rust.Track>> resolveSessionTracks(
    String dbPath,
    List<int> ids,
  ) async => resolvedTracks;

  @override
  Future<void> persistSessionToStore({
    required String dbPath,
    required List<int> queueTrackIds,
    required int currentIndex,
    required int positionMs,
  }) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AudioInterruptionCoordinator', () {
    test(
      'ducks on transient duck chime without pausing, then unducks cleanly',
      () {
        final coord = AudioInterruptionCoordinator(duckOnInterruption: true);

        final begin = coord.onInterruptionBegin(
          AudioInterruptionType.duck,
          isPlaying: true,
        );
        expect(begin, InterruptionAction.duck);
        expect(coord.isDucked, isTrue);
        expect(coord.shouldResumeOnEnd, isFalse);

        final end = coord.onInterruptionEnd(AudioInterruptionType.duck);
        expect(end, InterruptionAction.unduck);
        expect(coord.isDucked, isFalse);
        expect(coord.shouldResumeOnEnd, isFalse);
      },
    );

    test(
      'pauses on transient pause loss and resumes when interruption ends',
      () {
        final coord = AudioInterruptionCoordinator();

        final begin = coord.onInterruptionBegin(
          AudioInterruptionType.pause,
          isPlaying: true,
        );
        expect(begin, InterruptionAction.pauseForInterruption);
        expect(coord.shouldResumeOnEnd, isTrue);

        final end = coord.onInterruptionEnd(AudioInterruptionType.pause);
        expect(end, InterruptionAction.resume);
        expect(coord.shouldResumeOnEnd, isFalse);
      },
    );

    test('manual pause during interruption cancels pending auto-resume', () {
      final coord = AudioInterruptionCoordinator();
      expect(
        coord.onInterruptionBegin(AudioInterruptionType.pause, isPlaying: true),
        InterruptionAction.pauseForInterruption,
      );
      coord.onManualPause();
      expect(
        coord.onInterruptionEnd(AudioInterruptionType.pause),
        InterruptionAction.none,
      );
    });

    test(
      'permanent loss (unknown) and becomingNoisy pause without auto-resuming',
      () {
        final coord = AudioInterruptionCoordinator(pauseOnNoisy: true);

        expect(
          coord.onInterruptionBegin(
            AudioInterruptionType.unknown,
            isPlaying: true,
          ),
          InterruptionAction.pausePermanent,
        );
        expect(coord.shouldResumeOnEnd, isFalse);
        expect(
          coord.onInterruptionEnd(AudioInterruptionType.unknown),
          InterruptionAction.none,
        );

        expect(
          coord.onBecomingNoisy(isPlaying: true),
          InterruptionAction.pausePermanent,
        );
        coord.configure(pauseOnNoisy: false);
        expect(coord.onBecomingNoisy(isPlaying: true), InterruptionAction.none);
      },
    );
  });

  group('PlaybackController.restoreLastSession', () {
    test(
      'runs at most once and never overwrites an active playing session',
      () async {
        SharedPreferences.setMockInitialValues({});
        final backend = _SpyPlaybackBackend();
        final gate = Completer<void>();
        final oldSaved = rust.SavedPlaybackState(
          queueTrackIds: Int64List.fromList([1, 2]),
          currentIndex: 0,
          positionMs: 12000,
        );

        late _RaceTestPlaybackController ctrl;
        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(() {
              ctrl = _RaceTestPlaybackController(
                backend: backend,
                savedState: oldSaved,
                resolvedTracks: [_track(1), _track(2)],
                onBeforeLoadCompleter: gate,
              );
              return ctrl;
            }),
          ],
        );
        addTearDown(container.dispose);

        // Start reading provider (hits await gate inside restoreLastSession).
        final future = container.read(playbackControllerProvider.future);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // Simulate user/widget starting playback of Track 99 while restore I/O is in flight.
        backend.simulateExternalPlay(_track(99));
        gate.complete();

        final result = await future;
        expect(ctrl.loadCalls, 1);
        // Old saved queue must NOT overwrite the live playing track.
        expect(backend.setQueueCalls, 0);
        expect(result.currentTrack?.id.toInt(), 99);
        expect(result.isPlaying, isTrue);

        // Calling restoreLastSession again is a strict no-op.
        await ctrl.restoreLastSession();
        expect(ctrl.loadCalls, 1);
        expect(backend.setQueueCalls, 0);
      },
    );
  });
}
