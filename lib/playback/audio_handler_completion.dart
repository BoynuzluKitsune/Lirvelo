part of 'lirvelo_audio_handler.dart';

extension _HandlerCompletion on LirveloAudioHandler {
  Future<void> _handlePlayerError(Object error) async {
    while (_shuffleInProgress != null) {
      await _shuffleInProgress;
    }
    if (_isDisposed || _isHandlingErrorSkip) return;
    _isHandlingErrorSkip = true;
    try {
      final formatted = _formatPlayerError(error);
      final effective = _queueManager.effectiveQueue;
      int? failingId;
      if (error is PlayerException &&
          error.index != null &&
          error.index! >= 0 &&
          error.index! < effective.length) {
        failingId = effective[error.index!].id.toInt();
      } else {
        failingId = _queueManager.currentTrack?.id.toInt();
      }
      if (failingId != null) {
        _failedTrackIds.add(failingId);
      }

      while (!_isDisposed) {
        final queueNow = _queueManager.effectiveQueue;
        final allFailed =
            queueNow.isEmpty ||
            queueNow.every((t) => _failedTrackIds.contains(t.id.toInt()));
        if (allFailed) break;

        int? nextIdx = _queueManager.getNextIndex(ignoreRepeatOne: true);
        if (nextIdx != null &&
            _failedTrackIds.contains(queueNow[nextIdx].id.toInt())) {
          final len = queueNow.length;
          int? candidate;
          for (var offset = 1; offset < len; offset++) {
            final probe = (_queueManager.currentIndex + offset) % len;
            if (probe == _queueManager.currentIndex) continue;
            if (_queueManager.repeatMode == RepeatMode.off &&
                probe < _queueManager.currentIndex) {
              continue;
            }
            if (!_failedTrackIds.contains(queueNow[probe].id.toInt())) {
              candidate = probe;
              break;
            }
          }
          nextIdx = candidate;
        }

        final canAutoContinue =
            nextIdx == null &&
            _autoContinue &&
            _queueManager.repeatMode == RepeatMode.off;

        if (_consecutiveErrorCount < 5 &&
            queueNow.length > 1 &&
            (nextIdx != null || canAutoContinue)) {
          _consecutiveErrorCount++;
          appLog(
            'LirveloAudioHandler',
            'Skipping unreadable track (attempt $_consecutiveErrorCount/5): $formatted',
          );
          if (nextIdx != null) {
            final ok = await jumpToIndex(nextIdx, userInitiated: false);
            if (ok || _isDisposed) return;
            _failedTrackIds.add(queueNow[nextIdx].id.toInt());
            continue;
          } else if (canAutoContinue) {
            await _handlePlaybackCompleted();
            return;
          }
        }
        break;
      }

      _setPlayIntent(false);
      _reportError(formatted);
      try {
        await _player.pause();
      } catch (_) {}
      _scheduleIdlePauseTimer();
      _updateAudioServicePlaybackState(overridePlaying: false);
      _updateState(isPlayingOverride: false, forceWidgetSync: true);
    } finally {
      _isHandlingErrorSkip = false;
    }
  }

