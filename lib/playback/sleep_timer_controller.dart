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
  int? _sleepTrackId;
  JustAudioBackend? _audio;

  @visibleForTesting
  DateTime? get endsAt => _endsAt;

  @visibleForTesting
  void onTick() => _handleTick();

  DateTime _now() => ref.read(sleepTimerClockProvider)();

  @override
  SleepTimerState build() {
    ref.listen(appForegroundProvider, (previous, foreground) {
      if (foreground) _handleTick();
    });
    ref.onDispose(() {
      _timer?.cancel();
      _audio?.onSleepTrackEnd = null;
      unawaited(_audio?.setSleepFadeGain(1));
    });
    return const SleepTimerState();
  }

  void _handleTick() {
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
        _fade(remainingMs);
      }
    } else if (state.isEndOfTrack) {
      final playback = ref.read(playbackControllerProvider).value;
      if (playback?.currentTrack?.id.toInt() != _sleepTrackId) {
        cancelTimer();
      } else if (playback != null && playback.duration > Duration.zero) {
        _fade((playback.duration - playback.position).inMilliseconds);
      }
    }
  }

  void _fade(int remainingMs) {
    unawaited(
      _audio?.setSleepFadeGain(sleepFadeGain(1 - remainingMs / _fadeWindowMs)),
    );
  }

  void _startClock() {
    _audio?.onSleepTrackEnd = null;
    unawaited(_audio?.setSleepFadeGain(1));
    final backend = ref.read(activePlaybackBackendProvider);
    _audio = backend is JustAudioBackend ? backend : null;
    _timer?.cancel();
    _timer = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _handleTick(),
    );
  }

  void startTimer(int minutes) {
    if (minutes <= 0) {
      cancelTimer();
      return;
    }
    final duration = Duration(minutes: minutes.clamp(1, 240));
    _startClock();
    _endsAt = _now().add(duration);
    state = SleepTimerState(remainingSeconds: duration.inSeconds);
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
    _startClock();
    _endsAt = null;
    _sleepTrackId = ref
        .read(playbackControllerProvider)
        .value
        ?.currentTrack
        ?.id
        .toInt();
    _audio?.onSleepTrackEnd = _expire;
    state = const SleepTimerState(isEndOfTrack: true);
  }

  void cancelTimer() {
    _timer?.cancel();
    _timer = null;
    _endsAt = null;
    _audio?.onSleepTrackEnd = null;
    unawaited(_audio?.setSleepFadeGain(1));
    state = const SleepTimerState();
  }

  Future<void> _expire() async {
    if (_expiring || !state.isActive) return;
    _expiring = true;
    _timer?.cancel();
    _endsAt = null;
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
