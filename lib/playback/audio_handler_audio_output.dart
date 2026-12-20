part of 'lirvelo_audio_handler.dart';

extension _HandlerAudioOutput on LirveloAudioHandler {
  Future<void> _switchAndroidOffloadUnlocked(bool enabled) async {
    if (_isDisposed || _androidOffloadActive == enabled) return;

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
    if (offloadPlayerFactoryForTest != null) {
      candidate = await offloadPlayerFactoryForTest!(enabled);
      candidateEq = null;
      candidateLoudness = null;
    } else {
      final bundle = _buildAndroidPlayerBundle(offloadEnabled: enabled);
      candidate = bundle.player;
      candidateEq = bundle.equalizer;
      candidateLoudness = bundle.loudnessEnhancer;
    }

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
    _androidOffloadActive = enabled;
    _attachPlayerSubscriptions();

    if (effective.isNotEmpty &&
        shouldResume &&
        _wantsPlayback &&
        intentRev == _playIntentRevision) {
      _firePlay(expectedRevision: intentRev);
    }
    try {
      await oldPlayer.dispose();
    } catch (_) {}

    _updateAudioServicePlaybackState(
      overridePosition: position,
      overridePlaying: shouldResume && _wantsPlayback,
    );
    _updateState(
      position: position,
      isPlayingOverride: shouldResume && _wantsPlayback,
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

    if (Platform.isWindows) {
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
    final graph = desktopFilters(
      gains: _eqEnabled ? _eqBandGainsDb : const [],
      multiplier: _interruption.isDucked ? 1 : _replayGainMultiplier,
      bypass: _dspBypassed,
    );
    if (graph == _lastDesktopFilterGraph) return;

    Future<void> apply() async {
      if (_isDisposed || graph == _lastDesktopFilterGraph) return;
      _lastDesktopFilterGraph = graph;
      try {
        await JustAudioMediaKit.setAudioFilters(graph);
      } catch (e, st) {
        appLog('DesktopAudio', 'Filter update failed', e, st);
      }
    }

    _desktopFilterDebounce?.cancel();
    if (immediate) {
      await apply();
    } else {
      _desktopFilterDebounce = Timer(
        const Duration(milliseconds: 140),
        () => unawaited(apply()),
      );
    }
  }

  Future<void> _applyEqualizerInternal() async {
    await _applyEqualizerTo(_equalizer);
    if (kDebugMode) {
      onEqualizerAppliedForTest?.call(_eqEnabled && !_dspBypassed, _eqBandGainsDb);
    }
  }

  Future<void> _applyEqualizerTo(AndroidEqualizer? eq) async {
    if (Platform.isWindows && !_isDisposed) return _applyDesktopFilters();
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
