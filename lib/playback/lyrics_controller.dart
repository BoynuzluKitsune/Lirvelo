import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/core/online_consent.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/lyrics.dart' as rust_lyrics;

enum TransliterationMode { off, under, latin }

class LyricsState {
  const LyricsState({
    this.trackId,
    this.lyrics,
    this.mode = TransliterationMode.off,
    this.isLoading = false,
    this.error,
    this.isBulkDownloading = false,
    this.bulkProcessed = 0,
    this.bulkTotal = 0,
    this.bulkSynced = 0,
    this.bulkPlain = 0,
    this.bulkInstrumental = 0,
    this.bulkFailed = 0,
    this.bulkSkipped = 0,
    this.bulkWasCancelled = false,
    this.bulkHadError = false,
    this.bulkNotFound = 0,
    this.coverage,
  });

  final int? trackId;
  final rust_lyrics.LyricsResult? lyrics;
  final TransliterationMode mode;
  final bool isLoading;
  final String? error;
  final bool isBulkDownloading;
  final int bulkProcessed;
  final int bulkTotal;
  final int bulkSynced;
  final int bulkPlain;
  final int bulkInstrumental;
  final int bulkFailed;
  final int bulkSkipped;
  final bool bulkWasCancelled;
  final bool bulkHadError;
  final int bulkNotFound;
  final rust_lyrics.LyricsCoverageStats? coverage;

  LyricsState copyWith({
    int? trackId,
    rust_lyrics.LyricsResult? lyrics,
    bool clearLyrics = false,
    TransliterationMode? mode,
    bool? isLoading,
    String? error,
    bool clearError = false,
    bool? isBulkDownloading,
    int? bulkProcessed,
    int? bulkTotal,
    int? bulkSynced,
    int? bulkPlain,
    int? bulkInstrumental,
    int? bulkFailed,
    int? bulkSkipped,
    bool? bulkWasCancelled,
    bool? bulkHadError,
    int? bulkNotFound,
    rust_lyrics.LyricsCoverageStats? coverage,
  }) {
    return LyricsState(
      trackId: trackId ?? this.trackId,
      lyrics: clearLyrics ? null : lyrics ?? this.lyrics,
      mode: mode ?? this.mode,
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : error ?? this.error,
      isBulkDownloading: isBulkDownloading ?? this.isBulkDownloading,
      bulkProcessed: bulkProcessed ?? this.bulkProcessed,
      bulkTotal: bulkTotal ?? this.bulkTotal,
      bulkSynced: bulkSynced ?? this.bulkSynced,
      bulkPlain: bulkPlain ?? this.bulkPlain,
      bulkInstrumental: bulkInstrumental ?? this.bulkInstrumental,
      bulkFailed: bulkFailed ?? this.bulkFailed,
      bulkSkipped: bulkSkipped ?? this.bulkSkipped,
      bulkWasCancelled: bulkWasCancelled ?? this.bulkWasCancelled,
      bulkHadError: bulkHadError ?? this.bulkHadError,
      bulkNotFound: bulkNotFound ?? this.bulkNotFound,
      coverage: coverage ?? this.coverage,
    );
  }
}

final lyricsControllerProvider =
    NotifierProvider<LyricsController, LyricsState>(LyricsController.new);

class LyricsController extends Notifier<LyricsState> {
  static const Duration kNetworkFetchDebounce = Duration(milliseconds: 1500);

  String? _dbPath;
  StreamSubscription<String>? _bulkSub;
  int _bulkGeneration = 0;
  bool _bulkStarting = false;
  bool _bulkAccepted = false;
  bool _bulkCancelRequested = false;
  Future<void>? _bulkCancelCall;

  @protected
  bool get hasBulkOnlineConsent => onlineConsent.value;

  @protected
  Stream<String> bulkDownloadFromBackend(String dbPath) =>
      rust_lyrics.bulkDownloadLyrics(dbPath: dbPath);

