part of 'lirvelo_audio_handler.dart';

extension _HandlerLifecycle on LirveloAudioHandler {
  Future<void> _init() async {
    if (initAudioSessionOverride != null) {
      try {
        await initAudioSessionOverride!();
      } catch (e, st) {
        appLog('LirveloAudioHandler', 'initAudioSessionOverride failed: $e\n$st');
      }
    } else {
      await _initAudioSession();
    }
    if (_isDisposed) return;

    try {
      await _player.setShuffleModeEnabled(false);
    } catch (_) {}
    if (_isDisposed) return;

    _attachPlayerSubscriptions();
  }

  void _attachPlayerSubscriptions() {
    _playerStateSubscription = _player.playerStateStream.listen(
      (playerState) {
        if (_isDisposed) return;
        try {
          final loading =
              playerState.processingState == ProcessingState.loading ||
              playerState.processingState == ProcessingState.buffering;

          if (playerState.processingState == ProcessingState.ready &&
              playerState.playing) {
            _consecutiveErrorCount = 0;
            _failedTrackIds.clear();
          }

          if (playerState.processingState == ProcessingState.completed) {
            if (_isSyncingQueue ||
                _player.processingState != ProcessingState.completed ||
                _player.currentIndex != _queueManager.currentIndex) {
              return;
            }
            unawaited(_handlePlaybackCompleted());
            return;
          }

          final wasPlaying = _currentState.isPlaying;
          final nowPlaying = _isEffectivelyPlaying;
          if (wasPlaying && !nowPlaying && !_isSyncingQueue) {
            _scheduleIdlePauseTimer();
          } else if (nowPlaying) {
            _cancelIdlePauseTimer();
          }
          _updateState(
            isLoading: loading,
            forceWidgetSync: wasPlaying && !nowPlaying,
          );
          _updateAudioServicePlaybackState();
        } catch (e, st) {
          appLog('LirveloAudioHandler', 'playerState listener error: $e\n$st');
        }
      },
      onError: (Object error, StackTrace st) {
        appLog('LirveloAudioHandler', 'playerStateStream error: $error\n$st');
      },
    );

    _discontinuitySubscription = _player.positionDiscontinuityStream.listen((
      event,
    ) {
      _lastPlayStatsPosition = null;
      if (event.reason == PositionDiscontinuityReason.autoAdvance &&
          !_isSyncingQueue &&
          !_isDisposed) {
        final finish = onSleepTrackEnd;
        if (finish != null) {
          onSleepTrackEnd = null;
          unawaited(finish());
        }
      }
    });

    _positionSubscription = _player.positionStream.listen((position) {
      if (_isDisposed) return;
      try {
        _updateState(position: position, isPositionTick: true);
        if (_isSyncingQueue) {
          _lastPlayStatsPosition = null;
        } else {
          _checkPlayStats(position);
        }
        _pushWidgetProgressIfNeeded(
          position,
          _player.duration ?? _currentState.duration,
        );
      } catch (e) {
        appLog('LirveloAudioHandler', 'position listener error: $e');
      }
    }, onError: (Object _) {});

    _bufferedSubscription = _player.bufferedPositionStream.listen((buffered) {
      if (_isDisposed) return;
      try {
        _updateState(bufferedPosition: buffered, isPositionTick: true);
      } catch (e) {
        appLog('LirveloAudioHandler', 'buffered listener error: $e');
      }
    }, onError: (Object _) {});

    _durationSubscription = _player.durationStream.listen((duration) {
      if (_isDisposed ||
          _isSyncingQueue ||
          duration == null ||
          duration != _player.duration ||
          duration <= Duration.zero) {
        return;
      }
      try {
        final currentItem = mediaItem.value;
        final currentTrack = _queueManager.currentTrack;
        if (currentItem != null &&
            currentTrack != null &&
            currentItem.id == currentTrack.id.toString() &&
            currentItem.duration != duration) {
          if (kDebugMode) PlaybackDebug.mediaItems++;
          mediaItem.add(currentItem.copyWith(duration: duration));
        }
        _updateState(duration: duration, isPositionTick: true);
        _updateAudioServicePlaybackState();
      } catch (e) {
        appLog('LirveloAudioHandler', 'duration listener error: $e');
      }
    }, onError: (Object _) {});

    _speedSubscription = _player.speedStream.listen((_) {
      if (_isDisposed) return;
      _updateAudioServicePlaybackState();
    }, onError: (Object _) {});

    _currentIndexSubscription = _player.currentIndexStream.listen(
      handleBackendIndexChanged,
      onError: (Object _) {},
    );

    _sequenceStateSubscription = _player.sequenceStateStream.listen(
      (seq) => handleBackendIndexChanged(seq.currentIndex),
      onError: (Object _) {},
    );

    _playbackEventSubscription = _player.playbackEventStream.listen(
      (_) {
        if (_isDisposed) return;
        _updateAudioServicePlaybackState();
      },
      onError: (Object error, StackTrace st) {
        appLog('LirveloAudioHandler', 'Playback stream error: $error\n$st');
        unawaited(_handlePlayerError(error));
      },
    );

    _errorSubscription = _player.errorStream.listen((error) {
      if (_isDisposed) return;
      _lastObservedPlayerError = error;
      appLog(
        'LirveloAudioHandler',
        'Player errorStream: ${error.code} ${error.message}',
      );
      unawaited(_handlePlayerError(error));
    }, onError: (Object _) {});

    if (Platform.isAndroid) {
      _androidAudioSessionIdSubscription = _player.androidAudioSessionIdStream
          .listen((sessionId) {
            if (_isDisposed) return;
            if (kDebugMode) {
              PlaybackDebug.effectsChanged(
                sessionId == null || !_androidEffectsAttached ? 0 : 2,
              );
            }
            if (sessionId == null) return;
            unawaited(_reapplyDspState());
          }, onError: (Object _) {});
    }
  }

