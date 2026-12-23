import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lirvelo/playback/external_audio.dart';
import 'package:lirvelo/playback/lirvelo_audio_handler.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/playback_session.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _FocusFakePlayer extends AudioPlayer {
  final List<AudioSource> _sources = [];
  final _errorController = StreamController<PlayerException>.broadcast();
  final _stateController = StreamController<PlayerState>.broadcast();
  final _indexController = StreamController<int?>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _processingController = StreamController<ProcessingState>.broadcast();

  bool _playing = false;
  int plays = 0;
  int? _index;
  Duration _position = Duration.zero;
  ProcessingState _processingState = ProcessingState.ready;

  @override
  bool get playing => _playing;
  @override
  Duration get position => _position;
  @override
  Duration? get duration => const Duration(minutes: 3);
  @override
  int? get currentIndex => _index;
  @override
  double get speed => 1.0;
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
  @override
  Stream<ProcessingState> get processingStateStream =>
      _processingController.stream;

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
    _processingState = ProcessingState.ready;
    return duration;
  }

  @override
  Future<void> play() async {
    plays++;
    _playing = true;
    _stateController.add(PlayerState(true, _processingState));
  }

  @override
  Future<void> pause() async {
    _playing = false;
    _stateController.add(PlayerState(false, _processingState));
  }

  @override
  Future<void> stop() async {
    _playing = false;
    _processingState = ProcessingState.idle;
    _stateController.add(PlayerState(false, _processingState));
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    _index = index ?? _index;
    _position = position ?? Duration.zero;
  }

  @override
  Future<void> setLoopMode(LoopMode mode) async {}
  @override
  Future<void> setShuffleModeEnabled(bool enabled) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Future<void> dispose() async {
    await _errorController.close();
    await _stateController.close();
    await _indexController.close();
    await _positionController.close();
    await _processingController.close();
  }
}

class _SpyBackend extends PlaybackBackend {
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
    );
    _ctrl.add(_state);
  }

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
  Future<void> dispose() async => _ctrl.close();
}

class _SessionController extends PlaybackController {
  _SessionController(this.backend, this.dbPath, this.store);
  final _SpyBackend backend;
  final String dbPath;
  final PlaybackSessionStore store;
  int structuralWrites = 0;
  int positionWrites = 0;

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

rust.Track _track(int id, {String? path}) => rust.Track(
  id: id,
  path: path ?? '/music/t$id.flac',
  title: 'Track $id',
  durationMs: 180000,
  fileModified: 1,
  addedAt: 1,
  playCount: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('lirvelo_phase_c_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) await tempDir.delete(recursive: true);
  });

  test('P09: desktop external_audio channel open forwards path while running', () async {
    final file = await File(p.join(tempDir.path, 'Forwarded.mp3'))
        .writeAsBytes([1, 2, 3]);
    final played = <String>[];
    final external = ExternalAudio(
      (_) async => null,
      (tracks, index) async => played.add(tracks[index].path),
    );
    addTearDown(external.dispose);

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(ExternalAudio.channelForTest, (call) async {
      if (call.method == 'take') return null;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(ExternalAudio.channelForTest, null),
    );

    external.attach(const [], isWindows: true);
    await Future<void>.delayed(Duration.zero);

    const codec = StandardMethodCodec();
    await messenger.handlePlatformMessage(
      ExternalAudio.channelForTest.name,
      codec.encodeMethodCall(MethodCall('open', file.path)),
      (_) {},
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(played, [p.normalize(file.absolute.path)]);

    // Invalid / UNC / non-audio payloads are rejected safely.
    for (final bad in [
      r'\\server\share\song.mp3',
      'https://example.com/song.mp3',
      p.join(tempDir.path, 'notes.txt'),
    ]) {
      await messenger.handlePlatformMessage(
        ExternalAudio.channelForTest.name,
        codec.encodeMethodCall(MethodCall('open', bad)),
        (_) {},
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(played, hasLength(1));
  });

  test('P13: Android AudioSession.setActive exception returns false and blocks play', () async {
    final audioFile = await File(p.join(tempDir.path, 'a.wav')).writeAsBytes([1]);
    final player = _FocusFakePlayer();
    final handler = LirveloAudioHandler.withPlayer(player);
    addTearDown(handler.dispose);
    await handler.readyForTest;

    await handler.setQueue([_track(1, path: audioFile.path)], playImmediately: false);
    handler.androidAudioFocusPlatformOverride = true;
    handler.sessionSetActiveForTest = () async {
      throw PlatformException(code: 'FOCUS_ERROR', message: 'Focus denied');
    };

    await handler.play();
    expect(player.plays, 0);
    expect(handler.currentState.isPlaying, isFalse);

    // Non-Android unsupported plugin environment still allows playback.
    handler.androidAudioFocusPlatformOverride = false;
    handler.sessionSetActiveForTest = () async {
      throw MissingPluginException('No plugin on desktop/test');
    };
    await handler.play();
    expect(player.plays, 1);
  });

  test('P15: pure external preserves session; mixed queue saves persistent tracks with remapped index', () async {
    SharedPreferences.setMockInitialValues({});
    final dbPath = p.join(tempDir.path, 'mixed.sqlite');
    final store = PlaybackSessionStore(dbPath);
    final backend = _SpyBackend();
    late _SessionController ctrl;
    final container = ProviderContainer(
      overrides: [
        playbackControllerProvider.overrideWith(() {
          ctrl = _SessionController(backend, dbPath, store);
          return ctrl;
        }),
      ],
    );
    addTearDown(container.dispose);
    await container.read(playbackControllerProvider.future);

    final t10 = _track(10);
    final t20 = _track(20);
    final ext = _track(-1, path: 'content://provider/1');

    // Initial persistent library session.
    await backend.setQueue([t10, t20], initialIndex: 0, playImmediately: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final initialWrites = ctrl.structuralWrites;
    expect(initialWrites, 1);

    // Pure external queue must NOT overwrite prior saved session.
    await backend.setQueue([ext], initialIndex: 0, playImmediately: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(ctrl.structuralWrites, initialWrites);
    expect((await store.read())?.queueTrackIds, [10, 20]);

    // Mixed queue with active index on persistent t20 (orig 2 -> mapped 1).
    await backend.setQueue([t10, ext, t20], initialIndex: 2, playImmediately: true);
    backend.emit(
      backend.currentState.copyWith(position: const Duration(seconds: 42)),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final snapPersistent = await store.read();
    expect(snapPersistent?.queueTrackIds, [10, 20]);
    expect(snapPersistent?.currentIndex, 1);
    expect(snapPersistent?.trackId, 20);

    // Mixed queue with active index on transient ext (orig 1 -> nearest persistent 0 / t10).
    final projectedTransient = PlaybackController.projectPersistableSession(
      PlaybackStateData(
        queue: [t10, ext, t20],
        currentIndex: 1,
        currentTrack: ext,
        position: const Duration(seconds: 15),
      ),
    );
    expect(projectedTransient?.queueTrackIds, [10, 20]);
    expect(projectedTransient?.currentIndex, 0);
    expect(projectedTransient?.trackId, 10);
    expect(projectedTransient?.positionMs, 0);
    expect(projectedTransient?.currentIsPersistent, isFalse);
  });
}
