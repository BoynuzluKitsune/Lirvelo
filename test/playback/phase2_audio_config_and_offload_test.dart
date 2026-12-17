import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lirvelo/core/backup_validator.dart';
import 'package:lirvelo/playback/just_audio_backend.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/playback_session.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/playback/replay_gain_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/settings/audio_settings_screen.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:shared_preferences/shared_preferences.dart';

class _StubPlaybackBackend extends PlaybackBackend {
  final _ctrl = StreamController<PlaybackStateData>.broadcast();
  @override
  PlaybackStateData get currentState => const PlaybackStateData();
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

class _StubPlaybackController extends PlaybackController {
  final _backend = _StubPlaybackBackend();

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('2A: LirveloAndroidAudioConfig builds bounded local-file AndroidLoadControl', () {
    final config = LirveloAndroidAudioConfig.buildLocalLoadConfiguration();
    final lc = config.androidLoadControl!;
    expect(lc.minBufferDuration, const Duration(seconds: 15));
    expect(lc.maxBufferDuration, const Duration(seconds: 30));
    expect(lc.bufferForPlaybackDuration, const Duration(milliseconds: 1000));
    expect(
      lc.bufferForPlaybackAfterRebufferDuration,
      const Duration(milliseconds: 2000),
    );
    expect(lc.targetBufferBytes, 8 * 1024 * 1024);
    expect(lc.prioritizeTimeOverSizeThresholds, isFalse);
    expect(lc.backBufferDuration, Duration.zero);
  });

  test('2B: shouldEnableAudioOffload enforces opt-in + full DSP auto-bypass matrix', () {
    // Baseline eligible case.
    expect(
      shouldEnableAudioOffload(
        experimentalAudioOffload: true,
        equalizerEnabled: false,
        replayGainMode: ReplayGainMode.off,
        replayGainPreAmpDb: 0.0,
        playbackSpeed: 1.0,
        isAndroid: true,
      ),
      isTrue,
    );

    // Setting off -> disabled.
    expect(
      shouldEnableAudioOffload(
        experimentalAudioOffload: false,
        equalizerEnabled: false,
        replayGainMode: ReplayGainMode.off,
        replayGainPreAmpDb: 0.0,
        playbackSpeed: 1.0,
        isAndroid: true,
      ),
      isFalse,
    );

    // Non-Android -> disabled.
    expect(
      shouldEnableAudioOffload(
        experimentalAudioOffload: true,
        equalizerEnabled: false,
        replayGainMode: ReplayGainMode.off,
        replayGainPreAmpDb: 0.0,
        playbackSpeed: 1.0,
        isAndroid: false,
      ),
      isFalse,
    );

    // EQ enabled -> bypassed.
    expect(
      shouldEnableAudioOffload(
        experimentalAudioOffload: true,
        equalizerEnabled: true,
        replayGainMode: ReplayGainMode.off,
        replayGainPreAmpDb: 0.0,
        playbackSpeed: 1.0,
      ),
      isFalse,
    );

    // ReplayGain track/album -> bypassed.
    for (final mode in [ReplayGainMode.track, ReplayGainMode.album]) {
      expect(
        shouldEnableAudioOffload(
          experimentalAudioOffload: true,
          equalizerEnabled: false,
          replayGainMode: mode,
          replayGainPreAmpDb: 0.0,
          playbackSpeed: 1.0,
        ),
        isFalse,
      );
    }

    // Non-zero pre-amp -> bypassed.
    expect(
      shouldEnableAudioOffload(
        experimentalAudioOffload: true,
        equalizerEnabled: false,
        replayGainMode: ReplayGainMode.off,
        replayGainPreAmpDb: 1.5,
        playbackSpeed: 1.0,
      ),
      isFalse,
    );

    // Custom playback speed -> bypassed.
    expect(
      shouldEnableAudioOffload(
        experimentalAudioOffload: true,
        equalizerEnabled: false,
        replayGainMode: ReplayGainMode.off,
        replayGainPreAmpDb: 0.0,
        playbackSpeed: 1.25,
      ),
      isFalse,
    );

    // External DSP bypass enabled -> bypassed.
    expect(
      shouldEnableAudioOffload(
        experimentalAudioOffload: true,
        equalizerEnabled: false,
        replayGainMode: ReplayGainMode.off,
        replayGainPreAmpDb: 0.0,
        playbackSpeed: 1.0,
        disableBuiltInDsp: true,
      ),
      isFalse,
    );

    final enabledPrefs = buildAndroidAudioOffloadPreferences(enabled: true);
    expect(enabledPrefs.audioOffloadMode, AndroidAudioOffloadMode.enabled);
    expect(enabledPrefs.isGaplessSupportRequired, isTrue);

    final disabledPrefs = buildAndroidAudioOffloadPreferences(enabled: false);
    expect(disabledPrefs.audioOffloadMode, AndroidAudioOffloadMode.disabled);
  });

  test('2B: AppSettings persists experimentalAudioOffload and supports backup/legacy restore', () async {
    SharedPreferences.setMockInitialValues({});
    final c1 = ProviderContainer();
    final ctrl1 = c1.read(appSettingsProvider.notifier);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(c1.read(appSettingsProvider).experimentalAudioOffload, isFalse);

    await ctrl1.setExperimentalAudioOffload(true);
    expect(c1.read(appSettingsProvider).experimentalAudioOffload, isTrue);
    expect(
      BackupValidator.allowedSettingsKeys,
      contains('experimentalAudioOffload'),
    );
    expect(
      c1.read(appSettingsProvider).toJson()['experimentalAudioOffload'],
      isTrue,
    );
    c1.dispose();

    final c2 = ProviderContainer();
    addTearDown(c2.dispose);
    c2.read(appSettingsProvider);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(c2.read(appSettingsProvider).experimentalAudioOffload, isTrue);

    await c2.read(appSettingsProvider.notifier).applyJson({
      'experimentalAudioOffload': false,
    });
    expect(c2.read(appSettingsProvider).experimentalAudioOffload, isFalse);

    await c2.read(appSettingsProvider.notifier).setExperimentalAudioOffload(true);
    await c2.read(appSettingsProvider.notifier).resetToDefaults();
    expect(c2.read(appSettingsProvider).experimentalAudioOffload, isFalse);
  });

  testWidgets('2B: AudioSettingsScreen shows offload toggle on Android and hides it on Windows', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            playbackControllerProvider.overrideWith(
              _StubPlaybackController.new,
            ),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: const AudioSettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('settings_experimental_audio_offload_switch')),
        findsOneWidget,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }

    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            playbackControllerProvider.overrideWith(
              _StubPlaybackController.new,
            ),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: const AudioSettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('settings_experimental_audio_offload_switch')),
        findsNothing,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
