part of 'lirvelo_audio_handler.dart';

extension _HandlerAudioOutput on LirveloAudioHandler {
  Future<void> _switchAndroidOffloadUnlocked(bool enabled) =>
      _reconfigureAndroidPlayerUnlocked(
        offloadEnabled: enabled,
        attachAudioEffects: !enabled && !_dspBypassed,
      );

  Future<void> _reconfigureAndroidPlayerUnlocked({
    required bool offloadEnabled,
    required bool attachAudioEffects,
  }) async {
    if (_isDisposed ||
        (_androidOffloadActive == offloadEnabled &&
            _androidEffectsAttached == attachAudioEffects)) {
      return;
    }

    final oldPlayer = _player;
    final wasPlaying = _isEffectivelyPlaying;
    final shouldResume = wasPlaying && _wantsPlayback;
    final intentRev = _playIntentRevision;
    final position = oldPlayer.position;
    final speed = oldPlayer.speed.clamp(0.75, 2.0);
    final effective = _queueManager.effectiveQueue;
    final targetIdx = _queueManager.currentIndex;

    AudioPlayer candidate;
    AndroidEqualizer? candidateEq;
    AndroidLoudnessEnhancer? candidateLoudness;
    if (androidPlayerFactoryForTest != null) {
      candidate = await androidPlayerFactoryForTest!(
        offloadEnabled: offloadEnabled,
        attachAudioEffects: attachAudioEffects,
      );
      candidateEq = null;
      candidateLoudness = null;
    } else if (offloadPlayerFactoryForTest != null) {
      candidate = await offloadPlayerFactoryForTest!(offloadEnabled);
      candidateEq = null;
      candidateLoudness = null;
    } else {
      final bundle = _buildAndroidPlayerBundle(
        offloadEnabled: offloadEnabled,
        attachAudioEffects: attachAudioEffects,
      );
      candidate = bundle.player;
      candidateEq = bundle.equalizer;
      candidateLoudness = bundle.loudnessEnhancer;
    }

    Duration livePosition = position;
    int finalIdx = targetIdx;
    bool shouldPlayNow = shouldResume;
    try {
      await candidate.setShuffleModeEnabled(false);
      if (_isDisposed) {
        await candidate.dispose();
        return;
      }
      if (effective.isNotEmpty) {
        final sources = effective
            .map(_trackToAudioSource)
            .toList(growable: false);
        await candidate.setAudioSources(
          sources,
          preload: true,
          initialIndex: targetIdx,
          initialPosition: position,
        );
        if (_isDisposed) {
          await candidate.dispose();
          return;
        }
        await _applyLoopModeTo(candidate);
      }
      await candidate.setSpeed(speed);
      await _applyEffectiveVolumeTo(candidate, candidateLoudness);
      await _applyEqualizerTo(candidateEq);
      if (_isDisposed) {
        await candidate.dispose();
        return;
      }

      // Re-read live position, track identity, speed, and latest intent after prepare.
      livePosition = oldPlayer.position;
      final liveSpeed = oldPlayer.speed.clamp(0.75, 2.0);
      final liveIdx = oldPlayer.currentIndex;
      if (effective.isNotEmpty &&
          liveIdx != null &&
          liveIdx >= 0 &&
          liveIdx < effective.length) {
        final oldSources = oldPlayer.audioSources;
        final identityMatches =
            oldSources.isEmpty ||
            (liveIdx < oldSources.length &&
                (oldSources[liveIdx] is! IndexedAudioSource ||
                    (oldSources[liveIdx] as IndexedAudioSource).tag
                        is! MediaItem ||
                    ((oldSources[liveIdx] as IndexedAudioSource).tag
                                as MediaItem)
                            .id ==
                        effective[liveIdx].id.toString()));
        if (identityMatches) {
          finalIdx = liveIdx;
        }
      }
      if (liveSpeed != speed) {
        await candidate.setSpeed(liveSpeed);
      }
      if (effective.isNotEmpty) {
        if (finalIdx != targetIdx) {
          await candidate.seek(livePosition, index: finalIdx);
        } else if ((livePosition - position).abs() >
            const Duration(milliseconds: 50)) {
          await candidate.seek(livePosition);
        }
      }
      if (_isDisposed) {
        await candidate.dispose();
        return;
      }
      final intentChanged = _playIntentRevision != intentRev;
      final oldStillPlaying =
          oldPlayer.playing &&
          oldPlayer.processingState != ProcessingState.completed &&
          oldPlayer.processingState != ProcessingState.idle;
      shouldPlayNow = intentChanged
          ? _wantsPlayback
          : (wasPlaying && oldStillPlaying && _wantsPlayback);
    } catch (e, st) {
      appLog('LirveloAudioHandler', 'Offload mode switch failed: $e\n$st');
      try {
        await candidate.dispose();
      } catch (_) {}
      return;
    }

    await _detachPlayerSubscriptions();
    try {
      await oldPlayer.stop();
    } catch (_) {}

    _player = candidate;
    _equalizer = candidateEq;
    _loudnessEnhancer = candidateLoudness;
    _androidOffloadActive = offloadEnabled;
    _androidEffectsAttached = attachAudioEffects;
    _attachPlayerSubscriptions();

    if (effective.isNotEmpty && finalIdx != targetIdx) {
      _queueManager.jumpToIndex(finalIdx);
      _confirmedIndex = finalIdx;
      _confirmedQueueGeneration = _queueGeneration;
      _resetPlayStatsTracking();
      final movedTrack = _queueManager.currentTrack;
      _lastEmittedIndex = finalIdx;
      _lastEmittedTrackId = movedTrack?.id.toInt();
      _emitCurrentMediaItem(movedTrack);
      _syncAudioServiceQueue(force: false);
    }

    final playAfterSwap =
        effective.isNotEmpty &&
        (_playIntentRevision != intentRev
            ? _wantsPlayback
            : (shouldPlayNow && _wantsPlayback));
    if (playAfterSwap) {
      _firePlay(expectedRevision: _playIntentRevision);
    }
    try {
      await oldPlayer.dispose();
    } catch (_) {}

    _updateAudioServicePlaybackState(
      overridePosition: livePosition,
      overridePlaying: playAfterSwap,
    );
    _updateState(
      currentTrack: _queueManager.currentTrack,
      currentIndex: _queueManager.currentIndex,
      position: livePosition,
      isPlayingOverride: playAfterSwap,
      forceWidgetSync: true,
    );
  }

