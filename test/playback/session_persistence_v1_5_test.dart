import 'dart:async';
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

class _SessionTestController extends PlaybackController {
  _SessionTestController({
    required this.backend,
    required this.dbPath,
    required this.store,
    required this.clock,
  });

  final _SessionSpyBackend backend;
  final String dbPath;
  final PlaybackSessionStore store;
  final DateTime Function() clock;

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
