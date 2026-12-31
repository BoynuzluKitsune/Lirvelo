import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/playback/audio_handler_android_auto.dart';
import 'package:lirvelo/playback/audio_interruption_coordinator.dart';
import 'package:lirvelo/playback/desktop_filters.dart';
import 'package:lirvelo/playback/external_audio.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/playback/widget_payload.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;

import 'playback_debug.dart';

part 'audio_handler_audio_output.dart';
part 'audio_handler_completion.dart';
part 'audio_handler_lifecycle.dart';
part 'audio_handler_media_session.dart';
part 'audio_handler_shuffle.dart';
part 'audio_handler_transitions.dart';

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
    bool androidDspBypassed = false,
  }) : _ownsPlayer = true,
       activateAudioSession = null,
       initAudioSessionOverride = null,
       _androidOffloadActive = Platform.isAndroid && androidAudioOffloadActive,
       _dspBypassed = androidDspBypassed,
       _androidEffectsAttached =
           Platform.isAndroid &&
           !androidAudioOffloadActive &&
           !androidDspBypassed {
    if (Platform.isAndroid) {
      final bundle = _buildAndroidPlayerBundle(
        offloadEnabled: _androidOffloadActive,
        attachAudioEffects: _androidEffectsAttached,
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
        handleAudioSessionActivation: false,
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
       _androidOffloadActive = false,
       _androidEffectsAttached = false {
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
  final Set<Completer<void>> _pendingOperations = <Completer<void>>{};
  @visibleForTesting
  int get pendingOperationsCountForTest => _pendingOperations.length;
  bool _androidOffloadActive;
  bool _androidEffectsAttached;
  AndroidEqualizer? _equalizer;
  AndroidLoudnessEnhancer? _loudnessEnhancer;
  late AudioPlayer _player;

  @visibleForTesting
  bool get androidEffectsAttachedForTest => _androidEffectsAttached;

  @visibleForTesting
  Future<AudioPlayer> Function(bool offloadEnabled)? offloadPlayerFactoryForTest;

  @visibleForTesting
  Future<AudioPlayer> Function({
    required bool offloadEnabled,
    required bool attachAudioEffects,
  })? androidPlayerFactoryForTest;

  @visibleForTesting
  bool? androidOffloadPlatformOverride;

  @visibleForTesting
  bool? androidAudioFocusPlatformOverride;

  @visibleForTesting
  Future<bool> Function()? sessionSetActiveForTest;

  bool get _isAndroidAudioFocusPlatform =>
      androidAudioFocusPlatformOverride ?? Platform.isAndroid;

  bool get _supportsAndroidOffload =>
      androidOffloadPlatformOverride ?? Platform.isAndroid;

  ({
    AudioPlayer player,
    AndroidEqualizer? equalizer,
    AndroidLoudnessEnhancer? loudnessEnhancer,
  })
  _buildAndroidPlayerBundle({
    required bool offloadEnabled,
    required bool attachAudioEffects,
  }) {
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
    if (!attachAudioEffects) {
      return (
        player: AudioPlayer(
          handleInterruptions: false,
          androidApplyAudioAttributes: true,
          handleAudioSessionActivation: false,
          audioLoadConfiguration: _audioLoadConfiguration,
          androidAudioOffloadPreferences: const AndroidAudioOffloadPreferences(
            audioOffloadMode: AndroidAudioOffloadMode.disabled,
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
        handleAudioSessionActivation: false,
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
  @visibleForTesting
  void Function(bool, List<double>)? onEqualizerAppliedForTest;
  bool _eqEnabled = false;
  List<double> _eqBandGainsDb = const [];
  bool _dspBypassed = false;
  bool _isMuted = false;
  bool _autoContinue = true;
  @visibleForTesting
  Future<void> Function(int trackId)? recordPlayOverrideForTest;
  int _accumulatedPlayMs = 0;
  Duration? _lastPlayStatsPosition;
  int? _playStatsTrackId;
  int? _playStatsIndex;
  int _playStatsQueueGen = -1;
  bool _recordedPlayForCurrentTrack = false;

  void _resetPlayStatsTracking() {
    _recordedPlayForCurrentTrack = false;
    _accumulatedPlayMs = 0;
    _lastPlayStatsPosition = null;
    _playStatsTrackId = null;
    _playStatsIndex = null;
    _playStatsQueueGen = -1;
  }
  // Reserve relative skips synchronously in QueueManager. Only the newest
  // target may seek after an earlier native operation drains.
  Timer? _identityTimer;
  int _identityRevision = 0;
  Object? _observedAdapter;
  StreamSubscription<int>? _nativeIndices;
  (int, int, int)? _repairAttempt;
  int _skipGeneration = 0;
  int _queueGeneration = 0;
  int? _requestedIndex;
  bool _requestedUserInitiated = true;
  int? _confirmedIndex;
  (int, int, AudioSource)? _departedSource;

  int resetTransitionIdentity({bool replacing = false}) {
    _identityRevision++;
    _identityTimer?.cancel();
    _repairAttempt = null;
    _departedSource = null;
    _confirmedIndex = null;
    _confirmedQueueGeneration = ++_queueGeneration;
    if (!replacing && _queueManager.currentTrack != null) {
      _confirmedIndex = _queueManager.currentIndex;
    }
    return _queueGeneration;
  }
  int _confirmedQueueGeneration = 0;
  bool _jumpWorkerScheduled = false;
  final List<({int queueGen, Completer<bool> completer})> _pendingJumpWaiters =
      <({int queueGen, Completer<bool> completer})>[];
  bool _wantsPlayback = false;
  int _playIntentRevision = 0;
  Future<void> _transitionTail = Future.value();
  static final Object _transitionZoneKey = Object();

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
  Future<void>? _idleRelease;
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

  late final _auto = AndroidAutoBrowser(
    AutoLibrary(() => _dbPath),
    (tracks, index) => setQueue(tracks, initialIndex: index, shuffle: false),
  );

  @override
  Future<List<MediaItem>> getChildren(String parentMediaId, [Map<String, dynamic>? options]) =>
      _auto.getChildren(parentMediaId, options);

  @override
  Future<void> playFromMediaId(String mediaId, [Map<String, dynamic>? extras]) =>
      _auto.playFromMediaId(mediaId);

  @override
  Future<List<MediaItem>> search(String query, [Map<String, dynamic>? extras]) =>
      _auto.search(query, extras);

  @override
  Future<void> playFromSearch(String query, [Map<String, dynamic>? extras]) =>
      _auto.playFromSearch(query);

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
      if (_idleRelease != null) await _idleRelease;
      if (_isDisposed) return;
      await _player.setSpeed(speed.clamp(0.75, 2.0));
      _updateAudioServicePlaybackState();
    } catch (e) {
      appLog('LirveloAudioHandler', 'setPlaybackSpeed failed: $e');
    }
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

  Future<void> setSleepFadeGain(double gain) async {
    if (gain == _sleepFadeGain || _isDisposed) return;
    _sleepFadeGain = gain;
    await _applyEffectiveVolume();
  }

  void clearError() {
    if (_currentState.errorMessage != null) {
      _updateState(clearError: true);
    }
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

      final sources = _player.audioSources;
      if (sources.isNotEmpty) {
        if (index >= sources.length) return;
        final source = sources[index];
        if (source is IndexedAudioSource && source.tag is MediaItem &&
            (source.tag as MediaItem).id != effective[index].id.toString()) {
          return;
        }
      }
      if (_confirmedIndex != null &&
          _confirmedQueueGeneration == _queueGeneration &&
          index != _confirmedIndex) {
        final isRepeatAllWrap =
            _queueManager.repeatMode == RepeatMode.all &&
            index == 0 &&
            _confirmedIndex == effective.length - 1;
        final isBackwardsRegression =
            index < _confirmedIndex! && !isRepeatAllWrap;
        // A delayed snapshot of the departed playlist entry may arrive
        // after a burst of Previous commands. Its natural successor is valid.
        final staleDeparture = sources.isNotEmpty &&
            _departedSource == (_queueGeneration, _skipGeneration, sources[index]) &&
            index != _confirmedIndex! + 1 && !isRepeatAllWrap;
        if (isBackwardsRegression || staleDeparture) {
          return;
        }
      }

      final prevIndex = _queueManager.currentIndex;
      final prevTrackId = _queueManager.currentTrack?.id.toInt();
      _queueManager.jumpToIndex(index);
      _confirmedIndex = index;
      _confirmedQueueGeneration = _queueGeneration;
      final track = _queueManager.currentTrack;
      final trackId = track?.id.toInt();
      final indexChanged = index != prevIndex;
      if (indexChanged) {
        _departedSource = null;
        _repairAttempt = null;
        _scheduleIdentityCheck();
      }
      final trackChanged = trackId != prevTrackId;
      if (indexChanged || trackChanged) {
        _resetPlayStatsTracking();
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

  @visibleForTesting
  MediaItem trackToMediaItemForTest(rust.Track track) =>
      _trackToMediaItem(track);

  Future<bool> _validateTrackFile(rust.Track track) async {
    if (isExternalContent(track)) return true;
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

    final queueGeneration = resetTransitionIdentity(replacing: true);
    final generation = ++_skipGeneration;
    _requestedIndex = null;
    _requestedUserInitiated = false;
    _failedTrackIds.clear();
    _consecutiveErrorCount = 0;
    _resetPlayStatsTracking();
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
    _lastPlayStatsPosition = null;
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
    _lastPlayStatsPosition = null;
    _cancelIdlePauseTimer();
    _identityTimer?.cancel();
    _identityRevision++;
    _skipGeneration++;
    _queueGeneration++;
    _interruption.onManualStop();
    if (_idleRelease != null) await _idleRelease;
    if (_isDisposed || _wantsPlayback) return;
    try {
      await _player.stop();
    } catch (e, st) {
      appLog('LirveloAudioHandler', 'stop failed: $e\n$st');
    }
    if (_isAndroidAudioFocusPlatform) {
      await _deactivateAudioSession();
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
    _lastPlayStatsPosition = null;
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
        final qGen = resetTransitionIdentity(replacing: true);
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
      resetTransitionIdentity();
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
        final qGen = resetTransitionIdentity(replacing: true);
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
      resetTransitionIdentity();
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
        final qGen = resetTransitionIdentity(replacing: true);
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
      resetTransitionIdentity();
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
      resetTransitionIdentity();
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
      resetTransitionIdentity();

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
          _resetPlayStatsTracking();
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
      resetTransitionIdentity();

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
    _resetPlayStatsTracking();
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
    _pendingJumpWaiters.add((queueGen: _queueGeneration, completer: waiter));
    _scheduleJumpWorker();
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
  int _desktopFilterRevision = 0;

  @visibleForTesting
  Future<void> Function(String graph)? applyDesktopFiltersOverrideForTest;

  @visibleForTesting
  bool? desktopFiltersPlatformOverride;

  bool get _useDesktopFilters =>
      desktopFiltersPlatformOverride ?? Platform.isWindows;

  Future<EqualizerDeviceInfo?> getEqualizerInfo() async {
    if (_useDesktopFilters && !_isDisposed) {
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

  Future<void> setDspBypassed(bool bypassed) async {
    if (_isDisposed) return;
    _dspBypassed = bypassed;
    final canReconfigureEffects =
        _supportsAndroidOffload &&
        !_androidOffloadActive &&
        (_ownsPlayer ||
            androidPlayerFactoryForTest != null ||
            offloadPlayerFactoryForTest != null);
    if (canReconfigureEffects) {
      await _serializeTransition(
        () => _reconfigureAndroidPlayerUnlocked(
          offloadEnabled: false,
          attachAudioEffects: !bypassed,
        ),
      );
      return;
    }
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

  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    _identityTimer?.cancel();
    await _nativeIndices?.cancel();
    _setPlayIntent(false);
    _cancelIdlePauseTimer();
    _desktopFilterDebounce?.cancel();
    _desktopFilterDebounce = null;
    _desktopFilterRevision++;
    _requestedIndex = null;
    _requestedUserInitiated = false;
    final pendingOps = List<Completer<void>>.of(_pendingOperations);
    _pendingOperations.clear();
    for (final op in pendingOps) {
      if (!op.isCompleted) op.complete();
    }
    final jumpWaiters = List<({int queueGen, Completer<bool> completer})>.of(
      _pendingJumpWaiters,
    );
    _pendingJumpWaiters.clear();
    for (final w in jumpWaiters) {
      if (!w.completer.isCompleted) w.completer.complete(false);
    }
    try {
      await _ready;
    } catch (_) {}
    await _interruptionSubscription?.cancel();
    await _noisySubscription?.cancel();
    await _detachPlayerSubscriptions();
    await _shuffleInProgress;
    await _idleRelease;
    if (_isAndroidAudioFocusPlatform) {
      await _deactivateAudioSession();
    }
    await _player.dispose();
    await _stateController.close();
  }
}
