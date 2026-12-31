import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/library/library_refresh.dart';
import 'package:lirvelo/library/playlist_cover_service.dart';
import 'package:lirvelo/playback/equalizer_controller.dart';
import 'package:lirvelo/playback/just_audio_backend.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_session.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/playback/replay_gain_controller.dart';
import 'package:lirvelo/playback/widget_payload.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:lirvelo/theme/theme_controller.dart';

const _nativeLibraryChannel = MethodChannel('com.lirvelo.app/library');
const _nativeWidgetChannel = MethodChannel('com.lirvelo.app/widgets');

const _kSessionShuffleKey = 'session_last_shuffle_enabled';

/// Bumped whenever the Cover Tile Android widget requests opening Now Playing.
final widgetOpenNowPlayingProvider =
    NotifierProvider<WidgetOpenNowPlayingNotifier, int>(
      WidgetOpenNowPlayingNotifier.new,
    );

class WidgetOpenNowPlayingNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void requestOpen() => state++;
}

final playbackControllerProvider =
    AsyncNotifierProvider<PlaybackController, PlaybackStateData>(
      PlaybackController.new,
    );

class PlaybackController extends AsyncNotifier<PlaybackStateData> {
  PlaybackBackend? _backend;
  String? _dbPath;
  PlaybackSessionStore? _sessionStore;
  StreamSubscription<PlaybackStateData>? _subscription;
  AppLifecycleListener? _lifecycleListener;
  DateTime _lastSaveTime = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _trailingSaveTimer;
  Timer? _widgetThemeDebounceTimer;
  bool _disposed = false;
  bool _initialized = false;
  bool _sessionRestored = false;
  bool _notificationPermissionPrompted = false;
  Future<void>? _notificationPermissionRequest;

  static const Duration positionSaveCadence = Duration(seconds: 60);

  String? _lastWidgetFingerprint;
  int _widgetPlaylistsRevision = 0;
  List<WidgetPlaylistShortcut> _cachedWidgetPlaylists = const [];
  List<int>? _lastSavedPersistentIds;
  bool? _lastSavedShuffle;
  RepeatMode? _lastSavedRepeatMode;
  bool _hasWrittenStructuralSnapshot = false;
  // QueueManager replaces its immutable snapshot on every queue edit.
  List<rust.Track>? _baselineQueue;
  // Non-null only while a partial restore still refers to the original revision.
  List<int>? _diskSlots;
  int _snapshotAttempt = 0;
  bool _retrySnapshot = false;
  int _baselineVersion = 0;
  Future<void>? _pendingSnapshot;

  @protected
  Future<PlaybackBackend> createBackend(String dbPath) => JustAudioBackend.init(
    dbPath: dbPath,
    readSkipSeconds: () =>
        _disposed ? 10 : ref.read(appSettingsProvider).skipSeconds,
  );

  @protected
  Future<String> resolveDatabasePath() => AppPaths.databasePath();

  @protected
  Future<rust.SavedPlaybackState?> loadSavedSessionFromStore(String dbPath) =>
      rust.loadPlaybackState(dbPath: dbPath);

  @protected
  Future<List<rust.Track>> resolveSessionTracks(String dbPath, List<int> ids) =>
      rust.getTracksByIds(dbPath: dbPath, ids: Int64List.fromList(ids));

  @protected
  Future<PlaybackSession?> readSessionSnapshot() => _sessionStore!.read();

  @protected
  DateTime Function() get sessionClock => DateTime.now;

  @protected
  Future<void> writeSessionSnapshot(PlaybackSession session) =>
      _sessionStore!.write(session);

  @protected
  Future<void> writeSessionPosition({
    required int? trackId,
    required int currentIndex,
    required int positionMs,
  }) => _sessionStore!.writePosition(
    trackId: trackId,
    currentIndex: currentIndex,
    positionMs: positionMs,
  );

  @protected
  Future<List<rust.Track>> loadWidgetLibraryTracks(String dbPath) =>
      rust.searchTracks(dbPath: dbPath, query: '');

  @protected
  Future<List<rust_pl.Playlist>> loadWidgetPlaylists(String dbPath) =>
      rust_pl.listPlaylists(dbPath: dbPath);

  @protected
  bool get supportsWidgetSync => Platform.isAndroid;

