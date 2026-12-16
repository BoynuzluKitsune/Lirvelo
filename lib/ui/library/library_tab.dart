import 'package:lirvelo/ui/components/motion_switcher.dart';
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/components/motion_bottom_sheet.dart';
import 'package:lirvelo/settings/library_sort_preferences.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart'
    show LibraryJumpTarget, libraryJumpTargetProvider, libraryProvider;
import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/add_to_playlist_sheet.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/components/multi_select_action_bar.dart';
import 'package:lirvelo/ui/components/playlist_artwork_collage.dart';
import 'package:lirvelo/ui/components/lirvelo_logo_mark.dart';
import 'package:lirvelo/ui/components/track_selection_badge.dart';
import 'package:lirvelo/ui/library/metadata_editor_dialog.dart';
import 'package:lirvelo/ui/navigation/navigation_back_controller.dart';
import 'package:lirvelo/library/library_refresh.dart';
import 'package:path/path.dart' as p;

class FolderGroup {
  const FolderGroup({
    required this.path,
    required this.name,
    required this.relativePath,
    required this.tracks,
  });

  final String path;
  final String name;
  final String relativePath;
  final List<rust.Track> tracks;
}

class LibraryTab extends ConsumerStatefulWidget {
  const LibraryTab({super.key});

  @override
  ConsumerState<LibraryTab> createState() => _LibraryTabState();
}

