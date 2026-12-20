part of 'lirvelo_audio_handler.dart';

extension _HandlerMediaSession on LirveloAudioHandler {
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
      isShuffleEnabled: _visibleShuffle,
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
        force:
            forceWidgetSync ||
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
    _lastWidgetProgressPermille = -1;
    _lastWidgetProgressSec = -1;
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

  void _pushWidgetProgressIfNeeded(
    Duration position,
    Duration duration, {
    bool immediate = false,
  }) {
    if (_isDisposed || !_supportsWidgetProgress || !_widgetProgressActive) {
      return;
    }
    final posMs = position.inMilliseconds < 0 ? 0 : position.inMilliseconds;
    final durMs = duration.inMilliseconds < 0 ? 0 : duration.inMilliseconds;
    final permille = durMs <= 0
        ? 0
        : (posMs >= durMs ? 1000 : ((posMs * 1000) ~/ durMs).clamp(0, 1000));
    final sec = posMs ~/ 1000;

    if (!immediate) {
      if (!_isEffectivelyPlaying) return;
      final now = DateTime.now();
      if (now.difference(_lastWidgetProgressPushAt) <
          const Duration(milliseconds: 1000)) {
        return;
      }
      if (permille == _lastWidgetProgressPermille &&
          sec == _lastWidgetProgressSec) {
        return;
      }
      _lastWidgetProgressPushAt = now;
    } else {
      _lastWidgetProgressPushAt = DateTime.now();
    }

    _lastWidgetProgressPermille = permille;
    _lastWidgetProgressSec = sec;

    try {
      unawaited(
        _widgetBridgeChannel
            .invokeMethod<void>('updateWidgetProgress', <String, Object>{
              'positionMs': posMs,
              'durationMs': durMs,
            })
            .catchError((Object _) {
              // Ignored in unit tests or before widget bridge attaches.
            }),
      );
    } catch (_) {
      // Ignored in unit tests or platforms without widget bridge.
    }
  }

  (int, int) _computeMediaSessionWindow(int totalLength, int currentIndex) {
    if (totalLength <= 0) return (0, 0);
    if (totalLength <= LirveloAudioHandler.mediaSessionQueueWindowMax) return (0, totalLength);
    final safeCurrent = currentIndex.clamp(0, totalLength - 1);
    var start = safeCurrent - (LirveloAudioHandler.mediaSessionQueueWindowMax ~/ 2);
    if (start < 0) start = 0;
    var end = start + LirveloAudioHandler.mediaSessionQueueWindowMax;
    if (end > totalLength) {
      end = totalLength;
      start = end - LirveloAudioHandler.mediaSessionQueueWindowMax;
    }
    return (start, end);
  }

  bool _needsMediaSessionWindowUpdate(int totalLength, int currentIndex) {
    if (totalLength <= 0) {
      return _mediaSessionWindowStart != 0 || _mediaSessionWindowEnd != 0;
    }
    final windowLen = _mediaSessionWindowEnd - _mediaSessionWindowStart;
    if (windowLen <= 0 || _mediaSessionWindowEnd > totalLength) {
      return true;
    }
    if (totalLength <= LirveloAudioHandler.mediaSessionQueueWindowMax) {
      return _mediaSessionWindowStart != 0 ||
          _mediaSessionWindowEnd != totalLength;
    }
    final safeCurrent = currentIndex.clamp(0, totalLength - 1);
    if (safeCurrent < _mediaSessionWindowStart ||
        safeCurrent >= _mediaSessionWindowEnd) {
      return true;
    }
    if (safeCurrent - _mediaSessionWindowStart <
            LirveloAudioHandler._mediaSessionWindowEdgeMargin &&
        _mediaSessionWindowStart > 0) {
      return true;
    }
    if ((_mediaSessionWindowEnd - 1 - safeCurrent) <
            LirveloAudioHandler._mediaSessionWindowEdgeMargin &&
        _mediaSessionWindowEnd < totalLength) {
      return true;
    }
    return false;
  }

  void _syncAudioServiceQueue({bool force = true}) {
    if (_isDisposed) return;
    final effective = _queueManager.effectiveQueue;
    if (effective.isEmpty) {
      _mediaSessionWindowStart = 0;
      _mediaSessionWindowEnd = 0;
      _mediaSessionWindowTrackIds = const [];
      queue.add(const []);
      return;
    }
    final safeCurrent = _queueManager.currentIndex.clamp(
      0,
      effective.length - 1,
    );
    if (!force &&
        !_needsMediaSessionWindowUpdate(effective.length, safeCurrent)) {
      return;
    }
    final (start, end) = _computeMediaSessionWindow(
      effective.length,
      safeCurrent,
    );
    _mediaSessionWindowStart = start;
    _mediaSessionWindowEnd = end;
    final trackIds = <int>[];
    final windowItems = <MediaItem>[];
    for (var i = start; i < end; i++) {
      final track = effective[i];
      trackIds.add(track.id.toInt());
      windowItems.add(_trackToMediaItem(track));
    }
    _mediaSessionWindowTrackIds = List<int>.unmodifiable(trackIds);
    queue.add(windowItems);
  }

