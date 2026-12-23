library;

import 'dart:async';

import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:logging/logging.dart';
import 'package:media_kit/media_kit.dart';
import 'package:universal_platform/universal_platform.dart';
import 'src/set_property.dart';

/// An [AudioPlayerPlatform] which wraps `package:media_kit`'s [Player]
class MediaKitPlayer extends AudioPlayerPlatform {
  static const kErrorCode = 1;

  /// `package:media_kit`'s [Player]
  late final Player _player;

  /// The subscriptions that have to be disposed
  late final List<StreamSubscription> _streamSubscriptions;

  final _readyCompleter = Completer<void>();

  /// Completes when the player is ready
  static const windowsAudioOptions = {
    'gapless-audio': 'yes',
    'audio-stream-silence': 'yes',
  };

  late final Future<void> _configured = _configure();
  Future<void> ready() => _configured;

  Future<void> _configure() async {
    await _readyCompleter.future;
    if (UniversalPlatform.isWindows) {
      for (final option in windowsAudioOptions.entries) {
        await setProperty(_player, option.key, option.value);
      }
    }
  }

  double _boost = 0;
  Future<void> setReplayGainBoost(double db) async {
    if (_boost == db) return;
    await setProperty(_player, 'volume-gain', db.toString());
    _boost = db;
  }

  static final _logger = Logger('MediaKitPlayer');

  final _eventController = StreamController<PlaybackEventMessage>.broadcast();
  final _dataController = StreamController<PlayerDataMessage>.broadcast();

  ProcessingStateMessage _processingState = ProcessingStateMessage.idle;
  Duration _bufferedPosition = Duration.zero;
  Duration _position = Duration.zero;
  Duration? _duration;
  bool _playing = false;
  bool _mediaOpened = false;
  int? _errorCode;
  String? _errorMessage;
  Completer<Duration?>? _loadCompleter;

  /// The index that's currently playing
  int _currentIndex = 0;
  int _mutatingPlaylist = 0;
  Future<void> _nativeTail = Future.value();
  int _transitionGeneration = 0;
  int _sourceGeneration = 0;
  int? _requestedIndex;
  Completer<void>? _jumpAck;
  bool _released = false;
  // Both attempts must finish before the Windows handler's seek timeout.
  Duration jumpAckTimeout = UniversalPlatform.isWindows
      ? const Duration(milliseconds: 750)
      : const Duration(seconds: 10);

  // mpv returns a filesystem path. Decode file URIs only, never literal
  // percent signs or '#' in a Windows filename.
  static String normalizedPath(String value) {
    var path = value;
    if (value.toLowerCase().startsWith('file:')) {
      final uri = Uri.parse(value);
      final windows =
          uri.host.isNotEmpty || RegExp(r'^/[a-zA-Z]:/').hasMatch(uri.path);
      path = uri.toFilePath(windows: windows);
    }
    final win = RegExp(r'^[a-zA-Z]:[\\/]|^[\\/]{2}').hasMatch(path);
    if (!win) return path;
    return Uri.file(path, windows: true)
        .normalizePath()
        .toFilePath(windows: true)
        .toLowerCase();
  }

  Stream<int> get playlistIndices =>
      _player.stream.playlist.map((p) => p.index);

  Future<bool> matchesPlayingTrack(int index, String expectedPath) async {
    if (_released || !_mediaOpened || _mutatingPlaylist > 0) return false;
    final generation = _transitionGeneration;
    if (await playingIndex(_player) != index || _released) return false;
    final path = await playingPath(_player);
    if (_released ||
        path.isEmpty ||
        normalizedPath(path) != normalizedPath(expectedPath)) {
      return false;
    }
    // Never combine an index from one file with the path of the next.
    return await playingIndex(_player) == index &&
        !_released &&
        generation == _transitionGeneration &&
        _mutatingPlaylist == 0;
  }

  Future<bool> _isNativeConfirmed(int index) async {
    final list = _player.state.playlist;
    if (index < 0 || index >= list.medias.length || list.index != index) {
      return false;
    }
    return matchesPlayingTrack(index, list.medias[index].uri);
  }

  Future<void> refreshPlayingIndex() => _onPlaylist(_player.state.playlist);

  bool get _acceptEvents =>
      !_released &&
      _mediaOpened &&
      _requestedIndex == null &&
      _mutatingPlaylist == 0 &&
      _player.state.playlist.index == _currentIndex &&
      _currentMedia != null;

