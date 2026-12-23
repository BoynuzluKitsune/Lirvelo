import 'package:lirvelo/library/desktop_library.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/library/library_refresh.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';

const _nativeLibraryChannel = MethodChannel('com.lirvelo.app/library');

class LibraryState {
  const LibraryState({
    this.permission = 'checking',
    this.tab = 0,
    this.query = '',
    this.tracks = const [],
    this.groups = const [],
    this.albums = const [],
    this.artists = const [],
    this.processed = 0,
    this.total = 0,
    this.found = 0,
    this.indexed = 0,
    this.skipped = 0,
    this.unreadable = 0,
    this.scanDurationMs = 0,
    this.scanning = false,
    this.error,
  });

  final String permission;
  final int tab;
  final String query;
  final List<rust.Track> tracks;
  final List<String> groups;
  final List<String> albums;
  final List<String> artists;
  final int processed;
  final int total;
  final int found;
  final int indexed;
  final int skipped;
  final int unreadable;
  final int scanDurationMs;
  final bool scanning;
  final String? error;

  LibraryState copyWith({
    String? permission,
    int? tab,
    String? query,
    List<rust.Track>? tracks,
    List<String>? groups,
    List<String>? albums,
    List<String>? artists,
    int? processed,
    int? total,
    int? found,
    int? indexed,
    int? skipped,
    int? unreadable,
    int? scanDurationMs,
    bool? scanning,
    String? error,
    bool clearError = false,
  }) => LibraryState(
    permission: permission ?? this.permission,
    tab: tab ?? this.tab,
    query: query ?? this.query,
    tracks: tracks ?? this.tracks,
    groups: groups ?? this.groups,
    albums: albums ?? this.albums,
    artists: artists ?? this.artists,
    processed: processed ?? this.processed,
    total: total ?? this.total,
    found: found ?? this.found,
    indexed: indexed ?? this.indexed,
    skipped: skipped ?? this.skipped,
    unreadable: unreadable ?? this.unreadable,
    scanDurationMs: scanDurationMs ?? this.scanDurationMs,
    scanning: scanning ?? this.scanning,
    error: clearError ? null : error ?? this.error,
  );
}

final libraryProvider = AsyncNotifierProvider<LibraryController, LibraryState>(
  LibraryController.new,
);

class LibraryJumpTarget {
  const LibraryJumpTarget({this.album, this.artist, this.nonce = 0});

  final String? album;
  final String? artist;
  final int nonce;
}

final libraryJumpTargetProvider =
    NotifierProvider<LibraryJumpTargetNotifier, LibraryJumpTarget>(
      LibraryJumpTargetNotifier.new,
    );

class LibraryJumpTargetNotifier extends Notifier<LibraryJumpTarget> {
  @override
  LibraryJumpTarget build() => const LibraryJumpTarget();

  void jumpToAlbum(String album) {
    state = LibraryJumpTarget(album: album, nonce: state.nonce + 1);
  }

  void jumpToArtist(String artist) {
    state = LibraryJumpTarget(artist: artist, nonce: state.nonce + 1);
  }

  void clear() {
    state = LibraryJumpTarget(nonce: state.nonce);
  }
}

class LibraryController extends AsyncNotifier<LibraryState> {
  String? _dbPath;
  String? _cacheDir;
  bool _scanInFlight = false;
  bool _scanForceFull = false;
  String _scanExcludedSignature = '';
  String? _activeScanId;

  bool get isScanInFlight => _scanInFlight;

  @protected
  Future<void> ensureDatabase() async {
    if (_dbPath != null && _cacheDir != null) return;
    _dbPath = await AppPaths.databasePath();
    _cacheDir = await AppPaths.cacheDir();
    await rust.initializeDatabase(dbPath: _dbPath!);
  }

  @protected
  Future<String> fetchPermissionStatus() async {
    if (defaultTargetPlatform == TargetPlatform.windows) {
      return (await desktopRoots()).isEmpty ? 'denied' : 'granted';
    }
    try {
      return await _nativeLibraryChannel.invokeMethod<String>(
            'permissionStatus',
          ) ??
          'denied';
    } on MissingPluginException {
      return 'denied';
    }
  }

  @protected
  Future<String> invokeRequestAudioPermission() async {
    if (defaultTargetPlatform == TargetPlatform.windows) {
      await chooseDesktopRoot();
      return fetchPermissionStatus();
    }
    return await _nativeLibraryChannel.invokeMethod<String>(
          'requestAudioPermission',
        ) ??
        'denied';
  }

