import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/playback/equalizer_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/playback_session.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/playback/replay_gain_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/equalizer_dialog.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:shared_preferences/shared_preferences.dart';

class _PhaseCBackend extends PlaybackBackend {
  final _ctrl = StreamController<PlaybackStateData>.broadcast();
  PlaybackStateData _state = const PlaybackStateData();
  final List<double> replayGainMultipliers = [];
  final List<List<double>> eqApplyGains = [];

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
  Future<void> setReplayGainMultiplier(double multiplier) async {
    replayGainMultipliers.add(multiplier);
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {}

  @override
  void setAudioBehavior({
    bool? pauseOnNoisy,
    bool? duckOnInterruption,
    bool? autoContinue,
  }) {}

  @override
  Future<EqualizerDeviceInfo?> getEqualizerInfo() async =>
      const EqualizerDeviceInfo(
        bandCount: 5,
        centerFrequenciesHz: [60, 230, 910, 3600, 14000],
        minDecibels: -12.0,
        maxDecibels: 12.0,
      );

  @override
  Future<void> applyEqualizer({
    required bool enabled,
    required List<double> bandGainsDb,
  }) async {
    eqApplyGains.add(List<double>.from(bandGainsDb));
  }

  @override
  void clearError() {}

  @override
  Future<void> dispose() async => _ctrl.close();
}

class _PhaseCPlaybackController extends PlaybackController {
  _PhaseCPlaybackController({
    required this.backend,
    required this.tracksToRestore,
    this.snapshotToRestore,
  });

  final _PhaseCBackend backend;
  final List<rust.Track> tracksToRestore;
  final PlaybackSession? snapshotToRestore;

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
  ) async => tracksToRestore;

  @override
  Future<PlaybackSession?> readSessionSnapshot() async => snapshotToRestore;

  @override
  Future<List<rust_pl.Playlist>> loadWidgetPlaylists(String dbPath) async =>
      const [];

  @override
  Future<void> writeSessionSnapshot(PlaybackSession session) async {}

  @override
  bool get supportsWidgetSync => false;

