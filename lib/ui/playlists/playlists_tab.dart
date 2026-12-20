import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:lirvelo/library/library_refresh.dart';
import 'package:lirvelo/ui/components/motion_switcher.dart';
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/components/motion_bottom_sheet.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';

import 'dart:async';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/playlist_cover_service.dart';
import 'package:lirvelo/library/playlist_sort_mode.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/add_to_playlist_sheet.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/components/multi_select_action_bar.dart';
import 'package:lirvelo/ui/components/playlist_artwork_collage.dart';
import 'package:lirvelo/ui/components/lirvelo_logo_mark.dart';
import 'package:lirvelo/ui/components/track_selection_badge.dart';
import 'package:lirvelo/ui/navigation/desktop_brand.dart';
import 'package:lirvelo/ui/navigation/desktop_sleeve.dart';
import 'package:lirvelo/ui/navigation/navigation_back_controller.dart';
import 'package:lirvelo/ui/playlists/playlist_import_sheet.dart';

class PlaylistSummaryInfo {
  const PlaylistSummaryInfo({
    required this.coverPaths,
    required this.totalDurationMs,
  });

  final List<String> coverPaths;
  final int totalDurationMs;
}

enum DesktopPlaylistTargetType { overview, favorites, userPlaylist }

enum _PlaylistOverviewSort { recent, nameAsc, nameDesc, trackCount }

class DesktopPlaylistNavState {
  const DesktopPlaylistNavState({
    this.type = DesktopPlaylistTargetType.overview,
    this.playlistId,
    this.playlistName,
    this.nonce = 0,
  });

  final DesktopPlaylistTargetType type;
  final int? playlistId;
  final String? playlistName;
  final int nonce;
}

class DesktopPlaylistNavNotifier extends Notifier<DesktopPlaylistNavState> {
  @override
  DesktopPlaylistNavState build() => const DesktopPlaylistNavState();

  void openOverview() => state = DesktopPlaylistNavState(
    type: DesktopPlaylistTargetType.overview,
    nonce: state.nonce + 1,
  );

  void openFavorites() => state = DesktopPlaylistNavState(
    type: DesktopPlaylistTargetType.favorites,
    nonce: state.nonce + 1,
  );

  void openUserPlaylist(int id, String name) => state = DesktopPlaylistNavState(
    type: DesktopPlaylistTargetType.userPlaylist,
    playlistId: id,
    playlistName: name,
    nonce: state.nonce + 1,
  );
}

final desktopPlaylistNavProvider =
    NotifierProvider<DesktopPlaylistNavNotifier, DesktopPlaylistNavState>(
      DesktopPlaylistNavNotifier.new,
    );

String formatPlaylistTotalDuration(int totalMs, {required bool isTurkish}) {
  return AppStrings(isTurkish ? AppLanguage.tr : AppLanguage.en)
      .formatTotalDuration(totalMs);
}

class PlaylistsTab extends ConsumerStatefulWidget {
  const PlaylistsTab({
    super.key,
    this.initialPlaylists,
    this.initialSummaries,
    this.initialFavoritesCount,
    this.initialDetailTitle,
    this.initialDetailTracks,
    this.initialDetailEntries,
    this.initialActiveUserPlaylistId,
    this.initialDbPath,
  });

  final List<rust_pl.Playlist>? initialPlaylists;
  final Map<int, PlaylistSummaryInfo>? initialSummaries;
  final int? initialFavoritesCount;
  final String? initialDetailTitle;
  final List<rust_lib.Track>? initialDetailTracks;
  final List<rust_pl.PlaylistEntry>? initialDetailEntries;
  final int? initialActiveUserPlaylistId;
  final String? initialDbPath;

  @override
  ConsumerState<PlaylistsTab> createState() => _PlaylistsTabState();
}

class _PlaylistsTabState extends ConsumerState<PlaylistsTab> {
  static const String _kPlaylistsGridKey = 'playlists_view_grid';
  static const String _kPlaylistsOverviewSortKey = 'playlists_overview_sort_v1';

  String? _dbPath;
  bool _importingPlaylist = false;
  SharedPreferences? _prefs;
  List<rust_pl.Playlist> _userPlaylists = [];
  Map<int, PlaylistSummaryInfo> _summaries = {};
  List<rust_lib.Track> _favoriteTracks = [];
  int _favoritesCount = 0;
  int _recentCount = 0;
  int _mostPlayedCount = 0;
  bool _isGridView = true;
  _PlaylistOverviewSort _overviewSort = _PlaylistOverviewSort.recent;

  List<rust_pl.PlaylistEntry> _customOrderedEntries = [];
  PlaylistSortMode _activeSortMode = PlaylistSortMode.custom;
  String _activeTitle = '';
  int? _activeUserPlaylistId;
  Future<List<rust_lib.Track>> Function(String dbPath)? _activeSmartFetch;
  bool _isLoading = true;
  bool _isLoadingTracks = false;
  bool _isRemovingTrack = false;
  int _reorderInFlightCount = 0;
  int _detailLoadNonce = 0;
  int _playlistLoadRevision = 0;
  int _handledDesktopNavNonce = 0;
  final ScrollController _overviewScrollController = ScrollController();
  final ScrollController _detailScrollController = ScrollController();
  String? _error;
  final Set<int> _selectedEntryIds = {};

