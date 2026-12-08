import 'dart:async';
import 'dart:io';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:sonea/core/app_logger.dart';
import 'package:sonea/playback/audio_interruption_coordinator.dart';
import 'package:sonea/playback/playback_backend.dart';
import 'package:sonea/playback/queue_manager.dart';
import 'package:sonea/playback/widget_payload.dart';
import 'package:sonea/src/rust/api/library.dart' as rust;

const _widgetBridgeChannel = MethodChannel('com.sonea.app/widgets');

/// Filters auto-continue candidates strictly to tracks whose audio files
/// currently exist on disk. Never falls back to unverified/missing paths.
@visibleForTesting
Future<List<rust.Track>> filterExistingAutoContinueTracks(
  List<rust.Track> candidates, {
  Future<bool> Function(rust.Track track)? fileValidator,
}) async {
  if (candidates.isEmpty) return const [];
  final validate = fileValidator ??
      (rust.Track track) async {
        final trimmed = track.path.trim();
        if (trimmed.isEmpty) return false;
        try {
          return await File(trimmed).exists();
        } catch (_) {
          return false;
        }
      };

  final existing = <rust.Track>[];
  for (final track in candidates) {
    if (await validate(track)) {
      existing.add(track);
    }
  }
  return existing;
}

class SoneaAudioHandler extends BaseAudioHandler with SeekHandler {
  SoneaAudioHandler() {
    _init();
  }

  final AudioPlayer _player = AudioPlayer(
    handleInterruptions: false,
    androidApplyAudioAttributes: true,
    handleAudioSessionActivation: true,
  );
  final QueueManager _queueManager = QueueManager();
  final AudioInterruptionCoordinator _interruption = AudioInterruptionCoordinator();
  final _stateController = StreamController<PlaybackStateData>.broadcast();

  StreamSubscription<AudioInterruptionEvent>? _interruptionSubscription;
  StreamSubscription<void>? _noisySubscription;
  StreamSubscription<PlayerState>? _playerStateSubscription;
  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<Duration>? _bufferedSubscription;
  StreamSubscription<Duration?>? _durationSubscription;
  StreamSubscription<int?>? _currentIndexSubscription;
  StreamSubscription<SequenceState?>? _sequenceStateSubscription;
  StreamSubscription<PlaybackEvent>? _playbackEventSubscription;
  StreamSubscription<PlayerException>? _errorSubscription;
  StreamSubscription<double>? _speedSubscription;

  double _userVolume = 1.0;
  double _replayGainMultiplier = 1.0;
  bool _isMuted = false;
  bool _autoContinue = true;
  bool _recordedPlayForCurrentTrack = false;
  int _queueSyncDepth = 0;
  bool get _isSyncingQueue => _queueSyncDepth > 0;
  bool _isHandlingCompletion = false;
  bool _isHandlingErrorSkip = false;
  int _consecutiveErrorCount = 0;
  bool _isDisposed = false;
  int? _lastEmittedIndex;
  int? _lastEmittedTrackId;
  Duration _lastNotifBuffered = Duration.zero;
  String? _dbPath;
  String? _lastBackgroundWidgetFingerprint;
  Future<List<rust.Track>> Function(Set<int> excludeIds)? _autoContinueFetcher;

  PlaybackStateData _currentState = const PlaybackStateData();

  PlaybackStateData get currentState => _currentState;
  Stream<PlaybackStateData> get stateStream => _stateController.stream;

  bool get _isEffectivelyPlaying {
    final proc = _player.processingState;
    return _player.playing &&
        proc != ProcessingState.completed &&
        proc != ProcessingState.idle;
  }

  void setDbPath(String dbPath) {
    _dbPath = dbPath;
  }

  void setAudioBehavior({
    bool? pauseOnNoisy,
    bool? duckOnInterruption,
    bool? autoContinue,
  }) {
    _interruption.configure(
      pauseOnNoisy: pauseOnNoisy,
      duckOnInterruption: duckOnInterruption,
    );
    if (autoContinue != null) _autoContinue = autoContinue;
  }

  void setAutoContinueTrackFetcher(
    Future<List<rust.Track>> Function(Set<int> excludeIds)? fetcher,
  ) {
    _autoContinueFetcher = fetcher;
  }

  Future<void> setPlaybackSpeed(double speed) async {
    if (_isDisposed) return;
    try {
      await _player.setSpeed(speed.clamp(0.75, 2.0));
      _updateAudioServicePlaybackState();
    } catch (e) {
      appLog('SoneaAudioHandler', 'setPlaybackSpeed failed: $e');
    }
  }

  Future<void> _init() async {
    await _initAudioSession();
    if (_isDisposed) return;

    try {
      await _player.setShuffleModeEnabled(false);
    } catch (_) {}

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
          }

          if (playerState.processingState == ProcessingState.completed &&
              !_isSyncingQueue) {
            unawaited(_handlePlaybackCompleted());
            return;
          }