  Future<void> _detachPlayerSubscriptions() async {
    await _androidAudioSessionIdSubscription?.cancel();
    _androidAudioSessionIdSubscription = null;
    if (kDebugMode) PlaybackDebug.effectsChanged(0);
    await _playerStateSubscription?.cancel();
    _playerStateSubscription = null;
    await _positionSubscription?.cancel();
    _positionSubscription = null;
    await _discontinuitySubscription?.cancel();
    _discontinuitySubscription = null;
    await _bufferedSubscription?.cancel();
    _bufferedSubscription = null;
    await _durationSubscription?.cancel();
    _durationSubscription = null;
    await _speedSubscription?.cancel();
    _speedSubscription = null;
    await _currentIndexSubscription?.cancel();
    _currentIndexSubscription = null;
    await _sequenceStateSubscription?.cancel();
    _sequenceStateSubscription = null;
    await _playbackEventSubscription?.cancel();
    _playbackEventSubscription = null;
    await _errorSubscription?.cancel();
    _errorSubscription = null;
  }

  Future<bool> _activateAudioSession() async {
    if (_idleRelease != null) {
      final revision = _playIntentRevision;
      await _idleRelease;
      if (!_wantsPlayback || revision != _playIntentRevision) return false;
    }
    if (_isDisposed) return false;
    if (activateAudioSession != null) {
      try {
        final granted = await activateAudioSession!();
        return !_isDisposed && granted;
      } catch (e) {
        appLog('LirveloAudioHandler', 'AudioSession override warning: $e');
        return false;
      }
    }
    try {
      final bool granted;
      if (sessionSetActiveForTest != null) {
        granted = await sessionSetActiveForTest!();
      } else {
        final session = await AudioSession.instance;
        if (_isDisposed) return false;
        granted = await session.setActive(true);
      }
      return !_isDisposed && granted;
    } on MissingPluginException {
      return !_isAndroidAudioFocusPlatform && !_isDisposed;
    } on UnimplementedError {
      return !_isAndroidAudioFocusPlatform && !_isDisposed;
    } catch (e) {
      appLog('LirveloAudioHandler', 'AudioSession activate failed: $e');
      return false;
    }
  }

  Future<void> _deactivateAudioSession() async {
    try {
      final session = await AudioSession.instance;
      await session.setActive(false);
    } on MissingPluginException {
      // Ignore in headless tests without platform plugin.
    } catch (e) {
      appLog('LirveloAudioHandler', 'AudioSession deactivate warning: $e');
    }
  }

  Future<void> _initAudioSession() async {
    try {
      final session = await AudioSession.instance;
      if (_isDisposed) return;
      await session.configure(const AudioSessionConfiguration.music());
      if (_isDisposed) return;

      _interruptionSubscription = session.interruptionEventStream.listen((
        event,
      ) {
        if (_isDisposed) return;
        try {
          final action = event.begin
              ? _interruption.onInterruptionBegin(
                  event.type,
                  isPlaying: _player.playing || _wantsPlayback,
                )
              : _interruption.onInterruptionEnd(event.type);
          unawaited(_applyInterruptionAction(action, event.type));
        } catch (e, st) {
          appLog('LirveloAudioHandler', 'interruption handler error: $e\n$st');
        }
      });

      _noisySubscription = session.becomingNoisyEventStream.listen((_) {
        if (_isDisposed) return;
        try {
          final action = _interruption.onBecomingNoisy(
            isPlaying: _player.playing || _wantsPlayback,
          );
          if (_interruption.pauseOnNoisy) {
            _setPlayIntent(false);
          }
          unawaited(_applyInterruptionAction(action));
        } catch (e, st) {
          appLog('LirveloAudioHandler', 'becomingNoisy handler error: $e\n$st');
        }
      });
    } catch (e, st) {
      appLog('LirveloAudioHandler', 'AudioSession init failed: $e\n$st');
    }
  }