  @override
  Future<PlaybackStateData> build() async {
    _disposed = false;
    _initialized = false;
    _sessionRestored = false;
    ref.onDispose(() {
      _disposed = true;
      _initialized = false;
      _trailingSaveTimer?.cancel();
      _widgetThemeDebounceTimer?.cancel();
      _lifecycleListener?.dispose();
      _lifecycleListener = null;
      _subscription?.cancel();
    });

    _dbPath = await resolveDatabasePath();
    _sessionStore ??= PlaybackSessionStore(_dbPath!);

    if (_backend == null) {
      _backend = await createBackend(_dbPath!);
      ref.read(activePlaybackBackendProvider.notifier).setBackend(_backend);
      ref.read(equalizerControllerProvider);
      _subscription = _backend!.playbackStateStream.listen(_onStateChanged);
      _initWidgetChannel();
      _initReplayGainListener();
      _initWidgetSyncListeners();
      _initSettingsListener();
      _initAutoContinueFetcher();
      _initLifecycleFlush();
    }

    await _applyInitialPersistedRepeatAndSettings();
    await _refreshWidgetPlaylists();
    await restoreLastSession();

    _initialized = true;
    final current = _backend!.currentState;
    if (current.currentTrack != null) {
      _applyReplayGain();
    }
    _updateWidgetDataIfNeeded(current, force: true);
    unawaited(_consumePendingWidgetAction());
    unawaited(_syncInitialWidgetProgressState());
    return current;
  }

  /// Restores the last saved queue and position AT MOST ONCE per cold start,
  /// and never interrupts or overwrites an already-playing or non-empty session.
  @visibleForTesting
  Future<void> restoreLastSession() async {
    if (_sessionRestored || _disposed || _backend == null || _dbPath == null) {
      return;
    }
    if (_backend!.currentState.isPlaying ||
        _backend!.currentState.queue.isNotEmpty) {
      _sessionRestored = true;
      return;
    }
    _sessionRestored = true;

    try {
      bool canRestore() =>
          !_disposed &&
          ref.mounted &&
          _backend != null &&
          !_backend!.currentState.isPlaying &&
          _backend!.currentState.queue.isEmpty;

      final snapshot = await readSessionSnapshot();
      if (!canRestore()) return;
      final legacy = snapshot == null
          ? await loadSavedSessionFromStore(_dbPath!)
          : null;
      final ids =
          snapshot?.queueTrackIds ??
          legacy?.queueTrackIds.map((id) => id.toInt()).toList() ??
          const <int>[];
      if (!canRestore() || ids.isEmpty) return;

      final wasShuffled =
          snapshot?.shuffle ??
          (await SharedPreferences.getInstance()).getBool(
            _kSessionShuffleKey,
          ) ??
          false;
      if (!canRestore()) return;
      final tracks = await resolveSessionTracks(_dbPath!, ids);
      if (!canRestore() || tracks.isEmpty) return;

      final savedIndex = (snapshot?.currentIndex ?? legacy!.currentIndex).clamp(
        0,
        ids.length - 1,
      );
      final trackId = snapshot == null ? ids[savedIndex] : snapshot.trackId;
      // Keep the original occurrence when a track occurs twice in the queue.
      var resolvedIndex = 0;
      for (var i = 0; i < savedIndex && resolvedIndex < tracks.length; i++) {
        if (ids[i] == tracks[resolvedIndex].id.toInt()) resolvedIndex++;
      }

      final activeIndex =
          resolvedIndex < tracks.length &&
              tracks[resolvedIndex].id.toInt() == trackId
          ? resolvedIndex
          : tracks.indexWhere((track) => track.id.toInt() == trackId);
      final index = activeIndex >= 0
          ? activeIndex
          : resolvedIndex.clamp(0, tracks.length - 1);
      final positionMs = activeIndex >= 0
          ? (snapshot?.positionMs ?? legacy!.positionMs.toInt()).clamp(
              0,
              86400000,
            )
          : 0;
      if (snapshot != null) {
        await _backend!.setRepeatMode(snapshot.repeatMode);
        if (!canRestore()) return;
        await ref
            .read(appSettingsProvider.notifier)
            .setRepeatMode(snapshot.repeatMode);
        if (!canRestore()) return;
      }
      await _backend!.setQueue(
        tracks,
        initialIndex: index,
        initialPosition: Duration(milliseconds: positionMs),
        playImmediately: false,
        shuffle: wasShuffled,
        preserveOrderWhenShuffled: wasShuffled,
      );
      if (!_disposed &&
          snapshot != null &&
          _sessionStore!.committedRevision > 0) {
        _adoptRestoredQueue(_backend!.currentState, tracks, snapshot);
      }
    } catch (e, st) {
      appLog('PlaybackController', 'Failed to restore playback state: $e\n$st');
    }
  }

