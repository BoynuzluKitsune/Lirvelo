import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/playback/external_audio.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/playback_session.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _SessionSpyBackend extends PlaybackBackend {
  final _ctrl = StreamController<PlaybackStateData>.broadcast();
  PlaybackStateData _state = const PlaybackStateData();

  void emit(PlaybackStateData next) {
    _state = next;
    _ctrl.add(next);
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
    _state = _state.copyWith(
      queue: tracks,
      currentIndex: initialIndex,
      currentTrack: tracks.isNotEmpty ? tracks[initialIndex] : null,
      position: initialPosition,
      isPlaying: playImmediately,
      isShuffleEnabled: shuffle ?? false,
    );
    _ctrl.add(_state);
  }

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {
    _state = _state.copyWith(isPlaying: false);
    _ctrl.add(_state);
  }

  @override
  Future<void> seek(Duration position) async {
    _state = _state.copyWith(position: position);
    _ctrl.add(_state);
  }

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
  void clearError() {}

  @override
  Future<void> dispose() async {
    await _ctrl.close();
  }
}

class _CountingQueue extends ListBase<rust.Track> {
  _CountingQueue(this._tracks);
  final List<rust.Track> _tracks;
  int reads = 0;

  @override
  int get length => _tracks.length;
  @override
  set length(int value) => throw UnsupportedError('immutable');
  @override
  rust.Track operator [](int index) {
    reads++;
    return _tracks[index];
  }

  @override
  void operator []=(int index, rust.Track value) =>
      throw UnsupportedError('immutable');
}

// Keep the production read path to exercise the real on-disk revision.
class _DiskSessionController extends PlaybackController {
  _DiskSessionController(this.backend, this.db);
  Future<PlaybackSession?> readSessionSnapshotForTest() => readSessionSnapshot();
  final _SessionSpyBackend backend;
  final String db;
  @override
  Future<String> resolveDatabasePath() async => db;
  @override
  Future<PlaybackBackend> createBackend(String dbPath) async => backend;
  @override
  Future<List<rust.Track>> resolveSessionTracks(
    String dbPath,
    List<int> ids,
  ) async => ids.where((id) => id != 1).map(_track).toList();
  @override
  Future<List<rust_pl.Playlist>> loadWidgetPlaylists(String dbPath) async =>
      const [];
  @override
  bool get supportsWidgetSync => false;
}

class _SessionTestController extends PlaybackController {
  _SessionTestController({
    required this.backend,
    required this.dbPath,
    required this.store,
    required this.clock,
    this.onWriteSnapshot,
  });

  final _SessionSpyBackend backend;
  final String dbPath;
  final PlaybackSessionStore store;
  final DateTime Function() clock;
  final Future<void> Function(PlaybackSession session)? onWriteSnapshot;

  int structuralWrites = 0;
  int positionWrites = 0;

  @override
  DateTime Function() get sessionClock => clock;

  @override
  Future<String> resolveDatabasePath() async => dbPath;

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
  Future<List<rust_pl.Playlist>> loadWidgetPlaylists(String dbPath) async =>
      const [];

  @override
  bool get supportsWidgetSync => false;

  @override
  Future<PlaybackSession?> readSessionSnapshot() => store.read();

  @override
  Future<void> writeSessionSnapshot(PlaybackSession session) {
    structuralWrites++;
    final hook = onWriteSnapshot;
    if (hook != null) return hook(session);
    return store.write(session);
  }

  @override
  Future<void> writeSessionPosition({
    required int? trackId,
    required int currentIndex,
    required int positionMs,
  }) {
    positionWrites++;
    return store.writePosition(
      trackId: trackId,
      currentIndex: currentIndex,
      positionMs: positionMs,
    );
  }
}

