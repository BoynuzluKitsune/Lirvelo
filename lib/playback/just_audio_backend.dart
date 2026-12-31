import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lirvelo/playback/lirvelo_audio_handler.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/playback/replay_gain_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:shared_preferences/shared_preferences.dart';

/// Isolated ExoPlayer `AndroidLoadControl` constants for local flash/SD playback.
/// Reduces Native Heap vs. just_audio's 50s default while keeping high-bitrate
/// FLAC/WAV playback free of underruns.
abstract final class LirveloAndroidAudioConfig {
  static const Duration minBufferDuration = Duration(seconds: 15);
  static const Duration maxBufferDuration = Duration(seconds: 30);
  static const Duration bufferForPlaybackDuration = Duration(
    milliseconds: 1000,
  );
  static const Duration bufferForPlaybackAfterRebufferDuration = Duration(
    milliseconds: 2000,
  );
  static const int targetBufferBytes = 8 * 1024 * 1024; // 8 MiB
  static const bool prioritizeTimeOverSizeThresholds = false;
  static const Duration backBufferDuration = Duration.zero;

  static AudioLoadConfiguration buildLocalLoadConfiguration() =>
      const AudioLoadConfiguration(
        androidLoadControl: AndroidLoadControl(
          minBufferDuration: minBufferDuration,
          maxBufferDuration: maxBufferDuration,
          bufferForPlaybackDuration: bufferForPlaybackDuration,
          bufferForPlaybackAfterRebufferDuration:
              bufferForPlaybackAfterRebufferDuration,
          targetBufferBytes: targetBufferBytes,
          prioritizeTimeOverSizeThresholds: prioritizeTimeOverSizeThresholds,
          backBufferDuration: backBufferDuration,
        ),
      );
}

/// Pure eligibility gate for ExoPlayer `AndroidAudioOffloadPreferences`.
/// Offload is active only when explicitly opted-in on Android and no DSP,
/// ReplayGain, or custom playback speed requires PCM processing.
bool shouldEnableAudioOffload({
  required bool experimentalAudioOffload,
  required bool equalizerEnabled,
  required ReplayGainMode replayGainMode,
  required double replayGainPreAmpDb,
  required double playbackSpeed,
  bool isAndroid = true,
  bool disableBuiltInDsp = false,
}) {
  if (!isAndroid || !experimentalAudioOffload || disableBuiltInDsp) {
    return false;
  }
  if (equalizerEnabled) return false;
  if (replayGainMode != ReplayGainMode.off) return false;
  if (replayGainPreAmpDb.abs() > 0.001) return false;
  if (playbackSpeed != 1.0) return false;
  return true;
}

AndroidAudioOffloadPreferences buildAndroidAudioOffloadPreferences({
  required bool enabled,
}) => enabled
    ? const AndroidAudioOffloadPreferences(
        audioOffloadMode: AndroidAudioOffloadMode.enabled,
        isGaplessSupportRequired: true,
        isSpeedChangeSupportRequired: false,
      )
    : const AndroidAudioOffloadPreferences(
        audioOffloadMode: AndroidAudioOffloadMode.disabled,
      );

class JustAudioBackend implements PlaybackBackend {
  JustAudioBackend._(this._handler);

  final LirveloAudioHandler _handler;

