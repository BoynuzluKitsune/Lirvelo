import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lirvelo/library/playlist_cover_service.dart';
import 'package:lirvelo/playback/lirvelo_audio_handler.dart';
import 'package:lirvelo/src/rust/api/library.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class _PhaseBPlayer extends AudioPlayer {
  final List<AudioSource> _sources = [];
  final _errorController = StreamController<PlayerException>.broadcast();
  final _stateController = StreamController<PlayerState>.broadcast();
  final _indexController = StreamController<int?>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _processingController = StreamController<ProcessingState>.broadcast();

  bool _playing = false;
  bool disposed = false;
  int stops = 0;
  int plays = 0;
  int? _index;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(minutes: 3);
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

  void emitPosition(Duration pos) {
    _position = pos;
    _positionController.add(pos);
  }

  void setIndexAndPosition(int index, Duration pos) {
    _index = index;
    _position = pos;
    _indexController.add(index);
  }

  @override
  Future<Duration?> setAudioSources(
    List<AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ShuffleOrder? shuffleOrder,
  }) async {
    if (onSetAudioSources != null) await onSetAudioSources!();
    _sources
      ..clear()
      ..addAll(audioSources);
    _index = initialIndex;
    _position = initialPosition ?? Duration.zero;
    _processingState = ProcessingState.ready;
    return _duration;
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
    stops++;
    _playing = false;
    _processingState = ProcessingState.idle;
    _stateController.add(PlayerState(false, _processingState));
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    if (onSeek != null) await onSeek!(position, index);
    _index = index ?? _index;
    _position = position ?? Duration.zero;
    if (index != null) _indexController.add(_index);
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
    disposed = true;
    await _errorController.close();
    await _stateController.close();
    await _indexController.close();
    await _positionController.close();
    await _processingController.close();
  }
}