  void _adoptRestoredQueue(
    PlaybackStateData data,
    List<rust.Track> resolved,
    PlaybackSession disk,
  ) {
    if (data.queue.length != resolved.length ||
        data.isShuffleEnabled != disk.shuffle ||
        data.repeatMode != disk.repeatMode) {
      return;
    }
    // getTracksByIds retains order and every occurrence of each available ID.
    // Match occurrences, not just IDs, so a temporarily missing volume does
    // not force a destructive rewrite of the on-disk queue on pause.
    final ids = disk.queueTrackIds;
    final slots = resolved.length == ids.length ? null : <int>[];
    var slot = 0;
    for (var i = 0; i < resolved.length; i++) {
      final id = resolved[i].id.toInt();
      if (id < 0 || data.queue[i].id != id) return;
      while (slot < ids.length && ids[slot] != id) {
        slot++;
      }
      if (slot >= ids.length) return;
      slots?.add(slot);
      slot++;
    }
    _recordStructuralBaseline(data);
    _diskSlots = slots;
  }

  void _initLifecycleFlush() {
    _lifecycleListener?.dispose();
    _lifecycleListener = AppLifecycleListener(
      onInactive: _flushSessionNow,
      onPause: _flushSessionNow,
      onHide: _flushSessionNow,
      onDetach: _flushSessionNow,
    );
  }

  void _flushSessionNow() {
    if (_disposed || !_initialized) return;
    _trailingSaveTimer?.cancel();
    _trailingSaveTimer = null;
    final latest = state.value ?? _backend?.currentState;
    if (latest == null) return;
    _lastSaveTime = sessionClock();
    if (_hasStructuralChange(latest)) {
      _recordStructuralBaseline(latest);
      unawaited(_saveState(latest));
    } else if (latest.queue.isNotEmpty) {
      unawaited(_savePositionState(latest));
    }
  }