  Future<void> _serialize(Future<void> Function() action) {
    final operation = _nativeTail.then((_) async {
      if (!_released) await action();
    });
    // A failed operation must not poison the next user's request.
    _nativeTail = operation.catchError((Object _) {});
    return operation;
  }

  int _beginTransition() {
    final ack = _jumpAck;
    if (ack != null && !ack.isCompleted) ack.complete();
    _jumpAck = null;
    _setPosition = null;
    final pending = _loadCompleter;
    if (pending != null && !pending.isCompleted) pending.complete(null);
    return ++_transitionGeneration;
  }

  Future<void> _onPlaylist(Playlist snapshot) async {
    if (_released || !_mediaOpened || _mutatingPlaylist > 0) return;
    final index = snapshot.index;
    if (index < 0 ||
        index >= snapshot.medias.length ||
        (_requestedIndex != null && index != _requestedIndex)) {
      return;
    }
    final generation = _transitionGeneration;
    final bool confirmed;
    try {
      confirmed = await _isNativeConfirmed(index);
    } catch (error) {
      if (!_released) _logger.warning('Cannot verify playing index', error);
      return;
    }
    if (generation != _transitionGeneration ||
        _mutatingPlaylist > 0 ||
        !confirmed ||
        _player.state.playlist.index != index ||
        snapshot.medias[index].uri != _currentMedia?.uri) {
      return;
    }
    final ack = _jumpAck;
    if (ack != null && !ack.isCompleted) ack.complete();
    if (_requestedIndex != null || index == _currentIndex) return;
    // Native gapless advance, including repeat wrap-around.
    _currentIndex = index;
    _bufferedPosition = _position = Duration.zero;
    _setPosition = null;
    _duration = _currentMedia?.extras?['overrideDuration'];
    _updatePlaybackEvent();
  }

  /// [LoadRequest.initialPosition] or [seek] request before [Player.play] was called and/or finished loading.
  Duration? _setPosition;

  Media? get _currentMedia {
    final medias = _player.state.playlist.medias;
    final index = _player.state.playlist.index;
    if (medias.isEmpty || index < 0 || index >= medias.length) return null;
    return medias[index];
  }

