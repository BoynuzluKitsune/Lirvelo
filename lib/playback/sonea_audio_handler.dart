import 'dart:async';
import 'dart:io';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:sonea/core/app_logger.dart';
import 'package:sonea/playback/playback_backend.dart';
import 'package:sonea/playback/queue_manager.dart';
import 'package:sonea/playback/widget_payload.dart';
import 'package:sonea/src/rust/api/library.dart' as rust;

const _widgetBridgeChannel = MethodChannel('com.sonea.app/widgets');

class SoneaAudioHandler extends BaseAudioHandler with SeekHandler {
  SoneaAudioHandler() {
    _init();
  }

  final AudioPlayer _player = AudioPlayer();
  final QueueManager _queueManager = QueueManager();
  final _stateController = StreamController<PlaybackStateData>.broadcast();

  StreamSubscription<AudioInterruptionEvent>? _interruptionSubscription;
  StreamSubscription<void>? _noisySubscription;
  StreamSubscription<PlayerState>? _playerStateSubscription;
  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<Duration>? _bufferedSubscription;
  StreamSubscription<Duration?>? _durationSubscription;
  StreamSubscription<int?>? _currentIndexSubscription;
  StreamSubscription<PlaybackEvent>? _playbackEventSubscription;
  StreamSubscription<double>? _speedSubscription;