  Future<void> _handlePlaybackCompleted() async {
    if (_isHandlingCompletion || _isDisposed) return;
    _isHandlingCompletion = true;
    final generation = _skipGeneration;
    bool stale() => _isDisposed || generation != _skipGeneration;
    try {
      final finish = onSleepTrackEnd;
      if (finish != null) {
        onSleepTrackEnd = null;
        await finish();
        return;
      }
      final mode = _queueManager.repeatMode;
      if (mode == RepeatMode.one) {
        final intentRev = _playIntentRevision;
        await _safeSeek(Duration.zero);
        if (stale()) return;
        if (_wantsPlayback && intentRev == _playIntentRevision) {
          _firePlay(expectedRevision: intentRev);
        }
        _updateAudioServicePlaybackState(overridePosition: Duration.zero);
        _updateState(position: Duration.zero);
        _pushWidgetProgressIfNeeded(
          Duration.zero,
          _player.duration ?? _currentState.duration,
          immediate: true,
        );
        return;
      }
      if (mode == RepeatMode.all && _queueManager.effectiveQueue.isNotEmpty) {
        await jumpToIndex(0, userInitiated: false);
        if (_isDisposed || _skipGeneration != generation + 1) return;
        if (_wantsPlayback &&
            (_player.processingState == ProcessingState.completed ||
                _player.processingState == ProcessingState.idle ||
                !_player.playing)) {
          await _resyncPlayerPreservingPlayback(forcePlay: true);
        }
        return;
      }

      if (_autoContinue) {
        final nextBatch = await _loadAutoContinueBatch();
        while (_shuffleInProgress != null) {
          await _shuffleInProgress;
        }
        if (stale()) return;
        if (nextBatch.isNotEmpty) {
          await _serializeTransition(() async {
            if (stale()) return;
            final intentRev = _playIntentRevision;
            final firstNewIndex = _queueManager.effectiveQueue.length;
            _queueManager.addAllToQueue(nextBatch);
            resetTransitionIdentity();
            try {
              await _player.addAudioSources(
                nextBatch.map(_trackToAudioSource).toList(growable: false),
              );
              if (stale()) return;
              _syncAudioServiceQueue();
              _resetPlayStatsTracking();
              _queueManager.jumpToIndex(firstNewIndex);
              final nextTrack = _queueManager.currentTrack;
              _emitCurrentMediaItem(nextTrack);
              await _safeSeek(Duration.zero, index: firstNewIndex);
              if (stale()) return;
              await _applyEffectiveVolume();
            } catch (e, st) {
              if (stale()) return;
              appLog(
                'LirveloAudioHandler',
                'autoContinue transition failed: $e\n$st',
              );
              _queueManager.jumpToIndex(firstNewIndex);
              await _resyncPlayerPreservingPlayback(
                forcePlay: _wantsPlayback && intentRev == _playIntentRevision,
              );
              if (stale()) return;
              _syncAudioServiceQueue();
              _updateAudioServicePlaybackState(overridePosition: Duration.zero);
              _updateState(
                currentTrack: _queueManager.currentTrack,
                currentIndex: firstNewIndex,
                position: Duration.zero,
                isLoading: false,
              );
              return;
            }
            if (stale()) return;
            if (_wantsPlayback && intentRev == _playIntentRevision) {
              _firePlay(expectedRevision: intentRev);
            }
            if (_player.processingState == ProcessingState.completed ||
                _player.processingState == ProcessingState.idle) {
              await _resyncPlayerPreservingPlayback(
                forcePlay: _wantsPlayback && intentRev == _playIntentRevision,
              );
            }
            if (stale()) return;
            final nextTrack = _queueManager.currentTrack;
            final resolvedDur =
                (_player.duration != null && _player.duration! > Duration.zero)
                ? _player.duration
                : null;
            _emitCurrentMediaItem(nextTrack, resolvedDuration: resolvedDur);
            _updateState(
              currentTrack: nextTrack,
              currentIndex: firstNewIndex,
              position: Duration.zero,
              duration:
                  resolvedDur ??
                  (nextTrack?.durationMs != null && nextTrack!.durationMs! > 0
                      ? Duration(milliseconds: nextTrack.durationMs!.toInt())
                      : Duration.zero),
              isLoading: false,
              clearError: true,
              forceWidgetSync: true,
            );
            _updateAudioServicePlaybackState(overridePosition: Duration.zero);
          });
          return;
        }
      }

      // Clean stop when RepeatMode.off and autoContinue == false (or no tracks).
      while (_shuffleInProgress != null) {
        await _shuffleInProgress;
      }
      await _serializeTransition(() async {
        if (stale()) return;
        _setPlayIntent(false);
        try {
          await _player.pause();
          if (stale()) return;
          if (_queueManager.effectiveQueue.isNotEmpty) {
            await _safeSeek(
              Duration.zero,
              index: _queueManager.currentIndex,
            );
          }
        } catch (e) {
          appLog('LirveloAudioHandler', 'clean stop pause/seek failed: $e');
        }
        if (stale()) return;
        _scheduleIdlePauseTimer();
        _updateAudioServicePlaybackState(
          overridePosition: Duration.zero,
          overridePlaying: false,
        );
        _updateState(
          position: Duration.zero,
          isLoading: false,
          isPlayingOverride: false,
          forceWidgetSync: true,
        );
        _pushWidgetProgressIfNeeded(
          Duration.zero,
          _player.duration ?? _currentState.duration,
          immediate: true,
        );
      });
    } catch (e, st) {
      appLog('LirveloAudioHandler', '_handlePlaybackCompleted failed: $e\n$st');
    } finally {
      _isHandlingCompletion = false;
    }
  }