  Future<void> _applyInitialPersistedRepeatAndSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final repeatIdx =
          (prefs.getInt('settings_repeat_mode') ?? RepeatMode.off.index).clamp(
            0,
            RepeatMode.values.length - 1,
          );
      final autoContinue = prefs.getBool('settings_auto_continue') ?? true;
      final disableBuiltInDsp = prefs.getBool('disable_built_in_dsp') ?? false;
      _backend?.setAudioBehavior(autoContinue: autoContinue);
      await _backend?.setDspBypassed(disableBuiltInDsp);
      await _backend?.setRepeatMode(RepeatMode.values[repeatIdx]);
    } catch (e) {
      appLog(
        'PlaybackController',
        'Initial repeat/autoContinue sync failed: $e',
      );
    }
  }

  void _initAutoContinueFetcher() {
    _backend?.setAutoContinueTrackFetcher((excludeIds) async {
      if (_disposed || _dbPath == null) return const [];
      try {
        // Both play-all entry points start from the same unfiltered library.
        final all = await loadWidgetLibraryTracks(_dbPath!);
        if (_disposed || !ref.mounted) return const [];
        final filter = ref.read(libraryFilterProvider);
        return filter.applyToLibraryTracks(all);
      } catch (e) {
        appLog('PlaybackController', 'autoContinue fetcher failed: $e');
        return const [];
      }
    });
  }

  Future<void> _syncInitialWidgetProgressState() async {
    if (_disposed || !supportsWidgetSync) return;
    try {
      final raw = await _nativeWidgetChannel.invokeMethod<Object?>(
        'getWidgetProgressState',
      );
      if (!_disposed && raw != null) {
        handleWidgetProgressStateArguments(raw);
      }
    } on MissingPluginException {
      // Ignored in tests or non-Android platforms.
    } catch (e) {
      appLog('PlaybackController', 'getWidgetProgressState failed: $e');
    }
  }

  void _initSettingsListener() {
    void apply(AppSettings s) {
      if (_disposed) return;
      _backend?.setAudioBehavior(
        pauseOnNoisy: s.pauseOnNoisy,
        duckOnInterruption:
            s.interruptionBehavior == AudioInterruptionBehavior.duck,
        autoContinue: s.autoContinue,
      );
      unawaited(_backend?.setPlaybackSpeed(s.playbackSpeed));
      if (s.isLoaded) {
        final bypassed = s.disableBuiltInDsp;
        final future = _backend?.setDspBypassed(bypassed);
        if (future != null) {
          unawaited(
            future.then((_) {
              if (!_disposed && !bypassed) {
                unawaited(
                  ref
                      .read(equalizerControllerProvider.notifier)
                      .refreshDeviceInfo(),
                );
              }
            }),
          );
        }
      }
      if (s.isLoaded &&
          _backend != null &&
          _backend!.currentState.repeatMode != s.repeatMode) {
        unawaited(_backend!.setRepeatMode(s.repeatMode));
      }
      _syncAudioOffloadPolicy();
    }

    apply(ref.read(appSettingsProvider));
    ref.listen(appSettingsProvider, (_, next) => apply(next));
    ref.listen(equalizerControllerProvider.select((e) => e.enabled), (_, _) {
      _syncAudioOffloadPolicy();
    });
  }

  void _syncAudioOffloadPolicy() {
    if (_disposed || _backend == null) return;
    final settings = ref.read(appSettingsProvider);
    if (!settings.isLoaded) return;
    final eq = ref.read(equalizerControllerProvider);
    final rg = ref.read(replayGainControllerProvider);
    final desired = shouldEnableAudioOffload(
      experimentalAudioOffload: settings.experimentalAudioOffload,
      equalizerEnabled: eq.enabled,
      replayGainMode: rg.mode,
      replayGainPreAmpDb: rg.preAmpGainDb,
      playbackSpeed: settings.playbackSpeed,
      isAndroid: Platform.isAndroid,
      disableBuiltInDsp: settings.disableBuiltInDsp,
    );
    final future = _backend!.setAndroidAudioOffloadActive(desired);
    unawaited(
      future.then((_) {
        if (!_disposed && !desired) {
          unawaited(
            ref.read(equalizerControllerProvider.notifier).refreshDeviceInfo(),
          );
        }
      }),
    );
  }

  void _initWidgetSyncListeners() {
    ref.listen(themeControllerProvider, (_, _) {
      _widgetThemeDebounceTimer?.cancel();
      _widgetThemeDebounceTimer = Timer(const Duration(milliseconds: 300), () {
        if (_disposed || !ref.mounted) return;
        final current = state.value ?? _backend?.currentState;
        if (current != null) {
          _updateWidgetDataIfNeeded(current);
        }
      });
    });

    ref.listen(libraryRefreshProvider.select((event) => event.playlists), (
      _,
      _,
    ) {
      unawaited(
        _refreshWidgetPlaylists().then((_) {
          if (_disposed || !ref.mounted) return;
          final current = state.value ?? _backend?.currentState;
          if (current != null) {
            _updateWidgetDataIfNeeded(current);
          }
        }),
      );
    });

    ref.listen(playlistCoversProvider, (_, _) {
      unawaited(
        _refreshWidgetPlaylists().then((_) {
          if (_disposed) return;
          final current = state.value ?? _backend?.currentState;
          if (current != null) {
            _updateWidgetDataIfNeeded(current);
          }
        }),
      );
    });
  }

  Future<void> _refreshWidgetPlaylists() async {
    if (_disposed || _dbPath == null) return;
    final revision = ++_widgetPlaylistsRevision;
    try {
      final list = await loadWidgetPlaylists(_dbPath!);
      if (_disposed || revision != _widgetPlaylistsRevision) return;
      final covers = ref.read(playlistCoversProvider);
      final sorted = List<rust_pl.Playlist>.from(list)
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      _cachedWidgetPlaylists = sorted
          .take(3)
          .map(
            (p) => WidgetPlaylistShortcut(
              id: p.id.toInt(),
              name: p.name,
              trackCount: p.trackCount,
              coverPath: covers.coverPathFor(p.id.toInt()),
            ),
          )
          .toList(growable: false);
    } catch (e) {
      appLog('PlaybackController', '_refreshWidgetPlaylists failed: $e');
    }
  }

  void _onStateChanged(PlaybackStateData data) {
    if (_disposed || !_initialized || !ref.mounted) return;
    final prev = state.value;
    final trackChanged =
        data.currentTrack?.id != prev?.currentTrack?.id ||
        data.currentTrack?.coverPath != prev?.currentTrack?.coverPath ||
        data.currentIndex != prev?.currentIndex;
    final playingChanged = data.isPlaying != prev?.isPlaying;
    final pausedTransition = (prev?.isPlaying ?? false) && !data.isPlaying;
    final repeatChanged = data.repeatMode != prev?.repeatMode;
    final queueChanged =
        data.queue.length != prev?.queue.length ||
        data.currentIndex != prev?.currentIndex ||
        data.isShuffleEnabled != prev?.isShuffleEnabled;

    state = AsyncData(data);

    if (trackChanged) {
      _applyReplayGain();
    }

    if (repeatChanged &&
        ref.read(appSettingsProvider).repeatMode != data.repeatMode) {
      unawaited(
        ref.read(appSettingsProvider.notifier).setRepeatMode(data.repeatMode),
      );
    }

    final structuralChanged = _hasStructuralChange(data);
    if (structuralChanged) {
      _trailingSaveTimer?.cancel();
      _trailingSaveTimer = null;
      _lastSaveTime = sessionClock();
      _recordStructuralBaseline(data);
      unawaited(_saveState(data));
    } else if (trackChanged || playingChanged) {
      if (data.queue.isNotEmpty) {
        _schedulePositionSave(data, immediate: true);
      }
    } else if (data.queue.isNotEmpty && data.isPlaying) {
      _schedulePositionSave(data, immediate: false);
    }

    if (trackChanged || playingChanged || queueChanged) {
      _updateWidgetDataIfNeeded(data, force: pausedTransition || trackChanged);
    }
  }

  void _initReplayGainListener() {
    ref.listen(replayGainControllerProvider, (prev, next) {
      if (!_disposed) {
        _applyReplayGain();
        _syncAudioOffloadPolicy();
      }
    });
  }

  void _applyReplayGain() {
    if (_disposed || _backend == null) return;
    try {
      final track = state.value?.currentTrack ?? _backend?.currentState.currentTrack;
      if (track == null) return;

      final rgState = ref.read(replayGainControllerProvider);
      final multiplier = rgState.computeVolumeMultiplier(
        trackGainDb: track.replaygainTrackGain,
        albumGainDb: track.replaygainAlbumGain,
        trackPeak: track.replaygainTrackPeak,
      );

      unawaited(_backend!.setReplayGainMultiplier(multiplier));
    } catch (e, st) {
      appLog('PlaybackController', '_applyReplayGain failed: $e\n$st');
    }
  }

  Future<void> _consumePendingWidgetAction() async {
    if (_disposed || !supportsWidgetSync) return;
    try {
      final raw = await _nativeWidgetChannel.invokeMethod<Object?>(
        'getPendingWidgetAction',
      );
      if (!_disposed && raw != null) {
        await handleWidgetActionArguments(raw);
      }
    } on MissingPluginException {
      // Ignored in tests or non-Android platforms.
    } catch (e) {
      appLog('PlaybackController', 'getPendingWidgetAction failed: $e');
    }
  }

  void _initWidgetChannel() {
    _nativeWidgetChannel.setMethodCallHandler((call) async {
      if (_disposed) return;
      switch (call.method) {
        case 'onWidgetAction':
          await handleWidgetActionArguments(call.arguments);
          break;
        case 'onWidgetProgressState':
          handleWidgetProgressStateArguments(call.arguments);
          break;
      }
    });
  }

  @visibleForTesting
  void handleWidgetProgressStateArguments(Object? rawArgs) {
    if (_disposed || _backend == null || rawArgs is! Map) return;
    final args = Map<Object?, Object?>.from(rawArgs);
    final hasProgressWidget = args['hasProgressWidget'] == true;
    final isInteractive = args['isInteractive'] != false;
    final refreshNow = args['refreshNow'] == true;
    _backend!.setWidgetProgressPolicy(
      active: hasProgressWidget && isInteractive,
      refreshNow: refreshNow,
    );
  }

  @visibleForTesting
  Future<void> handleWidgetActionArguments(Object? rawArgs) async {
    if (_disposed) return;
    String? action;
    int? queueIndex;
    int? playlistId;

    if (rawArgs is String) {
      action = rawArgs;
    } else if (rawArgs is Map) {
      final args = Map<Object?, Object?>.from(rawArgs);
      action = args['action'] as String?;
      queueIndex = (args['queueIndex'] as num?)?.toInt();
      playlistId = (args['playlistId'] as num?)?.toInt();
    }

    switch (action) {
      case 'com.lirvelo.app.WIDGET_PREVIOUS':
        await previous();
        break;
      case 'com.lirvelo.app.WIDGET_PLAY_PAUSE':
        final hasQueue =
            (state.value?.queue.isNotEmpty ?? false) ||
            (_backend?.currentState.queue.isNotEmpty ?? false);
        if (hasQueue) {
          await togglePlayPause();
        } else {
          await _playAllLibraryShuffled();
        }
        break;
      case 'com.lirvelo.app.WIDGET_NEXT':
        await next();
        break;
      case 'com.lirvelo.app.WIDGET_TOGGLE_SHUFFLE':
        await toggleShuffle();
        break;
      case 'com.lirvelo.app.WIDGET_JUMP_QUEUE':
        if (queueIndex != null) {
          await jumpToIndex(queueIndex);
        }
        break;
      case 'com.lirvelo.app.WIDGET_PLAY_SHUFFLED_ALL':
        await _playAllLibraryShuffled();
        break;
      case 'com.lirvelo.app.WIDGET_PLAY_PLAYLIST':
        if (playlistId != null) {
          await _playPlaylistById(playlistId);
        }
        break;
      case 'com.lirvelo.app.WIDGET_OPEN_NOW_PLAYING':
        ref.read(widgetOpenNowPlayingProvider.notifier).requestOpen();
        break;
    }
  }

  Future<void> _playAllLibraryShuffled() async {
    if (_disposed || _dbPath == null) return;
    try {
      final rawTracks = await loadWidgetLibraryTracks(_dbPath!);
      if (_disposed) return;
      final filter = ref.read(libraryFilterProvider);
      final allowed = filter.applyToLibraryTracks(rawTracks);
      if (allowed.isNotEmpty) {
        await playShuffled(allowed);
      }
    } catch (e, st) {
      appLog('PlaybackController', '_playAllLibraryShuffled failed: $e\n$st');
    }
  }

  Future<void> _playPlaylistById(int playlistId) async {
    if (_disposed || _dbPath == null) return;
    try {
      final tracks = await rust_pl.getPlaylistTracks(
        dbPath: _dbPath!,
        playlistId: playlistId,
      );
      if (!_disposed && tracks.isNotEmpty) {
        await playTrackList(tracks, 0);
      }
    } catch (e, st) {
      appLog('PlaybackController', '_playPlaylistById failed: $e\n$st');
    }
  }

  void _updateWidgetDataIfNeeded(PlaybackStateData data, {bool force = false}) {
    if (_disposed || !supportsWidgetSync) return;
    final platformBrightness = PlatformDispatcher.instance.platformBrightness;
    final theme = ref
        .read(themeControllerProvider)
        .resolveForPlatform(platformBrightness);
    final payload = WidgetSyncPayload.fromState(
      playback: data,
      theme: theme,
      playlists: _cachedWidgetPlaylists,
    );
    final fingerprint = payload.computeFingerprint();
    if (!force && fingerprint == _lastWidgetFingerprint) return;
    _lastWidgetFingerprint = fingerprint;

    unawaited(
      _nativeWidgetChannel
          .invokeMethod<void>(
            'syncFullWidgetState',
            payload.toMethodChannelMap(force: force),
          )
          .catchError((Object e) {
            appLog('PlaybackController', 'syncFullWidgetState failed: $e');
          }),
    );
  }

  @visibleForTesting
  static ({
    List<int> queueTrackIds,
    int? trackId,
    int currentIndex,
    int positionMs,
    bool currentIsPersistent,
  })?
  projectPersistableSession(PlaybackStateData data) {
    if (data.queue.isEmpty) {
      return (
        queueTrackIds: const <int>[],
        trackId: null,
        currentIndex: 0,
        positionMs: 0,
        currentIsPersistent: false,
      );
    }
    final persistentIds = <int>[];
    final persistentOrigIndices = <int>[];
    for (var i = 0; i < data.queue.length; i++) {
      final id = data.queue[i].id.toInt();
      if (id >= 0) {
        persistentIds.add(id);
        persistentOrigIndices.add(i);
      }
    }
    // Pure transient external session: never overwrite the saved library queue.
    if (persistentIds.isEmpty) return null;

    final rawIndex = data.currentIndex.clamp(0, data.queue.length - 1);
    final exactPos = persistentOrigIndices.indexOf(rawIndex);
    if (exactPos >= 0) {
      return (
        queueTrackIds: persistentIds,
        trackId: persistentIds[exactPos],
        currentIndex: exactPos,
        positionMs: data.position.inMilliseconds,
        currentIsPersistent: true,
      );
    }
    var nearest = 0;
    var bestDist = (persistentOrigIndices[0] - rawIndex).abs();
    for (var i = 1; i < persistentOrigIndices.length; i++) {
      final dist = (persistentOrigIndices[i] - rawIndex).abs();
      if (dist < bestDist) {
        bestDist = dist;
        nearest = i;
      }
    }
    return (
      queueTrackIds: persistentIds,
      trackId: persistentIds[nearest],
      currentIndex: nearest,
      positionMs: 0,
      currentIsPersistent: false,
    );
  }

  void _recordStructuralBaseline(PlaybackStateData data) {
    final projected = projectPersistableSession(data);
    if (projected == null) return;
    _baselineVersion++;
    _diskSlots = null;
    _baselineQueue = data.queue;
    _lastSavedPersistentIds = projected.queueTrackIds;
    _lastSavedShuffle = data.isShuffleEnabled;
    _lastSavedRepeatMode = data.repeatMode;
    _hasWrittenStructuralSnapshot = true;
  }

  bool _hasStructuralChange(PlaybackStateData data) {
    if (identical(_baselineQueue, data.queue)) {
      return data.isShuffleEnabled != _lastSavedShuffle ||
          data.repeatMode != _lastSavedRepeatMode;
    }
    _baselineQueue = null;
    final projected = projectPersistableSession(data);
    if (projected == null) return false;
    if (!_hasWrittenStructuralSnapshot ||
        data.isShuffleEnabled != _lastSavedShuffle ||
        data.repeatMode != _lastSavedRepeatMode ||
        _lastSavedPersistentIds == null) {
      return true;
    }
    final prevIds = _lastSavedPersistentIds!;
    if (projected.queueTrackIds.length != prevIds.length) return true;
    for (var i = 0; i < projected.queueTrackIds.length; i++) {
      if (projected.queueTrackIds[i] != prevIds[i]) return true;
    }
    _baselineQueue = data.queue;
    return false;
  }

  void checkpointPlayingPosition() {
    final latest = state.value;
    if (latest != null && latest.isPlaying) {
      _schedulePositionSave(latest, immediate: true);
    }
  }

  void _schedulePositionSave(PlaybackStateData data, {required bool immediate}) {
    if (_disposed || _dbPath == null || data.queue.isEmpty) return;
    if (!identical(_baselineQueue, data.queue) &&
        projectPersistableSession(data) == null) {
      return;
    }

    if (!_hasWrittenStructuralSnapshot) {
      _trailingSaveTimer?.cancel();
      _trailingSaveTimer = null;
      _lastSaveTime = sessionClock();
      _recordStructuralBaseline(data);
      unawaited(_saveState(data));
      return;
    }

    final now = sessionClock();
    final elapsed = now.difference(_lastSaveTime);
    if (immediate || elapsed >= positionSaveCadence) {
      _trailingSaveTimer?.cancel();
      _trailingSaveTimer = null;
      _lastSaveTime = now;
      unawaited(_savePositionState(data));
      return;
    }

    if (_trailingSaveTimer == null || !_trailingSaveTimer!.isActive) {
      final remaining = positionSaveCadence - elapsed;
      _trailingSaveTimer = Timer(remaining, () {
        if (_disposed) return;
        _trailingSaveTimer = null;
        _lastSaveTime = sessionClock();
        final latest = state.value;
        if (latest != null && latest.isPlaying && latest.queue.isNotEmpty) {
          unawaited(_savePositionState(latest));
        }
      });
    }
  }

  Future<void> _savePositionState(PlaybackStateData data) async {
    final baselineVersion = _baselineVersion;
    while (_pendingSnapshot != null) {
      await _pendingSnapshot;
      if (_disposed || baselineVersion != _baselineVersion) return;
    }
    // Retry only on a real checkpoint, never on every position tick.
    if (_retrySnapshot) {
      await _saveState(data);
      return;
    }
    final projected = projectPersistableSession(data);
    if (_disposed ||
        _dbPath == null ||
        projected == null ||
        projected.queueTrackIds.isEmpty ||
        !projected.currentIsPersistent) {
      return;
    }
    final slots = _diskSlots;
    if (slots != null &&
        !identical(_baselineQueue, data.queue) &&
        !listEquals(projected.queueTrackIds, _lastSavedPersistentIds)) {
      return;
    }
    try {
      await writeSessionPosition(
        trackId: projected.trackId,
        currentIndex: slots?[projected.currentIndex] ?? projected.currentIndex,
        positionMs: projected.positionMs,
      );
    } catch (e, st) {
      appLog('PlaybackController', '_savePositionState failed: $e', e, st);
    }
  }

  Future<void> _saveState(PlaybackStateData data) async {
    final projected = projectPersistableSession(data);
    if (_disposed || _dbPath == null || projected == null) return;
    final attempt = ++_snapshotAttempt;
    _retrySnapshot = false;
    final done = Completer<void>();
    _pendingSnapshot = done.future;
    try {
      await writeSessionSnapshot(
        PlaybackSession(
          queueTrackIds: projected.queueTrackIds,
          trackId: projected.trackId,
          currentIndex: projected.currentIndex,
          positionMs: projected.positionMs,
          shuffle: data.isShuffleEnabled,
          repeatMode: data.repeatMode,
        ),
      );
    } catch (e, st) {
      if (attempt == _snapshotAttempt) _retrySnapshot = true;
      appLog('PlaybackController', '_saveState failed: $e', e, st);
    } finally {
      if (identical(_pendingSnapshot, done.future)) {
        _pendingSnapshot = null;
      }
      done.complete();
    }
  }

  @protected
  bool get supportsNotificationPermission => Platform.isAndroid;

  Future<void> requestNotificationPermission() {
    if (_disposed ||
        !supportsNotificationPermission ||
        _notificationPermissionPrompted) {
      return Future<void>.value();
    }
    final inFlight = _notificationPermissionRequest;
    if (inFlight != null) {
      return inFlight;
    }
    final request = _performNotificationPermissionRequest();
    _notificationPermissionRequest = request;
    return request;
  }

  Future<void> _performNotificationPermissionRequest() async {
    try {
      final status = await _nativeLibraryChannel.invokeMethod<String>(
        'requestNotificationPermission',
      );
      if (!_disposed &&
          (status == 'granted' ||
              status == 'denied' ||
              status == 'permanentlyDenied')) {
        _notificationPermissionPrompted = true;
      }
    } on MissingPluginException {
      // Headless startup (e.g. WidgetActionActivity) has no MainActivity.
    } on PlatformException catch (e) {
      appLog(
        'PlaybackController',
        'requestNotificationPermission deferred: ${e.code}',
      );
    } catch (e) {
      appLog('PlaybackController', 'requestNotificationPermission failed: $e');
    } finally {
      _notificationPermissionRequest = null;
    }
  }

  Future<void> skipTo(int index) async {
    await _backend?.jumpToIndex(index);
  }

  Future<void> playTrackList(List<rust.Track> tracks, int index) async {
    if (_backend == null || tracks.isEmpty) return;
    unawaited(requestNotificationPermission());
    await _backend!.setQueue(
      tracks,
      initialIndex: index,
      playImmediately: true,
      shuffle: false,
      pickRandomStart: false,
    );
  }

  /// Starts playback of [tracks] in shuffle mode from a truly random track.
  Future<void> playShuffled(List<rust.Track> tracks) async {
    if (_backend == null || tracks.isEmpty) return;
    unawaited(requestNotificationPermission());
    await _backend!.setQueue(
      tracks,
      initialIndex: 0,
      playImmediately: true,
      shuffle: true,
      pickRandomStart: true,
    );
  }

  Future<void> togglePlayPause() async {
    if (_backend == null) return;
    final current = state.value;
    if (current == null || current.queue.isEmpty) return;
    if (current.isPlaying) {
      await _backend!.pause();
    } else {
      unawaited(requestNotificationPermission());
      await _backend!.play();
    }
  }

  Future<void> play() async {
    if (_backend == null) return;
    unawaited(requestNotificationPermission());
    await _backend!.play();
  }

  Future<void> pause() async {
    if (_backend == null) return;
    await _backend!.pause();
  }

  Future<void> seek(Duration position) async {
    if (_backend == null) return;
    await _backend!.seek(position);
    final latest = state.value ?? _backend!.currentState;
    if (latest.queue.isNotEmpty) {
      _schedulePositionSave(latest.copyWith(position: position), immediate: true);
    }
  }

  Future<void> next() async {
    if (_backend == null) return;
    unawaited(requestNotificationPermission());
    await _backend!.next();
  }

  Future<void> previous() async {
    if (_backend == null) return;
    unawaited(requestNotificationPermission());
    await _backend!.previous();
  }

  Future<void> jumpToIndex(int index) async {
    if (_backend == null) return;
    unawaited(requestNotificationPermission());
    await _backend!.jumpToIndex(index);
  }

  Future<void> setShuffleMode(bool enabled) async {
    if (_backend == null) return;
    await _backend!.setShuffleMode(enabled);
  }

  Future<void> toggleShuffle() async {
    if (_backend == null) return;
    final current = state.value;
    if (current == null) return;
    await _backend!.setShuffleMode(!current.isShuffleEnabled);
  }

  Future<void> toggleRepeat() async {
    if (_backend == null) return;
    final current = state.value;
    if (current == null) return;
    final nextMode = switch (current.repeatMode) {
      RepeatMode.off => RepeatMode.all,
      RepeatMode.all => RepeatMode.one,
      RepeatMode.one => RepeatMode.off,
    };
    await ref.read(appSettingsProvider.notifier).setRepeatMode(nextMode);
    await _backend!.setRepeatMode(nextMode);
  }

  Future<void> setVolume(double volume) async {
    if (_backend == null) return;
    await _backend!.setVolume(volume);
  }

  Future<void> setMuted(bool muted) async {
    if (_backend == null) return;
    await _backend!.setMuted(muted);
  }

  Future<void> toggleMute() async {
    if (_backend == null) return;
    final current = state.value;
    await _backend!.setMuted(!(current?.isMuted ?? false));
  }

  void clearError() {
    _backend?.clearError();
  }

  Future<void> playNext(rust.Track track) async {
    if (_backend == null) return;
    unawaited(requestNotificationPermission());
    await _backend!.playNext(track);
  }

  Future<void> addToQueue(rust.Track track) async {
    if (_backend == null) return;
    unawaited(requestNotificationPermission());
    await _backend!.addToQueue(track);
  }

  Future<void> addAllToQueue(List<rust.Track> tracks) async {
    if (_backend == null) return;
    unawaited(requestNotificationPermission());
    await _backend!.addAllToQueue(tracks);
  }

  Future<void> reorderQueue(int oldIndex, int newIndex) async {
    if (_backend == null) return;
    await _backend!.reorderQueue(oldIndex, newIndex);
  }

  Future<void> removeFromQueue(int index) async {
    if (_backend == null) return;
    await _backend!.removeFromQueue(index);
  }

  Future<void> clearQueueKeepingCurrent() async {
    if (_backend == null) return;
    await _backend!.clearQueueKeepingCurrent();
  }
}
