part of 'lirvelo_audio_handler.dart';

extension _HandlerShuffle on LirveloAudioHandler {
  Future<void> _drainShuffleRequests() async {
    while (!_isDisposed) {
      final generation = _shuffleGeneration;
      if (_desiredShuffle == _queueManager.isShuffleEnabled &&
          _queueSyncComplete == null) {
        return;
      }
      final remaining = LirveloAudioHandler._shuffleDebounce - _timeSinceShuffleTap.elapsed;
      if (remaining > Duration.zero) await Future<void>.delayed(remaining);
      while (_queueSyncComplete != null && !_isDisposed) {
        await _queueSyncComplete!.future;
      }
      if (_isDisposed) return;
      if (generation != _shuffleGeneration) continue;
      if (_desiredShuffle == _queueManager.isShuffleEnabled) return;

      final wasPlaying = _isEffectivelyPlaying;
      final operation = _applyLiveShuffle(_desiredShuffle!);
      _shuffleInProgress = operation;
      try {
        await operation;
      } finally {
        _shuffleInProgress = null;
      }
      if (wasPlaying &&
          _player.processingState == ProcessingState.completed &&
          !_isDisposed) {
        unawaited(_handlePlaybackCompleted());
      }
      if (generation == _shuffleGeneration) return;
    }
  }

  Future<void> _applyLiveShuffle(bool enabled) async {
    _beginQueueSync();
    try {
      await _queueManager.shuffleInPlace(enabled, (activeIndex, order) async {
        final sources = List.of(_player.audioSources);
        if (sources.length != order.length ||
            (sources.isNotEmpty && _player.currentIndex != activeIndex)) {
          throw StateError('Shuffle queue and player are out of sync');
        }
        final before = _shuffleReplacement(sources, order, 0, activeIndex);
        final after = _shuffleReplacement(
          sources,
          order,
          activeIndex + 1,
          sources.length,
        );
        // Detach both changed slices before reusing sources across them.
        var length = sources.length;
        if (after.isNotEmpty) {
          length -= after.length;
          await _applyShuffleBatch(
            () =>
                _player.removeAudioSourceRange(activeIndex + 1, sources.length),
            length,
          );
        }
        if (before.isNotEmpty) {
          length -= before.length;
          await _applyShuffleBatch(
            () => _player.removeAudioSourceRange(0, activeIndex),
            length,
          );
          length += before.length;
          await _applyShuffleBatch(
            () => _player.insertAudioSources(0, before),
            length,
          );
        }
        if (after.isNotEmpty) {
          await _applyShuffleBatch(
            () => _player.insertAudioSources(activeIndex + 1, after),
            sources.length,
          );
        }
      });
    } catch (error, stack) {
      appLog(
        'LirveloAudioHandler',
        'Could not reorder shuffle queue',
        error,
        stack,
      );
      await _resyncPlayerPreservingPlayback(waitForShuffle: false);
    } finally {
      resetTransitionIdentity();
      if (_playStatsTrackId != null &&
          _playStatsTrackId == _queueManager.currentTrack?.id.toInt()) {
        _playStatsQueueGen = _queueGeneration;
        _playStatsIndex = _queueManager.currentIndex;
      }
      _endQueueSync();
    }
    if (_isDisposed) return;
    _lastEmittedIndex = _queueManager.currentIndex;
    _syncAudioServiceQueue();
    _updateAudioServicePlaybackState();
    _updateState(forceWidgetSync: true);
  }

  List<AudioSource> _shuffleReplacement(
    List<AudioSource> sources,
    List<int> order,
    int start,
    int end,
  ) {
    final replacement = <AudioSource>[];
    var changed = false;
    for (var index = start; index < end; index++) {
      final sourceIndex = order[index];
      changed |= sourceIndex != index;
      replacement.add(sources[sourceIndex]);
    }
    return changed ? replacement : const [];
  }

  Future<void> _applyShuffleBatch(
    Future<void> Function() mutate,
    int expectedLength,
  ) async {
    try {
      await mutate();
    } catch (error, stack) {
      // just_audio can update its Dart playlist before acknowledgement.
      if (_player.audioSources.length != expectedLength) rethrow;
      appLog(
        'LirveloAudioHandler',
        'Shuffle batch acknowledgement failed',
        error,
        stack,
      );
    }
  }
}
