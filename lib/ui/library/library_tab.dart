import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:lirvelo/ui/components/motion_switcher.dart';
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/components/motion_bottom_sheet.dart';
import 'package:lirvelo/settings/library_sort_preferences.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart'
    show
        LibraryController,
        LibraryJumpTarget,
        libraryJumpTargetProvider,
        libraryProvider;
import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/library/playlist_sort_mode.dart'
    show FavoritesCustomOrderPrefs;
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
import 'package:lirvelo/ui/navigation/main_navigation_shell.dart'
    show AndroidBottomChromeMetrics;
import 'package:lirvelo/ui/library/metadata_editor_dialog.dart';
import 'package:lirvelo/ui/navigation/navigation_back_controller.dart';
import 'package:lirvelo/library/library_refresh.dart';
import 'package:path/path.dart' as p;

double _measureSingleLineWidth(
  String text,
  TextStyle style,
  TextScaler textScaler,
  TextDirection textDirection,
) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    maxLines: 1,
    textDirection: textDirection,
    textScaler: textScaler,
  )..layout();
  final measured = painter.width;
  painter.dispose();
  return measured.ceilToDouble();
}

String _foldTurkish(String s) =>
    s.replaceAll('İ', 'i').replaceAll('I', 'ı').replaceAll('ı', 'i').toLowerCase();

String _compactPathDisplay(String path, {int maxChars = 48}) {
  if (path.length <= maxChars) return path;
  final head = (maxChars * 0.42).floor();
  final tail = maxChars - head - 1;
  return '${path.substring(0, head)}…${path.substring(path.length - tail)}';
}

