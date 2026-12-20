import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lirvelo/playback/lirvelo_audio_handler.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/src/rust/api/library.dart';
import 'package:path/path.dart' as p;

class _FakePlayer extends AudioPlayer {
  _FakePlayer({this.failSetAudioSources = false});

  final bool failSetAudioSources;
  final List<AudioSource> _sources = [];
  final _errorController = StreamController<PlayerException>.broadcast();
  final _stateController = StreamController<PlayerState>.broadcast();
  final _indexController = StreamController<int?>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();

  bool _playing = false;
  bool disposed = false;
  int plays = 0;
  int pauses = 0;
  int stops = 0;
  int seeks = 0;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(minutes: 3);
  int? _index;
  ProcessingState _processingState = ProcessingState.ready;

  Future<void> Function(Duration? pos, int? index)? onSeek;
  Future<void> Function()? onSetAudioSources;

  @override
  bool get playing => _playing;

  @override
  Duration get position => _position;

  @override
  Duration? get duration => _duration;

  @override
  int? get currentIndex => _index;

  @override
  double get speed => _speed;
  double _speed = 1.0;
  Completer<void>? stopGate;
  final stopStarted = Completer<void>();

  @override
  List<AudioSource> get audioSources => _sources;

  @override
  ProcessingState get processingState => _processingState;

  @override
  Stream<PlayerException> get errorStream => _errorController.stream;

  @override
  Stream<PlayerState> get playerStateStream => _stateController.stream;

  @override
  Stream<int?> get currentIndexStream => _indexController.stream;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  void emitError(int code, String message, {int? index}) {
    _errorController.add(PlayerException(code, message, index));
  }

  void setPositionForTest(Duration pos) {
    _position = pos;
  }