  Future<void> _applyEffectiveVolume() =>
      _applyEffectiveVolumeTo(_player, _loudnessEnhancer);

  Future<void> _applyEffectiveVolumeTo(
    AudioPlayer player,
    AndroidLoudnessEnhancer? enhancer,
  ) async {
    if (_isDisposed) return;
    final duckFactor = _interruption.isDucked ? 0.25 : 1.0;
    final double effective;
    if (_isMuted) {
      effective = 0.0;
    } else if (Platform.isWindows && _dspBypassed) {
      effective = _userVolume * duckFactor;
    } else if (_replayGainMultiplier <= 1.0) {
      effective = (_userVolume * _replayGainMultiplier * duckFactor).clamp(
        0.0,
        1.0,
      );
    } else {
      effective = (_userVolume * duckFactor).clamp(0.0, 1.0);
    }

    try {
      await player.setVolume(effective * _sleepFadeGain);
    } catch (e) {
      appLog('LirveloAudioHandler', 'setVolume failed: $e');
    }

    if (_useDesktopFilters) {
      final boost = !_dspBypassed && !_interruption.isDucked && _replayGainMultiplier > 1
          ? (20 * math.log(_replayGainMultiplier) / math.ln10).clamp(0.0, 12.0)
          : 0.0;
      try {
        await JustAudioMediaKit.activePlayer?.setReplayGainBoost(boost);
      } catch (e, st) {
        appLog('DesktopAudio', 'ReplayGain update failed', e, st);
      }
      await _applyDesktopFilters();
      return;
    }
    if (enhancer == null) return;
    try {
      if (!_isMuted &&
          !_dspBypassed &&
          !_interruption.isDucked &&
          _replayGainMultiplier > 1.0) {
        final gainDb = (20.0 * math.log(_replayGainMultiplier) / math.ln10)
            .clamp(0.0, 12.0);
        await enhancer.setEnabled(true);
        await enhancer.setTargetGain(gainDb);
      } else {
        await enhancer.setEnabled(false);
        await enhancer.setTargetGain(0.0);
      }
    } catch (e) {
      appLog(
        'LirveloAudioHandler',
        'AndroidLoudnessEnhancer update failed: $e',
      );
    }
  }

  Future<void> _applyDesktopFilters({bool immediate = false}) async {
    _desktopFilterDebounce?.cancel();
    _desktopFilterDebounce = null;
    final revision = ++_desktopFilterRevision;
    final graph = desktopFilters(
      gains: _eqEnabled ? _eqBandGainsDb : const [],
      // Keep the EQ graph stable across track changes.
      multiplier: 1,
      bypass: _dspBypassed,
    );
    if (graph == _lastDesktopFilterGraph) return;

    Future<void> apply() async {
      if (_isDisposed ||
          revision != _desktopFilterRevision ||
          graph == _lastDesktopFilterGraph) {
        return;
      }
      try {
        final setter =
            applyDesktopFiltersOverrideForTest ??
            JustAudioMediaKit.setAudioFilters;
        await setter(graph);
        if (!_isDisposed && revision == _desktopFilterRevision) {
          _lastDesktopFilterGraph = graph;
        }
      } catch (e, st) {
        appLog('DesktopAudio', 'Filter update failed', e, st);
      }
    }

    if (immediate) {
      await apply();
    } else {
      _desktopFilterDebounce = Timer(const Duration(milliseconds: 140), () {
        _desktopFilterDebounce = null;
        unawaited(apply());
      });
    }
  }

  Future<void> _applyEqualizerInternal() async {
    await _applyEqualizerTo(_equalizer);
    if (kDebugMode) {
      onEqualizerAppliedForTest?.call(_eqEnabled && !_dspBypassed, _eqBandGainsDb);
    }
  }

  Future<void> _applyEqualizerTo(AndroidEqualizer? eq) async {
    if (_useDesktopFilters && !_isDisposed) return _applyDesktopFilters();
    if (_isDisposed || eq == null) return;
    try {
      if (_dspBypassed || !_eqEnabled) {
        await eq.setEnabled(false);
        return;
      }
      await eq.setEnabled(true);
      if (_eqBandGainsDb.isNotEmpty) {
        final params = await eq.parameters.timeout(const Duration(seconds: 2));
        final count = math.min(params.bands.length, _eqBandGainsDb.length);
        for (var i = 0; i < count; i++) {
          final clamped = _eqBandGainsDb[i].clamp(
            params.minDecibels,
            params.maxDecibels,
          );
          await params.bands[i].setGain(clamped);
        }
      }
    } catch (e) {
      appLog('LirveloAudioHandler', '_applyEqualizerInternal failed: $e');
    }
  }

  Future<void> _reapplyDspState() async {
    if (_isDisposed) return;
    try {
      await _applyEqualizerInternal();
      await _applyEffectiveVolume();
    } catch (e) {
      appLog('LirveloAudioHandler', '_reapplyDspState failed: $e');
    }
  }
}