  Future<void> _applyInterruptionAction(
    InterruptionAction action, [
    AudioInterruptionType? type,
  ]) async {
    if (_isDisposed) return;
    switch (action) {
      case InterruptionAction.none:
        if (type == AudioInterruptionType.unknown) {
          _setPlayIntent(false);
        }
        break;
      case InterruptionAction.duck:
      case InterruptionAction.unduck:
        await _applyEffectiveVolume();
        break;
      case InterruptionAction.pauseForInterruption:
        await _pauseForInterruption();
        break;
      case InterruptionAction.pausePermanent:
        await pause();
        break;
      case InterruptionAction.resume:
        await _resumeAfterInterruption();
        break;
    }
  }

  Future<void> _pauseForInterruption() async {
    if (_isDisposed) return;
    _lastPlayStatsPosition = null;
    // Preserve _wantsPlayback during transient focus loss so end-of-call resumes.
    try {
      await _player.pause();
    } catch (e, st) {
      appLog('LirveloAudioHandler', '_pauseForInterruption failed: $e\n$st');
    }
    if (_isDisposed) return;
    _scheduleIdlePauseTimer();
    _updateAudioServicePlaybackState(overridePlaying: false);
    _updateState(isPlayingOverride: false, forceWidgetSync: true);
    _pushWidgetProgressIfNeeded(
      _player.position,
      _player.duration ?? _currentState.duration,
      immediate: true,
    );
  }

  Future<void> _resumeAfterInterruption() async {
    if (_isDisposed || !_wantsPlayback) return;
    _cancelIdlePauseTimer();
    final intentRev = _playIntentRevision;
    try {
      final granted = await _activateAudioSession();
      if (_isDisposed ||
          !granted ||
          !_wantsPlayback ||
          intentRev != _playIntentRevision) {
        return;
      }
      await _applyEffectiveVolume();
      if (_isDisposed ||
          !_wantsPlayback ||
          intentRev != _playIntentRevision) {
        return;
      }
      _firePlay(expectedRevision: intentRev);
      _updateAudioServicePlaybackState();
      _updateState();
    } catch (e, st) {
      appLog('LirveloAudioHandler', '_resumeAfterInterruption failed: $e\n$st');
    }
  }

  void _scheduleIdlePauseTimer() {
    _idlePauseTimer?.cancel();
    if (_isDisposed || _wantsPlayback) return;
    _idlePauseTimer = Timer(idlePauseReleaseDuration, _onIdlePauseTimeout);
  }

  void _cancelIdlePauseTimer() {
    _idlePauseTimer?.cancel();
    _idlePauseTimer = null;
  }

  void _onIdlePauseTimeout() {
    _idlePauseTimer = null;
    if (_isDisposed ||
        _player.playing ||
        _wantsPlayback ||
        _idleRelease != null ||
        _queueManager.length == 0) {
      return;
    }
    if (_isSyncingQueue) {
      _scheduleIdlePauseTimer();
      return;
    }
    _idleRelease = _releasePausedPlayer().whenComplete(() => _idleRelease = null);
  }

  Future<void> _releasePausedPlayer() async {
    final generation = _queueGeneration;
    final index = _queueManager.currentIndex;
    final position = _player.position;
    final speed = _player.speed;
    bool resumePending() =>
        !_isDisposed && _wantsPlayback && generation == _queueGeneration;
    try {
      // A normal timeout stays unloaded. Only rebuild the retained queue if
      // resume arrived while the native decoder was being released.
      await _player.stop();
      if (!resumePending()) return;
      await _player.setAudioSources(
        _queueManager.effectiveQueue.map(_trackToAudioSource).toList(),
        initialIndex: index,
        initialPosition: position,
      );
      if (!resumePending()) return;
      await _player.setSpeed(speed);
      await _applyLoopMode();
      if (!resumePending()) return;
      if (_useDesktopFilters) {
        _lastDesktopFilterGraph = null;
        await _applyDesktopFilters(immediate: true);
      }
      await _reapplyDspState();
    } catch (error, stack) {
      appLog('LirveloAudioHandler', 'Idle release or restore failed', error, stack);
      if (resumePending()) {
        _setPlayIntent(false);
        _reportError(_formatPlayerError(error));
      }
    }
  }
}