  @protected
  Future<Map<Object?, Object?>> invokeQueryAudio() async {
    if (defaultTargetPlatform == TargetPlatform.windows) {
      return scanDesktopRoots();
    }
    final args = <String, Object?>{
      if (const bool.fromEnvironment('LIRVELO_SCAN_TIMING')) 'scanTiming': true,
      if (_scanForceFull) 'forceFull': true,
      if (_scanExcludedSignature.isNotEmpty)
        'excludedFoldersSignature': _scanExcludedSignature,
    };
    return await _nativeLibraryChannel.invokeMapMethod<Object?, Object?>(
          'queryAudio',
          args.isEmpty ? null : args,
        ) ??
        const {};
  }

  @protected
  Future<int> countAvailableTracks() async {
    await ensureDatabase();
    return rust.countAvailableTracks(dbPath: _dbPath!);
  }

  @protected
  Future<bool> invokeCommitScan(String scanId) async {
    if (defaultTargetPlatform == TargetPlatform.windows || scanId.isEmpty) {
      return false;
    }
    try {
      return await _nativeLibraryChannel.invokeMethod<bool>('commitScan', {
        'scanId': scanId,
      }) == true;
    } on MissingPluginException {
      // Ignored in tests/platforms without native scanner.
    } on PlatformException catch (e) {
      appLog('LibraryController', 'commitScan failed', e.code);
    }
    return false;
  }

  @protected
  Future<void> invokeDiscardScan(String scanId) async {
    if (defaultTargetPlatform == TargetPlatform.windows || scanId.isEmpty) {
      return;
    }
    try {
      await _nativeLibraryChannel.invokeMethod<void>('discardScan', {
        'scanId': scanId,
      });
    } on MissingPluginException {
      // Ignored in tests/platforms without native scanner.
    } on PlatformException catch (e) {
      appLog('LibraryController', 'discardScan failed', e.code);
    }
  }

  @protected
  Stream<String> invokeScanPaths({
    required String dbPath,
    required String cacheDir,
    required List<rust.MediaPath> paths,
    required List<rust.ScanVolume> volumes,
  }) {
    return rust.scanPaths(
      dbPath: dbPath,
      cacheDir: cacheDir,
      paths: paths,
      volumes: volumes,
    );
  }

  @protected
  Future<LibraryState> loadFromDatabase(LibraryState current) async {
    await ensureDatabase();
    final db = _dbPath!;
    final sort = AppSettingsController.readLibrarySort(
      await SharedPreferences.getInstance(),
    );
    final results = await Future.wait([
      rust.searchTracks(
        dbPath: db,
        query: current.query,
        sort: sort.tracks.name,
      ),
      rust.listAlbums(dbPath: db, query: current.query, sort: sort.albums.name),
      rust.listArtists(
        dbPath: db,
        query: current.query,
        sort: sort.artists.name,
      ),
    ]);
    return current.copyWith(
      tracks: results[0] as List<rust.Track>,
      albums: results[1] as List<String>,
      artists: results[2] as List<String>,
      clearError: true,
    );
  }

  @override
  Future<LibraryState> build() async {
    ref.onDispose(() {
      final id = _activeScanId;
      _activeScanId = null;
      if (id != null) {
        unawaited(invokeDiscardScan(id));
      }
    });
    ref.listen(libraryRefreshProvider.select((event) => event.backup), (_, _) {
      final loaded = state.value;
      if (loaded?.permission == 'granted') {
        unawaited(reloadSort());
      } else if (loaded == null && state.isLoading) {
        ref.invalidateSelf();
      }
    });
    try {
      await ensureDatabase();
    } catch (e, st) {
      appLog('LibraryController', 'database init failed', e, st);
      return LibraryState(permission: 'denied', error: 'Database error: $e');
    }

    String permission = 'denied';
    try {
      permission = await fetchPermissionStatus();
    } on PlatformException catch (e) {
      appLog('LibraryController', 'permissionStatus failed', e.code);
      return LibraryState(permission: 'denied', error: e.message ?? e.code);
    }

    final initial = LibraryState(permission: permission);
    if (permission == 'granted') {
      try {
        return await loadFromDatabase(initial);
      } catch (e, st) {
        appLog('LibraryController', 'initial load failed', e, st);
        return initial.copyWith(error: e.toString());
      }
    }
    return initial;
  }

  Future<void> setTab(int tab) async {
    final current = state.value ?? const LibraryState();
    if (current.tab == tab) return;
    state = AsyncData(current.copyWith(tab: tab));
  }

