import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/library/library_refresh.dart';
import 'package:lirvelo/playback/audio_interruption_coordinator.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/playback_session.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;

rust.Track _track(int id, {int durationMs = 180000}) => rust.Track(
  id: id,
  path: '/music/t$id.flac',
  title: 'Track $id',
  artist: 'Artist $id',
  album: 'Album $id',
  durationMs: durationMs,
  format: 'FLAC',
  fileModified: 1000,
  addedAt: 1000,
  playCount: 0,
);

List<rust.Track> _duplicatePair() => [
  _track(1),
  rust.Track(
    id: 2,
    path: '/other/copy.flac',
    title: 'Track 1',
    artist: 'Artist 1',
    album: 'Album 1',
    durationMs: 180000,
    format: 'FLAC',
    fileModified: 1000,
    addedAt: 1000,
    playCount: 0,
  ),
];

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
      isShuffleEnabled: shuffle,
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
  Future<void> setRepeatMode(RepeatMode mode) async {
    _state = _state.copyWith(repeatMode: mode);
  }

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

  Future<List<rust.Track>> Function(Set<int>)? autoContinueFetcher;

  @override
  void setAutoContinueTrackFetcher(
    Future<List<rust.Track>> Function(Set<int> excludeIds)? fetcher,
  ) {
    autoContinueFetcher = fetcher;
  }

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
    this.snapshot,
    this.widgetSync = false,
  });

  final _SpyPlaybackBackend backend;
  final rust.SavedPlaybackState? savedState;
  final List<rust.Track> resolvedTracks;
  final Completer<void>? onBeforeLoadCompleter;
  final PlaybackSession? snapshot;
  final bool widgetSync;
  List<rust_pl.Playlist> widgetPlaylists = [];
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
  Future<PlaybackSession?> readSessionSnapshot() async => snapshot;

  @override
  Future<List<rust.Track>> loadWidgetLibraryTracks(String dbPath) async =>
      resolvedTracks;

  @override
  Future<List<rust_pl.Playlist>> loadWidgetPlaylists(String dbPath) async =>
      widgetPlaylists;

  @override
  bool get supportsWidgetSync => widgetSync;

  @override
  Future<void> writeSessionSnapshot(PlaybackSession session) async {}
}

class _RefreshLibrary extends LibraryController {
  int loads = 0;

  @override
  Future<void> ensureDatabase() async {}

  @override
  Future<String> fetchPermissionStatus() async => 'granted';

  @override
  Future<LibraryState> loadFromDatabase(LibraryState current) async =>
      current.copyWith(tracks: [_track(++loads)]);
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
    test('restores the persisted active ID ahead of a stale index', () async {
      SharedPreferences.setMockInitialValues({});
      final backend = _SpyPlaybackBackend();
      final controller = _RaceTestPlaybackController(
        backend: backend,
        savedState: null,
        resolvedTracks: [_track(2), _track(3)],
        snapshot: const PlaybackSession(
          queueTrackIds: [1, 2, 3],
          trackId: 3,
          currentIndex: 1,
          positionMs: 8000,
          shuffle: true,
          repeatMode: RepeatMode.one,
        ),
      );
      final container = ProviderContainer(
        overrides: [playbackControllerProvider.overrideWith(() => controller)],
      );
      addTearDown(container.dispose);

      final playback = await container.read(playbackControllerProvider.future);
      expect(playback.currentTrack?.id, 3);
      expect(playback.position, const Duration(seconds: 8));
      expect(playback.isShuffleEnabled, isTrue);
      expect(playback.repeatMode, RepeatMode.one);
      expect(controller.loadCalls, 0);
    });

