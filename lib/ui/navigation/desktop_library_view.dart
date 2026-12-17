import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show Int64List;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/library/library_refresh.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/settings/library_sort_preferences.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/add_to_playlist_sheet.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/components/track_info_dialog.dart';
import 'package:lirvelo/ui/library/metadata_editor_dialog.dart';
import 'package:lirvelo/ui/now_playing/lyrics_search_sheet.dart';

import 'desktop_hover.dart';
import 'desktop_motion.dart';

import 'package:lirvelo/ui/components/playback_motion.dart';

import 'desktop_brand.dart';

enum _TrackColumn { artist, album, format, bitrate, year, folder, duration }

const _kVisibleColumnsPref = 'desktop_visible_columns';
const _losslessFormats = {'flac', 'wav', 'aiff', 'alac', 'wv', 'dsf'};

class DesktopLibraryView extends ConsumerStatefulWidget {
  const DesktopLibraryView({
    super.key,
    required this.section,
    required this.focus,
    required this.addFolder,
    required this.onJumpSection,
    this.jumpGroup,
    this.jumpNonce = 0,
  });

  final int section;
  final FocusNode focus;
  final VoidCallback addFolder;
  final ValueChanged<int> onJumpSection;
  final String? jumpGroup;
  final int jumpNonce;

  @override
  ConsumerState<DesktopLibraryView> createState() => _DesktopLibraryViewState();
}

class _DesktopLibraryViewState extends ConsumerState<DesktopLibraryView> {
  final _query = TextEditingController();
  final _scroll = ScrollController();

  String? _group;
  int _tableSortCol = -1;
  bool _tableSortReverse = false;

  // Dynamic filters
  bool _favoritesOnly = false;
  bool _losslessOnly = false;
  String? _formatFilter;
  String? _folderFilter;

  // Per-section Grid (true) vs List (false)
  final Map<int, bool> _gridMode = {1: true, 2: true, 3: false};

  // Customizable table columns
  Set<_TrackColumn> _visibleColumns = {
    _TrackColumn.artist,
    _TrackColumn.album,
    _TrackColumn.format,
    _TrackColumn.duration,
  };

  final Set<int> _selected = <int>{};
  Set<int> _favoriteIds = <int>{};
  int _favoritesRequest = 0;
  // Only retain the current projection. Resizing, scan progress and changes
  // to the player do not change the sort or the filtered library.
  Record? _projectionKey;
  late (
    List<String>,
    List<String>,
    List<rust_lib.Track>,
    Map<String, List<rust_lib.Track>>,
  )
  _projection;

  @override
  void initState() {
    super.initState();
    _group = widget.jumpGroup;
    unawaited(_loadFavorites());
    unawaited(_loadViewPrefs());
  }