  Future<List<rust.Track>> _loadAutoContinueBatch() async {
    try {
      final queueTracks = _queueManager.effectiveQueue;
      final lastTrackId = _queueManager.currentTrack?.id.toInt();
      final excludeIds = <int>{
        for (final t in queueTracks.skip(
          queueTracks.length > 30 ? queueTracks.length - 30 : 0,
        ))
          t.id.toInt(),
      };

      if (_dbPath != null) {
        try {
          final recent = await rust.listRecentlyPlayedTracks(
            dbPath: _dbPath!,
            limit: 25,
          );
          for (final t in recent) {
            excludeIds.add(t.id.toInt());
          }
        } catch (_) {}
      }

      List<rust.Track> candidates = const [];
      if (_autoContinueFetcher != null) {
        candidates = await _autoContinueFetcher!(excludeIds);
      } else if (_dbPath != null) {
        candidates = await rust.searchTracks(dbPath: _dbPath!, query: '');
      }

      final selected = selectAutoContinueTracks(
        libraryTracks: candidates,
        excludeTrackIds: excludeIds,
        lastPlayedTrackId: lastTrackId,
        maxCount: 25,
      );
      if (selected.isEmpty) return const [];

      return await filterExistingAutoContinueTracks(
        selected,
        fileValidator: _validateTrackFile,
      );
    } catch (e, st) {
      appLog('LirveloAudioHandler', '_loadAutoContinueBatch failed: $e\n$st');
      return const [];
    }
  }

  void _checkPlayStats(Duration position) {
    if (_isDisposed ||
        _isSyncingQueue ||
        _requestedIndex != null ||
        _jumpWorkerScheduled) {
      _lastPlayStatsPosition = null;
      return;
    }
    final currentIndex = _queueManager.currentIndex;
    final track = _queueManager.currentTrack;
    if (track == null ||
        track.id < 0 ||
        (_dbPath == null && recordPlayOverrideForTest == null)) {
      _lastPlayStatsPosition = null;
      return;
    }
    if (_confirmedQueueGeneration != _queueGeneration ||
        _confirmedIndex != currentIndex ||
        _player.currentIndex != currentIndex) {
      _lastPlayStatsPosition = null;
      return;
    }
    final sources = _player.audioSources;
    if (sources.isNotEmpty) {
      if (currentIndex < 0 || currentIndex >= sources.length) {
        _lastPlayStatsPosition = null;
        return;
      }
      final source = sources[currentIndex];
      if (source is IndexedAudioSource &&
          source.tag is MediaItem &&
          (source.tag as MediaItem).id != track.id.toString()) {
        _lastPlayStatsPosition = null;
        return;
      }
    }

    final trackId = track.id.toInt();
    if (_playStatsQueueGen != _queueGeneration ||
        _playStatsIndex != currentIndex ||
        _playStatsTrackId != trackId) {
      _playStatsQueueGen = _queueGeneration;
      _playStatsIndex = currentIndex;
      _playStatsTrackId = trackId;
      _accumulatedPlayMs = 0;
      _recordedPlayForCurrentTrack = false;
      _lastPlayStatsPosition = null;
    }
    if (_recordedPlayForCurrentTrack) return;
    if (!_isEffectivelyPlaying) {
      _lastPlayStatsPosition = null;
      return;
    }

    final prev = _lastPlayStatsPosition;
    _lastPlayStatsPosition = position;
    if (prev == null) return;
    final deltaMs = (position - prev).inMilliseconds;
    if (deltaMs <= 0 || deltaMs > 5000) return;
    _accumulatedPlayMs += deltaMs;

    final durationMs =
        track.durationMs?.toInt() ?? _player.duration?.inMilliseconds ?? 0;
    final thresholdMs = durationMs > 0
        ? math.min(30000, durationMs ~/ 2)
        : 30000;

    if (_accumulatedPlayMs >= thresholdMs) {
      _recordedPlayForCurrentTrack = true;
      final override = recordPlayOverrideForTest;
      if (override != null) {
        unawaited(
          override(trackId).catchError((Object e) {
            appLog('LirveloAudioHandler', 'recordPlay failed: $e');
          }),
        );
      } else {
        unawaited(
          rust.recordPlay(dbPath: _dbPath!, trackId: track.id).catchError((e) {
            appLog('LirveloAudioHandler', 'recordPlay failed: $e');
          }),
        );
      }
    }
  }

  String _formatPlayerError(Object error) {
    if (error is PlayerException) {
      return 'Playback error (${error.code}): ${error.message ?? 'Unable to decode audio file'}';
    }
    if (error is PlayerInterruptedException) {
      return 'Playback interrupted: ${error.message ?? 'connection aborted'}';
    }
    if (error is PlatformException) {
      return 'Audio engine error (${error.code}): ${error.message ?? 'platform error'}';
    }
    return 'Playback error: $error';
  }

  void _reportError(String message) {
    _updateState(errorMessage: message, isLoading: false);
  }
}
