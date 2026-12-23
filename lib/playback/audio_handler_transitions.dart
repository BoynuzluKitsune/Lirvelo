part of 'lirvelo_audio_handler.dart';

extension _HandlerTransitions on LirveloAudioHandler {
  int _setPlayIntent(bool wantsPlayback) {
    if (wantsPlayback) _cancelIdlePauseTimer();
    _wantsPlayback = wantsPlayback;
    return ++_playIntentRevision;
  }

  Future<T?> _serializeTransition<T>(Future<T> Function() run) async {
    assert(
      Zone.current[LirveloAudioHandler._transitionZoneKey] != true,
      '_serializeTransition must never be awaited from inside itself',
    );
    final before = _transitionTail;
    final done = Completer<void>();
    _transitionTail = done.future;
    _beginQueueSync();
    try {
      await before;
      if (_idleRelease != null) await _idleRelease;
      if (_isDisposed) return null;
      return await runZoned(
        () => run(),
        zoneValues: {LirveloAudioHandler._transitionZoneKey: true},
      );
    } finally {
      _endQueueSync(syncIfNeeded: false);
      done.complete();
    }
  }

  // Debounce only queue edits and track changes, never position ticks.
  void _scheduleIdentityCheck() {
    if (!Platform.isWindows || _isDisposed || _isSyncingQueue) return;
    final adapter = JustAudioMediaKit.activePlayer;
    if (adapter == null) return;
    if (!identical(_observedAdapter, adapter)) {
      unawaited(_nativeIndices?.cancel());
      _observedAdapter = adapter;
      _nativeIndices = adapter.playlistIndices.distinct().listen((_) {
        if (!_isSyncingQueue) _scheduleIdentityCheck();
      });
    }
    _identityTimer?.cancel();
    final revision = ++_identityRevision;
    if (_queueManager.currentTrack == null ||
        _player.processingState == ProcessingState.idle) {
      return;
    }
    _identityTimer = Timer(const Duration(milliseconds: 1500), () async {
      bool stale() =>
          _isDisposed ||
          revision != _identityRevision ||
          _isSyncingQueue ||
          _requestedIndex != null ||
          !identical(adapter, JustAudioMediaKit.activePlayer) ||
          _player.processingState == ProcessingState.idle ||
          _player.processingState == ProcessingState.completed;
      if (stale()) return;
      final index = _queueManager.currentIndex;
      final track = _queueManager.currentTrack;
      if (track == null) return;
      final key = (_queueGeneration, _skipGeneration, index);
      try {
        if (await adapter.matchesPlayingTrack(index, track.path)) {
          return;
        }
        if (stale()) return;
        // A playlist notification can arrive before mpv switches paths,
        // or during a serialized seek. Accept a verified natural successor.
        final next = _queueManager.getNextIndex();
        if (next != null &&
            next != index &&
            await adapter.matchesPlayingTrack(
              next,
              _queueManager.effectiveQueue[next].path,
            )) {
          if (stale()) return;
          await adapter.refreshPlayingIndex();
          if (stale()) return;
          if (_player.currentIndex == next) {
            handleBackendIndexChanged(next);
            return;
          }
        }
      } catch (error) {
        if (stale()) return;
        appLog(
          'PlaybackSync',
          'event=identity_read_failed index=$index',
          error,
        );
      }
      if (stale() || index != _queueManager.currentIndex) return;
      if (_repairAttempt == key) {
        if (_currentState.errorMessage == PlaybackStateData.identityFailure) {
          return;
        }
        appLog('PlaybackSync', 'event=identity_failed index=$index attempts=1');
        await pause();
        if (!stale()) _reportError(PlaybackStateData.identityFailure);
        return;
      }
      _repairAttempt = key;
      appLog('PlaybackSync', 'event=identity_diverged index=$index attempt=1');
      // Rebuild from the handler queue. Jumping in a rotated playlist
      // would only replay the same wrong file. The normal end-of-sync
      // check verifies this repair without granting another attempt.
      await _serializeTransition(() async {
        if (_isDisposed ||
            key !=
                (_queueGeneration, _skipGeneration, _queueManager.currentIndex)) {
          return;
        }
        await _resyncPlayerPreservingPlayback(waitForShuffle: false);
      });
    });
  }

  void _beginQueueSync() {
    _identityTimer?.cancel();
    _identityRevision++;
    if (_queueSyncDepth++ == 0) _queueSyncComplete = Completer<void>();
  }

  void _endQueueSync({bool syncIfNeeded = true}) {
    if (_queueSyncDepth > 0) {
      if (--_queueSyncDepth == 0) {
        _queueSyncComplete?.complete();
        _queueSyncComplete = null;
      }
    }
    if (_queueSyncDepth == 0) _scheduleIdentityCheck();
    if (syncIfNeeded && _queueSyncDepth == 0 && !_isDisposed) {
      final playerIdx = _player.currentIndex;
      if (playerIdx != null && playerIdx != _queueManager.currentIndex) {
        handleBackendIndexChanged(playerIdx);
      }
    }
  }

