import 'package:audio_session/audio_session.dart';

enum InterruptionAction {
  none,
  duck,
  unduck,
  pauseForInterruption,
  pausePermanent,
  resume,
}

/// Pure state machine unifying Android audio focus interruptions and becoming-noisy
/// events in one place so transient chimes never cause double-pauses or lost resumes.
class AudioInterruptionCoordinator {
  AudioInterruptionCoordinator({
    this.pauseOnNoisy = true,
    this.duckOnInterruption = true,
  });

  bool _isDucked = false;
  bool _shouldResumeOnEnd = false;
  bool pauseOnNoisy;
  bool duckOnInterruption;

  bool get isDucked => _isDucked;
  bool get shouldResumeOnEnd => _shouldResumeOnEnd;

  void configure({bool? pauseOnNoisy, bool? duckOnInterruption}) {
    if (pauseOnNoisy != null) this.pauseOnNoisy = pauseOnNoisy;
    if (duckOnInterruption != null) {
      this.duckOnInterruption = duckOnInterruption;
    }
  }

  InterruptionAction onInterruptionBegin(
    AudioInterruptionType type, {
    required bool isPlaying,
  }) {
    switch (type) {
      case AudioInterruptionType.duck:
        if (duckOnInterruption) {
          _isDucked = true;
          return InterruptionAction.duck;
        }
        if (isPlaying) {
          _shouldResumeOnEnd = true;
          return InterruptionAction.pauseForInterruption;
        }
        return InterruptionAction.none;
      case AudioInterruptionType.pause:
        if (isPlaying) {
          _shouldResumeOnEnd = true;
          return InterruptionAction.pauseForInterruption;
        }
        return InterruptionAction.none;
      case AudioInterruptionType.unknown:
        _isDucked = false;
        _shouldResumeOnEnd = false;
        if (isPlaying) {
          return InterruptionAction.pausePermanent;
        }
        return InterruptionAction.none;
    }
  }

  InterruptionAction onInterruptionEnd(AudioInterruptionType type) {
    switch (type) {
      case AudioInterruptionType.duck:
        final wasDucked = _isDucked;
        _isDucked = false;
        if (_shouldResumeOnEnd) {
          _shouldResumeOnEnd = false;
          return InterruptionAction.resume;
        }
        return wasDucked ? InterruptionAction.unduck : InterruptionAction.none;
      case AudioInterruptionType.pause:
        _isDucked = false;
        if (_shouldResumeOnEnd) {
          _shouldResumeOnEnd = false;
          return InterruptionAction.resume;
        }
        return InterruptionAction.none;
      case AudioInterruptionType.unknown:
        _isDucked = false;
        _shouldResumeOnEnd = false;
        return InterruptionAction.none;
    }
  }

  InterruptionAction onBecomingNoisy({required bool isPlaying}) {
    if (!pauseOnNoisy) return InterruptionAction.none;
    _shouldResumeOnEnd = false;
    _isDucked = false;
    return isPlaying
        ? InterruptionAction.pausePermanent
        : InterruptionAction.none;
  }

  void onManualPlay() {
    _shouldResumeOnEnd = false;
  }

  void onManualPause() {
    _shouldResumeOnEnd = false;
  }

  void onManualStop() {
    _shouldResumeOnEnd = false;
    _isDucked = false;
  }
}
