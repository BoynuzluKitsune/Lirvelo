import 'package:lirvelo/playback/just_audio_backend.dart';
import 'package:lirvelo/playback/playback_backend.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:lirvelo/playback/playback_controller.dart';

double sleepFadeGain(double progress) =>
    math.pow(10, -60 * progress.clamp(0.0, 1.0) / 20).toDouble();

class SleepTimerState {
  const SleepTimerState({this.remainingSeconds, this.isEndOfTrack = false});

  final int? remainingSeconds;
  final bool isEndOfTrack;

  bool get isActive => remainingSeconds != null || isEndOfTrack;
}

final sleepTimerClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

final sleepTimerControllerProvider =
    NotifierProvider<SleepTimerController, SleepTimerState>(
      SleepTimerController.new,
    );

class SleepTimerController extends Notifier<SleepTimerState> {
  static const _fadeWindowMs = 2500;
  Timer? _timer;
  DateTime? _endsAt;
  bool _expiring = false;
  bool _inFadeWindow = false;
  int? _sleepTrackId;
  JustAudioBackend? _audio;

  @visibleForTesting
  DateTime? get endsAt => _endsAt;

  @visibleForTesting
  Duration? lastScheduledDelay;

  @visibleForTesting
  int tickCountForTest = 0;

  @visibleForTesting
  void onTick() => _handleTick();

  DateTime _now() => ref.read(sleepTimerClockProvider)();

  @override
  SleepTimerState build() {
    ref.listen(appForegroundProvider, (previous, foreground) {
      if (_endsAt != null) {
        _handleTick();
      }
    });
    ref.listen(playbackControllerProvider, (_, _) {
      if (state.isEndOfTrack) {
        _handleTick();
      }
    });
    ref.onDispose(() {
      _timer?.cancel();
      _timer = null;
      lastScheduledDelay = null;
      _audio?.onSleepTrackEnd = null;
      unawaited(_audio?.setSleepFadeGain(1));
    });
    return const SleepTimerState();
  }

  void _resetFadeGainIfNeeded() {
    if (_inFadeWindow) {
      _inFadeWindow = false;
      unawaited(_audio?.setSleepFadeGain(1));
    }
  }

  void _scheduleNextTick(Duration delay) {
    _timer?.cancel();
    lastScheduledDelay = delay;
    _timer = Timer(delay, _handleTick);
  }

  void _scheduleCountdownTick(int remainingMs) {
    if (remainingMs <= _fadeWindowMs) {
      _inFadeWindow = true;
      _fade(remainingMs);
      final fadeDelayMs = math.min(250, remainingMs).clamp(16, 250);
      _scheduleNextTick(Duration(milliseconds: fadeDelayMs));
      return;
    }

    _resetFadeGainIfNeeded();
    final msUntilFade = remainingMs - _fadeWindowMs;
    final isForeground = ref.read(appForegroundProvider);
    if (!isForeground) {
      _scheduleNextTick(Duration(milliseconds: msUntilFade));
      return;
    }

    final msToNextSecond = remainingMs % 1000;
    final coarseMs = msToNextSecond == 0 ? 1000 : msToNextSecond;
    final delayMs = math.min(coarseMs, msUntilFade).clamp(50, 1000);
    _scheduleNextTick(Duration(milliseconds: delayMs));
  }

  void _handleTick() {
    tickCountForTest++;
    final deadline = _endsAt;
    if (deadline != null) {
      final remainingMs = deadline.difference(_now()).inMilliseconds;
      if (remainingMs <= 0) {
        unawaited(_expire());
      } else {
        final seconds = (remainingMs / 1000).ceil();
        if (seconds != state.remainingSeconds) {
          state = SleepTimerState(remainingSeconds: seconds);
        }
        _scheduleCountdownTick(remainingMs);
      }
    } else if (state.isEndOfTrack) {
      _timer?.cancel();
      _timer = null;
      lastScheduledDelay = null;
      final playback = ref.read(playbackControllerProvider).value;
      if (playback?.currentTrack?.id.toInt() != _sleepTrackId) {
        cancelTimer();
      } else if (playback != null && playback.duration > Duration.zero) {
        final remainingMs = (playback.duration - playback.position).inMilliseconds;
        if (remainingMs <= _fadeWindowMs) {
          _inFadeWindow = true;
          _fade(remainingMs);
        } else {
          _resetFadeGainIfNeeded();
        }
      }
    }
  }

  void _fade(int remainingMs) {
    unawaited(
      _audio?.setSleepFadeGain(sleepFadeGain(1 - remainingMs / _fadeWindowMs)),
    );
  }

  void _attachAudioBackend() {
    _audio?.onSleepTrackEnd = null;
    _inFadeWindow = false;
    unawaited(_audio?.setSleepFadeGain(1));
    final backend = ref.read(activePlaybackBackendProvider);
    _audio = backend is JustAudioBackend ? backend : null;
    _timer?.cancel();
    _timer = null;
    lastScheduledDelay = null;
  }

  void startTimer(int minutes) {
    if (minutes <= 0) {
      cancelTimer();
      return;
    }
    final duration = Duration(minutes: minutes.clamp(1, 240));
    _attachAudioBackend();
    _endsAt = _now().add(duration);
    state = SleepTimerState(remainingSeconds: duration.inSeconds);
    _scheduleCountdownTick(duration.inMilliseconds);
  }

  void addMinutes(int minutes) {
    if (minutes <= 0) return;
    final deadline = _endsAt;
    if (deadline == null) {
      startTimer(minutes);
    } else {
      _endsAt = deadline.add(Duration(minutes: minutes));
      _handleTick();
    }
  }

  void setEndOfTrack() {
    _attachAudioBackend();
    _endsAt = null;
    _sleepTrackId = ref
        .read(playbackControllerProvider)
        .value
        ?.currentTrack
        ?.id
        .toInt();
    _audio?.onSleepTrackEnd = _expire;
    state = const SleepTimerState(isEndOfTrack: true);
    _handleTick();
  }

  void cancelTimer() {
    _timer?.cancel();
    _timer = null;
    lastScheduledDelay = null;
    _endsAt = null;
    _inFadeWindow = false;
    _audio?.onSleepTrackEnd = null;
    unawaited(_audio?.setSleepFadeGain(1));
    state = const SleepTimerState();
  }

  Future<void> _expire() async {
    if (_expiring || !state.isActive) return;
    _expiring = true;
    _timer?.cancel();
    _timer = null;
    lastScheduledDelay = null;
    _endsAt = null;
    _inFadeWindow = false;
    _audio?.onSleepTrackEnd = null;
    state = const SleepTimerState();
    try {
      await ref.read(playbackControllerProvider.notifier).pause();
    } finally {
      if (ref.mounted && !state.isActive) await _audio?.setSleepFadeGain(1);
      _expiring = false;
    }
  }
}