  Future<void> _safeSeek(Duration position, {int? index}) async {
    if (_isDisposed) return;
    final expectedIndex =
        index ?? _player.currentIndex ?? _queueManager.currentIndex;
    final priorError = _lastObservedPlayerError;
    final completer = Completer<void>();

    late final Future<void> seekFuture;
    try {
      seekFuture = _player.seek(position, index: index);
    } catch (e, st) {
      completer.completeError(e, st);
      return completer.future;
    }

    StreamSubscription<PlayerException>? errorSub;
    Timer? timer;
    _pendingOperations.add(completer);
    try {
      errorSub = _player.errorStream.listen((err) {
        if (completer.isCompleted) return;
        if (identical(err, priorError)) return;
        if (err.index != null && err.index != expectedIndex) return;
        completer.completeError(err, StackTrace.current);
      }, onError: (Object _) {});

      timer = Timer(seekTimeout, () {
        if (!completer.isCompleted) {
          completer.completeError(
            TimeoutException('Seek timed out', seekTimeout),
            StackTrace.current,
          );
        }
      });

      unawaited(
        seekFuture.then(
          (_) {
            if (!completer.isCompleted) completer.complete();
          },
          onError: (Object e, StackTrace st) {
            if (!completer.isCompleted) completer.completeError(e, st);
          },
        ),
      );

      await completer.future;
    } finally {
      _pendingOperations.remove(completer);
      timer?.cancel();
      await errorSub?.cancel();
    }
  }

  void _firePlay({int? expectedRevision}) {
    if (_isDisposed || !_wantsPlayback) return;
    if (expectedRevision != null && expectedRevision != _playIntentRevision) {
      return;
    }
    _cancelIdlePauseTimer();
    unawaited(
      _player.play().catchError((Object e, StackTrace st) {
        appLog('LirveloAudioHandler', 'async play failed: $e\n$st');
      }),
    );
  }

  Future<void> _waitUntilNotLoading(int skipGen, int queueGen) async {
    if (_isDisposed || _player.processingState != ProcessingState.loading) {
      return;
    }
    final done = Completer<void>();
    _pendingOperations.add(done);
    StreamSubscription<ProcessingState>? sub;
    Timer? timer;
    Timer? poll;
    try {
      sub = _player.processingStateStream.listen((state) {
        if (state != ProcessingState.loading && !done.isCompleted) {
          done.complete();
        }
      }, onError: (Object _) {});
      timer = Timer(seekTimeout, () {
        if (!done.isCompleted) done.complete();
      });
      poll = Timer.periodic(const Duration(milliseconds: 10), (_) {
        if (_isDisposed ||
            skipGen != _skipGeneration ||
            queueGen != _queueGeneration) {
          if (!done.isCompleted) done.complete();
        }
      });
      await done.future;
    } finally {
      _pendingOperations.remove(done);
      timer?.cancel();
      poll?.cancel();
      await sub?.cancel();
    }
  }

  Future<void> _waitForBackendIndex(
    int targetIndex,
    int skipGen,
    int queueGen,
  ) async {
    if (_isDisposed || _player.currentIndex == targetIndex) return;
    final done = Completer<void>();
    _pendingOperations.add(done);
    StreamSubscription<int?>? sub;
    Timer? timer;
    try {
      sub = _player.currentIndexStream.listen((idx) {
        if (idx == targetIndex && !done.isCompleted) {
          done.complete();
        }
      }, onError: (Object _) {});
      timer = Timer(const Duration(milliseconds: 250), () {
        if (!done.isCompleted) done.complete();
      });
      await done.future;
    } finally {
      _pendingOperations.remove(done);
      timer?.cancel();
      await sub?.cancel();
    }
  }

  void _scheduleJumpWorker() {
    if (_isDisposed || _jumpWorkerScheduled || _requestedIndex == null) return;
    if (Zone.current[LirveloAudioHandler._transitionZoneKey] == true) {
      final parent = Zone.current.parent ?? Zone.root;
      parent.scheduleMicrotask(_scheduleJumpWorker);
      return;
    }
    _jumpWorkerScheduled = true;
    unawaited(
      _serializeTransition(_drainRequestedJumps).whenComplete(() {
        if (!_isDisposed && !_jumpWorkerScheduled && _requestedIndex != null) {
          _scheduleJumpWorker();
        }
      }),
    );
  }