  @protected
  Future<void> persistCustomLyrics({
    required String dbPath,
    required int trackId,
    String? syncedLrc,
    String? plainLyrics,
    required String source,
  }) => rust_lyrics.saveCustomLyrics(
    dbPath: dbPath,
    trackId: trackId,
    syncedLrc: syncedLrc,
    plainLyrics: plainLyrics,
    source: source,
  );
  Timer? _networkDebounceTimer;
  int _loadRequestId = 0;
  bool _disposed = false;

  @protected
  Duration get networkDebounceDuration => kNetworkFetchDebounce;

  @protected
  Future<String?> resolveDbPath() async {
    if (_dbPath != null) return _dbPath;
    _dbPath = await AppPaths.databasePath();
    return _dbPath;
  }

  @protected
  Future<rust_lyrics.LyricsResult?> fetchLyricsFromBackend({
    required String dbPath,
    required int trackId,
    required bool allowNetwork,
    required bool forceRefresh,
  }) {
    return rust_lyrics.getLyrics(
      dbPath: dbPath,
      trackId: trackId,
      allowNetwork: allowNetwork,
      forceRefresh: forceRefresh,
    );
  }

  @protected
  Future<void> markTrackInstrumentalInBackend({
    required String dbPath,
    required int trackId,
  }) {
    return rust_lyrics.markTrackInstrumental(dbPath: dbPath, trackId: trackId);
  }

  @protected
  Future<void> cancelBulkDownloadInBackend() {
    return rust_lyrics.cancelBulkLyricsDownload();
  }

  Future<void> _ensureDb() async {
    _dbPath ??= await resolveDbPath();
  }