  Future<void> _loadViewPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      final cols = prefs.getStringList(_kVisibleColumnsPref);
      setState(() {
        for (final sec in [1, 2, 3]) {
          final v = prefs.getBool('desktop_grid_mode_$sec');
          if (v != null) _gridMode[sec] = v;
        }
        if (cols != null) {
          _visibleColumns = cols
              .map(
                (name) => _TrackColumn.values.firstWhere(
                  (c) => c.name == name,
                  orElse: () => _TrackColumn.duration,
                ),
              )
              .toSet();
        }
      });
    } catch (_) {}
  }

  Future<void> _toggleGridMode(int section, bool grid) async {
    setState(() => _gridMode[section] = grid);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('desktop_grid_mode_$section', grid);
    } catch (_) {}
  }

  Future<void> _setColumns(Set<_TrackColumn> cols) async {
    setState(() {
      _visibleColumns = Set<_TrackColumn>.of(cols);
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _kVisibleColumnsPref,
        _visibleColumns.map((c) => c.name).toList(),
      );
    } catch (_) {}
  }

  Future<void> _showColumnsDialog(
    LirveloThemeTokens tokens,
    AppStrings strings,
  ) async {
    String colLabel(_TrackColumn col) => switch (col) {
      _TrackColumn.artist => strings.desktopColArtist,
      _TrackColumn.album => strings.desktopColAlbum,
      _TrackColumn.format => strings.desktopColFormat,
      _TrackColumn.bitrate => strings.desktopColBitrate,
      _TrackColumn.year => strings.desktopColYear,
      _TrackColumn.folder => strings.desktopColFolder,
      _TrackColumn.duration => strings.desktopColDuration,
    };

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          Widget presetBtn(String label, Set<_TrackColumn> cols) {
            final active =
                _visibleColumns.length == cols.length &&
                _visibleColumns.containsAll(cols);
            return InkWell(
              borderRadius: BorderRadius.circular(tokens.controlRadius),
              onTap: () {
                unawaited(_setColumns(cols));
                setDialogState(() {});
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: active
                      ? tokens.accentColor.withValues(alpha: 0.16)
                      : tokens.elevatedSurfaceColor,
                  borderRadius: BorderRadius.circular(tokens.controlRadius),
                  border: Border.all(
                    color: active ? tokens.accentColor : tokens.borderColor,
                  ),
                ),
                child: Text(
                  label,
                  style: tokens.bodyStyle(
                    color: active ? tokens.accentColor : tokens.textColor,
                    fontSize: 12,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
            );
          }

          return AlertDialog(
            backgroundColor: tokens.surfaceColor,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(tokens.cardRadius),
              side: BorderSide(color: tokens.borderColor),
            ),
            title: Text(
              strings.desktopCustomizeColumns,
              style: tokens.displayStyle(
                color: tokens.textColor,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
            content: SizedBox(
              width: 340,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      presetBtn(strings.desktopColumnsPresetMinimal, const {
                        _TrackColumn.artist,
                        _TrackColumn.duration,
                      }),
                      presetBtn(strings.desktopColumnsPresetStandard, const {
                        _TrackColumn.artist,
                        _TrackColumn.album,
                        _TrackColumn.format,
                        _TrackColumn.duration,
                      }),
                      presetBtn(
                        strings.desktopColumnsPresetAudiophile,
                        _TrackColumn.values.toSet(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Divider(height: 1, color: tokens.borderColor),
                  const SizedBox(height: 6),
                  for (final col in _TrackColumn.values)
                    InkWell(
                      borderRadius: BorderRadius.circular(tokens.controlRadius),
                      onTap: () {
                        unawaited(_toggleColumn(col));
                        setDialogState(() {});
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 7,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                colLabel(col),
                                style: tokens.bodyStyle(
                                  color: tokens.textColor,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            Icon(
                              _visibleColumns.contains(col)
                                  ? Icons.check_box_rounded
                                  : Icons.check_box_outline_blank_rounded,
                              size: 19,
                              color: _visibleColumns.contains(col)
                                  ? tokens.accentColor
                                  : tokens.subtextColor,
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(strings.close),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _toggleColumn(_TrackColumn col) async {
    setState(() {
      if (!_visibleColumns.remove(col)) {
        _visibleColumns.add(col);
      }
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _kVisibleColumnsPref,
        _visibleColumns.map((c) => c.name).toList(),
      );
    } catch (_) {}
  }

  @override
  void didUpdateWidget(covariant DesktopLibraryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.jumpNonce != widget.jumpNonce && widget.jumpGroup != null) {
      setState(() {
        _group = widget.jumpGroup;
        _query.clear();
        _selected.clear();
      });
      if (_scroll.positions.length == 1) _scroll.jumpTo(0);
    } else if (oldWidget.section != widget.section) {
      setState(() {
        _group = null;
        _selected.clear();
      });
      if (_scroll.positions.length == 1) _scroll.jumpTo(0);
    }
  }

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadFavorites() async {
    final request = ++_favoritesRequest;
    try {
      final dbPath = await AppPaths.databasePath();
      final favs = await rust_lib.listFavoriteTracks(dbPath: dbPath);
      if (mounted && request == _favoritesRequest) {
        setState(() {
          _favoriteIds = favs.map((t) => t.id).toSet();
        });
      }
    } catch (_) {}
  }

  Future<void> _toggleFavorite(int trackId) async {
    try {
      final dbPath = await AppPaths.databasePath();
      final isFav = await rust_lib.toggleFavorite(
        dbPath: dbPath,
        trackId: trackId,
      );
      if (!mounted) return;
      setState(() {
        _favoriteIds = {..._favoriteIds};
        if (isFav) {
          _favoriteIds.add(trackId);
        } else {
          _favoriteIds.remove(trackId);
        }
      });
      ref.read(libraryRefreshProvider.notifier).playlistsChanged();
    } catch (_) {
      if (mounted) {
        LirveloToast.show(
          ToastMessage(
            content: Text(ref.read(stringsProvider).favoriteChangeFailed),
          ),
        );
      }
    }
  }

  Future<void> _addTracksToFavorites(
    List<rust_lib.Track> tracks,
    AppStrings strings,
  ) async {
    if (tracks.isEmpty) return;
    try {
      final dbPath = await AppPaths.databasePath();
      final added = await rust_lib.addTracksToFavorites(
        dbPath: dbPath,
        trackIds: Int64List.fromList(
          tracks.map((t) => t.id.toInt()).toList(growable: false),
        ),
      );
      await _loadFavorites();
      ref.read(libraryRefreshProvider.notifier).playlistsChanged();
      if (mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.addedTracksToFavorites(added))),
        );
      }
    } catch (_) {}
  }

  void _update(VoidCallback fn) {
    setState(() {
      _selected.clear();
      fn();
    });
    if (_scroll.positions.length == 1) _scroll.jumpTo(0);
  }

  String _groupLabel(rust_lib.Track t, AppStrings strings) =>
      switch (widget.section) {
        1 =>
          (t.album?.trim().isNotEmpty == true)
              ? t.album!.trim()
              : strings.unknownAlbum,
        2 =>
          (t.artist?.trim().isNotEmpty == true)
              ? t.artist!.trim()
              : strings.unknownArtist,
        3 => AppPaths.dirname(t.path),
        _ => '',
      };

  String _fold(String s) =>
      s.replaceAll('İ', 'i').replaceAll('ı', 'i').toLowerCase();

  String _sortField(rust_lib.Track t, int col) => switch (col) {
    1 => t.artist ?? '',
    2 => t.album ?? '',
    3 => t.format ?? '',
    5 => t.year?.toString() ?? '',
    6 => AppPaths.basename(AppPaths.dirname(t.path)),
    _ => t.title,
  };

  String _sortLabel(
    LibrarySortTab tab,
    LibrarySortMode mode,
    AppStrings strings,
  ) => switch (mode) {
    LibrarySortMode.nameAsc =>
      tab == LibrarySortTab.tracks ? strings.sortTitleAsc : strings.sortNameAsc,
    LibrarySortMode.nameDesc =>
      tab == LibrarySortTab.tracks
          ? strings.sortTitleDesc
          : strings.sortNameDesc,
    LibrarySortMode.artist => strings.sortArtistAsc,
    LibrarySortMode.added => strings.sortLibraryRecentlyAdded,
    LibrarySortMode.duration => strings.sortDurationShortest,
    LibrarySortMode.year => strings.sortLibraryYear,
    LibrarySortMode.trackCount => strings.sortTrackCount,
    LibrarySortMode.albumCount => strings.sortAlbumCount,
  };

  Future<void> _revealInExplorer(String path) async {
    if (defaultTargetPlatform != TargetPlatform.windows ||
        !Platform.isWindows) {
      return;
    }
    try {
      await desktopNativeChannel.invokeMethod<void>('revealInExplorer', path);
    } catch (_) {}
  }

  void _hideFolder(String folderPath, AppStrings strings) {
    ref.read(libraryFilterProvider.notifier).addExcludedFolder(folderPath);
    if (_group == folderPath) {
      setState(() => _group = null);
    }
    LirveloToast.show(
      ToastMessage(
        content: Text(strings.folderHidden),
        action: ToastAction(
          label: strings.undo,
          onPressed: () => ref
              .read(libraryFilterProvider.notifier)
              .removeExcludedFolder(folderPath),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    final strings = ref.watch(stringsProvider);
    final lib = ref.watch(libraryProvider);
    final filter = ref.watch(libraryFilterProvider);
    final librarySort = ref.watch(
      appSettingsProvider.select((s) => s.librarySort),
    );

    ref.listen(libraryRefreshProvider, (_, _) {
      unawaited(_loadFavorites());
    });

    ref.listen(libraryJumpTargetProvider, (_, next) {
      if (next.album != null) {
        widget.onJumpSection(1);
        setState(() {
          _group = next.album;
          _query.clear();
          _selected.clear();
        });
        ref.read(libraryJumpTargetProvider.notifier).clear();
      } else if (next.artist != null) {
        widget.onJumpSection(2);
        setState(() {
          _group = next.artist;
          _query.clear();
          _selected.clear();
        });
        ref.read(libraryJumpTargetProvider.notifier).clear();
      }
    });

    final all = lib.value?.tracks ?? const <rust_lib.Track>[];
    final text = _fold(_query.text.trim());
    final grouped = widget.section != 0 && _group == null;
    final sortTab = _group != null
        ? LibrarySortTab.tracks
        : switch (widget.section) {
            1 => LibrarySortTab.albums,
            2 || 3 => LibrarySortTab.artists,
            _ => LibrarySortTab.tracks,
          };
    final sortOptions = widget.section == 3 && grouped
        ? sortTab.options
              .where((m) => m != LibrarySortMode.albumCount)
              .toList(growable: false)
        : sortTab.options;
    final rawSortMode = librarySort.forTab(sortTab);
    final activeSortMode =
        widget.section == 3 &&
            grouped &&
            rawSortMode == LibrarySortMode.albumCount
        ? LibrarySortMode.nameAsc
        : rawSortMode;
    final (rowHeight, artworkSize) = ref.watch(
      appSettingsProvider.select(
        (settings) => (settings.trackRowHeight, settings.trackArtworkSize),
      ),
    );
    final key = (
      all,
      filter,
      strings.language,
      widget.section,
      _group,
      _favoritesOnly ? _favoriteIds : null,
      _losslessOnly,
      _formatFilter,
      _folderFilter,
      text,
      activeSortMode,
      _tableSortCol,
      _tableSortReverse,
    );
    if (_projectionKey != key) {
      final filteredBase = filter.applyToLibraryTracks(all);

      final availableFormats =
          filteredBase
              .map((t) => t.format?.trim().toUpperCase())
              .whereType<String>()
              .where((f) => f.isNotEmpty)
              .toSet()
              .toList()
            ..sort();

      final availableFolders =
          filteredBase.map((t) => AppPaths.dirname(t.path)).toSet().toList()..sort(
            (a, b) => _fold(AppPaths.basename(a)).compareTo(_fold(AppPaths.basename(b))),
          );

      final tracks = filteredBase
          .where(
            (t) =>
                (!_favoritesOnly || _favoriteIds.contains(t.id)) &&
                (!_losslessOnly ||
                    _losslessFormats.contains(
                      (t.format ?? '').toLowerCase(),
                    )) &&
                (_formatFilter == null ||
                    (t.format ?? '').toUpperCase() == _formatFilter) &&
                (_folderFilter == null ||
                    AppPaths.pathsEqual(AppPaths.dirname(t.path), _folderFilter!)) &&
                (_group == null || _group == _groupLabel(t, strings)) &&
                (text.isEmpty ||
                    _fold(
                      '${t.title} ${t.album ?? ''} ${t.artist ?? ''} ${_groupLabel(t, strings)}',
                    ).contains(text)),
          )
          .toList();

      if (_tableSortCol >= 0) {
        tracks.sort((a, b) {
          final cmp = switch (_tableSortCol) {
            4 => (a.durationMs ?? 0).compareTo(b.durationMs ?? 0),
            7 => (a.bitrate ?? 0).compareTo(b.bitrate ?? 0),
            _ => _fold(
              _sortField(a, _tableSortCol),
            ).compareTo(_fold(_sortField(b, _tableSortCol))),
          };
          return _tableSortReverse ? -cmp : cmp;
        });
      } else if (widget.section == 0 || _group != null) {
        tracks.sort(
          (a, b) => switch (activeSortMode) {
            LibrarySortMode.nameAsc => _fold(a.title).compareTo(_fold(b.title)),
            LibrarySortMode.nameDesc => _fold(
              b.title,
            ).compareTo(_fold(a.title)),
            LibrarySortMode.artist => _fold(
              a.artist ?? '',
            ).compareTo(_fold(b.artist ?? '')),
            LibrarySortMode.added => b.addedAt.compareTo(a.addedAt),
            LibrarySortMode.duration => (a.durationMs ?? 0).compareTo(
              b.durationMs ?? 0,
            ),
            _ => _fold(a.title).compareTo(_fold(b.title)),
          },
        );
      }

      final groups = <String, List<rust_lib.Track>>{};
      if (grouped) {
        for (final t in tracks) {
          (groups[_groupLabel(t, strings)] ??= []).add(t);
        }
      }

      _projection = (availableFormats, availableFolders, tracks, groups);
      _projectionKey = key;
    }
    final (availableFormats, availableFolders, tracks, groups) = _projection;

    final sectionTitles = [
      strings.desktopNavTracks,
      strings.desktopNavAlbums,
      strings.desktopNavArtists,
      strings.desktopNavFolders,
    ];
    final player = ref.read(playbackControllerProvider.notifier);
    final busy = lib.isLoading || lib.value?.scanning == true;
    final error = lib.error?.toString() ?? lib.value?.error;
    final hasActiveFilters =
        _favoritesOnly ||
        _losslessOnly ||
        _formatFilter != null ||
        _folderFilter != null;

    return LayoutBuilder(
      builder: (context, constraints) {
        final roomy = constraints.maxWidth >= 740;
        final pad = roomy ? 30.0 : 20.0;

        return Padding(
          padding: EdgeInsets.symmetric(horizontal: pad),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Top Search + Extensible Filter Bar + View/Sort/Column Controls
              Padding(
                padding: const EdgeInsets.only(top: 18, bottom: 18),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: math.max(
                        100.0,
                        math.min(510.0, constraints.maxWidth - 224),
                      ),
                      child: TextField(
                        controller: _query,
                        focusNode: widget.focus,
                        onChanged: (_) => _update(() {}),
                        style: tokens.bodyStyle(
                          fontSize: 13.5,
                          color: tokens.textColor,
                        ),
                        cursorColor: tokens.accentColor,
                        decoration: InputDecoration(
                          hintText: strings.desktopSearchHint,
                          hintStyle: tokens.bodyStyle(
                            fontSize: 13.5,
                            color: tokens.subtextColor,
                          ),
                          prefixIcon: Icon(
                            Icons.search_rounded,
                            color: tokens.subtextColor,
                            size: 18,
                          ),
                          suffixIcon: _query.text.isEmpty
                              ? Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 10,
                                  ),
                                  child: Text(
                                    strings.desktopSearchShortcutHint,
                                    style: tokens.bodyStyle(
                                      fontSize: 11,
                                      color: tokens.subtextColor,
                                      fontFeatures: kTabularFigures,
                                    ),
                                  ),
                                )
                              : IconButton(
                                  onPressed: () => _update(_query.clear),
                                  icon: Icon(
                                    Icons.close_rounded,
                                    color: tokens.subtextColor,
                                    size: 16,
                                  ),
                                ),
                          filled: true,
                          fillColor: tokens.elevatedSurfaceColor,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 8,
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(
                              tokens.controlRadius,
                            ),
                            borderSide: BorderSide(color: tokens.borderColor),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(
                              tokens.controlRadius,
                            ),
                            borderSide: BorderSide(
                              color: tokens.accentColor,
                              width: 1.5,
                            ),
                          ),
                        ),
                      ),
                    ),

                    // Add Filter menu (+ Filtre)
                    PopupMenuButton<String>(
                      tooltip: strings.desktopAddFilterLabel,
                      onSelected: (val) {
                        if (val == 'favorites') {
                          _update(() => _favoritesOnly = !_favoritesOnly);
                        } else if (val == 'lossless') {
                          _update(() => _losslessOnly = !_losslessOnly);
                        } else if (val.startsWith('fmt:')) {
                          final f = val.substring(4);
                          _update(
                            () => _formatFilter = _formatFilter == f ? null : f,
                          );
                        } else if (val.startsWith('dir:')) {
                          final d = val.substring(4);
                          _update(
                            () => _folderFilter = _folderFilter == d ? null : d,
                          );
                        }
                      },
                      itemBuilder: (_) => [
                        CheckedPopupMenuItem<String>(
                          value: 'favorites',
                          checked: _favoritesOnly,
                          child: Text(strings.desktopFavoritesFilter),
                        ),
                        CheckedPopupMenuItem<String>(
                          value: 'lossless',
                          checked: _losslessOnly,
                          child: Text(strings.desktopLosslessFilter),
                        ),
                        if (availableFormats.isNotEmpty) ...[
                          const PopupMenuDivider(),
                          for (final fmt in availableFormats)
                            CheckedPopupMenuItem<String>(
                              value: 'fmt:$fmt',
                              checked: _formatFilter == fmt,
                              child: Text(
                                strings.desktopFormatFilterLabel(fmt),
                              ),
                            ),
                        ],
                        if (availableFolders.isNotEmpty) ...[
                          const PopupMenuDivider(),
                          for (final dir in availableFolders.take(12))
                            CheckedPopupMenuItem<String>(
                              value: 'dir:$dir',
                              checked: _folderFilter == dir,
                              child: Text(
                                strings.desktopFolderFilterLabel(
                                  AppPaths.basename(dir),
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                      ],
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.surfaceColor,
                          borderRadius: BorderRadius.circular(
                            tokens.controlRadius,
                          ),
                          border: Border.all(color: tokens.borderColor),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.filter_list_rounded,
                              size: 16,
                              color: hasActiveFilters
                                  ? tokens.accentColor
                                  : tokens.subtextColor,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              strings.desktopAddFilterLabel,
                              style: tokens.bodyStyle(
                                color: tokens.textColor,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    if (_favoritesOnly)
                      _RemovableFilterChip(
                        label: strings.desktopFavoritesFilter,
                        onRemove: () => _update(() => _favoritesOnly = false),
                      ),
                    if (_losslessOnly)
                      _RemovableFilterChip(
                        label: strings.desktopLosslessFilter,
                        onRemove: () => _update(() => _losslessOnly = false),
                      ),
                    if (_formatFilter != null)
                      _RemovableFilterChip(
                        label: strings.desktopFormatFilterLabel(_formatFilter!),
                        onRemove: () => _update(() => _formatFilter = null),
                      ),
                    if (_folderFilter != null)
                      _RemovableFilterChip(
                        label: strings.desktopFolderFilterLabel(
                          AppPaths.basename(_folderFilter!),
                        ),
                        onRemove: () => _update(() => _folderFilter = null),
                      ),
                    if (hasActiveFilters)
                      TextButton(
                        onPressed: () => _update(() {
                          _favoritesOnly = false;
                          _losslessOnly = false;
                          _formatFilter = null;
                          _folderFilter = null;
                        }),
                        style: TextButton.styleFrom(
                          foregroundColor: tokens.subtextColor,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        child: Text(
                          strings.desktopClearFilters,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),

                    if (busy)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox.square(
                            dimension: 15,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: tokens.accentColor,
                            ),
                          ),
                          if ((lib.value?.total ?? 0) > 0) ...[
                            const SizedBox(width: 6),
                            Text(
                              '${lib.value?.processed ?? 0}/${lib.value?.total ?? 0}',
                              style: tokens.bodyStyle(
                                color: tokens.subtextColor,
                                fontSize: 12,
                                fontFeatures: kTabularFigures,
                              ),
                            ),
                          ],
                        ],
                      )
                    else
                      IconButton(
                        color: tokens.subtextColor,
                        tooltip: strings.desktopRescan,
                        onPressed: () =>
                            ref.read(libraryProvider.notifier).scan(),
                        icon: const Icon(Icons.refresh_rounded, size: 19),
                      ),
                  ],
                ),
              ),

              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    error,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontSize: 12.5,
                    ),
                  ),
                ),

              if (all.isEmpty)
                Expanded(
                  child: Center(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox.square(
                            dimension: constraints.maxHeight > 470 ? 156 : 92,
                            child: const DesktopVinylEmblem(),
                          ),
                          const SizedBox(height: 18),
                          Text(
                            busy
                                ? strings.desktopScanningLabel
                                : strings.desktopBuildLibraryTitle,
                            style: tokens.displayStyle(
                              color: tokens.textColor,
                              fontSize: 24,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            busy
                                ? '${lib.value?.processed ?? 0} / ${lib.value?.total ?? 0}'
                                : strings.desktopBuildLibrarySubtitle,
                            style: tokens.bodyStyle(
                              color: tokens.subtextColor,
                              fontSize: 14,
                            ),
                          ),
                          const SizedBox(height: 20),
                          if (!busy)
                            FilledButton.icon(
                              onPressed: widget.addFolder,
                              style: FilledButton.styleFrom(
                                backgroundColor: tokens.accentColor,
                                foregroundColor: tokens.onAccentColor,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                  vertical: 14,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    tokens.controlRadius,
                                  ),
                                ),
                              ),
                              icon: const Icon(
                                Icons.folder_open_rounded,
                                size: 19,
                              ),
                              label: Text(strings.desktopChooseMusicFolder),
                            ),
                        ],
                      ),
                    ),
                  ),
                )
              else ...[
                // Section Header or Group Hero Header
                if (_group != null) ...[
                  _buildGroupHeroHeader(
                    context,
                    tokens: tokens,
                    strings: strings,
                    tracks: tracks,
                    player: player,
                    roomy: roomy,
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        _buildSortMenu(
                          sortTab: LibrarySortTab.tracks,
                          options: LibrarySortTab.tracks.options,
                          activeSortMode: activeSortMode,
                          tokens: tokens,
                          strings: strings,
                        ),
                        const SizedBox(width: 8),
                        _buildColumnsButton(tokens, strings),
                      ],
                    ),
                  ),
                ] else
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.baseline,
                            textBaseline: TextBaseline.alphabetic,
                            children: [
                              Flexible(
                                child: DesktopEntrance(
                                  key: ValueKey(widget.section),
                                  child: Text(
                                    sectionTitles[widget.section.clamp(0, 3)],
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: tokens.displayStyle(
                                      color: tokens.textColor,
                                      fontSize: roomy ? 34 : 29,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: -0.85,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                '${grouped ? groups.length : tracks.length}',
                                style: tokens.bodyStyle(
                                  color: tokens.subtextColor,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: kTabularFigures,
                                ),
                              ),
                            ],
                          ),
                        ),
                        _buildSortMenu(
                          sortTab: sortTab,
                          options: sortOptions,
                          activeSortMode: activeSortMode,
                          tokens: tokens,
                          strings: strings,
                        ),
                        const SizedBox(width: 8),

                        // Grid <-> List View Toggle (Albums, Artists, Folders)
                        if (grouped) ...[
                          _CompactViewToggle(
                            isGrid: _gridMode[widget.section] ?? true,
                            tokens: tokens,
                            gridTooltip: strings.desktopGridViewTooltip,
                            listTooltip: strings.desktopListViewTooltip,
                            onChanged: (grid) =>
                                _toggleGridMode(widget.section, grid),
                          ),
                          const SizedBox(width: 8),
                        ] else ...[
                          _buildColumnsButton(tokens, strings),
                          const SizedBox(width: 8),
                        ],

                        if (tracks.isNotEmpty) ...[
                          FilledButton.icon(
                            onPressed: () => player.playTrackList(tracks, 0),
                            style: FilledButton.styleFrom(
                              backgroundColor: tokens.accentColor,
                              foregroundColor: tokens.onAccentColor,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 11,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  tokens.controlRadius,
                                ),
                              ),
                            ),
                            icon: const Icon(
                              Icons.play_arrow_rounded,
                              size: 18,
                            ),
                            label: Text(strings.desktopPlayAll),
                          ),
                          const SizedBox(width: 6),
                          IconButton.outlined(
                            tooltip: strings.desktopShuffleAll,
                            onPressed: () => player.playShuffled(tracks),
                            style: IconButton.styleFrom(
                              foregroundColor: tokens.textColor,
                              side: BorderSide(color: tokens.borderColor),
                            ),
                            icon: const Icon(Icons.shuffle_rounded, size: 18),
                          ),
                        ],
                      ],
                    ),
                  ),

                if (tracks.isEmpty)
                  Expanded(
                    child: Center(
                      child: Text(
                        text.isEmpty
                            ? strings.desktopEmptyFiltered
                            : strings.desktopEmptySearch,
                        style: tokens.bodyStyle(
                          color: tokens.subtextColor,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  )
                else if (grouped)
                  Expanded(
                    child: (_gridMode[widget.section] ?? true)
                        ? KeyedSubtree(
                            key: ValueKey('grid_${widget.section}'),
                            child: _buildGroupGrid(
                              groups,
                              activeSortMode,
                              tokens,
                              strings,
                              player,
                            ),
                          )
                        : KeyedSubtree(
                            key: ValueKey('list_${widget.section}'),
                            child: _buildGroupList(
                              groups,
                              activeSortMode,
                              tokens,
                              strings,
                              player,
                            ),
                          ),
                  )
                else ...[
                  if (_selected.isNotEmpty)
                    _buildSelectionBar(tokens, strings, tracks, player),
                  _buildTableHeader(tokens, strings, constraints.maxWidth),
                  Expanded(
                    child: Scrollbar(
                      controller: _scroll,
                      thumbVisibility: false,
                      child: ListView.builder(
                        controller: _scroll,
                        primary: false,
                        itemCount: tracks.length,
                        itemExtent: rowHeight - 6,
                        padding: const EdgeInsets.only(bottom: 16, top: 4),
                        itemBuilder: (context, i) => DesktopEntrance(
                          index: i,
                          offset: 9,
                          key: ValueKey((widget.section, _group, tracks[i].id)),
                          child: _buildTrackRow(
                            artworkSize: artworkSize - 8,
                            tracks: tracks,
                            index: i,
                            maxWidth: constraints.maxWidth,
                            strings: strings,
                            tokens: tokens,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildSortMenu({
    required LibrarySortTab sortTab,
    required List<LibrarySortMode> options,
    required LibrarySortMode activeSortMode,
    required LirveloThemeTokens tokens,
    required AppStrings strings,
  }) {
    return PopupMenuButton<LibrarySortMode>(
      key: const Key('desktop_library_sort_btn'),
      tooltip: strings.desktopSortLabel,
      onSelected: (mode) {
        setState(() => _tableSortCol = -1);
        ref.read(appSettingsProvider.notifier).setLibrarySort(sortTab, mode);
      },
      itemBuilder: (_) => [
        for (final opt in options)
          CheckedPopupMenuItem<LibrarySortMode>(
            key: Key('desktop_library_sort_${opt.name}'),
            value: opt,
            checked: _tableSortCol < 0 && activeSortMode == opt,
            child: Text(_sortLabel(sortTab, opt, strings)),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: tokens.surfaceColor,
          borderRadius: BorderRadius.circular(tokens.controlRadius),
          border: Border.all(color: tokens.borderColor),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.sort_rounded, size: 16, color: tokens.subtextColor),
            const SizedBox(width: 6),
            Text(
              _sortLabel(sortTab, activeSortMode, strings),
              style: tokens.bodyStyle(color: tokens.textColor, fontSize: 12.5),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildColumnsButton(LirveloThemeTokens tokens, AppStrings strings) {
    return Tooltip(
      message: strings.desktopCustomizeColumns,
      child: InkWell(
        key: const Key('desktop_library_columns_btn'),
        borderRadius: BorderRadius.circular(tokens.controlRadius),
        onTap: () => unawaited(_showColumnsDialog(tokens, strings)),
        child: Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            color: tokens.surfaceColor,
            borderRadius: BorderRadius.circular(tokens.controlRadius),
            border: Border.all(color: tokens.borderColor),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.view_column_outlined,
                size: 16,
                color: tokens.subtextColor,
              ),
              const SizedBox(width: 6),
              Text(
                strings.desktopColumnsLabel,
                style: tokens.bodyStyle(
                  color: tokens.textColor,
                  fontSize: 12.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<String> _sortedGroupNames(
    Map<String, List<rust_lib.Track>> groups,
    LibrarySortMode sortMode,
  ) {
    final isFolder = widget.section == 3;
    String displayKey(String raw) => isFolder ? AppPaths.basename(raw) : raw;
    final names = groups.keys.toList();
    names.sort((a, b) {
      final listA = groups[a]!;
      final listB = groups[b]!;
      final cmp = switch (sortMode) {
        LibrarySortMode.nameDesc => _fold(
          displayKey(b),
        ).compareTo(_fold(displayKey(a))),
        LibrarySortMode.artist => _fold(
          listA.first.artist ?? '',
        ).compareTo(_fold(listB.first.artist ?? '')),
        LibrarySortMode.trackCount => listB.length.compareTo(listA.length),
        LibrarySortMode.albumCount =>
          listB
              .map((t) => t.album ?? '')
              .toSet()
              .length
              .compareTo(listA.map((t) => t.album ?? '').toSet().length),
        LibrarySortMode.year => (listB.first.year ?? 0).compareTo(
          listA.first.year ?? 0,
        ),
        _ => _fold(displayKey(a)).compareTo(_fold(displayKey(b))),
      };
      return cmp != 0 ? cmp : _fold(a).compareTo(_fold(b));
    });
    return names;
  }

  List<PopupMenuEntry<String>> _buildGroupMenu(
    AppStrings strings,
    bool isFolder,
  ) => [
    PopupMenuItem(value: 'play', child: Text(strings.desktopPlayAll)),
    PopupMenuItem(value: 'shuffle', child: Text(strings.desktopShuffleAll)),
    PopupMenuItem(value: 'queue', child: Text(strings.addToQueue)),
    PopupMenuItem(
      value: 'playlist',
      child: Text(
        isFolder
            ? strings.desktopCreatePlaylistFromFolder
            : strings.addToPlaylist,
      ),
    ),
    PopupMenuItem(
      value: 'favorites',
      child: Text(strings.desktopAddAllToFavorites),
    ),
    if (isFolder) ...[
      const PopupMenuDivider(),
      PopupMenuItem(
        value: 'reveal',
        child: Text(strings.desktopRevealInExplorer),
      ),
      PopupMenuItem(value: 'hide', child: Text(strings.hideFolder)),
    ],
  ];

  void _handleGroupAction(
    String action,
    String groupName,
    List<rust_lib.Track> list,
    AppStrings strings,
    PlaybackController player,
  ) {
    final isFolder = widget.section == 3;
    switch (action) {
      case 'play':
        player.playTrackList(list, 0);
      case 'shuffle':
        player.playShuffled(list);
      case 'queue':
        player.addAllToQueue(list);
      case 'playlist':
        unawaited(
          showAddToPlaylistSheet(
            context,
            tracks: list,
            initialPlaylistName: isFolder ? AppPaths.basename(groupName) : groupName,
          ),
        );
      case 'favorites':
        unawaited(_addTracksToFavorites(list, strings));
      case 'reveal':
        if (list.isNotEmpty) unawaited(_revealInExplorer(list.first.path));
      case 'hide':
        _hideFolder(groupName, strings);
    }
  }

  Widget _buildGroupHeroHeader(
    BuildContext context, {
    required LirveloThemeTokens tokens,
    required AppStrings strings,
    required List<rust_lib.Track> tracks,
    required PlaybackController player,
    required bool roomy,
  }) {
    final totalMs = tracks.fold<int>(0, (sum, t) => sum + (t.durationMs ?? 0));
    final coverPath = tracks
        .map((t) => t.coverPath)
        .whereType<String>()
        .firstOrNull;
    final isFolder = widget.section == 3;
    final title = isFolder ? AppPaths.basename(_group!) : _group!;
    final subtitle = widget.section == 1
        ? (tracks.firstOrNull?.artist ?? strings.unknownArtist)
        : isFolder
        ? _group!
        : strings.trackCountLabel(tracks.length);

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.surfaceColor,
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        border: Border.all(color: tokens.borderColor),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: strings.desktopBackToCollection,
            onPressed: () => _update(() {
              _group = null;
              _query.clear();
            }),
            icon: Icon(Icons.arrow_back_rounded, color: tokens.textColor),
          ),
          const SizedBox(width: 8),
          if (isFolder)
            Container(
              width: roomy ? 76 : 58,
              height: roomy ? 76 : 58,
              decoration: BoxDecoration(
                color: tokens.elevatedSurfaceColor,
                borderRadius: BorderRadius.circular(tokens.radiusMd),
                border: Border.all(color: tokens.borderColor),
              ),
              child: Icon(
                Icons.folder_rounded,
                size: 32,
                color: tokens.accentColor,
              ),
            )
          else
            DesktopArtwork(
              coverPath: coverPath,
              size: roomy ? 78 : 58,
              radius: widget.section == 2 ? 39 : tokens.radiusMd,
              seed: _group,
            ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tokens.displayStyle(
                    color: tokens.textColor,
                    fontSize: roomy ? 22 : 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.4,
                  ),
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    if (widget.section == 1 &&
                        tracks.firstOrNull?.artist != null &&
                        tracks.firstOrNull!.artist!.trim().isNotEmpty)
                      Flexible(
                        child: DesktopMetaLink(
                          text: subtitle,
                          style: tokens.bodyStyle(
                            color: tokens.subtextColor,
                            fontSize: 12.5,
                          ),
                          onTap: () => ref
                              .read(desktopLibraryJumpProvider.notifier)
                              .jumpToArtist(tracks.first.artist!),
                        ),
                      )
                    else
                      Flexible(
                        child: Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tokens.bodyStyle(
                            color: tokens.subtextColor,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                    Text(
                      ' · ${strings.trackCountLabel(tracks.length)} · ${formatDesktopDuration(totalMs)}',
                      style: tokens.bodyStyle(
                        color: tokens.subtextColor,
                        fontSize: 12.5,
                        fontFeatures: kTabularFigures,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (tracks.isNotEmpty) ...[
            const SizedBox(width: 10),
            FilledButton.icon(
              onPressed: () => player.playTrackList(tracks, 0),
              style: FilledButton.styleFrom(
                backgroundColor: tokens.accentColor,
                foregroundColor: tokens.onAccentColor,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(tokens.controlRadius),
                ),
              ),
              icon: const Icon(Icons.play_arrow_rounded, size: 18),
              label: Text(strings.desktopPlayAll),
            ),
            const SizedBox(width: 6),
            IconButton.outlined(
              tooltip: strings.desktopShuffleAll,
              onPressed: () => player.playShuffled(tracks),
              style: IconButton.styleFrom(
                foregroundColor: tokens.textColor,
                side: BorderSide(color: tokens.borderColor),
              ),
              icon: const Icon(Icons.shuffle_rounded, size: 18),
            ),
            const SizedBox(width: 4),
            IconButton.outlined(
              tooltip: strings.desktopAddAllToFavorites,
              onPressed: () =>
                  unawaited(_addTracksToFavorites(tracks, strings)),
              style: IconButton.styleFrom(
                foregroundColor: tokens.secondaryAccentColor,
                side: BorderSide(color: tokens.borderColor),
              ),
              icon: const Icon(Icons.favorite_border_rounded, size: 18),
            ),
            const SizedBox(width: 4),
            IconButton.outlined(
              tooltip: isFolder
                  ? strings.desktopCreatePlaylistFromFolder
                  : strings.addToPlaylist,
              onPressed: () => unawaited(
                showAddToPlaylistSheet(
                  context,
                  tracks: tracks,
                  initialPlaylistName: isFolder ? AppPaths.basename(_group!) : _group!,
                ),
              ),
              style: IconButton.styleFrom(
                foregroundColor: tokens.textColor,
                side: BorderSide(color: tokens.borderColor),
              ),
              icon: const Icon(Icons.playlist_add_rounded, size: 18),
            ),
            const SizedBox(width: 4),
            PopupMenuButton<String>(
              icon: Icon(Icons.more_horiz_rounded, color: tokens.textColor),
              onSelected: (v) =>
                  _handleGroupAction(v, _group!, tracks, strings, player),
              itemBuilder: (_) => _buildGroupMenu(strings, isFolder),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSelectionBar(
    LirveloThemeTokens tokens,
    AppStrings strings,
    List<rust_lib.Track> tracks,
    PlaybackController player,
  ) {
    final chosen = tracks.where((t) => _selected.contains(t.id)).toList();
    final allSelected = _selected.length == tracks.length && tracks.isNotEmpty;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: tokens.elevatedSurfaceColor,
        borderRadius: BorderRadius.circular(tokens.controlRadius),
        border: Border.all(color: tokens.accentColor.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Text(
            strings.desktopSelectedCount(_selected.length),
            style: tokens.bodyStyle(
              color: tokens.accentColor,
              fontSize: 13,
              fontWeight: FontWeight.w700,
              fontFeatures: kTabularFigures,
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () => setState(() {
              if (allSelected) {
                _selected.clear();
              } else {
                _selected.addAll(tracks.map((t) => t.id));
              }
            }),
            child: Text(
              allSelected
                  ? strings.desktopDeselectAll
                  : strings.desktopSelectAll,
            ),
          ),
          TextButton.icon(
            onPressed: chosen.isEmpty
                ? null
                : () => player.playTrackList(chosen, 0),
            icon: const Icon(Icons.play_arrow_rounded, size: 17),
            label: Text(strings.desktopPlaySelected),
          ),
          TextButton(
            onPressed: chosen.isEmpty
                ? null
                : () => player.addAllToQueue(chosen),
            child: Text(strings.addToQueue),
          ),
          TextButton(
            onPressed: chosen.isEmpty
                ? null
                : () => showAddToPlaylistSheet(context, tracks: chosen),
            child: Text(strings.addToPlaylist),
          ),
          TextButton(
            onPressed: chosen.isEmpty
                ? null
                : () => _addTracksToFavorites(chosen, strings),
            child: Text(strings.desktopAddAllToFavorites),
          ),
          const Spacer(),
          IconButton(
            tooltip: strings.desktopCloseLabel,
            onPressed: () => setState(_selected.clear),
            icon: Icon(
              Icons.close_rounded,
              color: tokens.subtextColor,
              size: 18,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupGrid(
    Map<String, List<rust_lib.Track>> groups,
    LibrarySortMode sortMode,
    LirveloThemeTokens tokens,
    AppStrings strings,
    PlaybackController player,
  ) {
    final names = _sortedGroupNames(groups, sortMode);

    return Scrollbar(
      controller: _scroll,
      thumbVisibility: false,
      child: GridView.builder(
        controller: _scroll,
        primary: false,
        padding: const EdgeInsets.only(bottom: 20),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 224,
          crossAxisSpacing: 16,
          mainAxisSpacing: 16,
          childAspectRatio: 0.77,
        ),
        itemCount: names.length,
        itemBuilder: (context, i) {
          final name = names[i];
          final list = groups[name]!;
          final coverPath = list
              .map((t) => t.coverPath)
              .whereType<String>()
              .firstOrNull;
          final isArtist = widget.section == 2;
          final isFolder = widget.section == 3;

          return DesktopEntrance(
            index: i,
            key: ValueKey((widget.section, name)),
            child: DesktopHover(
              lift: true,
              builder: (context, isHovered) => Material(
                animationDuration: LirveloMotionSpec.of(context).fastFade,
                color: isHovered
                    ? tokens.elevatedSurfaceColor
                    : tokens.surfaceColor,
                borderRadius: BorderRadius.circular(tokens.cardRadius),
                child: InkWell(
                  borderRadius: BorderRadius.circular(tokens.cardRadius),
                  onTap: () => _update(() {
                    _group = name;
                    _query.clear();
                  }),
                  onSecondaryTapDown: (d) async {
                    final rect = Offset.zero & MediaQuery.sizeOf(context);
                    final res = await showMenu<String>(
                      context: context,
                      position: RelativeRect.fromRect(
                        d.globalPosition & Size.zero,
                        rect,
                      ),
                      items: _buildGroupMenu(strings, isFolder),
                    );
                    if (res != null && mounted) {
                      _handleGroupAction(res, name, list, strings, player);
                    }
                  },
                  child: AnimatedContainer(
                    duration: LirveloMotionSpec.of(context).fastFade,
                    curve: LirveloMotionSpec.curveStandard,
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(tokens.cardRadius),
                      border: Border.all(
                        color: isHovered
                            ? tokens.accentColor.withValues(alpha: 0.55)
                            : Colors.transparent,
                      ),
                    ),
                    child: LayoutBuilder(
                      builder: (context, cardBounds) {
                        final textScale =
                            MediaQuery.textScalerOf(context).scale(14) / 14;
                        final artSide = math.min(
                          cardBounds.maxWidth,
                          math.max(
                            0.0,
                            cardBounds.maxHeight - 12 - 45 * textScale,
                          ),
                        );
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Stack(
                              children: [
                                if (isFolder)
                                  Container(
                                    width: artSide,
                                    height: artSide,
                                    decoration: BoxDecoration(
                                      color: tokens.elevatedSurfaceColor,
                                      borderRadius: BorderRadius.circular(
                                        tokens.radiusMd,
                                      ),
                                      border: Border.all(
                                        color: tokens.borderColor,
                                      ),
                                    ),
                                    child: Icon(
                                      Icons.folder_rounded,
                                      size: artSide * 0.36,
                                      color: tokens.accentColor,
                                    ),
                                  )
                                else
                                  DesktopArtwork(
                                    coverPath: coverPath,
                                    size: artSide,
                                    radius: isArtist
                                        ? artSide / 2
                                        : tokens.radiusMd,
                                    seed: name,
                                  ),
                                if (isHovered)
                                  Positioned(
                                    top: 6,
                                    right: 6,
                                    child: Container(
                                      decoration: BoxDecoration(
                                        color: tokens.surfaceColor.withValues(
                                          alpha: 0.9,
                                        ),
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                          color: tokens.borderColor,
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          IconButton(
                                            tooltip: strings
                                                .desktopAddAllToFavorites,
                                            icon: Icon(
                                              Icons.favorite_border_rounded,
                                              size: 16,
                                              color:
                                                  tokens.secondaryAccentColor,
                                            ),
                                            constraints:
                                                const BoxConstraints.tightFor(
                                                  width: 28,
                                                  height: 28,
                                                ),
                                            padding: EdgeInsets.zero,
                                            onPressed: () => unawaited(
                                              _addTracksToFavorites(
                                                list,
                                                strings,
                                              ),
                                            ),
                                          ),
                                          IconButton(
                                            tooltip: isFolder
                                                ? strings
                                                      .desktopCreatePlaylistFromFolder
                                                : strings.addToPlaylist,
                                            icon: Icon(
                                              Icons.playlist_add_rounded,
                                              size: 17,
                                              color: tokens.textColor,
                                            ),
                                            constraints:
                                                const BoxConstraints.tightFor(
                                                  width: 28,
                                                  height: 28,
                                                ),
                                            padding: EdgeInsets.zero,
                                            onPressed: () => unawaited(
                                              showAddToPlaylistSheet(
                                                context,
                                                tracks: list,
                                                initialPlaylistName: isFolder
                                                    ? AppPaths.basename(name)
                                                    : name,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                if (isHovered)
                                  Positioned(
                                    right: 8,
                                    bottom: 8,
                                    child: FilledButton(
                                      onPressed: () =>
                                          player.playTrackList(list, 0),
                                      style: FilledButton.styleFrom(
                                        backgroundColor: tokens.accentColor,
                                        foregroundColor: tokens.onAccentColor,
                                        shape: const CircleBorder(),
                                        padding: EdgeInsets.zero,
                                        minimumSize: const Size(36, 36),
                                        maximumSize: const Size(36, 36),
                                      ),
                                      child: const Icon(
                                        Icons.play_arrow_rounded,
                                        size: 21,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 9),
                            Text(
                              isFolder ? AppPaths.basename(name) : name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tokens.bodyStyle(
                                color: tokens.textColor,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              widget.section == 1
                                  ? (list.first.artist ?? strings.unknownArtist)
                                  : isFolder
                                  ? '${strings.trackCountLabel(list.length)} · $name'
                                  : strings.trackCountLabel(list.length),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tokens.bodyStyle(
                                color: tokens.subtextColor,
                                fontSize: 12,
                                fontFeatures: kTabularFigures,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildGroupList(
    Map<String, List<rust_lib.Track>> groups,
    LibrarySortMode sortMode,
    LirveloThemeTokens tokens,
    AppStrings strings,
    PlaybackController player,
  ) {
    final names = _sortedGroupNames(groups, sortMode);
    final isArtist = widget.section == 2;
    final isFolder = widget.section == 3;

    return Scrollbar(
      controller: _scroll,
      thumbVisibility: false,
      child: ListView.builder(
        controller: _scroll,
        primary: false,
        itemCount: names.length,
        itemExtent: 64,
        padding: const EdgeInsets.only(bottom: 20),
        itemBuilder: (context, i) {
          final name = names[i];
          final list = groups[name]!;
          final totalMs = list.fold<int>(
            0,
            (sum, t) => sum + (t.durationMs ?? 0),
          );
          final coverPath = list
              .map((t) => t.coverPath)
              .whereType<String>()
              .firstOrNull;

          return DesktopEntrance(
            index: i,
            key: ValueKey((widget.section, name)),
            child: DesktopHover(
              builder: (context, isHovered) => Material(
                animationDuration: LirveloMotionSpec.of(context).fastFade,
                color: isHovered
                    ? tokens.elevatedSurfaceColor
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(tokens.radiusSm),
                child: InkWell(
                  borderRadius: BorderRadius.circular(tokens.radiusSm),
                  onTap: () => _update(() {
                    _group = name;
                    _query.clear();
                  }),
                  onSecondaryTapDown: (d) async {
                    final rect = Offset.zero & MediaQuery.sizeOf(context);
                    final res = await showMenu<String>(
                      context: context,
                      position: RelativeRect.fromRect(
                        d.globalPosition & Size.zero,
                        rect,
                      ),
                      items: _buildGroupMenu(strings, isFolder),
                    );
                    if (res != null && mounted) {
                      _handleGroupAction(res, name, list, strings, player);
                    }
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      children: [
                        if (isFolder)
                          Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: tokens.elevatedSurfaceColor,
                              borderRadius: BorderRadius.circular(
                                tokens.radiusSm,
                              ),
                              border: Border.all(color: tokens.borderColor),
                            ),
                            child: Icon(
                              Icons.folder_rounded,
                              size: 22,
                              color: tokens.accentColor,
                            ),
                          )
                        else
                          DesktopArtwork(
                            coverPath: coverPath,
                            size: 44,
                            radius: isArtist ? 22 : tokens.radiusSm,
                            seed: name,
                          ),
                        const SizedBox(width: 14),
                        Expanded(
                          flex: 3,
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                isFolder ? AppPaths.basename(name) : name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: tokens.bodyStyle(
                                  color: tokens.textColor,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                widget.section == 1
                                    ? (list.first.artist ??
                                          strings.unknownArtist)
                                    : isFolder
                                    ? name
                                    : strings.trackCountLabel(list.length),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: tokens.bodyStyle(
                                  color: tokens.subtextColor,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          '${strings.trackCountLabel(list.length)} · ${formatDesktopDuration(totalMs)}',
                          style: tokens.bodyStyle(
                            color: tokens.subtextColor,
                            fontSize: 12,
                            fontFeatures: kTabularFigures,
                          ),
                        ),
                        const SizedBox(width: 10),
                        if (isHovered) ...[
                          IconButton(
                            tooltip: strings.desktopAddAllToFavorites,
                            onPressed: () =>
                                unawaited(_addTracksToFavorites(list, strings)),
                            icon: Icon(
                              Icons.favorite_border_rounded,
                              size: 18,
                              color: tokens.secondaryAccentColor,
                            ),
                          ),
                          IconButton(
                            tooltip: isFolder
                                ? strings.desktopCreatePlaylistFromFolder
                                : strings.addToPlaylist,
                            onPressed: () => unawaited(
                              showAddToPlaylistSheet(
                                context,
                                tracks: list,
                                initialPlaylistName: isFolder
                                    ? AppPaths.basename(name)
                                    : name,
                              ),
                            ),
                            icon: Icon(
                              Icons.playlist_add_rounded,
                              size: 19,
                              color: tokens.subtextColor,
                            ),
                          ),
                          IconButton(
                            tooltip: strings.desktopPlayAll,
                            onPressed: () => player.playTrackList(list, 0),
                            icon: Icon(
                              Icons.play_arrow_rounded,
                              color: tokens.accentColor,
                            ),
                          ),
                        ] else
                          const SizedBox(width: 40),
                        PopupMenuButton<String>(
                          icon: Icon(
                            Icons.more_horiz_rounded,
                            color: tokens.subtextColor,
                            size: 19,
                          ),
                          onSelected: (v) => _handleGroupAction(
                            v,
                            name,
                            list,
                            strings,
                            player,
                          ),
                          itemBuilder: (_) =>
                              _buildGroupMenu(strings, isFolder),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildTableHeader(
    LirveloThemeTokens tokens,
    AppStrings strings,
    double maxWidth,
  ) {
    final showArtist = _visibleColumns.contains(_TrackColumn.artist);
    final showAlbum =
        _visibleColumns.contains(_TrackColumn.album) && maxWidth >= 640;
    final showFormat =
        _visibleColumns.contains(_TrackColumn.format) && maxWidth >= 760;
    final showBitrate =
        _visibleColumns.contains(_TrackColumn.bitrate) && maxWidth >= 860;
    final showYear =
        _visibleColumns.contains(_TrackColumn.year) && maxWidth >= 820;
    final showFolder =
        _visibleColumns.contains(_TrackColumn.folder) && maxWidth >= 900;
    final showDuration = _visibleColumns.contains(_TrackColumn.duration);

    Widget col(int i, String title) => InkWell(
      onTap: () => _update(() {
        _tableSortReverse = _tableSortCol == i && !_tableSortReverse;
        _tableSortCol = i;
      }),
      borderRadius: BorderRadius.circular(4),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Row(
          children: [
            Flexible(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tokens.bodyStyle(
                  color: _tableSortCol == i
                      ? tokens.accentColor
                      : tokens.subtextColor,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (_tableSortCol == i) ...[
              const SizedBox(width: 4),
              Icon(
                _tableSortReverse
                    ? Icons.arrow_downward_rounded
                    : Icons.arrow_upward_rounded,
                color: tokens.accentColor,
                size: 14,
              ),
            ],
          ],
        ),
      ),
    );

    return Container(
      height: 36,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: tokens.borderColor)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 44,
            child: Center(
              child: Text(
                '#',
                style: tokens.bodyStyle(
                  color: tokens.subtextColor,
                  fontSize: 12,
                  fontFeatures: kTabularFigures,
                ),
              ),
            ),
          ),
          Expanded(flex: 4, child: col(0, strings.desktopColTitle)),
          if (showArtist)
            Expanded(flex: 3, child: col(1, strings.desktopColArtist)),
          if (showAlbum)
            Expanded(flex: 3, child: col(2, strings.desktopColAlbum)),
          if (showFolder)
            Expanded(flex: 2, child: col(6, strings.desktopColFolder)),
          if (showYear)
            SizedBox(width: 62, child: col(5, strings.desktopColYear)),
          if (showFormat)
            SizedBox(width: 70, child: col(3, strings.desktopColFormat)),
          if (showBitrate)
            SizedBox(width: 78, child: col(7, strings.desktopColBitrate)),
          if (showDuration)
            SizedBox(width: 58, child: col(4, strings.desktopColDuration)),
          const SizedBox(width: 78),
        ],
      ),
    );
  }

  Widget _buildTrackRow({
    required double artworkSize,
    required List<rust_lib.Track> tracks,
    required int index,
    required double maxWidth,
    required AppStrings strings,
    required LirveloThemeTokens tokens,
  }) {
    final t = tracks[index];
    final ctrl = ref.read(playbackControllerProvider.notifier);
    final chosen = _selected.contains(t.id);
    final isFav = _favoriteIds.contains(t.id);

    final showArtist = _visibleColumns.contains(_TrackColumn.artist);
    final showAlbum =
        _visibleColumns.contains(_TrackColumn.album) && maxWidth >= 640;
    final showFormat =
        _visibleColumns.contains(_TrackColumn.format) && maxWidth >= 760;
    final showBitrate =
        _visibleColumns.contains(_TrackColumn.bitrate) && maxWidth >= 860;
    final showYear =
        _visibleColumns.contains(_TrackColumn.year) && maxWidth >= 820;
    final showFolder =
        _visibleColumns.contains(_TrackColumn.folder) && maxWidth >= 900;
    final showDuration = _visibleColumns.contains(_TrackColumn.duration);

    void handleAction(String val) {
      switch (val) {
        case 'play':
          ctrl.playTrackList(tracks, index);
        case 'next':
          ctrl.playNext(t);
        case 'queue':
          ctrl.addToQueue(t);
        case 'playlist':
          showAddToPlaylistSheet(context, tracks: [t]);
        case 'favorite':
          unawaited(_toggleFavorite(t.id));
        case 'album':
          _update(() {
            _group = t.album?.trim().isNotEmpty == true
                ? t.album!.trim()
                : strings.unknownAlbum;
          });
          widget.onJumpSection(1);
        case 'artist':
          _update(() {
            _group = t.artist?.trim().isNotEmpty == true
                ? t.artist!.trim()
                : strings.unknownArtist;
          });
          widget.onJumpSection(2);
        case 'edit':
          unawaited(
            showMotionDialog<void>(
              context: context,
              builder: (_) => MetadataEditorDialog(
                track: t,
                onTrackUpdated: (_) =>
                    ref.read(libraryProvider.notifier).scan(),
              ),
            ),
          );
        case 'lyrics':
          unawaited(showLyricsSearchSheet(context, track: t));
        case 'info':
          unawaited(
            showTrackInfoDialog(
              context,
              track: t,
              strings: strings,
              tokens: tokens,
            ),
          );
        case 'reveal':
          unawaited(_revealInExplorer(t.path));
      }
    }

    List<PopupMenuEntry<String>> buildMenu() => [
      PopupMenuItem(value: 'play', child: Text(strings.desktopPlayAll)),
      PopupMenuItem(value: 'next', child: Text(strings.playNext)),
      PopupMenuItem(value: 'queue', child: Text(strings.addToQueue)),
      PopupMenuItem(value: 'playlist', child: Text(strings.addToPlaylist)),
      const PopupMenuDivider(),
      PopupMenuItem(
        value: 'favorite',
        child: Text(
          isFav ? strings.desktopFavoriteRemove : strings.desktopFavoriteAdd,
        ),
      ),
      if (t.album != null && t.album!.trim().isNotEmpty)
        PopupMenuItem(value: 'album', child: Text(strings.goToAlbum)),
      if (t.artist != null && t.artist!.trim().isNotEmpty)
        PopupMenuItem(value: 'artist', child: Text(strings.goToArtist)),
      const PopupMenuDivider(),
      PopupMenuItem(value: 'edit', child: Text(strings.desktopEditTags)),
      PopupMenuItem(value: 'lyrics', child: Text(strings.desktopLyricsTab)),
      PopupMenuItem(value: 'info', child: Text(strings.menuTrackInfo)),
      PopupMenuItem(
        value: 'reveal',
        child: Text(strings.desktopRevealInExplorer),
      ),
    ];

    Widget cell(String? value) => Padding(
      padding: const EdgeInsets.only(right: 10),
      child: Text(
        value?.isNotEmpty == true ? value! : '—',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: tokens.bodyStyle(color: tokens.subtextColor, fontSize: 12.5),
      ),
    );

    return Consumer(
      builder: (context, ref, _) {
        final active = ref.watch(
          playbackControllerProvider.select(
            (a) => a.value?.currentTrack?.id == t.id,
          ),
        );
        final playing = ref.watch(
          playbackControllerProvider.select((a) => a.value?.isPlaying == true),
        );

        return DesktopHover(
          builder: (context, isHovered) {
            final rowBg = chosen
                ? tokens.accentColor.withValues(alpha: 0.16)
                : active
                ? tokens.accentColor.withValues(alpha: 0.10)
                : isHovered
                ? tokens.elevatedSurfaceColor
                : Colors.transparent;

            return Material(
              animationDuration: LirveloMotionSpec.of(context).fastFade,
              color: rowBg,
              borderRadius: BorderRadius.circular(tokens.radiusSm),
              child: InkWell(
                borderRadius: BorderRadius.circular(tokens.radiusSm),
                onTap: () {
                  if (HardwareKeyboard.instance.isControlPressed ||
                      _selected.isNotEmpty) {
                    setState(() {
                      if (!_selected.remove(t.id)) _selected.add(t.id);
                    });
                  } else {
                    if (active) {
                      ctrl.togglePlayPause();
                    } else {
                      ctrl.playTrackList(tracks, index);
                    }
                  }
                },
                onSecondaryTapDown: (d) async {
                  final rect = Offset.zero & MediaQuery.sizeOf(context);
                  final result = await showMenu<String>(
                    context: context,
                    position: RelativeRect.fromRect(
                      d.globalPosition & Size.zero,
                      rect,
                    ),
                    items: buildMenu(),
                  );
                  if (result != null && mounted) handleAction(result);
                },
                child: Row(
                  children: [
                    SizedBox(
                      width: 44,
                      child: Center(
                        child: chosen
                            ? Icon(
                                Icons.check_rounded,
                                color: tokens.accentColor,
                                size: 17,
                              )
                            : isHovered
                            ? Icon(
                                active && playing
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                color: tokens.accentColor,
                                size: 19,
                              )
                            : active
                            ? _PlayingMark(
                                playing: playing,
                                color: tokens.accentColor,
                              )
                            : Text(
                                '${index + 1}',
                                style: tokens.bodyStyle(
                                  color: tokens.subtextColor,
                                  fontSize: 12,
                                  fontFeatures: kTabularFigures,
                                ),
                              ),
                      ),
                    ),
                    Expanded(
                      flex: 4,
                      child: Row(
                        children: [
                          DesktopArtwork(
                            coverPath: t.coverPath,
                            size: artworkSize,
                            radius: tokens.radiusSm,
                            seed: t.album ?? t.artist ?? t.title,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              t.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tokens.bodyStyle(
                                color: active
                                    ? tokens.accentColor
                                    : tokens.textColor,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                        ],
                      ),
                    ),
                    if (showArtist)
                      Expanded(
                        flex: 3,
                        child: Padding(
                          padding: const EdgeInsets.only(right: 10),
                          child: DesktopMetaLink(
                            text: t.artist?.isNotEmpty == true
                                ? t.artist!
                                : '—',
                            style: tokens.bodyStyle(
                              color: tokens.subtextColor,
                              fontSize: 13,
                            ),
                            onTap:
                                t.artist != null && t.artist!.trim().isNotEmpty
                                ? () => ref
                                      .read(desktopLibraryJumpProvider.notifier)
                                      .jumpToArtist(t.artist!)
                                : null,
                          ),
                        ),
                      ),
                    if (showAlbum)
                      Expanded(
                        flex: 3,
                        child: Padding(
                          padding: const EdgeInsets.only(right: 10),
                          child: DesktopMetaLink(
                            text: t.album?.isNotEmpty == true ? t.album! : '—',
                            style: tokens.bodyStyle(
                              color: tokens.subtextColor,
                              fontSize: 13,
                            ),
                            onTap: t.album != null && t.album!.trim().isNotEmpty
                                ? () => ref
                                      .read(desktopLibraryJumpProvider.notifier)
                                      .jumpToAlbum(t.album!)
                                : null,
                          ),
                        ),
                      ),
                    if (showFolder)
                      Expanded(
                        flex: 2,
                        child: cell(AppPaths.basename(AppPaths.dirname(t.path))),
                      ),
                    if (showYear)
                      SizedBox(
                        width: 62,
                        child: Text(
                          t.year?.toString() ?? '—',
                          style: tokens.bodyStyle(
                            color: tokens.subtextColor,
                            fontSize: 12,
                            fontFeatures: kTabularFigures,
                          ),
                        ),
                      ),
                    if (showFormat)
                      SizedBox(
                        width: 70,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.elevatedSurfaceColor,
                              borderRadius: BorderRadius.circular(
                                tokens.controlRadius * 0.5,
                              ),
                              border: Border.all(
                                color: tokens.borderColor.withValues(
                                  alpha: 0.65,
                                ),
                              ),
                            ),
                            child: Text(
                              (t.format ?? '—').toUpperCase(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tokens.bodyStyle(
                                color: tokens.subtextColor,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                fontFeatures: kTabularFigures,
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (showBitrate)
                      SizedBox(
                        width: 78,
                        child: Text(
                          t.bitrate != null && t.bitrate! > 0
                              ? '${t.bitrate} kbps'
                              : '—',
                          style: tokens.bodyStyle(
                            color: tokens.subtextColor,
                            fontSize: 12,
                            fontFeatures: kTabularFigures,
                          ),
                        ),
                      ),
                    if (showDuration)
                      SizedBox(
                        width: 58,
                        child: Text(
                          formatDesktopDuration(t.durationMs ?? 0),
                          style: tokens.bodyStyle(
                            color: tokens.subtextColor,
                            fontSize: 13,
                            fontFeatures: kTabularFigures,
                          ),
                        ),
                      ),
                    SizedBox(
                      width: 36,
                      child: (isFav || isHovered)
                          ? PlaybackMotion(
                              favorite: isFav,
                              child: IconButton(
                                tooltip: isFav
                                    ? strings.desktopFavoriteRemove
                                    : strings.desktopFavoriteAdd,
                                onPressed: () => _toggleFavorite(t.id),
                                icon: Icon(
                                  isFav
                                      ? Icons.favorite_rounded
                                      : Icons.favorite_border_rounded,
                                  size: 16,
                                  color: isFav
                                      ? tokens.accentColor
                                      : tokens.subtextColor,
                                ),
                                padding: EdgeInsets.zero,
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                    SizedBox(
                      width: 42,
                      child: PopupMenuButton<String>(
                        icon: Icon(
                          Icons.more_horiz_rounded,
                          color: isHovered
                              ? tokens.textColor
                              : tokens.subtextColor.withValues(alpha: 0.45),
                          size: 19,
                        ),
                        onSelected: handleAction,
                        itemBuilder: (_) => buildMenu(),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _RemovableFilterChip extends StatelessWidget {
  const _RemovableFilterChip({required this.label, required this.onRemove});

  final String label;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    return InputChip(
      label: Text(
        label,
        style: tokens.bodyStyle(
          color: tokens.textColor,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
      backgroundColor: tokens.elevatedSurfaceColor,
      side: BorderSide(color: tokens.accentColor.withValues(alpha: 0.55)),
      deleteIcon: Icon(
        Icons.close_rounded,
        size: 15,
        color: tokens.subtextColor,
      ),
      onDeleted: onRemove,
      visualDensity: VisualDensity.compact,
    );
  }
}

class _CompactViewToggle extends StatelessWidget {
  const _CompactViewToggle({
    required this.isGrid,
    required this.tokens,
    required this.gridTooltip,
    required this.listTooltip,
    required this.onChanged,
  });

  final bool isGrid;
  final LirveloThemeTokens tokens;
  final String gridTooltip;
  final String listTooltip;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    Widget item(bool grid, IconData icon, String tooltip) {
      final active = isGrid == grid;
      return Tooltip(
        message: tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(tokens.controlRadius - 2),
          onTap: () => onChanged(grid),
          child: Container(
            width: 30,
            height: 28,
            decoration: BoxDecoration(
              color: active ? tokens.elevatedSurfaceColor : Colors.transparent,
              borderRadius: BorderRadius.circular(tokens.controlRadius - 2),
            ),
            child: Icon(
              icon,
              size: 16,
              color: active ? tokens.accentColor : tokens.subtextColor,
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: tokens.surfaceColor,
        borderRadius: BorderRadius.circular(tokens.controlRadius),
        border: Border.all(color: tokens.borderColor),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          item(true, Icons.grid_view_rounded, gridTooltip),
          item(false, Icons.view_list_rounded, listTooltip),
        ],
      ),
    );
  }
}

/// Follow actual playhead ticks. Pausing or buffering stops the meter.
class _PlayingMark extends ConsumerWidget {
  const _PlayingMark({required this.playing, required this.color});
  final bool playing;
  final Color color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final motion = LirveloMotionSpec.of(context);
    if (!playing || !motion.spatialMotionEnabled) {
      return Icon(
        playing ? Icons.graphic_eq_rounded : Icons.pause_rounded,
        size: 17,
        color: color,
      );
    }
    final tick = ref.watch(
      playbackControllerProvider.select(
        (value) => (value.value?.position.inMilliseconds ?? 0) ~/ 160,
      ),
    );
    return RepaintBoundary(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < 4; i++)
            AnimatedContainer(
              curve: LirveloMotionSpec.curveStandard,
              duration: motion.durationControl,
              width: 2.5,
              margin: const EdgeInsets.symmetric(horizontal: 1),
              height: 4 + 12 * (math.sin(tick * 1.7 + i * 2.25)).abs(),
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
        ],
      ),
    );
  }
}