    test(
      'session snapshots serialize whole writes, including an empty queue',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'lirvelo-session-test-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final path = '${directory.path}/library.sqlite';
        final store = PlaybackSessionStore(path);
        expect(await store.read(), isNull);
        const first = PlaybackSession(
          queueTrackIds: [6, 8],
          trackId: 8,
          currentIndex: 1,
          positionMs: 6000,
          shuffle: true,
          repeatMode: RepeatMode.all,
        );
        const cleared = PlaybackSession(
          queueTrackIds: [],
          trackId: null,
          currentIndex: 0,
          positionMs: 0,
          shuffle: false,
          repeatMode: RepeatMode.off,
        );
        final writes = [store.write(first), store.write(cleared)];
        expect((await store.read())?.encode(), cleared.encode());
        await Future.wait(writes);
        expect(
          (await PlaybackSessionStore(path).read())?.encode(),
          cleared.encode(),
        );
        await store.write(first);
        expect(
          (await PlaybackSessionStore(path).read())?.encode(),
          first.encode(),
        );
      },
    );

    test('auto-continue filters copies before excluding recent IDs', () async {
      SharedPreferences.setMockInitialValues({});
      final backend = _SpyPlaybackBackend();
      final controller = _RaceTestPlaybackController(
        backend: backend,
        savedState: null,
        resolvedTracks: [
          ..._duplicatePair(),
          _track(3),
          _track(4, durationMs: 1000),
        ],
      );
      final container = ProviderContainer(
        overrides: [playbackControllerProvider.overrideWith(() => controller)],
      );
      addTearDown(container.dispose);
      await container.read(playbackControllerProvider.future);
      final filters = container.read(libraryFilterProvider.notifier);
      await Future<void>.delayed(Duration.zero);
      await filters.setMinDurationSec(30);
      await filters.setHideDuplicates(true);
      final fetch = backend.autoContinueFetcher!;
      final visible = await fetch(<int>{});
      expect(visible, hasLength(2));
      final winner = visible.singleWhere((t) => t.id != 3).id.toInt();
      final recent = {winner};
      final next = selectAutoContinueTracks(
        libraryTracks: await fetch(recent),
        excludeTrackIds: recent,
        lastPlayedTrackId: winner,
      );
      expect(next.map((t) => t.id), [3]);
      await filters.setHideDuplicates(false);
      final unfiltered = await fetch(recent);
      expect(unfiltered.map((t) => t.id), unorderedEquals([1, 2, 3]));
    });

    test('widget shuffle follows the library duplicate preference', () async {
      SharedPreferences.setMockInitialValues({});
      final backend = _SpyPlaybackBackend();
      final controller = _RaceTestPlaybackController(
        backend: backend,
        savedState: null,
        resolvedTracks: _duplicatePair(),
      );
      final container = ProviderContainer(
        overrides: [playbackControllerProvider.overrideWith(() => controller)],
      );
      addTearDown(container.dispose);
      await container.read(playbackControllerProvider.future);
      final filters = container.read(libraryFilterProvider.notifier);
      await Future<void>.delayed(Duration.zero);
      const action = 'com.lirvelo.app.WIDGET_PLAY_SHUFFLED_ALL';
      await filters.setHideDuplicates(true);
      await controller.handleWidgetActionArguments(action);
      expect(backend.currentState.queue, hasLength(1));
      await filters.setHideDuplicates(false);
      await controller.handleWidgetActionArguments(action);
      expect(backend.currentState.queue, hasLength(2));
    });

    test(
      'empty widget play respects filters and starts once tracks are allowed',
      () async {
        SharedPreferences.setMockInitialValues({});
        final backend = _SpyPlaybackBackend();
        final controller = _RaceTestPlaybackController(
          backend: backend,
          savedState: null,
          resolvedTracks: [_track(1, durationMs: 1000)],
        );
        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(() => controller),
          ],
        );
        addTearDown(container.dispose);
        await container.read(playbackControllerProvider.future);
        container.read(libraryFilterProvider);
        await Future<void>.delayed(Duration.zero);
        const action = 'com.lirvelo.app.WIDGET_PLAY_PAUSE';
        await controller.handleWidgetActionArguments(action);
        expect(backend.setQueueCalls, 0);
        await container
            .read(libraryFilterProvider.notifier)
            .setMinDurationSec(0);
        expect(container.read(libraryFilterProvider).minTrackDurationSec, 0);
        await controller.handleWidgetActionArguments(action);
        expect(backend.setQueueCalls, 1);
      },
    );

    test(
      'one backup signal reloads library data and syncs widget shortcuts',
      () async {
        SharedPreferences.setMockInitialValues({});
        final messages = <Object?>[];
        const channel = MethodChannel('com.lirvelo.app/widgets');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'syncFullWidgetState') {
            messages.add(call.arguments);
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final library = _RefreshLibrary();
        final controller = _RaceTestPlaybackController(
          backend: _SpyPlaybackBackend(),
          savedState: null,
          resolvedTracks: [],
          widgetSync: true,
        );
        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(() => controller),
            libraryProvider.overrideWith(() => library),
          ],
        );
        addTearDown(container.dispose);
        await container.read(libraryProvider.future);
        await container.read(playbackControllerProvider.future);
        controller.widgetPlaylists = [
          const rust_pl.Playlist(
            id: 1,
            name: 'Restored Mix',
            trackCount: 2,
            createdAt: 0,
            updatedAt: 1,
          ),
        ];
        container.read(libraryRefreshProvider.notifier).backupRestored();
        await Future<void>.delayed(Duration.zero);
        expect(library.loads, 2);
        expect(container.read(libraryProvider).value?.tracks.single.id, 2);
        expect(messages.last.toString(), contains('Restored Mix'));
      },
    );

    for (final (savedIndex, expectedPosition) in [
      (1, const Duration(seconds: 12)),
      (0, Duration.zero),
    ]) {
      test(
        'restores the correct track and position with filtered index $savedIndex',
        () async {
          SharedPreferences.setMockInitialValues({});
          final backend = _SpyPlaybackBackend();
          final container = ProviderContainer(
            overrides: [
              playbackControllerProvider.overrideWith(
                () => _RaceTestPlaybackController(
                  backend: backend,
                  savedState: rust.SavedPlaybackState(
                    queueTrackIds: Int64List.fromList([1, 2, 3]),
                    currentIndex: savedIndex,
                    positionMs: 12000,
                  ),
                  resolvedTracks: [_track(2), _track(3)],
                ),
              ),
            ],
          );
          addTearDown(container.dispose);

          final result = await container.read(
            playbackControllerProvider.future,
          );
          expect(result.currentTrack?.id, 2);
          expect(result.position, expectedPosition);
          expect(result.isPlaying, isFalse);
        },
      );
    }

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