class _LibraryTabState extends ConsumerState<LibraryTab>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late TabController _tabController;
  Widget? _visibleContent;
  (List<rust.Track>, LibraryFilterState)? _trackInput;
  List<rust.Track> _folderTracks = const [];
  List<rust.Track> _filteredTracks = const [];
  (List<rust.Track>, String)? _folderInput;
  List<FolderGroup> _folders = const [];
  final _albumGroups = _LibraryGroups();
  final _artistGroups = _LibraryGroups();
  final _searchController = TextEditingController();
  final _tracksScrollController = ScrollController();
  bool _searchExpanded = false;
  bool _initialScanRequested = false;
  Timer? _searchDebounce;
  String? _selectedFolderPath;
  String? _selectedAlbumName;
  String? _selectedArtistName;
  final ValueNotifier<String?> _draggedLetter = ValueNotifier<String?>(null);
  final ValueNotifier<String?> _activeScrollLetter = ValueNotifier<String?>(
    null,
  );
  final ValueNotifier<double?> _dragLocalY = ValueNotifier<double?>(null);
  final _alphabetOffsets = <String, int>{};
  Timer? _alphabetCooldown;
  String? _pendingAlphabetLetter;
  List<rust.Track> _primaryTracks = const [];
  double _shelfHeight = 0;
  double _primaryItemHeight = 64.0;
  final Set<int> _selectedTrackIds = {};
  int _lastSubTabIndex = 0;
  bool _suppressSubTabHistory = false;
  int _lastHandledJumpNonce = 0;

  static final List<String> _alphabet = [
    '#',
    ...List.generate(26, (i) => String.fromCharCode(65 + i)),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tabController = TabController(length: 4, vsync: this);
    _tabController.addListener(_handleTabChange);
    _tracksScrollController.addListener(_handleTracksScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final pending = ref.read(libraryJumpTargetProvider);
      if (pending.nonce != _lastHandledJumpNonce) {
        _applyJumpTarget(pending);
      }
    });
  }

  void _applyJumpTarget(LibraryJumpTarget target) {
    if (!mounted || target.nonce == _lastHandledJumpNonce) return;
    _lastHandledJumpNonce = target.nonce;
    if (target.album == null && target.artist == null) return;

    if (_searchExpanded || _searchController.text.isNotEmpty) {
      _searchExpanded = false;
      _searchDebounce?.cancel();
      _searchController.clear();
      unawaited(ref.read(libraryProvider.notifier).search(''));
    }
    _selectedTrackIds.clear();

    if (target.album != null) {
      setState(() {
        _selectedAlbumName = target.album;
        _selectedArtistName = null;
        _selectedFolderPath = null;
      });
      if (_tabController.index != 1) {
        _suppressSubTabHistory = true;
        _lastSubTabIndex = 1;
        _tabController.animateTo(1, duration: Duration.zero);
      }
      unawaited(ref.read(libraryProvider.notifier).setTab(1));
      ref
          .read(navigationBackProvider.notifier)
          .setLibraryUiState(
            searchOpen: false,
            multiSelectActive: false,
            folderDetailOpen: false,
            albumDetailOpen: true,
            artistDetailOpen: false,
          );
    } else if (target.artist != null) {
      setState(() {
        _selectedArtistName = target.artist;
        _selectedAlbumName = null;
        _selectedFolderPath = null;
      });
      if (_tabController.index != 2) {
        _suppressSubTabHistory = true;
        _lastSubTabIndex = 2;
        _tabController.animateTo(2, duration: Duration.zero);
      }
      unawaited(ref.read(libraryProvider.notifier).setTab(2));
      ref
          .read(navigationBackProvider.notifier)
          .setLibraryUiState(
            searchOpen: false,
            multiSelectActive: false,
            folderDetailOpen: false,
            albumDetailOpen: false,
            artistDetailOpen: true,
          );
    }
    ref.read(libraryJumpTargetProvider.notifier).clear();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final perm = ref.read(libraryProvider).value?.permission;
      if (perm != 'granted') {
        unawaited(ref.read(libraryProvider.notifier).refreshPermission());
      }
    }
  }

  void _handleTabChange() {
    if (_tabController.indexIsChanging) return;
    final newTab = _tabController.index;
    if (!_suppressSubTabHistory && newTab != _lastSubTabIndex) {
      ref
          .read(navigationBackProvider.notifier)
          .recordLibrarySubTabChange(_lastSubTabIndex, newTab);
    }
    _lastSubTabIndex = newTab;
    _suppressSubTabHistory = false;
    ref.read(libraryProvider.notifier).setTab(newTab);
    if (newTab != 1 && _selectedAlbumName != null) {
      setState(() => _selectedAlbumName = null);
      ref
          .read(navigationBackProvider.notifier)
          .setLibraryUiState(albumDetailOpen: false);
    }
    if (newTab != 2 && _selectedArtistName != null) {
      setState(() => _selectedArtistName = null);
      ref
          .read(navigationBackProvider.notifier)
          .setLibraryUiState(artistDetailOpen: false);
    }
    if (newTab != 3 && _selectedFolderPath != null) {
      setState(() => _selectedFolderPath = null);
      ref
          .read(navigationBackProvider.notifier)
          .setLibraryUiState(folderDetailOpen: false);
    }
    if (_selectedTrackIds.isNotEmpty) {
      setState(() => _selectedTrackIds.clear());
      ref
          .read(navigationBackProvider.notifier)
          .setLibraryUiState(multiSelectActive: false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tabController.removeListener(_handleTabChange);
    _tracksScrollController.removeListener(_handleTracksScroll);
    _tabController.dispose();
    _searchDebounce?.cancel();
    _searchController.dispose();
    _alphabetCooldown?.cancel();
    _tracksScrollController.dispose();
    _draggedLetter.dispose();
    _activeScrollLetter.dispose();
    _dragLocalY.dispose();
    super.dispose();
  }

  void _handleTracksScroll() {
    if (!mounted ||
        !_tracksScrollController.hasClients ||
        _primaryTracks.isEmpty ||
        _primaryItemHeight <= 0) {
      return;
    }
    final topIdx =
        ((_tracksScrollController.offset - _shelfHeight) / _primaryItemHeight)
            .floor()
            .clamp(0, _primaryTracks.length - 1);
    final letter = _normalizeLeadingChar(_primaryTracks[topIdx].title);
    if (letter != _activeScrollLetter.value) {
      _activeScrollLetter.value = _draggedLetter.value ?? letter;
    }
  }

  String _normalizeLeadingChar(String str) {
    if (str.isEmpty) return '#';
    final first = str[0].toUpperCase();
    return switch (first) {
      'Ç' => 'C',
      'Ğ' => 'G',
      'I' || 'İ' => 'I',
      'Ö' => 'O',
      'Ş' => 'S',
      'Ü' => 'U',
      _ =>
        (first.codeUnitAt(0) >= 65 && first.codeUnitAt(0) <= 90) ? first : '#',
    };
  }

  void _indexAlphabet(List<rust.Track> tracks) {
    if (identical(tracks, _primaryTracks)) return;
    _primaryTracks = tracks;
    _pendingAlphabetLetter = null;
    _alphabetOffsets.clear();
    for (var i = 0; i < tracks.length; i++) {
      final letter = _normalizeLeadingChar(tracks[i].title);
      _alphabetOffsets.putIfAbsent(letter, () => i);
    }
    int? next;
    for (final letter in _alphabet.reversed) {
      next = _alphabetOffsets[letter] ?? next;
      if (next != null) _alphabetOffsets[letter] = next;
    }
  }

  void _jumpToAlphabetLetter(String letter, double itemHeight) {
    final targetIdx = _alphabetOffsets[letter];
    if (targetIdx == null || !_tracksScrollController.hasClients) return;
    if (_alphabetCooldown != null) {
      _pendingAlphabetLetter = letter;
      return;
    }
    _alphabetCooldown = Timer(const Duration(milliseconds: 50), () {
      _alphabetCooldown = null;
      final pending = _pendingAlphabetLetter;
      _pendingAlphabetLetter = null;
      if (pending != null && pending != letter) {
        _jumpToAlphabetLetter(pending, _primaryItemHeight);
      }
    });
    HapticFeedback.selectionClick();
    final offset = (_shelfHeight + targetIdx * itemHeight).clamp(
      0.0,
      _tracksScrollController.position.maxScrollExtent,
    );
    _tracksScrollController.jumpTo(offset);
  }

  void _hideFolder(FolderGroup folder, AppStrings strings) {
    ref.read(libraryFilterProvider.notifier).addExcludedFolder(folder.path);
    if (_selectedFolderPath == folder.path) {
      setState(() => _selectedFolderPath = null);
    }
    LirveloToast.show(
      ToastMessage(
        content: Text(strings.folderHidden),
        action: ToastAction(
          label: strings.undo,
          onPressed: () {
            ref
                .read(libraryFilterProvider.notifier)
                .removeExcludedFolder(folder.path);
          },
        ),
      ),
    );
  }

  Future<void> _addTracksToFavorites(
    List<rust.Track> tracks,
    AppStrings strings,
  ) async {
    try {
      final dbPath = await AppPaths.databasePath();
      final trackIds = tracks.map((t) => t.id).toList();

      final addedCount = await rust.addTracksToFavorites(
        dbPath: dbPath,
        trackIds: Int64List.fromList(trackIds),
      );

      ref.read(libraryRefreshProvider.notifier).playlistsChanged();

      if (mounted) {
        LirveloToast.show(
          ToastMessage(
            content: Text(strings.addedTracksToFavorites(addedCount.toInt())),
          ),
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

  Future<void> _showLibrarySort(
    LibrarySortTab tab,
    LibrarySortMode selected,
    AppStrings strings,
    LirveloThemeTokens tokens,
  ) async {
    final sort = await showMotionBottomSheet<LibrarySortMode>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final option in tab.options)
              ListTile(
                key: Key('library_sort_${option.name}'),
                title: Text(_librarySortLabel(tab, option, strings)),
                selected: option == selected,
                trailing: option == selected
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: () => Navigator.pop(context, option),
              ),
          ],
        ),
      ),
    );
    if (mounted && sort != null && sort != selected) {
      await ref.read(appSettingsProvider.notifier).setLibrarySort(tab, sort);
    }
  }

  String _librarySortLabel(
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

  List<MapEntry<String, List<rust.Track>>> _orderedGroups(
    Map<String, List<rust.Track>> groups,
    List<String> dbOrder,
    LibrarySortMode mode, {
    required bool recount,
  }) {
    final order = {for (var i = 0; i < dbOrder.length; i++) dbOrder[i]: i};
    final entries = groups.entries.toList();
    final count = switch (mode) {
      LibrarySortMode.trackCount => (List<rust.Track> tracks) => tracks.length,
      LibrarySortMode.albumCount =>
        (List<rust.Track> tracks) => tracks
            .map((track) => (track.album ?? '').trim())
            .where((album) => album.isNotEmpty)
            .toSet()
            .length,
      _ => null,
    };
    final counts = count == null
        ? <String, int>{}
        : {for (final entry in entries) entry.key: count(entry.value)};
    return entries..sort((a, b) {
      if (count != null && recount) {
        final byCount = counts[b.key]!.compareTo(counts[a.key]!);
        if (byCount != 0) return byCount;
      }
      final byDatabaseOrder = (order[a.key] ?? dbOrder.length).compareTo(
        order[b.key] ?? dbOrder.length,
      );
      return byDatabaseOrder != 0
          ? byDatabaseOrder
          : a.key.toLowerCase().compareTo(b.key.toLowerCase());
    });
  }

  @override
  Widget build(BuildContext context) {
    final librarySort = ref.watch(
      appSettingsProvider.select((s) => s.librarySort),
    );
    ref.listen(appSettingsProvider.select((s) => s.librarySort), (
      previous,
      next,
    ) {
      if (previous == next ||
          ref.read(libraryProvider).value?.permission != 'granted') {
        return;
      }
      if (previous?.tracks != next.tracks &&
          _tracksScrollController.hasClients) {
        _tracksScrollController.jumpTo(0);
        _activeScrollLetter.value = null;
      }
      unawaited(ref.read(libraryProvider.notifier).reloadSort());
    });
    ref.listen(libraryJumpTargetProvider, (_, next) {
      _applyJumpTarget(next);
    });

    ref.listen(navigationBackProvider.select((s) => s.backActionNonce), (_, _) {
      final action = ref.read(navigationBackProvider).lastBackAction;
      if (!mounted || action == null) return;
      if (action == 'close_library_multiselect') {
        setState(() => _selectedTrackIds.clear());
      } else if (action == 'close_library_search') {
        setState(() {
          _searchExpanded = false;
          _searchDebounce?.cancel();
          _searchController.clear();
        });
        ref.read(libraryProvider.notifier).search('');
      } else if (action == 'close_library_folder') {
        setState(() {
          _selectedFolderPath = null;
          _selectedTrackIds.clear();
        });
      } else if (action == 'close_library_album') {
        setState(() {
          _selectedAlbumName = null;
          _selectedTrackIds.clear();
        });
      } else if (action == 'close_library_artist') {
        setState(() {
          _selectedArtistName = null;
          _selectedTrackIds.clear();
        });
      } else if (action.startsWith('pop_library_subtab:')) {
        final idx = int.tryParse(action.split(':').last);
        if (idx != null && idx >= 0 && idx < 4 && _tabController.index != idx) {
          _suppressSubTabHistory = true;
          _tabController.animateTo(idx);
        }
      }
    });

    final libraryAsync = ref.watch(libraryProvider);
    final libraryNotifier = ref.read(libraryProvider.notifier);
    final filterState = ref.watch(libraryFilterProvider);
    final appSettings = ref.watch(appSettingsProvider);
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);

    if (!TickerMode.valuesOf(context).enabled) {
      return _visibleContent ?? const SizedBox.shrink();
    }
    return _visibleContent = SafeArea(
      bottom: false,
      child: libraryAsync.when(
        loading: () => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LirveloLogoMark(
                size: 48,
                upperColor: tokens.textColor.withValues(alpha: 0.8),
                lowerColor: tokens.accentColor,
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: tokens.accentColor,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                strings.preparingLibrary,
                style: TextStyle(fontSize: 13, color: tokens.subtextColor),
              ),
            ],
          ),
        ),
        error: (err, _) => Center(child: Text(strings.errorMessageLabel(err))),
        data: (library) {
          if (library.permission != 'granted') {
            final permanent = library.permission == 'permanentlyDenied';
            return Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 76,
                      height: 76,
                      decoration: BoxDecoration(
                        color: tokens.surfaceColor,
                        borderRadius: BorderRadius.circular(tokens.radiusLg),
                        border: Border.all(
                          color: tokens.accentColor.withValues(alpha: 0.35),
                        ),
                      ),
                      alignment: Alignment.center,
                      child: LirveloLogoMark(
                        size: 46,
                        upperColor: tokens.textColor,
                        lowerColor: tokens.accentColor,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      permanent
                          ? strings.permissionSettingsRequired
                          : strings.permissionRequired,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.45,
                        color: tokens.textColor,
                      ),
                    ),
                    const SizedBox(height: 18),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: tokens.accentColor,
                        foregroundColor: tokens.onAccentColor,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 12,
                        ),
                      ),
                      onPressed: permanent
                          ? libraryNotifier.openSettings
                          : libraryNotifier.requestPermission,
                      icon: Icon(
                        permanent
                            ? Icons.settings_rounded
                            : Icons.folder_open_rounded,
                        size: 18,
                      ),
                      label: Text(
                        permanent ? strings.openSettings : strings.allowAccess,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          if (!_initialScanRequested && appSettings.autoScanOnStartup) {
            _initialScanRequested = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              final latest = ref.read(libraryProvider).value;
              if (latest?.permission == 'granted' &&
                  latest?.scanning != true &&
                  latest?.tracks.isEmpty == true) {
                unawaited(ref.read(libraryProvider.notifier).scan());
              }
            });
          }

          if (_tabController.index != library.tab) {
            _suppressSubTabHistory = true;
            _tabController.index = library.tab;
            _lastSubTabIndex = library.tab;
          }

          _updateTrackCache(library.tracks, filterState);
          final filteredTracks = _filteredTracks;
          late final folders = _foldersFor(library.query);
          FolderGroup? currentFolder;
          if (_selectedFolderPath != null) {
            for (final f in folders) {
              if (f.path == _selectedFolderPath) {
                currentFolder = f;
                break;
              }
            }
          }

          final isMultiSelecting = _selectedTrackIds.isNotEmpty;
          List<rust.Track> activeSelectableTracks = filteredTracks;
          if (_tabController.index == 3 && currentFolder != null) {
            activeSelectableTracks = currentFolder.tracks;
          } else if (_tabController.index == 1 && _selectedAlbumName != null) {
            activeSelectableTracks =
                _albumsFor(filteredTracks, strings)[_selectedAlbumName] ??
                const [];
          } else if (_tabController.index == 2 && _selectedArtistName != null) {
            activeSelectableTracks =
                _artistsFor(filteredTracks, strings)[_selectedArtistName] ??
                const [];
          }

          final screen = MediaQuery.sizeOf(context);
          final inlineTabs =
              !isMultiSelecting && screen.height < 500 && screen.width >= 540;
          final tabStrip = Row(
            children: [
              Expanded(
                child: TabBar(
                  controller: _tabController,
                  labelPadding: const EdgeInsets.symmetric(horizontal: 6),
                  labelStyle: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                  unselectedLabelStyle: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                  ),
                  dividerColor: Colors.transparent,
                  indicator: BoxDecoration(
                    borderRadius: BorderRadius.circular(tokens.controlRadius),
                    color: tokens.accentColor.withValues(alpha: .15),
                  ),
                  indicatorPadding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 5,
                  ),
                  indicatorSize: TabBarIndicatorSize.tab,
                  indicatorColor: tokens.accentColor,
                  labelColor: tokens.accentColor,
                  unselectedLabelColor: tokens.subtextColor,
                  indicatorWeight: 3,
                  tabs: [
                    for (final label in [
                      strings.subTabTracks,
                      strings.subTabAlbums,
                      strings.subTabArtists,
                      strings.tabFiles,
                    ])
                      Tab(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(label, maxLines: 1),
                        ),
                      ),
                  ],
                ),
              ),
              AnimatedBuilder(
                animation: _tabController,
                builder: (context, _) {
                  final index = _tabController.index;
                  if (index >= LibrarySortTab.values.length) {
                    return const SizedBox.shrink();
                  }
                  final tab = LibrarySortTab.values[index];
                  return IconButton(
                    key: const Key('library_sort_button'),
                    visualDensity: VisualDensity.compact,
                    tooltip: strings.sortLabel,
                    icon: const Icon(Icons.sort_rounded),
                    onPressed: () => _showLibrarySort(
                      tab,
                      librarySort.forTab(tab),
                      strings,
                      tokens,
                    ),
                  );
                },
              ),
            ],
          );
          final header = Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Top Header OR Contextual Selection Bar
              if (isMultiSelecting)
                MultiSelectActionBar(
                  selectedCount: _selectedTrackIds.length,
                  totalCount: activeSelectableTracks.length,
                  onClear: () {
                    setState(() => _selectedTrackIds.clear());
                    ref
                        .read(navigationBackProvider.notifier)
                        .setLibraryUiState(multiSelectActive: false);
                  },
                  onToggleSelectAll: () {
                    setState(() {
                      if (_selectedTrackIds.length >=
                          activeSelectableTracks.length) {
                        _selectedTrackIds.clear();
                      } else {
                        _selectedTrackIds.addAll(
                          activeSelectableTracks.map((t) => t.id.toInt()),
                        );
                      }
                    });
                    ref
                        .read(navigationBackProvider.notifier)
                        .setLibraryUiState(
                          multiSelectActive: _selectedTrackIds.isNotEmpty,
                        );
                  },
                  onAddToFavorites: () {
                    final selectedTracks = activeSelectableTracks
                        .where((t) => _selectedTrackIds.contains(t.id.toInt()))
                        .toList();
                    _addTracksToFavorites(selectedTracks, strings);
                    setState(() => _selectedTrackIds.clear());
                    ref
                        .read(navigationBackProvider.notifier)
                        .setLibraryUiState(multiSelectActive: false);
                  },
                  onAddToQueue: () {
                    final selectedTracks = activeSelectableTracks
                        .where((t) => _selectedTrackIds.contains(t.id.toInt()))
                        .toList();
                    unawaited(
                      ref
                          .read(playbackControllerProvider.notifier)
                          .addAllToQueue(selectedTracks),
                    );
                    LirveloToast.show(
                      ToastMessage(
                        content: Text(
                          strings.addedTracksToQueue(selectedTracks.length),
                        ),
                      ),
                    );
                    setState(() => _selectedTrackIds.clear());
                    ref
                        .read(navigationBackProvider.notifier)
                        .setLibraryUiState(multiSelectActive: false);
                  },
                  onAddToPlaylist: () {
                    final selectedTracks = activeSelectableTracks
                        .where((t) => _selectedTrackIds.contains(t.id.toInt()))
                        .toList();
                    setState(() => _selectedTrackIds.clear());
                    ref
                        .read(navigationBackProvider.notifier)
                        .setLibraryUiState(multiSelectActive: false);
                    unawaited(
                      showAddToPlaylistSheet(context, tracks: selectedTracks),
                    );
                  },
                )
              else
                Padding(
                  padding: inlineTabs
                      ? const EdgeInsets.symmetric(horizontal: 8, vertical: 4)
                      : const EdgeInsets.fromLTRB(16, 12, 16, 6),
                  child: Row(
                    children: [
                      Tooltip(
                        message: strings.trackCountLabel(filteredTracks.length),
                        child: LirveloLogoMark(
                          key: const Key('library_header_logo'),
                          size: inlineTabs ? 28 : 36,
                          tight: true,
                          upperColor: tokens.textColor,
                          lowerColor: tokens.accentColor,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: inlineTabs
                            ? tabStrip
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    strings.libraryTitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: tokens.displayStyle(
                                      fontSize:
                                          MediaQuery.sizeOf(context).width < 380
                                          ? 22
                                          : 27,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: -0.5,
                                      color: tokens.textColor,
                                    ),
                                  ),
                                  Text(
                                    library.scanning
                                        ? strings.scanningLiveCounter(
                                            library.processed,
                                            library.total,
                                          )
                                        : strings.trackCountLabel(
                                            filteredTracks.length,
                                          ),
                                    key: const Key('library_header_subtitle'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: library.scanning
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      fontFeatures: kTabularFigures,
                                      color: library.scanning
                                          ? tokens.accentColor
                                          : tokens.subtextColor,
                                    ),
                                  ),
                                ],
                              ),
                      ),
                      if (filteredTracks.isNotEmpty) ...[
                        _headerActionButton(
                          icon: Icons.shuffle_rounded,
                          color: tokens.accentColor,
                          tokens: tokens,
                          tooltip: strings.shuffleAll,
                          onPressed: () {
                            HapticFeedback.lightImpact();
                            ref
                                .read(playbackControllerProvider.notifier)
                                .playShuffled(filteredTracks);
                          },
                        ),
                        const SizedBox(width: 6),
                      ],
                      _headerActionButton(
                        icon: _searchExpanded ? Icons.close : Icons.search,
                        color: _searchExpanded
                            ? tokens.accentColor
                            : tokens.textColor,
                        tokens: tokens,
                        tooltip: _searchExpanded
                            ? strings.close
                            : strings.searchPlaceholder,
                        onPressed: () {
                          setState(() {
                            _searchExpanded = !_searchExpanded;
                            if (!_searchExpanded) {
                              _searchDebounce?.cancel();
                              _searchController.clear();
                              libraryNotifier.search('');
                            }
                          });
                          ref
                              .read(navigationBackProvider.notifier)
                              .setLibraryUiState(searchOpen: _searchExpanded);
                        },
                      ),
                      const SizedBox(width: 6),
                      _headerActionButton(
                        icon: Icons.refresh_rounded,
                        color: library.scanning
                            ? tokens.accentColor
                            : tokens.textColor,
                        tokens: tokens,
                        tooltip: strings.scanButton,
                        onPressed: libraryNotifier.scan,
                      ),
                    ],
                  ),
                ),

              // Expandable Pill Search Bar
              if (_searchExpanded && !isMultiSelecting)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 4,
                  ),
                  child: SizedBox(
                    height: 48,
                    child: TextField(
                      autofocus: true,
                      controller: _searchController,
                      style: TextStyle(color: tokens.textColor, fontSize: 14),
                      decoration: InputDecoration(
                        hintText: strings.searchPlaceholder,
                        hintStyle: TextStyle(
                          color: tokens.subtextColor,
                          fontSize: 14,
                        ),
                        prefixIcon: Icon(
                          Icons.search,
                          color: tokens.subtextColor,
                          size: 20,
                        ),
                        filled: true,
                        fillColor: tokens.surfaceColor,
                        contentPadding: EdgeInsets.zero,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            tokens.radiusPill,
                          ),
                          borderSide: BorderSide(
                            color: tokens.borderColor.withValues(alpha: 0.7),
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            tokens.radiusPill,
                          ),
                          borderSide: BorderSide(
                            color: tokens.borderColor.withValues(alpha: 0.7),
                          ),
                        ),
                      ),
                      onChanged: (val) {
                        _searchDebounce?.cancel();
                        _searchDebounce = Timer(
                          const Duration(milliseconds: 250),
                          () => libraryNotifier.search(val),
                        );
                      },
                    ),
                  ),
                ),

              // Live Scanning Progress Banner Card
              if (library.scanning)
                Container(
                  key: const Key('library_live_scan_banner'),
                  margin: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.surfaceColor,
                    borderRadius: BorderRadius.circular(tokens.radiusMd),
                    border: Border.all(
                      color: tokens.accentColor.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: tokens.accentColor,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              strings.scanningLiveCounter(
                                library.processed,
                                library.total,
                              ),
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                fontFeatures: kTabularFigures,
                                color: tokens.textColor,
                              ),
                            ),
                          ),
                          if (library.total > 0)
                            Text(
                              '${((library.processed / library.total) * 100).clamp(0, 100).round()}%',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                fontFeatures: kTabularFigures,
                                color: tokens.accentColor,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(tokens.radiusPill),
                        child: LinearProgressIndicator(
                          minHeight: 5,
                          value: library.total == 0
                              ? null
                              : (library.processed / library.total).clamp(
                                  0.0,
                                  1.0,
                                ),
                          backgroundColor: tokens.borderColor.withValues(
                            alpha: 0.5,
                          ),
                          valueColor: AlwaysStoppedAnimation<Color>(
                            tokens.accentColor,
                          ),
                        ),
                      ),
                      if (library.unreadable > 0) ...[
                        const SizedBox(height: 5),
                        Align(
                          alignment: Alignment.centerRight,
                          child: Text(
                            strings.scanProgress(
                              library.processed,
                              library.total,
                              library.unreadable,
                            ),
                            style: TextStyle(
                              fontSize: 10.5,
                              fontFeatures: kTabularFigures,
                              color: tokens.subtextColor,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),

              // Visible Scan / Library Error Banner
              if (library.error != null && library.error!.isNotEmpty)
                Container(
                  margin: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.error
                        .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(tokens.radiusMd),
                    border: Border.all(
                      color: Theme.of(context).colorScheme.error
                          .withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        size: 18,
                        color: Theme.of(context).colorScheme.error,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          library.error!,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.textColor,
                          ),
                        ),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        onPressed: libraryNotifier.scan,
                        child: Text(
                          strings.retry,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      IconButton(
                        constraints: const BoxConstraints(),
                        padding: EdgeInsets.zero,
                        icon: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: tokens.subtextColor,
                        ),
                        onPressed: libraryNotifier.clearError,
                      ),
                    ],
                  ),
                ),

              if (!inlineTabs) tabStrip,
            ],
          );
          final tabs = TabBarView(
            controller: _tabController,
            children: [
              _buildTracksList(
                filteredTracks,
                tokens,
                strings,
                ref,
                isScanning: library.scanning,
                processedCount: library.processed,
                totalCount: library.total,
                onRescan: libraryNotifier.scan,
                alphabetic: librarySort.tracks == LibrarySortMode.nameAsc,
              ),
              // Builder: lazily builds detail pages so jumps land on them.
              Builder(
                builder: (_) => _buildAlbumsGrid(
                  filteredTracks,
                  tokens,
                  strings,
                  library.albums,
                  librarySort.albums,
                  recount: filteredTracks.length != library.tracks.length,
                ),
              ),
              Builder(
                builder: (_) => _buildArtistsList(
                  filteredTracks,
                  tokens,
                  strings,
                  library.artists,
                  librarySort.artists,
                  recount: filteredTracks.length != library.tracks.length,
                ),
              ),
              Builder(
                builder: (_) => currentFolder != null
                    ? _buildFolderDetailView(
                        currentFolder,
                        tokens,
                        strings,
                        ref,
                      )
                    : _buildFoldersList(folders, tokens, strings, ref),
              ),
            ],
          );
          return LayoutBuilder(
            builder: (_, box) {
              // Keep the results reachable with the IME open or a scan banner visible.
              return Column(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight:
                          box.maxHeight -
                          (box.maxHeight * .4).clamp(0.0, 100.0),
                    ),
                    child: SingleChildScrollView(primary: false, child: header),
                  ),
                  Expanded(child: tabs),
                ],
              );
            },
          );
        },
      ),
    );
  }

  void _updateTrackCache(List<rust.Track> tracks, LibraryFilterState filter) {
    final input = (tracks, filter);
    if (_trackInput == input) return;
    _trackInput = input;
    _folderTracks = tracks.where(filter.isTrackAllowed).toList();
    _filteredTracks = _folderTracks;
    if (!filter.hideDuplicates) return;
    final winners = deduplicateTracks(_folderTracks);
    if (winners.length == _folderTracks.length) return;
    final kept = {for (final track in winners) track.id};
    _filteredTracks = _folderTracks
        .where((track) => kept.contains(track.id))
        .toList();
  }

  List<FolderGroup> _foldersFor(String query) {
    final input = (_folderTracks, query);
    if (_folderInput != input) {
      _folderInput = input;
      _folders = groupLibraryTracksByFolder(_folderTracks, query);
    }
    return _folders;
  }

  Map<String, List<rust.Track>> _albumsFor(
    List<rust.Track> tracks,
    AppStrings strings,
  ) => _albumGroups.forTracks(
    tracks,
    strings.unknownAlbum,
    (track) => track.album,
  );

  Map<String, List<rust.Track>> _artistsFor(
    List<rust.Track> tracks,
    AppStrings strings,
  ) => _artistGroups.forTracks(
    tracks,
    strings.unknownArtist,
    (track) => track.artist,
  );

  Widget _buildFoldersList(
    List<FolderGroup> folders,
    LirveloThemeTokens tokens,
    AppStrings strings,
    WidgetRef ref,
  ) {
    if (folders.isEmpty) {
      return Center(
        child: Text(
          strings.noFilesFound,
          style: TextStyle(color: tokens.subtextColor),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.only(top: 8, bottom: 16),
      itemExtent: 72,
      addAutomaticKeepAlives: false,
      itemCount: folders.length,
      itemBuilder: (context, index) {
        final folder = folders[index];
        return ListTile(
          onTap: () {
            setState(() => _selectedFolderPath = folder.path);
            ref
                .read(navigationBackProvider.notifier)
                .setLibraryUiState(folderDetailOpen: true);
          },
          onLongPress: () {
            HapticFeedback.selectionClick();
            unawaited(
              showAddToPlaylistSheet(
                context,
                tracks: folder.tracks,
                initialPlaylistName: folder.name,
              ),
            );
          },
          leading: Icon(
            Icons.folder_rounded,
            size: 36,
            color: tokens.accentColor,
          ),
          title: Text(
            folder.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: tokens.textColor,
            ),
          ),
          subtitle: Text(
            '${folder.relativePath} • ${strings.folderTrackCount(folder.tracks.length)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: tokens.subtextColor),
          ),
          trailing: PopupMenuButton<String>(
            icon: Icon(Icons.more_vert, color: tokens.subtextColor),
            onSelected: (val) {
              if (val == 'play_all') {
                ref
                    .read(playbackControllerProvider.notifier)
                    .playTrackList(folder.tracks, 0);
              } else if (val == 'shuffle') {
                HapticFeedback.lightImpact();
                ref
                    .read(playbackControllerProvider.notifier)
                    .playShuffled(folder.tracks);
              } else if (val == 'add_to_playlist') {
                unawaited(
                  showAddToPlaylistSheet(
                    context,
                    tracks: folder.tracks,
                    initialPlaylistName: folder.name,
                  ),
                );
              } else if (val == 'add_favorites') {
                _addTracksToFavorites(folder.tracks, strings);
              } else if (val == 'hide_folder') {
                _hideFolder(folder, strings);
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'play_all',
                child: Row(
                  children: [
                    const Icon(Icons.play_arrow_rounded, size: 20),
                    const SizedBox(width: 8),
                    Text(strings.playAll),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'shuffle',
                child: Row(
                  children: [
                    const Icon(Icons.shuffle_rounded, size: 20),
                    const SizedBox(width: 8),
                    Text(strings.shuffleAll),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'add_to_playlist',
                child: Row(
                  children: [
                    const Icon(Icons.playlist_add_rounded, size: 20),
                    const SizedBox(width: 8),
                    Text(strings.addToPlaylist),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'add_favorites',
                child: Row(
                  children: [
                    Icon(
                      Icons.favorite_rounded,
                      size: 20,
                      color: tokens.secondaryAccentColor,
                    ),
                    const SizedBox(width: 8),
                    Text(strings.addToFavorites),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'hide_folder',
                child: Row(
                  children: [
                    const Icon(
                      Icons.folder_off_rounded,
                      size: 20,
                      color: Colors.redAccent,
                    ),
                    const SizedBox(width: 8),
                    Text(strings.hideFolder),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFolderDetailView(
    FolderGroup folder,
    LirveloThemeTokens tokens,
    AppStrings strings,
    WidgetRef ref,
  ) {
    return Column(
      children: [
        // Folder Detail Header Action Bar
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back),
                    onPressed: () {
                      setState(() {
                        _selectedFolderPath = null;
                        _selectedTrackIds.clear();
                      });
                      ref
                          .read(navigationBackProvider.notifier)
                          .setLibraryUiState(
                            folderDetailOpen: false,
                            multiSelectActive: false,
                          );
                    },
                    tooltip: strings.backToFolders,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          folder.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: tokens.textColor,
                          ),
                        ),
                        Text(
                          strings.folderTrackCount(folder.tracks.length),
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.subtextColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.favorite_rounded,
                      color: tokens.secondaryAccentColor,
                    ),
                    onPressed: () =>
                        _addTracksToFavorites(folder.tracks, strings),
                    tooltip: strings.addToFavorites,
                  ),
                ],
              ),
              const SizedBox(height: 8),

              // Action Buttons Row (Play All, Shuffle, Add to Playlist)
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: tokens.accentColor,
                        foregroundColor: tokens.onAccentColor,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 9,
                        ),
                      ),
                      onPressed: () {
                        HapticFeedback.lightImpact();
                        ref
                            .read(playbackControllerProvider.notifier)
                            .playTrackList(folder.tracks, 0);
                      },
                      icon: const Icon(Icons.play_arrow_rounded, size: 17),
                      label: Text(
                        strings.playAll,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 9,
                        ),
                        side: BorderSide(
                          color: tokens.borderColor.withValues(alpha: 0.75),
                          width: 0.75,
                        ),
                      ),
                      onPressed: () {
                        HapticFeedback.lightImpact();
                        ref
                            .read(playbackControllerProvider.notifier)
                            .playShuffled(folder.tracks);
                      },
                      icon: Icon(
                        Icons.shuffle_rounded,
                        size: 16,
                        color: tokens.accentColor,
                      ),
                      label: Text(
                        strings.shuffleAll,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: tokens.textColor,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 9,
                        ),
                        side: BorderSide(
                          color: tokens.borderColor.withValues(alpha: 0.75),
                          width: 0.75,
                        ),
                      ),
                      onPressed: () => unawaited(
                        showAddToPlaylistSheet(
                          context,
                          tracks: folder.tracks,
                          initialPlaylistName: folder.name,
                        ),
                      ),
                      icon: Icon(
                        Icons.playlist_add_rounded,
                        size: 17,
                        color: tokens.accentColor,
                      ),
                      label: Text(
                        strings.addToPlaylist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: tokens.textColor,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),

        // Folder Track List
        Expanded(
          child: _buildTracksList(
            folder.tracks,
            tokens,
            strings,
            ref,
            attachPrimaryScroller: false,
          ),
        ),
      ],
    );
  }

  Widget _headerActionButton({
    required IconData icon,
    required Color color,
    required LirveloThemeTokens tokens,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    final primary = icon == Icons.shuffle_rounded;
    return IconButton(
      style: IconButton.styleFrom(
        minimumSize: const Size.square(48),
        backgroundColor: primary ? tokens.accentColor : null,
        foregroundColor: primary ? tokens.onAccentColor : color,
      ),
      iconSize: 23,
      icon: Icon(icon),
      tooltip: tooltip,
      onPressed: onPressed,
    );
  }

  Widget _albumShelf(
    List<MapEntry<String, List<rust.Track>>> albums,
    LirveloThemeTokens tokens,
    double side,
  ) {
    return ListView.separated(
      key: const PageStorageKey('library_album_shelf'),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
      itemCount: albums.length,
      separatorBuilder: (_, _) => const SizedBox(width: 12),
      itemBuilder: (_, index) {
        final entry = albums[index];
        final cover = entry.value.firstWhere(
          (track) => track.coverPath?.isNotEmpty == true,
          orElse: () => entry.value.first,
        );
        return Tooltip(
          excludeFromSemantics: true,
          message: entry.key,
          child: InkWell(
            key: ValueKey('shelf_${entry.key}'),
            borderRadius: BorderRadius.circular(tokens.radiusMd),
            onTap: _selectedTrackIds.isNotEmpty
                ? null
                : () {
                    setState(() => _selectedAlbumName = entry.key);
                    ref
                        .read(navigationBackProvider.notifier)
                        .setLibraryUiState(albumDetailOpen: true);
                    _tabController.animateTo(1);
                    unawaited(ref.read(libraryProvider.notifier).setTab(1));
                  },
            child: SizedBox(
              width: side,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ArtworkThumbnail(
                    sleeveName: entry.key,
                    coverPath: cover.coverPath,
                    cacheRevision: cover.fileModified.toInt(),
                    size: side,
                    radius: tokens.radiusMd,
                    tokens: tokens,
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: Text(
                      entry.key,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.3,
                        fontWeight: FontWeight.w600,
                        color: tokens.textColor,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildTracksList(
    List<rust.Track> tracks,
    LirveloThemeTokens tokens,
    AppStrings strings,
    WidgetRef ref, {
    bool isScanning = false,
    int processedCount = 0,
    int totalCount = 0,
    VoidCallback? onRescan,
    bool attachPrimaryScroller = true,
    bool alphabetic = true,
  }) {
    if (tracks.isEmpty) {
      final searching =
          attachPrimaryScroller &&
          _searchExpanded &&
          _searchController.text.trim().isNotEmpty;
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: tokens.surfaceColor,
                  borderRadius: BorderRadius.circular(tokens.radiusLg),
                  border: Border.all(
                    color: isScanning
                        ? tokens.accentColor.withValues(alpha: 0.45)
                        : tokens.borderColor,
                  ),
                ),
                alignment: Alignment.center,
                child: LirveloLogoMark(
                  size: 42,
                  upperColor: tokens.textColor.withValues(alpha: 0.8),
                  lowerColor: tokens.accentColor,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                isScanning
                    ? strings.scanningLiveCounter(processedCount, totalCount)
                    : searching
                    ? strings.desktopEmptySearch
                    : strings.noMusicFound,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: isScanning ? FontWeight.w700 : FontWeight.w500,
                  fontFeatures: kTabularFigures,
                  color: isScanning ? tokens.textColor : tokens.subtextColor,
                ),
              ),
              if (!isScanning && !searching && onRescan != null) ...[
                const SizedBox(height: 16),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: tokens.accentColor,
                    foregroundColor: tokens.onAccentColor,
                  ),
                  onPressed: onRescan,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(strings.scanMusicAction),
                ),
              ],
            ],
          ),
        ),
      );
    }

    final appSettings = ref.watch(appSettingsProvider);
    final scaler = MediaQuery.textScalerOf(context);
    final itemHeight =
        appSettings.trackRowHeight +
        (scaler.scale(14.5) - 14.5).clamp(0.0, double.infinity) +
        (scaler.scale(12.5) - 12.5).clamp(0.0, double.infinity);
    final artworkSize = appSettings.trackArtworkSize;
    final coverRadius = tokens.radiusSm;
    final isMultiSelecting = _selectedTrackIds.isNotEmpty;
    final size = MediaQuery.sizeOf(context);
    final albums =
        attachPrimaryScroller &&
            !_searchExpanded &&
            !isScanning &&
            size.height >= 640 &&
            size.width >= 340
        ? _albumsFor(tracks, strings).entries
              .where((e) => e.key != strings.unknownAlbum)
              .take(24)
              .toList()
        : const <MapEntry<String, List<rust.Track>>>[];
    final shelf = albums.length >= 2;
    final sleeveSide = (size.width * .27).clamp(92.0, 136.0);
    final showScroller =
        attachPrimaryScroller &&
        alphabetic &&
        !isMultiSelecting &&
        size.height >= 500 &&
        !_searchExpanded &&
        tokens.showAlphabetScroller;
    if (attachPrimaryScroller) {
      _indexAlphabet(tracks);
      _primaryItemHeight = itemHeight;
      _shelfHeight = shelf
          ? sleeveSide + 28 + (scaler.scale(12) * 1.3).ceil()
          : 0;
      if (_activeScrollLetter.value == null && tracks.isNotEmpty) {
        final first = _normalizeLeadingChar(tracks.first.title);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _activeScrollLetter.value == null) {
            _activeScrollLetter.value = first;
          }
        });
      }
    }
    final currentPlayingId = ref.watch(
      playbackControllerProvider.select(
        (s) => s.value?.currentTrack?.id.toInt(),
      ),
    );

    String formatDuration(int? ms) {
      if (ms == null || ms <= 0) return '';
      final seconds = (ms / 1000).round();
      final mins = seconds ~/ 60;
      final secs = seconds % 60;
      return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
    }

    return Stack(
      children: [
        Row(
          children: [
            Expanded(
              child: CustomScrollView(
                key: attachPrimaryScroller
                    ? const Key('library_tracks_listview')
                    : null,
                controller: attachPrimaryScroller
                    ? _tracksScrollController
                    : null,
                slivers: [
                  if (shelf)
                    SliverToBoxAdapter(
                      child: SizedBox(
                        height: _shelfHeight,
                        child: _albumShelf(albums, tokens, sleeveSide),
                      ),
                    ),
                  SliverFixedExtentList.builder(
                    itemExtent: itemHeight,
                    addAutomaticKeepAlives: false,
                    itemCount: tracks.length,
                    itemBuilder: (itemContext, index) {
                      final track = tracks[index];
                      final trackId = track.id.toInt();
                      final isSelected = _selectedTrackIds.contains(trackId);
                      final isCurrentPlaying = trackId == currentPlayingId;
                      final coverPath = track.coverPath;
                      final format = track.format;

                      final rowRadius = BorderRadius.circular(tokens.radiusMd);
                      return RepaintBoundary(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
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
                                      _selectedTrackIds.remove(trackId);
                                    } else {
                                      _selectedTrackIds.add(trackId);
                                    }
                                  });
                                  ref
                                      .read(navigationBackProvider.notifier)
                                      .setLibraryUiState(
                                        multiSelectActive:
                                            _selectedTrackIds.isNotEmpty,
                                      );
                                } else {
                                  ref
                                      .read(playbackControllerProvider.notifier)
                                      .playTrackList(tracks, index);
                                }
                              },
                              onLongPress: () {
                                HapticFeedback.selectionClick();
                                setState(() {
                                  _selectedTrackIds.add(trackId);
                                });
                                ref
                                    .read(navigationBackProvider.notifier)
                                    .setLibraryUiState(multiSelectActive: true);
                              },
                              child: Ink(
                                height: itemHeight,
                                padding: EdgeInsets.fromLTRB(
                                  8,
                                  4,
                                  showScroller ? 0 : 4,
                                  4,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: rowRadius,
                                  color: isSelected
                                      ? tokens.accentColor.withValues(
                                          alpha: 0.18,
                                        )
                                      : (isCurrentPlaying
                                            ? tokens.accentColor.withValues(
                                                alpha: 0.10,
                                              )
                                            : Colors.transparent),
                                ),
                                child: Row(
                                  children: [
                                    if (isMultiSelecting)
                                      TrackSelectionBadge(
                                        isSelected: isSelected,
                                        tokens: tokens,
                                      ),
                                    ArtworkThumbnail(
                                      coverPath: coverPath,
                                      cacheRevision: track.fileModified.toInt(),
                                      sleeveName: ArtworkThumbnail.sleeveFor(
                                        track.album,
                                        track.title,
                                      ),
                                      size: artworkSize,
                                      tokens: tokens,
                                      radius: coverRadius,
                                      cacheWidth: 160,
                                      borderColor: isCurrentPlaying
                                          ? tokens.accentColor
                                          : tokens.borderColor.withValues(
                                              alpha: 0.5,
                                            ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Text(
                                            track.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 14.5,
                                              letterSpacing: -0.2,
                                              fontWeight: isCurrentPlaying
                                                  ? FontWeight.bold
                                                  : FontWeight.w600,
                                              color:
                                                  (isSelected ||
                                                      isCurrentPlaying)
                                                  ? tokens.accentColor
                                                  : tokens.textColor,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            [track.artist, track.album]
                                                .whereType<String>()
                                                .where((s) => s.isNotEmpty)
                                                .join(' • '),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              color: tokens.subtextColor,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (tokens.showFormatBadges)
                                      SizedBox(
                                        width: (scaler.scale(10) * 4.6 + 10)
                                            .clamp(54.0, 72.0),
                                        child: Padding(
                                          padding: const EdgeInsets.only(
                                            left: 4,
                                          ),
                                          child: Align(
                                            alignment: Alignment.centerLeft,
                                            child:
                                                format == null || format.isEmpty
                                                ? null
                                                : Container(
                                                    padding:
                                                        const EdgeInsets.symmetric(
                                                          horizontal: 5,
                                                          vertical: 1,
                                                        ),
                                                    decoration: BoxDecoration(
                                                      color: tokens.accentColor
                                                          .withValues(
                                                            alpha: 0.08,
                                                          ),
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            tokens.radiusSm,
                                                          ),
                                                      border: Border.all(
                                                        color: tokens
                                                            .accentColor
                                                            .withValues(
                                                              alpha: 0.24,
                                                            ),
                                                        width: 0.75,
                                                      ),
                                                    ),
                                                    child: Text(
                                                      format,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        fontSize: 10,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color:
                                                            tokens.accentColor,
                                                      ),
                                                    ),
                                                  ),
                                          ),
                                        ),
                                      ),
                                    if (tokens.showTrackDuration)
                                      SizedBox(
                                        width: (scaler.scale(12) * 3.8 + 6)
                                            .clamp(52.0, 76.0),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 2,
                                          ),
                                          child: Text(
                                            formatDuration(track.durationMs),
                                            textAlign: TextAlign.end,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontFeatures: kTabularFigures,
                                              color: tokens.subtextColor,
                                            ),
                                          ),
                                        ),
                                      ),
                                    if (!isMultiSelecting)
                                      SizedBox(
                                        width: 32,
                                        height: 36,
                                        child: PopupMenuButton<String>(
                                          padding: EdgeInsets.zero,
                                          icon: Icon(
                                            Icons.more_vert,
                                            color: tokens.subtextColor,
                                            size: 19,
                                          ),
                                          onSelected: (val) {
                                            if (!mounted) return;
                                            if (val == 'play_next') {
                                              ref
                                                  .read(
                                                    playbackControllerProvider
                                                        .notifier,
                                                  )
                                                  .playNext(track);
                                              LirveloToast.show(
                                                ToastMessage(
                                                  content: Text(
                                                    strings.playNextAdded,
                                                  ),
                                                ),
                                              );
                                            } else if (val == 'add_queue') {
                                              ref
                                                  .read(
                                                    playbackControllerProvider
                                                        .notifier,
                                                  )
                                                  .addToQueue(track);
                                              LirveloToast.show(
                                                ToastMessage(
                                                  content: Text(
                                                    strings.addedToQueue,
                                                  ),
                                                ),
                                              );
                                            } else if (val ==
                                                'add_to_playlist') {
                                              unawaited(
                                                showAddToPlaylistSheet(
                                                  context,
                                                  tracks: [track],
                                                ),
                                              );
                                            } else if (val == 'add_favorites') {
                                              _addTracksToFavorites([
                                                track,
                                              ], strings);
                                            } else if (val == 'edit_metadata') {
                                              showMotionDialog<void>(
                                                context: context,
                                                builder: (_) =>
                                                    MetadataEditorDialog(
                                                      track: track,
                                                    ),
                                              );
                                            }
                                          },
                                          itemBuilder: (_) => [
                                            PopupMenuItem(
                                              value: 'play_next',
                                              child: Row(
                                                children: [
                                                  const Icon(
                                                    Icons.playlist_play_rounded,
                                                    size: 18,
                                                  ),
                                                  const SizedBox(width: 8),
                                                  Text(strings.playNext),
                                                ],
                                              ),
                                            ),
                                            PopupMenuItem(
                                              value: 'add_queue',
                                              child: Row(
                                                children: [
                                                  const Icon(
                                                    Icons.queue_rounded,
                                                    size: 18,
                                                  ),
                                                  const SizedBox(width: 8),
                                                  Text(strings.addToQueue),
                                                ],
                                              ),
                                            ),
                                            PopupMenuItem(
                                              value: 'add_to_playlist',
                                              child: Row(
                                                children: [
                                                  const Icon(
                                                    Icons.playlist_add_rounded,
                                                    size: 18,
                                                  ),
                                                  const SizedBox(width: 8),
                                                  Text(strings.addToPlaylist),
                                                ],
                                              ),
                                            ),
                                            PopupMenuItem(
                                              value: 'add_favorites',
                                              child: Row(
                                                children: [
                                                  Icon(
                                                    Icons.favorite_rounded,
                                                    size: 18,
                                                    color: tokens
                                                        .secondaryAccentColor,
                                                  ),
                                                  const SizedBox(width: 8),
                                                  Text(strings.addToFavorites),
                                                ],
                                              ),
                                            ),
                                            PopupMenuItem(
                                              value: 'edit_metadata',
                                              child: Row(
                                                children: [
                                                  const Icon(
                                                    Icons.edit_note,
                                                    size: 18,
                                                  ),
                                                  const SizedBox(width: 8),
                                                  Text(
                                                    strings.editMetadataTitle,
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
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
                  const SliverToBoxAdapter(child: SizedBox(height: 16)),
                ],
              ),
            ),

            // Dedicated non-overlapping Right Gutter for A-Z Alphabet Scroller
            if (showScroller) _buildAlphabetStrip(tokens, itemHeight),
          ],
        ),

        // Finger-Tracking Animated Letter Bubble Indicator while Scrubbing
        _buildScrubBubble(tokens),
      ],
    );
  }

  Widget _buildAlphabetStrip(LirveloThemeTokens tokens, double itemHeight) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 6, 6, 8),
      child: SizedBox(
        key: const Key('alphabet_scroller_strip'),
        width: 30,
        child: LayoutBuilder(
          builder: (_, constraints) {
            void clearDrag() {
              _draggedLetter.value = null;
              _dragLocalY.value = null;
            }

            void processTouch(Offset localPos) {
              if (constraints.maxHeight <= 0) return;
              final itemH = constraints.maxHeight / _alphabet.length;
              final idx = (localPos.dy / itemH).floor().clamp(
                0,
                _alphabet.length - 1,
              );
              final letter = _alphabet[idx];
              _dragLocalY.value = localPos.dy.clamp(0.0, constraints.maxHeight);
              if (_draggedLetter.value != letter) {
                _draggedLetter.value = letter;
                _activeScrollLetter.value = letter;
                _jumpToAlphabetLetter(letter, itemHeight);
              }
            }

            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragStart: (d) => processTouch(d.localPosition),
              onVerticalDragUpdate: (d) => processTouch(d.localPosition),
              onVerticalDragEnd: (_) => clearDrag(),
              onVerticalDragCancel: clearDrag,
              onTapDown: (d) => processTouch(d.localPosition),
              onTapUp: (_) => clearDrag(),
              onTapCancel: clearDrag,
              child: RepaintBoundary(
                child: AnimatedBuilder(
                  animation: Listenable.merge([
                    _draggedLetter,
                    _activeScrollLetter,
                  ]),
                  builder: (_, _) {
                    final dragged = _draggedLetter.value;
                    final activeLetter = dragged ?? _activeScrollLetter.value;
                    final draggedIdx = dragged == null
                        ? -1
                        : _alphabet.indexOf(dragged);
                    return Column(
                      children: List.generate(_alphabet.length, (i) {
                        final letter = _alphabet[i];
                        final isHighlighted = activeLetter == letter;
                        var shiftX = 0.0;
                        var scale = 1.0;
                        if (!tokens.reduceMotion && draggedIdx >= 0) {
                          final dist = (i - draggedIdx).abs();
                          if (dist == 0) {
                            shiftX = -12.0;
                            scale = 1.35;
                          } else if (dist == 1) {
                            shiftX = -7.0;
                            scale = 1.18;
                          } else if (dist == 2) {
                            shiftX = -3.0;
                            scale = 1.06;
                          }
                        }
                        return Expanded(
                          child: Center(
                            child: Transform.translate(
                              offset: Offset(shiftX, 0),
                              child: Transform.scale(
                                scale: scale,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    letter,
                                    style: TextStyle(
                                      fontSize: isHighlighted ? 11.0 : 9.0,
                                      height: 1.0,
                                      fontWeight: isHighlighted
                                          ? FontWeight.w700
                                          : FontWeight.w600,
                                      color: isHighlighted
                                          ? tokens.accentColor
                                          : tokens.subtextColor,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      }),
                    );
                  },
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// Finger-tracking letter bubble; rebuilds only itself while scrubbing.
  Widget _buildScrubBubble(LirveloThemeTokens tokens) {
    return Positioned.fill(
      child: IgnorePointer(
        child: RepaintBoundary(
          child: LayoutBuilder(
            builder: (_, stackConstraints) {
              return AnimatedBuilder(
                animation: Listenable.merge([_draggedLetter, _dragLocalY]),
                builder: (_, _) {
                  final letter = _draggedLetter.value;
                  if (letter == null) return const SizedBox.shrink();
                  const bubbleSize = 56.0;
                  final maxTop = (stackConstraints.maxHeight - bubbleSize - 8.0)
                      .clamp(8.0, double.infinity);
                  final targetTop =
                      ((_dragLocalY.value ?? (stackConstraints.maxHeight / 2)) -
                              bubbleSize / 2 +
                              6.0)
                          .clamp(8.0, maxTop);
                  return Stack(
                    children: [
                      Positioned(
                        right: 46,
                        top: 0,
                        child: Transform.translate(
                          offset: Offset(0, targetTop),
                          child: Container(
                            key: const Key('alphabet_scroller_bubble'),
                            width: bubbleSize,
                            height: bubbleSize,
                            decoration: BoxDecoration(
                              color: tokens.accentColor,
                              borderRadius: const BorderRadius.only(
                                topLeft: Radius.circular(28),
                                topRight: Radius.circular(28),
                                bottomLeft: Radius.circular(28),
                                bottomRight: Radius.circular(6),
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.35),
                                  blurRadius: 12,
                                  offset: const Offset(0, 4),
                                ),
                              ],
                            ),
                            alignment: Alignment.center,
                            child: MotionSwitcher(
                              duration: LirveloMotionSpec.of(context).fastFade,
                              child: Text(
                                letter,
                                key: ValueKey(letter),
                                style: tokens.displayStyle(
                                  fontSize: 24,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.onAccentColor,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildAlbumsGrid(
    List<rust.Track> tracks,
    LirveloThemeTokens tokens,
    AppStrings strings,
    List<String> dbOrder,
    LibrarySortMode mode, {
    required bool recount,
  }) {
    final byAlbum = _albumsFor(tracks, strings);
    if (byAlbum.isEmpty) {
      return Center(
        child: Text(
          strings.noAlbumsFound,
          style: TextStyle(color: tokens.subtextColor),
        ),
      );
    }

    if (_selectedAlbumName != null) {
      final selectedTracks = byAlbum[_selectedAlbumName];
      if (selectedTracks != null && selectedTracks.isNotEmpty) {
        String? coverPath;
        for (final t in selectedTracks) {
          if (ArtworkThumbnail.isValidCoverFile(t.coverPath)) {
            coverPath = t.coverPath;
            break;
          }
        }
        final artistName = selectedTracks
            .map((t) => t.albumArtist ?? t.artist)
            .firstWhere(
              (a) => a != null && a.trim().isNotEmpty,
              orElse: () => strings.unknownArtist,
            )!;
        final totalMs = selectedTracks.fold<int>(
          0,
          (sum, t) => sum + (t.durationMs ?? 0),
        );
        final durationPart = strings.formatTotalDuration(totalMs);
        final subtitle = [
          artistName,
          strings.trackCountLabel(selectedTracks.length),
          if (durationPart.isNotEmpty) durationPart,
        ].join(' • ');

        return _buildCollectionDetailView(
          key: const Key('library_album_detail_view'),
          title: _selectedAlbumName!,
          subtitle: subtitle,
          leadingArtwork: ArtworkThumbnail(
            coverPath: coverPath,
            sleeveName: _selectedAlbumName,
            size: 56,
            tokens: tokens,
            radius: tokens.radiusSm,
            cacheWidth: 220,
          ),
          backTooltip: strings.backToAlbums,
          onBack: () {
            setState(() {
              _selectedAlbumName = null;
              _selectedTrackIds.clear();
            });
            ref
                .read(navigationBackProvider.notifier)
                .setLibraryUiState(
                  albumDetailOpen: false,
                  multiSelectActive: false,
                );
          },
          tracks: selectedTracks,
          tokens: tokens,
          strings: strings,
        );
      }
    }

    final albumEntries = _albumGroups.ordered(
      dbOrder,
      mode,
      recount,
      () => _orderedGroups(byAlbum, dbOrder, mode, recount: recount),
    );

    return LayoutBuilder(
      builder: (_, constraints) {
        final cols = constraints.maxWidth >= 720
            ? 4
            : (constraints.maxWidth >= 520 ? 3 : 2);
        return GridView.builder(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            mainAxisSpacing: 14,
            crossAxisSpacing: 14,
            childAspectRatio: 0.78,
          ),
          itemCount: albumEntries.length,
          itemBuilder: (_, index) {
            final entry = albumEntries[index];
            final albumTracks = entry.value;
            String? coverPath;
            for (final t in albumTracks) {
              if (ArtworkThumbnail.isValidCoverFile(t.coverPath)) {
                coverPath = t.coverPath;
                break;
              }
            }
            final artistName = albumTracks
                .map((t) => t.albumArtist ?? t.artist)
                .firstWhere(
                  (a) => a != null && a.trim().isNotEmpty,
                  orElse: () => strings.unknownArtist,
                )!;
            final trackLabel = strings.trackCountLabel(albumTracks.length);

            return RepaintBoundary(
              child: InkWell(
                borderRadius: BorderRadius.circular(tokens.radiusMd),
                onTap: () {
                  setState(() => _selectedAlbumName = entry.key);
                  ref
                      .read(navigationBackProvider.notifier)
                      .setLibraryUiState(albumDetailOpen: true);
                },
                onLongPress: () {
                  HapticFeedback.selectionClick();
                  unawaited(
                    showAddToPlaylistSheet(context, tracks: albumTracks),
                  );
                },
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: tokens.surfaceColor,
                    borderRadius: BorderRadius.circular(tokens.radiusMd),
                    border: Border.all(
                      color: tokens.borderColor.withValues(alpha: 0.65),
                      width: 0.75,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: LayoutBuilder(
                          builder: (_, box) {
                            final side = box.maxWidth < box.maxHeight
                                ? box.maxWidth
                                : box.maxHeight;
                            return Center(
                              child: ArtworkThumbnail(
                                coverPath: coverPath,
                                sleeveName: entry.key,
                                size: side,
                                tokens: tokens,
                                radius: tokens.radiusMd,
                                cacheWidth: 320,
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        entry.key,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: tokens.textColor,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$artistName • $trackLabel',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: tokens.subtextColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildArtistsList(
    List<rust.Track> tracks,
    LirveloThemeTokens tokens,
    AppStrings strings,
    List<String> dbOrder,
    LibrarySortMode mode, {
    required bool recount,
  }) {
    final byArtist = _artistsFor(tracks, strings);
    if (byArtist.isEmpty) {
      return Center(
        child: Text(
          strings.noArtistsFound,
          style: TextStyle(color: tokens.subtextColor),
        ),
      );
    }

    if (_selectedArtistName != null) {
      final selectedTracks = byArtist[_selectedArtistName];
      if (selectedTracks != null && selectedTracks.isNotEmpty) {
        final covers = extractUniqueCovers(
          selectedTracks
              .map((t) => t.coverPath)
              .where(ArtworkThumbnail.isValidCoverFile),
          maxCount: 4,
        );
        final albumsCount = selectedTracks
            .map((t) => (t.album ?? '').trim())
            .where((a) => a.isNotEmpty)
            .toSet()
            .length;
        final totalMs = selectedTracks.fold<int>(
          0,
          (sum, t) => sum + (t.durationMs ?? 0),
        );
        final durationPart = strings.formatTotalDuration(totalMs);
        final subtitle = [
          if (albumsCount > 0) strings.albumCountLabel(albumsCount),
          strings.trackCountLabel(selectedTracks.length),
          if (durationPart.isNotEmpty) durationPart,
        ].join(' • ');
        final initial = _selectedArtistName!.trim().isNotEmpty
            ? _selectedArtistName!.trim()[0].toUpperCase()
            : '?';

        return _buildCollectionDetailView(
          key: const Key('library_artist_detail_view'),
          title: _selectedArtistName!,
          subtitle: subtitle,
          leadingArtwork: covers.isNotEmpty
              ? PlaylistArtworkCollage(
                  coverPaths: covers,
                  size: 56,
                  tokens: tokens,
                  radius: tokens.radiusSm,
                )
              : Container(
                  width: 56,
                  height: 56,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: tokens.accentColor.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(tokens.radiusSm),
                    border: Border.all(
                      color: tokens.accentColor.withValues(alpha: 0.35),
                      width: 0.75,
                    ),
                  ),
                  child: Text(
                    initial,
                    style: tokens.displayStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: tokens.accentColor,
                    ),
                  ),
                ),
          backTooltip: strings.backToArtists,
          onBack: () {
            setState(() {
              _selectedArtistName = null;
              _selectedTrackIds.clear();
            });
            ref
                .read(navigationBackProvider.notifier)
                .setLibraryUiState(
                  artistDetailOpen: false,
                  multiSelectActive: false,
                );
          },
          tracks: selectedTracks,
          tokens: tokens,
          strings: strings,
        );
      }
    }

    final artistEntries = _artistGroups.ordered(
      dbOrder,
      mode,
      recount,
      () => _orderedGroups(byArtist, dbOrder, mode, recount: recount),
    );

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
      itemExtent: 76,
      addAutomaticKeepAlives: false,
      itemCount: artistEntries.length,
      itemBuilder: (_, index) {
        final entry = artistEntries[index];
        final artistTracks = entry.value;
        final covers = extractUniqueCovers(
          artistTracks
              .map((t) => t.coverPath)
              .where(ArtworkThumbnail.isValidCoverFile),
          maxCount: 4,
        );
        final albumsCount = artistTracks
            .map((t) => (t.album ?? '').trim())
            .where((a) => a.isNotEmpty)
            .toSet()
            .length;
        final subtitle = albumsCount > 0
            ? '${strings.albumCountLabel(albumsCount)} • ${strings.trackCountLabel(artistTracks.length)}'
            : strings.trackCountLabel(artistTracks.length);
        final initial = entry.key.trim().isNotEmpty
            ? entry.key.trim()[0].toUpperCase()
            : '?';

        return RepaintBoundary(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: InkWell(
              borderRadius: BorderRadius.circular(tokens.radiusMd),
              onTap: () {
                setState(() => _selectedArtistName = entry.key);
                ref
                    .read(navigationBackProvider.notifier)
                    .setLibraryUiState(artistDetailOpen: true);
              },
              onLongPress: () {
                HapticFeedback.selectionClick();
                unawaited(
                  showAddToPlaylistSheet(context, tracks: artistTracks),
                );
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: tokens.surfaceColor,
                  borderRadius: BorderRadius.circular(tokens.radiusMd),
                  border: Border.all(
                    color: tokens.borderColor.withValues(alpha: 0.6),
                    width: 0.75,
                  ),
                ),
                child: Row(
                  children: [
                    if (covers.isNotEmpty)
                      PlaylistArtworkCollage(
                        coverPaths: covers,
                        size: 50,
                        tokens: tokens,
                        radius: tokens.radiusSm,
                      )
                    else
                      Container(
                        width: 50,
                        height: 50,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: tokens.accentColor.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(tokens.radiusSm),
                          border: Border.all(
                            color: tokens.accentColor.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Text(
                          initial,
                          style: tokens.displayStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: tokens.accentColor,
                          ),
                        ),
                      ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            entry.key,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                              color: tokens.textColor,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: tokens.subtextColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      color: tokens.subtextColor,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildCollectionDetailView({
    required Key key,
    required String title,
    required String subtitle,
    required Widget leadingArtwork,
    required String backTooltip,
    required VoidCallback onBack,
    required List<rust.Track> tracks,
    required LirveloThemeTokens tokens,
    required AppStrings strings,
  }) {
    return Column(
      key: key,
      children: [
        Container(
          margin: const EdgeInsets.fromLTRB(16, 8, 16, 6),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: tokens.surfaceColor,
            borderRadius: BorderRadius.circular(tokens.radiusMd),
            border: Border.all(
              color: tokens.borderColor.withValues(alpha: 0.7),
              width: 0.75,
            ),
          ),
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
                    tooltip: backTooltip,
                    onPressed: onBack,
                  ),
                  const SizedBox(width: 4),
                  leadingArtwork,
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tokens.displayStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                            color: tokens.textColor,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontFeatures: kTabularFigures,
                            color: tokens.subtextColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      Icons.favorite_rounded,
                      color: tokens.secondaryAccentColor,
                      size: 20,
                    ),
                    tooltip: strings.addToFavorites,
                    onPressed: () => _addTracksToFavorites(tracks, strings),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: tokens.accentColor,
                        foregroundColor: tokens.onAccentColor,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 9,
                        ),
                      ),
                      onPressed: () {
                        HapticFeedback.lightImpact();
                        ref
                            .read(playbackControllerProvider.notifier)
                            .playTrackList(tracks, 0);
                      },
                      icon: const Icon(Icons.play_arrow_rounded, size: 17),
                      label: Text(
                        strings.playAll,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 9,
                        ),
                        side: BorderSide(
                          color: tokens.borderColor.withValues(alpha: 0.75),
                          width: 0.75,
                        ),
                      ),
                      onPressed: () {
                        HapticFeedback.lightImpact();
                        ref
                            .read(playbackControllerProvider.notifier)
                            .playShuffled(tracks);
                      },
                      icon: Icon(
                        Icons.shuffle_rounded,
                        size: 16,
                        color: tokens.accentColor,
                      ),
                      label: Text(
                        strings.shuffleAll,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: tokens.textColor,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 9,
                        ),
                        side: BorderSide(
                          color: tokens.borderColor.withValues(alpha: 0.75),
                          width: 0.75,
                        ),
                      ),
                      onPressed: () => unawaited(
                        showAddToPlaylistSheet(context, tracks: tracks),
                      ),
                      icon: Icon(
                        Icons.playlist_add_rounded,
                        size: 17,
                        color: tokens.accentColor,
                      ),
                      label: Text(
                        strings.addToPlaylist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: tokens.textColor,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: _buildTracksList(
            tracks,
            tokens,
            strings,
            ref,
            attachPrimaryScroller: false,
          ),
        ),
      ],
    );
  }
}

class _LibraryGroups {
  (List<rust.Track>, String)? _input;
  Map<String, List<rust.Track>> _groups = {};
  (List<String>, LibrarySortMode, bool)? _orderInput;
  List<MapEntry<String, List<rust.Track>>> _ordered = const [];

  Map<String, List<rust.Track>> forTracks(
    List<rust.Track> tracks,
    String fallback,
    String? Function(rust.Track) field,
  ) {
    final input = (tracks, fallback);
    if (_input != input) {
      _input = input;
      _orderInput = null;
      _groups = {};
      for (final track in tracks) {
        final name = field(track)?.trim() ?? '';
        _groups
            .putIfAbsent(name.isEmpty ? fallback : name, () => [])
            .add(track);
      }
    }
    return _groups;
  }

  List<MapEntry<String, List<rust.Track>>> ordered(
    List<String> dbOrder,
    LibrarySortMode mode,
    bool recount,
    List<MapEntry<String, List<rust.Track>>> Function() compute,
  ) {
    final input = (dbOrder, mode, recount);
    if (_orderInput != input) {
      _orderInput = input;
      _ordered = compute();
    }
    return _ordered;
  }
}

@visibleForTesting
List<FolderGroup> groupLibraryTracksByFolder(
  List<rust.Track> tracks,
  String query,
) {
  final map = <String, List<rust.Track>>{};
  for (final t in tracks) {
    final parent = p.dirname(t.path);
    map.putIfAbsent(parent, () => []).add(t);
  }

  final folders = <FolderGroup>[];
  final normQuery = query.trim().toLowerCase();

  for (final entry in map.entries) {
    final folderPath = entry.key;
    final folderName = p.basename(folderPath).isEmpty
        ? 'Music'
        : p.basename(folderPath);

    String relativePath = folderPath;
    if (folderPath.contains('Music')) {
      relativePath = folderPath.substring(folderPath.indexOf('Music'));
    } else if (folderPath.contains('Download')) {
      relativePath = folderPath.substring(folderPath.indexOf('Download'));
    } else {
      final parts = folderPath.split(Platform.pathSeparator);
      if (parts.length > 2) {
        relativePath = parts.sublist(parts.length - 2).join('/');
      }
    }

    final folderTracks = entry.value;

    if (normQuery.isNotEmpty) {
      final matchesName =
          folderName.toLowerCase().contains(normQuery) ||
          relativePath.toLowerCase().contains(normQuery);
      final matchingTracks = folderTracks
          .where(
            (t) =>
                t.title.toLowerCase().contains(normQuery) ||
                (t.artist?.toLowerCase().contains(normQuery) ?? false) ||
                (t.album?.toLowerCase().contains(normQuery) ?? false),
          )
          .toList();

      if (!matchesName && matchingTracks.isEmpty) continue;
    }

    folders.add(
      FolderGroup(
        path: folderPath,
        name: folderName,
        relativePath: relativePath,
        tracks: folderTracks,
      ),
    );
  }

  folders.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return folders;
}