String _normalizeLeadingIndexChar(String str) {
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

/// Returns sorted distinct A–Z leading letters present in [names], appending
/// `#` only if at least one name starts with a non-letter character.
@visibleForTesting
List<String> extractPresentIndexLetters(Iterable<String> names) {
  final present = <String>{};
  for (final name in names) {
    present.add(_normalizeLeadingIndexChar(name.trim()));
  }
  final letters = present.where((c) => c != '#').toList()..sort();
  if (present.contains('#')) {
    letters.add('#');
  }
  return letters;
}

double _measureSingleLineHeight(
  TextStyle style,
  TextScaler textScaler,
  TextDirection textDirection,
) {
  final painter = TextPainter(
    text: TextSpan(text: 'ÁgİğŞ 日本語', style: style),
    maxLines: 1,
    textDirection: textDirection,
    textScaler: textScaler,
  )..layout();
  final measured = painter.height;
  painter.dispose();
  final fontFloor = textScaler.scale(
    (style.fontSize ?? 14.0) * (style.height ?? 1.3),
  );
  return math.max(measured, fontFloor).ceilToDouble();
}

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
  final PageStorageBucket _pageStorageBucket = PageStorageBucket();
  final _searchController = TextEditingController();
  final _tracksScrollController = ScrollController();
  final _albumsScrollController = ScrollController();
  final _artistsScrollController = ScrollController();
  final _foldersScrollController = ScrollController();
  final _albumDetailScrollController = ScrollController();
  final _artistDetailScrollController = ScrollController();
  bool _searchExpanded = false;
  bool _initialScanRequested = false;
  Timer? _searchDebounce;
  int _searchQueryRevision = 0;
  final Map<int, double> _preSearchScrollOffsets = {};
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
  double _primaryItemHeight = 64.0;
  final ValueNotifier<String?> _artistDraggedLetter = ValueNotifier<String?>(
    null,
  );
  final ValueNotifier<String?> _artistActiveScrollLetter =
      ValueNotifier<String?>(null);
  final ValueNotifier<double?> _artistDragLocalY = ValueNotifier<double?>(null);
  final _artistAlphabetOffsets = <String, int>{};
  List<MapEntry<String, List<rust.Track>>> _currentArtistEntries = const [];
  double _artistRowHeight = 68.0;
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
    _artistsScrollController.addListener(_handleArtistsScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final pending = ref.read(libraryJumpTargetProvider);
      if (pending.nonce != _lastHandledJumpNonce) {
        _applyJumpTarget(pending);
      }
    });
  }

  ScrollController _scrollControllerForTab(int index) => switch (index) {
    1 => _albumsScrollController,
    2 => _artistsScrollController,
    3 => _foldersScrollController,
    _ => _tracksScrollController,
  };

  void _animateScrollToTop(ScrollController controller) {
    if (!controller.hasClients || controller.offset <= 0.0) return;
    final instant =
        !LirveloMotionSpec.of(context).spatialMotionEnabled ||
        MediaQuery.disableAnimationsOf(context);
    if (instant) {
      controller.jumpTo(0.0);
    } else {
      unawaited(
        controller.animateTo(
          0.0,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  void _openSearch() {
    for (var i = 0; i < 4; i++) {
      final ctrl = _scrollControllerForTab(i);
      if (ctrl.hasClients) {
        _preSearchScrollOffsets[i] = ctrl.offset;
      }
    }
    setState(() => _searchExpanded = true);
    ref.read(navigationBackProvider.notifier).setLibraryUiState(searchOpen: true);
  }

  void _dispatchSearch(
    String value,
    LibraryController notifier, {
    bool immediate = false,
  }) {
    final rev = ++_searchQueryRevision;
    _searchDebounce?.cancel();
    if (immediate) {
      unawaited(notifier.search(value));
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 250), () {
      if (!mounted || rev != _searchQueryRevision) return;
      unawaited(notifier.search(value));
    });
  }

  Future<void> _closeSearch(LibraryController notifier) async {
    ++_searchQueryRevision;
    _searchDebounce?.cancel();
    _searchController.clear();
    if (_searchExpanded) {
      setState(() => _searchExpanded = false);
      ref
          .read(navigationBackProvider.notifier)
          .setLibraryUiState(searchOpen: false);
    }
    await notifier.search('');
    final restoreTab = _tabController.index;
    final restoreOffset = _preSearchScrollOffsets[restoreTab];
    if (restoreOffset == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _searchExpanded || _tabController.index != restoreTab) {
        return;
      }
      final ctrl = _scrollControllerForTab(restoreTab);
      if (ctrl.hasClients) {
        ctrl.jumpTo(restoreOffset.clamp(0.0, ctrl.position.maxScrollExtent));
      }
    });
  }

  void _applyJumpTarget(LibraryJumpTarget target) {
    if (!mounted || target.nonce == _lastHandledJumpNonce) return;
    _lastHandledJumpNonce = target.nonce;
    if (target.album == null && target.artist == null) return;

    if (_searchExpanded || _searchController.text.isNotEmpty) {
      ++_searchQueryRevision;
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
    _artistsScrollController.removeListener(_handleArtistsScroll);
    _tabController.dispose();
    _searchDebounce?.cancel();
    _searchController.dispose();
    _alphabetCooldown?.cancel();
    _tracksScrollController.dispose();
    _albumsScrollController.dispose();
    _artistsScrollController.dispose();
    _foldersScrollController.dispose();
    _albumDetailScrollController.dispose();
    _artistDetailScrollController.dispose();
    _draggedLetter.dispose();
    _activeScrollLetter.dispose();
    _dragLocalY.dispose();
    _artistDraggedLetter.dispose();
    _artistActiveScrollLetter.dispose();
    _artistDragLocalY.dispose();
    super.dispose();
  }

  void _handleTracksScroll() {
    if (!mounted ||
        !_tracksScrollController.hasClients ||
        _primaryTracks.isEmpty ||
        _primaryItemHeight <= 0) {
      return;
    }
    final topIdx = (_tracksScrollController.offset / _primaryItemHeight)
        .floor()
        .clamp(0, _primaryTracks.length - 1);
    final letter = _normalizeLeadingChar(_primaryTracks[topIdx].title);
    if (letter != _activeScrollLetter.value) {
      _activeScrollLetter.value = _draggedLetter.value ?? letter;
    }
  }

  void _handleArtistsScroll() {
    if (!mounted ||
        !_artistsScrollController.hasClients ||
        _currentArtistEntries.isEmpty ||
        _artistRowHeight <= 0) {
      return;
    }
    final topIdx = (_artistsScrollController.offset / _artistRowHeight)
        .floor()
        .clamp(0, _currentArtistEntries.length - 1);
    final letter = _normalizeLeadingIndexChar(
      _currentArtistEntries[topIdx].key.trim(),
    );
    if (letter != _artistActiveScrollLetter.value) {
      _artistActiveScrollLetter.value = _artistDraggedLetter.value ?? letter;
    }
  }

  void _indexArtistAlphabet(List<MapEntry<String, List<rust.Track>>> entries) {
    if (identical(entries, _currentArtistEntries)) return;
    _currentArtistEntries = entries;
    _artistAlphabetOffsets.clear();
    for (var i = 0; i < entries.length; i++) {
      final letter = _normalizeLeadingIndexChar(entries[i].key.trim());
      _artistAlphabetOffsets.putIfAbsent(letter, () => i);
    }
  }

  void _jumpToArtistLetter(String letter, double rowHeight) {
    final targetIdx = _artistAlphabetOffsets[letter];
    if (targetIdx == null || !_artistsScrollController.hasClients) return;
    HapticFeedback.selectionClick();
    final offset = (targetIdx * rowHeight).clamp(
      0.0,
      _artistsScrollController.position.maxScrollExtent,
    );
    _artistsScrollController.jumpTo(offset);
  }

  String _normalizeLeadingChar(String str) => _normalizeLeadingIndexChar(str);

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
    final offset = (targetIdx * itemHeight).clamp(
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
      if (addedCount > 0) {
        unawaited(
          FavoritesCustomOrderPrefs.prependIds(
            trackIds.map((id) => id.toInt()),
          ),
        );
      }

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
      if (previous?.albums != next.albums &&
          _albumsScrollController.hasClients) {
        _albumsScrollController.jumpTo(0);
      }
      if (previous?.artists != next.artists &&
          _artistsScrollController.hasClients) {
        _artistsScrollController.jumpTo(0);
      }
      unawaited(ref.read(libraryProvider.notifier).reloadSort());
    });
    ref.listen(libraryJumpTargetProvider, (_, next) {
      _applyJumpTarget(next);
    });

    ref.listen(navigationBackProvider.select((s) => s.scrollToTopNonce), (_, _) {
      if (ref.read(navigationBackProvider).scrollToTopTab == 0 && mounted) {
        if (_selectedAlbumName != null) {
          _animateScrollToTop(_albumDetailScrollController);
        } else if (_selectedArtistName != null) {
          _animateScrollToTop(_artistDetailScrollController);
        } else {
          _animateScrollToTop(_scrollControllerForTab(_tabController.index));
        }
      }
    });

    ref.listen(navigationBackProvider.select((s) => s.backActionNonce), (_, _) {
      final action = ref.read(navigationBackProvider).lastBackAction;
      if (!mounted || action == null) return;
      if (action == 'close_library_multiselect') {
        setState(() => _selectedTrackIds.clear());
      } else if (action == 'close_library_search') {
        unawaited(_closeSearch(ref.read(libraryProvider.notifier)));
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
    final content = libraryAsync.when(
      loading: () => SafeArea(
        bottom: false,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LirveloLogoMark(
                tight: true,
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
      ),
      error: (err, _) => SafeArea(
        bottom: false,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.error_outline_rounded,
                  size: 40,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(height: 12),
                Text(
                  strings.errorMessageLabel(err),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14, color: tokens.textColor),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  key: const Key('library_error_retry_btn'),
                  style: FilledButton.styleFrom(
                    backgroundColor: tokens.accentColor,
                    foregroundColor: tokens.onAccentColor,
                  ),
                  onPressed: () => ref.invalidate(libraryProvider),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(strings.retry),
                ),
              ],
            ),
          ),
        ),
      ),
      data: (library) {
        if (library.permission != 'granted') {
          final permanent = library.permission == 'permanentlyDenied';
          return SafeArea(
            bottom: false,
            child: Center(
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
                        tight: true,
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
                            ? ActionIcons.settingsActive
                            : ActionIcons.openFolder,
                        size: 18,
                      ),
                      label: Text(
                        permanent ? strings.openSettings : strings.allowAccess,
                      ),
                    ),
                  ],
                ),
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
          const horizontalMargin = 16.0;
          final tabLabelStyle = tokens.bodyStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
          );
          final tabHeight = math.max(
            48.0,
            _measureSingleLineHeight(
                  tabLabelStyle,
                  MediaQuery.textScalerOf(context),
                  Directionality.of(context),
                ) +
                16.0,
          );
          final inlineTabs =
              !isMultiSelecting && screen.height < 500 && screen.width >= 540;
          final showGroupedSearch =
              _searchExpanded && _searchController.text.trim().isNotEmpty;
          final tabStrip = DecoratedBox(
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: tokens.borderColor.withValues(alpha: 0.45),
                  width: 0.75,
                ),
              ),
            ),
            child: Padding(
              padding: EdgeInsets.only(
                left: inlineTabs ? 0 : math.max(0.0, horizontalMargin - 6.0),
                right: inlineTabs ? 0 : math.max(0.0, horizontalMargin - 12.0),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: TabBar(
                      key: const Key('library_tab_bar'),
                      controller: _tabController,
                      onTap: (index) {
                        if (index == _lastSubTabIndex &&
                            !_tabController.indexIsChanging) {
                          if (index == 1 && _selectedAlbumName != null) {
                            _animateScrollToTop(_albumDetailScrollController);
                          } else if (index == 2 &&
                              _selectedArtistName != null) {
                            _animateScrollToTop(_artistDetailScrollController);
                          } else {
                            _animateScrollToTop(_scrollControllerForTab(index));
                          }
                        }
                      },
                      labelPadding: const EdgeInsets.symmetric(horizontal: 6),
                      splashBorderRadius: BorderRadius.circular(
                        tokens.controlRadius,
                      ),
                      labelStyle: tabLabelStyle.copyWith(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                      unselectedLabelStyle: tokens.bodyStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                      ),
                      dividerColor: Colors.transparent,
                      indicator: UnderlineTabIndicator(
                        borderSide: BorderSide(
                          color: tokens.accentColor,
                          width: 2.0,
                        ),
                        borderRadius: BorderRadius.circular(1),
                        insets: const EdgeInsets.symmetric(horizontal: 6),
                      ),
                      indicatorSize: TabBarIndicatorSize.tab,
                      indicatorColor: tokens.accentColor,
                      labelColor: tokens.textColor,
                      unselectedLabelColor: tokens.subtextColor,
                      indicatorWeight: 2,
                      tabs: [
                        for (final label in [
                          strings.subTabTracks,
                          strings.subTabAlbums,
                          strings.subTabArtists,
                          strings.tabFiles,
                        ])
                          Tab(
                            height: tabHeight,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(label, maxLines: 1, softWrap: false),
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
                        style: IconButton.styleFrom(
                          minimumSize: const Size.square(48),
                          foregroundColor: tokens.textColor,
                        ),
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
              ),
            ),
          );
          final multiSelectBar = isMultiSelecting
              ? MultiSelectActionBar(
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
              : null;
          final header = Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Top Header OR Contextual Selection Bar
              if (multiSelectBar != null)
                multiSelectBar
              else if (_searchExpanded)
                Padding(
                  key: const Key('library_search_bar'),
                  padding: EdgeInsets.fromLTRB(
                    math.max(4.0, horizontalMargin - 8.0),
                    8,
                    horizontalMargin,
                    6,
                  ),
                  child: Row(
                    children: [
                      IconButton(
                        key: const Key('library_search_back_btn'),
                        tooltip: strings.close,
                        style: IconButton.styleFrom(
                          minimumSize: const Size.square(48),
                          foregroundColor: tokens.textColor,
                        ),
                        icon: const Icon(Icons.arrow_back_rounded),
                        onPressed: () => unawaited(_closeSearch(libraryNotifier)),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: TextField(
                          key: const Key('library_search_field'),
                          autofocus: true,
                          controller: _searchController,
                          style: TextStyle(
                            color: tokens.textColor,
                            fontSize: 14,
                          ),
                          decoration: InputDecoration(
                            constraints: const BoxConstraints(minHeight: 48),
                            hintText: strings.searchPlaceholder,
                            hintStyle: TextStyle(
                              color: tokens.subtextColor,
                              fontSize: 14,
                            ),
                            prefixIcon: Icon(
                              ActionIcons.search,
                              color: tokens.subtextColor,
                              size: 20,
                            ),
                            suffixIcon: ValueListenableBuilder<TextEditingValue>(
                              valueListenable: _searchController,
                              builder: (_, value, _) => value.text.isEmpty
                                  ? const SizedBox.shrink()
                                  : IconButton(
                                      key: const Key('library_search_clear_btn'),
                                      tooltip: strings.desktopClearFilters,
                                      style: IconButton.styleFrom(
                                        minimumSize: const Size.square(48),
                                        foregroundColor: tokens.subtextColor,
                                      ),
                                      icon: const Icon(
                                        Icons.close_rounded,
                                        size: 20,
                                      ),
                                      onPressed: () {
                                        _searchController.clear();
                                        _dispatchSearch(
                                          '',
                                          libraryNotifier,
                                          immediate: true,
                                        );
                                      },
                                    ),
                            ),
                            filled: true,
                            fillColor: tokens.surfaceColor,
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 12,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(
                                tokens.radiusPill,
                              ),
                              borderSide: BorderSide.none,
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(
                                tokens.radiusPill,
                              ),
                              borderSide: BorderSide.none,
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(
                                tokens.radiusPill,
                              ),
                              borderSide: BorderSide.none,
                            ),
                          ),
                          onChanged: (val) =>
                              _dispatchSearch(val, libraryNotifier),
                        ),
                      ),
                    ],
                  ),
                )
              else
                Padding(
                  padding: inlineTabs
                      ? const EdgeInsets.symmetric(horizontal: 8, vertical: 4)
                      : EdgeInsets.fromLTRB(
                          horizontalMargin,
                          12,
                          math.max(4.0, horizontalMargin - 8.0),
                          6,
                        ),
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
                                    style: tokens.textStyleFor(
                                      MediaQuery.sizeOf(context).width < 380
                                          ? LirveloType.currentTrack
                                          : LirveloType.pageTitle,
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
                                    style: tokens
                                        .textStyleFor(LirveloType.metadata)
                                        .copyWith(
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
                          icon: ActionIcons.shuffle,
                          color: tokens.accentColor,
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
                        icon: ActionIcons.search,
                        color: tokens.textColor,
                        tooltip: strings.searchPlaceholder,
                        onPressed: _openSearch,
                      ),
                      const SizedBox(width: 6),
                      _headerActionButton(
                        icon: Icons.refresh_rounded,
                        color: library.scanning
                            ? tokens.accentColor
                            : tokens.textColor,
                        tooltip: strings.scanButton,
                        onPressed: libraryNotifier.scan,
                      ),
                    ],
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
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        padding: EdgeInsets.zero,
                        tooltip: strings.close,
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

              if (!inlineTabs && !showGroupedSearch) tabStrip,
            ],
          );
          final tabs = TabBarView(
            controller: _tabController,
            children: [
              _LibraryTabKeepAlive(
                child: _buildTracksList(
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
              ),
              // Builder: lazily builds detail pages so jumps land on them.
              _LibraryTabKeepAlive(
                child: Builder(
                  builder: (_) => _buildAlbumsGrid(
                    filteredTracks,
                    tokens,
                    strings,
                    library.albums,
                    librarySort.albums,
                    recount: filteredTracks.length != library.tracks.length,
                  ),
                ),
              ),
              _LibraryTabKeepAlive(
                child: Builder(
                  builder: (_) => _buildArtistsList(
                    filteredTracks,
                    tokens,
                    strings,
                    library.artists,
                    librarySort.artists,
                    recount: filteredTracks.length != library.tracks.length,
                  ),
                ),
              ),
              _LibraryTabKeepAlive(
                child: Builder(
                  builder: (_) => currentFolder != null
                      ? _buildFolderDetailView(
                          currentFolder,
                          tokens,
                          strings,
                          ref,
                        )
                      : _buildFoldersList(folders, tokens, strings, ref),
                ),
              ),
            ],
          );
          List<rust.Track>? selectedAlbumTracks;
          if (_tabController.index == 1 && _selectedAlbumName != null) {
            final albumTracks = _albumsFor(
              filteredTracks,
              strings,
            )[_selectedAlbumName];
            if (albumTracks != null && albumTracks.isNotEmpty) {
              selectedAlbumTracks = albumTracks;
            }
          }
          final showingAlbumDetail = selectedAlbumTracks != null;
          final mainLibrarySurface = AnimatedContainer(
            key: const Key('library_atmosphere'),
            duration: tokens.atmosphereDuration(context),
            curve: LirveloMotionSpec.curveStandard,
            decoration: BoxDecoration(
              gradient: tokens.artworkLight(
                context,
                base: tokens.backgroundColor,
                strength: .055,
                center: const Alignment(-.48, -.7),
              ),
            ),
            child: LayoutBuilder(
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
                      child: SingleChildScrollView(
                        primary: false,
                        child: header,
                      ),
                    ),
                    Expanded(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Offstage(
                            offstage: showGroupedSearch,
                            child: PageStorage(
                              bucket: _pageStorageBucket,
                              child: tabs,
                            ),
                          ),
                          if (showGroupedSearch)
                            _buildGroupedSearchResults(
                              query: _searchController.text.trim(),
                              tracks: filteredTracks,
                              libraryAlbums: library.albums,
                              tokens: tokens,
                              strings: strings,
                            ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          );
          return Stack(
            fit: StackFit.expand,
            children: [
              Offstage(
                offstage: showingAlbumDetail,
                child: TickerMode(
                  enabled: !showingAlbumDetail,
                  child: SafeArea(bottom: false, child: mainLibrarySurface),
                ),
              ),
              if (showingAlbumDetail)
                _buildAlbumDetailView(
                  albumName: _selectedAlbumName!,
                  tracks: selectedAlbumTracks,
                  tokens: tokens,
                  strings: strings,
                  multiSelectBar: multiSelectBar,
                ),
            ],
          );
        },
      );
    _visibleContent = content;
    return content;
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

  Widget _buildGroupedSearchResults({
    required String query,
    required List<rust.Track> tracks,
    required List<String> libraryAlbums,
    required LirveloThemeTokens tokens,
    required AppStrings strings,
  }) {
    final foldedQ = _foldTurkish(query);
    final matchedTracks = tracks;
    final albumMap = _albumsFor(tracks, strings);
    final matchedAlbums = albumMap.entries
        .where(
          (e) =>
              e.key != strings.unknownAlbum &&
              (_foldTurkish(e.key).contains(foldedQ) ||
                  e.value.any(
                    (t) =>
                        _foldTurkish(t.artist ?? '').contains(foldedQ) ||
                        _foldTurkish(t.albumArtist ?? '').contains(foldedQ),
                  ) ||
                  libraryAlbums.contains(e.key)),
        )
        .toList(growable: false);
    final artistMap = _artistsFor(tracks, strings);
    final matchedArtists = artistMap.entries
        .where(
          (e) =>
              e.key != strings.unknownArtist &&
              _foldTurkish(e.key).contains(foldedQ),
        )
        .toList(growable: false);

    if (matchedTracks.isEmpty &&
        matchedAlbums.isEmpty &&
        matchedArtists.isEmpty) {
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
                  border: Border.all(color: tokens.borderColor),
                ),
                alignment: Alignment.center,
                child: LirveloLogoMark(
                  tight: true,
                  size: 42,
                  upperColor: tokens.textColor.withValues(alpha: 0.8),
                  lowerColor: tokens.accentColor,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                strings.desktopEmptySearch,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: tokens.subtextColor),
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                key: const Key('library_empty_clear_search_btn'),
                onPressed: () =>
                    unawaited(_closeSearch(ref.read(libraryProvider.notifier))),
                icon: const Icon(Icons.close_rounded, size: 18),
                label: Text(strings.clearSearchTooltip),
              ),
            ],
          ),
        ),
      );
    }

    final currentPlayingId = ref.watch(
      playbackControllerProvider.select(
        (s) => s.value?.currentTrack?.id.toInt(),
      ),
    );
    final playback = ref.read(playbackControllerProvider.notifier);

    String formatDuration(int? ms) {
      if (ms == null || ms <= 0) return '';
      final seconds = (ms / 1000).round();
      final mins = seconds ~/ 60;
      final secs = seconds % 60;
      return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
    }

    Widget sectionHeader(String title, int count, {Key? key}) => Padding(
      key: key,
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
      child: Row(
        children: [
          Text(
            title,
            style: tokens.displayStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: tokens.textColor,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '$count',
            style: tokens
                .textStyleFor(LirveloType.metadata)
                .copyWith(fontFeatures: kTabularFigures),
          ),
        ],
      ),
    );

    final hairline = BorderSide(
      color: tokens.borderColor.withValues(alpha: 0.35),
      width: 0.6,
    );

    return CustomScrollView(
      key: const Key('library_grouped_search_results'),
      slivers: [
        if (matchedTracks.isNotEmpty) ...[
          SliverToBoxAdapter(
            child: sectionHeader(
              strings.subTabTracks,
              matchedTracks.length,
              key: const Key('search_section_tracks'),
            ),
          ),
          SliverList.builder(
            itemCount: matchedTracks.length,
            itemBuilder: (_, index) {
              final track = matchedTracks[index];
              final isCurrent = track.id.toInt() == currentPlayingId;
              final dur = formatDuration(track.durationMs);
              final subtitle = [track.artist, track.album]
                  .whereType<String>()
                  .where((s) => s.trim().isNotEmpty)
                  .join(' · ');
              return InkWell(
                onTap: () => unawaited(playback.playTrackList(matchedTracks, index)),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
                  decoration: BoxDecoration(
                    border: Border(bottom: hairline),
                    color: isCurrent
                        ? tokens.accentColor.withValues(alpha: 0.08)
                        : Colors.transparent,
                  ),
                  child: Row(
                    children: [
                      ArtworkThumbnail(
                        coverPath: track.coverPath,
                        cacheRevision: track.fileModified.toInt(),
                        sleeveName: ArtworkThumbnail.sleeveFor(
                          track.album,
                          track.title,
                        ),
                        size: 44,
                        tokens: tokens,
                        radius: tokens.radiusSm,
                        borderWidth: 0,
                        borderColor: Colors.transparent,
                        cacheWidth: 128,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tokens
                                  .textStyleFor(LirveloType.rowTitle)
                                  .copyWith(
                                    fontWeight: isCurrent
                                        ? FontWeight.w700
                                        : FontWeight.w600,
                                    color: isCurrent
                                        ? tokens.accentColor
                                        : tokens.textColor,
                                  ),
                            ),
                            if (subtitle.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: tokens.textStyleFor(LirveloType.metadata),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (tokens.showTrackDuration && dur.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          dur,
                          style: tokens
                              .textStyleFor(LirveloType.metadata)
                              .copyWith(fontFeatures: kTabularFigures),
                        ),
                      ],
                      SizedBox(
                        width: 48,
                        height: 48,
                        child: PopupMenuButton<String>(
                          tooltip: strings.tooltipMore,
                          padding: EdgeInsets.zero,
                          icon: Icon(
                            ActionIcons.more,
                            color: tokens.subtextColor,
                            size: 20,
                          ),
                          onSelected: (val) {
                            if (!mounted) return;
                            if (val == 'play_next') {
                              playback.playNext(track);
                              LirveloToast.show(
                                ToastMessage(
                                  content: Text(strings.playNextAdded),
                                ),
                              );
                            } else if (val == 'add_queue') {
                              playback.addToQueue(track);
                              LirveloToast.show(
                                ToastMessage(
                                  content: Text(strings.addedToQueue),
                                ),
                              );
                            } else if (val == 'add_to_playlist') {
                              unawaited(
                                showAddToPlaylistSheet(
                                  context,
                                  tracks: [track],
                                ),
                              );
                            } else if (val == 'add_favorites') {
                              unawaited(
                                _addTracksToFavorites([track], strings),
                              );
                            }
                          },
                          itemBuilder: (_) => [
                            PopupMenuItem(
                              value: 'play_next',
                              child: Text(strings.playNext),
                            ),
                            PopupMenuItem(
                              value: 'add_queue',
                              child: Text(strings.addToQueue),
                            ),
                            PopupMenuItem(
                              value: 'add_to_playlist',
                              child: Text(strings.addToPlaylist),
                            ),
                            PopupMenuItem(
                              value: 'add_favorites',
                              child: Text(strings.addToFavorites),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
        if (matchedAlbums.isNotEmpty) ...[
          SliverToBoxAdapter(
            child: sectionHeader(
              strings.subTabAlbums,
              matchedAlbums.length,
              key: const Key('search_section_albums'),
            ),
          ),
          SliverList.builder(
            itemCount: matchedAlbums.length,
            itemBuilder: (_, index) {
              final entry = matchedAlbums[index];
              final albumTracks = entry.value;
              String? coverPath;
              var cacheRev = 0;
              for (final t in albumTracks) {
                if (ArtworkThumbnail.isValidCoverFile(t.coverPath)) {
                  coverPath = t.coverPath;
                  cacheRev = t.fileModified.toInt();
                  break;
                }
              }
              final artistName = albumTracks
                  .map((t) => t.albumArtist ?? t.artist)
                  .firstWhere(
                    (a) => a != null && a.trim().isNotEmpty,
                    orElse: () => strings.unknownArtist,
                  )!;
              return InkWell(
                onTap: () {
                  unawaited(_closeSearch(ref.read(libraryProvider.notifier)));
                  setState(() {
                    _selectedAlbumName = entry.key;
                    _selectedArtistName = null;
                    _selectedFolderPath = null;
                  });
                  if (_tabController.index != 1) {
                    _suppressSubTabHistory = true;
                    _lastSubTabIndex = 1;
                    _tabController.animateTo(1, duration: Duration.zero);
                  }
                  unawaited(ref.read(libraryProvider.notifier).setTab(1));
                  ref.read(navigationBackProvider.notifier).setLibraryUiState(
                    searchOpen: false,
                    albumDetailOpen: true,
                    artistDetailOpen: false,
                    folderDetailOpen: false,
                  );
                },
                child: Container(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                  decoration: BoxDecoration(border: Border(bottom: hairline)),
                  child: Row(
                    children: [
                      ArtworkThumbnail(
                        coverPath: coverPath,
                        cacheRevision: cacheRev,
                        sleeveName: entry.key,
                        size: 44,
                        tokens: tokens,
                        radius: tokens.radiusSm,
                        borderWidth: 0,
                        borderColor: Colors.transparent,
                        cacheWidth: 128,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              entry.key,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tokens
                                  .textStyleFor(LirveloType.rowTitle)
                                  .copyWith(fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '$artistName · ${strings.trackCountLabel(albumTracks.length)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tokens
                                  .textStyleFor(LirveloType.metadata)
                                  .copyWith(fontFeatures: kTabularFigures),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 20,
                        color: tokens.subtextColor,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
        if (matchedArtists.isNotEmpty) ...[
          SliverToBoxAdapter(
            child: sectionHeader(
              strings.subTabArtists,
              matchedArtists.length,
              key: const Key('search_section_artists'),
            ),
          ),
          SliverList.builder(
            itemCount: matchedArtists.length,
            itemBuilder: (_, index) {
              final entry = matchedArtists[index];
              final artistTracks = entry.value;
              String? avatarPath;
              var cacheRev = 0;
              for (final t in artistTracks) {
                if (ArtworkThumbnail.isValidCoverFile(t.coverPath)) {
                  avatarPath = t.coverPath;
                  cacheRev = t.fileModified.toInt();
                  break;
                }
              }
              final albumsCount = artistTracks
                  .map((t) => (t.album ?? '').trim())
                  .where((a) => a.isNotEmpty)
                  .toSet()
                  .length;
              final subtitle = albumsCount > 0
                  ? '${strings.albumCountLabel(albumsCount)} · ${strings.trackCountLabel(artistTracks.length)}'
                  : strings.trackCountLabel(artistTracks.length);
              final initial = entry.key.trim().isNotEmpty
                  ? entry.key.trim()[0].toUpperCase()
                  : '?';
              return InkWell(
                onTap: () {
                  unawaited(_closeSearch(ref.read(libraryProvider.notifier)));
                  setState(() {
                    _selectedArtistName = entry.key;
                    _selectedAlbumName = null;
                    _selectedFolderPath = null;
                  });
                  if (_tabController.index != 2) {
                    _suppressSubTabHistory = true;
                    _lastSubTabIndex = 2;
                    _tabController.animateTo(2, duration: Duration.zero);
                  }
                  unawaited(ref.read(libraryProvider.notifier).setTab(2));
                  ref.read(navigationBackProvider.notifier).setLibraryUiState(
                    searchOpen: false,
                    artistDetailOpen: true,
                    albumDetailOpen: false,
                    folderDetailOpen: false,
                  );
                },
                child: Container(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                  decoration: BoxDecoration(border: Border(bottom: hairline)),
                  child: Row(
                    children: [
                      if (avatarPath != null)
                        ClipOval(
                          child: ArtworkThumbnail(
                            coverPath: avatarPath,
                            cacheRevision: cacheRev,
                            size: 44,
                            tokens: tokens,
                            radius: 22,
                            borderWidth: 0,
                            borderColor: Colors.transparent,
                            cacheWidth: 128,
                          ),
                        )
                      else
                        Container(
                          width: 44,
                          height: 44,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: tokens.accentColor.withValues(alpha: 0.14),
                            border: Border.all(
                              color: tokens.accentColor.withValues(alpha: 0.32),
                              width: 0.75,
                            ),
                          ),
                          child: Text(
                            initial,
                            style: tokens.displayStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              color: tokens.accentColor,
                            ),
                          ),
                        ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              entry.key,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tokens
                                  .textStyleFor(LirveloType.rowTitle)
                                  .copyWith(fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tokens
                                  .textStyleFor(LirveloType.metadata)
                                  .copyWith(fontFeatures: kTabularFigures),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 20,
                        color: tokens.subtextColor,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
        SliverToBoxAdapter(
          child: SizedBox(
            height: AndroidBottomChromeMetrics.clearanceOf(
              context,
              fallback: 16,
            ),
          ),
        ),
      ],
    );
  }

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

    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final folderTitleStyle = tokens
        .textStyleFor(LirveloType.rowTitle)
        .copyWith(fontSize: 14, fontWeight: FontWeight.w600);
    final folderSubtitleStyle = tokens
        .textStyleFor(LirveloType.metadata)
        .copyWith(fontSize: 12, fontFeatures: kTabularFigures);
    final folderRowHeight = math.max(
      72.0,
      _measureSingleLineHeight(folderTitleStyle, textScaler, textDirection) +
          2.0 +
          _measureSingleLineHeight(
            folderSubtitleStyle,
            textScaler,
            textDirection,
          ) +
          24.0,
    );

    return KeyedSubtree(
      key: const PageStorageKey<String>('library_tab_folders_scroll'),
      child: ListView.builder(
        key: const Key('library_folders_list'),
        controller: _foldersScrollController,
        padding: EdgeInsets.only(
          top: 8,
          bottom: AndroidBottomChromeMetrics.clearanceOf(context, fallback: 16),
        ),
        itemExtent: folderRowHeight,
        addAutomaticKeepAlives: false,
        itemCount: folders.length,
        itemBuilder: (context, index) {
          final folder = folders[index];
          return InkWell(
            key: ValueKey('library_folder_item_${folder.path}'),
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
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 0, 4, 0),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: tokens.borderColor.withValues(alpha: 0.35),
                    width: 0.6,
                  ),
                ),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 40,
                    height: 40,
                    child: Center(
                      child: Icon(
                        ActionIcons.folderActive,
                        size: 26,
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
                          folder.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: folderTitleStyle,
                        ),
                        const SizedBox(height: 2),
                        Tooltip(
                          message: folder.path,
                          child: Text(
                            '${_compactPathDisplay(folder.relativePath)} · ${strings.folderTrackCount(folder.tracks.length)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: folderSubtitleStyle,
                          ),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(
                    width: 48,
                    height: 48,
                    child: PopupMenuButton<String>(
                      tooltip: strings.tooltipMore,
                      padding: EdgeInsets.zero,
                      icon: Icon(ActionIcons.more, color: tokens.subtextColor),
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
                              const Icon(ActionIcons.play, size: 20),
                              const SizedBox(width: 8),
                              Text(strings.playAll),
                            ],
                          ),
                        ),
                        PopupMenuItem(
                          value: 'shuffle',
                          child: Row(
                            children: [
                              const Icon(ActionIcons.shuffle, size: 20),
                              const SizedBox(width: 8),
                              Text(strings.shuffleAll),
                            ],
                          ),
                        ),
                        PopupMenuItem(
                          value: 'add_to_playlist',
                          child: Row(
                            children: [
                              const Icon(ActionIcons.addToPlaylist, size: 20),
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
                                ActionIcons.favoriteOn,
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
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildFolderDetailView(
    FolderGroup folder,
    LirveloThemeTokens tokens,
    AppStrings strings,
    WidgetRef ref,
  ) {
    return Column(
      key: const Key('library_folder_detail_view'),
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
                    key: const Key('folder_detail_back_btn'),
                    style: IconButton.styleFrom(
                      minimumSize: const Size.square(48),
                    ),
                    icon: const Icon(Icons.arrow_back_rounded),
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
                        Tooltip(
                          message: folder.path,
                          child: Text(
                            folder.relativePath,
                            key: const Key('folder_detail_current_path'),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: tokens.subtextColor,
                            ),
                          ),
                        ),
                        Text(
                          strings.folderTrackCount(folder.tracks.length),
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
                    style: IconButton.styleFrom(
                      minimumSize: const Size.square(48),
                    ),
                    icon: Icon(
                      ActionIcons.favoriteOn,
                      color: tokens.secondaryAccentColor,
                    ),
                    onPressed: () =>
                        _addTracksToFavorites(folder.tracks, strings),
                    tooltip: strings.addToFavorites,
                  ),
                ],
              ),
              const SizedBox(height: 8),

              // Action Buttons (Play All, Shuffle, Add to Playlist)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: tokens.accentColor,
                      foregroundColor: tokens.onAccentColor,
                      minimumSize: const Size(0, 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 9,
                      ),
                    ),
                    onPressed: () {
                      HapticFeedback.lightImpact();
                      ref
                          .read(playbackControllerProvider.notifier)
                          .playTrackList(folder.tracks, 0);
                    },
                    icon: const Icon(ActionIcons.play, size: 17),
                    label: Text(
                      strings.playAll,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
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
                      ActionIcons.shuffle,
                      size: 16,
                      color: tokens.accentColor,
                    ),
                    label: Text(
                      strings.shuffleAll,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: tokens.textColor,
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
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
                      ActionIcons.addToPlaylist,
                      size: 17,
                      color: tokens.accentColor,
                    ),
                    label: Text(
                      strings.addToPlaylist,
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
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return IconButton(
      style: IconButton.styleFrom(
        minimumSize: const Size.square(48),
        foregroundColor: color,
      ),
      iconSize: 23,
      icon: Icon(icon),
      tooltip: tooltip,
      onPressed: onPressed,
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
                  tight: true,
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
              if (!isScanning && searching) ...[
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  key: const Key('library_empty_clear_search_btn'),
                  onPressed: () =>
                      unawaited(_closeSearch(ref.read(libraryProvider.notifier))),
                  icon: const Icon(Icons.close_rounded, size: 18),
                  label: Text(strings.clearSearchTooltip),
                ),
              ] else if (!isScanning && !searching && onRescan != null) ...[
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
              child: KeyedSubtree(
                key: attachPrimaryScroller
                    ? const PageStorageKey<String>('library_tab_tracks_scroll')
                    : null,
                child: Builder(
                  builder: (_) {
                    final list = CustomScrollView(
                      key: attachPrimaryScroller
                          ? const Key('library_tracks_listview')
                          : null,
                      controller: attachPrimaryScroller
                          ? _tracksScrollController
                          : null,
                      slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.only(top: 8),
                    sliver: SliverFixedExtentList.builder(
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
                                                alpha: 0.12,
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
                                            ActionIcons.more,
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
                                                    ActionIcons.addToPlaylist,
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
                                                    ActionIcons.favoriteOn,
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
                  ),
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: AndroidBottomChromeMetrics.clearanceOf(
                        context,
                        fallback: 16,
                      ),
                    ),
                  ),
                ],
              );
                    if (attachPrimaryScroller && !showScroller) {
                      return Scrollbar(
                        key: const Key('library_tracks_scrollbar'),
                        controller: _tracksScrollController,
                        interactive: true,
                        thumbVisibility: false,
                        radius: const Radius.circular(4),
                        child: list,
                      );
                    }
                    return list;
                  },
                ),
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
      padding: EdgeInsets.fromLTRB(
        0,
        6,
        6,
        AndroidBottomChromeMetrics.clearanceOf(context, fallback: 8),
      ),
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
  Widget _buildScrubBubble(LirveloThemeTokens tokens) =>
      _buildDynamicScrubBubble(
        _draggedLetter,
        _dragLocalY,
        tokens,
        bubbleKey: const Key('alphabet_scroller_bubble'),
      );

  Widget _buildDynamicScrubBubble(
    ValueNotifier<String?> draggedLetter,
    ValueNotifier<double?> dragLocalY,
    LirveloThemeTokens tokens, {
    required Key bubbleKey,
  }) {
    return Positioned.fill(
      child: IgnorePointer(
        child: RepaintBoundary(
          child: LayoutBuilder(
            builder: (_, stackConstraints) {
              return AnimatedBuilder(
                animation: Listenable.merge([draggedLetter, dragLocalY]),
                builder: (_, _) {
                  final letter = draggedLetter.value;
                  if (letter == null) return const SizedBox.shrink();
                  const bubbleSize = 56.0;
                  final maxTop = (stackConstraints.maxHeight - bubbleSize - 8.0)
                      .clamp(8.0, double.infinity);
                  final targetTop =
                      ((dragLocalY.value ?? (stackConstraints.maxHeight / 2)) -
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
                            key: bubbleKey,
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

    final albumEntries = _albumGroups.ordered(
      dbOrder,
      mode,
      recount,
      () => _orderedGroups(byAlbum, dbOrder, mode, recount: recount),
    );
    final activeAlbumName = ref.watch(
      playbackControllerProvider.select((s) {
        final track = s.value?.currentTrack;
        if (track == null) return null;
        final name = track.album?.trim() ?? '';
        return name.isEmpty ? strings.unknownAlbum : name;
      }),
    );

    return LayoutBuilder(
      builder: (gridContext, constraints) {
        final cols = constraints.maxWidth >= 720
            ? 4
            : (constraints.maxWidth >= 520 ? 3 : 2);
        const horizontalPadding = 16.0;
        const gridGap = 14.0;
        final tileWidth = math.max(
          0.0,
          (constraints.maxWidth -
                  horizontalPadding * 2 -
                  (cols - 1) * gridGap) /
              cols,
        );
        final coverSide = tileWidth;
        final titleStyle = tokens
            .textStyleFor(LirveloType.rowTitle)
            .copyWith(fontWeight: FontWeight.w700);
        final artistStyle = tokens.textStyleFor(LirveloType.metadata);
        final textScaler = MediaQuery.textScalerOf(gridContext);
        final textDirection = Directionality.of(gridContext);
        final titleHeight = _measureSingleLineHeight(
          titleStyle,
          textScaler,
          textDirection,
        );
        final artistHeight = _measureSingleLineHeight(
          artistStyle,
          textScaler,
          textDirection,
        );
        final minExtent = coverSide + 8.0 + titleHeight + 2.0 + artistHeight + 4.0;
        final mainAxisExtent = minExtent;

        return KeyedSubtree(
          key: const PageStorageKey<String>('library_tab_albums_scroll'),
          child: GridView.builder(
            key: const Key('library_albums_grid'),
            controller: _albumsScrollController,
            padding: EdgeInsets.fromLTRB(
              horizontalPadding,
              12,
              horizontalPadding,
              AndroidBottomChromeMetrics.clearanceOf(gridContext, fallback: 16),
            ),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              mainAxisSpacing: gridGap,
              crossAxisSpacing: gridGap,
              mainAxisExtent: mainAxisExtent,
            ),
            itemCount: albumEntries.length,
            itemBuilder: (_, index) {
              final entry = albumEntries[index];
              final albumTracks = entry.value;
              String? coverPath;
              var cacheRevision = 0;
              for (final t in albumTracks) {
                if (ArtworkThumbnail.isValidCoverFile(t.coverPath)) {
                  coverPath = t.coverPath;
                  cacheRevision = t.fileModified.toInt();
                  break;
                }
              }
              final artistName = albumTracks
                  .map((t) => t.albumArtist ?? t.artist)
                  .firstWhere(
                    (a) => a != null && a.trim().isNotEmpty,
                    orElse: () => strings.unknownArtist,
                  )!;
              final trackCountLabel = strings.trackCountLabel(
                albumTracks.length,
              );
              final isPlaying = activeAlbumName == entry.key;
              final isSelected = albumTracks.any(
                (t) => _selectedTrackIds.contains(t.id.toInt()),
              );

              return RepaintBoundary(
                child: _AndroidAlbumGridTile(
                  albumName: entry.key,
                  artistName: artistName,
                  trackCountLabel: trackCountLabel,
                  playingLabel: strings.desktopNowPlayingTooltip,
                  coverPath: coverPath,
                  cacheRevision: cacheRevision,
                  coverSide: coverSide,
                  tokens: tokens,
                  titleStyle: titleStyle,
                  artistStyle: artistStyle,
                  isPlaying: isPlaying,
                  isSelected: isSelected,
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
                ),
              );
            },
          ),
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

        return _buildArtistDetailView(
          artistName: _selectedArtistName!,
          tracks: selectedTracks,
          covers: covers,
          albumsCount: albumsCount,
          subtitle: subtitle,
          initial: initial,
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
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final artistTitleStyle = tokens
        .textStyleFor(LirveloType.rowTitle)
        .copyWith(fontSize: 14.5, fontWeight: FontWeight.w600);
    final artistSubtitleStyle = tokens
        .textStyleFor(LirveloType.metadata)
        .copyWith(fontSize: 12, fontFeatures: kTabularFigures);
    final artistRowHeight = math.max(
      68.0,
      _measureSingleLineHeight(artistTitleStyle, textScaler, textDirection) +
          2.0 +
          _measureSingleLineHeight(
            artistSubtitleStyle,
            textScaler,
            textDirection,
          ) +
          22.0,
    );
    final size = MediaQuery.sizeOf(context);
    final presentLetters = extractPresentIndexLetters(
      artistEntries.map((e) => e.key),
    );
    final showArtistScroller =
        mode == LibrarySortMode.nameAsc &&
        !_searchExpanded &&
        tokens.showAlphabetScroller &&
        presentLetters.isNotEmpty &&
        size.height >= 500;
    _indexArtistAlphabet(artistEntries);
    _artistRowHeight = artistRowHeight;
    if (_artistActiveScrollLetter.value == null && presentLetters.isNotEmpty) {
      final first = presentLetters.first;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _artistActiveScrollLetter.value == null) {
          _artistActiveScrollLetter.value = first;
        }
      });
    }
    final playback = ref.read(playbackControllerProvider.notifier);

    return Stack(
      children: [
        Row(
          children: [
            Expanded(
              child: KeyedSubtree(
                key: const PageStorageKey<String>('library_tab_artists_scroll'),
                child: ListView.builder(
                  key: const Key('library_artists_list'),
                  controller: _artistsScrollController,
                  padding: EdgeInsets.only(
                    top: 6,
                    bottom: AndroidBottomChromeMetrics.clearanceOf(
                      context,
                      fallback: 16,
                    ),
                  ),
                  itemExtent: artistRowHeight,
                  addAutomaticKeepAlives: false,
                  itemCount: artistEntries.length,
                  itemBuilder: (_, index) {
                    final entry = artistEntries[index];
                    final artistTracks = entry.value;
                    String? avatarPath;
                    var avatarRevision = 0;
                    for (final t in artistTracks) {
                      if (ArtworkThumbnail.isValidCoverFile(t.coverPath)) {
                        avatarPath = t.coverPath;
                        avatarRevision = t.fileModified.toInt();
                        break;
                      }
                    }
                    final albumsCount = artistTracks
                        .map((t) => (t.album ?? '').trim())
                        .where((a) => a.isNotEmpty)
                        .toSet()
                        .length;
                    final subtitle = albumsCount > 0
                        ? '${strings.albumCountLabel(albumsCount)} · ${strings.trackCountLabel(artistTracks.length)}'
                        : strings.trackCountLabel(artistTracks.length);
                    final initial = entry.key.trim().isNotEmpty
                        ? entry.key.trim()[0].toUpperCase()
                        : '?';

                    return RepaintBoundary(
                      child: InkWell(
                        onTap: () {
                          setState(() => _selectedArtistName = entry.key);
                          ref
                              .read(navigationBackProvider.notifier)
                              .setLibraryUiState(artistDetailOpen: true);
                        },
                        onLongPress: () {
                          HapticFeedback.selectionClick();
                          unawaited(
                            showAddToPlaylistSheet(
                              context,
                              tracks: artistTracks,
                            ),
                          );
                        },
                        child: Container(
                          padding: EdgeInsets.fromLTRB(
                            16,
                            0,
                            showArtistScroller ? 0 : 4,
                            0,
                          ),
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(
                                color: tokens.borderColor.withValues(
                                  alpha: 0.35,
                                ),
                                width: 0.6,
                              ),
                            ),
                          ),
                          child: Row(
                            children: [
                              if (avatarPath != null)
                                ClipOval(
                                  key: ValueKey('artist_avatar_${entry.key}'),
                                  child: ArtworkThumbnail(
                                    coverPath: avatarPath,
                                    cacheRevision: avatarRevision,
                                    size: 48,
                                    tokens: tokens,
                                    radius: 24,
                                    borderWidth: 0,
                                    borderColor: Colors.transparent,
                                    cacheWidth: 128,
                                  ),
                                )
                              else
                                Container(
                                  key: ValueKey('artist_avatar_${entry.key}'),
                                  width: 48,
                                  height: 48,
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: tokens.accentColor.withValues(
                                      alpha: 0.14,
                                    ),
                                    border: Border.all(
                                      color: tokens.accentColor.withValues(
                                        alpha: 0.32,
                                      ),
                                      width: 0.75,
                                    ),
                                  ),
                                  child: Text(
                                    initial,
                                    style: tokens.displayStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.accentColor,
                                    ),
                                  ),
                                ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      entry.key,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: artistTitleStyle,
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      subtitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: artistSubtitleStyle,
                                    ),
                                  ],
                                ),
                              ),
                              SizedBox(
                                width: 48,
                                height: 48,
                                child: PopupMenuButton<String>(
                                  key: ValueKey('artist_row_menu_${entry.key}'),
                                  tooltip: strings.tooltipMore,
                                  padding: EdgeInsets.zero,
                                  icon: Icon(
                                    ActionIcons.more,
                                    color: tokens.subtextColor,
                                    size: 20,
                                  ),
                                  onSelected: (val) {
                                    if (!mounted) return;
                                    if (val == 'play_all') {
                                      unawaited(
                                        playback.playTrackList(artistTracks, 0),
                                      );
                                    } else if (val == 'shuffle') {
                                      HapticFeedback.lightImpact();
                                      unawaited(
                                        playback.playShuffled(artistTracks),
                                      );
                                    } else if (val == 'add_to_playlist') {
                                      unawaited(
                                        showAddToPlaylistSheet(
                                          context,
                                          tracks: artistTracks,
                                        ),
                                      );
                                    } else if (val == 'add_favorites') {
                                      unawaited(
                                        _addTracksToFavorites(
                                          artistTracks,
                                          strings,
                                        ),
                                      );
                                    }
                                  },
                                  itemBuilder: (_) => [
                                    PopupMenuItem(
                                      value: 'play_all',
                                      child: Row(
                                        children: [
                                          const Icon(
                                            ActionIcons.play,
                                            size: 20,
                                          ),
                                          const SizedBox(width: 8),
                                          Text(strings.playAll),
                                        ],
                                      ),
                                    ),
                                    PopupMenuItem(
                                      value: 'shuffle',
                                      child: Row(
                                        children: [
                                          const Icon(
                                            ActionIcons.shuffle,
                                            size: 20,
                                          ),
                                          const SizedBox(width: 8),
                                          Text(strings.shuffleAll),
                                        ],
                                      ),
                                    ),
                                    PopupMenuItem(
                                      value: 'add_to_playlist',
                                      child: Row(
                                        children: [
                                          const Icon(
                                            ActionIcons.addToPlaylist,
                                            size: 20,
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
                                            ActionIcons.favoriteOn,
                                            size: 20,
                                            color: tokens.secondaryAccentColor,
                                          ),
                                          const SizedBox(width: 8),
                                          Text(strings.addToFavorites),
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
                    );
                  },
                ),
              ),
            ),
            if (showArtistScroller)
              _buildArtistsAlphabetStrip(
                presentLetters,
                tokens,
                artistRowHeight,
              ),
          ],
        ),
        _buildDynamicScrubBubble(
          _artistDraggedLetter,
          _artistDragLocalY,
          tokens,
          bubbleKey: const Key('artists_alphabet_scroller_bubble'),
        ),
      ],
    );
  }

  Widget _buildArtistsAlphabetStrip(
    List<String> letters,
    LirveloThemeTokens tokens,
    double rowHeight,
  ) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        0,
        6,
        6,
        AndroidBottomChromeMetrics.clearanceOf(context, fallback: 8),
      ),
      child: SizedBox(
        key: const Key('artists_alphabet_scroller_strip'),
        width: 28,
        child: LayoutBuilder(
          builder: (_, constraints) {
            final maxH = math.max(0.0, constraints.maxHeight);
            final idealSlot = letters.isEmpty ? 18.0 : (maxH / letters.length);
            final slotH = idealSlot.clamp(12.0, 22.0);
            final railH = slotH * letters.length;
            final topPad = math.max(0.0, (maxH - railH) / 2);

            void clearDrag() {
              _artistDraggedLetter.value = null;
              _artistDragLocalY.value = null;
            }

            void processTouch(Offset localPos) {
              if (letters.isEmpty || railH <= 0) return;
              final relY = (localPos.dy - topPad).clamp(0.0, railH - 0.01);
              final idx = (relY / slotH).floor().clamp(0, letters.length - 1);
              final letter = letters[idx];
              _artistDragLocalY.value = localPos.dy.clamp(0.0, maxH);
              if (_artistDraggedLetter.value != letter) {
                _artistDraggedLetter.value = letter;
                _artistActiveScrollLetter.value = letter;
                _jumpToArtistLetter(letter, rowHeight);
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
                    _artistDraggedLetter,
                    _artistActiveScrollLetter,
                  ]),
                  builder: (_, _) {
                    final active =
                        _artistDraggedLetter.value ??
                        _artistActiveScrollLetter.value;
                    return Center(
                      child: SizedBox(
                        height: railH,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            for (final letter in letters)
                              SizedBox(
                                height: slotH,
                                child: Center(
                                  child: Text(
                                    letter,
                                    style: TextStyle(
                                      fontSize: active == letter ? 11.0 : 9.5,
                                      height: 1.0,
                                      fontWeight: active == letter
                                          ? FontWeight.w700
                                          : FontWeight.w600,
                                      color: active == letter
                                          ? tokens.accentColor
                                          : tokens.subtextColor,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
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

  Widget _buildAlbumDetailView({
    required String albumName,
    required List<rust.Track> tracks,
    required LirveloThemeTokens tokens,
    required AppStrings strings,
    required Widget? multiSelectBar,
  }) {
    String? coverPath;
    var cacheRevision = 0;
    for (final t in tracks) {
      if (ArtworkThumbnail.isValidCoverFile(t.coverPath)) {
        coverPath = t.coverPath;
        cacheRevision = t.fileModified.toInt();
        break;
      }
    }
    final artistName = tracks
        .map((t) => t.albumArtist ?? t.artist)
        .firstWhere(
          (a) => a != null && a.trim().isNotEmpty,
          orElse: () => strings.unknownArtist,
        )!;
    int? releaseYear;
    for (final t in tracks) {
      final y = t.year?.toInt();
      if (y != null && y > 0) {
        releaseYear = y;
        break;
      }
    }
    final totalMs = tracks.fold<int>(0, (sum, t) => sum + (t.durationMs ?? 0));
    final durationPart = strings.formatTotalDuration(totalMs);

    final currentPlayingId = ref.watch(
      playbackControllerProvider.select(
        (s) => s.value?.currentTrack?.id.toInt(),
      ),
    );
    final isMultiSelecting = _selectedTrackIds.isNotEmpty;
    final appSettings = ref.watch(appSettingsProvider);
    final playback = ref.read(playbackControllerProvider.notifier);

    void onBack() {
      setState(() {
        _selectedAlbumName = null;
        _selectedTrackIds.clear();
      });
      ref
          .read(navigationBackProvider.notifier)
          .setLibraryUiState(albumDetailOpen: false, multiSelectActive: false);
    }

    void onPlayAll() {
      HapticFeedback.lightImpact();
      unawaited(playback.playTrackList(tracks, 0));
    }

    void onShuffleAll() {
      HapticFeedback.lightImpact();
      unawaited(playback.playShuffled(tracks));
    }

    void onMenuAction(String value) {
      if (value == 'add_to_playlist') {
        unawaited(showAddToPlaylistSheet(context, tracks: tracks));
      } else if (value == 'add_favorites') {
        unawaited(_addTracksToFavorites(tracks, strings));
      }
    }

    String formatDuration(int? ms) {
      if (ms == null || ms <= 0) return '';
      final seconds = (ms / 1000).round();
      final mins = seconds ~/ 60;
      final secs = seconds % 60;
      return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
    }

    Widget buildScrollBody(BuildContext scrollContext) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final mediaPadding = MediaQuery.paddingOf(context);
          final leftInset = mediaPadding.left;
          final rightInset = mediaPadding.right;
          final textScaler = MediaQuery.textScalerOf(context);
          final textDirection = Directionality.of(context);
          final textScale = textScaler.scale(14.0) / 14.0;
          final stackActions = textScale >= 1.8 && constraints.maxWidth < 340.0;

          final rowTitleStyle = tokens.textStyleFor(LirveloType.rowTitle);
          final rowArtistStyle = tokens.textStyleFor(LirveloType.metadata);
          final rowNumberStyle = rowArtistStyle.copyWith(
            fontFeatures: kTabularFigures,
            color: tokens.subtextColor,
          );
          final rowHeight = math.max(
            math.max(56.0, appSettings.trackRowHeight),
            _measureSingleLineHeight(
                  rowTitleStyle.copyWith(fontWeight: FontWeight.w600),
                  textScaler,
                  textDirection,
                ) +
                2.0 +
                _measureSingleLineHeight(
                  rowArtistStyle,
                  textScaler,
                  textDirection,
                ) +
                16.0,
          );
          final numberGutterWidth = math.max(
            28.0,
            _measureSingleLineWidth(
                  '${tracks.length}',
                  rowNumberStyle,
                  textScaler,
                  textDirection,
                ) +
                8.0,
          );
          final activeAccentColor = tokens.focusOn(tokens.backgroundColor);
          final activeTitleColor = tokens.foregroundOn(tokens.backgroundColor);

          final subtitleParts = [
            artistName,
            strings.trackCountLabel(tracks.length),
            if (releaseYear != null) '$releaseYear',
            if (durationPart.isNotEmpty) durationPart,
          ].join(' · ');

          final heroHeight = math.min(
            (constraints.maxWidth * 0.82).clamp(220.0, 340.0),
            constraints.maxHeight * 0.48,
          );

          final playButton = FilledButton.icon(
            key: const Key('album_detail_play_button'),
            style: FilledButton.styleFrom(
              backgroundColor: tokens.accentColor,
              foregroundColor: tokens.onAccentColor,
              minimumSize: const Size(0, 48),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(tokens.radiusPill),
              ),
            ),
            onPressed: onPlayAll,
            icon: const Icon(ActionIcons.play, size: 20),
            label: Text(
              strings.playShort,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
            ),
          );

          final shuffleButton = OutlinedButton.icon(
            key: const Key('album_detail_shuffle_button'),
            style: OutlinedButton.styleFrom(
              backgroundColor: tokens.surfaceColor,
              foregroundColor: tokens.textColor,
              minimumSize: const Size(0, 48),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(tokens.radiusPill),
              ),
              side: BorderSide(
                color: tokens.borderColor.withValues(alpha: 0.8),
                width: 1.0,
              ),
            ),
            onPressed: onShuffleAll,
            icon: Icon(ActionIcons.shuffle, size: 18, color: tokens.textColor),
            label: Text(
              strings.shuffleAll,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: tokens.textColor,
              ),
            ),
          );

          final heroSection = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                key: const Key('album_detail_hero_cover'),
                width: constraints.maxWidth,
                height: heroHeight,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ClipRect(
                      child: FittedBox(
                        fit: BoxFit.cover,
                        child: ArtworkThumbnail(
                          coverPath: coverPath,
                          cacheRevision: cacheRevision,
                          sleeveName: albumName,
                          size: math.max(constraints.maxWidth, heroHeight),
                          tokens: tokens,
                          radius: 0,
                          borderWidth: 0,
                          borderColor: Colors.transparent,
                          preserveAspectDecode: true,
                          filterQuality: FilterQuality.medium,
                        ),
                      ),
                    ),
                    // Top scrim for legible overlaid actions
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 0,
                      height: heroHeight * 0.36,
                      child: const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Color(0x73000000), Color(0x00000000)],
                          ),
                        ),
                      ),
                    ),
                    // Smooth fade into surface background
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: heroHeight * 0.58,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            stops: const [0.0, 0.55, 1.0],
                            colors: [
                              tokens.backgroundColor.withValues(alpha: 0.0),
                              tokens.backgroundColor.withValues(alpha: 0.6),
                              tokens.backgroundColor,
                            ],
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      top: (multiSelectBar == null ? mediaPadding.top : 0.0) + 6,
                      left: leftInset + 8,
                      right: rightInset + 8,
                      child: Row(
                        children: [
                          Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.black.withValues(alpha: 0.42),
                            ),
                            child: IconButton(
                              key: const Key('album_detail_back_button'),
                              style: IconButton.styleFrom(
                                minimumSize: const Size.square(48),
                              ),
                              icon: const Icon(
                                Icons.arrow_back_rounded,
                                color: Colors.white,
                              ),
                              tooltip: strings.backToAlbums,
                              onPressed: onBack,
                            ),
                          ),
                          const Spacer(),
                          Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.black.withValues(alpha: 0.42),
                            ),
                            child: PopupMenuButton<String>(
                              key: const Key('album_detail_menu_button'),
                              tooltip: strings.tooltipMore,
                              padding: EdgeInsets.zero,
                              icon: const Icon(
                                ActionIcons.more,
                                color: Colors.white,
                              ),
                              onSelected: onMenuAction,
                              itemBuilder: (_) => [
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
                                      Text(strings.addToFavorites),
                                    ],
                                  ),
                                ),
                                PopupMenuItem(
                                  value: 'add_to_playlist',
                                  child: Row(
                                    children: [
                                      const Icon(
                                        ActionIcons.addToPlaylist,
                                        size: 18,
                                      ),
                                      const SizedBox(width: 8),
                                      Text(strings.addToPlaylist),
                                    ],
                                  ),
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
              Padding(
                padding: EdgeInsets.fromLTRB(
                  leftInset + 16,
                  4,
                  rightInset + 16,
                  14,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      albumName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: tokens.displayStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.5,
                        color: tokens.textColor,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitleParts,
                      key: const Key('album_detail_metadata'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: tokens
                          .textStyleFor(LirveloType.metadata)
                          .copyWith(
                            fontSize: 13,
                            fontFeatures: kTabularFigures,
                          ),
                    ),
                    const SizedBox(height: 16),
                    if (stackActions)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          playButton,
                          const SizedBox(height: 8),
                          shuffleButton,
                        ],
                      )
                    else
                      Row(
                        children: [
                          Expanded(child: playButton),
                          const SizedBox(width: 12),
                          Expanded(child: shuffleButton),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          );

          final hairline = BorderSide(
            color: tokens.borderColor.withValues(alpha: 0.32),
            width: 0.6,
          );

          return CustomScrollView(
            key: const Key('album_detail_scroll_view'),
            controller: _albumDetailScrollController,
            slivers: [
              SliverToBoxAdapter(child: heroSection),
              SliverFixedExtentList.builder(
                itemExtent: rowHeight,
                addAutomaticKeepAlives: false,
                itemCount: tracks.length,
                itemBuilder: (itemContext, index) {
                  final track = tracks[index];
                  final trackId = track.id.toInt();
                  final isSelected = _selectedTrackIds.contains(trackId);
                  final isCurrentPlaying = trackId == currentPlayingId;
                  final trackArtist =
                      (track.artist != null && track.artist!.trim().isNotEmpty)
                      ? track.artist!
                      : strings.unknownArtist;
                  final showArtistSubtitle =
                      trackArtist.toLowerCase() != artistName.toLowerCase();
                  final durationText = formatDuration(track.durationMs);

                  return RepaintBoundary(
                    child: Container(
                      key: ValueKey('album_detail_track_row_$index'),
                      padding: EdgeInsets.fromLTRB(
                        leftInset + 16.0,
                        0,
                        rightInset + 4.0,
                        0,
                      ),
                      decoration: BoxDecoration(
                        border: Border(bottom: hairline),
                        color: isSelected
                            ? tokens.accentColor.withValues(alpha: 0.18)
                            : (isCurrentPlaying
                                  ? tokens.accentColor.withValues(alpha: 0.10)
                                  : Colors.transparent),
                      ),
                      child: Semantics(
                        selected: isSelected || isCurrentPlaying,
                        label: isCurrentPlaying
                            ? '${track.title}, $trackArtist, ${strings.desktopNowPlayingTooltip}'
                            : null,
                        child: InkWell(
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
                              unawaited(playback.playTrackList(tracks, index));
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
                          child: Row(
                            children: [
                              SizedBox(
                                width: numberGutterWidth,
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: isMultiSelecting
                                      ? TrackSelectionBadge(
                                          isSelected: isSelected,
                                          tokens: tokens,
                                        )
                                      : isCurrentPlaying
                                      ? ExcludeSemantics(
                                          child: Icon(
                                            ActionIcons.waveform,
                                            key: ValueKey(
                                              'album_track_playing_indicator_$trackId',
                                            ),
                                            size: 18,
                                            color: activeAccentColor,
                                          ),
                                        )
                                      : Text(
                                          '${index + 1}',
                                          key: ValueKey(
                                            'album_track_number_${index + 1}',
                                          ),
                                          maxLines: 1,
                                          style: rowNumberStyle,
                                        ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      track.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: rowTitleStyle.copyWith(
                                        fontWeight: isCurrentPlaying
                                            ? FontWeight.w700
                                            : FontWeight.w600,
                                        color: isSelected
                                            ? tokens.foregroundOn(
                                                tokens.selectedSurface,
                                              )
                                            : (isCurrentPlaying
                                                  ? activeTitleColor
                                                  : tokens.textColor),
                                      ),
                                    ),
                                    if (showArtistSubtitle) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        trackArtist,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: rowArtistStyle,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              if (tokens.showTrackDuration &&
                                  durationText.isNotEmpty) ...[
                                const SizedBox(width: 8),
                                Text(
                                  durationText,
                                  maxLines: 1,
                                  style: rowNumberStyle,
                                ),
                              ],
                              if (!isMultiSelecting)
                                SizedBox(
                                  width: 48,
                                  height: 48,
                                  child: PopupMenuButton<String>(
                                    key: ValueKey('album_track_menu_$trackId'),
                                    tooltip: strings.tooltipMore,
                                    padding: EdgeInsets.zero,
                                    icon: Icon(
                                      ActionIcons.more,
                                      color: tokens.subtextColor,
                                      size: 20,
                                    ),
                                    onSelected: (val) {
                                      if (!mounted) return;
                                      if (val == 'play_next') {
                                        playback.playNext(track);
                                        LirveloToast.show(
                                          ToastMessage(
                                            content: Text(strings.playNextAdded),
                                          ),
                                        );
                                      } else if (val == 'add_queue') {
                                        playback.addToQueue(track);
                                        LirveloToast.show(
                                          ToastMessage(
                                            content: Text(strings.addedToQueue),
                                          ),
                                        );
                                      } else if (val == 'add_to_playlist') {
                                        unawaited(
                                          showAddToPlaylistSheet(
                                            context,
                                            tracks: [track],
                                          ),
                                        );
                                      } else if (val == 'add_favorites') {
                                        unawaited(
                                          _addTracksToFavorites(
                                            [track],
                                            strings,
                                          ),
                                        );
                                      } else if (val == 'edit_metadata') {
                                        showMotionDialog<void>(
                                          context: context,
                                          builder: (_) => MetadataEditorDialog(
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
                                              ActionIcons.addToPlaylist,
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
                                              ActionIcons.favoriteOn,
                                              size: 18,
                                              color:
                                                  tokens.secondaryAccentColor,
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
                                            Text(strings.editMetadataTitle),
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
                  );
                },
              ),
              SliverToBoxAdapter(
                child: SizedBox(
                  height: AndroidBottomChromeMetrics.clearanceOf(
                    scrollContext,
                    fallback: 16,
                  ),
                ),
              ),
            ],
          );
        },
      );
    }

    return ColoredBox(
      key: const Key('library_album_detail_view'),
      color: tokens.backgroundColor,
      child: multiSelectBar != null
          ? Column(
              children: [
                SafeArea(bottom: false, child: multiSelectBar),
                Expanded(
                  child: MediaQuery.removePadding(
                    context: context,
                    removeTop: true,
                    child: Builder(builder: buildScrollBody),
                  ),
                ),
              ],
            )
          : Builder(builder: buildScrollBody),
    );
  }

  Widget _buildArtistDetailView({
    required String artistName,
    required List<rust.Track> tracks,
    required List<String> covers,
    required int albumsCount,
    required String subtitle,
    required String initial,
    required LirveloThemeTokens tokens,
    required AppStrings strings,
  }) {
    final albumMap = <String, List<rust.Track>>{};
    for (final t in tracks) {
      final name = (t.album ?? '').trim();
      if (name.isEmpty) continue;
      albumMap.putIfAbsent(name, () => []).add(t);
    }
    final albumEntries = albumMap.entries.toList(growable: false);
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final albumTitleStyle = tokens.textStyleFor(LirveloType.rowTitle);
    final albumMetaStyle = tokens.textStyleFor(LirveloType.metadata);
    final albumCardHeight =
        128.0 +
        8.0 +
        _measureSingleLineHeight(albumTitleStyle, textScaler, textDirection) +
        4.0 +
        _measureSingleLineHeight(albumMetaStyle, textScaler, textDirection) +
        4.0;
    final appSettings = ref.watch(appSettingsProvider);
    final rowHeight = math.max(
      math.max(56.0, appSettings.trackRowHeight),
      _measureSingleLineHeight(albumTitleStyle, textScaler, textDirection) +
          2.0 +
          _measureSingleLineHeight(albumMetaStyle, textScaler, textDirection) +
          16.0,
    );
    final currentPlayingId = ref.watch(
      playbackControllerProvider.select(
        (s) => s.value?.currentTrack?.id.toInt(),
      ),
    );
    final isMultiSelecting = _selectedTrackIds.isNotEmpty;
    final playback = ref.read(playbackControllerProvider.notifier);

    return CustomScrollView(
      key: const Key('library_artist_detail_view'),
      controller: _artistDetailScrollController,
      slivers: [
        SliverToBoxAdapter(
          child: Container(
            margin: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: tokens.surfaceColor,
              borderRadius: BorderRadius.circular(tokens.radiusMd),
              border: Border.all(
                color: tokens.borderColor.withValues(alpha: 0.7),
                width: 0.75,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    IconButton(
                      key: const Key('artist_detail_back_btn'),
                      style: IconButton.styleFrom(
                        minimumSize: const Size.square(48),
                      ),
                      icon: Icon(
                        Icons.arrow_back_rounded,
                        color: tokens.textColor,
                      ),
                      tooltip: strings.backToArtists,
                      onPressed: () {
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
                    ),
                    const SizedBox(width: 4),
                    if (covers.isNotEmpty)
                      PlaylistArtworkCollage(
                        coverPaths: covers,
                        size: 56,
                        tokens: tokens,
                        radius: tokens.radiusSm,
                      )
                    else
                      Container(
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
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            artistName,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: tokens.displayStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                              color: tokens.textColor,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            subtitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: tokens
                                .textStyleFor(LirveloType.metadata)
                                .copyWith(fontFeatures: kTabularFigures),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      style: IconButton.styleFrom(
                        minimumSize: const Size.square(48),
                      ),
                      icon: Icon(
                        ActionIcons.favoriteOn,
                        color: tokens.secondaryAccentColor,
                        size: 20,
                      ),
                      tooltip: strings.addToFavorites,
                      onPressed: () => _addTracksToFavorites(tracks, strings),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: tokens.accentColor,
                        foregroundColor: tokens.onAccentColor,
                        minimumSize: const Size(0, 44),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                      ),
                      onPressed: () {
                        HapticFeedback.lightImpact();
                        unawaited(playback.playTrackList(tracks, 0));
                      },
                      icon: const Icon(ActionIcons.play, size: 17),
                      label: Text(
                        strings.playAll,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 44),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        side: BorderSide(
                          color: tokens.borderColor.withValues(alpha: 0.75),
                          width: 0.75,
                        ),
                      ),
                      onPressed: () {
                        HapticFeedback.lightImpact();
                        unawaited(playback.playShuffled(tracks));
                      },
                      icon: Icon(
                        ActionIcons.shuffle,
                        size: 16,
                        color: tokens.accentColor,
                      ),
                      label: Text(
                        strings.shuffleAll,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: tokens.textColor),
                      ),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 44),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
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
                        ActionIcons.addToPlaylist,
                        size: 17,
                        color: tokens.accentColor,
                      ),
                      label: Text(
                        strings.addToPlaylist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: tokens.textColor),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (albumEntries.isNotEmpty)
          SliverToBoxAdapter(
            key: const Key('artist_detail_albums_section'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                  child: Row(
                    children: [
                      Text(
                        strings.subTabAlbums,
                        style: tokens
                            .textStyleFor(LirveloType.rowTitle)
                            .copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '$albumsCount',
                        style: tokens
                            .textStyleFor(LirveloType.metadata)
                            .copyWith(fontFeatures: kTabularFigures),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  height: albumCardHeight,
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    scrollDirection: Axis.horizontal,
                    itemCount: albumEntries.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 12),
                    itemBuilder: (_, idx) {
                      final entry = albumEntries[idx];
                      final albumTracks = entry.value;
                      String? coverPath;
                      var cacheRevision = 0;
                      for (final t in albumTracks) {
                        if (ArtworkThumbnail.isValidCoverFile(t.coverPath)) {
                          coverPath = t.coverPath;
                          cacheRevision = t.fileModified.toInt();
                          break;
                        }
                      }
                      return SizedBox(
                        width: 128,
                        child: InkWell(
                          key: ValueKey('artist_detail_album_${entry.key}'),
                          borderRadius: BorderRadius.circular(tokens.radiusMd),
                          onTap: () {
                            setState(() {
                              _selectedAlbumName = entry.key;
                              _selectedArtistName = null;
                              _selectedTrackIds.clear();
                            });
                            if (_tabController.index != 1) {
                              _suppressSubTabHistory = true;
                              _lastSubTabIndex = 1;
                              _tabController.animateTo(
                                1,
                                duration: Duration.zero,
                              );
                            }
                            unawaited(ref.read(libraryProvider.notifier).setTab(1));
                            ref
                                .read(navigationBackProvider.notifier)
                                .setLibraryUiState(
                                  albumDetailOpen: true,
                                  artistDetailOpen: false,
                                  multiSelectActive: false,
                                );
                          },
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              ArtworkThumbnail(
                                coverPath: coverPath,
                                cacheRevision: cacheRevision,
                                sleeveName: entry.key,
                                size: 128,
                                tokens: tokens,
                                radius: tokens.radiusMd,
                                borderColor: Colors.transparent,
                                borderWidth: 0,
                                cacheWidth: 256,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                entry.key,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: albumTitleStyle,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                strings.trackCountLabel(albumTracks.length),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: albumMetaStyle.copyWith(
                                  fontFeatures: kTabularFigures,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        SliverToBoxAdapter(
          key: const Key('artist_detail_tracks_section'),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
            child: Row(
              children: [
                Text(
                  strings.subTabTracks,
                  style: tokens
                      .textStyleFor(LirveloType.rowTitle)
                      .copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: 8),
                Text(
                  '${tracks.length}',
                  style: tokens
                      .textStyleFor(LirveloType.metadata)
                      .copyWith(fontFeatures: kTabularFigures),
                ),
              ],
            ),
          ),
        ),
        SliverFixedExtentList.builder(
          itemExtent: rowHeight,
          addAutomaticKeepAlives: false,
          itemCount: tracks.length,
          itemBuilder: (_, index) {
            final track = tracks[index];
            final trackId = track.id.toInt();
            final isSelected = _selectedTrackIds.contains(trackId);
            final isCurrent = trackId == currentPlayingId;
            return RepaintBoundary(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: InkWell(
                  borderRadius: BorderRadius.circular(tokens.radiusMd),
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
                            multiSelectActive: _selectedTrackIds.isNotEmpty,
                          );
                    } else {
                      unawaited(playback.playTrackList(tracks, index));
                    }
                  },
                  onLongPress: () {
                    HapticFeedback.selectionClick();
                    setState(() => _selectedTrackIds.add(trackId));
                    ref
                        .read(navigationBackProvider.notifier)
                        .setLibraryUiState(multiSelectActive: true);
                  },
                  child: Ink(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(tokens.radiusMd),
                      color: isSelected
                          ? tokens.accentColor.withValues(alpha: 0.18)
                          : (isCurrent
                                ? tokens.accentColor.withValues(alpha: 0.10)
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
                          coverPath: track.coverPath,
                          cacheRevision: track.fileModified.toInt(),
                          sleeveName: ArtworkThumbnail.sleeveFor(
                            track.album,
                            track.title,
                          ),
                          size: 42,
                          tokens: tokens,
                          radius: tokens.radiusSm,
                          cacheWidth: 160,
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
                                style: albumTitleStyle.copyWith(
                                  fontWeight: isCurrent
                                      ? FontWeight.w700
                                      : FontWeight.w600,
                                  color: (isSelected || isCurrent)
                                      ? tokens.foregroundOn(
                                          tokens.backgroundColor,
                                        )
                                      : tokens.textColor,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                (track.album?.trim().isNotEmpty == true)
                                    ? track.album!
                                    : strings.unknownAlbum,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: albumMetaStyle,
                              ),
                            ],
                          ),
                        ),
                        if (!isMultiSelecting)
                          SizedBox(
                            width: 48,
                            height: 48,
                            child: PopupMenuButton<String>(
                              tooltip: strings.tooltipMore,
                              padding: EdgeInsets.zero,
                              icon: Icon(
                                ActionIcons.more,
                                color: tokens.subtextColor,
                                size: 20,
                              ),
                              onSelected: (val) {
                                if (!mounted) return;
                                if (val == 'play_next') {
                                  playback.playNext(track);
                                } else if (val == 'add_queue') {
                                  playback.addToQueue(track);
                                } else if (val == 'add_to_playlist') {
                                  unawaited(
                                    showAddToPlaylistSheet(
                                      context,
                                      tracks: [track],
                                    ),
                                  );
                                } else if (val == 'add_favorites') {
                                  unawaited(
                                    _addTracksToFavorites([track], strings),
                                  );
                                }
                              },
                              itemBuilder: (_) => [
                                PopupMenuItem(
                                  value: 'play_next',
                                  child: Text(strings.playNext),
                                ),
                                PopupMenuItem(
                                  value: 'add_queue',
                                  child: Text(strings.addToQueue),
                                ),
                                PopupMenuItem(
                                  value: 'add_to_playlist',
                                  child: Text(strings.addToPlaylist),
                                ),
                                PopupMenuItem(
                                  value: 'add_favorites',
                                  child: Text(strings.addToFavorites),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        SliverToBoxAdapter(
          child: SizedBox(
            height: AndroidBottomChromeMetrics.clearanceOf(
              context,
              fallback: 16,
            ),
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

  final normQuery = _foldTurkish(query.trim());
  final segmentsByPath = <String, List<String>>{};
  final baseRelByPath = <String, String>{};
  final rawNameByPath = <String, String>{};
  final baseRelCounts = <String, int>{};

  for (final folderPath in map.keys) {
    final segments = folderPath
        .split(RegExp(r'[/\\]'))
        .where((s) => s.isNotEmpty)
        .toList();
    segmentsByPath[folderPath] = segments;
    final folderName = segments.isNotEmpty ? segments.last : 'Music';
    rawNameByPath[folderPath] = folderName;

    String rel;
    final musicIdx = segments.indexWhere((s) => s == 'Music');
    final downloadIdx = segments.indexWhere((s) => s == 'Download');
    if (musicIdx >= 0) {
      rel = segments.sublist(musicIdx).join('/');
    } else if (downloadIdx >= 0) {
      rel = segments.sublist(downloadIdx).join('/');
    } else if (segments.length > 2) {
      rel = segments.sublist(segments.length - 2).join('/');
    } else {
      rel = segments.isNotEmpty ? segments.join('/') : folderPath;
    }
    baseRelByPath[folderPath] = rel;
    baseRelCounts[rel] = (baseRelCounts[rel] ?? 0) + 1;
  }

  final folders = <FolderGroup>[];
  for (final entry in map.entries) {
    final folderPath = entry.key;
    final folderName = rawNameByPath[folderPath]!;
    final baseRel = baseRelByPath[folderPath]!;
    final segments = segmentsByPath[folderPath]!;
    final relativePath = (baseRelCounts[baseRel] ?? 0) > 1
        ? segments.join('/')
        : baseRel;
    final folderTracks = entry.value;

    if (normQuery.isNotEmpty) {
      final matchesName =
          _foldTurkish(folderName).contains(normQuery) ||
          _foldTurkish(relativePath).contains(normQuery) ||
          _foldTurkish(folderPath).contains(normQuery);
      final matchingTracks = folderTracks
          .where(
            (t) =>
                _foldTurkish(t.title).contains(normQuery) ||
                _foldTurkish(t.artist ?? '').contains(normQuery) ||
                _foldTurkish(t.album ?? '').contains(normQuery),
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

  folders.sort((a, b) {
    final byName = _foldTurkish(a.name).compareTo(_foldTurkish(b.name));
    if (byName != 0) return byName;
    return _foldTurkish(a.path).compareTo(_foldTurkish(b.path));
  });
  return folders;
}

class _LibraryTabKeepAlive extends StatefulWidget {
  const _LibraryTabKeepAlive({required this.child});

  final Widget child;

  @override
  State<_LibraryTabKeepAlive> createState() => _LibraryTabKeepAliveState();
}

class _LibraryTabKeepAliveState extends State<_LibraryTabKeepAlive>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

class _AndroidAlbumGridTile extends StatefulWidget {
  const _AndroidAlbumGridTile({
    required this.albumName,
    required this.artistName,
    required this.trackCountLabel,
    required this.playingLabel,
    required this.coverPath,
    required this.cacheRevision,
    required this.coverSide,
    required this.tokens,
    required this.titleStyle,
    required this.artistStyle,
    required this.isPlaying,
    required this.isSelected,
    required this.onTap,
    required this.onLongPress,
  });

  final String albumName;
  final String artistName;
  final String trackCountLabel;
  final String playingLabel;
  final String? coverPath;
  final int cacheRevision;
  final double coverSide;
  final LirveloThemeTokens tokens;
  final TextStyle titleStyle;
  final TextStyle artistStyle;
  final bool isPlaying;
  final bool isSelected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  State<_AndroidAlbumGridTile> createState() => _AndroidAlbumGridTileState();
}

class _AndroidAlbumGridTileState extends State<_AndroidAlbumGridTile> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final tokens = widget.tokens;
    final focusColor = tokens.focusOn(tokens.backgroundColor);
    final activeTitleColor = tokens.foregroundOn(tokens.backgroundColor);
    final coverRadius = BorderRadius.circular(tokens.radiusMd);
    final cacheWidth = (widget.coverSide * MediaQuery.devicePixelRatioOf(context))
        .ceil()
        .clamp(240, 512);
    final semanticLabel = [
      widget.albumName,
      widget.artistName,
      widget.trackCountLabel,
      if (widget.isPlaying) widget.playingLabel,
    ].join(', ');

    return Semantics(
      button: true,
      selected: widget.isSelected || widget.isPlaying,
      label: semanticLabel,
      child: DecoratedBox(
        key: ValueKey('library_album_focus_${widget.albumName}'),
        position: DecorationPosition.foreground,
        decoration: _focused
            ? BoxDecoration(
                borderRadius: coverRadius,
                border: Border.all(color: focusColor, width: 2),
              )
            : const BoxDecoration(),
        child: Material(
          color: Colors.transparent,
          borderRadius: coverRadius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            borderRadius: coverRadius,
            focusColor: tokens.interactiveSurface,
            onFocusChange: (focused) {
              if (_focused != focused) setState(() => _focused = focused);
            },
            onTap: widget.onTap,
            onLongPress: widget.onLongPress,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox.square(
                  key: ValueKey('library_album_cover_${widget.albumName}'),
                  dimension: widget.coverSide,
                  child: DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: widget.isPlaying
                        ? BoxDecoration(
                            borderRadius: coverRadius,
                            border: Border.all(
                              color: focusColor.withValues(alpha: 0.75),
                              width: 1.5,
                            ),
                          )
                        : const BoxDecoration(),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ArtworkThumbnail(
                          coverPath: widget.coverPath,
                          cacheRevision: widget.cacheRevision,
                          sleeveName: widget.albumName,
                          size: widget.coverSide,
                          tokens: tokens,
                          radius: tokens.radiusMd,
                          borderColor: Colors.transparent,
                          borderWidth: 0,
                          cacheWidth: cacheWidth,
                        ),
                        if (widget.isSelected)
                          Positioned(
                            top: 8,
                            right: 8,
                            child: ExcludeSemantics(
                              child: Container(
                                width: 24,
                                height: 24,
                                decoration: BoxDecoration(
                                  color: tokens.accentColor,
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  Icons.check_rounded,
                                  size: 16,
                                  color: tokens.foregroundOn(
                                    tokens.accentColor,
                                    preferred: tokens.onAccentColor,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    if (widget.isPlaying)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: ExcludeSemantics(
                          child: Icon(
                            ActionIcons.waveform,
                            key: ValueKey(
                              'library_album_playing_${widget.albumName}',
                            ),
                            size: 14,
                            color: focusColor,
                          ),
                        ),
                      ),
                    Expanded(
                      child: Text(
                        widget.albumName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: widget.titleStyle.copyWith(
                          fontWeight: FontWeight.w700,
                          color: widget.isPlaying
                              ? activeTitleColor
                              : tokens.textColor,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  widget.artistName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: widget.artistStyle,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