rust.Track _track(int id) => rust.Track(
  id: id,
  path: '/music/t$id.flac',
  title: 'Track $id',
  artist: 'Artist $id',
  album: 'Album $id',
  durationMs: 180000,
  format: 'FLAC',
  fileModified: 1,
  addedAt: 1,
  fileSize: 1024,
  playCount: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('lirvelo_sess_v15_');
  });

  tearDownAll(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('queue snapshots stay immutable across structural edits', () async {
    for (final shuffled in [false, true]) {
      final q = QueueManager(
        tracks: [_track(1), _track(2), _track(3)],
        isShuffleEnabled: shuffled,
      );
      void edit(void Function() action) {
        final before = q.effectiveQueue;
        final saved = before.map((t) => t.id).toList();
        action();
        expect(q.effectiveQueue, isNot(same(before)));
        expect(before.map((t) => t.id), saved);
        expect(() => before.clear(), throwsUnsupportedError);
      }

      final initial = q.effectiveQueue;
      q.jumpToIndex(1);
      q.setRepeatMode(RepeatMode.all);
      expect(q.effectiveQueue, same(initial));
      edit(() => q.reorderQueue(0, 2));
      edit(() => q.playNext(_track(4)));
      edit(() => q.addToQueue(_track(5)));
      edit(() => q.addAllToQueue([_track(6), _track(7)]));
      edit(() => q.removeFromQueue(0));
      edit(q.keepOnlyCurrent);
      edit(() => q.setQueue([_track(3), _track(1), _track(2)]));
      edit(() => q.setShuffleMode(!shuffled));
      final beforeLive = q.effectiveQueue;
      await q.shuffleInPlace(shuffled, (_, order) async {
        expect(order, hasLength(3));
      });
      expect(q.effectiveQueue, isNot(same(beforeLive)));
      edit(() => q.restoreShuffledQueueState(true));
    }
  });

  test('partial restore preserves disk slots across repeated IDs', () async {
    SharedPreferences.setMockInitialValues({});
    final db = p.join(tempDir.path, 'missing.sqlite');
    await PlaybackSessionStore(db).write(const PlaybackSession(
      queueTrackIds: [1, 2, 3, 2],
      trackId: 2,
      currentIndex: 3,
      positionMs: 12000,
      shuffle: false,
      repeatMode: RepeatMode.off,
    ));
    final backend = _SessionSpyBackend();
    final ctrl = _DiskSessionController(backend, db);
    final container = ProviderContainer(
      overrides: [playbackControllerProvider.overrideWith(() => ctrl)],
    );
    addTearDown(container.dispose);
    await container.read(playbackControllerProvider.future);
    expect(backend.currentState.currentTrack?.id, 2);
    expect(backend.currentState.currentIndex, 2);
    expect(backend.currentState.position.inSeconds, 12);
    backend.emit(backend.currentState.copyWith(
      position: const Duration(seconds: 47),
      isPlaying: true,
    ));
    await Future<void>.delayed(Duration.zero);
    // Wait for the controller's own write queue to drain.
    final session = await ctrl.readSessionSnapshotForTest();
    expect(session?.queueTrackIds, [1, 2, 3, 2]);
    expect(session?.currentIndex, 3);
    expect(session?.trackId, 2);
    expect(session?.positionMs, 47000);

    // A deliberate queue edit creates a new revision with its own slot map.
    await backend.setQueue([_track(3), _track(2)]);
    await Future<void>.delayed(Duration.zero);
    await ctrl.readSessionSnapshotForTest();
    backend.emit(backend.currentState.copyWith(
      isPlaying: false,
      position: const Duration(seconds: 18),
    ));
    await Future<void>.delayed(Duration.zero);
    final edited = await ctrl.readSessionSnapshotForTest();
    expect(edited?.queueTrackIds, [3, 2]);
    expect(edited?.trackId, 3);
    expect(edited?.currentIndex, 0);
    expect(edited?.positionMs, 18000);
  });

  test('failed full save retries on pause without a tick storm', () async {
    SharedPreferences.setMockInitialValues({});
    final dir = Directory(p.join(tempDir.path, 'offline'));
    final db = p.join(dir.path, 'retry.sqlite');
    final backend = _SessionSpyBackend();
    final store = PlaybackSessionStore(db);
    final ctrl = _SessionTestController(
      backend: backend, dbPath: db, store: store, clock: DateTime.now,
    );
    final container = ProviderContainer(
      overrides: [playbackControllerProvider.overrideWith(() => ctrl)],
    );
    addTearDown(container.dispose);
    await container.read(playbackControllerProvider.future);
    await backend.setQueue([_track(1), _track(2)]);
    await Future<void>.delayed(Duration.zero);
    expect(await store.read(), isNull);
    await dir.create();
    for (var i = 1; i <= 10; i++) {
      backend.emit(backend.currentState.copyWith(position: Duration(seconds: i)));
    }
    await Future<void>.delayed(Duration.zero);
    expect(ctrl.structuralWrites, 1);
    await backend.pause();
    await Future<void>.delayed(Duration.zero);
    final session = await store.read();
    expect(ctrl.structuralWrites, 2);
    expect(session?.queueTrackIds, [1, 2]);
    expect(session?.positionMs, 10000);
  });

  test('pause queued during a failing full save retries once it settles', () async {
    SharedPreferences.setMockInitialValues({});
    final db = p.join(tempDir.path, 'inflight_retry.sqlite');
    final backend = _SessionSpyBackend();
    final store = PlaybackSessionStore(db);
    final firstStarted = Completer<void>();
    final releaseFirst = Completer<void>();
    final secondDone = Completer<void>();
    var calls = 0;
    final ctrl = _SessionTestController(
      backend: backend,
      dbPath: db,
      store: store,
      clock: DateTime.now,
      onWriteSnapshot: (session) async {
        calls++;
        if (calls == 1) {
          firstStarted.complete();
          await releaseFirst.future;
          throw const FileSystemException('simulated write failure');
        }
        await store.write(session);
        if (!secondDone.isCompleted) secondDone.complete();
      },
    );
    final container = ProviderContainer(
      overrides: [playbackControllerProvider.overrideWith(() => ctrl)],
    );
    addTearDown(container.dispose);
    await container.read(playbackControllerProvider.future);

    await backend.setQueue([_track(1), _track(2)]);
    await firstStarted.future;
    backend.emit(
      backend.currentState.copyWith(position: const Duration(seconds: 23)),
    );
    await backend.pause();
    await Future<void>.delayed(Duration.zero);
    expect(calls, 1);

    releaseFirst.complete();
    await secondDone.future.timeout(const Duration(seconds: 2));
    final session = await store.read();
    expect(ctrl.structuralWrites, 2);
    expect(session?.queueTrackIds, [1, 2]);
    expect(session?.positionMs, 23000);
  });

  test('steady ticks do not walk 10k tracks, same-size reorder persists', () async {
    SharedPreferences.setMockInitialValues({});
    final db = p.join(tempDir.path, 'steady.sqlite');
    final backend = _SessionSpyBackend();
    final store = PlaybackSessionStore(db);
    final ctrl = _SessionTestController(
      backend: backend, dbPath: db, store: store, clock: () => DateTime(2026),
    );
    final container = ProviderContainer(
      overrides: [playbackControllerProvider.overrideWith(() => ctrl)],
    );
    addTearDown(container.dispose);
    await container.read(playbackControllerProvider.future);
    final tracks = List.generate(10000, (i) => _track(i + 1));
    final queue = _CountingQueue(tracks);
    await backend.setQueue(queue);
    await Future<void>.delayed(Duration.zero);
    await store.read();
    queue.reads = 0;
    for (var i = 1; i <= 20; i++) {
      backend.emit(backend.currentState.copyWith(position: Duration(seconds: i)));
    }
    await Future<void>.delayed(Duration.zero);
    expect(queue.reads, lessThan(queue.length));
    expect(ctrl.structuralWrites, 1);
    await backend.setQueue(tracks.reversed.toList());
    await Future<void>.delayed(Duration.zero);
    expect((await store.read())?.queueTrackIds.first, 10000);
    expect(ctrl.structuralWrites, 2);
  });

  test('external files play without indexing or replacing the saved session', () async {
    SharedPreferences.setMockInitialValues({});
    final db = p.join(tempDir.path, 'external.sqlite');
    final backend = _SessionSpyBackend();
    final ctrl = _SessionTestController(
      backend: backend, dbPath: db, store: PlaybackSessionStore(db), clock: DateTime.now,
    );
    final container = ProviderContainer(overrides: [
      playbackControllerProvider.overrideWith(() => ctrl),
    ]);
    addTearDown(container.dispose);
    await container.read(playbackControllerProvider.future);
    final file = await File(p.join(tempDir.path, 'Track.WAV')).writeAsBytes([1]);
    final existing = rust.Track(id: 42, title: 'Indexed', path: file.path,
        fileModified: 1, addedAt: 1, playCount: 0);
    final library = List<rust.Track>.unmodifiable([existing]);
    final external = ExternalAudio(
      (lookup) async {
        for (final track in library) {
          if (p.equals(track.path, lookup)) return track;
        }
        return null;
      },
      ctrl.playTrackList,
    );
    addTearDown(external.dispose);
    await external.open(file.path);
    await Future<void>.delayed(Duration.zero);
    expect(backend.currentState.currentTrack, same(existing));
    expect(backend.currentState.isPlaying, isTrue);
    final writes = ctrl.structuralWrites;
    expect(writes, greaterThan(0));
    await external.open('content://provider/42', name: 'Provider.flac');
    await Future<void>.delayed(Duration.zero);
    final temporary = backend.currentState.currentTrack!;
    expect(isExternalContent(temporary), isTrue);
    expect(temporary.title, 'Provider');
    expect(backend.currentState.isPlaying, isTrue);
    await backend.pause();
    await Future<void>.delayed(Duration.zero);
    expect(ctrl.structuralWrites, writes);
    expect(ctrl.positionWrites, 0);
    final other = await File(p.join(tempDir.path, 'Other.mp3')).writeAsBytes([2]);
    await external.open(other.path);
    final transient = backend.currentState.currentTrack!;
    expect(transient.id, lessThan(0));
    expect(transient.path, other.path);
    await external.open('https://example.com/file.mp3');
    await external.open('content://provider/bad', name: 'bad.exe');
    await external.open('content://provider/live.m3u8', name: 'fake.mp3');
    await external.open('content://provider/manifest.mpd', name: 'fake.wav');
    await external.open(p.join(tempDir.path, 'missing.mp3'));
    expect(backend.currentState.currentTrack, same(transient));
    expect(library, [existing]);
    expect(await File(db).exists(), isFalse);
    await external.open('content://media/audio/42', name: 'Track.WAV', mediaPath: file.path);
    expect(backend.currentState.currentTrack, same(existing));
    await Future<void>.delayed(const Duration(milliseconds: 30));
  });

  test('reads v1.4.0 legacy .session.json without revision and ignores orphan .pos.json', () async {
    final dbPath = p.join(tempDir.path, 'legacy.sqlite');
    await File('$dbPath.session.json').writeAsString(
      jsonEncode({
        'queueTrackIds': [10, 20, 30],
        'trackId': 20,
        'currentIndex': 1,
        'positionMs': 42000,
        'shuffle': true,
        'repeatMode': RepeatMode.all.index,
      }),
    );
    await File('$dbPath.session.pos.json').writeAsString(
      jsonEncode({
        'revision': 99,
        'trackId': 30,
        'currentIndex': 2,
        'positionMs': 99000,
      }),
    );

    final store = PlaybackSessionStore(dbPath);
    final loaded = await store.read();
    expect(loaded, isNotNull);
    expect(loaded!.queueTrackIds, [10, 20, 30]);
    expect(loaded.trackId, 20);
    expect(loaded.currentIndex, 1);
    expect(loaded.positionMs, 42000);
    expect(loaded.shuffle, isTrue);
    expect(loaded.repeatMode, RepeatMode.all);
  });

  test('rejects mismatched revision, corrupt pos file, and trackId mismatch for crash consistency', () async {
    final dbPath = p.join(tempDir.path, 'crash.sqlite');
    final store = PlaybackSessionStore(dbPath);

    await store.write(
      const PlaybackSession(
        queueTrackIds: [1, 2, 3],
        trackId: 1,
        currentIndex: 0,
        positionMs: 1000,
        shuffle: false,
        repeatMode: RepeatMode.off,
      ),
    );
    final rev1 = store.committedRevision;
    expect(rev1, 1);

    await store.writePosition(trackId: 2, currentIndex: 1, positionMs: 55000);
    final validMerged = await store.read();
    expect(validMerged?.trackId, 2);
    expect(validMerged?.currentIndex, 1);
    expect(validMerged?.positionMs, 55000);

    // Mismatched revision in .pos.json -> ignored, falls back to base.
    await File('$dbPath.session.pos.json').writeAsString(
      jsonEncode({
        'revision': rev1 + 5,
        'trackId': 3,
        'currentIndex': 2,
        'positionMs': 77000,
      }),
    );
    final staleRev = await store.read();
    expect(staleRev?.trackId, 1);
    expect(staleRev?.positionMs, 1000);

    // Mismatched trackId at currentIndex -> ignored.
    await File('$dbPath.session.pos.json').writeAsString(
      jsonEncode({
        'revision': rev1,
        'trackId': 999,
        'currentIndex': 2,
        'positionMs': 77000,
      }),
    );
    final mismatchTrack = await store.read();
    expect(mismatchTrack?.trackId, 1);
    expect(mismatchTrack?.positionMs, 1000);

    // Corrupt .pos.json -> ignored cleanly.
    await File('$dbPath.session.pos.json').writeAsString('{corrupt');
    final corrupt = await store.read();
    expect(corrupt?.trackId, 1);
    expect(corrupt?.positionMs, 1000);

    // Empty queue write clears queue and ignores prior position.
    await store.write(
      const PlaybackSession(
        queueTrackIds: [],
        trackId: null,
        currentIndex: 0,
        positionMs: 0,
        shuffle: false,
        repeatMode: RepeatMode.off,
      ),
    );
    final cleared = await store.read();
    expect(cleared?.queueTrackIds, isEmpty);
  });

  test('PlaybackController performs 0 structural rewrites during steady playback ticks and persists position on 60s cadence, seek, and pause', () async {
    SharedPreferences.setMockInitialValues({});
    var now = DateTime(2026, 12, 16, 12, 0, 0);
    final dbPath = p.join(tempDir.path, 'cadence.sqlite');
    final store = PlaybackSessionStore(dbPath);
    final backend = _SessionSpyBackend();
    late _SessionTestController ctrl;

    final container = ProviderContainer(
      overrides: [
        playbackControllerProvider.overrideWith(() {
          ctrl = _SessionTestController(
            backend: backend,
            dbPath: dbPath,
            store: store,
            clock: () => now,
          );
          return ctrl;
        }),
      ],
    );
    addTearDown(container.dispose);

    await container.read(playbackControllerProvider.future);
    final tracks = List.generate(100, (i) => _track(i + 1), growable: false);
    await backend.setQueue(tracks, initialIndex: 0, playImmediately: true);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(ctrl.structuralWrites, 1);
    expect(ctrl.positionWrites, 0);

    // 59 seconds of 1s ticks -> 0 structural writes, 0 position writes.
    for (var s = 1; s <= 59; s++) {
      now = now.add(const Duration(seconds: 1));
      backend.emit(backend.currentState.copyWith(position: Duration(seconds: s)));
      await Future<void>.delayed(Duration.zero);
    }
    expect(ctrl.structuralWrites, 1);
    expect(ctrl.positionWrites, 0);

    // At 60s -> 1 position write, still 1 structural write!
    now = now.add(const Duration(seconds: 1));
    backend.emit(
      backend.currentState.copyWith(position: const Duration(seconds: 60)),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(ctrl.structuralWrites, 1);
    expect(ctrl.positionWrites, 1);

    // Seek -> immediate position write, 0 extra structural writes.
    await ctrl.seek(const Duration(seconds: 90));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(ctrl.structuralWrites, 1);
    expect(ctrl.positionWrites, 2);

    // Pause -> immediate position write, 0 extra structural writes.
    await ctrl.pause();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(ctrl.structuralWrites, 1);
    expect(ctrl.positionWrites, 3);

    final restored = await store.read();
    expect(restored?.queueTrackIds.length, 100);
    expect(restored?.positionMs, 90000);
  });
}