          final wasPlaying = _currentState.isPlaying;
          final nowPlaying = _isEffectivelyPlaying;
          _updateState(
            isLoading: loading,
            forceWidgetSync: wasPlaying && !nowPlaying,
          );
          _updateAudioServicePlaybackState();
        } catch (e, st) {
          appLog('SoneaAudioHandler', 'playerState listener error: $e\n$st');
        }
      },
      onError: (Object error, StackTrace st) {
        appLog('SoneaAudioHandler', 'playerStateStream error: $error\n$st');
      },
    );

    _positionSubscription = _player.positionStream.listen(
      (position) {
        if (_isDisposed) return;
        try {
          _updateState(position: position, isPositionTick: true);
          _checkPlayStats(position);
        } catch (e) {
          appLog('SoneaAudioHandler', 'position listener error: $e');
        }
      },
      onError: (Object _) {},
    );

    _bufferedSubscription = _player.bufferedPositionStream.listen(
      (buffered) {
        if (_isDisposed) return;
        try {
          _updateState(bufferedPosition: buffered, isPositionTick: true);
          if ((buffered - _lastNotifBuffered).abs() >=
                  const Duration(seconds: 2) ||
              (_player.duration != null && buffered >= _player.duration!)) {
            _lastNotifBuffered = buffered;
            _updateAudioServicePlaybackState();
          }
        } catch (e) {
          appLog('SoneaAudioHandler', 'buffered listener error: $e');
        }
      },
      onError: (Object _) {},
    );

    _durationSubscription = _player.durationStream.listen(
      (duration) {
        if (_isDisposed || duration == null || duration <= Duration.zero) {
          return;
        }
        try {
          final currentItem = mediaItem.value;
          final currentTrack = _queueManager.currentTrack;
          if (currentItem != null &&
              currentTrack != null &&
              currentItem.id == currentTrack.id.toString() &&
              currentItem.duration != duration) {
            mediaItem.add(currentItem.copyWith(duration: duration));
          }
          _updateState(duration: duration, isPositionTick: true);
          _updateAudioServicePlaybackState();
        } catch (e) {
          appLog('SoneaAudioHandler', 'duration listener error: $e');
        }
      },
      onError: (Object _) {},
    );

    _speedSubscription = _player.speedStream.listen(
      (_) {
        if (_isDisposed) return;
        _updateAudioServicePlaybackState();
      },
      onError: (Object _) {},
    );

    _currentIndexSubscription = _player.currentIndexStream.listen(
      (index) => handleBackendIndexChanged(index),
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
        appLog('SoneaAudioHandler', 'Playback stream error: $error\n$st');
        unawaited(_handlePlayerError(error));
      },
    );

    _errorSubscription = _player.errorStream.listen(
      (error) {
        if (_isDisposed) return;
        appLog('SoneaAudioHandler', 'Player errorStream: ${error.code} ${error.message}');
        unawaited(_handlePlayerError(error));
      },
      onError: (Object _) {},
    );
  }

  Future<void> _initAudioSession() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());

      _interruptionSubscription =
          session.interruptionEventStream.listen((event) {
        if (_isDisposed) return;
        try {
          final action = event.begin
              ? _interruption.onInterruptionBegin(
                  event.type,
                  isPlaying: _player.playing,
                )
              : _interruption.onInterruptionEnd(event.type);
          unawaited(_applyInterruptionAction(action));
        } catch (e, st) {
          appLog('SoneaAudioHandler', 'interruption handler error: $e\n$st');
        }
      });

      _noisySubscription = session.becomingNoisyEventStream.listen((_) {
        if (_isDisposed) return;
        try {
          final action = _interruption.onBecomingNoisy(
            isPlaying: _player.playing,
          );
          unawaited(_applyInterruptionAction(action));
        } catch (e, st) {
          appLog('SoneaAudioHandler', 'becomingNoisy handler error: $e\n$st');
        }
      });
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'AudioSession init failed: $e\n$st');
    }
  }

  Future<void> _applyInterruptionAction(InterruptionAction action) async {
    if (_isDisposed) return;
    switch (action) {
      case InterruptionAction.none:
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
    try {
      await _player.pause();
    } catch (e, st) {
      appLog('SoneaAudioHandler', '_pauseForInterruption failed: $e\n$st');
    }
    _updateAudioServicePlaybackState();
    _updateState(forceWidgetSync: true);
  }

  Future<void> _resumeAfterInterruption() async {
    if (_isDisposed) return;
    try {
      try {
        final session = await AudioSession.instance;
        await session.setActive(true);
      } catch (e) {
        appLog('SoneaAudioHandler', 'AudioSession reactivate warning: $e');
      }
      await _applyEffectiveVolume();
      _firePlay();
      _updateAudioServicePlaybackState();
      _updateState();
    } catch (e, st) {
      appLog('SoneaAudioHandler', '_resumeAfterInterruption failed: $e\n$st');
    }
  }

  Future<void> _handlePlayerError(Object error) async {
    if (_isDisposed || _isHandlingErrorSkip) return;
    final formatted = _formatPlayerError(error);
    final nextIdx = _queueManager.getNextIndex();
    final canAutoContinue =
        nextIdx == null && _autoContinue && _queueManager.repeatMode == RepeatMode.off;

    if (_consecutiveErrorCount < 5 &&
        _queueManager.effectiveQueue.length > 1 &&
        (nextIdx != null || canAutoContinue)) {
      _isHandlingErrorSkip = true;
      _consecutiveErrorCount++;
      appLog(
        'SoneaAudioHandler',
        'Skipping unreadable track (attempt $_consecutiveErrorCount/5): $formatted',
      );
      try {
        if (nextIdx != null) {
          await jumpToIndex(nextIdx);
        } else if (canAutoContinue) {
          await _handlePlaybackCompleted();
        }
      } catch (e, st) {
        appLog('SoneaAudioHandler', '_skipAfterError failed: $e\n$st');
        _reportError(formatted);
      } finally {
        _isHandlingErrorSkip = false;
      }
      return;
    }

    _reportError(formatted);
    try {
      await _player.pause();
    } catch (_) {}
    _updateAudioServicePlaybackState();
  }

  Future<void> _handlePlaybackCompleted() async {
    if (_isHandlingCompletion || _isDisposed) return;
    _isHandlingCompletion = true;
    try {
      final mode = _queueManager.repeatMode;
      if (mode == RepeatMode.one) {
        await _player.seek(Duration.zero);
        _firePlay();
        _updateAudioServicePlaybackState(overridePosition: Duration.zero);
        _updateState(position: Duration.zero);
        return;
      }
      if (mode == RepeatMode.all && _queueManager.effectiveQueue.isNotEmpty) {
        await jumpToIndex(0);
        if (_player.processingState == ProcessingState.completed ||
            _player.processingState == ProcessingState.idle ||
            !_player.playing) {
          await _resyncPlayerPreservingPlayback(forcePlay: true);
        }
        return;
      }

      if (_autoContinue) {
        final nextBatch = await _loadAutoContinueBatch();
        if (nextBatch.isNotEmpty && !_isDisposed) {
          final firstNewIndex = _queueManager.effectiveQueue.length;
          _queueManager.addAllToQueue(nextBatch);

          _beginQueueSync();
          try {
            await _player.addAudioSources(
              nextBatch.map(_trackToAudioSource).toList(growable: false),
            );
            _syncAudioServiceQueue();
            _recordedPlayForCurrentTrack = false;
            _queueManager.jumpToIndex(firstNewIndex);
            final nextTrack = _queueManager.currentTrack;
            _emitCurrentMediaItem(nextTrack);
            await _player.seek(Duration.zero, index: firstNewIndex);
            await _applyEffectiveVolume();
          } catch (e, st) {
            appLog('SoneaAudioHandler', 'autoContinue transition failed: $e\n$st');
            _queueManager.jumpToIndex(firstNewIndex);
            await _resyncPlayerPreservingPlayback(forcePlay: true);
            _syncAudioServiceQueue();
            _updateAudioServicePlaybackState(overridePosition: Duration.zero);
            _updateState(
              currentTrack: _queueManager.currentTrack,
              currentIndex: firstNewIndex,
              position: Duration.zero,
              isLoading: false,
            );
            return;
          } finally {
            _endQueueSync(syncIfNeeded: false);
          }

          _firePlay();
          if (_player.processingState == ProcessingState.completed ||
              _player.processingState == ProcessingState.idle) {
            await _resyncPlayerPreservingPlayback(forcePlay: true);
          }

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
            duration: resolvedDur ??
                (nextTrack?.durationMs != null && nextTrack!.durationMs! > 0
                    ? Duration(milliseconds: nextTrack.durationMs!.toInt())
                    : Duration.zero),
            isLoading: false,
            clearError: true,
            forceWidgetSync: true,
          );
          _updateAudioServicePlaybackState(overridePosition: Duration.zero);
          return;
        }
      }

      // Clean stop when RepeatMode.off and autoContinue == false (or no tracks).
      try {
        await _player.pause();
        if (_queueManager.effectiveQueue.isNotEmpty) {
          _beginQueueSync();
          try {
            await _player.seek(Duration.zero, index: _queueManager.currentIndex);
          } finally {
            _endQueueSync(syncIfNeeded: false);
          }
        }
      } catch (e) {
        appLog('SoneaAudioHandler', 'clean stop pause/seek failed: $e');
      }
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
    } catch (e, st) {
      appLog('SoneaAudioHandler', '_handlePlaybackCompleted failed: $e\n$st');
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
      appLog('SoneaAudioHandler', '_loadAutoContinueBatch failed: $e\n$st');
      return const [];
    }
  }

  Future<void> _applyEffectiveVolume() async {
    if (_isDisposed) return;
    final duckFactor = _interruption.isDucked ? 0.25 : 1.0;
    final effective = _isMuted
        ? 0.0
        : (_userVolume * _replayGainMultiplier * duckFactor).clamp(0.0, 1.0);
    try {
      await _player.setVolume(effective);
    } catch (e) {
      appLog('SoneaAudioHandler', 'setVolume failed: $e');
    }
  }

  void _checkPlayStats(Duration position) {
    final track = _queueManager.currentTrack;
    if (track == null || _recordedPlayForCurrentTrack || _dbPath == null) {
      return;
    }

    final durationMs = track.durationMs?.toInt() ?? 0;
    final posMs = position.inMilliseconds;
    final thresholdMs = durationMs > 0
        ? (30000 < (durationMs ~/ 2) ? 30000 : (durationMs ~/ 2))
        : 30000;

    if (posMs >= thresholdMs) {
      _recordedPlayForCurrentTrack = true;
      unawaited(
        rust.recordPlay(dbPath: _dbPath!, trackId: track.id).catchError((e) {
          appLog('SoneaAudioHandler', 'recordPlay failed: $e');
        }),
      );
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

  void clearError() {
    if (_currentState.errorMessage != null) {
      _updateState(clearError: true);
    }
  }

  void _beginQueueSync() {
    _queueSyncDepth++;
  }

  void _endQueueSync({bool syncIfNeeded = true}) {
    if (_queueSyncDepth > 0) {
      _queueSyncDepth--;
    }
    if (syncIfNeeded && _queueSyncDepth == 0 && !_isDisposed) {
      final playerIdx = _player.currentIndex;
      if (playerIdx != null && playerIdx != _queueManager.currentIndex) {
        handleBackendIndexChanged(playerIdx);
      }
    }
  }

  void _firePlay() {
    if (_isDisposed) return;
    unawaited(
      _player.play().catchError((Object e, StackTrace st) {
        appLog('SoneaAudioHandler', 'async play failed: $e\n$st');
      }),
    );
  }

  @visibleForTesting
  void handleBackendIndexChanged(int? index) {
    if (_isDisposed || _isSyncingQueue || index == null) return;
    try {
      final effective = _queueManager.effectiveQueue;
      if (index < 0 || index >= effective.length) return;

      final prevIndex = _queueManager.currentIndex;
      final prevTrackId = _queueManager.currentTrack?.id.toInt();
      _queueManager.jumpToIndex(index);
      final track = _queueManager.currentTrack;
      final trackId = track?.id.toInt();
      final indexChanged = index != prevIndex;
      final trackChanged = trackId != prevTrackId;
      if (indexChanged || trackChanged) {
        _recordedPlayForCurrentTrack = false;
      }

      if (!indexChanged &&
          !trackChanged &&
          _lastEmittedIndex == index &&
          _lastEmittedTrackId == trackId) {
        return;
      }
      _lastEmittedIndex = index;
      _lastEmittedTrackId = trackId;

      final sameTrackItem = !indexChanged &&
          !trackChanged &&
          mediaItem.value?.id == track?.id.toString() &&
          mediaItem.value?.duration != null;
      final resolvedDur = (_player.duration != null &&
              _player.duration! > Duration.zero &&
              (track?.id.toString() == mediaItem.value?.id ||
                  indexChanged ||
                  trackChanged))
          ? _player.duration
          : null;
      if (!sameTrackItem) {
        _emitCurrentMediaItem(track, resolvedDuration: resolvedDur);
      }
      _updateState(
        currentTrack: track,
        currentIndex: index,
        position: _player.position,
        duration: (resolvedDur != null && resolvedDur > Duration.zero)
            ? resolvedDur
            : (track?.durationMs != null && track!.durationMs! > 0
                ? Duration(milliseconds: track.durationMs!.toInt())
                : Duration.zero),
        clearError: true,
        forceWidgetSync: indexChanged || trackChanged,
      );
      _updateAudioServicePlaybackState();
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'handleBackendIndexChanged error: $e\n$st');
    }
  }

  void _updateState({
    rust.Track? currentTrack,
    bool clearCurrentTrack = false,
    Duration? position,
    Duration? duration,
    Duration? bufferedPosition,
    int? currentIndex,
    bool? isLoading,
    bool? isPlayingOverride,
    String? errorMessage,
    bool clearError = false,
    bool isPositionTick = false,
    bool forceWidgetSync = false,
  }) {
    if (_isDisposed || _stateController.isClosed) return;
    final resolvedTrack = clearCurrentTrack
        ? null
        : (currentTrack ?? _queueManager.currentTrack);
    final playing = isPlayingOverride ?? _isEffectivelyPlaying;
    final prevPlaying = _currentState.isPlaying;
    final prevTrackId = _currentState.currentTrack?.id;
    final prevCoverPath = _currentState.currentTrack?.coverPath;

    _currentState = _currentState.copyWith(
      currentTrack: resolvedTrack,
      clearCurrentTrack: clearCurrentTrack,
      queue: _queueManager.effectiveQueue,
      currentIndex: currentIndex ?? _queueManager.currentIndex,
      isPlaying: playing,
      isLoading: isLoading ?? _currentState.isLoading,
      position: position ?? _player.position,
      duration: duration ?? _player.duration ?? _currentState.duration,
      bufferedPosition: bufferedPosition ?? _player.bufferedPosition,
      isShuffleEnabled: _queueManager.isShuffleEnabled,
      repeatMode: _queueManager.repeatMode,
      volume: _userVolume,
      isMuted: _isMuted,
      errorMessage: errorMessage,
      clearError: clearError,
    );
    _stateController.add(_currentState);

    if (!isPositionTick ||
        forceWidgetSync ||
        playing != prevPlaying ||
        resolvedTrack?.id != prevTrackId ||
        resolvedTrack?.coverPath != prevCoverPath) {
      _pushBackgroundWidgetUpdateIfNeeded(
        _currentState,
        force: forceWidgetSync ||
            (prevPlaying && !playing) ||
            resolvedTrack?.id != prevTrackId ||
            resolvedTrack?.coverPath != prevCoverPath,
      );
    }
  }

  /// Pushes track/play/pause/shuffle/queue updates directly from the background
  /// AudioService lifecycle so Android home-screen widgets always stay live
  /// even when MainActivity is destroyed or the screen is turned off.
  void _pushBackgroundWidgetUpdateIfNeeded(
    PlaybackStateData snapshot, {
    bool force = false,
  }) {
    if (_isDisposed || !Platform.isAndroid) return;
    final fp = WidgetSyncPayload.computePlaybackFingerprint(snapshot);
    if (!force && fp == _lastBackgroundWidgetFingerprint) return;
    _lastBackgroundWidgetFingerprint = fp;
    final payloadMap = <String, Object?>{
      ...WidgetSyncPayload.buildPlaybackOnlyMap(snapshot),
      'force': force,
    };
    unawaited(
      _widgetBridgeChannel
          .invokeMethod<void>('syncPlaybackState', payloadMap)
          .catchError((Object _) {
        // Ignored in unit tests or before widget bridge attaches.
      }),
    );
  }

  void _syncAudioServiceQueue() {
    if (_isDisposed) return;
    queue.add(
      _queueManager.effectiveQueue
          .map(_trackToMediaItem)
          .toList(growable: false),
    );
  }

  void _emitCurrentMediaItem(
    rust.Track? track, {
    Duration? resolvedDuration,
  }) {
    if (_isDisposed) return;
    if (track == null) {
      mediaItem.add(null);
      return;
    }
    mediaItem.add(
      _trackToMediaItem(track, overrideDuration: resolvedDuration),
    );
  }

  void _updateAudioServicePlaybackState({
    Duration? overridePosition,
    bool? overridePlaying,
    bool allowIdle = false,
  }) {
    if (_isDisposed) return;
    final playing = overridePlaying ?? _isEffectivelyPlaying;
    final processingState = _player.processingState;
    final effectiveQueue = _queueManager.effectiveQueue;
    final safeQueueIdx = effectiveQueue.isEmpty
        ? null
        : _queueManager.currentIndex.clamp(0, effectiveQueue.length - 1);

    // Never report AudioProcessingState.idle while a queue is active unless
    // explicitly stopped — otherwise audio_service invokes AudioService._stop()
    // which tears down foreground service & WakeLock mid-transition.
    final AudioProcessingState mappedProcessingState;
    if (processingState == ProcessingState.completed && !playing) {
      mappedProcessingState = AudioProcessingState.ready;
    } else if (processingState == ProcessingState.idle &&
        !allowIdle &&
        effectiveQueue.isNotEmpty) {
      mappedProcessingState = (_isSyncingQueue || _isHandlingCompletion)
          ? AudioProcessingState.loading
          : AudioProcessingState.ready;
    } else {
      mappedProcessingState = const {
            ProcessingState.idle: AudioProcessingState.idle,
            ProcessingState.loading: AudioProcessingState.loading,
            ProcessingState.buffering: AudioProcessingState.buffering,
            ProcessingState.ready: AudioProcessingState.ready,
            ProcessingState.completed: AudioProcessingState.completed,
          }[processingState] ??
          AudioProcessingState.idle;
    }

    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
          MediaAction.play,
          MediaAction.pause,
          MediaAction.playPause,
          MediaAction.skipToNext,
          MediaAction.skipToPrevious,
          MediaAction.setShuffleMode,
          MediaAction.setRepeatMode,
        },
        androidCompactActionIndices: const [0, 1, 2],
        processingState: mappedProcessingState,
        playing: playing,
        updatePosition: overridePosition ?? _player.position,
        bufferedPosition: _player.bufferedPosition,
        speed: playing ? _player.speed : 0.0,
        queueIndex: safeQueueIdx,
        shuffleMode: _queueManager.isShuffleEnabled
            ? AudioServiceShuffleMode.all
            : AudioServiceShuffleMode.none,
        repeatMode: switch (_queueManager.repeatMode) {
          RepeatMode.off => AudioServiceRepeatMode.none,
          RepeatMode.all => AudioServiceRepeatMode.all,
          RepeatMode.one => AudioServiceRepeatMode.one,
        },
      ),
    );
  }

  MediaItem _trackToMediaItem(
    rust.Track track, {
    Duration? overrideDuration,
  }) {
    Uri? artUri;
    final rawCover = track.coverPath?.trim();
    if (rawCover != null && rawCover.isNotEmpty) {
      try {
        final f = File(rawCover);
        if (f.existsSync() && f.lengthSync() > 0) {
          artUri = Uri.file(f.path);
        }
      } catch (e) {
        appLog('SoneaAudioHandler', 'cover file stat failed', e);
      }
    }

    final resolvedDuration =
        (overrideDuration != null && overrideDuration > Duration.zero)
            ? overrideDuration
            : (track.durationMs != null && track.durationMs! > 0
                ? Duration(milliseconds: track.durationMs!.toInt())
                : null);

    return MediaItem(
      id: track.id.toString(),
      title: track.title.trim().isNotEmpty ? track.title.trim() : 'Unknown Track',
      artist: (track.artist != null && track.artist!.trim().isNotEmpty)
          ? track.artist!.trim()
          : 'Unknown Artist',
      album: (track.album != null && track.album!.trim().isNotEmpty)
          ? track.album!.trim()
          : 'Unknown Album',
      duration: resolvedDuration,
      artUri: artUri,
    );
  }

  AudioSource _trackToAudioSource(rust.Track track) {
    return AudioSource.uri(
      Uri.file(track.path),
      tag: _trackToMediaItem(track),
    );
  }

  Future<bool> _validateTrackFile(rust.Track track) async {
    final trimmed = track.path.trim();
    if (trimmed.isEmpty) return false;
    try {
      return await File(trimmed).exists();
    } catch (_) {
      return false;
    }
  }

  Future<void> setQueue(
    List<rust.Track> tracks, {
    int initialIndex = 0,
    Duration initialPosition = Duration.zero,
    bool playImmediately = true,
    bool? shuffle,
    bool pickRandomStart = false,
    bool preserveOrderWhenShuffled = false,
  }) async {
    if (_isDisposed) return;
    final validTracks =
        tracks.where((t) => t.path.trim().isNotEmpty).toList(growable: false);

    _recordedPlayForCurrentTrack = false;
    if (preserveOrderWhenShuffled && (shuffle ?? false)) {
      _queueManager.setQueue(
        validTracks,
        initialIndex: initialIndex,
        shuffle: false,
        pickRandomStart: false,
      );
      _queueManager.restoreShuffledQueueState(true);
    } else {
      _queueManager.setQueue(
        validTracks,
        initialIndex: initialIndex,
        shuffle: shuffle,
        pickRandomStart: pickRandomStart,
      );
    }

    final effective = _queueManager.effectiveQueue;
    if (effective.isEmpty) {
      try {
        await _player.stop();
      } catch (_) {}
      queue.add(const []);
      _emitCurrentMediaItem(null);
      _updateAudioServicePlaybackState(
        overridePosition: Duration.zero,
        allowIdle: true,
      );
      _updateState(
        clearCurrentTrack: true,
        currentIndex: 0,
        position: Duration.zero,
        duration: Duration.zero,
        isLoading: false,
        forceWidgetSync: true,
      );
      return;
    }

    final targetTrack = _queueManager.currentTrack;
    if (targetTrack != null && !await _validateTrackFile(targetTrack)) {
      _reportError('Audio file not found: ${targetTrack.title}');
    }

    final audioSources =
        effective.map(_trackToAudioSource).toList(growable: false);
    _syncAudioServiceQueue();
    _emitCurrentMediaItem(targetTrack);

    _beginQueueSync();
    try {
      _updateState(
        currentTrack: targetTrack,
        currentIndex: _queueManager.currentIndex,
        position: initialPosition,
        duration: targetTrack?.durationMs != null && targetTrack!.durationMs! > 0
            ? Duration(milliseconds: targetTrack.durationMs!.toInt())
            : Duration.zero,
        isLoading: true,
        clearError: true,
      );

      await _player.setShuffleModeEnabled(false);
      await _player.setAudioSources(
        audioSources,
        initialIndex: _queueManager.currentIndex,
        initialPosition: initialPosition,
      );
      await _applyLoopMode();
      await _applyEffectiveVolume();
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'setQueue failed: $e\n$st');
      _reportError(_formatPlayerError(e));
      _updateAudioServicePlaybackState();
      return;
    } finally {
      _endQueueSync(syncIfNeeded: false);
    }

    final current = _queueManager.currentTrack;
    final playerDur =
        (_player.duration != null && _player.duration! > Duration.zero)
            ? _player.duration
            : null;
    _lastEmittedIndex = _queueManager.currentIndex;
    _lastEmittedTrackId = current?.id.toInt();
    _emitCurrentMediaItem(current, resolvedDuration: playerDur);

    if (playImmediately) {
      await play();
    } else {
      await pause();
    }
    _updateAudioServicePlaybackState(overridePosition: initialPosition);
    _updateState(
      currentTrack: current,
      currentIndex: _queueManager.currentIndex,
      position: initialPosition,
      duration: playerDur,
      isLoading: false,
      forceWidgetSync: true,
    );
  }

  @override
  Future<void> play() async {
    if (_isDisposed) return;
    _interruption.onManualPlay();
    try {
      try {
        final session = await AudioSession.instance;
        await session.setActive(true);
      } catch (e) {
        appLog('SoneaAudioHandler', 'AudioSession activate warning: $e');
      }
      if (_player.processingState == ProcessingState.completed) {
        await _player.seek(Duration.zero, index: _queueManager.currentIndex);
      }
      await _applyEffectiveVolume();
      _firePlay();
      _updateAudioServicePlaybackState();
      _updateState();
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'play failed: $e\n$st');
      _reportError(_formatPlayerError(e));
    }
  }

  @override
  Future<void> pause() async {
    if (_isDisposed) return;
    _interruption.onManualPause();
    try {
      await _player.pause();
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'pause failed: $e\n$st');
    }
    _updateAudioServicePlaybackState();
    _updateState(forceWidgetSync: true);
  }

  @override
  Future<void> stop() async {
    if (_isDisposed) return;
    _interruption.onManualStop();
    try {
      await _player.stop();
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'stop failed: $e\n$st');
    }
    _updateAudioServicePlaybackState(
      overridePosition: Duration.zero,
      allowIdle: true,
    );
    _updateState(isLoading: false, forceWidgetSync: true);
    await super.stop();
  }

  @override
  Future<void> onTaskRemoved() async {
    // Keep foreground service & audio alive if user swipes the task away while playing.
    if (_isEffectivelyPlaying) return;
    await stop();
  }

  @override
  Future<void> seek(Duration position) async {
    if (_isDisposed) return;
    final total = _player.duration ?? _currentState.duration;
    final clamped = position < Duration.zero
        ? Duration.zero
        : (total > Duration.zero && position > total ? total : position);
    try {
      await _player.seek(clamped);
      _updateState(position: clamped, isPositionTick: true);
      _updateAudioServicePlaybackState(overridePosition: clamped);
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'seek failed: $e\n$st');
      _reportError(_formatPlayerError(e));
    }
  }

  @override
  Future<void> fastForward() async {
    await seek(_player.position + const Duration(seconds: 10));
  }

  @override
  Future<void> rewind() async {
    await seek(_player.position - const Duration(seconds: 10));
  }

  Future<void> playNextTrack(rust.Track track) async {
    if (_isDisposed || track.path.trim().isEmpty) return;
    if (_queueManager.effectiveQueue.isEmpty) {
      await setQueue([track], initialIndex: 0, playImmediately: true);
      return;
    }

    final insertIdx = (_queueManager.currentIndex + 1)
        .clamp(0, _queueManager.effectiveQueue.length);
    _queueManager.playNext(track);
    try {
      await _player.insertAudioSource(insertIdx, _trackToAudioSource(track));
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'insertAudioSource failed: $e\n$st');
      await _resyncPlayerPreservingPlayback();
    }
    _syncAudioServiceQueue();
    _updateAudioServicePlaybackState();
    _updateState();
  }

  Future<void> addToQueueTrack(rust.Track track) async {
    if (_isDisposed || track.path.trim().isEmpty) return;
    if (_queueManager.effectiveQueue.isEmpty) {
      await setQueue([track], initialIndex: 0, playImmediately: true);
      return;
    }

    _queueManager.addToQueue(track);
    try {
      await _player.addAudioSource(_trackToAudioSource(track));
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'addAudioSource failed: $e\n$st');
      await _resyncPlayerPreservingPlayback();
    }
    _syncAudioServiceQueue();
    _updateAudioServicePlaybackState();
    _updateState();
  }

  Future<void> addAllToQueue(List<rust.Track> tracks) async {
    if (_isDisposed) return;
    final valid =
        tracks.where((t) => t.path.trim().isNotEmpty).toList(growable: false);
    if (valid.isEmpty) return;
    if (_queueManager.effectiveQueue.isEmpty) {
      await setQueue(valid, initialIndex: 0, playImmediately: true);
      return;
    }

    _queueManager.addAllToQueue(valid);
    try {
      await _player.addAudioSources(
        valid.map(_trackToAudioSource).toList(growable: false),
      );
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'addAudioSources failed: $e\n$st');
      await _resyncPlayerPreservingPlayback();
    }
    _syncAudioServiceQueue();
    _updateAudioServicePlaybackState();
    _updateState();
  }

  Future<void> reorderQueue(int oldIndex, int newIndex) async {
    if (_isDisposed) return;
    final length = _queueManager.effectiveQueue.length;
    if (oldIndex < 0 ||
        oldIndex >= length ||
        newIndex < 0 ||
        newIndex >= length) {
      return;
    }
    if (oldIndex == newIndex) return;

    _queueManager.reorderQueue(oldIndex, newIndex);
    _beginQueueSync();
    try {
      await _player.moveAudioSource(oldIndex, newIndex);
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'moveAudioSource failed: $e\n$st');
      await _resyncPlayerPreservingPlayback();
    } finally {
      _endQueueSync();
    }
    _syncAudioServiceQueue();
    _updateAudioServicePlaybackState();
    _updateState();
  }

  Future<void> removeFromQueue(int index) async {
    if (_isDisposed) return;
    final length = _queueManager.effectiveQueue.length;
    if (index < 0 || index >= length) return;

    final wasRemovingCurrent = index == _queueManager.currentIndex;
    _queueManager.removeFromQueue(index);

    if (_queueManager.effectiveQueue.isEmpty) {
      try {
        await _player.stop();
      } catch (_) {}
      queue.add(const []);
      _emitCurrentMediaItem(null);
      _updateAudioServicePlaybackState(
        overridePosition: Duration.zero,
        allowIdle: true,
      );
      _updateState(
        clearCurrentTrack: true,
        currentIndex: 0,
        position: Duration.zero,
        duration: Duration.zero,
        forceWidgetSync: true,
      );
      return;
    }

    _beginQueueSync();
    try {
      await _player.removeAudioSourceAt(index);
      if (wasRemovingCurrent) {
        _recordedPlayForCurrentTrack = false;
        _emitCurrentMediaItem(_queueManager.currentTrack);
      }
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'removeAudioSourceAt failed: $e\n$st');
      await _resyncPlayerPreservingPlayback();
    } finally {
      _endQueueSync();
    }

    _syncAudioServiceQueue();
    _updateAudioServicePlaybackState();
    _updateState();
  }

  Future<void> _resyncPlayerPreservingPlayback({bool forcePlay = false}) async {
    if (_isDisposed) return;
    final effective = _queueManager.effectiveQueue;
    if (effective.isEmpty) return;

    final wasPlaying = forcePlay || _isEffectivelyPlaying;
    final currentPos = forcePlay ? Duration.zero : _player.position;
    final targetIdx = _queueManager.currentIndex;
    final sources = effective.map(_trackToAudioSource).toList(growable: false);

    _beginQueueSync();
    try {
      await _player.setShuffleModeEnabled(false);
      await _player.setAudioSources(
        sources,
        initialIndex: targetIdx,
        initialPosition: currentPos,
      );
      await _applyLoopMode();
      await _applyEffectiveVolume();
      _emitCurrentMediaItem(
        _queueManager.currentTrack,
        resolvedDuration: _player.duration,
      );
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'resync failed: $e\n$st');
      _reportError(_formatPlayerError(e));
      return;
    } finally {
      _endQueueSync(syncIfNeeded: false);
    }
    if (wasPlaying) {
      _firePlay();
    }
  }

  @override
  Future<void> skipToNext() async {
    await next();
  }

  @override
  Future<void> skipToPrevious() async {
    await previous();
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    await jumpToIndex(index);
  }

  Future<void> next() async {
    if (_isDisposed) return;
    final nextIdx = _queueManager.getNextIndex();
    if (nextIdx == null) {
      if (_autoContinue && _queueManager.repeatMode == RepeatMode.off) {
        await _handlePlaybackCompleted();
      }
      return;
    }
    _recordedPlayForCurrentTrack = false;
    _queueManager.jumpToIndex(nextIdx);
    final track = _queueManager.currentTrack;
    _lastEmittedIndex = nextIdx;
    _lastEmittedTrackId = track?.id.toInt();
    _emitCurrentMediaItem(track);
    _updateState(
      currentTrack: track,
      currentIndex: nextIdx,
      position: Duration.zero,
      duration: track?.durationMs != null && track!.durationMs! > 0
          ? Duration(milliseconds: track.durationMs!.toInt())
          : Duration.zero,
      clearError: true,
      forceWidgetSync: true,
    );
    _updateAudioServicePlaybackState(overridePosition: Duration.zero);
    _beginQueueSync();
    try {
      await _player.seek(Duration.zero, index: nextIdx);
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'next failed: $e\n$st');
      _reportError(_formatPlayerError(e));
      return;
    } finally {
      _endQueueSync(syncIfNeeded: false);
    }
    if (!_player.playing) {
      await _applyEffectiveVolume();
      _firePlay();
    }
    final resolvedDur =
        (_player.duration != null && _player.duration! > Duration.zero)
            ? _player.duration
            : null;
    _emitCurrentMediaItem(track, resolvedDuration: resolvedDur);
    _updateAudioServicePlaybackState(overridePosition: Duration.zero);
    _updateState(
      position: Duration.zero,
      duration: resolvedDur,
    );
  }

  Future<void> previous() async {
    if (_isDisposed) return;
    if (_player.position.inSeconds > 3) {
      await seek(Duration.zero);
      return;
    }
    final prevIdx = _queueManager.getPreviousIndex();
    if (prevIdx == null) {
      await seek(Duration.zero);
      return;
    }
    _recordedPlayForCurrentTrack = false;
    _queueManager.jumpToIndex(prevIdx);
    final track = _queueManager.currentTrack;
    _lastEmittedIndex = prevIdx;
    _lastEmittedTrackId = track?.id.toInt();
    _emitCurrentMediaItem(track);
    _updateState(
      currentTrack: track,
      currentIndex: prevIdx,
      position: Duration.zero,
      duration: track?.durationMs != null && track!.durationMs! > 0
          ? Duration(milliseconds: track.durationMs!.toInt())
          : Duration.zero,
      clearError: true,
      forceWidgetSync: true,
    );
    _updateAudioServicePlaybackState(overridePosition: Duration.zero);
    _beginQueueSync();
    try {
      await _player.seek(Duration.zero, index: prevIdx);
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'previous failed: $e\n$st');
      _reportError(_formatPlayerError(e));
      return;
    } finally {
      _endQueueSync(syncIfNeeded: false);
    }
    if (!_player.playing) {
      await _applyEffectiveVolume();
      _firePlay();
    }
    final resolvedDur =
        (_player.duration != null && _player.duration! > Duration.zero)
            ? _player.duration
            : null;
    _emitCurrentMediaItem(track, resolvedDuration: resolvedDur);
    _updateAudioServicePlaybackState(overridePosition: Duration.zero);
    _updateState(
      position: Duration.zero,
      duration: resolvedDur,
    );
  }

  Future<void> jumpToIndex(int index) async {
    if (_isDisposed) return;
    if (!_queueManager.jumpToIndex(index)) return;
    _recordedPlayForCurrentTrack = false;
    final track = _queueManager.currentTrack;
    _lastEmittedIndex = index;
    _lastEmittedTrackId = track?.id.toInt();
    _emitCurrentMediaItem(track);
    _updateState(
      currentTrack: track,
      currentIndex: index,
      position: Duration.zero,
      duration: track?.durationMs != null && track!.durationMs! > 0
          ? Duration(milliseconds: track.durationMs!.toInt())
          : Duration.zero,
      clearError: true,
      forceWidgetSync: true,
    );
    _updateAudioServicePlaybackState(overridePosition: Duration.zero);
    _beginQueueSync();
    try {
      await _player.seek(Duration.zero, index: index);
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'jumpToIndex failed: $e\n$st');
      _reportError(_formatPlayerError(e));
      return;
    } finally {
      _endQueueSync(syncIfNeeded: false);
    }
    if (!_player.playing) {
      await _applyEffectiveVolume();
      _firePlay();
    }
    final resolvedDur =
        (_player.duration != null && _player.duration! > Duration.zero)
            ? _player.duration
            : null;
    _emitCurrentMediaItem(track, resolvedDuration: resolvedDur);
    _updateAudioServicePlaybackState(overridePosition: Duration.zero);
    _updateState(
      position: Duration.zero,
      duration: resolvedDur,
    );
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    final enabled = shuffleMode == AudioServiceShuffleMode.all ||
        shuffleMode == AudioServiceShuffleMode.group;
    await setQueueShuffleMode(enabled);
  }

  Future<void> setQueueShuffleMode(bool enabled) async {
    if (_isDisposed || _queueManager.isShuffleEnabled == enabled) return;
    _queueManager.setShuffleMode(enabled);

    final effective = _queueManager.effectiveQueue;
    if (effective.isEmpty) {
      _updateAudioServicePlaybackState();
      _updateState();
      return;
    }

    await _resyncPlayerPreservingPlayback();
    _syncAudioServiceQueue();
    _updateAudioServicePlaybackState();
    _updateState();
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    final mode = switch (repeatMode) {
      AudioServiceRepeatMode.none => RepeatMode.off,
      AudioServiceRepeatMode.one => RepeatMode.one,
      AudioServiceRepeatMode.all => RepeatMode.all,
      AudioServiceRepeatMode.group => RepeatMode.all,
    };
    await setQueueRepeatMode(mode);
  }

  Future<void> _applyLoopMode() async {
    final loopMode = switch (_queueManager.repeatMode) {
      RepeatMode.off => LoopMode.off,
      RepeatMode.all => LoopMode.all,
      RepeatMode.one => LoopMode.one,
    };
    try {
      await _player.setLoopMode(loopMode);
    } catch (e) {
      appLog('SoneaAudioHandler', 'setLoopMode failed: $e');
    }
  }

  Future<void> setQueueRepeatMode(RepeatMode mode) async {
    if (_isDisposed) return;
    _queueManager.setRepeatMode(mode);
    await _applyLoopMode();
    _updateAudioServicePlaybackState();
    _updateState();
  }

  Future<void> setVolume(double volume) async {
    if (_isDisposed) return;
    _userVolume = volume.clamp(0.0, 1.0);
    if (_userVolume > 0 && _isMuted) {
      _isMuted = false;
    }
    await _applyEffectiveVolume();
    _updateState();
  }

  Future<void> setMuted(bool muted) async {
    if (_isDisposed || _isMuted == muted) return;
    _isMuted = muted;
    await _applyEffectiveVolume();
    _updateState();
  }

  Future<void> setReplayGainMultiplier(double multiplier) async {
    if (_isDisposed) return;
    _replayGainMultiplier = multiplier.clamp(0.05, 2.0);
    await _applyEffectiveVolume();
  }

  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    await _interruptionSubscription?.cancel();
    await _noisySubscription?.cancel();
    await _playerStateSubscription?.cancel();
    await _positionSubscription?.cancel();
    await _bufferedSubscription?.cancel();
    await _durationSubscription?.cancel();
    await _speedSubscription?.cancel();
    await _currentIndexSubscription?.cancel();
    await _sequenceStateSubscription?.cancel();
    await _playbackEventSubscription?.cancel();
    await _errorSubscription?.cancel();
    await _player.dispose();
    await _stateController.close();
  }
}