  @override
  Future<Duration?> setAudioSources(
    List<AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ShuffleOrder? shuffleOrder,
  }) async {
    if (onSetAudioSources != null) {
      await onSetAudioSources!();
    }
    if (failSetAudioSources) {
      throw PlayerException(99, 'Candidate player init failed', initialIndex);
    }
    _sources
      ..clear()
      ..addAll(audioSources);
    _index = initialIndex;
    _position = initialPosition ?? Duration.zero;
    _processingState = ProcessingState.ready;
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
  Future<void> addAudioSources(List<AudioSource> audioSources) async {
    _sources.addAll(audioSources);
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
  Future<void> play() async {
    plays++;
    _playing = true;
    _stateController.add(PlayerState(true, _processingState));
  }

  @override
  Future<void> pause() async {
    pauses++;
    _playing = false;
    _stateController.add(PlayerState(false, _processingState));
  }

  @override
  Future<void> stop() async {
    stops++;
    if (!stopStarted.isCompleted) stopStarted.complete();
    if (stopGate != null) {
      await stopGate!.future;
      _sources.clear();
      _index = null;
      _position = Duration.zero;
      _speed = 1;
    }
    _playing = false;
    _processingState = ProcessingState.idle;
    _stateController.add(PlayerState(false, _processingState));
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    seeks++;
    if (onSeek != null) {
      await onSeek!(position, index);
    }
    _index = index ?? _index;
    _position = position ?? Duration.zero;
    if (index != null) {
      _indexController.add(_index);
    }
  }

  @override
  Future<void> setLoopMode(LoopMode mode) async {}

  @override
  Future<void> setShuffleModeEnabled(bool enabled) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setSpeed(double speed) async => _speed = speed;

  @override
  Future<void> dispose() async {
    disposed = true;
    await _errorController.close();
    await _stateController.close();
    await _indexController.close();
    await _positionController.close();
  }
}

Track _track(int id, String path) => Track(
  id: id,
  path: path,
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
  late File audioFile;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('lirvelo_v151_pb_');
    audioFile = File(p.join(tempDir.path, 'sample.flac'));
    await audioFile.writeAsBytes(const [1, 2, 3, 4]);
  });

  tearDownAll(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('18 skips followed by single steps retain duplicate queue slots', () async {
    final player = _FakePlayer();
    final handler = LirveloAudioHandler.withPlayer(player);
    addTearDown(handler.dispose);
    await handler.readyForTest;
    final tracks = List.generate(24, (i) => _track(i + 1, audioFile.path));
    tracks[19] = tracks[18];
    await handler.setQueue(tracks);
    void check(int slot) {
      expect(player.currentIndex, slot);
      expect(handler.currentState.currentIndex, slot);
      expect(handler.currentState.currentTrack, tracks[slot]);
      expect(handler.mediaItem.value?.title, tracks[slot].title);
    }

    await Future.wait([
      for (var i = 0; i < 18; i++) handler.skipToNext(),
    ]).timeout(const Duration(seconds: 5));
    check(18);
    var index = 18;
    for (final delta in [1, -1]) {
      for (final delay in [0, 50, 300, 500, 0]) {
        await Future<void>.delayed(Duration(milliseconds: delay));
        await (delta > 0 ? handler.skipToNext() : handler.skipToPrevious())
            .timeout(const Duration(seconds: 3));
        index += delta;
        check(index);
      }
    }
  });

  test(
    '1. _safeSeek unblocks on matching errorStream and timeout without corrupting newer state',
    () async {
      final player = _FakePlayer();
      final handler = LirveloAudioHandler.withPlayer(player);
      addTearDown(handler.dispose);
      await handler.readyForTest;
      handler.seekTimeout = const Duration(milliseconds: 40);
      final tracks = List.generate(3, (i) => _track(i + 1, audioFile.path));
      await handler.setQueue(tracks, playImmediately: false);

      final hangingSeek = Completer<void>();
      player.onSeek = (_, index) async {
        if (index == 1) return hangingSeek.future;
      };

      final jump1 = handler.jumpToIndex(1);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // Unrelated index error (index 0) must NOT unblock seek to index 1.
      player.emitError(10, 'unrelated index', index: 0);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(player.currentIndex, 0);

      // Matching index 1 error unblocks jump1 cleanly.
      player.emitError(404, 'corrupt track 1', index: 1);
      await jump1;

      // Newer transition to index 2 succeeds and is NOT corrupted when hangingSeek resolves later.
      await handler.jumpToIndex(2);
      expect(handler.currentState.currentIndex, 2);
      expect(player.currentIndex, 2);
      hangingSeek.complete();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(handler.currentState.currentIndex, 2);

      // Timeout path: a seek that never completes unblocks after seekTimeout.
      final timeoutSeek = Completer<void>();
      player.onSeek = (_, index) async {
        if (index == 0) return timeoutSeek.future;
      };
      await handler.jumpToIndex(0);
      expect(handler.currentState.errorMessage, contains('Seek timed out'));
      timeoutSeek.complete();
    },
  );

  test(
    '2. pause() during async setQueue and jumpToIndex returns immediately and prevents playback',
    () async {
      final player = _FakePlayer();
      final handler = LirveloAudioHandler.withPlayer(player);
      addTearDown(handler.dispose);
      final tracks = List.generate(3, (i) => _track(i + 1, audioFile.path));

      final loadGate = Completer<void>();
      player.onSetAudioSources = () => loadGate.future;
      final setQueueFuture = handler.setQueue(tracks, playImmediately: true);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // pause() must complete immediately without waiting on loadGate.
      await handler.pause().timeout(const Duration(milliseconds: 100));
      loadGate.complete();
      await setQueueFuture;
      expect(player.plays, 0);
      expect(player.playing, isFalse);

      // Same during async jumpToIndex seek.
      player.onSetAudioSources = null;
      final seekGate = Completer<void>();
      player.onSeek = (_, _) => seekGate.future;
      final jumpFuture = handler.jumpToIndex(1);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      await handler.pause().timeout(const Duration(milliseconds: 100));
      seekGate.complete();
      await jumpFuture;
      expect(player.plays, 0);
      expect(player.playing, isFalse);
    },
  );

  test(
    '3. transient focus loss preserves auto-resume while manual pause and becomingNoisy clear it',
    () async {
      final player = _FakePlayer();
      final handler = LirveloAudioHandler.withPlayer(player);
      addTearDown(handler.dispose);
      final tracks = [_track(1, audioFile.path)];
      await handler.setQueue(tracks, playImmediately: true);
      expect(player.plays, 1);

      // Transient pause loss -> pauses player, keeps intent, auto-resumes on end.
      await handler.applyInterruptionForTest(
        AudioInterruptionEvent(true, AudioInterruptionType.pause),
      );
      expect(player.playing, isFalse);
      await handler.applyInterruptionForTest(
        AudioInterruptionEvent(false, AudioInterruptionType.pause),
      );
      expect(player.plays, 2);
      expect(player.playing, isTrue);

      // Manual pause during transient interruption clears intent and blocks auto-resume.
      await handler.applyInterruptionForTest(
        AudioInterruptionEvent(true, AudioInterruptionType.pause),
      );
      await handler.pause();
      await handler.applyInterruptionForTest(
        AudioInterruptionEvent(false, AudioInterruptionType.pause),
      );
      expect(player.plays, 2);
      expect(player.playing, isFalse);

      // becomingNoisy clears intent.
      await handler.play();
      expect(player.plays, 3);
      await handler.applyBecomingNoisyForTest();
      expect(player.playing, isFalse);
    },
  );

  test(
    '4. error skip while paused never auto-starts playback',
    () async {
      final player = _FakePlayer();
      final handler = LirveloAudioHandler.withPlayer(player);
      addTearDown(handler.dispose);
      await handler.readyForTest;
      final tracks = [_track(1, audioFile.path), _track(2, audioFile.path)];
      await handler.setQueue(tracks, initialIndex: 0, playImmediately: false);
      expect(player.plays, 0);

      player.emitError(500, 'bad file', index: 0);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(handler.currentState.currentIndex, 1);
      expect(player.plays, 0);
      expect(player.playing, isFalse);
    },
  );

  test(
    '5. RepeatMode.one + failing tracks skips & stops cleanly with user-visible error',
    () async {
      final player = _FakePlayer();
      final handler = LirveloAudioHandler.withPlayer(player);
      addTearDown(handler.dispose);
      await handler.readyForTest;
      final tracks = [
        _track(1, audioFile.path),
        _track(2, audioFile.path),
        _track(3, audioFile.path),
      ];
      await handler.setQueue(tracks, initialIndex: 0, playImmediately: true);
      await handler.setQueueRepeatMode(RepeatMode.one);

      // All tracks fail synchronously on seek.
      player.onSeek = (_, index) async {
        throw PlayerException(404, 'corrupt track $index', index);
      };

      player.emitError(404, 'corrupt track 0', index: 0);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(player.playing, isFalse);
      expect(handler.currentState.errorMessage, isNotNull);
      expect(handler.currentState.errorMessage, contains('Playback error'));
    },
  );

  test('resume during idle stop waits and restores the paused player', () async {
    final player = _FakePlayer()..stopGate = Completer<void>();
    final handler = LirveloAudioHandler.withPlayer(player);
    addTearDown(() async {
      if (!player.stopGate!.isCompleted) player.stopGate!.complete();
      await handler.dispose();
    });
    handler.idlePauseReleaseDuration = const Duration(milliseconds: 10);
    final tracks = [_track(1, audioFile.path), _track(2, audioFile.path)];
    const position = Duration(seconds: 42);
    await handler.setQueue(tracks, initialIndex: 1, initialPosition: position);
    await handler.setPlaybackSpeed(1.25);
    await handler.applyEqualizer(enabled: true, bandGainsDb: [1, 2, 3, 2, 1]);
    await handler.pause();
    await player.stopStarted.future.timeout(const Duration(seconds: 2));
    final plays = player.plays;
    final effects = <(bool, List<double>, int)>[];
    handler.onEqualizerAppliedForTest = (enabled, gains) {
      effects.add((enabled, gains, player.plays));
    };
    final resume = handler.play();
    await Future<void>.delayed(Duration.zero);
    expect(player.plays, plays);
    expect(player.playing, isFalse);
    player.stopGate!.complete();
    await resume;
    expect(player.plays, plays + 1);
    expect(player.playing, isTrue);
    expect(effects.single.$1, isTrue);
    expect(effects.single.$2, [1, 2, 3, 2, 1]);
    expect(effects.single.$3, plays);
    expect(player.audioSources, hasLength(2));
    expect(player.currentIndex, 1);
    expect(player.position, position);
    expect(player.speed, 1.25);
    expect(handler.currentState.currentTrack?.id, tracks.last.id);
  });

  test(
    '6. idle pause timer preserves queue/index/position and cancels on resume',
    () async {
      final player = _FakePlayer();
      final handler = LirveloAudioHandler.withPlayer(player);
      addTearDown(handler.dispose);
      handler.idlePauseReleaseDuration = const Duration(milliseconds: 30);

      final tracks = [_track(1, audioFile.path), _track(2, audioFile.path)];
      await handler.setQueue(
        tracks,
        initialIndex: 1,
        initialPosition: const Duration(seconds: 42),
        playImmediately: true,
      );
      player.setPositionForTest(const Duration(seconds: 42));

      // Pause starts timer; resuming before expiry cancels it.
      await handler.pause();
      expect(handler.hasActiveIdlePauseTimer, isTrue);
      final resume = handler.play();
      expect(handler.hasActiveIdlePauseTimer, isFalse);
      await resume;

      // Pause and let timer fire -> decoder released, service ready, queue/index/position preserved.
      await handler.pause();
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(handler.hasActiveIdlePauseTimer, isFalse);
      expect(player.stops, 1);
      expect(handler.playbackState.value.playing, isFalse);
      expect(
        handler.playbackState.value.processingState,
        AudioProcessingState.ready,
      );
      expect(handler.currentState.queue.length, 2);
      expect(handler.currentState.currentIndex, 1);
      expect(handler.currentState.position, const Duration(seconds: 42));
    },
  );

  test(
    '7. offload swap failure preserves old player and success preserves initialPosition',
    () async {
      final oldPlayer = _FakePlayer();
      final handler = LirveloAudioHandler.withPlayer(oldPlayer);
      addTearDown(handler.dispose);
      handler.androidOffloadPlatformOverride = true;

      final tracks = [_track(1, audioFile.path), _track(2, audioFile.path)];
      await handler.setQueue(
        tracks,
        initialIndex: 1,
        initialPosition: const Duration(seconds: 25),
        playImmediately: true,
      );
      oldPlayer.setPositionForTest(const Duration(seconds: 25));

      // Failure path: candidate throws -> candidate disposed, oldPlayer preserved.
      late _FakePlayer failingCandidate;
      handler.offloadPlayerFactoryForTest = (_) async {
        failingCandidate = _FakePlayer(failSetAudioSources: true);
        return failingCandidate;
      };
      await handler.setAndroidAudioOffloadActive(true);
      expect(failingCandidate.disposed, isTrue);
      expect(oldPlayer.disposed, isFalse);
      expect(oldPlayer.playing, isTrue);

      // Success path: candidate receives initialPosition, swaps, resumes, disposes oldPlayer.
      late _FakePlayer goodCandidate;
      handler.offloadPlayerFactoryForTest = (_) async {
        goodCandidate = _FakePlayer();
        return goodCandidate;
      };
      await handler.setAndroidAudioOffloadActive(true);
      expect(oldPlayer.disposed, isTrue);
      expect(goodCandidate.disposed, isFalse);
      expect(goodCandidate.currentIndex, 1);
      expect(goodCandidate.position, const Duration(seconds: 25));
      expect(goodCandidate.plays, 1);
    },
  );

  test(
    '8. concurrent queue mutations and setQueue serialize cleanly without divergence',
    () async {
      final player = _FakePlayer();
      final handler = LirveloAudioHandler.withPlayer(player);
      addTearDown(handler.dispose);

      final t1 = _track(1, audioFile.path);
      final t2 = _track(2, audioFile.path);
      final t3 = _track(3, audioFile.path);
      final t4 = _track(4, audioFile.path);

      final loadGate = Completer<void>();
      var gated = false;
      player.onSetAudioSources = () async {
        if (!gated) {
          gated = true;
          await loadGate.future;
        }
      };

      final setQueueFut = handler.setQueue([t1, t2], playImmediately: false);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final muts = <Future<void>>[
        handler.addToQueueTrack(t3),
        handler.playNextTrack(t4),
        handler.reorderQueue(1, 2),
        handler.removeFromQueue(2),
      ];
      loadGate.complete();
      await Future.wait([setQueueFut, ...muts]);

      expect(
        handler.currentState.queue.length,
        player.audioSources.length,
      );
      expect(handler.currentState.queue.map((t) => t.id).toList(), [1, 2, 3]);

      await handler.clearQueueKeepingCurrent();
      expect(handler.currentState.queue.length, 1);
      expect(player.audioSources.length, 1);
    },
  );

  test(
    '9. audio focus denial blocks play() and _resumeAfterInterruption()',
    () async {
      var allowFocus = false;
      final player = _FakePlayer();
      final handler = LirveloAudioHandler.withPlayer(
        player,
        activateAudioSession: () async => allowFocus,
      );
      addTearDown(handler.dispose);

      await handler.setQueue([_track(1, audioFile.path)], playImmediately: false);
      await handler.play();
      expect(player.plays, 0);
      expect(player.playing, isFalse);

      // Grant focus -> plays, then revoke before resume -> blocked.
      allowFocus = true;
      await handler.play();
      expect(player.plays, 1);

      await handler.applyInterruptionForTest(
        AudioInterruptionEvent(true, AudioInterruptionType.pause),
      );
      allowFocus = false;
      await handler.applyInterruptionForTest(
        AudioInterruptionEvent(false, AudioInterruptionType.pause),
      );
      expect(player.plays, 1);
      expect(player.playing, isFalse);
    },
  );

  test(
    '10. dispose() during async _init() awaits _ready and prevents post-dispose subscriptions',
    () async {
      final initGate = Completer<void>();
      final player = _FakePlayer();
      final handler = LirveloAudioHandler.withPlayer(
        player,
        initAudioSessionOverride: () => initGate.future,
      );

      final disposeFuture = handler.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      initGate.complete();
      await disposeFuture;

      expect(player.disposed, isTrue);
    },
  );
}