  @override
  LyricsState build() {
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      ++_bulkGeneration;
      _cancelPendingNetworkDebounce();
      _bulkSub?.cancel();
    });
    final initialTranslit = ref
        .read(appSettingsProvider)
        .japaneseTransliteration;
    _initListener();
    Future.microtask(() {
      if (_disposed) return;
      final currentTrackId = ref
          .read(playbackControllerProvider)
          .value
          ?.currentTrack
          ?.id;
      if (currentTrackId != null) {
        loadLyrics(currentTrackId.toInt());
      }
      refreshCoverage();
    });
    return LyricsState(
      mode: initialTranslit
          ? TransliterationMode.under
          : TransliterationMode.off,
    );
  }

  void _initListener() {
    ref.listen(
      playbackControllerProvider.select((s) => s.value?.currentTrack?.id),
      (prev, next) {
        if (next != null && next != prev) {
          loadLyrics(next.toInt());
        }
      },
    );
    ref.listen(appSettingsProvider.select((s) => s.japaneseTransliteration), (
      prev,
      next,
    ) {
      if (prev != next) {
        state = state.copyWith(
          mode: next ? TransliterationMode.under : TransliterationMode.off,
        );
      }
    });
  }

  void _cancelPendingNetworkDebounce() {
    _loadRequestId++;
    _networkDebounceTimer?.cancel();
    _networkDebounceTimer = null;
  }

  Future<void> loadLyrics(
    int trackId, {
    bool? allowNetwork,
    bool forceRefresh = false,
  }) async {
    _cancelPendingNetworkDebounce();
    final reqId = _loadRequestId;
    if (trackId < 0) {
      state = state.copyWith(trackId: trackId, clearLyrics: true, clearError: true, isLoading: false);
      return;
    }

    await _ensureDb();
    if (_disposed || _dbPath == null || reqId != _loadRequestId) return;

    final effectiveAllowNetwork =
        allowNetwork ?? ref.read(appSettingsProvider).autoFetchLyrics;

    // Immediate online fetch ONLY when explicitly force-refreshing;
    // normal track switches always resolve local cache/sidecar/embedded at 0ms
    // first, and debounce any online lookup by 1.5s to prevent bandwidth waste
    // during rapid skipping.
    if (forceRefresh) {
      state = state.copyWith(
        trackId: trackId,
        isLoading: true,
        clearError: true,
      );
      try {
        final res = await fetchLyricsFromBackend(
          dbPath: _dbPath!,
          trackId: trackId,
          allowNetwork: effectiveAllowNetwork,
          forceRefresh: true,
        );
        if (!_disposed && reqId == _loadRequestId && state.trackId == trackId) {
          state = state.copyWith(
            lyrics: res,
            clearLyrics: res == null,
            isLoading: false,
          );
        }
      } catch (e, st) {
        appLog(
          'LyricsController',
          'Error loading lyrics for track #$trackId',
          e,
          st,
        );
        if (!_disposed && reqId == _loadRequestId && state.trackId == trackId) {
          state = state.copyWith(isLoading: false, error: e.toString());
        }
      }
      return;
    }

    state = state.copyWith(
      trackId: trackId,
      isLoading: true,
      clearLyrics: state.trackId != trackId,
      clearError: true,
    );

    try {
      final localRes = await fetchLyricsFromBackend(
        dbPath: _dbPath!,
        trackId: trackId,
        allowNetwork: false,
        forceRefresh: false,
      );
      if (_disposed || reqId != _loadRequestId || state.trackId != trackId) {
        return;
      }

      if (localRes != null || !effectiveAllowNetwork) {
        state = state.copyWith(
          lyrics: localRes,
          clearLyrics: localRes == null,
          isLoading: false,
        );
        return;
      }

      // Avoid online requests for tracks the listener skips quickly.
      state = state.copyWith(clearLyrics: true, isLoading: false);
      _networkDebounceTimer?.cancel();
      _networkDebounceTimer = Timer(networkDebounceDuration, () {
        unawaited(_runDebouncedNetworkFetch(trackId, reqId));
      });
    } catch (e, st) {
      appLog(
        'LyricsController',
        'Error loading local lyrics for track #$trackId',
        e,
        st,
      );
      if (!_disposed && reqId == _loadRequestId && state.trackId == trackId) {
        state = state.copyWith(isLoading: false, error: e.toString());
      }
    }
  }

  Future<void> _runDebouncedNetworkFetch(int trackId, int reqId) async {
    if (_disposed ||
        reqId != _loadRequestId ||
        state.trackId != trackId ||
        _dbPath == null) {
      return;
    }
    if (!ref.read(appSettingsProvider).autoFetchLyrics) return;

    state = state.copyWith(trackId: trackId, isLoading: true, clearError: true);

    try {
      final res = await fetchLyricsFromBackend(
        dbPath: _dbPath!,
        trackId: trackId,
        allowNetwork: true,
        forceRefresh: false,
      );
      if (!_disposed && reqId == _loadRequestId && state.trackId == trackId) {
        state = state.copyWith(
          lyrics: res,
          clearLyrics: res == null,
          isLoading: false,
        );
      }
    } catch (e, st) {
      appLog(
        'LyricsController',
        'Error auto-fetching online lyrics for track #$trackId',
        e,
        st,
      );
      if (!_disposed && reqId == _loadRequestId && state.trackId == trackId) {
        state = state.copyWith(isLoading: false, error: e.toString());
      }
    }
  }

  Future<void> refreshLyrics() async {
    _cancelPendingNetworkDebounce();
    final reqId = _loadRequestId;

    final currentTrackId =
        state.trackId ??
        ref.read(playbackControllerProvider).value?.currentTrack?.id.toInt();
    if (currentTrackId == null) return;
    await _ensureDb();
    if (_disposed || _dbPath == null || reqId != _loadRequestId) return;
    state = state.copyWith(
      trackId: currentTrackId,
      isLoading: true,
      clearError: true,
    );
    try {
      final res = await rust_lyrics.refetchTrackLyrics(
        dbPath: _dbPath!,
        trackId: currentTrackId,
      );
      if (!_disposed &&
          reqId == _loadRequestId &&
          state.trackId == currentTrackId) {
        state = state.copyWith(
          lyrics: res,
          clearLyrics: res == null,
          isLoading: false,
        );
      }
    } catch (e, st) {
      appLog(
        'LyricsController',
        'refetchTrackLyrics failed for #$currentTrackId',
        e,
        st,
      );
      if (!_disposed &&
          reqId == _loadRequestId &&
          state.trackId == currentTrackId) {
        state = state.copyWith(isLoading: false, error: e.toString());
      }
    }
    unawaited(refreshCoverage());
  }

  /// Permanently marks [trackId] as instrumental (`source = 'manual_instrumental'`)
  /// so future playback never wastes bandwidth searching for lyrics.
  Future<void> markTrackInstrumental(int trackId) async {
    _cancelPendingNetworkDebounce();
    final reqId = _loadRequestId;

    await _ensureDb();
    if (_disposed || _dbPath == null || reqId != _loadRequestId) return;
    await markTrackInstrumentalInBackend(dbPath: _dbPath!, trackId: trackId);
    if (_disposed || reqId != _loadRequestId) return;

    final updated = rust_lyrics.LyricsResult(
      trackId: trackId,
      lines: const [],
      plainText: null,
      isSynced: false,
      isInstrumental: true,
      source: 'manual_instrumental',
    );
    if (state.trackId == null || state.trackId == trackId) {
      state = state.copyWith(
        trackId: trackId,
        lyrics: updated,
        isLoading: false,
        clearError: true,
      );
    }
    unawaited(refreshCoverage());
  }

  void setMode(TransliterationMode mode) {
    state = state.copyWith(mode: mode);
  }

  Future<List<rust_lyrics.LyricsCandidateDto>> searchCandidates({
    required String query,
    String? artist,
    int? durationSecs,
  }) async {
    return rust_lyrics.searchLyricsCandidates(
      query: query,
      artist: artist,
      durationSecs: durationSecs,
    );
  }

  Future<void> applyCustomLyrics({
    required int trackId,
    String? syncedLrc,
    String? plainLyrics,
    required String source,
  }) async {
    await _ensureDb();
    if (_disposed || _dbPath == null) return;
    await persistCustomLyrics(
      dbPath: _dbPath!,
      trackId: trackId,
      syncedLrc: syncedLrc,
      plainLyrics: plainLyrics,
      source: source,
    );
    if (_disposed || !ref.mounted) return;
    final activeId = ref
        .read(playbackControllerProvider)
        .value
        ?.currentTrack
        ?.id;
    if (activeId?.toInt() == trackId) {
      await loadLyrics(trackId, allowNetwork: false);
    }
    if (!_disposed) unawaited(refreshCoverage());
  }

  Future<rust_lyrics.LyricsCoverageStats?> getCoverageStats() async {
    await _ensureDb();
    if (_dbPath == null) return null;
    try {
      return await rust_lyrics.getLyricsCoverage(dbPath: _dbPath!);
    } catch (e) {
      appLog('LyricsController', 'Coverage error', e);
      return null;
    }
  }

  Future<void> refreshCoverage() async {
    final stats = await getCoverageStats();
    if (!_disposed && stats != null) {
      state = state.copyWith(coverage: stats);
    }
  }

  Future<void> startBulkDownload() async {
    if (_disposed ||
        state.isBulkDownloading ||
        _bulkCancelCall != null ||
        !hasBulkOnlineConsent) {
      return;
    }
    final generation = ++_bulkGeneration;
    bool current() => !_disposed && generation == _bulkGeneration;
    _bulkAccepted = false;
    _bulkCancelRequested = false;
    _bulkStarting = true;
    state = state.copyWith(
      isBulkDownloading: true,
      bulkProcessed: 0,
      bulkTotal: 0,
      bulkSynced: 0,
      bulkPlain: 0,
      bulkInstrumental: 0,
      bulkNotFound: 0,
      bulkFailed: 0,
      bulkSkipped: 0,
      bulkWasCancelled: false,
      bulkHadError: false,
    );

    void finish({bool error = false}) {
      if (!current() || !state.isBulkDownloading) return;
      _bulkStarting = false;
      state = state.copyWith(isBulkDownloading: false, bulkHadError: error);
      unawaited(refreshCoverage());
    }

    try {
      await _ensureDb();
      if (!current()) return;
      if (_dbPath == null || !hasBulkOnlineConsent) {
        finish();
        return;
      }
      await _bulkSub?.cancel();
      if (!current()) return;
      if (!hasBulkOnlineConsent) {
        finish();
        return;
      }
      _bulkStarting = false;
      _bulkSub = bulkDownloadFromBackend(_dbPath!).listen(
        (raw) {
          if (!current() || !state.isBulkDownloading) return;
          try {
            final map = jsonDecode(raw) as Map<String, dynamic>;
            int count(String key) => map[key] as int? ?? 0;
            final finished = map['finished'] == true;
            _bulkAccepted = !finished;
            state = state.copyWith(
              isBulkDownloading: !finished,
              bulkTotal: count('total'),
              bulkProcessed: count('processed'),
              bulkSynced: count('success_synced'),
              bulkPlain: count('success_plain'),
              bulkInstrumental: count('instrumental_count'),
              bulkNotFound: count('not_found'),
              bulkFailed: count('failed'),
              bulkSkipped: count('skipped'),
              bulkWasCancelled: map['cancelled'] == true,
              bulkHadError: map['error'] == true,
            );
            if (finished) {
              unawaited(refreshCoverage());
              final trackId = state.trackId;
              if (trackId != null) {
                unawaited(loadLyrics(trackId, allowNetwork: false));
              }
            } else if (_bulkCancelRequested) {
              unawaited(_sendBulkCancel());
            }
          } catch (error, stack) {
            appLog(
              'LyricsController',
              'Bulk progress parse error',
              error,
              stack,
            );
          }
        },
        onError: (Object error, StackTrace stack) {
          appLog('LyricsController', 'Bulk download failed', error, stack);
          finish(error: true);
        },
        onDone: () => finish(error: true),
      );
    } catch (error, stack) {
      appLog('LyricsController', 'Could not start bulk download', error, stack);
      finish(error: true);
    }
  }

  Future<void> _sendBulkCancel() {
    return _bulkCancelCall ??= Future.sync(cancelBulkDownloadInBackend)
        .onError((Object error, StackTrace stack) {
          appLog(
            'LyricsController',
            'Could not cancel bulk download',
            error,
            stack,
          );
        })
        .whenComplete(() {
          _bulkCancelRequested = false;
          _bulkCancelCall = null;
        });
  }

  Future<void> cancelBulkDownload() async {
    if (_disposed || !state.isBulkDownloading) return;
    if (_bulkStarting) {
      ++_bulkGeneration;
      _bulkStarting = false;
      state = state.copyWith(isBulkDownloading: false, bulkWasCancelled: true);
      return;
    }
    if (_bulkSub == null) {
      await _sendBulkCancel();
      if (!_disposed) {
        state = state.copyWith(
          isBulkDownloading: false,
          bulkWasCancelled: true,
        );
      }
      return;
    }
    _bulkCancelRequested = true;
    if (_bulkAccepted) await _sendBulkCancel();
  }

  Future<void> clearAll() async {
    _cancelPendingNetworkDebounce();

    await _ensureDb();
    if (_dbPath == null) return;
    await rust_lyrics.clearAllLyrics(dbPath: _dbPath!);
    refreshCoverage();
    if (state.trackId != null) {
      loadLyrics(state.trackId!, allowNetwork: false);
    }
  }

  /// Clears auto-fetched cached lyrics while preserving manually saved/custom lyrics
  /// and manually marked instrumental tracks. Returns the number of cleared entries.
  Future<int> clearAutoCache() async {
    await _ensureDb();
    if (_dbPath == null) return 0;
    final cleared = await rust_lyrics.clearAutoLyricsCache(dbPath: _dbPath!);
    unawaited(refreshCoverage());
    if (state.trackId != null) {
      unawaited(loadLyrics(state.trackId!, allowNetwork: false));
    }
    return cleared;
  }
}
