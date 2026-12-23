import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lirvelo/playback/lirvelo_audio_handler.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/src/rust/api/library.dart';
import 'package:path/path.dart' as p;

class _WindowTestAudioPlayer extends AudioPlayer {
  final List<AudioSource> _sources = [];
  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(minutes: 3);
  int? _index;
  bool ignoreSeek = false;

  @override
  bool get playing => _playing;

  @override
  Duration get position => _position;

  @override
  Duration? get duration => _duration;

  @override
  int? get currentIndex => _index;

  @override
  List<AudioSource> get audioSources => _sources;

  @override
  ProcessingState get processingState => ProcessingState.ready;

  @override
  Future<Duration?> setAudioSources(
    List<AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ShuffleOrder? shuffleOrder,
  }) async {
    _sources
      ..clear()
      ..addAll(audioSources);
    _index = initialIndex;
    _position = initialPosition ?? Duration.zero;
    return _duration;
  }

  @override
  Future<void> insertAudioSource(int index, AudioSource audioSource) async {
    _sources.insert(index, audioSource);
    if (_index != null && index <= _index!) _index = _index! + 1;
  }

  @override
  Future<void> addAudioSource(AudioSource audioSource) async {
    _sources.add(audioSource);
  }

  @override
  Future<void> moveAudioSource(int currentIndex, int newIndex) async {
    final item = _sources.removeAt(currentIndex);
    _sources.insert(newIndex, item);
    if (_index == currentIndex) {
      _index = newIndex;
    } else if (currentIndex < (_index ?? -1) && newIndex >= (_index ?? -1)) {
      _index = _index! - 1;
    } else if (currentIndex > (_index ?? -1) && newIndex <= (_index ?? -1)) {
      _index = _index! + 1;
    }
  }

  @override
  Future<void> removeAudioSourceAt(int index) async {
    _sources.removeAt(index);
    if (_index != null && index < _index!) {
      _index = _index! - 1;
    } else if (_index != null && _index! >= _sources.length) {
      _index = _sources.isEmpty ? null : _sources.length - 1;
    }
  }

  @override
  Future<void> removeAudioSourceRange(int start, int end) async {
    final active = _index != null && _index! < _sources.length
        ? _sources[_index!]
        : null;
    _sources.removeRange(start, end);
    _index = active == null ? null : _sources.indexOf(active);
  }

  @override
  Future<void> insertAudioSources(int index, List<AudioSource> sources) async {
    final active = _index != null && _index! < _sources.length
        ? _sources[_index!]
        : null;
    _sources.insertAll(index, sources);
    _index = active == null ? null : _sources.indexOf(active);
  }

  @override
  Future<void> play() async {
    _playing = true;
  }

  @override
  Future<void> pause() async {
    _playing = false;
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    if (ignoreSeek) return;
    _index = index ?? _index;
    _position = position ?? Duration.zero;
  }

  @override
  Future<void> stop() async {
    _playing = false;
  }

  @override
  Future<void> setLoopMode(LoopMode mode) async {}

  @override
  Future<void> setShuffleModeEnabled(bool enabled) async {}

  @override
  Future<void> setVolume(double volume) async {}
}

class _DelayedPlayer extends _WindowTestAudioPlayer {
  final started = Completer<void>();
  final releaseFirst = Completer<void>();
  final indices = StreamController<int?>.broadcast(sync: true);
  final states = StreamController<PlayerState>.broadcast(sync: true);
  final calls = <int>[];
  int inFlight = 0;
  int peak = 0;

  @override
  Stream<int?> get currentIndexStream => indices.stream;
  @override
  Stream<PlayerState> get playerStateStream => states.stream;

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    if (index != null) {
      calls.add(index);
      inFlight++;
      if (inFlight > peak) peak = inFlight;
      if (!started.isCompleted) {
        started.complete();
        await releaseFirst.future;
      } else {
        await Future<void>.delayed(Duration(milliseconds: index % 4));
      }
      inFlight--;
    }
    await super.seek(position, index: index);
    indices.add(currentIndex);
  }

  @override
  Future<void> dispose() async {
    await indices.close();
    await states.close();
    await super.dispose();
  }
}