Track _makeTrack(int id, String path) => Track(
  id: id,
  path: path,
  title: 'Track $id',
  durationMs: 180000,
  fileModified: 1,
  addedAt: 1,
  playCount: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  late File audioFile;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('lirvelo_phase_b_');
    audioFile = await File(p.join(tempDir.path, 't.wav')).writeAsBytes([1, 2]);
  });

  tearDown(() async {
    if (tempDir.existsSync()) await tempDir.delete(recursive: true);
  });

  test('P04: repeated seeks and errors leave _pendingOperations empty', () async {
    final player = _PhaseBPlayer();
    final handler = LirveloAudioHandler.withPlayer(player);
    addTearDown(handler.dispose);
    await handler.readyForTest;
    handler.seekTimeout = const Duration(milliseconds: 40);

    await handler.setQueue([_makeTrack(1, audioFile.path)], playImmediately: true);
    for (var i = 0; i < 10; i++) {
      await handler.seek(Duration(seconds: i));
    }
    expect(handler.pendingOperationsCountForTest, 0);

    player.onSeek = (_, _) async => throw PlayerException(500, 'boom', 0);
    await handler.seek(const Duration(seconds: 12));
    expect(handler.pendingOperationsCountForTest, 0);

    player.onSeek = (_, _) => Completer<void>().future;
    await handler.seek(const Duration(seconds: 15));
    expect(handler.pendingOperationsCountForTest, 0);
  });

  test('P05: dispose completes all pending jump waiters with false', () async {
    final player = _PhaseBPlayer();
    final handler = LirveloAudioHandler.withPlayer(player);
    await handler.readyForTest;

    await handler.setQueue([
      _makeTrack(1, audioFile.path),
      _makeTrack(2, audioFile.path),
      _makeTrack(3, audioFile.path),
    ], playImmediately: true);

    final seekGate = Completer<void>();
    player.onSeek = (_, _) => seekGate.future;

    final w1 = handler.jumpToIndex(1);
    final w2 = handler.jumpToIndex(2);
    await Future<void>.delayed(const Duration(milliseconds: 10));

    await handler.dispose();
    expect(await w1.timeout(const Duration(seconds: 2)), isFalse);
    expect(await w2.timeout(const Duration(seconds: 2)), isFalse);
    expect(handler.pendingOperationsCountForTest, 0);
    seekGate.complete();
  });

  test('P06: Windows EQ A -> B -> A cancels stale B and ends on A', () async {
    final player = _PhaseBPlayer();
    final handler = LirveloAudioHandler.withPlayer(player);
    addTearDown(handler.dispose);
    await handler.readyForTest;
    handler.desktopFiltersPlatformOverride = true;

    final applied = <String>[];
    var failNext = false;
    handler.applyDesktopFiltersOverrideForTest = (graph) async {
      if (failNext) {
        failNext = false;
        throw StateError('filter error');
      }
      applied.add(graph);
    };

    // Apply A and let debounce fire.
    await handler.applyEqualizer(enabled: true, bandGainsDb: [3, 0, 0, 0, 0]);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(applied, hasLength(1));
    final graphA = applied.first;

    // A -> B -> A within debounce window: B must never be applied.
    await handler.applyEqualizer(enabled: true, bandGainsDb: [-6, 0, 0, 0, 0]);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await handler.applyEqualizer(enabled: true, bandGainsDb: [3, 0, 0, 0, 0]);
    await Future<void>.delayed(const Duration(milliseconds: 220));
    expect(applied, [graphA]);

    // Failed native apply must not poison _lastDesktopFilterGraph.
    failNext = true;
    await handler.applyEqualizer(enabled: true, bandGainsDb: [6, 0, 0, 0, 0]);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(applied, [graphA]);

    await handler.applyEqualizer(enabled: true, bandGainsDb: [6, 0, 0, 0, 0]);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(applied, hasLength(2));
    expect(applied.last, isNot(graphA));
  });

  test('P07: offload swap re-reads live position and pause intent after prepare', () async {
    final oldPlayer = _PhaseBPlayer();
    final handler = LirveloAudioHandler.withPlayer(oldPlayer);
    addTearDown(handler.dispose);
    await handler.readyForTest;
    handler.androidOffloadPlatformOverride = true;

    await handler.setQueue(
      [_makeTrack(1, audioFile.path), _makeTrack(2, audioFile.path)],
      initialIndex: 0,
      initialPosition: const Duration(seconds: 25),
      playImmediately: true,
    );

    final candidate = _PhaseBPlayer();
    candidate.onSetAudioSources = () async {
      // Simulate old player advancing during candidate prepare.
      oldPlayer.setIndexAndPosition(0, const Duration(seconds: 33));
    };
    handler.offloadPlayerFactoryForTest = (_) async => candidate;

    await handler.setAndroidAudioOffloadActive(true);
    expect(oldPlayer.disposed, isTrue);
    expect(candidate.position, const Duration(seconds: 33));
    expect(candidate.plays, 1);
  });

  test('P08: play stats ignore seeks and stale ticks, count real elapsed once', () async {
    final player = _PhaseBPlayer();
    final handler = LirveloAudioHandler.withPlayer(player);
    addTearDown(handler.dispose);
    await handler.readyForTest;

    final recorded = <int>[];
    handler.recordPlayOverrideForTest = (id) async => recorded.add(id);

    await handler.setQueue(
      [_makeTrack(10, audioFile.path), _makeTrack(20, audioFile.path)],
      initialIndex: 0,
      playImmediately: true,
    );

    // Seeking past 30 s must NOT record a play.
    await handler.seek(const Duration(seconds: 45));
    player.emitPosition(const Duration(seconds: 45));
    await Future<void>.delayed(Duration.zero);
    expect(recorded, isEmpty);

    // Real 1 s elapsed ticks totaling 30 s record track 10 ONCE.
    await handler.seek(Duration.zero);
    for (var s = 0; s <= 35; s++) {
      player.emitPosition(Duration(seconds: s));
    }
    await Future<void>.delayed(Duration.zero);
    expect(recorded, [10]);

    // Jump to track 20 and emit stale 45 s position from track 10 -> no false credit.
    await handler.jumpToIndex(1);
    player.emitPosition(const Duration(seconds: 45));
    player.emitPosition(const Duration(seconds: 46));
    await Future<void>.delayed(Duration.zero);
    expect(recorded, [10]);
  });

  test('I01: ArtworkThumbnail.isValidCoverFile and PlaylistCoversState do zero sync disk I/O', () async {
    SharedPreferences.setMockInitialValues({});
    ArtworkThumbnail.clearCoverValidityCache();
    ArtworkThumbnail.coverValidityDiskChecksForTest = 0;
    final missing = p.join(tempDir.path, 'nope.jpg');
    expect(ArtworkThumbnail.isValidCoverFile(missing), isTrue);
    expect(ArtworkThumbnail.coverValidityDiskChecksForTest, 0);

    final validImg = await File(p.join(tempDir.path, 'ok.jpg'))
        .writeAsBytes(const [0xFF, 0xD8, 0xFF, 0xD9]);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final ctrl = container.read(playlistCoversProvider.notifier);
    await ctrl.setCustomCoverPath(1, missing);
    expect(container.read(playlistCoversProvider).coverPathFor(1), isNull);
    await ctrl.setCustomCoverPath(1, validImg.path);
    expect(container.read(playlistCoversProvider).coverPathFor(1), validImg.path);
  });

  test('I05: idle timer reschedules when _isSyncingQueue is temporarily true', () async {
    final player = _PhaseBPlayer();
    final handler = LirveloAudioHandler.withPlayer(player);
    addTearDown(handler.dispose);
    await handler.readyForTest;
    handler.idlePauseReleaseDuration = const Duration(milliseconds: 30);

    await handler.setQueue([_makeTrack(1, audioFile.path)], playImmediately: true);
    await handler.pause();
    expect(handler.hasActiveIdlePauseTimer, isTrue);

    final seekGate = Completer<void>();
    player.onSeek = (_, _) => seekGate.future;
    final blockedSeek = handler.seek(const Duration(seconds: 5));

    // Timer fires while _isSyncingQueue is true -> must reschedule, not stop/drop.
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(player.stops, 0);
    expect(handler.hasActiveIdlePauseTimer, isTrue);

    seekGate.complete();
    await blockedSeek;

    // Rescheduled timer fires once sync finishes.
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(player.stops, 1);
  });
}