  int? _windowIndexForRealIndex(int realIndex) {
    final totalLength = _queueManager.length;
    if (totalLength == 0) return null;
    final safeReal = realIndex.clamp(0, totalLength - 1);
    if (_needsMediaSessionWindowUpdate(totalLength, safeReal)) {
      _syncAudioServiceQueue(force: true);
    }
    final windowLen = _mediaSessionWindowEnd - _mediaSessionWindowStart;
    if (windowLen <= 0) return null;
    return (safeReal - _mediaSessionWindowStart).clamp(0, windowLen - 1);
  }

  int? _resolveRealIndexFromWindowIndex(int windowIndex) {
    final windowLen = _mediaSessionWindowEnd - _mediaSessionWindowStart;
    if (windowIndex < 0 || windowIndex >= windowLen) return null;
    final realIndex = _mediaSessionWindowStart + windowIndex;
    final effective = _queueManager.effectiveQueue;
    if (realIndex < 0 || realIndex >= effective.length) return null;
    if (windowIndex >= _mediaSessionWindowTrackIds.length ||
        effective[realIndex].id.toInt() !=
            _mediaSessionWindowTrackIds[windowIndex]) {
      return null;
    }
    return realIndex;
  }

  void _emitCurrentMediaItem(rust.Track? track, {Duration? resolvedDuration}) {
    if (_isDisposed) return;
    if (track == null) {
      if (kDebugMode) PlaybackDebug.mediaItems++;
      mediaItem.add(null);
      return;
    }
    if (kDebugMode) PlaybackDebug.mediaItems++;
    mediaItem.add(_trackToMediaItem(track, overrideDuration: resolvedDuration));
  }

  void _updateAudioServicePlaybackState({
    Duration? overridePosition,
    bool? overridePlaying,
    bool allowIdle = false,
  }) {
    if (_isDisposed) return;
    final playing = overridePlaying ?? _isEffectivelyPlaying;
    final processingState = _player.processingState;
    final queueLength = _queueManager.length;
    final safeQueueIdx = _windowIndexForRealIndex(_queueManager.currentIndex);

    // Never report AudioProcessingState.idle while a queue is active unless
    // explicitly stopped — otherwise audio_service invokes
    // AudioService._stop() which tears down foreground service & WakeLock mid-transition.
    final AudioProcessingState mappedProcessingState;
    if (processingState == ProcessingState.completed && !playing) {
      mappedProcessingState = AudioProcessingState.ready;
    } else if (processingState == ProcessingState.idle &&
        !allowIdle &&
        queueLength > 0) {
      mappedProcessingState = (_isSyncingQueue || _isHandlingCompletion)
          ? AudioProcessingState.loading
          : AudioProcessingState.ready;
    } else {
      mappedProcessingState =
          const {
            ProcessingState.idle: AudioProcessingState.idle,
            ProcessingState.loading: AudioProcessingState.loading,
            ProcessingState.buffering: AudioProcessingState.buffering,
            ProcessingState.ready: AudioProcessingState.ready,
            ProcessingState.completed: AudioProcessingState.completed,
          }[processingState] ??
          AudioProcessingState.idle;
    }

    if (kDebugMode) PlaybackDebug.playbackStates++;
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
        shuffleMode: _visibleShuffle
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

  MediaItem _trackToMediaItem(rust.Track track, {Duration? overrideDuration}) {
    Uri? artUri;
    final rawCover = track.coverPath?.trim();
    if (rawCover != null && rawCover.isNotEmpty) {
      try {
        artUri = Uri.file(rawCover);
      } catch (e) {
        appLog('LirveloAudioHandler', 'cover Uri.file failed', e);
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
      title: track.title.trim().isNotEmpty
          ? track.title.trim()
          : 'Unknown Track',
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
    if (isExternalContent(track)) {
      // Provider paths must never select a network playlist decoder.
      return ProgressiveAudioSource(Uri.parse(track.path), tag: _trackToMediaItem(track));
    }
    return AudioSource.uri(Uri.file(track.path), tag: _trackToMediaItem(track));
  }
}