  Future<void> _importPlaylist(AppStrings strings) async {
    if (_importingPlaylist) return;
    setState(() => _importingPlaylist = true);
    try {
      final db = await _ensureDbPath();
      if (!mounted) return;
      await showPlaylistImportSheet(
        context,
        strings: strings,
        dbPath: db,
        onImported: () =>
            ref.read(libraryRefreshProvider.notifier).playlistsChanged(),
      );
    } catch (error, stack) {
      appLog('PlaylistsTab', 'Could not open playlist importer', error, stack);
      if (mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.importPlaylistFailed)),
        );
      }
    } finally {
      if (mounted) setState(() => _importingPlaylist = false);
    }
  }

  void _clearSelection() {
    if (_selectedEntryIds.isNotEmpty) {
      setState(() => _selectedEntryIds.clear());
    }
    ref
        .read(navigationBackProvider.notifier)
        .setPlaylistMultiSelectActive(false);
  }

  Future<void> _addSelectedTracksToFavorites(
    List<rust_lib.Track> selectedTracks,
    AppStrings strings,
  ) async {
    if (selectedTracks.isEmpty) return;
    try {
      final db = await _ensureDbPath();
      final added = await rust_lib.addTracksToFavorites(
        dbPath: db,
        trackIds: Int64List.fromList(
          selectedTracks.map((t) => t.id.toInt()).toList(growable: false),
        ),
      );
      ref.read(libraryRefreshProvider.notifier).playlistsChanged();
      if (mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.addedTracksToFavorites(added))),
        );
      }
    } catch (e, st) {
      appLog('PlaylistsTab', '_addSelectedTracksToFavorites failed', e, st);
    }
  }

  List<rust_pl.PlaylistEntry> _smartEntries(List<rust_lib.Track> tracks) => [
    for (var i = 0; i < tracks.length; i++)
      rust_pl.PlaylistEntry(entryId: -(i + 1), track: tracks[i]),
  ];

  Future<void> _removeEntriesFromActivePlaylist(
    List<int> entryIds,
    AppStrings strings,
  ) async {
    final plId = _activeUserPlaylistId;
    if (plId == null ||
        entryIds.isEmpty ||
        _isRemovingTrack ||
        _reorderInFlightCount != 0) {
      return;
    }
    final detailNonce = _detailLoadNonce;
    _isRemovingTrack = true;
    final idSet = entryIds.toSet();
    try {
      final db = await _ensureDbPath();
      final removed = await rust_pl.removePlaylistEntries(
        dbPath: db,
        playlistId: plId,
        entryIds: Int64List.fromList(entryIds),
      );
      if (!mounted) return;
      if (_detailLoadNonce == detailNonce) {
        setState(() {
          _customOrderedEntries = _customOrderedEntries
              .where((entry) => !idSet.contains(entry.entryId))
              .toList(growable: false);
          _selectedEntryIds.removeAll(idSet);
        });
        ref
            .read(navigationBackProvider.notifier)
            .setPlaylistMultiSelectActive(_selectedEntryIds.isNotEmpty);
      }
      ref.read(libraryRefreshProvider.notifier).playlistsChanged();
      LirveloToast.show(
        ToastMessage(content: Text(strings.removedTracksFromPlaylist(removed))),
      );
    } catch (e, st) {
      appLog('PlaylistsTab', 'removePlaylistEntries failed', e, st);
      if (mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.errorMessageLabel(e))),
        );
      }
    } finally {
      _isRemovingTrack = false;
    }
  }

  @override
  void initState() {
    super.initState();
    _dbPath = widget.initialDbPath;
    if (widget.initialPlaylists != null) {
      _userPlaylists = widget.initialPlaylists!;
      _summaries = widget.initialSummaries ?? const {};
      _isLoading = false;
    }
    if (widget.initialFavoritesCount != null) {
      _favoritesCount = widget.initialFavoritesCount!;
    }
    if (widget.initialDetailTitle != null) {
      _activeTitle = widget.initialDetailTitle!;
      _activeUserPlaylistId = widget.initialActiveUserPlaylistId;
      _customOrderedEntries =
          widget.initialDetailEntries ??
          _smartEntries(widget.initialDetailTracks ?? const []);
      _isLoading = false;
      _isLoadingTracks = false;
    }
    unawaited(_initData());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _applyDesktopNavTarget(
          ref.read(desktopPlaylistNavProvider),
          ref.read(stringsProvider),
        );
      }
    });
  }

  @override
  void dispose() {
    _overviewScrollController.dispose();
    _detailScrollController.dispose();
    super.dispose();
  }

  void _applyDesktopNavTarget(
    DesktopPlaylistNavState next,
    AppStrings strings,
  ) {
    if (!mounted || next.nonce == 0 || next.nonce == _handledDesktopNavNonce) {
      return;
    }
    _handledDesktopNavNonce = next.nonce;
    switch (next.type) {
      case DesktopPlaylistTargetType.overview:
        _closePlaylistDetail();
      case DesktopPlaylistTargetType.favorites:
        unawaited(
          _openSmartPlaylist(
            strings.smartFavorites,
            (db) => rust_lib.listFavoriteTracks(dbPath: db),
          ),
        );
      case DesktopPlaylistTargetType.userPlaylist:
        final id = next.playlistId;
        if (id != null) {
          final match = _userPlaylists
              .where((p) => p.id.toInt() == id)
              .firstOrNull;
          final target =
              match ??
              rust_pl.Playlist(
                id: PlatformInt64Util.from(id),
                name: next.playlistName ?? '',
                createdAt: PlatformInt64Util.from(0),
                updatedAt: PlatformInt64Util.from(0),
                trackCount: PlatformInt64Util.from(0),
              );
          unawaited(_openUserPlaylist(target));
        }
    }
  }

  Future<String> _ensureDbPath() async {
    final cached = _dbPath;
    if (cached != null) return cached;
    final path = await AppPaths.databasePath();
    _dbPath = path;
    return path;
  }

  Future<SharedPreferences> _ensurePrefs() async {
    return _prefs ??= await SharedPreferences.getInstance();
  }

  Future<void> _initData() async {
    try {
      final prefs = await _ensurePrefs();
      final gridPref = prefs.getBool(_kPlaylistsGridKey) ?? true;
      final sortRaw = prefs.getString(_kPlaylistsOverviewSortKey);
      final overviewSort = _PlaylistOverviewSort.values.firstWhere(
        (m) => m.name == sortRaw,
        orElse: () => _PlaylistOverviewSort.recent,
      );
      if (mounted &&
          (gridPref != _isGridView || overviewSort != _overviewSort)) {
        setState(() {
          _isGridView = gridPref;
          _overviewSort = overviewSort;
        });
      }
      if (widget.initialPlaylists != null ||
          widget.initialDetailTitle != null) {
        return;
      }
      await _ensureDbPath();
      await _loadUserPlaylists();
    } catch (e) {
      appLog('PlaylistsTab', '_initData failed', e);
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _setOverviewSort(_PlaylistOverviewSort mode) async {
    if (_overviewSort == mode) return;
    unawaited(HapticFeedback.selectionClick());
    setState(() => _overviewSort = mode);
    try {
      final prefs = await _ensurePrefs();
      if (mode == _PlaylistOverviewSort.recent) {
        await prefs.remove(_kPlaylistsOverviewSortKey);
      } else {
        await prefs.setString(_kPlaylistsOverviewSortKey, mode.name);
      }
    } catch (e) {
      appLog('PlaylistsTab', 'persisting overview sort failed', e);
    }
  }

  String _overviewSortLabel(_PlaylistOverviewSort mode, AppStrings strings) =>
      switch (mode) {
        _PlaylistOverviewSort.recent => strings.playlistSortRecent,
        _PlaylistOverviewSort.nameAsc => strings.sortNameAsc,
        _PlaylistOverviewSort.nameDesc => strings.sortNameDesc,
        _PlaylistOverviewSort.trackCount => strings.sortTrackCount,
      };

  String _foldPlaylistName(String s) =>
      s.trim().replaceAll('İ', 'i').replaceAll('I', 'ı').toLowerCase();

  List<rust_pl.Playlist> _sortedOverviewPlaylists() {
    if (_userPlaylists.length <= 1 ||
        _overviewSort == _PlaylistOverviewSort.recent) {
      return _userPlaylists;
    }
    final list = List<rust_pl.Playlist>.from(_userPlaylists);
    list.sort((a, b) {
      return switch (_overviewSort) {
        _PlaylistOverviewSort.recent => 0,
        _PlaylistOverviewSort.nameAsc => _foldPlaylistName(
          a.name,
        ).compareTo(_foldPlaylistName(b.name)),
        _PlaylistOverviewSort.nameDesc => _foldPlaylistName(
          b.name,
        ).compareTo(_foldPlaylistName(a.name)),
        _PlaylistOverviewSort.trackCount => () {
          final cmp = b.trackCount.compareTo(a.trackCount);
          return cmp != 0
              ? cmp
              : _foldPlaylistName(a.name).compareTo(_foldPlaylistName(b.name));
        }(),
      };
    });
    return list;
  }

  Future<void> _toggleViewMode() async {
    final next = !_isGridView;
    unawaited(HapticFeedback.selectionClick());
    setState(() => _isGridView = next);
    try {
      final prefs = await _ensurePrefs();
      await prefs.setBool(_kPlaylistsGridKey, next);
    } catch (e) {
      appLog('PlaylistsTab', 'persisting grid mode failed', e);
    }
  }

  Future<void> _loadUserPlaylists({bool refreshActiveDetail = false}) async {
    final revision = ++_playlistLoadRevision;
    try {
      final db = await _ensureDbPath();
      final summaries = await rust_pl.listPlaylistSummaries(
        dbPath: db,
        selectedTrackIds: Int64List.fromList(const []),
      );

      List<rust_lib.Track> favs = const [];
      var recentCount = 0;
      var mostPlayedCount = 0;
      try {
        favs = await rust_lib.listFavoriteTracks(dbPath: db);
      } catch (e) {
        appLog('PlaylistsTab', 'favorites load failed', e);
      }
      if (defaultTargetPlatform == TargetPlatform.windows) {
        try {
          recentCount = (await rust_lib.listRecentlyPlayedTracks(
            dbPath: db,
            limit: 50,
          )).length;
          mostPlayedCount = (await rust_lib.listMostPlayedTracks(
            dbPath: db,
            limit: 50,
          )).length;
        } catch (_) {}
      }

      List<rust_pl.PlaylistEntry>? updatedActiveEntries;
      final detailNonce = _detailLoadNonce;
      final smartFetch = _activeSmartFetch;
      if (refreshActiveDetail &&
          _activeUserPlaylistId != null &&
          _reorderInFlightCount == 0) {
        try {
          updatedActiveEntries = await rust_pl.getPlaylistEntries(
            dbPath: db,
            playlistId: _activeUserPlaylistId!,
          );
        } catch (_) {}
      } else if (refreshActiveDetail && smartFetch != null) {
        try {
          updatedActiveEntries = _smartEntries(await smartFetch(db));
        } catch (_) {}
      }

      if (mounted && revision == _playlistLoadRevision) {
        setState(() {
          _userPlaylists = summaries
              .map((summary) => summary.playlist)
              .toList(growable: false);
          _summaries = {
            for (final summary in summaries)
              summary.playlist.id.toInt(): PlaylistSummaryInfo(
                coverPaths: summary.coverPaths,
                totalDurationMs: summary.totalDurationMs.toInt(),
              ),
          };
          _favoriteTracks = favs;
          _favoritesCount = favs.length;
          _recentCount = recentCount;
          _mostPlayedCount = mostPlayedCount;
          if (updatedActiveEntries != null &&
              detailNonce == _detailLoadNonce &&
              _reorderInFlightCount == 0) {
            _customOrderedEntries = updatedActiveEntries;
          }
          _isLoading = false;
          _error = null;
        });
      }
    } catch (e, st) {
      appLog('PlaylistsTab', '_loadUserPlaylists failed', e, st);
      if (mounted && revision == _playlistLoadRevision) {
        setState(() {
          _isLoading = false;
          _error = e.toString();
        });
      }
    }
  }

  Future<void> _playFavoritesDirect({required bool shuffled}) async {
    try {
      unawaited(HapticFeedback.selectionClick());
      var favs = _favoriteTracks;
      if (favs.isEmpty && _favoritesCount > 0) {
        final db = await _ensureDbPath();
        favs = await rust_lib.listFavoriteTracks(dbPath: db);
      }
      if (favs.isEmpty) return;
      final controller = ref.read(playbackControllerProvider.notifier);
      if (shuffled) {
        await controller.playShuffled(favs);
      } else {
        await controller.playTrackList(favs, 0);
      }
    } catch (e, st) {
      appLog('PlaylistsTab', '_playFavoritesDirect failed', e, st);
    }
  }

  Future<void> _openSmartPlaylist(
    String title,
    Future<List<rust_lib.Track>> Function(String dbPath) fetch,
  ) async {
    final nonce = ++_detailLoadNonce;
    setState(() {
      _activeTitle = title;
      _activeUserPlaylistId = null;
      _activeSmartFetch = fetch;
      _activeSortMode = PlaylistSortMode.custom;
      _isLoadingTracks = true;
      _error = null;
    });
    ref.read(navigationBackProvider.notifier).setPlaylistDetailOpen(true);
    try {
      final db = await _ensureDbPath();
      final tracks = await fetch(db);
      if (mounted && nonce == _detailLoadNonce) {
        setState(() {
          _customOrderedEntries = _smartEntries(tracks);
          _isLoadingTracks = false;
        });
      }
    } catch (e, st) {
      appLog('PlaylistsTab', '_openSmartPlaylist failed', e, st);
      if (mounted && nonce == _detailLoadNonce) {
        setState(() {
          _isLoadingTracks = false;
          _error = e.toString();
        });
      }
    }
  }

  Future<void> _openUserPlaylist(rust_pl.Playlist pl) async {
    final nonce = ++_detailLoadNonce;
    final prefs = await _ensurePrefs();
    final savedSort = PlaylistSortPrefs.read(prefs, pl.id.toInt());
    if (!mounted) return;
    setState(() {
      _activeTitle = pl.name;
      _activeUserPlaylistId = pl.id.toInt();
      _activeSmartFetch = null;
      _activeSortMode = savedSort;
      _isLoadingTracks = true;
      _error = null;
    });
    ref.read(navigationBackProvider.notifier).setPlaylistDetailOpen(true);
    try {
      final db = await _ensureDbPath();
      final entries = await rust_pl.getPlaylistEntries(
        dbPath: db,
        playlistId: pl.id,
      );
      if (mounted && nonce == _detailLoadNonce) {
        setState(() {
          _customOrderedEntries = entries;
          _isLoadingTracks = false;
        });
      }
    } catch (e, st) {
      appLog('PlaylistsTab', '_openUserPlaylist failed', e, st);
      if (mounted && nonce == _detailLoadNonce) {
        setState(() {
          _isLoadingTracks = false;
          _error = e.toString();
        });
      }
    }
  }

  Future<void> _setPlaylistSortMode(PlaylistSortMode mode) async {
    unawaited(HapticFeedback.selectionClick());
    setState(() => _activeSortMode = mode);
    final plId = _activeUserPlaylistId;
    if (plId != null) {
      final prefs = await _ensurePrefs();
      await PlaylistSortPrefs.write(prefs, plId, mode);
    }
  }

  void _showSortModeSheet(AppStrings strings, LirveloThemeTokens tokens) {
    final allowCustom = _activeUserPlaylistId != null;
    final modes = PlaylistSortMode.values
        .where((m) => allowCustom || m != PlaylistSortMode.custom)
        .toList(growable: false);

    showMotionBottomSheet<void>(
      context: context,
      builder: (sheetCtx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 6, 18, 8),
                  child: Text(
                    strings.sortLabel,
                    style: tokens.displayStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: tokens.textColor,
                    ),
                  ),
                ),
                for (final mode in modes)
                  ListTile(
                    key: Key('playlist_sort_option_${mode.name}'),
                    dense: true,
                    leading: Icon(
                      mode == _activeSortMode
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_off_rounded,
                      size: 20,
                      color: mode == _activeSortMode
                          ? tokens.accentColor
                          : tokens.subtextColor,
                    ),
                    title: Text(
                      mode.label(strings),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: mode == _activeSortMode
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: mode == _activeSortMode
                            ? tokens.accentColor
                            : tokens.textColor,
                      ),
                    ),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      unawaited(_setPlaylistSortMode(mode));
                    },
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _reorderEntryInActivePlaylist(
    int movedId,
    int destinationId,
  ) async {
    final plId = _activeUserPlaylistId;
    if (plId == null ||
        _activeSortMode != PlaylistSortMode.custom ||
        _reorderInFlightCount != 0 ||
        _isRemovingTrack) {
      return;
    }
    final detailNonce = _detailLoadNonce;
    final oldIndex = _customOrderedEntries.indexWhere(
      (entry) => entry.entryId == movedId,
    );
    final newIndex = _customOrderedEntries.indexWhere(
      (entry) => entry.entryId == destinationId,
    );
    if (oldIndex == newIndex || oldIndex < 0 || newIndex < 0) {
      return;
    }

    final previous = List<rust_pl.PlaylistEntry>.from(_customOrderedEntries);
    final updated = List<rust_pl.PlaylistEntry>.from(_customOrderedEntries);
    final moved = updated.removeAt(oldIndex);
    updated.insert(newIndex, moved);
    setState(() => _customOrderedEntries = updated);
    unawaited(HapticFeedback.selectionClick());

    _reorderInFlightCount++;
    try {
      final db = await _ensureDbPath();
      final orderedIds = updated
          .map((entry) => entry.entryId)
          .toList(growable: false);
      await rust_pl.reorderPlaylistEntries(
        dbPath: db,
        playlistId: plId,
        orderedEntryIds: Int64List.fromList(orderedIds),
      );
      ref.read(libraryRefreshProvider.notifier).playlistsChanged();
    } catch (e, st) {
      appLog('PlaylistsTab', 'reorderPlaylistEntries failed', e, st);
      if (mounted && detailNonce == _detailLoadNonce) {
        setState(() => _customOrderedEntries = previous);
        LirveloToast.show(
          ToastMessage(
            content: Text(ref.read(stringsProvider).errorMessageLabel(e)),
          ),
        );
      }
    } finally {
      _reorderInFlightCount = (_reorderInFlightCount - 1).clamp(0, 999);
    }
  }

  Future<void> _addSingleToFavorites(
    rust_lib.Track track,
    AppStrings strings,
  ) async {
    try {
      final db = await _ensureDbPath();
      final added = await rust_lib.addTracksToFavorites(
        dbPath: db,
        trackIds: Int64List.fromList([track.id.toInt()]),
      );
      ref.read(libraryRefreshProvider.notifier).playlistsChanged();
      if (mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.addedTracksToFavorites(added))),
        );
      }
    } catch (e) {
      if (mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.errorMessageLabel(e))),
        );
      }
    }
  }

  Future<void> _renamePlaylist(rust_pl.Playlist pl, AppStrings strings) async {
    final newName = await showMotionDialog<String>(
      context: context,
      builder: (_) => _PlaylistNameDialog(
        title: strings.renamePlaylistTitle,
        confirmLabel: strings.rename,
        initialText: pl.name,
        strings: strings,
      ),
    );
    if (newName == null ||
        newName.trim().isEmpty ||
        newName.trim() == pl.name ||
        !mounted) {
      return;
    }
    try {
      final db = await _ensureDbPath();
      await rust_pl.renamePlaylist(
        dbPath: db,
        playlistId: pl.id,
        newName: newName.trim(),
      );
      if (mounted && _activeUserPlaylistId == pl.id.toInt()) {
        setState(() => _activeTitle = newName.trim());
      }
      ref.read(libraryRefreshProvider.notifier).playlistsChanged();
      await _loadUserPlaylists(refreshActiveDetail: true);
      if (mounted) {
        LirveloToast.show(ToastMessage(content: Text(strings.playlistRenamed)));
      }
    } catch (e, st) {
      appLog('PlaylistsTab', 'renamePlaylist failed', e, st);
      if (mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.errorMessageLabel(e))),
        );
      }
    }
  }

  Future<void> _exportPlaylist(rust_pl.Playlist pl, AppStrings strings) async {
    try {
      final db = await _ensureDbPath();
      final dir = await AppPaths.backupsDir();
      final sanitized = pl.name
          .replaceAll(RegExp(r'[^a-zA-Z0-9_\-\s]'), '')
          .trim()
          .replaceAll(RegExp(r'\s+'), '_');
      final base = sanitized.isEmpty ? 'playlist_${pl.id}' : sanitized;
      final fileName = '$base.m3u8';
      final outputPath = p.join(dir, fileName);

      await rust_pl.exportPlaylistToM3U8(
        dbPath: db,
        playlistId: pl.id,
        outputPath: outputPath,
      );
      if (mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.playlistExported(fileName))),
        );
      }
    } catch (e, st) {
      appLog('PlaylistsTab', 'exportPlaylistToM3U8 failed', e, st);
      if (mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.errorMessageLabel(e))),
        );
      }
    }
  }

  Future<void> _confirmDeletePlaylist(
    rust_pl.Playlist pl,
    AppStrings strings,
  ) async {
    final confirmed = await showMotionDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(strings.deletePlaylistTitle),
        content: Text(strings.deletePlaylistConfirm(pl.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(strings.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final db = await _ensureDbPath();
      await rust_pl.deletePlaylist(dbPath: db, playlistId: pl.id);
      if (mounted && _activeUserPlaylistId == pl.id.toInt()) {
        _closePlaylistDetail();
      }
      ref.read(libraryRefreshProvider.notifier).playlistsChanged();
      await _loadUserPlaylists();
    } catch (e, st) {
      appLog('PlaylistsTab', 'deletePlaylist failed', e, st);
      if (mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.errorMessageLabel(e))),
        );
      }
    }
  }

  Future<void> _showNewPlaylistDialog(AppStrings strings) async {
    final name = await showMotionDialog<String>(
      context: context,
      builder: (_) => _PlaylistNameDialog(
        title: strings.newPlaylist,
        confirmLabel: strings.create,
        strings: strings,
      ),
    );
    if (name == null || name.isEmpty || !mounted) return;
    try {
      final db = await _ensureDbPath();
      await rust_pl.createPlaylist(dbPath: db, name: name);
      ref.read(libraryRefreshProvider.notifier).playlistsChanged();
      await _loadUserPlaylists();
    } catch (e, st) {
      appLog('PlaylistsTab', 'createPlaylist failed', e, st);
      if (mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.errorMessageLabel(e))),
        );
      }
    }
  }

  void _closePlaylistDetail() {
    if (_activeTitle.isEmpty) return;
    _detailLoadNonce++;
    setState(() {
      _activeTitle = '';
      _activeUserPlaylistId = null;
      _activeSmartFetch = null;
      _customOrderedEntries = [];
      _selectedEntryIds.clear();
      _activeSortMode = PlaylistSortMode.custom;
      _isLoadingTracks = false;
      _error = null;
    });
    ref
        .read(navigationBackProvider.notifier)
        .setPlaylistMultiSelectActive(false);
    ref.read(navigationBackProvider.notifier).setPlaylistDetailOpen(false);
    if (defaultTargetPlatform == TargetPlatform.windows &&
        ref.read(desktopPlaylistNavProvider).type !=
            DesktopPlaylistTargetType.overview) {
      ref.read(desktopPlaylistNavProvider.notifier).openOverview();
      _handledDesktopNavNonce = ref.read(desktopPlaylistNavProvider).nonce;
    }
  }

  Future<void> _changePlaylistCover(int playlistId, AppStrings strings) async {
    try {
      final saved = await ref
          .read(playlistCoversProvider.notifier)
          .pickAndSetCover(playlistId);
      if (saved != null && mounted) {
        ref.read(libraryRefreshProvider.notifier).playlistsChanged();
        LirveloToast.show(
          ToastMessage(content: Text(strings.playlistCoverUpdated)),
        );
      }
    } catch (e, st) {
      appLog('PlaylistsTab', '_changePlaylistCover failed', e, st);
      if (mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.errorMessageLabel(e))),
        );
      }
    }
  }

  Future<void> _resetPlaylistCover(int playlistId, AppStrings strings) async {
    try {
      await ref
          .read(playlistCoversProvider.notifier)
          .clearCustomCover(playlistId);
      if (mounted) {
        ref.read(libraryRefreshProvider.notifier).playlistsChanged();
        LirveloToast.show(
          ToastMessage(content: Text(strings.playlistCoverReset)),
        );
      }
    } catch (e, st) {
      appLog('PlaylistsTab', '_resetPlaylistCover failed', e, st);
    }
  }

  void _showCoverOptionsSheet(int playlistId, AppStrings strings) {
    final hasCustom =
        ref.read(playlistCoversProvider).coverPathFor(playlistId) != null;
    showMotionBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        final sheetTokens = LirveloThemeTokens.of(sheetContext);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: Icon(
                    Icons.photo_library_outlined,
                    color: sheetTokens.accentColor,
                  ),
                  title: Text(
                    strings.changeCoverImage,
                    style: TextStyle(color: sheetTokens.textColor),
                  ),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    if (mounted) {
                      unawaited(_changePlaylistCover(playlistId, strings));
                    }
                  },
                ),
                if (hasCustom)
                  ListTile(
                    leading: Icon(
                      Icons.grid_view_rounded,
                      color: sheetTokens.subtextColor,
                    ),
                    title: Text(
                      strings.resetToAutoCollage,
                      style: TextStyle(color: sheetTokens.textColor),
                    ),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      if (mounted) {
                        unawaited(_resetPlaylistCover(playlistId, strings));
                      }
                    },
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _formatTrackDuration(int? ms) {
    if (ms == null || ms <= 0) return '';
    final secs = (ms / 1000).round();
    final m = secs ~/ 60;
    final s = (secs % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  rust_pl.Playlist? _resolveActiveUserPlaylist(int displayedCount) {
    final plId = _activeUserPlaylistId;
    if (plId == null) return null;
    for (final pl in _userPlaylists) {
      if (pl.id.toInt() == plId) return pl;
    }
    return rust_pl.Playlist(
      id: plId,
      name: _activeTitle,
      createdAt: 0,
      updatedAt: 0,
      trackCount: displayedCount,
    );
  }

  List<PopupMenuEntry<String>> _buildUserPlaylistMenuItems({
    required bool hasCustomCover,
    required AppStrings strings,
    bool includeRenameAndExport = false,
  }) {
    return [
      PopupMenuItem(
        value: 'change_cover',
        child: Row(
          children: [
            const Icon(Icons.photo_library_outlined, size: 18),
            const SizedBox(width: 8),
            Flexible(child: Text(strings.changeCoverImage)),
          ],
        ),
      ),
      if (hasCustomCover)
        PopupMenuItem(
          value: 'reset_cover',
          child: Row(
            children: [
              const Icon(Icons.grid_view_rounded, size: 18),
              const SizedBox(width: 8),
              Flexible(child: Text(strings.resetToAutoCollage)),
            ],
          ),
        ),
      if (includeRenameAndExport) ...[
        PopupMenuItem(
          value: 'rename',
          child: Row(
            children: [
              const Icon(Icons.edit_outlined, size: 18),
              const SizedBox(width: 8),
              Flexible(child: Text(strings.rename)),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'export',
          child: Row(
            children: [
              const Icon(Icons.ios_share_rounded, size: 18),
              const SizedBox(width: 8),
              Flexible(child: Text(strings.exportPlaylist)),
            ],
          ),
        ),
      ],
      PopupMenuItem(
        value: 'delete',
        child: Row(
          children: [
            const Icon(
              Icons.delete_outline_rounded,
              size: 18,
              color: Colors.redAccent,
            ),
            const SizedBox(width: 8),
            Flexible(child: Text(strings.delete)),
          ],
        ),
      ),
    ];
  }

  void _handleUserPlaylistMenuAction(
    String action,
    rust_pl.Playlist pl,
    AppStrings strings,
  ) {
    final plId = pl.id.toInt();
    switch (action) {
      case 'change_cover':
        unawaited(_changePlaylistCover(plId, strings));
      case 'reset_cover':
        unawaited(_resetPlaylistCover(plId, strings));
      case 'rename':
        unawaited(_renamePlaylist(pl, strings));
      case 'export':
        unawaited(_exportPlaylist(pl, strings));
      case 'delete':
        unawaited(_confirmDeletePlaylist(pl, strings));
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(libraryRefreshProvider.select((event) => event.playlists), (
      _,
      _,
    ) {
      unawaited(_loadUserPlaylists(refreshActiveDetail: true));
    });
    ref.listen(navigationBackProvider.select((s) => s.backActionNonce), (_, _) {
      final action = ref.read(navigationBackProvider).lastBackAction;
      if (action == 'close_playlist_multiselect' && mounted) {
        _clearSelection();
      } else if (action == 'close_playlist_detail' && mounted) {
        _closePlaylistDetail();
      }
    });

    ref.listen(desktopPlaylistNavProvider, (prev, next) {
      _applyDesktopNavTarget(next, ref.read(stringsProvider));
    });

    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);
    final playlistCovers = ref.watch(playlistCoversProvider);
    final currentTrackId = ref.watch(
      playbackControllerProvider.select(
        (s) => s.value?.currentTrack?.id.toInt(),
      ),
    );
    final isWindows = defaultTargetPlatform == TargetPlatform.windows;

    return Scaffold(
      backgroundColor: isWindows ? Colors.transparent : tokens.backgroundColor,
      body: SafeArea(
        bottom: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: double.infinity),
            child: MotionSwitcher(
              duration: LirveloMotionSpec.of(context).controlFade,
              child: _activeTitle.isEmpty
                  ? KeyedSubtree(
                      key: const ValueKey('playlists_overview'),
                      child: _buildOverviewBody(
                        strings,
                        tokens,
                        playlistCovers,
                      ),
                    )
                  : KeyedSubtree(
                      key: ValueKey('playlists_detail_$_activeTitle'),
                      child: _buildDetailBody(
                        strings,
                        tokens,
                        playlistCovers,
                        currentTrackId,
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOverviewBody(
    AppStrings strings,
    LirveloThemeTokens tokens,
    PlaylistCoversState playlistCovers,
  ) {
    final displayedPlaylists = _sortedOverviewPlaylists();
    return CustomScrollView(
      controller: _overviewScrollController,
      primary: false,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header Row: Title + Grid/List Toggle + + Create
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        strings.playlistsTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tokens.displayStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.6,
                          color: tokens.textColor,
                        ),
                      ),
                    ),
                    IconButton(
                      key: const Key('playlists_view_toggle_btn'),
                      visualDensity: VisualDensity.compact,
                      tooltip: _isGridView
                          ? strings.viewAsList
                          : strings.viewAsGrid,
                      icon: Icon(
                        _isGridView
                            ? Icons.view_list_rounded
                            : Icons.grid_view_rounded,
                        color: tokens.subtextColor,
                        size: 22,
                      ),
                      onPressed: _toggleViewMode,
                    ),
                    IconButton(
                      tooltip: strings.importPlaylist,
                      color: tokens.accentColor,
                      icon: const Icon(Icons.download_rounded),
                      onPressed: _importingPlaylist
                          ? null
                          : () => _importPlaylist(strings),
                    ),
                    const SizedBox(width: 2),
                    IconButton(
                      key: const Key('playlists_new_btn'),
                      visualDensity: VisualDensity.compact,
                      tooltip: strings.newPlaylist,
                      style: IconButton.styleFrom(
                        backgroundColor: tokens.accentColor.withValues(
                          alpha: 0.14,
                        ),
                        foregroundColor: tokens.accentColor,
                      ),
                      icon: const Icon(Icons.add_rounded, size: 22),
                      onPressed: () => _showNewPlaylistDialog(strings),
                    ),
                  ],
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      _error!,
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                const SizedBox(height: 14),

                if (defaultTargetPlatform == TargetPlatform.windows) ...[
                  Row(
                    children: [
                      Expanded(
                        child: _buildDesktopQuickCard(
                          key: const Key('playlists_favorites_card'),
                          title: strings.smartFavorites,
                          subtitle: strings.trackCountLabel(_favoritesCount),
                          icon: ActionIcons.favoriteOn,
                          color: tokens.secondaryAccentColor,
                          tokens: tokens,
                          onTap: () => _openSmartPlaylist(
                            strings.smartFavorites,
                            (db) => rust_lib.listFavoriteTracks(dbPath: db),
                          ),
                          trailingActions: _favoritesCount > 0
                              ? [
                                  IconButton(
                                    key: const Key(
                                      'playlists_favorites_shuffle_btn',
                                    ),
                                    visualDensity: VisualDensity.compact,
                                    tooltip: strings.shuffleAll,
                                    icon: Icon(
                                      ActionIcons.shuffle,
                                      size: 18,
                                      color: tokens.subtextColor,
                                    ),
                                    onPressed: () =>
                                        _playFavoritesDirect(shuffled: true),
                                  ),
                                  IconButton(
                                    key: const Key(
                                      'playlists_favorites_play_btn',
                                    ),
                                    visualDensity: VisualDensity.compact,
                                    tooltip: strings.playAll,
                                    style: IconButton.styleFrom(
                                      backgroundColor: tokens
                                          .secondaryAccentColor
                                          .withValues(alpha: 0.16),
                                      foregroundColor:
                                          tokens.secondaryAccentColor,
                                    ),
                                    icon: const Icon(
                                      ActionIcons.play,
                                      size: 19,
                                    ),
                                    onPressed: () =>
                                        _playFavoritesDirect(shuffled: false),
                                  ),
                                ]
                              : null,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _buildDesktopQuickCard(
                          title: strings.smartRecentlyPlayed,
                          subtitle: strings.trackCountLabel(_recentCount),
                          icon: Icons.history_rounded,
                          color: tokens.accentColor,
                          tokens: tokens,
                          onTap: () => _openSmartPlaylist(
                            strings.smartRecentlyPlayed,
                            (db) => rust_lib.listRecentlyPlayedTracks(
                              dbPath: db,
                              limit: 50,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _buildDesktopQuickCard(
                          title: strings.smartMostPlayed,
                          subtitle: strings.trackCountLabel(_mostPlayedCount),
                          icon: Icons.bar_chart_rounded,
                          color: Colors.amber,
                          tokens: tokens,
                          onTap: () => _openSmartPlaylist(
                            strings.smartMostPlayed,
                            (db) => rust_lib.listMostPlayedTracks(
                              dbPath: db,
                              limit: 50,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ] else ...[
                  // Pinned Favorites Card
                  Material(
                    key: const Key('playlists_favorites_card'),
                    color: tokens.surfaceColor,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(tokens.radiusMd),
                      side: BorderSide(
                        color: tokens.borderColor.withValues(alpha: 0.65),
                        width: 0.75,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => _openSmartPlaylist(
                        strings.smartFavorites,
                        (db) => rust_lib.listFavoriteTracks(dbPath: db),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 42,
                              height: 42,
                              decoration: BoxDecoration(
                                color: tokens.accentColor.withValues(
                                  alpha: 0.14,
                                ),
                                borderRadius: BorderRadius.circular(
                                  tokens.radiusSm,
                                ),
                              ),
                              alignment: Alignment.center,
                              child: Icon(
                                ActionIcons.favoriteOn,
                                color: tokens.accentColor,
                                size: 22,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    strings.smartFavorites,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: tokens.displayStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.textColor,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    strings.trackCountLabel(_favoritesCount),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                      fontFeatures: kTabularFigures,
                                      color: tokens.subtextColor,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (_favoritesCount > 0) ...[
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                tooltip: strings.shuffleAll,
                                icon: Icon(
                                  ActionIcons.shuffle,
                                  size: 19,
                                  color: tokens.subtextColor,
                                ),
                                onPressed: () =>
                                    _playFavoritesDirect(shuffled: true),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                tooltip: strings.playAll,
                                style: IconButton.styleFrom(
                                  backgroundColor: tokens.accentColor,
                                  foregroundColor: tokens.onAccentColor,
                                  shape: const CircleBorder(),
                                ),
                                icon: const Icon(
                                  ActionIcons.play,
                                  size: 20,
                                ),
                                onPressed: () =>
                                    _playFavoritesDirect(shuffled: false),
                              ),
                            ] else
                              Icon(
                                Icons.chevron_right_rounded,
                                color: tokens.subtextColor,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // Slim Smart Shortcuts Row (Recently Played + Most Played)
                  Row(
                    children: [
                      _buildQuickSmartPill(
                        title: strings.smartRecentlyPlayed,
                        icon: Icons.history_rounded,
                        color: tokens.accentColor,
                        tokens: tokens,
                        onTap: () => _openSmartPlaylist(
                          strings.smartRecentlyPlayed,
                          (db) => rust_lib.listRecentlyPlayedTracks(
                            dbPath: db,
                            limit: 50,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      _buildQuickSmartPill(
                        title: strings.smartMostPlayed,
                        icon: Icons.bar_chart_rounded,
                        color: Colors.amber,
                        tokens: tokens,
                        onTap: () => _openSmartPlaylist(
                          strings.smartMostPlayed,
                          (db) => rust_lib.listMostPlayedTracks(
                            dbPath: db,
                            limit: 50,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 20),

                Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              strings.yourPlaylists,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.2,
                                color: tokens.subtextColor,
                              ),
                            ),
                          ),
                          if (displayedPlaylists.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            Text(
                              '${displayedPlaylists.length}',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                fontFeatures: kTabularFigures,
                                color: tokens.subtextColor,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (displayedPlaylists.length > 1) ...[
                      const SizedBox(width: 8),
                      PopupMenuButton<_PlaylistOverviewSort>(
                        key: const Key('playlists_overview_sort_btn'),
                        tooltip: strings.sortLabel,
                        onSelected: (mode) => unawaited(_setOverviewSort(mode)),
                        itemBuilder: (_) => [
                          for (final opt in _PlaylistOverviewSort.values)
                            CheckedPopupMenuItem<_PlaylistOverviewSort>(
                              key: Key('playlists_overview_sort_${opt.name}'),
                              value: opt,
                              checked: _overviewSort == opt,
                              child: Text(_overviewSortLabel(opt, strings)),
                            ),
                        ],
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.surfaceColor,
                            borderRadius: BorderRadius.circular(
                              tokens.controlRadius,
                            ),
                            border: Border.all(
                              color: tokens.borderColor.withValues(alpha: 0.7),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.sort_rounded,
                                size: 15,
                                color: tokens.accentColor,
                              ),
                              const SizedBox(width: 5),
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 130,
                                ),
                                child: Text(
                                  _overviewSortLabel(_overviewSort, strings),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: tokens.textColor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),

        if (_isLoading)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_userPlaylists.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (defaultTargetPlatform == TargetPlatform.android)
                      SizedBox(
                        height: 122,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            for (final i in [-1, 1, 0])
                              Transform.translate(
                                offset: Offset(i * 46, i == 0 ? -6 : 4),
                                child: Transform.rotate(
                                  angle: i * .23,
                                  child: DesktopSleeve(
                                    name: ['Atlas', 'Nehir', 'Sonsuz'][i + 1],
                                    size: 94,
                                    radius: tokens.radiusSm,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      )
                    else
                      Container(
                        width: 68,
                        height: 68,
                        decoration: BoxDecoration(
                          color: tokens.surfaceColor,
                          borderRadius: BorderRadius.circular(tokens.radiusLg),
                          border: Border.all(
                            color: tokens.borderColor,
                            width: 0.75,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: LirveloLogoMark(
                          tight: true,
                          size: 40,
                          upperColor: tokens.textColor.withValues(alpha: 0.75),
                          lowerColor: tokens.accentColor,
                        ),
                      ),
                    const SizedBox(height: 14),
                    Text(
                      strings.noUserPlaylists,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: tokens.textColor,
                      ),
                    ),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: tokens.accentColor,
                        foregroundColor: tokens.onAccentColor,
                      ),
                      onPressed: () => _showNewPlaylistDialog(strings),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: Text(strings.newPlaylist),
                    ),
                  ],
                ),
              ),
            ),
          )
        else if (_isGridView)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            sliver: SliverLayoutBuilder(
              builder: (context, constraints) {
                const spacing = 14.0;
                final isWindows =
                    defaultTargetPlatform == TargetPlatform.windows;
                final cols = isWindows
                    ? ((constraints.crossAxisExtent + spacing) / 215)
                          .floor()
                          .clamp(2, 6)
                    : 2;
                final tileWidth =
                    ((constraints.crossAxisExtent - spacing * (cols - 1)) /
                            cols)
                        .clamp(100.0, 400.0);
                return SliverGrid(
                  key: const Key('playlists_grid_view'),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    crossAxisSpacing: spacing,
                    mainAxisSpacing: 16,
                    mainAxisExtent: tileWidth + 62,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) => _buildPlaylistGridTile(
                      pl: displayedPlaylists[index],
                      tileWidth: tileWidth,
                      strings: strings,
                      tokens: tokens,
                      playlistCovers: playlistCovers,
                    ),
                    childCount: displayedPlaylists.length,
                    addAutomaticKeepAlives: false,
                  ),
                );
              },
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            sliver: SliverList.separated(
              key: const Key('playlists_list_view'),
              itemCount: displayedPlaylists.length,
              addAutomaticKeepAlives: false,
              separatorBuilder: (_, _) => Divider(
                height: 1,
                indent: 72,
                color: tokens.borderColor.withValues(alpha: 0.35),
              ),
              itemBuilder: (context, index) => _buildPlaylistListTile(
                pl: displayedPlaylists[index],
                strings: strings,
                tokens: tokens,
                playlistCovers: playlistCovers,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildDesktopQuickCard({
    Key? key,
    required String title,
    required String subtitle,
    required IconData icon,
    required Color color,
    required LirveloThemeTokens tokens,
    required VoidCallback onTap,
    List<Widget>? trailingActions,
  }) {
    return Material(
      key: key,
      color: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        side: BorderSide(color: tokens.borderColor.withValues(alpha: 0.7)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Ink(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              color.withValues(alpha: 0.12),
              tokens.elevatedSurfaceColor,
            ],
          ),
        ),
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(tokens.controlRadius),
                  ),
                  alignment: Alignment.center,
                  child: Icon(icon, color: color, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tokens.bodyStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.textColor,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tokens.bodyStyle(
                          fontSize: 11.5,
                          color: tokens.subtextColor,
                          fontFeatures: kTabularFigures,
                        ),
                      ),
                    ],
                  ),
                ),
                if (trailingActions != null && trailingActions.isNotEmpty)
                  Row(mainAxisSize: MainAxisSize.min, children: trailingActions)
                else
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: tokens.subtextColor.withValues(alpha: 0.7),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildQuickSmartPill({
    required String title,
    required IconData icon,
    required Color color,
    required LirveloThemeTokens tokens,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: Material(
        color: tokens.surfaceColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          side: BorderSide(
            color: tokens.borderColor.withValues(alpha: 0.65),
            width: 0.75,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            child: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  alignment: Alignment.center,
                  child: Icon(icon, color: color, size: 17),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: tokens.textColor,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPlaylistGridTile({
    required rust_pl.Playlist pl,
    required double tileWidth,
    required AppStrings strings,
    required LirveloThemeTokens tokens,
    required PlaylistCoversState playlistCovers,
  }) {
    final plId = pl.id.toInt();
    final summary = _summaries[plId];
    final durText = strings.formatTotalDuration(summary?.totalDurationMs ?? 0);
    final customCover = playlistCovers.coverPathFor(plId);
    final coverRev = playlistCovers.revisionFor(plId);
    final subtitleText = durText.isNotEmpty
        ? '${strings.trackCountLabel(pl.trackCount)} · $durText'
        : strings.trackCountLabel(pl.trackCount);

    return RepaintBoundary(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => _openUserPlaylist(pl),
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: tokens.borderColor.withValues(alpha: 0.45),
                  width: 0.75,
                ),
              ),
              child: PlaylistArtworkCollage(
                coverPaths: summary?.coverPaths ?? const [],
                customCoverPath: customCover,
                cacheRevision: coverRev,
                size: tileWidth,
                tokens: tokens,
                radius: 16,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => _openUserPlaylist(pl),
                  child: Column(
                    key: Key('playlist_card_meta_$plId'),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        pl.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tokens.displayStyle(
                          color: tokens.textColor,
                          fontWeight: FontWeight.w700,
                          fontSize: 14.5,
                          letterSpacing: -0.2,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitleText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          fontFeatures: kTabularFigures,
                          color: tokens.subtextColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(
                width: 28,
                height: 32,
                child: PopupMenuButton<String>(
                  padding: EdgeInsets.zero,
                  icon: Icon(
                    ActionIcons.more,
                    size: 18,
                    color: tokens.subtextColor,
                  ),
                  onSelected: (action) =>
                      _handleUserPlaylistMenuAction(action, pl, strings),
                  itemBuilder: (_) => _buildUserPlaylistMenuItems(
                    hasCustomCover: customCover != null,
                    strings: strings,
                    includeRenameAndExport: true,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPlaylistListTile({
    required rust_pl.Playlist pl,
    required AppStrings strings,
    required LirveloThemeTokens tokens,
    required PlaylistCoversState playlistCovers,
  }) {
    final plId = pl.id.toInt();
    final summary = _summaries[plId];
    final durText = strings.formatTotalDuration(summary?.totalDurationMs ?? 0);
    final customCover = playlistCovers.coverPathFor(plId);
    final coverRev = playlistCovers.revisionFor(plId);
    final subtitleText = durText.isNotEmpty
        ? '${strings.trackCountLabel(pl.trackCount)} · $durText'
        : strings.trackCountLabel(pl.trackCount);

    return RepaintBoundary(
      child: InkWell(
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        onTap: () => _openUserPlaylist(pl),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: Row(
            children: [
              PlaylistArtworkCollage(
                coverPaths: summary?.coverPaths ?? const [],
                customCoverPath: customCover,
                cacheRevision: coverRev,
                size: 58,
                tokens: tokens,
                radius: 12,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  key: Key('playlist_card_meta_$plId'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      pl.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tokens.displayStyle(
                        color: tokens.textColor,
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        letterSpacing: -0.2,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitleText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        fontFeatures: kTabularFigures,
                        color: tokens.subtextColor,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                width: 32,
                height: 36,
                child: PopupMenuButton<String>(
                  padding: EdgeInsets.zero,
                  icon: Icon(
                    ActionIcons.more,
                    size: 19,
                    color: tokens.subtextColor,
                  ),
                  onSelected: (action) =>
                      _handleUserPlaylistMenuAction(action, pl, strings),
                  itemBuilder: (_) => _buildUserPlaylistMenuItems(
                    hasCustomCover: customCover != null,
                    strings: strings,
                    includeRenameAndExport: true,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDetailBody(
    AppStrings strings,
    LirveloThemeTokens tokens,
    PlaylistCoversState playlistCovers,
    int? currentTrackId,
  ) {
    final displayedEntries = sortPlaylistItems(
      _customOrderedEntries,
      _activeSortMode,
      (entry) => entry.track,
    );
    final displayedTracks = displayedEntries
        .map((entry) => entry.track)
        .toList(growable: false);
    final canDragReorder =
        _activeUserPlaylistId != null &&
        _activeSortMode == PlaylistSortMode.custom &&
        displayedTracks.length > 1;

    final activeCovers = extractUniqueCovers(
      _customOrderedEntries.map((entry) => entry.track.coverPath),
      maxCount: 4,
    );
    int activeTotalMs = 0;
    for (final entry in _customOrderedEntries) {
      activeTotalMs += entry.track.durationMs?.toInt() ?? 0;
    }

    final isMultiSelecting = _selectedEntryIds.isNotEmpty;
    final headerAndToolbar = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isMultiSelecting)
          MultiSelectActionBar(
            selectedCount: _selectedEntryIds.length,
            totalCount: displayedTracks.length,
            onClear: _clearSelection,
            onToggleSelectAll: () {
              setState(() {
                if (_selectedEntryIds.length >= displayedTracks.length) {
                  _selectedEntryIds.clear();
                } else {
                  _selectedEntryIds.addAll(
                    displayedEntries.map((entry) => entry.entryId),
                  );
                }
              });
              ref
                  .read(navigationBackProvider.notifier)
                  .setPlaylistMultiSelectActive(_selectedEntryIds.isNotEmpty);
            },
            onAddToFavorites: () {
              final selected = displayedEntries
                  .where((entry) => _selectedEntryIds.contains(entry.entryId))
                  .map((entry) => entry.track)
                  .toList();
              unawaited(_addSelectedTracksToFavorites(selected, strings));
              _clearSelection();
            },
            onAddToQueue: () {
              final selected = displayedEntries
                  .where((entry) => _selectedEntryIds.contains(entry.entryId))
                  .map((entry) => entry.track)
                  .toList();
              unawaited(
                ref
                    .read(playbackControllerProvider.notifier)
                    .addAllToQueue(selected),
              );
              LirveloToast.show(
                ToastMessage(
                  content: Text(strings.addedTracksToQueue(selected.length)),
                ),
              );
              _clearSelection();
            },
            onAddToPlaylist: () {
              final selected = displayedEntries
                  .where((entry) => _selectedEntryIds.contains(entry.entryId))
                  .map((entry) => entry.track)
                  .toList();
              _clearSelection();
              unawaited(showAddToPlaylistSheet(context, tracks: selected));
            },
            onRemoveFromPlaylist: _activeUserPlaylistId != null
                ? () {
                    unawaited(
                      _removeEntriesFromActivePlaylist(
                        _selectedEntryIds.toList(),
                        strings,
                      ),
                    );
                  }
                : null,
          ),
        _buildEditorialDetailHero(
          displayedTracks: displayedTracks,
          activeCovers: activeCovers,
          activeTotalMs: activeTotalMs,
          strings: strings,
          tokens: tokens,
          playlistCovers: playlistCovers,
        ),
      ],
    );

    if (_isLoadingTracks) {
      return CustomScrollView(
        controller: _detailScrollController,
        primary: false,
        slivers: [
          SliverToBoxAdapter(child: headerAndToolbar),
          const SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: CircularProgressIndicator()),
          ),
        ],
      );
    }

    if (displayedTracks.isEmpty) {
      return CustomScrollView(
        controller: _detailScrollController,
        primary: false,
        slivers: [
          SliverToBoxAdapter(child: headerAndToolbar),
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 120),
                child: Text(
                  strings.emptyPlaylistHint,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: tokens.subtextColor, fontSize: 14),
                ),
              ),
            ),
          ),
        ],
      );
    }

    if (canDragReorder) {
      return ReorderableListView.builder(
        key: const Key('playlist_custom_reorder_list'),
        scrollController: _detailScrollController,
        primary: false,
        header: headerAndToolbar,
        buildDefaultDragHandles: false,
        padding: const EdgeInsets.only(bottom: 16),
        itemExtent: 68,
        itemCount: displayedTracks.length,
        onReorderStart: (_) => HapticFeedback.selectionClick(),
        onReorderItem: (oldIndex, newIndex) {
          unawaited(
            _reorderEntryInActivePlaylist(
              displayedEntries[oldIndex].entryId,
              displayedEntries[newIndex].entryId,
            ),
          );
        },
        itemBuilder: (context, index) {
          final track = displayedTracks[index];
          return _buildTrackRow(
            entryId: displayedEntries[index].entryId,
            prevEntryId: index > 0 ? displayedEntries[index - 1].entryId : null,
            nextEntryId: index + 1 < displayedEntries.length
                ? displayedEntries[index + 1].entryId
                : null,
            track: track,
            index: index,
            displayedTracks: displayedTracks,
            isCurrent: track.id.toInt() == currentTrackId,
            showDragHandle: true,
            tokens: tokens,
            strings: strings,
          );
        },
      );
    }

    return CustomScrollView(
      controller: _detailScrollController,
      primary: false,
      slivers: [
        SliverToBoxAdapter(child: headerAndToolbar),
        SliverPadding(
          padding: const EdgeInsets.only(bottom: 16),
          sliver: SliverFixedExtentList(
            itemExtent: 68,
            delegate: SliverChildBuilderDelegate(
              (context, index) {
                final track = displayedTracks[index];
                return _buildTrackRow(
                  entryId: displayedEntries[index].entryId,
                  track: track,
                  index: index,
                  displayedTracks: displayedTracks,
                  isCurrent: track.id.toInt() == currentTrackId,
                  showDragHandle: false,
                  tokens: tokens,
                  strings: strings,
                );
              },
              childCount: displayedTracks.length,
              addAutomaticKeepAlives: false,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEditorialDetailHero({
    required List<rust_lib.Track> displayedTracks,
    required List<String> activeCovers,
    required int activeTotalMs,
    required AppStrings strings,
    required LirveloThemeTokens tokens,
    required PlaylistCoversState playlistCovers,
  }) {
    final plId = _activeUserPlaylistId;
    final customCover = plId != null ? playlistCovers.coverPathFor(plId) : null;
    final coverRev = plId != null ? playlistCovers.revisionFor(plId) : 0;
    final activePl = _resolveActiveUserPlaylist(displayedTracks.length);

    final durLabel = strings.formatTotalDuration(activeTotalMs);
    final metaLabel = durLabel.isNotEmpty
        ? '${strings.trackCountLabel(displayedTracks.length)} · $durLabel'
        : strings.trackCountLabel(displayedTracks.length);

    if (defaultTargetPlatform == TargetPlatform.windows) {
      return Padding(
        key: const Key('playlist_detail_header'),
        padding: const EdgeInsets.fromLTRB(22, 14, 22, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: strings.desktopBackToCollection,
                  icon: Icon(Icons.arrow_back_rounded, color: tokens.textColor),
                  onPressed: _closePlaylistDetail,
                ),
                const Spacer(),
                if (activePl != null)
                  PopupMenuButton<String>(
                    key: const Key('playlist_detail_more_btn'),
                    icon: Icon(
                      ActionIcons.horizontalMenu,
                      color: tokens.textColor,
                    ),
                    onSelected: (action) => _handleUserPlaylistMenuAction(
                      action,
                      activePl,
                      strings,
                    ),
                    itemBuilder: (_) => _buildUserPlaylistMenuItems(
                      hasCustomCover: customCover != null,
                      strings: strings,
                      includeRenameAndExport: true,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                GestureDetector(
                  onTap: plId != null
                      ? () => _showCoverOptionsSheet(plId, strings)
                      : null,
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(tokens.cardRadius),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.3),
                          blurRadius: 18,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: PlaylistArtworkCollage(
                      key: const Key('playlist_detail_hero_artwork'),
                      coverPaths: activeCovers,
                      customCoverPath: customCover,
                      cacheRevision: coverRev,
                      size: 148,
                      tokens: tokens,
                      radius: tokens.cardRadius,
                    ),
                  ),
                ),
                const SizedBox(width: 20),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        strings.tabPlaylists.toUpperCase(),
                        style: tokens.bodyStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.2,
                          color: tokens.accentColor,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _activeTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: tokens.displayStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.5,
                          color: tokens.textColor,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        metaLabel,
                        style: tokens.bodyStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          fontFeatures: kTabularFigures,
                          color: tokens.subtextColor,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          FilledButton.icon(
                            key: const Key('playlist_detail_play_btn'),
                            style: FilledButton.styleFrom(
                              backgroundColor: tokens.accentColor,
                              foregroundColor: tokens.onAccentColor,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                                vertical: 11,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  tokens.controlRadius,
                                ),
                              ),
                            ),
                            onPressed: displayedTracks.isEmpty
                                ? null
                                : () => ref
                                      .read(playbackControllerProvider.notifier)
                                      .playTrackList(displayedTracks, 0),
                            icon: const Icon(
                              ActionIcons.play,
                              size: 20,
                            ),
                            label: Text(strings.playShort),
                          ),
                          OutlinedButton.icon(
                            key: const Key('playlist_detail_shuffle_btn'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: tokens.textColor,
                              side: BorderSide(color: tokens.borderColor),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 11,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  tokens.controlRadius,
                                ),
                              ),
                            ),
                            onPressed: displayedTracks.isEmpty
                                ? null
                                : () => ref
                                      .read(playbackControllerProvider.notifier)
                                      .playShuffled(displayedTracks),
                            icon: const Icon(ActionIcons.shuffle, size: 18),
                            label: Text(strings.shuffleAll),
                          ),
                          if (displayedTracks.length > 1)
                            PopupMenuButton<PlaylistSortMode>(
                              key: const Key('playlist_sort_btn'),
                              tooltip: strings.sortLabel,
                              onSelected: (mode) =>
                                  unawaited(_setPlaylistSortMode(mode)),
                              itemBuilder: (_) => [
                                for (final mode
                                    in PlaylistSortMode.values.where(
                                      (m) =>
                                          plId != null ||
                                          m != PlaylistSortMode.custom,
                                    ))
                                  CheckedPopupMenuItem<PlaylistSortMode>(
                                    key: Key(
                                      'playlist_sort_option_${mode.name}',
                                    ),
                                    value: mode,
                                    checked: mode == _activeSortMode,
                                    child: Text(mode.label(strings)),
                                  ),
                              ],
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: tokens.surfaceColor,
                                  borderRadius: BorderRadius.circular(
                                    tokens.controlRadius,
                                  ),
                                  border: Border.all(
                                    color: tokens.borderColor.withValues(
                                      alpha: 0.7,
                                    ),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.sort_rounded,
                                      size: 16,
                                      color: tokens.accentColor,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      _activeSortMode.label(strings),
                                      style: tokens.bodyStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: tokens.textColor,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      );
    }

    return Column(
      key: const Key('playlist_detail_header'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Editorial ambient gradient wash + centered 210x210 cover + title + pills
        Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                tokens.accentColor.withValues(
                  alpha: tokens.isLight ? 0.14 : 0.22,
                ),
                tokens.backgroundColor,
              ],
            ),
          ),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            children: [
              Row(
                children: [
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      Icons.arrow_back_rounded,
                      color: tokens.textColor,
                    ),
                    onPressed: _closePlaylistDetail,
                  ),
                  const Spacer(),
                  if (activePl != null)
                    PopupMenuButton<String>(
                      key: const Key('playlist_detail_more_btn'),
                      icon: Icon(
                        ActionIcons.horizontalMenu,
                        color: tokens.textColor,
                      ),
                      onSelected: (action) => _handleUserPlaylistMenuAction(
                        action,
                        activePl,
                        strings,
                      ),
                      itemBuilder: (_) => _buildUserPlaylistMenuItems(
                        hasCustomCover: customCover != null,
                        strings: strings,
                        includeRenameAndExport: true,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              GestureDetector(
                onTap: plId != null
                    ? () => _showCoverOptionsSheet(plId, strings)
                    : null,
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: tokens.isLight ? 0.12 : 0.35,
                        ),
                        blurRadius: 24,
                        offset: const Offset(0, 10),
                      ),
                    ],
                  ),
                  child: PlaylistArtworkCollage(
                    key: const Key('playlist_detail_hero_artwork'),
                    coverPaths: activeCovers,
                    customCoverPath: customCover,
                    cacheRevision: coverRev,
                    size: 210,
                    tokens: tokens,
                    radius: 18,
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Text(
                _activeTitle,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: tokens.displayStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.4,
                  color: tokens.textColor,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                metaLabel,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  fontFeatures: kTabularFigures,
                  color: tokens.subtextColor,
                ),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 46,
                      child: FilledButton.icon(
                        key: const Key('playlist_detail_play_btn'),
                        style: FilledButton.styleFrom(
                          backgroundColor: tokens.accentColor,
                          foregroundColor: tokens.onAccentColor,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              tokens.radiusPill,
                            ),
                          ),
                        ),
                        onPressed: displayedTracks.isEmpty
                            ? null
                            : () {
                                HapticFeedback.lightImpact();
                                ref
                                    .read(playbackControllerProvider.notifier)
                                    .playTrackList(displayedTracks, 0);
                              },
                        icon: const Icon(ActionIcons.play, size: 22),
                        label: Text(
                          strings.playShort,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SizedBox(
                      height: 46,
                      child: FilledButton.tonalIcon(
                        key: const Key('playlist_detail_shuffle_btn'),
                        style: FilledButton.styleFrom(
                          backgroundColor: tokens.accentColor.withValues(
                            alpha: 0.14,
                          ),
                          foregroundColor: tokens.accentColor,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              tokens.radiusPill,
                            ),
                          ),
                        ),
                        onPressed: displayedTracks.isEmpty
                            ? null
                            : () {
                                HapticFeedback.selectionClick();
                                ref
                                    .read(playbackControllerProvider.notifier)
                                    .playShuffled(displayedTracks);
                              },
                        icon: const Icon(ActionIcons.shuffle, size: 19),
                        label: Text(
                          strings.shuffleAll,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),

        // Slim Toolbar Row (Sort chip)
        if (displayedTracks.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
            child: Row(
              children: [
                InkWell(
                  key: const Key('playlist_sort_btn'),
                  borderRadius: BorderRadius.circular(tokens.radiusPill),
                  onTap: () => _showSortModeSheet(strings, tokens),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.surfaceColor,
                      borderRadius: BorderRadius.circular(tokens.radiusPill),
                      border: Border.all(
                        color: tokens.borderColor.withValues(alpha: 0.7),
                        width: 0.75,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.sort_rounded,
                          size: 16,
                          color: tokens.accentColor,
                        ),
                        const SizedBox(width: 6),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 160),
                          child: Text(
                            _activeSortMode.label(strings),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: tokens.textColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              _error!,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildTrackRow({
    required int entryId,
    int? prevEntryId,
    int? nextEntryId,
    required rust_lib.Track track,
    required int index,
    required List<rust_lib.Track> displayedTracks,
    required bool isCurrent,
    required bool showDragHandle,
    required LirveloThemeTokens tokens,
    required AppStrings strings,
  }) {
    final dur = _formatTrackDuration(track.durationMs?.toInt());
    final isMultiSelecting = _selectedEntryIds.isNotEmpty;
    final isSelected = _selectedEntryIds.contains(entryId);
    final rowRadius = BorderRadius.circular(tokens.radiusMd);
    return RepaintBoundary(
      key: ValueKey('pl_entry_$entryId'),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Material(
          color: Colors.transparent,
          borderRadius: rowRadius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            borderRadius: rowRadius,
            onTap: () {
              if (isMultiSelecting) {
                setState(() {
                  if (isSelected) {
                    _selectedEntryIds.remove(entryId);
                  } else {
                    _selectedEntryIds.add(entryId);
                  }
                });
                ref
                    .read(navigationBackProvider.notifier)
                    .setPlaylistMultiSelectActive(_selectedEntryIds.isNotEmpty);
              } else {
                ref
                    .read(playbackControllerProvider.notifier)
                    .playTrackList(displayedTracks, index);
              }
            },
            onLongPress: () {
              HapticFeedback.selectionClick();
              setState(() {
                _selectedEntryIds.add(entryId);
              });
              ref
                  .read(navigationBackProvider.notifier)
                  .setPlaylistMultiSelectActive(true);
            },
            child: Ink(
              decoration: BoxDecoration(
                color: isSelected
                    ? tokens.accentColor.withValues(alpha: 0.16)
                    : Colors.transparent,
                borderRadius: isSelected ? rowRadius : null,
                border: isSelected
                    ? null
                    : Border(
                        bottom: BorderSide(
                          color: tokens.borderColor.withValues(alpha: 0.35),
                          width: 0.6,
                        ),
                      ),
              ),
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  if (isMultiSelecting)
                    TrackSelectionBadge(isSelected: isSelected, tokens: tokens),
                  ArtworkThumbnail(
                    coverPath: track.coverPath,
                    sleeveName: defaultTargetPlatform == TargetPlatform.windows
                        ? null
                        : ArtworkThumbnail.sleeveFor(track.album, track.title),
                    size: 46,
                    tokens: tokens,
                    cacheWidth: 160,
                    borderWidth: 0.75,
                    borderColor: isCurrent ? tokens.accentColor : null,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: isCurrent
                                ? tokens.accentColor
                                : tokens.textColor,
                            fontSize: 14,
                            fontWeight: isCurrent
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        if (defaultTargetPlatform == TargetPlatform.windows &&
                            track.artist?.isNotEmpty == true)
                          DesktopMetaLink(
                            text: track.artist!,
                            style: TextStyle(
                              color: tokens.subtextColor,
                              fontSize: 12,
                            ),
                            onTap: () => ref
                                .read(desktopLibraryJumpProvider.notifier)
                                .jumpToArtist(track.artist!),
                          )
                        else
                          Text(
                            track.artist?.isNotEmpty == true
                                ? track.artist!
                                : strings.unknownArtist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: tokens.subtextColor,
                              fontSize: 12,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (dur.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Text(
                        dur,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          fontFeatures: kTabularFigures,
                          color: tokens.subtextColor,
                        ),
                      ),
                    ),
                  SizedBox(
                    width: 32,
                    height: 36,
                    child: PopupMenuButton<String>(
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        ActionIcons.more,
                        size: 18,
                        color: tokens.subtextColor,
                      ),
                      onSelected: (action) {
                        if (action == 'play_next') {
                          ref
                              .read(playbackControllerProvider.notifier)
                              .playNext(track);
                          LirveloToast.show(
                            ToastMessage(content: Text(strings.playNextAdded)),
                          );
                        } else if (action == 'add_queue') {
                          ref
                              .read(playbackControllerProvider.notifier)
                              .addToQueue(track);
                          LirveloToast.show(
                            ToastMessage(content: Text(strings.addedToQueue)),
                          );
                        } else if (action == 'add_to_playlist') {
                          unawaited(
                            showAddToPlaylistSheet(context, tracks: [track]),
                          );
                        } else if (action == 'add_favorites') {
                          unawaited(_addSingleToFavorites(track, strings));
                        } else if (action == 'move_up' && prevEntryId != null) {
                          unawaited(
                            _reorderEntryInActivePlaylist(entryId, prevEntryId),
                          );
                        } else if (action == 'move_down' &&
                            nextEntryId != null) {
                          unawaited(
                            _reorderEntryInActivePlaylist(entryId, nextEntryId),
                          );
                        } else if (action == 'remove') {
                          unawaited(
                            _removeEntriesFromActivePlaylist([
                              entryId,
                            ], strings),
                          );
                        }
                      },
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: 'play_next',
                          child: Row(
                            children: [
                              const Icon(Icons.playlist_play_rounded, size: 18),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  strings.playNext,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                        PopupMenuItem(
                          value: 'add_queue',
                          child: Row(
                            children: [
                              const Icon(Icons.queue_rounded, size: 18),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  strings.addToQueue,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                        PopupMenuItem(
                          value: 'add_to_playlist',
                          child: Row(
                            children: [
                              const Icon(ActionIcons.addToPlaylist, size: 18),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  strings.addToPlaylist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                        PopupMenuItem(
                          value: 'add_favorites',
                          child: Row(
                            children: [
                              Icon(
                                ActionIcons.favoriteOn,
                                size: 18,
                                color: tokens.secondaryAccentColor,
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  strings.addToFavorites,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (showDragHandle && prevEntryId != null)
                          PopupMenuItem(
                            key: Key('playlist_move_up_$entryId'),
                            value: 'move_up',
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.arrow_upward_rounded,
                                  size: 18,
                                ),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    strings.moveUp,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (showDragHandle && nextEntryId != null)
                          PopupMenuItem(
                            key: Key('playlist_move_down_$entryId'),
                            value: 'move_down',
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.arrow_downward_rounded,
                                  size: 18,
                                ),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    strings.moveDown,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (_activeUserPlaylistId != null)
                          PopupMenuItem(
                            value: 'remove',
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.remove_circle_outline_rounded,
                                  size: 18,
                                  color: Colors.redAccent,
                                ),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    strings.removeFromPlaylist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (showDragHandle && !isMultiSelecting)
                    Tooltip(
                      message: strings.desktopDragToReorder,
                      child: MouseRegion(
                        cursor: SystemMouseCursors.grab,
                        child: ReorderableDragStartListener(
                          key: Key('playlist_drag_handle_$entryId'),
                          index: index,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 2, right: 2),
                            child: Icon(
                              Icons.drag_handle_rounded,
                              size: 20,
                              color: tokens.subtextColor,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PlaylistNameDialog extends StatefulWidget {
  const _PlaylistNameDialog({
    required this.title,
    required this.confirmLabel,
    required this.strings,
    this.initialText = '',
  });

  final String title;
  final String confirmLabel;
  final AppStrings strings;
  final String initialText;

  @override
  State<_PlaylistNameDialog> createState() => _PlaylistNameDialogState();
}

class _PlaylistNameDialogState extends State<_PlaylistNameDialog> {
  late final TextEditingController _controller;
  bool _canSubmit = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
    _canSubmit = _controller.text.trim().isNotEmpty;
    _controller.addListener(() {
      final next = _controller.text.trim().isNotEmpty;
      if (next != _canSubmit) {
        setState(() => _canSubmit = next);
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _controller.text.trim();
    if (name.isEmpty) return;
    Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    return AlertDialog(
      backgroundColor: tokens.surfaceColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        side: BorderSide(color: tokens.borderColor, width: 0.75),
      ),
      title: Row(
        children: [
          Icon(ActionIcons.addToPlaylist, color: tokens.accentColor, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tokens.displayStyle(
                fontWeight: FontWeight.w700,
                color: tokens.textColor,
              ),
            ),
          ),
        ],
      ),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: 80,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
        style: TextStyle(color: tokens.textColor),
        decoration: InputDecoration(
          hintText: widget.strings.playlistName,
          hintStyle: TextStyle(color: tokens.subtextColor),
          filled: true,
          fillColor: tokens.elevatedSurfaceColor,
          prefixIcon: Icon(
            ActionIcons.queue,
            color: tokens.accentColor,
            size: 20,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(tokens.radiusMd),
            borderSide: BorderSide(color: tokens.borderColor),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(widget.strings.cancel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: tokens.accentColor,
            foregroundColor: tokens.onAccentColor,
          ),
          onPressed: _canSubmit ? _submit : null,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