Track _track(int id, String audioPath, {String? coverPath}) => Track(
  id: id,
  path: audioPath,
  title: 'Track $id',
  artist: 'Artist $id',
  album: 'Album $id',
  durationMs: 180000,
  format: 'FLAC',
  coverPath: coverPath,
  fileModified: 1,
  addedAt: 1,
  fileSize: 1024,
  playCount: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late File audioFile;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('lirvelo_ms_win_');
    audioFile = File(p.join(tempDir.path, 'sample.flac'));
    await audioFile.writeAsBytes(const [1, 2, 3, 4]);
  });

  tearDownAll(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('a delayed end-of-queue lookup cannot stop a new selection', () async {
    final player = _WindowTestAudioPlayer();
    final handler = LirveloAudioHandler.withPlayer(player);
    addTearDown(handler.dispose);
    final entered = Completer<void>();
    final batch = Completer<List<Track>>();
    handler.setAudioBehavior(autoContinue: true);
    handler.setAutoContinueTrackFetcher((_) {
      entered.complete();
      return batch.future;
    });
    await handler.setQueue(
      [_track(1, audioFile.path), _track(2, audioFile.path)],
      initialIndex: 1,
      playImmediately: false,
    );
    final end = handler.next();
    await entered.future;
    await handler.jumpToIndex(0);
    batch.complete([]);
    await end;
    expect(player.playing, isTrue);
    expect(player.currentIndex, 0);
    expect(handler.currentState.currentTrack?.id, 1);
  });

  test(
    'rapid mixed skips serialize audio and reject stale stream events',
    () async {
      final player = _DelayedPlayer();
      final handler = LirveloAudioHandler.withPlayer(player);
      addTearDown(handler.dispose);
      final tracks = List.generate(
        32,
        (i) => _track(
          i,
          p.join(tempDir.path, '$i.flac'),
          coverPath: p.join(tempDir.path, '$i.png'),
        ),
      );
      await File(tracks.first.path).create();
      await handler.setQueue(tracks, playImmediately: false);
      final first = handler.skipToNext();
      await player.started.future;
      final burst = <Future<void>>[
        for (var i = 0; i < 15; i++) handler.skipToNext(),
        for (var i = 0; i < 5; i++) handler.skipToPrevious(),
        for (final i in [27, 4, 17, 2, 21]) handler.skipToQueueItem(i),
        handler.jumpToIndex(12),
        handler.skipToNext(),
      ];
      player.indices.add(1);
      await Future<void>.delayed(const Duration(milliseconds: 8));
      player.releaseFirst.complete();
      await Future.wait([first, ...burst]);

      void expectTrack(int i) {
        final state = handler.currentState;
        expect(player.currentIndex, i);
        expect(
          (player.audioSources[i] as UriAudioSource).uri.toFilePath(),
          tracks[i].path,
        );
        expect(state.currentIndex, i);
        expect(state.currentTrack?.id, i);
        expect(state.currentTrack?.title, tracks[i].title);
        expect(state.currentTrack?.artist, tracks[i].artist);
        expect(state.currentTrack?.coverPath, tracks[i].coverPath);
        expect(handler.mediaItem.value?.id, '$i');
        expect(handler.playbackState.value.queueIndex, i);
      }

      expectTrack(13);
      expect(player.playing, isTrue);
      expect(player.peak, 1);
      expect(player.calls, [1, 13]);
      for (final stale in [1, 21, 12, 14]) {
        player.indices.add(stale);
        expectTrack(13);
      }
      player.states.add(PlayerState(true, ProcessingState.completed));
      await Future<void>.delayed(Duration.zero);
      expectTrack(13);
      expect(player.playing, isTrue);
      // The engine advances at EOF without an explicit seek.
      player._index = 14;
      player.indices.add(14);
      player.indices.add(14);
      expectTrack(14);
      expect(player.calls, [1, 13]);
    },
  );

  test('5,000-track queue emits <=50 MediaItems centered on currentIndex and keeps queueIndex aligned', () async {
    final player = _WindowTestAudioPlayer();
    final handler = LirveloAudioHandler.withPlayer(player);
    addTearDown(handler.dispose);

    final tracks = List.generate(
      5000,
      (i) => _track(i + 1, audioFile.path),
      growable: false,
    );

    await handler.setQueue(tracks, initialIndex: 2500, playImmediately: false);

    expect(
      handler.queue.value.length,
      LirveloAudioHandler.mediaSessionQueueWindowMax,
    );
    expect(handler.mediaSessionWindowStart, 2475);
    expect(handler.mediaSessionWindowEnd, 2525);
    expect(handler.playbackState.value.queueIndex, 25);
    expect(handler.queue.value[25].id, tracks[2500].id.toString());

    // Approaching right edge (within margin of 10) re-centers the window.
    await handler.jumpToIndex(2518);
    expect(handler.currentState.currentIndex, 2518);
    final wIdx = handler.playbackState.value.queueIndex!;
    expect(handler.queue.value[wIdx].id, tracks[2518].id.toString());
    expect(handler.mediaSessionWindowStart, greaterThan(2475));

    // Gapless backend index advance also keeps window + queueIndex aligned.
    player._index = 2524;
    handler.handleBackendIndexChanged(2524);
    final afterBackendIdx = handler.playbackState.value.queueIndex!;
    expect(handler.currentState.currentIndex, 2524);
    expect(handler.queue.value[afterBackendIdx].id, tracks[2524].id.toString());
  });

  test('skipToQueueItem handles duplicate IDs, shuffle, mutations, and stale/out-of-range indices', () async {
    final player = _WindowTestAudioPlayer();
    final handler = LirveloAudioHandler.withPlayer(player);
    addTearDown(handler.dispose);

    // 100 tracks with duplicate IDs (1..50 repeated twice).
    final tracks = List.generate(
      100,
      (i) => _track((i % 50) + 1, audioFile.path),
      growable: false,
    );

    await handler.setQueue(tracks, initialIndex: 60, playImmediately: false);
    final winStart = handler.mediaSessionWindowStart;
    // Pick a track inside window that has a duplicate outside/inside window.
    const targetWindowIdx = 10;
    final expectedRealIdx = winStart + targetWindowIdx;

    await handler.skipToQueueItem(targetWindowIdx);
    expect(handler.currentState.currentIndex, expectedRealIdx);
    expect(
      handler.queue.value[handler.playbackState.value.queueIndex!].id,
      tracks[expectedRealIdx].id.toString(),
    );

    // Out-of-range commands are safely ignored.
    await handler.skipToQueueItem(-1);
    expect(handler.currentState.currentIndex, expectedRealIdx);
    await handler.skipToQueueItem(999);
    expect(handler.currentState.currentIndex, expectedRealIdx);

    // Shuffle + mutations keep bidirectional mapping consistent.
    await handler.setQueueShuffleMode(true);
    await handler.playNextTrack(_track(999, audioFile.path));
    final nextWinIdx = handler.playbackState.value.queueIndex! + 1;
    await handler.skipToQueueItem(nextWinIdx);
    expect(handler.currentState.currentTrack?.id, 999);

    // clearQueueKeepingCurrent shrinks window to 1 and maps index 0 cleanly.
    await handler.clearQueueKeepingCurrent();
    expect(handler.queue.value.length, 1);
    expect(handler.playbackState.value.queueIndex, 0);
    expect(handler.currentState.currentTrack?.id, 999);
    await handler.skipToQueueItem(1); // stale index > 0 ignored
    expect(handler.currentState.currentIndex, 0);

    // RepeatMode.one + next/previous keeps alignment.
    await handler.setQueue(tracks, initialIndex: 0, playImmediately: false);
    await handler.setQueueRepeatMode(RepeatMode.one);
    await handler.next();
    expect(handler.currentState.currentIndex, 1);
    await handler.previous();
    expect(handler.currentState.currentIndex, 0);
  });

  test('trackToMediaItemForTest does not perform synchronous file stats and preserves Uri.file', () {
    final player = _WindowTestAudioPlayer();
    final handler = LirveloAudioHandler.withPlayer(player);
    addTearDown(handler.dispose);

    final missingCover = p.join(tempDir.path, 'does_not_exist_cover.jpg');
    final track = _track(42, audioFile.path, coverPath: missingCover);
    final item = handler.trackToMediaItemForTest(track);

    expect(item.id, '42');
    expect(item.artUri, Uri.file(missingCover));
  });

  test('failed retry rolls back, Previous and removal allow natural advances', () async {
    final player = _WindowTestAudioPlayer();
    final handler = LirveloAudioHandler.withPlayer(player);
    addTearDown(handler.dispose);
    final tracks = List.generate(14, (i) => _track(i, p.join(tempDir.path, '$i.flac')));
    await File(tracks.first.path).create();
    await handler.setQueue(tracks, initialIndex: 10, playImmediately: false);
    player.ignoreSeek = true;
    expect(await handler.jumpToIndex(12), isFalse);
    expect(handler.currentState.currentIndex, 10);
    expect(handler.currentState.errorMessage, isNotNull);
    player.ignoreSeek = false;
    await handler.skipToPrevious();
    expect(handler.currentState.currentIndex, 9);
    player._index = 10;
    handler.handleBackendIndexChanged(10);
    expect(handler.currentState.currentTrack?.id, 10);
    await handler.removeFromQueue(0);
    await handler.removeFromQueue(0);
    player._index = 9;
    handler.handleBackendIndexChanged(9);
    expect(handler.currentState.currentTrack?.id, 11);
  });

  test('RED: stale currentIndexStream after seek and skip during setQueue or loading never lag 1 track behind', () async {
    final player = _DelayedPlayer();
    player.releaseFirst.complete();
    final handler = LirveloAudioHandler.withPlayer(player);
    addTearDown(handler.dispose);

    final tracks = List.generate(
      30,
      (i) => _track(
        i,
        p.join(tempDir.path, '$i.flac'),
        coverPath: p.join(tempDir.path, '$i.png'),
      ),
    );
    await File(tracks.first.path).create();
    await handler.setQueue(tracks, initialIndex: 10, playImmediately: false);

    // 1. Simulate just_audio's async addStream lag: _player.currentIndex is still 10
    // when currentIndexStream delivers 10 right after jumpToIndex(11) completes.
    await handler.jumpToIndex(11);
    player._index = 10;
    player.indices.add(10);
    await Future<void>.delayed(Duration.zero);
    expect(handler.currentState.currentIndex, 11);
    expect(handler.currentState.currentTrack?.id, 11);
    expect(handler.mediaItem.value?.id, '11');

    // 2. Skip during setQueue resolves relative to the new initialIndex (0 -> 2).
    final qFut = handler.setQueue(tracks, initialIndex: 0, playImmediately: false);
    final n1 = handler.skipToNext();
    final n2 = handler.skipToNext();
    await Future.wait([qFut, n1, n2]);
    await Future<void>.delayed(Duration.zero);
    expect(handler.currentState.currentIndex, 2);
    expect(handler.currentState.currentTrack?.id, 2);
    expect(handler.mediaItem.value?.id, '2');
  });

  test('stress matrix: 20/50/100 rapid Next/Previous bursts, 0..100ms intervals, shuffle/repeat/duplicates/loading/pause', () async {
    final player = _DelayedPlayer();
    player.releaseFirst.complete();
    final handler = LirveloAudioHandler.withPlayer(player);
    addTearDown(handler.dispose);

    // 120 tracks with intentional duplicate track IDs (id = i % 40) to verify queue-entry identity.
    final tracks = List.generate(
      120,
      (i) => _track(
        i % 40,
        p.join(tempDir.path, '${i % 40}.flac'),
        coverPath: p.join(tempDir.path, '${i % 40}.png'),
      ),
    );
    await File(tracks.first.path).create();
    await handler.setQueue(tracks, initialIndex: 0, playImmediately: false);

    Future<void> verifyConverged(int expectedIdx) async {
      await Future<void>.delayed(Duration.zero);
      final expectedTrack = handler.currentState.queue[expectedIdx];
      expect(player.currentIndex, expectedIdx);
      expect(handler.currentState.currentIndex, expectedIdx);
      expect(handler.currentState.currentTrack?.id, expectedTrack.id);
      expect(handler.mediaItem.value?.id, '${expectedTrack.id}');
      // Emit delayed stale stream events and verify convergence holds.
      final staleIdx = expectedIdx > 0 ? expectedIdx - 1 : 20;
      player._index = staleIdx;
      player.indices.add(staleIdx);
      await Future<void>.delayed(Duration.zero);
      expect(handler.currentState.currentIndex, expectedIdx);
      player._index = expectedIdx;
    }

    // 20 consecutive Next across 0, 5, 15, 30, 50, 100 ms intervals (and 20 Previous back).
    for (final interval in [0, 5, 15, 30, 50, 100]) {
      await handler.jumpToIndex(0);
      final nextFuts = <Future<void>>[];
      for (var i = 0; i < 20; i++) {
        nextFuts.add(handler.skipToNext());
        if (interval > 0 && interval <= 15) {
          await Future<void>.delayed(Duration(milliseconds: interval));
        } else if (interval > 15) {
          await Future<void>.delayed(Duration(milliseconds: interval ~/ 3));
        }
      }
      await Future.wait(nextFuts);
      await verifyConverged(20);

      final prevFuts = <Future<void>>[];
      for (var i = 0; i < 20; i++) {
        prevFuts.add(handler.skipToPrevious());
      }
      await Future.wait(prevFuts);
      await verifyConverged(0);
    }

    // 50 rapid mixed Next/Previous + 100 rapid inputs across repeated bursts.
    await handler.jumpToIndex(10);
    final mixed = <Future<void>>[];
    for (var i = 0; i < 35; i++) {
      mixed.add(handler.skipToNext());
    }
    for (var i = 0; i < 15; i++) {
      mixed.add(handler.skipToPrevious());
    }
    await Future.wait(mixed);
    await verifyConverged(30); // 10 + 35 - 15

    await handler.jumpToIndex(5);
    final callsBefore100 = player.calls.length;
    final hundred = <Future<void>>[];
    for (var i = 0; i < 60; i++) {
      hundred.add(handler.skipToNext());
    }
    for (var i = 0; i < 20; i++) {
      hundred.add(handler.skipToPrevious());
    }
    for (var i = 0; i < 20; i++) {
      hundred.add(handler.skipToNext());
    }
    await Future.wait(hundred);
    await verifyConverged(65); // 5 + 60 - 20 + 20
    expect(player.calls.length - callsBefore100, lessThan(20));

    // RepeatMode.all wrap & RepeatMode.one skip-override
    await handler.setQueueRepeatMode(RepeatMode.all);
    await handler.jumpToIndex(118);
    await Future.wait([
      handler.skipToNext(),
      handler.skipToNext(),
      handler.skipToNext(),
    ]);
    await verifyConverged(1);

    await handler.setQueueRepeatMode(RepeatMode.one);
    await Future.wait([
      handler.skipToNext(),
      handler.skipToNext(),
    ]);
    await verifyConverged(3);

    // Shuffle on/off keeps queue-entry alignment
    await handler.setQueueShuffleMode(true);
    await Future.wait([
      handler.skipToNext(),
      handler.skipToNext(),
      handler.skipToPrevious(),
    ]);
    final afterShuffleIdx = handler.currentState.currentIndex;
    expect(player.currentIndex, afterShuffleIdx);
    await handler.setQueueShuffleMode(false);

    // Previous when position > 3s: single click restarts, double click goes to previous track
    await handler.jumpToIndex(15);
    player._position = const Duration(seconds: 6);
    await handler.seek(const Duration(seconds: 6));
    await handler.skipToPrevious();
    expect(handler.currentState.currentIndex, 15);
    player._position = const Duration(seconds: 6);
    await handler.seek(const Duration(seconds: 6));
    await Future.wait([handler.skipToPrevious(), handler.skipToPrevious()]);
    await verifyConverged(14);

    // Skip burst immediately followed by pause
    await Future.wait([
      handler.skipToNext(),
      handler.skipToNext(),
      handler.pause(),
    ]);
    await verifyConverged(16);
    expect(handler.currentState.isPlaying, isFalse);
    expect(player.playing, isFalse);
  });
}