  double _userVolume = 1.0;
  double _replayGainMultiplier = 1.0;
  bool _isMuted = false;
  bool _ducked = false;
  bool _pauseOnNoisy = true;
  bool _duckOnInterruption = true;
  bool _autoContinue = true;
  bool _playOnInterruptionEnd = false;
  bool _recordedPlayForCurrentTrack = false;
  bool _isSyncingQueue = false;
  bool _isHandlingCompletion = false;
  bool _isDisposed = false;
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
    if (pauseOnNoisy != null) _pauseOnNoisy = pauseOnNoisy;
    if (duckOnInterruption != null) _duckOnInterruption = duckOnInterruption;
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
        final loading =
            playerState.processingState == ProcessingState.loading ||
                playerState.processingState == ProcessingState.buffering;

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
      },
      onError: (Object error, StackTrace st) {
        appLog('SoneaAudioHandler', 'playerStateStream error: $error\n$st');
      },
    );

    _positionSubscription = _player.positionStream.listen(
      (position) {
        if (_isDisposed) return;
        _updateState(position: position, isPositionTick: true);
        _checkPlayStats(position);
      },
      onError: (Object _) {},
    );

    _bufferedSubscription = _player.bufferedPositionStream.listen(
      (buffered) {
        if (_isDisposed) return;
        _updateState(bufferedPosition: buffered, isPositionTick: true);
        if ((buffered - _lastNotifBuffered).abs() >=
                const Duration(seconds: 2) ||
            (_player.duration != null && buffered >= _player.duration!)) {
          _lastNotifBuffered = buffered;
          _updateAudioServicePlaybackState();
        }
      },
      onError: (Object _) {},
    );

    _durationSubscription = _player.durationStream.listen(
      (duration) {
        if (_isDisposed || duration == null || duration <= Duration.zero) {
          return;
        }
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
      (index) {
        if (_isDisposed || _isSyncingQueue) return;
        if (index != null &&
            index >= 0 &&
            index < _queueManager.effectiveQueue.length) {
          _queueManager.jumpToIndex(index);
          _recordedPlayForCurrentTrack = false;
          final track = _queueManager.currentTrack;
          final resolvedDur = (_player.duration != null &&
                  _player.duration! > Duration.zero &&
                  track?.id.toString() != mediaItem.value?.id)
              ? null
              : _player.duration;
          _emitCurrentMediaItem(track, resolvedDuration: resolvedDur);
          _updateState(
            currentTrack: track,
            currentIndex: index,
            position: _player.position,
            duration: track?.durationMs != null && track!.durationMs! > 0
                ? Duration(milliseconds: track.durationMs!.toInt())
                : Duration.zero,
            clearError: true,
          );
          _updateAudioServicePlaybackState();
        }
      },
      onError: (Object _) {},
    );

    _playbackEventSubscription = _player.playbackEventStream.listen(
      (_) {
        if (_isDisposed) return;
        _updateAudioServicePlaybackState();
      },
      onError: (Object error, StackTrace st) {
        appLog('SoneaAudioHandler', 'Playback stream error: $error\n$st');
        _reportError(_formatPlayerError(error));
      },
    );
  }

  Future<void> _initAudioSession() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());

      _interruptionSubscription =
          session.interruptionEventStream.listen((event) {
        if (_isDisposed) return;
        if (event.begin) {
          switch (event.type) {
            case AudioInterruptionType.duck:
              if (_duckOnInterruption) {
                _ducked = true;
                unawaited(_applyEffectiveVolume());
              } else if (_player.playing) {
                _playOnInterruptionEnd = true;
                unawaited(pause());
              }
              break;
            case AudioInterruptionType.pause:
            case AudioInterruptionType.unknown:
              if (_player.playing) {
                _playOnInterruptionEnd = true;
                unawaited(pause());
              }
              break;
          }
        } else {
          switch (event.type) {
            case AudioInterruptionType.duck:
              if (_ducked) {
                _ducked = false;
                unawaited(_applyEffectiveVolume());
              }
              if (_playOnInterruptionEnd) {
                _playOnInterruptionEnd = false;
                unawaited(play());
              }
              break;
            case AudioInterruptionType.pause:
              if (_playOnInterruptionEnd) {
                _playOnInterruptionEnd = false;
                unawaited(play());
              }
              break;
            case AudioInterruptionType.unknown:
              _playOnInterruptionEnd = false;
              break;
          }
        }
      });

      _noisySubscription = session.becomingNoisyEventStream.listen((_) {
        if (_isDisposed) return;
        if (_pauseOnNoisy) {
          unawaited(pause());
        }
      });
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'AudioSession init failed: $e\n$st');
    }
  }

  Future<void> _handlePlaybackCompleted() async {
    if (_isHandlingCompletion || _isDisposed) return;
    _isHandlingCompletion = true;
    try {
      final mode = _queueManager.repeatMode;
      if (mode == RepeatMode.one) {
        await _player.seek(Duration.zero);
        await _player.play();
        _updateAudioServicePlaybackState(overridePosition: Duration.zero);
        _updateState(position: Duration.zero);
        return;
      }
      if (mode == RepeatMode.all && _queueManager.effectiveQueue.isNotEmpty) {
        await jumpToIndex(0);
        return;
      }

      if (_autoContinue) {
        final nextBatch = await _loadAutoContinueBatch();
        if (nextBatch.isNotEmpty && !_isDisposed) {
          final firstNewIndex = _queueManager.effectiveQueue.length;
          _queueManager.addAllToQueue(nextBatch);

          _isSyncingQueue = true;
          try {
            await _player.addAudioSources(
              nextBatch.map(_trackToAudioSource).toList(growable: false),
            );
          } catch (e, st) {
            appLog('SoneaAudioHandler', 'autoContinue addSources failed: $e\n$st');
            await _resyncPlayerPreservingPlayback();
          } finally {
            _isSyncingQueue = false;
          }

          _syncAudioServiceQueue();
          _recordedPlayForCurrentTrack = false;
          _queueManager.jumpToIndex(firstNewIndex);
          final nextTrack = _queueManager.currentTrack;
          _emitCurrentMediaItem(nextTrack);
          await _player.seek(Duration.zero, index: firstNewIndex);
          await _applyEffectiveVolume();
          await _player.play();
          _updateState(
            currentTrack: nextTrack,
            currentIndex: firstNewIndex,
            position: Duration.zero,
            duration: nextTrack?.durationMs != null && nextTrack!.durationMs! > 0
                ? Duration(milliseconds: nextTrack.durationMs!.toInt())
                : Duration.zero,
            isLoading: false,
            clearError: true,
          );
          _updateAudioServicePlaybackState(overridePosition: Duration.zero);
          return;
        }
      }

      // Clean stop when RepeatMode.off and autoContinue == false (or no tracks).
      try {
        await _player.pause();
        if (_queueManager.effectiveQueue.isNotEmpty) {
          await _player.seek(Duration.zero, index: _queueManager.currentIndex);
        }
      } catch (e) {
        appLog('SoneaAudioHandler', 'clean stop pause/seek failed: $e');
      }
      _updateAudioServicePlaybackState(overridePosition: Duration.zero);
      _updateState(
        position: Duration.zero,
        isLoading: false,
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

      return selectAutoContinueTracks(
        libraryTracks: candidates,
        excludeTrackIds: excludeIds,
        lastPlayedTrackId: lastTrackId,
        maxCount: 25,
      );
    } catch (e, st) {
      appLog('SoneaAudioHandler', '_loadAutoContinueBatch failed: $e\n$st');
      return const [];
    }
  }

  Future<void> _applyEffectiveVolume() async {
    if (_isDisposed) return;
    final duckFactor = _ducked ? 0.25 : 1.0;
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

  void _updateState({
    rust.Track? currentTrack,
    bool clearCurrentTrack = false,
    Duration? position,
    Duration? duration,
    Duration? bufferedPosition,
    int? currentIndex,
    bool? isLoading,
    String? errorMessage,
    bool clearError = false,
    bool isPositionTick = false,
    bool forceWidgetSync = false,
  }) {
    if (_isDisposed || _stateController.isClosed) return;
    final resolvedTrack = clearCurrentTrack
        ? null
        : (currentTrack ?? _queueManager.currentTrack);
    final playing = _isEffectivelyPlaying;
    final prevPlaying = _currentState.isPlaying;
    final prevTrackId = _currentState.currentTrack?.id;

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
        resolvedTrack?.id != prevTrackId) {
      _pushBackgroundWidgetUpdateIfNeeded(
        _currentState,
        force: forceWidgetSync || (prevPlaying && !playing),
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

  void _updateAudioServicePlaybackState({Duration? overridePosition}) {
    if (_isDisposed) return;
    final playing = _isEffectivelyPlaying;
    final processingState = _player.processingState;
    final effectiveQueue = _queueManager.effectiveQueue;
    final safeQueueIdx = effectiveQueue.isEmpty
        ? null
        : _queueManager.currentIndex.clamp(0, effectiveQueue.length - 1);

    // When completed and stopped, report ready at 0:00 so notification remains interactive.
    final mappedProcessingState = (processingState == ProcessingState.completed &&
            !playing)
        ? AudioProcessingState.ready
        : (const {
              ProcessingState.idle: AudioProcessingState.idle,
              ProcessingState.loading: AudioProcessingState.loading,
              ProcessingState.buffering: AudioProcessingState.buffering,
              ProcessingState.ready: AudioProcessingState.ready,
              ProcessingState.completed: AudioProcessingState.completed,
            }[processingState] ??
            AudioProcessingState.idle);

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
      _updateAudioServicePlaybackState(overridePosition: Duration.zero);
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

    _isSyncingQueue = true;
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

      final current = _queueManager.currentTrack;
      final playerDur = (_player.duration != null &&
              _player.duration! > Duration.zero)
          ? _player.duration
          : null;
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
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'setQueue failed: $e\n$st');
      _reportError(_formatPlayerError(e));
      _updateAudioServicePlaybackState();
    } finally {
      _isSyncingQueue = false;
    }
  }

  @override
  Future<void> play() async {
    if (_isDisposed) return;
    _playOnInterruptionEnd = false;
    try {
      if (_player.processingState == ProcessingState.completed) {
        await _player.seek(Duration.zero, index: _queueManager.currentIndex);
      }
      await _applyEffectiveVolume();
      await _player.play();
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
    _playOnInterruptionEnd = false;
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
    _playOnInterruptionEnd = false;
    try {
      await _player.stop();
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'stop failed: $e\n$st');
    }
    _updateAudioServicePlaybackState(overridePosition: Duration.zero);
    _updateState(isLoading: false, forceWidgetSync: true);
    await super.stop();
  }

  @override
  Future<void> onTaskRemoved() async {
    await pause();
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
    _isSyncingQueue = true;
    try {
      await _player.moveAudioSource(oldIndex, newIndex);
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'moveAudioSource failed: $e\n$st');
      await _resyncPlayerPreservingPlayback();
    } finally {
      _isSyncingQueue = false;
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
      _updateAudioServicePlaybackState(overridePosition: Duration.zero);
      _updateState(
        clearCurrentTrack: true,
        currentIndex: 0,
        position: Duration.zero,
        duration: Duration.zero,
        forceWidgetSync: true,
      );
      return;
    }

    _isSyncingQueue = true;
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
      _isSyncingQueue = false;
    }

    _syncAudioServiceQueue();
    _updateAudioServicePlaybackState();
    _updateState();
  }

  Future<void> _resyncPlayerPreservingPlayback() async {
    if (_isDisposed) return;
    final effective = _queueManager.effectiveQueue;
    if (effective.isEmpty) return;

    final wasPlaying = _isEffectivelyPlaying;
    final currentPos = _player.position;
    final targetIdx = _queueManager.currentIndex;
    final sources = effective.map(_trackToAudioSource).toList(growable: false);

    _isSyncingQueue = true;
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
      if (wasPlaying) {
        await _player.play();
      }
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'resync failed: $e\n$st');
      _reportError(_formatPlayerError(e));
    } finally {
      _isSyncingQueue = false;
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
    _emitCurrentMediaItem(track);
    _updateState(
      currentTrack: track,
      currentIndex: nextIdx,
      position: Duration.zero,
      duration: track?.durationMs != null && track!.durationMs! > 0
          ? Duration(milliseconds: track.durationMs!.toInt())
          : Duration.zero,
      clearError: true,
    );
    try {
      await _player.seek(Duration.zero, index: nextIdx);
      if (!_player.playing) {
        await _player.play();
      }
      _updateAudioServicePlaybackState(overridePosition: Duration.zero);
      _updateState(position: Duration.zero);
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'next failed: $e\n$st');
      _reportError(_formatPlayerError(e));
    }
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
    _emitCurrentMediaItem(track);
    _updateState(
      currentTrack: track,
      currentIndex: prevIdx,
      position: Duration.zero,
      duration: track?.durationMs != null && track!.durationMs! > 0
          ? Duration(milliseconds: track.durationMs!.toInt())
          : Duration.zero,
      clearError: true,
    );
    try {
      await _player.seek(Duration.zero, index: prevIdx);
      if (!_player.playing) {
        await _player.play();
      }
      _updateAudioServicePlaybackState(overridePosition: Duration.zero);
      _updateState(position: Duration.zero);
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'previous failed: $e\n$st');
      _reportError(_formatPlayerError(e));
    }
  }

  Future<void> jumpToIndex(int index) async {
    if (_isDisposed) return;
    if (!_queueManager.jumpToIndex(index)) return;
    _recordedPlayForCurrentTrack = false;
    final track = _queueManager.currentTrack;
    _emitCurrentMediaItem(track);
    _updateState(
      currentTrack: track,
      currentIndex: index,
      position: Duration.zero,
      duration: track?.durationMs != null && track!.durationMs! > 0
          ? Duration(milliseconds: track.durationMs!.toInt())
          : Duration.zero,
      clearError: true,
    );
    try {
      await _player.seek(Duration.zero, index: index);
      if (!_player.playing) {
        await _player.play();
      }
      _updateAudioServicePlaybackState(overridePosition: Duration.zero);
      _updateState(position: Duration.zero);
    } catch (e, st) {
      appLog('SoneaAudioHandler', 'jumpToIndex failed: $e\n$st');
      _reportError(_formatPlayerError(e));
    }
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
    await _playbackEventSubscription?.cancel();
    await _player.dispose();
    await _stateController.close();
  }
}