  void clearError() {
    final current = state.value;
    if (current != null && current.error != null) {
      state = AsyncData(current.copyWith(clearError: true));
    }
  }

  int _searchRevision = 0;
  String? _pendingQuery;

  Future<void> search(String query, {bool force = false}) async {
    final current = state.value ?? const LibraryState();
    if (!force && (_pendingQuery ?? current.query) == query) return;
    _pendingQuery = query;
    final revision = ++_searchRevision;
    try {
      final loaded = await loadFromDatabase(current.copyWith(query: query));
      if (ref.mounted && revision == _searchRevision) {
        final latest = state.value ?? current;
        state = AsyncData(
          latest.copyWith(
            query: query,
            tracks: loaded.tracks,
            albums: loaded.albums,
            artists: loaded.artists,
            clearError: true,
          ),
        );
      }
    } catch (e, st) {
      appLog('LibraryController', 'search failed', e, st);
      if (ref.mounted && revision == _searchRevision) {
        state = AsyncData(
          (state.value ?? current).copyWith(query: query, error: e.toString()),
        );
      }
    } finally {
      if (revision == _searchRevision) _pendingQuery = null;
    }
  }

  Future<void> reloadSort() =>
      search(_pendingQuery ?? state.value?.query ?? '', force: true);

  /// Re-checks Android audio permission (e.g. when returning from App Settings).
  Future<void> refreshPermission() async {
    final current = state.value ?? const LibraryState();
    try {
      final latest = await fetchPermissionStatus();
      if (latest == current.permission) return;
      if (latest == 'granted') {
        state = AsyncData(
          await loadFromDatabase(
            current.copyWith(permission: latest, clearError: true),
          ),
        );
        await scan();
      } else {
        state = AsyncData(current.copyWith(permission: latest));
      }
    } catch (e, st) {
      appLog('LibraryController', 'refreshPermission failed', e, st);
    }
  }

  Future<void> requestPermission() async {
    final current = state.value ?? const LibraryState();
    try {
      final permission = await invokeRequestAudioPermission();
      if (permission == 'granted') {
        state = AsyncData(
          await loadFromDatabase(
            current.copyWith(permission: permission, clearError: true),
          ),
        );
        await scan();
      } else {
        state = AsyncData(current.copyWith(permission: permission));
      }
    } on PlatformException catch (e) {
      appLog('LibraryController', 'requestPermission failed', e.code);
      state = AsyncData(current.copyWith(error: e.message ?? e.code));
    }
  }

  Future<void> openSettings() async {
    try {
      await _nativeLibraryChannel.invokeMethod<void>('openAppSettings');
    } on PlatformException catch (e) {
      appLog('LibraryController', 'openSettings failed', e.code);
    }
  }

  Future<void> forceFullScan() => _runScan(forceFull: true);

  Future<void> scan() => _runScan(forceFull: false);

