import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lirvelo/playback/lirvelo_audio_handler.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/playback_session.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _WidgetTestAudioPlayer extends AudioPlayer {
  final List<AudioSource> _sources = [];
  bool _playing = false;
  Duration _position = const Duration(seconds: 10);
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

class _SpyPolicyBackend extends PlaybackBackend {
  final _ctrl = StreamController<PlaybackStateData>.broadcast();
  final PlaybackStateData _state = const PlaybackStateData();
  final List<(bool active, bool refreshNow)> policyCalls = [];

  @override
  PlaybackStateData get currentState => _state;

  @override
  Stream<PlaybackStateData> get playbackStateStream => _ctrl.stream;

  @override
  void setWidgetProgressPolicy({
    required bool active,
    bool refreshNow = false,
  }) {
    policyCalls.add((active, refreshNow));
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

class _TestPolicyController extends PlaybackController {
  _TestPolicyController(this.backend);
  final _SpyPolicyBackend backend;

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
  Future<List<rust_pl.Playlist>> loadWidgetPlaylists(String dbPath) async =>
      const [];

  @override
  Future<PlaybackSession?> readSessionSnapshot() async => null;

  @override
  Future<void> writeSessionSnapshot(PlaybackSession session) async {}

  @override
  bool get supportsWidgetSync => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('LirveloAudioHandler gates updateWidgetProgress IPC on widget/screen policy', () async {
    final tempDir = await Directory.systemTemp.createTemp('lirvelo_w_ipc_');
    addTearDown(() => tempDir.delete(recursive: true));
    final audioFile = File(p.join(tempDir.path, 'sample.flac'));
    await audioFile.writeAsBytes(const [1, 2, 3, 4]);

    final progressCalls = <Object?>[];
    const channel = MethodChannel('com.lirvelo.app/widgets');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'updateWidgetProgress') {
        progressCalls.add(call.arguments);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final player = _WidgetTestAudioPlayer();
    final handler = LirveloAudioHandler.withPlayer(player)
      ..widgetProgressPlatformOverride = true;
    addTearDown(handler.dispose);

    await handler.setQueue([
      rust.Track(
        id: 1,
        path: audioFile.path,
        title: 'T1',
        durationMs: 180000,
        fileModified: 1,
        addedAt: 1,
        playCount: 0,
      ),
    ], playImmediately: true);

    // Default policy is inactive -> 0 updateWidgetProgress IPCs even on immediate push.
    handler.pushWidgetProgressForTest(
      const Duration(seconds: 20),
      const Duration(minutes: 3),
      immediate: true,
    );
    await Future<void>.delayed(Duration.zero);
    expect(progressCalls, isEmpty);

    // Widget attaches / screen turns on with refreshNow: true -> 1 immediate refresh.
    handler.setWidgetProgressPolicy(active: true, refreshNow: true);
    await Future<void>.delayed(Duration.zero);
    expect(progressCalls, hasLength(1));

    // Screen turns off -> subsequent pushes are suppressed.
    handler.setWidgetProgressPolicy(active: false, refreshNow: false);
    handler.pushWidgetProgressForTest(
      const Duration(seconds: 40),
      const Duration(minutes: 3),
      immediate: true,
    );
    await Future<void>.delayed(Duration.zero);
    expect(progressCalls, hasLength(1));
  });

  test('PlaybackController forwards onWidgetProgressState to backend policy', () async {
    SharedPreferences.setMockInitialValues({});
    final backend = _SpyPolicyBackend();
    late _TestPolicyController ctrl;
    final container = ProviderContainer(
      overrides: [
        playbackControllerProvider.overrideWith(() {
          ctrl = _TestPolicyController(backend);
          return ctrl;
        }),
      ],
    );
    addTearDown(container.dispose);

    await container.read(playbackControllerProvider.future);

    ctrl.handleWidgetProgressStateArguments({
      'hasProgressWidget': true,
      'isInteractive': true,
      'refreshNow': true,
    });
    ctrl.handleWidgetProgressStateArguments({
      'hasProgressWidget': true,
      'isInteractive': false,
      'refreshNow': false,
    });
    ctrl.handleWidgetProgressStateArguments({
      'hasProgressWidget': false,
      'isInteractive': true,
      'refreshNow': false,
    });

    expect(backend.policyCalls, [
      (true, true),
      (false, false),
      (false, false),
    ]);
  });
}