  MediaKitPlayer(super.id, {Player? player}) {
    if (player != null) _readyCompleter.complete();
    _player = player ??
        Player(
            configuration: PlayerConfiguration(
          pitch: JustAudioMediaKit.pitch,
          protocolWhitelist: JustAudioMediaKit.protocolWhitelist,
          title: JustAudioMediaKit.title,
          bufferSize: JustAudioMediaKit.bufferSize,
          logLevel: JustAudioMediaKit.mpvLogLevel,
          ready: () => _readyCompleter.complete(),
        ));

    if (JustAudioMediaKit.prefetchPlaylist) {
      setProperty(_player, 'prefetch-playlist', 'yes');
    }

    _streamSubscriptions = [
      _player.stream.duration.listen((duration) {
        if (!_acceptEvents || duration != _player.state.duration) return;
        if (_currentMedia?.extras?['overrideDuration'] != null) return;

        if (_setPosition != null && duration.inSeconds > 0) {
          final pending = _setPosition!;
          final generation = _transitionGeneration;
          unawaited(_serialize(() async {
            if (generation == _transitionGeneration && _acceptEvents) {
              await _player.seek(pending);
            }
          }));
          _setPosition = null;
        }
        _updateDuration(duration);
        _updatePlaybackEvent();
      }),
      _player.stream.position.listen((position) {
        if (!_acceptEvents || position != _player.state.position) return;
        _position = position;
        final start = _currentMedia?.start;
        if (start != null) _position -= start;
        if (_position < Duration.zero) _position = Duration.zero;
        _updatePlaybackEvent();
      }),
      _player.stream.buffering.listen((isBuffering) {
        if (!_acceptEvents || isBuffering != _player.state.buffering) return;
        final start = _currentMedia?.start;
        if (!isBuffering && start != null && _bufferedPosition <= start) {
          // Not ready yet, will be triggered by _player.stream.buffer
          return;
        }
        if (_processingState == ProcessingStateMessage.loading) {
          if (!isBuffering && _mediaOpened) {
            _processingState = ProcessingStateMessage.ready;
            if (_loadCompleter?.isCompleted != true) {
              _loadCompleter?.complete(_duration);
            }
          }
        } else if (_processingState != ProcessingStateMessage.completed ||
            isBuffering) {
          _processingState = isBuffering
              ? ProcessingStateMessage.buffering
              : ProcessingStateMessage.ready;
          if (_duration == null) {
            _updateDuration(_player.state.duration);
          }
        }
        _errorCode = null;
        _errorMessage = null;
        _updatePlaybackEvent();
      }),
      _player.stream.buffer.listen((buffer) {
        if (!_acceptEvents || buffer != _player.state.buffer) return;
        _bufferedPosition = buffer;
        // Detect ready for clipping audio source
        final start = _currentMedia?.start;
        if (!_player.state.buffering &&
            _mediaOpened &&
            start != null &&
            _bufferedPosition > start) {
          _processingState = ProcessingStateMessage.ready;
          if (_loadCompleter?.isCompleted != true) {
            _loadCompleter?.complete(_duration);
          }
        }
        _updatePlaybackEvent();
      }),
      _player.stream.volume.listen((volume) {
        _dataController.add(PlayerDataMessage(volume: volume / 100.0));
      }),
      _player.stream.completed.listen((completed) {
        if (!_acceptEvents || completed != _player.state.completed) return;
        _bufferedPosition = _position = Duration.zero;
        if (completed &&
            // is at the end of the [Playlist]
            _currentIndex == _player.state.playlist.medias.length - 1 &&
            // is not looping (technically this shouldn't be fired if the player is looping)
            _player.state.playlistMode == PlaylistMode.none) {
          _processingState = ProcessingStateMessage.completed;
        }
        _errorCode = null;
        _errorMessage = null;

        _updatePlaybackEvent();
      }),
      _player.stream.error.listen((error) {
        if (_released) return;
        final errorUri = RegExp(r'Failed to open (.*)\.').firstMatch(error)?[1];
        if (errorUri == null || errorUri == _currentMedia?.uri) {
          _processingState = ProcessingStateMessage.idle;
          _errorCode = kErrorCode;
          _errorMessage = error;
          if (_loadCompleter != null && !_loadCompleter!.isCompleted) {
            _loadCompleter!.complete(_duration);
          }
          _updatePlaybackEvent();
        }
        _logger.severe('ERROR OCCURRED: $error');
      }),
      _player.stream.playlist.listen(_onPlaylist),
      _player.stream.playlistMode.listen((playlistMode) {
        _dataController.add(
            PlayerDataMessage(loopMode: _playlistModeToLoopMode(playlistMode)));
      }),
      _player.stream.pitch.listen((pitch) {
        _dataController.add(PlayerDataMessage(pitch: pitch));
      }),
      _player.stream.rate.listen((rate) {
        _dataController.add(PlayerDataMessage(speed: rate));
      }),
      _player.stream.log.listen((event) {
        // ignore: avoid_print
        print("MPV: [${event.level}] ${event.prefix}: ${event.text}");
      }),
    ];
  }

  void _updateDuration(Duration duration) {
    final start = _currentMedia?.start;
    final end = _currentMedia?.end;
    if (end != null) duration = end;
    if (start != null) duration -= start;
    _duration = duration;
  }

  PlaylistMode _loopModeToPlaylistMode(LoopModeMessage loopMode) {
    return switch (loopMode) {
      LoopModeMessage.off => PlaylistMode.none,
      LoopModeMessage.one => PlaylistMode.single,
      LoopModeMessage.all => PlaylistMode.loop,
    };
  }

  LoopModeMessage _playlistModeToLoopMode(PlaylistMode playlistMode) {
    return switch (playlistMode) {
      PlaylistMode.none => LoopModeMessage.off,
      PlaylistMode.single => LoopModeMessage.one,
      PlaylistMode.loop => LoopModeMessage.all,
    };
  }

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream =>
      _eventController.stream;

  @override
  Stream<PlayerDataMessage> get playerDataMessageStream =>
      _dataController.stream;

  /// Updates the playback event
  void _updatePlaybackEvent() {
    _eventController.add(PlaybackEventMessage(
      processingState: _processingState,
      updateTime: DateTime.now(),
      updatePosition: _position,
      bufferedPosition: _bufferedPosition,
      duration: _duration,
      icyMetadata: null,
      currentIndex: _currentIndex,
      androidAudioSessionId: null,
      errorCode: _errorCode,
      errorMessage: _errorMessage,
    ));
  }

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    final generation = _beginTransition();
    final source = ++_sourceGeneration;
    _requestedIndex = null;
    _mediaOpened = false;
    final completer = _loadCompleter = Completer<Duration?>();
    final index = _currentIndex = request.initialIndex ?? 0;
    _position = _bufferedPosition = Duration.zero;
    _duration = null;
    _processingState = ProcessingStateMessage.loading;
    _errorCode = null;
    _errorMessage = null;
    _updatePlaybackEvent();

