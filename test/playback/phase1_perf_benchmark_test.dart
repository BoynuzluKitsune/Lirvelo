import 'dart:async';
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lirvelo/playback/lirvelo_audio_handler.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/playback_session.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/lyrics.dart' as rust_lyrics;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/now_playing/synced_lyrics_view.dart';
import 'package:lirvelo/ui/settings/backup_settings_screen.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _BenchAudioPlayer extends AudioPlayer {
  final List<AudioSource> _sources = [];
  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(minutes: 3);
  int? _index;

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
  Future<void> play() async {
    _playing = true;
  }

  @override
  Future<void> pause() async {
    _playing = false;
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
}

class _BenchSpyBackend extends PlaybackBackend {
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
  Future<void> dispose() async {
    await _ctrl.close();
  }
}

class _CountingSessionStore extends PlaybackSessionStore {
  _CountingSessionStore(super.dbPath);

  int structuralWrites = 0;
  int structuralBytes = 0;

  @override
  Future<void> write(PlaybackSession session) async {
    structuralWrites++;
    structuralBytes += session.encode().length;
    await super.write(session);
  }
}

class _BenchPlaybackController extends PlaybackController {
  _BenchPlaybackController({
    required this.backend,
    required this.dbPath,
    required this.store,
  });

  final _BenchSpyBackend backend;
  final String dbPath;
  final _CountingSessionStore store;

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
  Future<PlaybackSession?> readSessionSnapshot() => store.read();

  @override
  Future<void> writeSessionSnapshot(PlaybackSession session) =>
      store.write(session);

  @override
  bool get supportsWidgetSync => false;
}

class _FakeLyricsPlaybackController extends PlaybackController {
  _FakeLyricsPlaybackController(this._initial);
  final PlaybackStateData _initial;

  @override
  Future<PlaybackStateData> build() async => _initial;

  void emitPosition(Duration pos) {
    final current = state.value ?? _initial;
    state = AsyncData(current.copyWith(position: pos));
  }
}

class _FakeLyricsController extends LyricsController {
  _FakeLyricsController(this._initial);
  final LyricsState _initial;

  @override
  LyricsState build() => _initial;
}

int _countOffsetLayers(Layer? root) {
  if (root == null) return 0;
  var count = root is OffsetLayer ? 1 : 0;
  if (root is ContainerLayer) {
    var child = root.firstChild;
    while (child != null) {
      count += _countOffsetLayers(child);
      child = child.nextSibling;
    }
  }
  return count;
}

int _countRepaintBoundaries(Element root) {
  var count = 0;
  void visit(Element el) {
    if (el.widget is RepaintBoundary) count++;
    el.visitChildren(visit);
  }

  visit(root);
  return count;
}

