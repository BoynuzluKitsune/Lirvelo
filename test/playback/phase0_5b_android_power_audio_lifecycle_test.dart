import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lirvelo/playback/equalizer_controller.dart';
import 'package:lirvelo/playback/lirvelo_audio_handler.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/playback_session.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:shared_preferences/shared_preferences.dart';

class _StubBackend extends PlaybackBackend {
  _StubBackend({this.deviceInfo});

  EqualizerDeviceInfo? deviceInfo;
  final _ctrl = StreamController<PlaybackStateData>.broadcast();
  final List<({bool enabled, List<double> gains})> applyCalls = [];

  @override
  PlaybackStateData get currentState => const PlaybackStateData();

  @override
  Stream<PlaybackStateData> get playbackStateStream => _ctrl.stream;

  @override
  Future<EqualizerDeviceInfo?> getEqualizerInfo() async => deviceInfo;

  @override
  Future<void> applyEqualizer({
    required bool enabled,
    required List<double> bandGainsDb,
  }) async {
    applyCalls.add((
      enabled: enabled,
      gains: List<double>.unmodifiable(bandGainsDb),
    ));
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
  Future<void> dispose() async => _ctrl.close();
}

class _TestPlaybackController extends PlaybackController {
  _TestPlaybackController(this._backend);
  final PlaybackBackend _backend;

  @override
  bool get supportsNotificationPermission => true;
  @override
  Future<String> resolveDatabasePath() async => ':memory:';
  @override
  Future<PlaybackBackend> createBackend(String dbPath) async => _backend;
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

class _FakeAudioPlayer extends AudioPlayer {
  _FakeAudioPlayer();

  bool disposed = false;
  int stops = 0;

  @override
  bool get playing => false;
  @override
  Duration get position => const Duration(seconds: 12);
  @override
  Duration? get duration => const Duration(minutes: 3);
  @override
  int? get currentIndex => 0;
  @override
  double get speed => 1.0;
  @override
  List<AudioSource> get audioSources => const [];
  @override
  ProcessingState get processingState => ProcessingState.ready;
  @override
  Future<void> setShuffleModeEnabled(bool enabled) async {}
  @override
  Future<void> setLoopMode(LoopMode mode) async {}
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const libraryChannel = MethodChannel('com.lirvelo.app/library');

  group('Phase 0.5B — Notification permission lifecycle', () {
    test(
      'MissingPluginException and PlatformException do not permanently consume prompt; final decision latches',
      () async {
        SharedPreferences.setMockInitialValues({});
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        var calls = 0;
        Object? mode = 'missing';

        messenger.setMockMethodCallHandler(libraryChannel, (call) async {
          if (call.method != 'requestNotificationPermission') return null;
          calls++;
          if (mode == 'missing') {
            throw MissingPluginException('No MainActivity attached');
          }
          if (mode == 'busy') {
            throw PlatformException(code: 'permission_busy');
          }
          if (mode == 'destroyed') {
            throw PlatformException(code: 'activity_destroyed');
          }
          return mode as String;
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(libraryChannel, null),
        );

        final backend = _StubBackend();
        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(
              () => _TestPlaybackController(backend),
            ),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await backend.dispose();
        });

        await container.read(playbackControllerProvider.future);
        final notifier = container.read(playbackControllerProvider.notifier);

        // Headless cold-start (WidgetActionActivity): MissingPluginException.
        await notifier.requestNotificationPermission();
        expect(calls, 1);

        // Transient native errors also allow a later valid foreground prompt.
        mode = 'busy';
        await notifier.requestNotificationPermission();
        expect(calls, 2);

        mode = 'destroyed';
        await notifier.requestNotificationPermission();
        expect(calls, 3);

        // Actual user decision ('denied') latches and prevents future prompts.
        mode = 'denied';
        await notifier.requestNotificationPermission();
        await notifier.requestNotificationPermission();
        expect(calls, 4);
      },
    );

    test(
      'concurrent requestNotificationPermission calls coalesce into one prompt',
      () async {
        SharedPreferences.setMockInitialValues({});
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final gate = Completer<String>();
        var calls = 0;

        messenger.setMockMethodCallHandler(libraryChannel, (call) async {
          if (call.method != 'requestNotificationPermission') return null;
          calls++;
          return gate.future;
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(libraryChannel, null),
        );

        final backend = _StubBackend();
        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(
              () => _TestPlaybackController(backend),
            ),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await backend.dispose();
        });

        await container.read(playbackControllerProvider.future);
        final notifier = container.read(playbackControllerProvider.notifier);

        final f1 = notifier.requestNotificationPermission();
        final f2 = notifier.requestNotificationPermission();
        final f3 = notifier.requestNotificationPermission();
        expect(calls, 1);

        gate.complete('granted');
        await Future.wait([f1, f2, f3]);
        expect(calls, 1);

        // Latched after completion.
        await notifier.requestNotificationPermission();
        expect(calls, 1);
      },
    );
  });