  Future<void> _drainRequestedJumps() async {
    var lastResult = true;
    try {
      while (!_isDisposed && _requestedIndex != null) {
        final targetIndex = _requestedIndex!;
        final generation = _skipGeneration;
        final queueGen = _queueGeneration;
        final userInitiated = _requestedUserInitiated;
        final intentRev = _playIntentRevision;
        final shouldStartPlayback = userInitiated ? true : _wantsPlayback;
        final effective = _queueManager.effectiveQueue;
        if (targetIndex < 0 || targetIndex >= effective.length) {
          _requestedIndex = null;
          _requestedUserInitiated = false;
          lastResult = false;
          break;
        }
        final targetTrack = effective[targetIndex];
        try {
          await _waitUntilNotLoading(generation, queueGen);
          if (_isDisposed || queueGen != _queueGeneration) {
            lastResult = false;
            break;
          }
          if (generation != _skipGeneration) continue;

          await _safeSeek(Duration.zero, index: targetIndex);
          if (_isDisposed || queueGen != _queueGeneration) {
            lastResult = false;
            break;
          }
          if (generation != _skipGeneration) continue;

          await _waitForBackendIndex(targetIndex, generation, queueGen);
          if (_isDisposed || queueGen != _queueGeneration) {
            lastResult = false;
            break;
          }
          if (generation != _skipGeneration) continue;

          Future<bool> confirmed() async {
            if (_player.currentIndex != targetIndex) return false;
            final adapter = Platform.isWindows ? JustAudioMediaKit.activePlayer : null;
            return adapter == null || await adapter.matchesPlayingTrack(targetIndex, targetTrack.path);
          }
          var matched = await confirmed();
          if (_isDisposed || queueGen != _queueGeneration) {
            lastResult = false;
            break;
          }
          if (generation != _skipGeneration) continue;
          if (!matched) {
            await _safeSeek(Duration.zero, index: targetIndex);
            if (_isDisposed || queueGen != _queueGeneration) {
              lastResult = false;
              break;
            }
            if (generation != _skipGeneration) continue;
            await _waitForBackendIndex(targetIndex, generation, queueGen);
            if (_isDisposed || queueGen != _queueGeneration) {
              lastResult = false;
              break;
            }
            if (generation != _skipGeneration) continue;
          }

          if (!matched) matched = await confirmed();
          if (_isDisposed || queueGen != _queueGeneration) {
            lastResult = false;
            break;
          }
          if (generation != _skipGeneration) continue;
          if (!matched || _player.currentIndex != targetIndex) {
            throw StateError('Playback identity mismatch');
          }
          final previous = _confirmedIndex;
          final sources = _player.audioSources;
          _departedSource = previous != null && previous >= 0 && previous < sources.length
              ? (queueGen, generation, sources[previous])
              : null;
          _confirmedIndex = targetIndex;
          _confirmedQueueGeneration = queueGen;
          _requestedIndex = null;
          _requestedUserInitiated = false;

          if (shouldStartPlayback &&
              _wantsPlayback &&
              intentRev == _playIntentRevision &&
              !_player.playing) {
            final granted = await _activateAudioSession();
            if (_isDisposed || queueGen != _queueGeneration) {
              lastResult = false;
              break;
            }
            if (generation != _skipGeneration) continue;
            if (granted && _wantsPlayback && intentRev == _playIntentRevision) {
              await _applyEffectiveVolume();
              if (_isDisposed || queueGen != _queueGeneration) {
                lastResult = false;
                break;
              }
              if (generation != _skipGeneration) continue;
              _firePlay(expectedRevision: intentRev);
            }
          }

          if (generation != _skipGeneration || queueGen != _queueGeneration) {
            continue;
          }
          final duration = _player.duration;
          final resolved = duration != null && duration > Duration.zero
              ? duration
              : _currentState.duration;
          _emitCurrentMediaItem(targetTrack, resolvedDuration: resolved);
          _updateAudioServicePlaybackState(overridePosition: Duration.zero);
          _updateState(
            currentTrack: targetTrack,
            currentIndex: targetIndex,
            position: Duration.zero,
            duration: resolved,
            isLoading: false,
          );
          lastResult = true;
        } catch (e, st) {
          if (_isDisposed || queueGen != _queueGeneration) {
            lastResult = false;
            break;
          }
          if (generation != _skipGeneration) {
            appLog('LirveloAudioHandler', 'coalesced jump superseded: $e');
            continue;
          }
          _requestedIndex = null;
          _requestedUserInitiated = false;
          final previous = _confirmedIndex;
          if (previous != null && _confirmedQueueGeneration == queueGen &&
              _queueManager.jumpToIndex(previous)) {
            final track = _queueManager.currentTrack;
            _lastEmittedIndex = previous;
            _lastEmittedTrackId = track?.id.toInt();
            _emitCurrentMediaItem(track);
            _updateState(currentIndex: previous, currentTrack: track, isLoading: false);
          }
          appLog('LirveloAudioHandler', 'jumpToIndex failed: $e\n$st');
          _reportError(_formatPlayerError(e));
          lastResult = false;
          break;
        }
      }
    } finally {
      _jumpWorkerScheduled = false;
      if (_isDisposed || _requestedIndex == null) {
        final result = _isDisposed ? false : lastResult;
        final waiters = List<({int queueGen, Completer<bool> completer})>.of(
          _pendingJumpWaiters,
        );
        _pendingJumpWaiters.clear();
        for (final w in waiters) {
          if (!w.completer.isCompleted) w.completer.complete(result);
        }
      } else {
        final remaining = <({int queueGen, Completer<bool> completer})>[];
        for (final w in _pendingJumpWaiters) {
          if (w.queueGen == _queueGeneration) {
            remaining.add(w);
          } else if (!w.completer.isCompleted) {
            w.completer.complete(false);
          }
        }
        _pendingJumpWaiters
          ..clear()
          ..addAll(remaining);
      }
    }
  }
}