rust.Track _makeTrack(int id, String path, {String? coverPath}) => rust.Track(
  id: id,
  path: path,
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
  late List<String> coverPaths;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('lirvelo_p1_bench_');
    audioFile = File(p.join(tempDir.path, 'sample.flac'));
    await audioFile.writeAsBytes(const [1, 2, 3, 4]);
    coverPaths = <String>[];
    for (var i = 0; i < 50; i++) {
      final path = p.join(tempDir.path, 'cover_$i.jpg');
      if (i.isEven) {
        await File(path).writeAsBytes(const [0xFF, 0xD8, 0xFF, 0xD9]);
      }
      coverPaths.add(path);
    }
  });

  tearDownAll(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('1B benchmark: 5,000-track queue sync', () async {
    final tracks5k = List<rust.Track>.generate(
      5000,
      (i) => _makeTrack(
        i + 1,
        audioFile.path,
        coverPath: coverPaths[i % coverPaths.length],
      ),
      growable: false,
    );
    final player = _BenchAudioPlayer();
    final handler = LirveloAudioHandler.withPlayer(player)
      ..widgetProgressPlatformOverride = true;
    addTearDown(handler.dispose);

    final swQueue = Stopwatch()..start();
    await handler.setQueue(tracks5k, initialIndex: 2500, playImmediately: false);
    swQueue.stop();
    debugPrint(
      'BENCH_1B: setQueue_5000_ms=${swQueue.elapsedMilliseconds} '
      'media_session_queue_len=${handler.queue.value.length} '
      'playback_queue_index=${handler.playbackState.value.queueIndex}',
    );
  });

  test('1C benchmark: 5,000-track session write cadence (real async)', () async {
    SharedPreferences.setMockInitialValues({});
    final tracks5k = List<rust.Track>.generate(
      5000,
      (i) => _makeTrack(i + 1, audioFile.path),
      growable: false,
    );
    final dbPath = p.join(tempDir.path, 'bench.sqlite');
    final store = _CountingSessionStore(dbPath);
    final spyBackend = _BenchSpyBackend();
    final container = ProviderContainer(
      overrides: [
        playbackControllerProvider.overrideWith(
          () => _BenchPlaybackController(
            backend: spyBackend,
            dbPath: dbPath,
            store: store,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(playbackControllerProvider.future);
    await spyBackend.setQueue(tracks5k, initialIndex: 0, playImmediately: true);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final initialWrites = store.structuralWrites;
    final initialBytes = store.structuralBytes;

    // Emit 12 steady playback ticks separated by >5s (baseline) or elapsed
    // time. Here we measure actual ticks over 600ms + report single snapshot size.
    for (var i = 1; i <= 12; i++) {
      spyBackend.emit(
        spyBackend.currentState.copyWith(position: Duration(seconds: i * 5)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    final sessionFile = File('$dbPath.session.json');
    final posFile = File('$dbPath.session.pos.json');
    final singleSessionBytes = sessionFile.existsSync()
        ? sessionFile.lengthSync()
        : 0;
    final posBytes = posFile.existsSync() ? posFile.lengthSync() : 0;

    debugPrint(
      'BENCH_1C: steady_12ticks_structural_writes=${store.structuralWrites - initialWrites} '
      'steady_12ticks_structural_bytes=${store.structuralBytes - initialBytes} '
      'total_structural_writes=${store.structuralWrites} '
      'single_session_file_bytes=$singleSessionBytes '
      'pos_file_bytes=$posBytes',
    );
  });

  test('1D benchmark: widget IPC and SleepTimer', () async {
    var widgetProgressIpcCount = 0;
    const widgetChannel = MethodChannel('com.lirvelo.app/widgets');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(widgetChannel, (call) async {
      if (call.method == 'updateWidgetProgress') {
        widgetProgressIpcCount++;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(widgetChannel, null));

    final player = _BenchAudioPlayer();
    final handler = LirveloAudioHandler.withPlayer(player)
      ..widgetProgressPlatformOverride = true;
    addTearDown(handler.dispose);
    await handler.setQueue([
      _makeTrack(1, audioFile.path),
    ], playImmediately: true);
    for (var sec = 1; sec <= 15; sec++) {
      await handler.seek(Duration(seconds: sec));
    }
    debugPrint(
      'BENCH_1D_WIDGET_IPC: host_ipc_count=$widgetProgressIpcCount '
      'platform=${Platform.operatingSystem}',
    );
  });

  test('1E benchmark: ArtworkThumbnail.isValidCoverFile & backup dir scan', () async {
    ArtworkThumbnail.clearCoverValidityCache();
    ArtworkThumbnail.coverValidityDiskChecksForTest = 0;
    final swArt = Stopwatch()..start();
    var validCount = 0;
    for (var i = 0; i < 1000; i++) {
      if (ArtworkThumbnail.isValidCoverFile(coverPaths[i % coverPaths.length])) {
        validCount++;
      }
    }
    swArt.stop();
    debugPrint(
      'BENCH_1E_ARTWORK_VALIDITY: checks=1000 valid=$validCount '
      'disk_checks=${ArtworkThumbnail.coverValidityDiskChecksForTest} '
      'us=${swArt.elapsedMicroseconds}',
    );

    final coversBenchDir = Directory(p.join(tempDir.path, 'covers_500'));
    await coversBenchDir.create(recursive: true);
    for (var i = 0; i < 500; i++) {
      await File(
        p.join(coversBenchDir.path, 'c_$i.jpg'),
      ).writeAsBytes(const [1, 2, 3, 4, 5, 6, 7, 8]);
    }
    final swBackup = Stopwatch()..start();
    final stats = await computeBackupStorageStats(
      dbPath: p.join(tempDir.path, 'missing_db.sqlite'),
      coversPath: coversBenchDir.path,
    );
    swBackup.stop();
    debugPrint(
      'BENCH_1E_BACKUP_ASYNC: files=${stats.coverFiles} bytes=${stats.coverBytes} total_us=${swBackup.elapsedMicroseconds}',
    );
  });

  testWidgets('1E widget benchmark: ArtworkThumbnail & SyncedLyricsView', (
    tester,
  ) async {
    final tokens = LirveloThemePalette.wada255.dark;
    await tester.pumpWidget(
      MaterialApp(
        theme: tokens.toThemeData(),
        home: Scaffold(
          body: ListView.builder(
            itemCount: 60,
            itemBuilder: (_, i) => ArtworkThumbnail(
              coverPath: coverPaths[i % coverPaths.length],
              size: 48,
              tokens: tokens,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final artElement = tester.element(find.byType(ListView));
    final artRbCount = _countRepaintBoundaries(artElement);
    final artLayerCount = _countOffsetLayers(
      RendererBinding.instance.renderViews.first.debugLayer,
    );
    debugPrint(
      'BENCH_1E_ARTWORK_RB: visible_rb=$artRbCount total_offset_layers=$artLayerCount',
    );

    final enhancedLines = List<rust_lyrics.LyricLine>.generate(
      150,
      (i) => rust_lyrics.LyricLine(
        timeMs: (i + 1) * 2000,
        text:
            '<00:${(i ~/ 30).toString().padLeft(2, '0')}.10>Line $i '
            '<00:${(i ~/ 30).toString().padLeft(2, '0')}.50>enhanced '
            '<00:${(i ~/ 30).toString().padLeft(2, '0')}.90>karaoke',
      ),
      growable: false,
    );
    final lyricTrack = _makeTrack(1, audioFile.path);
    final fakeLyricsPlayback = _FakeLyricsPlaybackController(
      PlaybackStateData(
        currentTrack: lyricTrack,
        queue: [lyricTrack],
        isPlaying: true,
        position: Duration.zero,
        duration: const Duration(minutes: 5),
      ),
    );
    final fakeLyrics = _FakeLyricsController(
      LyricsState(
        trackId: 1,
        lyrics: rust_lyrics.LyricsResult(
          trackId: 1,
          isSynced: true,
          isInstrumental: false,
          lines: enhancedLines,
          source: 'cache',
        ),
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playbackControllerProvider.overrideWith(() => fakeLyricsPlayback),
          lyricsControllerProvider.overrideWith(() => fakeLyrics),
        ],
        child: MaterialApp(
          theme: tokens.toThemeData(),
          home: const Scaffold(
            body: SizedBox(
              height: 400,
              width: 360,
              child: SyncedLyricsView(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final lyricsElement = tester.element(find.byType(SyncedLyricsView));
    final lyricsRbCount = _countRepaintBoundaries(lyricsElement);
    final lyricsLayerCount = _countOffsetLayers(
      RendererBinding.instance.renderViews.first.debugLayer,
    );

    final swLyrics = Stopwatch()..start();
    stripEnhancedLrcTagsCallsForTest = 0;
    for (var step = 1; step <= 20; step++) {
      fakeLyricsPlayback.emitPosition(Duration(milliseconds: step * 2000));
      await tester.pump();
    }
    swLyrics.stop();
    await tester.pumpAndSettle();
    debugPrint(
      'BENCH_1E_LYRICS: transitions=20 elapsed_ms=${swLyrics.elapsedMilliseconds} '
      'strip_calls_during_transitions=$stripEnhancedLrcTagsCallsForTest '
      'rb_count=$lyricsRbCount offset_layers=$lyricsLayerCount',
    );
  });
}