  group('Phase 0.5B — Equalizer & DSP bypass ownership', () {
    test(
      'EqualizerController.refreshDeviceInfo restores isSupported after leaving offload and preserves preferences',
      () async {
        SharedPreferences.setMockInitialValues({
          'eq_enabled': true,
          'eq_preset': 'rock',
          'eq_band_gains': ['4.0', '2.0', '-1.0', '3.0', '5.0'],
        });

        final backend = _StubBackend(deviceInfo: null);
        final container = ProviderContainer();
        addTearDown(() async {
          container.dispose();
          await backend.dispose();
        });

        container
            .read(activePlaybackBackendProvider.notifier)
            .setBackend(backend);
        final ctrl = container.read(equalizerControllerProvider.notifier);
        await ctrl.waitForPendingIo();

        // Offload cold-start: no Equalizer attached yet, preferences preserved.
        final cold = container.read(equalizerControllerProvider);
        expect(cold.isSupported, isFalse);
        expect(cold.enabled, isTrue);
        expect(cold.presetName, EqualizerController.presetRock);
        expect(cold.bandGains, [4.0, 2.0, -1.0, 3.0, 5.0]);

        // Offload disabled -> backend now exposes EqualizerDeviceInfo.
        backend.deviceInfo = const EqualizerDeviceInfo(
          bandCount: 5,
          centerFrequenciesHz: [60, 230, 910, 3600, 14000],
          minDecibels: -12.0,
          maxDecibels: 12.0,
        );
        await ctrl.refreshDeviceInfo();

        final restored = container.read(equalizerControllerProvider);
        expect(restored.isSupported, isTrue);
        expect(restored.enabled, isTrue);
        expect(restored.presetName, EqualizerController.presetRock);
        expect(restored.bandGains, [4.0, 2.0, -1.0, 3.0, 5.0]);
        expect(backend.applyCalls.last.enabled, isTrue);
        expect(backend.applyCalls.last.gains, [4.0, 2.0, -1.0, 3.0, 5.0]);
      },
    );

    test(
      'LirveloAudioHandler.setDspBypassed reconfigures Android player effects attachment and disposes old player',
      () async {
        final initialPlayer = _FakeAudioPlayer();
        final created = <({bool offload, bool effects, _FakeAudioPlayer p})>[];
        final handler = LirveloAudioHandler.withPlayer(
          initialPlayer,
          initAudioSessionOverride: () async {},
        )
          ..androidOffloadPlatformOverride = true
          ..desktopFiltersPlatformOverride = false
          ..androidPlayerFactoryForTest = ({
            required bool offloadEnabled,
            required bool attachAudioEffects,
          }) async {
            final p = _FakeAudioPlayer();
            created.add((
              offload: offloadEnabled,
              effects: attachAudioEffects,
              p: p,
            ));
            return p;
          };
        addTearDown(handler.dispose);
        await handler.readyForTest;

        // Re-enable effects (offload=false, effects=true).
        await handler.setDspBypassed(false);
        expect(created.length, 1);
        expect(created.first.offload, isFalse);
        expect(created.first.effects, isTrue);
        expect(handler.androidEffectsAttachedForTest, isTrue);
        expect(initialPlayer.disposed, isTrue);

        // Bypass DSP -> detaches & releases effects on old player.
        await handler.setDspBypassed(true);
        expect(created.length, 2);
        expect(created.last.offload, isFalse);
        expect(created.last.effects, isFalse);
        expect(handler.androidEffectsAttachedForTest, isFalse);
        expect(created.first.p.disposed, isTrue);
      },
    );
  });
}
