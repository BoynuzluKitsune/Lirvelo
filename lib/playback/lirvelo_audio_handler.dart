import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/playback/audio_interruption_coordinator.dart';
import 'package:lirvelo/playback/desktop_filters.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/playback/widget_payload.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;

const _widgetBridgeChannel = MethodChannel('com.lirvelo.app/widgets');

/// Filters auto-continue candidates strictly to tracks whose audio files
/// currently exist on disk. Never falls back to unverified/missing paths.
@visibleForTesting
Future<List<rust.Track>> filterExistingAutoContinueTracks(
  List<rust.Track> candidates, {
  Future<bool> Function(rust.Track track)? fileValidator,
}) async {
  if (candidates.isEmpty) return const [];
  final validate =
      fileValidator ??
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

class LirveloAudioHandler extends BaseAudioHandler with SeekHandler {
  LirveloAudioHandler({
    this._readSkipSeconds,
    this._audioLoadConfiguration,
    bool androidAudioOffloadActive = false,
  }) : _ownsPlayer = true,
       activateAudioSession = null,
       initAudioSessionOverride = null,
       _androidOffloadActive = Platform.isAndroid && androidAudioOffloadActive {
    if (Platform.isAndroid) {
      final bundle = _buildAndroidPlayerBundle(
        offloadEnabled: _androidOffloadActive,
      );
      _player = bundle.player;
      _equalizer = bundle.equalizer;
      _loudnessEnhancer = bundle.loudnessEnhancer;
    } else {
      _equalizer = null;
      _loudnessEnhancer = null;
      _player = AudioPlayer(
        handleInterruptions: false,
        androidApplyAudioAttributes: true,
        handleAudioSessionActivation: true,
      );
    }
    _ready = _init();
  }

  @visibleForTesting
  LirveloAudioHandler.withPlayer(
    AudioPlayer player, {
    this._readSkipSeconds,
    this.activateAudioSession,
    this.initAudioSessionOverride,
  }) : _ownsPlayer = false,
       _audioLoadConfiguration = null,
       _androidOffloadActive = false {
    _equalizer = null;
    _loudnessEnhancer = null;
    _player = player;
    _ready = _init();
  }

  final bool _ownsPlayer;
  final AudioLoadConfiguration? _audioLoadConfiguration;
  final Future<bool> Function()? activateAudioSession;
  final Future<void> Function()? initAudioSessionOverride;
  late final Future<void> _ready;
  @visibleForTesting
  Future<void> get readyForTest => _ready;
  final Completer<void> _disposedSignal = Completer<void>();
  bool _androidOffloadActive;
  AndroidEqualizer? _equalizer;
  AndroidLoudnessEnhancer? _loudnessEnhancer;
  late AudioPlayer _player;

  @visibleForTesting
  Future<AudioPlayer> Function(bool offloadEnabled)? offloadPlayerFactoryForTest;

  @visibleForTesting
  bool? androidOffloadPlatformOverride;

  bool get _supportsAndroidOffload =>
      androidOffloadPlatformOverride ?? Platform.isAndroid;

  ({
    AudioPlayer player,
    AndroidEqualizer? equalizer,
    AndroidLoudnessEnhancer? loudnessEnhancer,
  })
  _buildAndroidPlayerBundle({required bool offloadEnabled}) {
    if (offloadEnabled) {
      return (
        player: AudioPlayer(
          handleInterruptions: false,
          androidApplyAudioAttributes: true,
          handleAudioSessionActivation: true,
          audioLoadConfiguration: _audioLoadConfiguration,
          androidAudioOffloadPreferences: const AndroidAudioOffloadPreferences(
            audioOffloadMode: AndroidAudioOffloadMode.enabled,
            isGaplessSupportRequired: true,
            isSpeedChangeSupportRequired: false,
          ),
        ),
        equalizer: null,
        loudnessEnhancer: null,
      );
    }
    final eq = AndroidEqualizer();
    final loudness = AndroidLoudnessEnhancer();
    return (
      player: AudioPlayer(
        audioPipeline: AudioPipeline(androidAudioEffects: [eq, loudness]),
        handleInterruptions: false,
        androidApplyAudioAttributes: true,
        handleAudioSessionActivation: true,
        audioLoadConfiguration: _audioLoadConfiguration,
        androidAudioOffloadPreferences: const AndroidAudioOffloadPreferences(
          audioOffloadMode: AndroidAudioOffloadMode.disabled,
        ),
      ),
      equalizer: eq,
      loudnessEnhancer: loudness,
    );
  }

  final QueueManager _queueManager = QueueManager();
  final AudioInterruptionCoordinator _interruption =
      AudioInterruptionCoordinator();
  final _stateController = StreamController<PlaybackStateData>.broadcast();

  StreamSubscription<int?>? _androidAudioSessionIdSubscription;

  StreamSubscription<AudioInterruptionEvent>? _interruptionSubscription;
  StreamSubscription<void>? _noisySubscription;
  StreamSubscription<PlayerState>? _playerStateSubscription;
  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<PositionDiscontinuity>? _discontinuitySubscription;
  Future<void> Function()? onSleepTrackEnd;
  double _sleepFadeGain = 1.0;
  StreamSubscription<Duration>? _bufferedSubscription;
  StreamSubscription<Duration?>? _durationSubscription;
  StreamSubscription<int?>? _currentIndexSubscription;
  StreamSubscription<SequenceState?>? _sequenceStateSubscription;
  StreamSubscription<PlaybackEvent>? _playbackEventSubscription;
  StreamSubscription<PlayerException>? _errorSubscription;
  StreamSubscription<double>? _speedSubscription;

  double _userVolume = 1.0;
  double _replayGainMultiplier = 1.0;
  bool _eqEnabled = false;
  List<double> _eqBandGainsDb = const [];
  bool _dspBypassed = false;
  bool _isMuted = false;
  bool _autoContinue = true;
  bool _recordedPlayForCurrentTrack = false;
  // Reserve relative skips synchronously in QueueManager. Only the newest
  // target may seek after an earlier native operation drains.
  int _skipGeneration = 0;
  int _queueGeneration = 0;
  int? _requestedIndex;
  bool _requestedUserInitiated = true;
  int? _confirmedIndex;
  int? _preJumpIndex;
  int _confirmedQueueGeneration = 0;
  bool _jumpWorkerScheduled = false;
  final List<Completer<bool>> _pendingJumpWaiters = <Completer<bool>>[];
  bool _wantsPlayback = false;
  int _playIntentRevision = 0;
  Future<void> _transitionTail = Future.value();
  static final Object _transitionZoneKey = Object();

  int _setPlayIntent(bool wantsPlayback) {
    _wantsPlayback = wantsPlayback;
    return ++_playIntentRevision;
  }

  Future<T?> _serializeTransition<T>(Future<T> Function() run) async {
    assert(
      Zone.current[_transitionZoneKey] != true,
      '_serializeTransition must never be awaited from inside itself',
    );
    final before = _transitionTail;
    final done = Completer<void>();
    _transitionTail = done.future;
    _beginQueueSync();
    try {
      await before;
      if (_isDisposed) return null;
      return await runZoned(() => run(), zoneValues: {_transitionZoneKey: true});
    } finally {
      _endQueueSync(syncIfNeeded: false);
      done.complete();
    }
  }

  int _queueSyncDepth = 0;
  Completer<void>? _queueSyncComplete;
  Future<void>? _shuffleInProgress;
  Completer<void>? _pendingShuffle;
  bool? _desiredShuffle;
  int _shuffleGeneration = 0;
  final _timeSinceShuffleTap = Stopwatch();
  static const _shuffleDebounce = Duration(milliseconds: 100);

  bool get _visibleShuffle => _desiredShuffle ?? _queueManager.isShuffleEnabled;
  bool get _isSyncingQueue => _queueSyncDepth > 0;
  bool _isHandlingCompletion = false;
  bool _isHandlingErrorSkip = false;
  int _consecutiveErrorCount = 0;
  final Set<int> _failedTrackIds = <int>{};
  PlayerException? _lastObservedPlayerError;
  Timer? _idlePauseTimer;
  @visibleForTesting
  Duration idlePauseReleaseDuration = const Duration(minutes: 10);
  @visibleForTesting
  Duration seekTimeout = const Duration(seconds: 8);
  @visibleForTesting
  bool get hasActiveIdlePauseTimer => _idlePauseTimer?.isActive ?? false;
  bool _isDisposed = false;
  static const int mediaSessionQueueWindowMax = 50;
  static const int _mediaSessionWindowEdgeMargin = 10;

  int? _lastEmittedIndex;
  int? _lastEmittedTrackId;
  int _mediaSessionWindowStart = 0;
  int _mediaSessionWindowEnd = 0;
  List<int> _mediaSessionWindowTrackIds = const [];

  @visibleForTesting
  int get mediaSessionWindowStart => _mediaSessionWindowStart;

  @visibleForTesting
  int get mediaSessionWindowEnd => _mediaSessionWindowEnd;
  Duration _lastNotifBuffered = Duration.zero;
  String? _dbPath;
  String? _lastBackgroundWidgetFingerprint;
  DateTime _lastWidgetProgressPushAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastWidgetProgressPermille = -1;
  int _lastWidgetProgressSec = -1;
  bool _widgetProgressActive = false;

  @visibleForTesting
  bool? widgetProgressPlatformOverride;

  bool get _supportsWidgetProgress =>
      widgetProgressPlatformOverride ?? Platform.isAndroid;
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
      appLog('LirveloAudioHandler', 'setPlaybackSpeed failed: $e');
    }
  }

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
        _checkPlayStats(position);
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
        if ((buffered - _lastNotifBuffered).abs() >=
                const Duration(seconds: 2) ||
            (_player.duration != null && buffered >= _player.duration!)) {
          _lastNotifBuffered = buffered;
          _updateAudioServicePlaybackState();
        }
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
            if (_isDisposed || sessionId == null) return;
            unawaited(_reapplyDspState());
          }, onError: (Object _) {});
    }
  }

  Future<void> _detachPlayerSubscriptions() async {
    await _androidAudioSessionIdSubscription?.cancel();
    _androidAudioSessionIdSubscription = null;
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

  Future<void> setAndroidAudioOffloadActive(bool enabled) async {
    while (_shuffleInProgress != null) {
      await _shuffleInProgress;
    }
    if (_isDisposed || _androidOffloadActive == enabled) return;
    if (!_supportsAndroidOffload ||
        (!_ownsPlayer && offloadPlayerFactoryForTest == null)) {
      _androidOffloadActive = enabled;
      return;
    }
    await _serializeTransition(() => _switchAndroidOffloadUnlocked(enabled));
  }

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

  Future<bool> _activateAudioSession() async {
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
      final session = await AudioSession.instance;
      if (_isDisposed) return false;
      final granted = await session.setActive(true);
      return !_isDisposed && granted;
    } on MissingPluginException {
      return !_isDisposed;
    } catch (e) {
      appLog('LirveloAudioHandler', 'AudioSession activate warning: $e');
      return !_isDisposed;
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

  @visibleForTesting
  Future<void> applyInterruptionForTest(AudioInterruptionEvent event) async {
    if (_isDisposed) return;
    final action = event.begin
        ? _interruption.onInterruptionBegin(
            event.type,
            isPlaying: _player.playing || _wantsPlayback,
          )
        : _interruption.onInterruptionEnd(event.type);
    await _applyInterruptionAction(action, event.type);
  }

  @visibleForTesting
  Future<void> applyBecomingNoisyForTest() async {
    if (_isDisposed) return;
    final action = _interruption.onBecomingNoisy(
      isPlaying: _player.playing || _wantsPlayback,
    );
    if (_interruption.pauseOnNoisy) {
      _setPlayIntent(false);
    }
    await _applyInterruptionAction(action);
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
            try {
              await _player.addAudioSources(
                nextBatch.map(_trackToAudioSource).toList(growable: false),
              );
              if (stale()) return;
              _syncAudioServiceQueue();
              _recordedPlayForCurrentTrack = false;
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

  Future<void> setSleepFadeGain(double gain) async {
    if (gain == _sleepFadeGain || _isDisposed) return;
    _sleepFadeGain = gain;
    await _applyEffectiveVolume();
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
          appLog('LirveloAudioHandler', 'recordPlay failed: $e');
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
    if (_queueSyncDepth++ == 0) _queueSyncComplete = Completer<void>();
  }

  void _endQueueSync({bool syncIfNeeded = true}) {
    if (_queueSyncDepth > 0) {
      if (--_queueSyncDepth == 0) {
        _queueSyncComplete?.complete();
        _queueSyncComplete = null;
      }
    }
    if (syncIfNeeded && _queueSyncDepth == 0 && !_isDisposed) {
      final playerIdx = _player.currentIndex;
      if (playerIdx != null && playerIdx != _queueManager.currentIndex) {
        handleBackendIndexChanged(playerIdx);
      }
    }
  }

  void _scheduleIdlePauseTimer() {
    _idlePauseTimer?.cancel();
    if (_isDisposed) return;
    _idlePauseTimer = Timer(idlePauseReleaseDuration, _onIdlePauseTimeout);
  }

  void _cancelIdlePauseTimer() {
    _idlePauseTimer?.cancel();
    _idlePauseTimer = null;
  }

  void _onIdlePauseTimeout() {
    _idlePauseTimer = null;
    if (_isDisposed || _isEffectivelyPlaying || _isSyncingQueue) return;
    // Keep queue, currentIndex, and position intact while transitioning
    // AudioService to idle so Android stops the foreground service & WakeLock.
    _updateAudioServicePlaybackState(
      overridePosition: _player.position,
      overridePlaying: false,
      forceIdle: true,
    );
  }

  Future<void> _safeSeek(Duration position, {int? index}) async {
    if (_isDisposed) return;
    final expectedIndex = index ?? _player.currentIndex ?? _queueManager.currentIndex;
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
      _disposedSignal.future.then((_) {
        if (!completer.isCompleted) completer.complete();
      }),
    );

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

    try {
      await completer.future;
    } finally {
      timer.cancel();
      await errorSub.cancel();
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

  @visibleForTesting
  void handleBackendIndexChanged(int? index) {
    // Both streams can deliver an older snapshot after the seek future.
    if (_isDisposed ||
        _isSyncingQueue ||
        _requestedIndex != null ||
        _jumpWorkerScheduled ||
        index == null ||
        index != _player.currentIndex) {
      return;
    }
    try {
      final effective = _queueManager.effectiveQueue;
      if (index < 0 || index >= effective.length) return;

      if (_confirmedIndex != null &&
          _confirmedQueueGeneration == _queueGeneration &&
          index != _confirmedIndex) {
        final isRepeatAllWrap =
            _queueManager.repeatMode == RepeatMode.all &&
            index == 0 &&
            _confirmedIndex == effective.length - 1;
        final isStalePreJump = _preJumpIndex != null && index == _preJumpIndex;
        final isBackwardsRegression =
            index < _confirmedIndex! && !isRepeatAllWrap;
        if (isStalePreJump || isBackwardsRegression) {
          return;
        }
      }
      _preJumpIndex = null;

      final prevIndex = _queueManager.currentIndex;
      final prevTrackId = _queueManager.currentTrack?.id.toInt();
      _queueManager.jumpToIndex(index);
      _confirmedIndex = index;
      _confirmedQueueGeneration = _queueGeneration;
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
          _lastEmittedTrackId == trackId &&
          _confirmedIndex == index) {
        return;
      }
      _lastEmittedIndex = index;
      _lastEmittedTrackId = trackId;

      final sameTrackItem =
          !indexChanged &&
          !trackChanged &&
          mediaItem.value?.id == track?.id.toString() &&
          mediaItem.value?.duration != null;
      final resolvedDur =
          (_player.duration != null &&
              _player.duration! > Duration.zero &&
              (track?.id.toString() == mediaItem.value?.id ||
                  indexChanged ||
                  trackChanged))
          ? _player.duration
          : null;
      if (!sameTrackItem) {
        _emitCurrentMediaItem(track, resolvedDuration: resolvedDur);
      }
      _syncAudioServiceQueue(force: false);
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
      appLog('LirveloAudioHandler', 'handleBackendIndexChanged error: $e\n$st');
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

  void setWidgetProgressPolicy({
    required bool active,
    bool refreshNow = false,
  }) {
    _widgetProgressActive = active;
    if (active &&
        refreshNow &&
        !_isDisposed &&
        _queueManager.currentTrack != null) {
      _pushWidgetProgressIfNeeded(
        _player.position,
        _player.duration ?? _currentState.duration,
        immediate: true,
      );
    }
  }

  @visibleForTesting
  void pushWidgetProgressForTest(
    Duration position,
    Duration duration, {
    bool immediate = false,
  }) => _pushWidgetProgressIfNeeded(position, duration, immediate: immediate);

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
    if (totalLength <= mediaSessionQueueWindowMax) return (0, totalLength);
    final safeCurrent = currentIndex.clamp(0, totalLength - 1);
    var start = safeCurrent - (mediaSessionQueueWindowMax ~/ 2);
    if (start < 0) start = 0;
    var end = start + mediaSessionQueueWindowMax;
    if (end > totalLength) {
      end = totalLength;
      start = end - mediaSessionQueueWindowMax;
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
    if (totalLength <= mediaSessionQueueWindowMax) {
      return _mediaSessionWindowStart != 0 ||
          _mediaSessionWindowEnd != totalLength;
    }
    final safeCurrent = currentIndex.clamp(0, totalLength - 1);
    if (safeCurrent < _mediaSessionWindowStart ||
        safeCurrent >= _mediaSessionWindowEnd) {
      return true;
    }
    if (safeCurrent - _mediaSessionWindowStart <
            _mediaSessionWindowEdgeMargin &&
        _mediaSessionWindowStart > 0) {
      return true;
    }
    if ((_mediaSessionWindowEnd - 1 - safeCurrent) <
            _mediaSessionWindowEdgeMargin &&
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
      mediaItem.add(null);
      return;
    }
    mediaItem.add(_trackToMediaItem(track, overrideDuration: resolvedDuration));
  }

  void _updateAudioServicePlaybackState({
    Duration? overridePosition,
    bool? overridePlaying,
    bool allowIdle = false,
    bool forceIdle = false,
  }) {
    if (_isDisposed) return;
    final playing = forceIdle ? false : (overridePlaying ?? _isEffectivelyPlaying);
    final processingState = _player.processingState;
    final queueLength = _queueManager.length;
    final safeQueueIdx = _windowIndexForRealIndex(_queueManager.currentIndex);

    // Never report AudioProcessingState.idle while a queue is active unless
    // explicitly stopped or idle-timed-out — otherwise audio_service invokes
    // AudioService._stop() which tears down foreground service & WakeLock mid-transition.
    final AudioProcessingState mappedProcessingState;
    if (forceIdle) {
      mappedProcessingState = AudioProcessingState.idle;
    } else if (processingState == ProcessingState.completed && !playing) {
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

  @visibleForTesting
  MediaItem trackToMediaItemForTest(rust.Track track) =>
      _trackToMediaItem(track);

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
    return AudioSource.uri(Uri.file(track.path), tag: _trackToMediaItem(track));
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
    while (_shuffleInProgress != null) {
      await _shuffleInProgress;
    }
    if (_isDisposed) return;
    final validTracks = tracks
        .where((t) => t.path.trim().isNotEmpty)
        .toList(growable: false);

    final queueGeneration = ++_queueGeneration;
    final generation = ++_skipGeneration;
    _requestedIndex = null;
    _requestedUserInitiated = false;
    _confirmedIndex = null;
    _preJumpIndex = null;
    _confirmedQueueGeneration = queueGeneration;
    _failedTrackIds.clear();
    _consecutiveErrorCount = 0;
    _recordedPlayForCurrentTrack = false;
    final intentRev = _setPlayIntent(
      validTracks.isEmpty ? false : playImmediately,
    );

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

    await _serializeTransition(() async {
      await _setQueueUnlocked(
        validTracks: validTracks,
        initialIndex: initialIndex,
        shuffle: shuffle,
        pickRandomStart: pickRandomStart,
        preserveOrderWhenShuffled: preserveOrderWhenShuffled,
        queueGeneration: queueGeneration,
        generation: generation,
        initialPosition: initialPosition,
        playImmediately: playImmediately,
        intentRev: intentRev,
      );
    });
  }

  Future<void> _setQueueUnlocked({
    required List<rust.Track> validTracks,
    required int initialIndex,
    required bool? shuffle,
    required bool pickRandomStart,
    required bool preserveOrderWhenShuffled,
    required int queueGeneration,
    required int generation,
    required Duration initialPosition,
    required bool playImmediately,
    required int intentRev,
  }) async {
    bool replaced() => _isDisposed || queueGeneration != _queueGeneration;
    if (replaced()) return;
    final effective = _queueManager.effectiveQueue;
    final setQueueIndex = _queueManager.currentIndex;
    try {
      if (effective.isEmpty) {
        _setPlayIntent(false);
        _cancelIdlePauseTimer();
        try {
          await _player.stop();
        } catch (_) {}
        if (replaced()) return;
        _syncAudioServiceQueue(force: true);
        _emitCurrentMediaItem(null);
        _updateAudioServicePlaybackState(
          overridePosition: Duration.zero,
          overridePlaying: false,
          allowIdle: true,
        );
        _updateState(
          clearCurrentTrack: true,
          currentIndex: 0,
          position: Duration.zero,
          duration: Duration.zero,
          isLoading: false,
          isPlayingOverride: false,
          forceWidgetSync: true,
        );
        return;
      }

      final targetTrack = _queueManager.currentTrack;
      if (targetTrack != null &&
          !await _validateTrackFile(targetTrack) &&
          !replaced() &&
          generation == _skipGeneration) {
        _reportError('Audio file not found: ${targetTrack.title}');
      }

      if (replaced()) return;
      final audioSources = effective
          .map(_trackToAudioSource)
          .toList(growable: false);
      _syncAudioServiceQueue();
      if (generation == _skipGeneration) {
        _emitCurrentMediaItem(targetTrack);

        _updateState(
          currentTrack: targetTrack,
          currentIndex: _queueManager.currentIndex,
          position: initialPosition,
          duration:
              targetTrack?.durationMs != null && targetTrack!.durationMs! > 0
              ? Duration(milliseconds: targetTrack.durationMs!.toInt())
              : Duration.zero,
          isLoading: true,
          clearError: true,
        );
      }
      await _player.setShuffleModeEnabled(false);
      if (replaced()) return;
      await _player.setAudioSources(
        audioSources,
        preload: true,
        initialIndex: setQueueIndex,
        initialPosition: initialPosition,
      );
      if (replaced()) return;
      await _applyLoopMode();
      await _applyEffectiveVolume();
    } catch (e, st) {
      if (replaced()) return;
      appLog('LirveloAudioHandler', 'setQueue failed: $e\n$st');
      _reportError(_formatPlayerError(e));
      _updateAudioServicePlaybackState();
      return;
    }
    if (replaced() || generation != _skipGeneration) return;
    _confirmedIndex = setQueueIndex;
    _confirmedQueueGeneration = queueGeneration;
    final current = _queueManager.currentTrack;
    final playerDur =
        (_player.duration != null && _player.duration! > Duration.zero)
        ? _player.duration
        : null;
    _lastEmittedIndex = _queueManager.currentIndex;
    _lastEmittedTrackId = current?.id.toInt();
    _emitCurrentMediaItem(current, resolvedDuration: playerDur);

    final shouldPlayNow =
        playImmediately && _wantsPlayback && intentRev == _playIntentRevision;
    if (shouldPlayNow) {
      await _playInternal(expectedRevision: intentRev);
    } else if (!_wantsPlayback) {
      try {
        await _player.pause();
      } catch (_) {}
      _scheduleIdlePauseTimer();
    }
    if (replaced() || generation != _skipGeneration) return;
    _updateAudioServicePlaybackState(
      overridePosition: initialPosition,
      overridePlaying: shouldPlayNow && _wantsPlayback,
    );
    _updateState(
      currentTrack: current,
      currentIndex: _queueManager.currentIndex,
      position: initialPosition,
      duration: playerDur,
      isLoading: false,
      isPlayingOverride: shouldPlayNow && _wantsPlayback ? null : false,
      forceWidgetSync: true,
    );
  }

  @override
  Future<void> play() async {
    if (_isDisposed) return;
    _failedTrackIds.clear();
    _consecutiveErrorCount = 0;
    _interruption.onManualPlay();
    final intentRev = _setPlayIntent(true);
    await _playInternal(expectedRevision: intentRev);
  }

  Future<void> _playInternal({required int expectedRevision}) async {
    if (_isDisposed || !_wantsPlayback || expectedRevision != _playIntentRevision) {
      return;
    }
    try {
      final granted = await _activateAudioSession();
      if (_isDisposed ||
          !_wantsPlayback ||
          expectedRevision != _playIntentRevision) {
        return;
      }
      if (!granted) {
        _setPlayIntent(false);
        _updateAudioServicePlaybackState(overridePlaying: false);
        _updateState(isPlayingOverride: false);
        return;
      }
      if (_player.processingState == ProcessingState.completed) {
        await _safeSeek(Duration.zero, index: _queueManager.currentIndex);
        if (_isDisposed ||
            !_wantsPlayback ||
            expectedRevision != _playIntentRevision) {
          return;
        }
      }
      await _applyEffectiveVolume();
      if (_isDisposed ||
          !_wantsPlayback ||
          expectedRevision != _playIntentRevision) {
        return;
      }
      _firePlay(expectedRevision: expectedRevision);
      _updateAudioServicePlaybackState();
      _updateState();
    } catch (e, st) {
      appLog('LirveloAudioHandler', 'play failed: $e\n$st');
      _reportError(_formatPlayerError(e));
    }
  }

  @override
  Future<void> pause() async {
    if (_isDisposed) return;
    _setPlayIntent(false);
    _interruption.onManualPause();
    try {
      await _player.pause();
    } catch (e, st) {
      appLog('LirveloAudioHandler', 'pause failed: $e\n$st');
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

  @override
  Future<void> stop() async {
    if (_isDisposed) return;
    _setPlayIntent(false);
    _cancelIdlePauseTimer();
    _skipGeneration++;
    _queueGeneration++;
    _interruption.onManualStop();
    try {
      await _player.stop();
    } catch (e, st) {
      appLog('LirveloAudioHandler', 'stop failed: $e\n$st');
    }
    if (_isDisposed) return;
    _updateAudioServicePlaybackState(
      overridePosition: Duration.zero,
      overridePlaying: false,
      allowIdle: true,
    );
    _updateState(
      isLoading: false,
      isPlayingOverride: false,
      forceWidgetSync: true,
    );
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
    final qGen = _queueGeneration;
    final skipGen = _skipGeneration;
    _updateState(position: clamped, isPositionTick: true);
    await _serializeTransition(() async {
      if (_isDisposed ||
          qGen != _queueGeneration ||
          skipGen != _skipGeneration) {
        return;
      }
      try {
        await _safeSeek(clamped);
        if (_isDisposed ||
            qGen != _queueGeneration ||
            skipGen != _skipGeneration) {
          return;
        }
        _updateState(position: clamped, isPositionTick: true);
        _updateAudioServicePlaybackState(overridePosition: clamped);
        _pushWidgetProgressIfNeeded(clamped, total, immediate: true);
      } catch (e, st) {
        if (_isDisposed ||
            qGen != _queueGeneration ||
            skipGen != _skipGeneration) {
          return;
        }
        appLog('LirveloAudioHandler', 'seek failed: $e\n$st');
        _reportError(_formatPlayerError(e));
      }
    });
  }

  final int Function()? _readSkipSeconds;

  Duration get _skipDuration =>
      Duration(seconds: _readSkipSeconds?.call() ?? 10);

  @override
  Future<void> fastForward() async {
    await seek(_player.position + _skipDuration);
  }

  @override
  Future<void> rewind() async {
    await seek(_player.position - _skipDuration);
  }

  Future<void> playNextTrack(rust.Track track) async {
    while (_shuffleInProgress != null) {
      await _shuffleInProgress;
    }
    if (_isDisposed || track.path.trim().isEmpty) return;
    if (!_isSyncingQueue && _queueManager.effectiveQueue.isEmpty) {
      await setQueue([track], initialIndex: 0, playImmediately: true);
      return;
    }

    await _serializeTransition(() async {
      if (_isDisposed) return;
      if (_queueManager.effectiveQueue.isEmpty) {
        final qGen = ++_queueGeneration;
        final sGen = ++_skipGeneration;
        final intentRev = _setPlayIntent(true);
        await _setQueueUnlocked(
          validTracks: [track],
          initialIndex: 0,
          shuffle: null,
          pickRandomStart: false,
          preserveOrderWhenShuffled: false,
          queueGeneration: qGen,
          generation: sGen,
          initialPosition: Duration.zero,
          playImmediately: true,
          intentRev: intentRev,
        );
        return;
      }

      final insertIdx = (_queueManager.currentIndex + 1).clamp(
        0,
        _queueManager.effectiveQueue.length,
      );
      _queueManager.playNext(track);
      try {
        await _player.insertAudioSource(insertIdx, _trackToAudioSource(track));
      } catch (e, st) {
        appLog('LirveloAudioHandler', 'insertAudioSource failed: $e\n$st');
        await _resyncPlayerPreservingPlayback();
      }
      if (_isDisposed) return;
      _syncAudioServiceQueue();
      _updateAudioServicePlaybackState();
      _updateState();
    });
  }

  Future<void> addToQueueTrack(rust.Track track) async {
    while (_shuffleInProgress != null) {
      await _shuffleInProgress;
    }
    if (_isDisposed || track.path.trim().isEmpty) return;
    if (!_isSyncingQueue && _queueManager.effectiveQueue.isEmpty) {
      await setQueue([track], initialIndex: 0, playImmediately: true);
      return;
    }

    await _serializeTransition(() async {
      if (_isDisposed) return;
      if (_queueManager.effectiveQueue.isEmpty) {
        final qGen = ++_queueGeneration;
        final sGen = ++_skipGeneration;
        final intentRev = _setPlayIntent(true);
        await _setQueueUnlocked(
          validTracks: [track],
          initialIndex: 0,
          shuffle: null,
          pickRandomStart: false,
          preserveOrderWhenShuffled: false,
          queueGeneration: qGen,
          generation: sGen,
          initialPosition: Duration.zero,
          playImmediately: true,
          intentRev: intentRev,
        );
        return;
      }

      _queueManager.addToQueue(track);
      try {
        await _player.addAudioSource(_trackToAudioSource(track));
      } catch (e, st) {
        appLog('LirveloAudioHandler', 'addAudioSource failed: $e\n$st');
        await _resyncPlayerPreservingPlayback();
      }
      if (_isDisposed) return;
      _syncAudioServiceQueue();
      _updateAudioServicePlaybackState();
      _updateState();
    });
  }

  Future<void> addAllToQueue(List<rust.Track> tracks) async {
    while (_shuffleInProgress != null) {
      await _shuffleInProgress;
    }
    if (_isDisposed) return;
    final valid = tracks
        .where((t) => t.path.trim().isNotEmpty)
        .toList(growable: false);
    if (valid.isEmpty) return;
    if (!_isSyncingQueue && _queueManager.effectiveQueue.isEmpty) {
      await setQueue(valid, initialIndex: 0, playImmediately: true);
      return;
    }

    await _serializeTransition(() async {
      if (_isDisposed) return;
      if (_queueManager.effectiveQueue.isEmpty) {
        final qGen = ++_queueGeneration;
        final sGen = ++_skipGeneration;
        final intentRev = _setPlayIntent(true);
        await _setQueueUnlocked(
          validTracks: valid,
          initialIndex: 0,
          shuffle: null,
          pickRandomStart: false,
          preserveOrderWhenShuffled: false,
          queueGeneration: qGen,
          generation: sGen,
          initialPosition: Duration.zero,
          playImmediately: true,
          intentRev: intentRev,
        );
        return;
      }

      _queueManager.addAllToQueue(valid);
      try {
        await _player.addAudioSources(
          valid.map(_trackToAudioSource).toList(growable: false),
        );
      } catch (e, st) {
        appLog('LirveloAudioHandler', 'addAudioSources failed: $e\n$st');
        await _resyncPlayerPreservingPlayback();
      }
      if (_isDisposed) return;
      _syncAudioServiceQueue();
      _updateAudioServicePlaybackState();
      _updateState();
    });
  }

  Future<void> reorderQueue(int oldIndex, int newIndex) async {
    while (_shuffleInProgress != null) {
      await _shuffleInProgress;
    }
    if (_isDisposed || oldIndex == newIndex) return;

    await _serializeTransition(() async {
      if (_isDisposed) return;
      final length = _queueManager.effectiveQueue.length;
      if (oldIndex < 0 ||
          oldIndex >= length ||
          newIndex < 0 ||
          newIndex >= length ||
          oldIndex == newIndex) {
        return;
      }

      _queueManager.reorderQueue(oldIndex, newIndex);
      try {
        await _player.moveAudioSource(oldIndex, newIndex);
      } catch (e, st) {
        appLog('LirveloAudioHandler', 'moveAudioSource failed: $e\n$st');
        await _resyncPlayerPreservingPlayback();
      }
      if (_isDisposed) return;
      _syncAudioServiceQueue();
      _updateAudioServicePlaybackState();
      _updateState();
    });
  }

  Future<void> removeFromQueue(int index) async {
    while (_shuffleInProgress != null) {
      await _shuffleInProgress;
    }
    if (_isDisposed) return;

    await _serializeTransition(() async {
      if (_isDisposed) return;
      final length = _queueManager.effectiveQueue.length;
      if (index < 0 || index >= length) return;

      final wasRemovingCurrent = index == _queueManager.currentIndex;
      _queueManager.removeFromQueue(index);

      if (_queueManager.effectiveQueue.isEmpty) {
        _setPlayIntent(false);
        _cancelIdlePauseTimer();
        try {
          await _player.stop();
        } catch (_) {}
        if (_isDisposed) return;
        _syncAudioServiceQueue(force: true);
        _emitCurrentMediaItem(null);
        _updateAudioServicePlaybackState(
          overridePosition: Duration.zero,
          overridePlaying: false,
          allowIdle: true,
        );
        _updateState(
          clearCurrentTrack: true,
          currentIndex: 0,
          position: Duration.zero,
          duration: Duration.zero,
          isPlayingOverride: false,
          forceWidgetSync: true,
        );
        return;
      }

      try {
        await _player.removeAudioSourceAt(index);
        if (wasRemovingCurrent) {
          _recordedPlayForCurrentTrack = false;
          _emitCurrentMediaItem(_queueManager.currentTrack);
        }
      } catch (e, st) {
        appLog('LirveloAudioHandler', 'removeAudioSourceAt failed: $e\n$st');
        await _resyncPlayerPreservingPlayback();
      }
      if (_isDisposed) return;
      _syncAudioServiceQueue();
      _updateAudioServicePlaybackState();
      _updateState();
    });
  }

  Future<void> clearQueueKeepingCurrent() async {
    while (_shuffleInProgress != null) {
      await _shuffleInProgress;
    }
    if (_isDisposed) return;

    await _serializeTransition(() async {
      if (_isDisposed || _queueManager.effectiveQueue.length <= 1) return;

      final cur = _queueManager.currentIndex;
      final len = _queueManager.effectiveQueue.length;
      _queueManager.keepOnlyCurrent();

      try {
        if (cur + 1 < len) {
          await _player.removeAudioSourceRange(cur + 1, len);
        }
        if (cur > 0) {
          await _player.removeAudioSourceRange(0, cur);
        }
      } catch (e, st) {
        appLog(
          'LirveloAudioHandler',
          'clearQueueKeepingCurrent failed: $e\n$st',
        );
        await _resyncPlayerPreservingPlayback();
      }
      if (_isDisposed) return;
      _syncAudioServiceQueue();
      _updateAudioServicePlaybackState();
      _updateState();
    });
  }

  Future<void> _resyncPlayerPreservingPlayback({
    bool forcePlay = false,
    bool waitForShuffle = true,
  }) async {
    while (waitForShuffle && _shuffleInProgress != null) {
      await _shuffleInProgress;
    }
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
        preload: true,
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
      appLog('LirveloAudioHandler', 'resync failed: $e\n$st');
      _reportError(_formatPlayerError(e));
      return;
    } finally {
      _endQueueSync(syncIfNeeded: false);
    }
    if (wasPlaying && _wantsPlayback) {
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
    while (_shuffleInProgress != null) {
      await _shuffleInProgress;
    }
    if (_isDisposed) return;
    final realIndex = _resolveRealIndexFromWindowIndex(index);
    if (realIndex == null) return;
    await jumpToIndex(realIndex);
  }

  Future<void> next() async {
    while (_shuffleInProgress != null) {
      await _shuffleInProgress;
    }
    if (_isDisposed) return;
    final nextIdx = _queueManager.getNextIndex(ignoreRepeatOne: true);
    if (nextIdx == null) {
      if (_autoContinue && _queueManager.repeatMode == RepeatMode.off) {
        await _handlePlaybackCompleted();
      }
      return;
    }
    await jumpToIndex(nextIdx);
  }

  Future<void> previous() async {
    while (_shuffleInProgress != null) {
      await _shuffleInProgress;
    }
    if (_isDisposed) return;
    if (!_isSyncingQueue &&
        _requestedIndex == null &&
        _currentState.position.inSeconds > 3 &&
        _player.position.inSeconds > 3) {
      await seek(Duration.zero);
      return;
    }
    final prevIdx = _queueManager.getPreviousIndex(ignoreRepeatOne: true);
    if (prevIdx == null) {
      await seek(Duration.zero);
      return;
    }
    await jumpToIndex(prevIdx);
  }

  Future<void> _waitUntilNotLoading(int skipGen, int queueGen) async {
    if (_player.processingState != ProcessingState.loading) return;
    final done = Completer<void>();
    final sub = _player.processingStateStream.listen((state) {
      if (state != ProcessingState.loading && !done.isCompleted) {
        done.complete();
      }
    }, onError: (Object _) {});
    final timer = Timer(seekTimeout, () {
      if (!done.isCompleted) done.complete();
    });
    final poll = Timer.periodic(const Duration(milliseconds: 10), (_) {
      if (_isDisposed ||
          skipGen != _skipGeneration ||
          queueGen != _queueGeneration) {
        if (!done.isCompleted) done.complete();
      }
    });
    unawaited(
      _disposedSignal.future.then((_) {
        if (!done.isCompleted) done.complete();
      }),
    );
    try {
      await done.future;
    } finally {
      timer.cancel();
      poll.cancel();
      await sub.cancel();
    }
  }

  Future<void> _waitForBackendIndex(
    int targetIndex,
    int skipGen,
    int queueGen,
  ) async {
    if (_player.currentIndex == targetIndex) return;
    final done = Completer<void>();
    final sub = _player.currentIndexStream.listen((idx) {
      if (idx == targetIndex && !done.isCompleted) {
        done.complete();
      }
    }, onError: (Object _) {});
    final timer = Timer(const Duration(milliseconds: 250), () {
      if (!done.isCompleted) done.complete();
    });
    unawaited(
      _disposedSignal.future.then((_) {
        if (!done.isCompleted) done.complete();
      }),
    );
    try {
      await done.future;
    } finally {
      timer.cancel();
      await sub.cancel();
    }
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

          if (_player.currentIndex != targetIndex &&
              _player.audioSources.isNotEmpty) {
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

          _preJumpIndex = _confirmedIndex;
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
          appLog('LirveloAudioHandler', 'jumpToIndex failed: $e\n$st');
          if (userInitiated) {
            _reportError(_formatPlayerError(e));
          }
          lastResult = false;
          break;
        }
      }
    } finally {
      _jumpWorkerScheduled = false;
      final waiters = List<Completer<bool>>.of(_pendingJumpWaiters);
      _pendingJumpWaiters.clear();
      for (final w in waiters) {
        if (!w.isCompleted) w.complete(lastResult);
      }
      if (!_isDisposed && _requestedIndex != null) {
        _jumpWorkerScheduled = true;
        unawaited(_serializeTransition(_drainRequestedJumps));
      }
    }
  }

  Future<bool> jumpToIndex(int index, {bool userInitiated = true}) async {
    while (_shuffleInProgress != null) {
      await _shuffleInProgress;
    }
    if (_isDisposed) return false;
    if (!_queueManager.jumpToIndex(index)) return false;
    ++_skipGeneration;
    _requestedIndex = index;
    _requestedUserInitiated =
        userInitiated || (_jumpWorkerScheduled && _requestedUserInitiated);
    if (userInitiated) {
      _failedTrackIds.clear();
      _consecutiveErrorCount = 0;
      _setPlayIntent(true);
    }
    _recordedPlayForCurrentTrack = false;
    final track = _queueManager.currentTrack;
    _lastEmittedIndex = index;
    _lastEmittedTrackId = track?.id.toInt();
    _syncAudioServiceQueue(force: false);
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
    final waiter = Completer<bool>();
    _pendingJumpWaiters.add(waiter);
    if (!_jumpWorkerScheduled) {
      _jumpWorkerScheduled = true;
      unawaited(_serializeTransition(_drainRequestedJumps));
    }
    return waiter.future;
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    final enabled =
        shuffleMode == AudioServiceShuffleMode.all ||
        shuffleMode == AudioServiceShuffleMode.group;
    await setQueueShuffleMode(enabled);
  }

  Future<void> setQueueShuffleMode(bool enabled) async {
    if (_isDisposed) return;
    if (_visibleShuffle == enabled) {
      await _pendingShuffle?.future;
      return;
    }
    _desiredShuffle = enabled;
    _shuffleGeneration++;
    _timeSinceShuffleTap
      ..reset()
      ..start();
    _currentState = _currentState.copyWith(isShuffleEnabled: enabled);
    _stateController.add(_currentState);
    _updateAudioServicePlaybackState();

    final pending = _pendingShuffle;
    if (pending != null) {
      await pending.future;
      return;
    }
    final request = _pendingShuffle = Completer<void>();
    try {
      await _drainShuffleRequests();
    } finally {
      _pendingShuffle = null;
      _desiredShuffle = null;
      _timeSinceShuffleTap.stop();
      request.complete();
      if (!_isDisposed) {
        _updateAudioServicePlaybackState();
        _updateState(forceWidgetSync: true);
      }
    }
  }

  Future<void> _drainShuffleRequests() async {
    while (!_isDisposed) {
      final generation = _shuffleGeneration;
      if (_desiredShuffle == _queueManager.isShuffleEnabled &&
          _queueSyncComplete == null) {
        return;
      }
      final remaining = _shuffleDebounce - _timeSinceShuffleTap.elapsed;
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

  Future<void> _applyLoopMode() => _applyLoopModeTo(_player);

  Future<void> _applyLoopModeTo(AudioPlayer player) async {
    final loopMode = switch (_queueManager.repeatMode) {
      RepeatMode.off => LoopMode.off,
      RepeatMode.all => LoopMode.all,
      RepeatMode.one => LoopMode.one,
    };
    try {
      await player.setLoopMode(loopMode);
    } catch (e) {
      appLog('LirveloAudioHandler', 'setLoopMode failed: $e');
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
    _replayGainMultiplier = multiplier.clamp(0.05, 4.0);
    await _applyEffectiveVolume();
  }

  Timer? _desktopFilterDebounce;
  String? _lastDesktopFilterGraph;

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

  Future<EqualizerDeviceInfo?> getEqualizerInfo() async {
    if (Platform.isWindows && !_isDisposed) {
      return EqualizerDeviceInfo(
        bandCount: desktopBands.length,
        centerFrequenciesHz: desktopBands,
        minDecibels: -12,
        maxDecibels: 12,
      );
    }
    final eq = _equalizer;
    if (_isDisposed || eq == null) return null;
    try {
      final params = await eq.parameters.timeout(const Duration(seconds: 3));
      return EqualizerDeviceInfo(
        bandCount: params.bands.length,
        centerFrequenciesHz: params.bands
            .map((b) => b.centerFrequency)
            .toList(growable: false),
        minDecibels: params.minDecibels,
        maxDecibels: params.maxDecibels,
      );
    } catch (e) {
      appLog('LirveloAudioHandler', 'getEqualizerInfo failed: $e');
      return null;
    }
  }

  Future<void> applyEqualizer({
    required bool enabled,
    required List<double> bandGainsDb,
  }) async {
    if (_isDisposed) return;
    _eqEnabled = enabled;
    _eqBandGainsDb = List<double>.unmodifiable(bandGainsDb);
    await _applyEqualizerInternal();
  }

  Future<void> _applyEqualizerInternal() => _applyEqualizerTo(_equalizer);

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

  Future<void> setDspBypassed(bool bypassed) async {
    if (_isDisposed) return;
    _dspBypassed = bypassed;
    if (bypassed) {
      try {
        await _equalizer?.setEnabled(false);
      } catch (e) {
        appLog('LirveloAudioHandler', 'disable equalizer on bypass failed: $e');
      }
      try {
        await _loudnessEnhancer?.setEnabled(false);
        await _loudnessEnhancer?.setTargetGain(0.0);
      } catch (e) {
        appLog('LirveloAudioHandler', 'disable loudness on bypass failed: $e');
      }
      await _applyEffectiveVolume();
    } else {
      await _reapplyDspState();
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

  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    _setPlayIntent(false);
    _cancelIdlePauseTimer();
    _desktopFilterDebounce?.cancel();
    if (!_disposedSignal.isCompleted) {
      _disposedSignal.complete();
    }
    try {
      await _ready;
    } catch (_) {}
    await _interruptionSubscription?.cancel();
    await _noisySubscription?.cancel();
    await _detachPlayerSubscriptions();
    await _shuffleInProgress;
    await _player.dispose();
    await _stateController.close();
  }
}