    await _serialize(() async {
      // A subsequent seek still needs this source. Only a load replaces it.
      if (source != _sourceGeneration) return;
      final message = request.audioSourceMessage;
      final playable = message is ConcatenatingAudioSourceMessage
          ? Playlist(
              message.children.map(_convertAudioSourceIntoMediaKit).toList(),
              index: index)
          : _convertAudioSourceIntoMediaKit(message);
      final play = _playing;
      await _player.open(playable, play: play);
      if (_released || source != _sourceGeneration) return;
      _mediaOpened = true;
      if (play != _playing) {
        await (_playing ? _player.play() : _player.pause());
      }
      if (generation != _transitionGeneration) return;
      _position = request.initialPosition ?? Duration.zero;
      if (_position > Duration.zero) {
        final initial = _position + (_currentMedia?.start ?? Duration.zero);
        if (_player.state.duration > Duration.zero) {
          await _player.seek(initial);
          if (generation != _transitionGeneration) return;
        } else {
          _setPosition = initial;
        }
      }
      if (!_player.state.buffering && !completer.isCompleted) {
        _processingState = ProcessingStateMessage.ready;
        _updateDuration(_player.state.duration);
        completer.complete(_duration);
      }
      _updatePlaybackEvent();
    });
    final duration = await completer.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        if (generation != _transitionGeneration) return null;
        // just_audio also waits for a non-loading playback event.
        if (_processingState == ProcessingStateMessage.loading) {
          _processingState = ProcessingStateMessage.buffering;
          _updatePlaybackEvent();
        }
        return _duration;
      },
    );
    return LoadResponse(duration: duration);
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    _playing = true;
    if (_mediaOpened) {
      await _player.play();
    }
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    _playing = false;
    if (_mediaOpened) {
      await _player.pause();
    }
    return PauseResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) {
    return _player
        .setVolume(request.volume * 100.0)
        .then((value) => SetVolumeResponse());
  }

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) {
    return _player.setRate(request.speed).then((_) => SetSpeedResponse());
  }

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) =>
      _player.setPitch(request.pitch).then((_) => SetPitchResponse());

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async {
    await _player.setPlaylistMode(_loopModeToPlaylistMode(request.loopMode));
    return SetLoopModeResponse();
  }

  @override
  Future<SetShuffleModeResponse> setShuffleMode(
      SetShuffleModeRequest request) async {
    bool shuffling = request.shuffleMode != ShuffleModeMessage.none;
    await _player.setShuffle(shuffling);

    _dataController.add(PlayerDataMessage(
        shuffleMode:
            shuffling ? ShuffleModeMessage.all : ShuffleModeMessage.none));
    return SetShuffleModeResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    final generation = _beginTransition();
    // A position-only seek superseding a queued jump belongs to its target.
    final index = _requestedIndex = request.index ?? _requestedIndex;
    bool stale() => generation != _transitionGeneration;
    await _serialize(() async {
      if (stale()) return;
      try {
        if (index != null) {
          var confirmed = false;
          for (var attempt = 0; attempt < 2; attempt++) {
            final ack = _jumpAck = Completer<void>();
            await _player.jump(index);
            if (stale()) return;
            if (!_playing) await _player.pause();
            if (stale()) return;
            // jump() sets playlist-pos. The playing file changes later.
            if (await _isNativeConfirmed(index)) {
              confirmed = true;
              break;
            }
            if (stale()) return;
            await ack.future.timeout(jumpAckTimeout, onTimeout: () {});
            if (stale()) return;
            if (await _isNativeConfirmed(index)) {
              confirmed = true;
              break;
            }
            if (stale()) return;
          }
          if (stale()) return;
          if (!confirmed) {
            throw StateError('Native player failed to confirm index $index');
          }
          _currentIndex = index;
          _duration = _currentMedia?.extras?['overrideDuration'];
          _bufferedPosition = Duration.zero;
          _processingState = _player.state.buffering
              ? ProcessingStateMessage.buffering
              : ProcessingStateMessage.ready;
        }
        final position = request.position;
        if (_processingState == ProcessingStateMessage.loading) {
          _processingState = _player.state.buffering
              ? ProcessingStateMessage.buffering
              : ProcessingStateMessage.ready;
        }
        // Setting playlist-pos already starts a new file at zero. An extra
        // seek before mpv finishes opening the demuxer fails on Windows.
        if (position != null && (index == null || position != Duration.zero)) {
          final nativePosition =
              position + (_currentMedia?.start ?? Duration.zero);
          if (nativePosition == Duration.zero ||
              _player.state.duration > Duration.zero) {
            await _player.seek(nativePosition);
          } else {
            _setPosition = nativePosition;
          }
        }
        if (stale()) return;
        _position = position ?? Duration.zero;
        if (_duration == null && _player.state.duration > Duration.zero) {
          _updateDuration(_player.state.duration);
        }
        _updatePlaybackEvent();
      } finally {
        if (!stale()) {
          _jumpAck = null;
          _requestedIndex = null;
        }
      }
    });
    return SeekResponse();
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(
      ConcatenatingInsertAllRequest request) async {
    _mutatingPlaylist++;
    try {
      var currentLength = _player.state.playlist.medias.length;
      var insertAt = request.index;
      for (final source in request.children) {
        await _player.add(_convertAudioSourceIntoMediaKit(source));
        currentLength++;
        final addedIndex = currentLength - 1;
        if (insertAt >= 0 && insertAt < addedIndex) {
          await _player.move(addedIndex, insertAt);
        }
        // Advance even when add already placed the child at the tail.
        insertAt++;
      }
    } finally {
      _mutatingPlaylist--;
      if (_mutatingPlaylist == 0) {
        _currentIndex = _player.state.playlist.index;
        _updatePlaybackEvent();
      }
    }

    return ConcatenatingInsertAllResponse();
  }

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(
      ConcatenatingRemoveRangeRequest request) async {
    _mutatingPlaylist++;
    try {
      for (var i = request.startIndex; i < request.endIndex; i++) {
        await _player.remove(request.startIndex);
      }
    } finally {
      _mutatingPlaylist--;
      if (_mutatingPlaylist == 0) {
        _currentIndex = _player.state.playlist.index;
        _updatePlaybackEvent();
      }
    }

    return ConcatenatingRemoveRangeResponse();
  }

  @override
  Future<ConcatenatingMoveResponse> concatenatingMove(
      ConcatenatingMoveRequest request) {
    return _player
        .move(
            request.currentIndex,
            // not sure why, but apparently there's an underlying difference between just_audio's move implementation
            // and media_kit, so let's fix it
            request.currentIndex > request.newIndex
                ? request.newIndex
                : request.newIndex + 1)
        .then((_) => ConcatenatingMoveResponse());
  }

  /// Release the resources used by this player.
  Future<void> setAudioFilters(String graph) =>
      setProperty(_player, 'af', graph);

  Future<void> release() async {
    _logger.info('releasing player resources');
    _released = true;
    _beginTransition();
    await _nativeTail;
    _mediaOpened = false;
    if (_loadCompleter != null && !_loadCompleter!.isCompleted) {
      _loadCompleter!.complete(null);
    }
    await _player.dispose();
    // cancel all stream subscriptions
    for (final StreamSubscription subscription in _streamSubscriptions) {
      unawaited(subscription.cancel());
    }
    _streamSubscriptions.clear();
  }

  /// Converts an [AudioSourceMessage] into a [Media] for playback
  Media _convertAudioSourceIntoMediaKit(AudioSourceMessage audioSource) {
    switch (audioSource) {
      case final UriAudioSourceMessage uriSource:
        return Media(uriSource.uri, httpHeaders: audioSource.headers);

      // removed because it doesn't seem to be actually working.
      // Related media-kit issue: https://github.com/media-kit/media-kit/issues/28
      // case final SilenceAudioSourceMessage silenceSource:
      //   // from https://github.com/bleonard252/just_audio_mpv/blob/main/lib/src/mpv_player.dart#L137
      //   return Media(
      //     'av://lavfi:anullsrc=d=${silenceSource.duration.inMilliseconds}ms',
      //     extras: {'overrideDuration': silenceSource.duration},
      //   );

      case final ClippingAudioSourceMessage clippingSource:
        return Media(clippingSource.child.uri,
            start: clippingSource.start, end: clippingSource.end);

      default:
        throw UnsupportedError(
            '${audioSource.runtimeType} is currently not supported');
    }
  }
}