  @override
  bool get supportsNotificationPermission => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    '1. restored first track applies ReplayGain immediately after build()',
    () async {
      SharedPreferences.setMockInitialValues({
        'rg_mode': ReplayGainMode.track.index,
      });
      final backend = _PhaseCBackend();
      const restoredTrack = rust.Track(
        id: 7,
        path: '/music/rg.flac',
        title: 'RG Track',
        replaygainTrackGain: -6.0,
        fileModified: 1,
        addedAt: 1,
        playCount: 0,
      );
      final ctrl = _PhaseCPlaybackController(
        backend: backend,
        tracksToRestore: const [restoredTrack],
        snapshotToRestore: const PlaybackSession(
          queueTrackIds: [7],
          trackId: 7,
          currentIndex: 0,
          positionMs: 1200,
          shuffle: false,
          repeatMode: RepeatMode.off,
        ),
      );
      final container = ProviderContainer(
        overrides: [playbackControllerProvider.overrideWith(() => ctrl)],
      );
      addTearDown(container.dispose);

      // Ensure ReplayGainController finishes loading prefs before build completes.
      container.read(replayGainControllerProvider);
      await Future<void>.delayed(Duration.zero);

      final state = await container.read(playbackControllerProvider.future);
      expect(state.currentTrack?.id, 7);
      expect(backend.replayGainMultipliers, isNotEmpty);
      expect(backend.replayGainMultipliers.last, closeTo(0.501, 0.01));
    },
  );

  test(
    '2. requestNotificationPermission prompts at most once per session',
    () async {
      SharedPreferences.setMockInitialValues({});
      var promptCount = 0;
      const channel = MethodChannel('com.lirvelo.app/library');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'requestNotificationPermission') {
          promptCount++;
          return 'granted';
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final backend = _PhaseCBackend();
      final ctrl = _PhaseCPlaybackController(
        backend: backend,
        tracksToRestore: const [],
      );
      final container = ProviderContainer(
        overrides: [playbackControllerProvider.overrideWith(() => ctrl)],
      );
      addTearDown(container.dispose);

      await container.read(playbackControllerProvider.future);
      final notifier = container.read(playbackControllerProvider.notifier);

      const track = rust.Track(
        id: 1,
        path: '/music/a.flac',
        title: 'A',
        fileModified: 1,
        addedAt: 1,
        playCount: 0,
      );
      await notifier.playTrackList([track], 0);
      await notifier.play();
      await notifier.next();
      await notifier.requestNotificationPermission();

      expect(promptCount, 1);
    },
  );

  test(
    '3. AppLogger fully redacts Unix, Windows, and file:// paths containing spaces',
    () {
      AppLogger.clearDiagnostics();

      const unixLine =
          'Failed opening /storage/emulated/0/Music/My Favorite Song (Live).flac';
      final scrubbedUnix = AppLogger.sanitizeDiagnosticLine(unixLine);
      expect(scrubbedUnix, 'Failed opening <path>');
      expect(scrubbedUnix, isNot(contains('Song')));
      expect(scrubbedUnix, isNot(contains('.flac')));

      const winLine =
          r'IO error at C:\Users\Alice Smith\Music\My Song Name.mp3';
      final scrubbedWin = AppLogger.sanitizeDiagnosticLine(winLine);
      expect(scrubbedWin, 'IO error at <path>');
      expect(scrubbedWin, isNot(contains('Alice')));
      expect(scrubbedWin, isNot(contains('.mp3')));

      const uriLine =
          'Decode failed for file:///storage/emulated/0/Music/My Song.opus';
      final scrubbedUri = AppLogger.sanitizeDiagnosticLine(uriLine);
      expect(scrubbedUri, 'Decode failed for <path>');
      expect(scrubbedUri, isNot(contains('Song.opus')));

      appLog(
        'Player',
        'Error reading /storage/emulated/0/Music/Private Track Title.flac',
        StateError('broken'),
      );
      final diags = AppLogger.recentDiagnosticErrors();
      expect(diags.single, contains('<path>'));
      expect(diags.single, contains('StateError'));
      expect(diags.single, isNot(contains('Private')));
      expect(diags.single, isNot(contains('.flac')));
    },
  );

  testWidgets(
    '4. EqualizerDialog applies gains immediately on onChanged, persists on onChangeEnd, and flushes on dispose',
    (tester) async {
      SharedPreferences.setMockInitialValues({'eq_enabled': true});
      final backend = _PhaseCBackend();

      final container = ProviderContainer();
      addTearDown(() async {
        container.dispose();
        await backend.dispose();
      });
      container
          .read(activePlaybackBackendProvider.notifier)
          .setBackend(backend);
      await container
          .read(equalizerControllerProvider.notifier)
          .waitForPendingIo();
      backend.eqApplyGains.clear();

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: const Scaffold(body: EqualizerDialog()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Drag slider 0 without releasing -> onChanged applies to backend, does NOT write prefs yet.
      final slider0 = tester.widget<Slider>(
        find.byKey(const Key('eq_band_slider_0')),
      );
      slider0.onChanged!(4.5);
      await tester.pump();
      await container
          .read(equalizerControllerProvider.notifier)
          .waitForPendingIo();

      expect(backend.eqApplyGains.last[0], 4.5);
      final prefsBeforeEnd = await SharedPreferences.getInstance();
      expect(prefsBeforeEnd.getStringList('eq_band_gains'), isNull);

      // Release slider 0 -> onChangeEnd persists to SharedPreferences.
      slider0.onChangeEnd!(4.5);
      await container
          .read(equalizerControllerProvider.notifier)
          .waitForPendingIo();
      final prefsAfterEnd = await SharedPreferences.getInstance();
      expect(prefsAfterEnd.getStringList('eq_band_gains')?[0], '4.5');

      // Drag slider 1 without onChangeEnd, then dispose EqualizerDialog -> dispose flushes write.
      final slider1 = tester.widget<Slider>(
        find.byKey(const Key('eq_band_slider_1')),
      );
      slider1.onChanged!(-3.0);
      await tester.pump();
      expect(
        (await SharedPreferences.getInstance()).getStringList('eq_band_gains')?[1],
        '0.0',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await container
          .read(equalizerControllerProvider.notifier)
          .waitForPendingIo();
      expect(
        (await SharedPreferences.getInstance()).getStringList('eq_band_gains')?[1],
        '-3.0',
      );
    },
  );
}