  static Future<bool> _readInitialOffloadActive() async {
    if (!Platform.isAndroid) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final rgIdx = (prefs.getInt('rg_mode') ?? ReplayGainMode.track.index)
          .clamp(0, ReplayGainMode.values.length - 1);
      return shouldEnableAudioOffload(
        experimentalAudioOffload:
            prefs.getBool('settings_experimental_audio_offload') ?? false,
        equalizerEnabled: prefs.getBool('eq_enabled') ?? false,
        replayGainMode: ReplayGainMode.values[rgIdx],
        replayGainPreAmpDb: prefs.getDouble('rg_preamp') ?? 0.0,
        playbackSpeed: prefs.getDouble('settings_playback_speed') ?? 1.0,
        isAndroid: true,
        disableBuiltInDsp: prefs.getBool('disable_built_in_dsp') ?? false,
      );
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _readInitialDspBypassed() async {
    if (!Platform.isAndroid) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool('disable_built_in_dsp') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<JustAudioBackend> init({
    required String dbPath,
    required int Function() readSkipSeconds,
  }) async {
    final loadConfig = Platform.isAndroid
        ? LirveloAndroidAudioConfig.buildLocalLoadConfiguration()
        : null;
    final initialOffload = await _readInitialOffloadActive();
    final initialDspBypassed = await _readInitialDspBypassed();
    final handler = Platform.isWindows
        ? (LirveloAudioHandler(readSkipSeconds: readSkipSeconds)..setDbPath(dbPath))
        : await AudioService.init(
            builder: () => LirveloAudioHandler(
              readSkipSeconds: readSkipSeconds,
              audioLoadConfiguration: loadConfig,
              androidAudioOffloadActive: initialOffload,
              androidDspBypassed: initialDspBypassed,
            )..setDbPath(dbPath),
            config: const AudioServiceConfig(
              androidNotificationChannelId: 'com.lirvelo.app.playback',
              androidNotificationChannelName: 'Lirvelo Playback Controls',
              androidNotificationIcon: 'drawable/ic_stat_lirvelo',
              androidNotificationOngoing: false,
              androidStopForegroundOnPause: false,
              artDownscaleWidth: 256,
              artDownscaleHeight: 256,
            ),
          );
    return JustAudioBackend._(handler);
  }

  @override
  Stream<PlaybackStateData> get playbackStateStream => _handler.stateStream;

  @override
  PlaybackStateData get currentState => _handler.currentState;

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
    await _handler.setQueue(
      tracks,
      initialIndex: initialIndex,
      initialPosition: initialPosition,
      playImmediately: playImmediately,
      shuffle: shuffle,
      pickRandomStart: pickRandomStart,
      preserveOrderWhenShuffled: preserveOrderWhenShuffled,
    );
  }

  @override
  Future<void> play() => _handler.play();

  @override
  Future<void> pause() => _handler.pause();

  @override
  Future<void> seek(Duration position) => _handler.seek(position);

  @override
  Future<void> next() => _handler.next();

  @override
  Future<void> previous() => _handler.previous();

  @override
  Future<void> jumpToIndex(int index) => _handler.jumpToIndex(index);

  @override
  Future<void> playNext(rust.Track track) => _handler.playNextTrack(track);

  @override
  Future<void> addToQueue(rust.Track track) => _handler.addToQueueTrack(track);

  @override
  Future<void> addAllToQueue(List<rust.Track> tracks) =>
      _handler.addAllToQueue(tracks);

  @override
  Future<void> reorderQueue(int oldIndex, int newIndex) =>
      _handler.reorderQueue(oldIndex, newIndex);

  @override
  Future<void> removeFromQueue(int index) => _handler.removeFromQueue(index);

  @override
  Future<void> clearQueueKeepingCurrent() =>
      _handler.clearQueueKeepingCurrent();

  @override
  Future<void> setShuffleMode(bool enabled) =>
      _handler.setQueueShuffleMode(enabled);

  @override
  Future<void> setRepeatMode(RepeatMode mode) =>
      _handler.setQueueRepeatMode(mode);

  @override
  Future<void> setVolume(double volume) => _handler.setVolume(volume);

  Future<void> setSleepFadeGain(double gain) => _handler.setSleepFadeGain(gain);

  set onSleepTrackEnd(Future<void> Function()? callback) {
    _handler.onSleepTrackEnd = callback;
  }

  @override
  Future<void> setMuted(bool muted) => _handler.setMuted(muted);

  @override
  Future<void> setReplayGainMultiplier(double multiplier) =>
      _handler.setReplayGainMultiplier(multiplier);

  @override
  Future<void> setPlaybackSpeed(double speed) =>
      _handler.setPlaybackSpeed(speed);

  @override
  void setAudioBehavior({
    bool? pauseOnNoisy,
    bool? duckOnInterruption,
    bool? autoContinue,
  }) => _handler.setAudioBehavior(
    pauseOnNoisy: pauseOnNoisy,
    duckOnInterruption: duckOnInterruption,
    autoContinue: autoContinue,
  );

  @override
  void setWidgetProgressPolicy({
    required bool active,
    bool refreshNow = false,
  }) => _handler.setWidgetProgressPolicy(
    active: active,
    refreshNow: refreshNow,
  );

  @override
  void setAutoContinueTrackFetcher(
    Future<List<rust.Track>> Function(Set<int> excludeIds)? fetcher,
  ) => _handler.setAutoContinueTrackFetcher(fetcher);

  @override
  Future<EqualizerDeviceInfo?> getEqualizerInfo() =>
      _handler.getEqualizerInfo();

  @override
  Future<void> applyEqualizer({
    required bool enabled,
    required List<double> bandGainsDb,
  }) => _handler.applyEqualizer(enabled: enabled, bandGainsDb: bandGainsDb);

  @override
  Future<void> setDspBypassed(bool bypassed) =>
      _handler.setDspBypassed(bypassed);

  @override
  Future<void> setAndroidAudioOffloadActive(bool enabled) =>
      _handler.setAndroidAudioOffloadActive(enabled);

  @override
  void clearError() => _handler.clearError();

  @override
  Future<void> dispose() => _handler.dispose();
}