  Future<void> _runScan({required bool forceFull}) async {
    if (_scanInFlight) return;
    _scanInFlight = true;
    _scanForceFull = forceFull;
    final excluded = ref.read(libraryFilterProvider).excludedFolders.toList()
      ..sort();
    _scanExcludedSignature = excluded.join('|');

    final stopwatch = Stopwatch()..start();
    final current = state.value ?? const LibraryState();
    var baseline = current;
    String? pendingScanId;

    String? extractScanId(Map<Object?, Object?> snap) {
      final raw = snap['scanId'];
      if (raw is String) {
        final trimmed = raw.trim();
        if (trimmed.isNotEmpty) return trimmed;
      }
      return null;
    }

    Future<void> discardPendingScan() async {
      final id = pendingScanId ?? _activeScanId;
      pendingScanId = null;
      _activeScanId = null;
      if (id != null) {
        await invokeDiscardScan(id);
      }
    }

    try {
      if (current.permission != 'granted') {
        final refreshed = await fetchPermissionStatus();
        if (!ref.mounted) return;
        if (refreshed != 'granted') {
          _scanInFlight = false;
          await requestPermission();
          return;
        }
        baseline = current.copyWith(permission: 'granted');
        state = AsyncData(baseline);
      }

      state = AsyncData(
        baseline.copyWith(
          scanning: true,
          processed: 0,
          total: 0,
          found: 0,
          indexed: 0,
          skipped: 0,
          unreadable: 0,
          scanDurationMs: 0,
          clearError: true,
        ),
      );
      await ensureDatabase();
      if (!ref.mounted) return;
      const reportTiming = bool.fromEnvironment('LIRVELO_SCAN_TIMING');
      final channelTimer = reportTiming ? (Stopwatch()..start()) : null;
      var snapshot = await invokeQueryAudio();
      if (!ref.mounted) {
        final id = extractScanId(snapshot);
        if (id != null) await invokeDiscardScan(id);
        return;
      }
      pendingScanId = extractScanId(snapshot);
      _activeScanId = pendingScanId;

      if (snapshot['incrementalNoop'] == true) {
        if (!forceFull && snapshot['permissionGranted'] == true) {
          final availableCount = await countAvailableTracks();
          if (!ref.mounted) {
            await discardPendingScan();
            return;
          }
          if (availableCount > 0) {
            final id = pendingScanId;
            pendingScanId = null;
            _activeScanId = null;
            if (id != null && !await invokeCommitScan(id) && ref.mounted) {
              throw ref.read(stringsProvider).scanSnapshotError;
            }
            stopwatch.stop();
            final durationMs = stopwatch.elapsedMilliseconds;
            if (ref.mounted) {
              state = AsyncData(
                (state.value ?? baseline).copyWith(
                  scanning: false,
                  scanDurationMs: durationMs,
                  clearError: true,
                ),
              );
            }
            appLog(
              'LibraryController',
              'incremental scan no-op in ${durationMs}ms',
            );
            return;
          }
          // DB has 0 available tracks: discard no-op state and force a full scan.
          await discardPendingScan();
          _scanForceFull = true;
          snapshot = await invokeQueryAudio();
          if (!ref.mounted) {
            final id = extractScanId(snapshot);
            if (id != null) await invokeDiscardScan(id);
            return;
          }
          pendingScanId = extractScanId(snapshot);
          _activeScanId = pendingScanId;
          if (snapshot['incrementalNoop'] == true) {
            await discardPendingScan();
            stopwatch.stop();
            if (ref.mounted) {
              state = AsyncData(
                (state.value ?? baseline).copyWith(
                  scanning: false,
                  scanDurationMs: stopwatch.elapsedMilliseconds,
                ),
              );
            }
            return;
          }
        } else {
          await discardPendingScan();
          stopwatch.stop();
          if (ref.mounted) {
            state = AsyncData(
              (state.value ?? baseline).copyWith(
                scanning: false,
                scanDurationMs: stopwatch.elapsedMilliseconds,
                permission: snapshot['permissionGranted'] == false
                    ? 'denied'
                    : null,
              ),
            );
          }
          return;
        }
      }
      if (channelTimer != null) {
        final nativeUs = snapshot['nativeQueryUs'];
        final roundTripUs = channelTimer.elapsedMicroseconds;
        debugPrint(
          'scan_timing channel_round_trip_us=$roundTripUs '
          'native_query_us=$nativeUs '
          'channel_and_dispatch_estimate_us=${nativeUs is int ? roundTripUs - nativeUs : 'unavailable'}',
        );
      }
      final rows = snapshot['files'];
      final volumeRows = snapshot['volumes'];
      var validSnapshot = rows is List && volumeRows is List;
      final paths = <rust.MediaPath>[];
      if (rows is List) {
        for (final row in rows) {
          if (row
              case {
                'path': final String path,
                'fileModified': final int modified,
              }
              when path.trim().isNotEmpty) {
            paths.add(rust.MediaPath(path: path, fileModified: modified));
          } else {
            validSnapshot = false;
          }
        }
      }
      final volumes = <rust.ScanVolume>[];
      final permissionGranted = snapshot['permissionGranted'] == true;
      if (volumeRows is List) {
        for (final row in volumeRows) {
          if (row
              case {
                'scope': final String scope,
                'completed': final bool completed,
              }
              when scope.isNotEmpty) {
            volumes.add(
              rust.ScanVolume(
                scope: scope,
                completed: completed && permissionGranted,
              ),
            );
          } else {
            validSnapshot = false;
          }
        }
      }

      if (!validSnapshot || !permissionGranted || !volumes.any((v) => v.completed)) {
        throw ref.read(stringsProvider).scanSnapshotError;
      }

      // Immediately reflect discovered total count so UI never sits at "0 / 0".
      state = AsyncData(
        (state.value ?? baseline).copyWith(
          scanning: true,
          processed: 0,
          total: paths.length,
          found: 0,
        ),
      );

      var sawFinishedWithoutError = false;
      String? streamError;
      await for (final raw in invokeScanPaths(
        dbPath: _dbPath ?? '',
        cacheDir: _cacheDir ?? '',
        paths: paths,
        volumes: volumes,
      )) {
        if (!ref.mounted) break;
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) continue;
        final eventError = decoded['error'] as String?;
        if (eventError != null && eventError.isNotEmpty) {
          streamError = eventError;
          sawFinishedWithoutError = false;
          continue;
        }
        final now = state.value ?? baseline;
        final nextTotal =
            (decoded['total_count'] as num?)?.toInt() ??
            (decoded['total'] as num?)?.toInt() ??
            now.total;
        final nextProcessed =
            (decoded['scanned_count'] as num?)?.toInt() ??
            (decoded['processed'] as num?)?.toInt() ??
            now.processed;
        final nextIndexed =
            (decoded['indexed'] as num?)?.toInt() ?? now.indexed;
        final nextSkipped =
            (decoded['skipped'] as num?)?.toInt() ?? now.skipped;
        final nextUnreadable =
            (decoded['unreadable'] as num?)?.toInt() ?? now.unreadable;
        final nextFound =
            (decoded['found_count'] as num?)?.toInt() ??
            (nextIndexed + nextSkipped - nextUnreadable).clamp(0, nextTotal);
        final finished = decoded['finished'] as bool? ?? false;
        if (finished) {
          sawFinishedWithoutError = true;
        }

        state = AsyncData(
          now.copyWith(
            processed: nextProcessed,
            total: nextTotal,
            found: nextFound,
            indexed: nextIndexed,
            skipped: nextSkipped,
            unreadable: nextUnreadable,
            scanning: !finished,
          ),
        );
      }

      if (!ref.mounted) {
        await discardPendingScan();
        return;
      }
      if (streamError != null) {
        await discardPendingScan();
        throw StateError(streamError);
      }
      if (sawFinishedWithoutError) {
        final id = pendingScanId;
        pendingScanId = null;
        _activeScanId = null;
        if (id != null) {
          if (!await invokeCommitScan(id) && ref.mounted) {
            throw ref.read(stringsProvider).scanSnapshotError;
          }
        }
      } else {
        await discardPendingScan();
      }

      stopwatch.stop();
      ArtworkThumbnail.clearCoverValidityCache();
      final latest = state.value ?? baseline;
      final durationMs = stopwatch.elapsedMilliseconds;
      final refreshTimer = reportTiming ? (Stopwatch()..start()) : null;
      final searchRevBeforeReload = _searchRevision;
      final reloaded = await loadFromDatabase(
        latest.copyWith(
          scanning: false,
          scanDurationMs: durationMs,
          permission: snapshot['permissionGranted'] == false ? 'denied' : null,
        ),
      );
      if (!ref.mounted) return;
      if (_searchRevision != searchRevBeforeReload) {
        // A newer search completed or started while reloading; preserve its results.
        state = AsyncData(
          (state.value ?? latest).copyWith(
            scanning: false,
            scanDurationMs: durationMs,
            permission: snapshot['permissionGranted'] == false
                ? 'denied'
                : null,
          ),
        );
      } else {
        state = AsyncData(
          reloaded.copyWith(
            error:
                snapshot['permissionGranted'] != false &&
                    paths.isEmpty &&
                    reloaded.tracks.isEmpty
                ? ref.read(stringsProvider).noMusicFound
                : null,
          ),
        );
      }
      if (refreshTimer != null) {
        debugPrint(
          'scan_timing flutter_refresh_us=${refreshTimer.elapsedMicroseconds}',
        );
      }
      appLog(
        'LibraryController',
        'scan complete: ${latest.indexed} indexed, ${latest.skipped} skipped, '
            '${latest.unreadable} unreadable in ${durationMs}ms (${latest.total} files)',
      );
    } on PlatformException catch (e) {
      await discardPendingScan();
      appLog('LibraryController', 'scan platform error', e.code);
      if (ref.mounted) {
        final isPermError =
            e.code == 'permission_denied' || e.code == 'permission_revoked';
        state = AsyncData(
          (state.value ?? baseline).copyWith(
            scanning: false,
            permission: isPermError ? 'denied' : null,
            error: e.message ?? e.code,
          ),
        );
      }
    } catch (e, st) {
      await discardPendingScan();
      appLog('LibraryController', 'scan error', e, st);
      if (ref.mounted) {
        state = AsyncData(
          (state.value ?? baseline).copyWith(
            scanning: false,
            error: e.toString(),
          ),
        );
      }
    } finally {
      if (pendingScanId != null || _activeScanId != null) {
        await discardPendingScan();
      }
      _scanInFlight = false;
    }
  }
}
