import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/library/library_refresh.dart';
import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:lirvelo/src/rust/frb_generated.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/components/multi_select_action_bar.dart';
import 'package:lirvelo/ui/library/library_tab.dart';
import 'package:lirvelo/ui/navigation/navigation_back_controller.dart';
import 'package:lirvelo/ui/playlists/playlists_tab.dart';

class _StubLibraryController extends LibraryController {
  _StubLibraryController(this._initial);
  final LibraryState _initial;

  @override
  Future<LibraryState> build() async => _initial;

  @override
  Future<void> scan() async {}

  @override
  Future<void> requestPermission() async {}
}

class _CountingFilter extends LibraryFilterState {
  int checks = 0;

  @override
  bool isTrackAllowed(rust.Track track) {
    checks++;
    return super.isTrackAllowed(track);
  }
}

class _TestFilterController extends LibraryFilterController {
  _TestFilterController(this.initial);
  final _CountingFilter initial;

  @override
  LibraryFilterState build() => initial;

  void replace(_CountingFilter filter) => state = filter;
}

class _SpyPlaybackController extends PlaybackController {
  final List<List<rust.Track>> addedQueues = [];

  @override
  Future<PlaybackStateData> build() async => const PlaybackStateData();

  @override
  Future<void> addAllToQueue(List<rust.Track> tracks) async {
    addedQueues.add(tracks);
  }
}

class _PlaylistEntriesApi implements RustLibApi {
  _PlaylistEntriesApi(this.entries);
  final List<rust_pl.PlaylistEntry> entries;
  List<int>? removedIds;
  List<rust_pl.Playlist> playlists = [];
  List<rust.Track> favorites = [];
  final summaryReads = <int>[];
  int batchReads = 0;
  int favoriteReads = 0;

  @override
  Future<int> crateApiPlaylistsRemovePlaylistEntries({
    required String dbPath,
    required PlatformInt64 playlistId,
    required Int64List entryIds,
  }) async {
    final ids = entryIds.map((id) => id.toInt()).toSet();
    removedIds = ids.toList();
    final before = entries.length;
    entries.removeWhere((entry) => ids.contains(entry.entryId));
    return before - entries.length;
  }

  @override
  Future<List<rust_pl.PlaylistEntry>> crateApiPlaylistsGetPlaylistEntries({
    required String dbPath,
    required PlatformInt64 playlistId,
  }) async => List.of(entries);

  @override
  Future<List<rust_pl.Playlist>> crateApiPlaylistsListPlaylists({
    required String dbPath,
  }) async => playlists;

  @override
  Future<List<rust_pl.PlaylistSummary>> crateApiPlaylistsListPlaylistSummaries({
    required String dbPath,
    required Int64List selectedTrackIds,
  }) async {
    batchReads++;
    return [
      for (final playlist in playlists)
        rust_pl.PlaylistSummary(
          playlist: playlist,
          coverPaths: const [],
          totalDurationMs: 180000,
          matchingTrackIds: Int64List.fromList(const []),
        ),
    ];
  }

  @override
  Future<List<rust.Track>> crateApiPlaylistsGetPlaylistTracks({
    required String dbPath,
    required PlatformInt64 playlistId,
  }) async {
    summaryReads.add(playlistId);
    return entries.map((entry) => entry.track).toList();
  }

  @override
  Future<List<rust.Track>> crateApiLibraryListFavoriteTracks({
    required String dbPath,
  }) async {
    favoriteReads++;
    return favorites;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

rust.Track _track(
  int id,
  String title, {
  String artist = 'Artist A',
  String album = 'Album A',
}) => rust.Track(
  id: id,
  path: '/music/FolderA/$title.flac',
  title: title,
  artist: artist,
  album: album,
  durationMs: 180000,
  format: 'FLAC',
  fileModified: 1000,
  addedAt: 1000,
  playCount: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final api = _PlaylistEntriesApi([]);
  setUpAll(() => RustLib.initMock(api: api));
  setUp(() {
    api.entries.clear();
    api.playlists = [];
    api.favorites = [];
    api.summaryReads.clear();
    api.batchReads = 0;
    api.favoriteReads = 0;
    api.removedIds = null;
  });
  tearDownAll(RustLib.dispose);

  for (final size in [1000, 10000, 15000]) {
    testWidgets('library caches $size tracks and defers hidden work', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final first = _CountingFilter();
      final replacement = _CountingFilter();
      final filter = _TestFilterController(first);
      final container = ProviderContainer(
        overrides: [
          playbackControllerProvider.overrideWith(_SpyPlaybackController.new),
          libraryFilterProvider.overrideWith(() => filter),
          libraryProvider.overrideWith(
            () => _StubLibraryController(
              LibraryState(
                permission: 'granted',
                tracks: [
                  _track(41, 'Cached library track'),
                  for (var i = 1; i < size; i++)
                    _track(41 + i, 'Synthetic track $i'),
                ],
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      Future<void> show(bool visible) async {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: Consumer(
              builder: (_, ref, _) {
                final theme = ref.watch(themeControllerProvider);
                return MaterialApp(
                  theme: theme.toThemeDataFor(Brightness.dark),
                  home: Scaffold(
                    body: TickerMode(
                      enabled: visible,
                      child: const LibraryTab(),
                    ),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await show(true);
      expect(first.checks, size);
      await tester.longPress(find.text('Cached library track'));
      await tester.pumpAndSettle();
      expect(find.byType(MultiSelectActionBar), findsOneWidget);
      expect(first.checks, size);

      await show(false);
      filter.replace(replacement);
      await tester.pumpAndSettle();
      expect(replacement.checks, 0);

      await show(true);
      expect(replacement.checks, size);
      expect(find.byType(MultiSelectActionBar), findsOneWidget);
    });
  }

  for (final playlist in [false, true]) {
    testWidgets(
      '${playlist ? 'Playlist' : 'Library'} selected rows follow Corner Style',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(420, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final track = _track(41, 'Selected Corner Track');
        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(_SpyPlaybackController.new),
            libraryProvider.overrideWith(
              () => _StubLibraryController(
                LibraryState(permission: 'granted', tracks: [track]),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: Consumer(
              builder: (_, ref, _) {
                final theme = ref.watch(themeControllerProvider);
                return MaterialApp(
                  themeAnimationDuration: Duration.zero,
                  theme: theme.toThemeDataFor(Brightness.dark),
                  home: Scaffold(
                    body: playlist
                        ? PlaylistsTab(
                            initialDetailTitle: 'Corner playlist',
                            initialDetailTracks: [track],
                          )
                        : const LibraryTab(),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        final label = find.text(track.title);
        expect(label, findsOneWidget);
        await tester.longPress(label);
        await tester.pumpAndSettle();
        final radii = <double>[];
        for (final style in LirveloCornerStyle.values) {
          await container
              .read(themeControllerProvider.notifier)
              .setCornerStyle(style);
          await tester.pumpAndSettle();
          final surface = find
              .ancestor(of: label, matching: find.byType(Ink))
              .first;
          final decoration =
              tester.widget<Ink>(surface).decoration! as BoxDecoration;
          final tokens = LirveloThemeTokens.of(tester.element(surface));
          final radius = BorderRadius.circular(tokens.radiusMd);
          expect(decoration.borderRadius, radius);
          expect(
            decoration.color,
            tokens.accentColor.withValues(alpha: playlist ? .16 : .18),
          );
          final splash = find
              .ancestor(of: surface, matching: find.byType(InkWell))
              .first;
          expect(tester.widget<InkWell>(splash).borderRadius, radius);
          expect(
            find.ancestor(
              of: surface,
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Material &&
                    widget.borderRadius == radius &&
                    widget.clipBehavior == Clip.antiAlias,
              ),
            ),
            findsOneWidget,
          );
          expect(tester.getTopLeft(surface).dx, greaterThan(0));
          radii.add(tokens.radiusMd);
        }
        expect(radii.toSet(), hasLength(3));
      },
    );
  }

  testWidgets(
    'backup refresh loads 100 playlist summaries in one batch with favorites',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final track = _track(10, 'Restored favorite');
      api.entries.add(rust_pl.PlaylistEntry(entryId: 100, track: track));
      final container = ProviderContainer(
        overrides: [
          playbackControllerProvider.overrideWith(_SpyPlaybackController.new),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: const Scaffold(
              body: PlaylistsTab(
                initialDbPath: ':memory:',
                initialPlaylists: [],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Restored Mix'), findsNothing);
      api.playlists = List.generate(
        100,
        (index) => rust_pl.Playlist(
          id: index + 1,
          name: index == 0 ? 'Restored Mix' : 'Mix $index',
          createdAt: 0,
          updatedAt: 0,
          trackCount: 1,
        ),
      );
      api.favorites = [track];

      container.read(libraryRefreshProvider.notifier).backupRestored();
      await tester.pumpAndSettle();
      expect(api.batchReads, 1);
      expect(api.favoriteReads, 1);
      expect(api.summaryReads, isEmpty);
      if (const bool.fromEnvironment('LIRVELO_HOST_PERF')) {
        debugPrint(
          'bridge_fake playlists=100 summary=${api.batchReads} '
          'favorites=${api.favoriteReads} detail=${api.summaryReads.length}',
        );
      }
      await tester.tap(find.byKey(const Key('playlists_overview_sort_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('playlists_overview_sort_recent')));
      await tester.pumpAndSettle();
      expect(find.text('Restored Mix'), findsOneWidget);
      final favorites = find.byKey(const Key('playlists_favorites_card'));
      final count = container.read(stringsProvider).trackCountLabel(1);
      expect(
        find.descendant(of: favorites, matching: find.text(count)),
        findsOneWidget,
      );
    },
  );

  testWidgets('playlist detail removes only the selected duplicate entry', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final track = _track(10, 'Repeated track');
    final entries = [
      rust_pl.PlaylistEntry(entryId: 101, track: track),
      rust_pl.PlaylistEntry(entryId: 102, track: track),
    ];
    api.entries.addAll(entries);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playbackControllerProvider.overrideWith(_SpyPlaybackController.new),
        ],
        child: MaterialApp(
          theme: LirveloThemePalette.wada255.dark.toThemeData(),
          home: Scaffold(
            body: PlaylistsTab(
              initialDbPath: ':memory:',
              initialDetailTitle: 'Duplicates',
              initialActiveUserPlaylistId: 42,
              initialDetailEntries: entries,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final first = find.byKey(const ValueKey('pl_entry_101'));
    final second = find.byKey(const ValueKey('pl_entry_102'));
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    expect(find.text('Repeated track'), findsNWidgets(2));
    await tester.tap(find.byKey(const Key('playlist_detail_more_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('playlist_menu_select_tracks')));
    await tester.pumpAndSettle();
    await tester.tap(first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('multiselect_remove_playlist_btn')));
    await tester.pumpAndSettle();

    expect(api.removedIds, [101]);
    expect(first, findsNothing);
    expect(second, findsOneWidget);
  });

  group('Sprint 1D Universal Multi-Select & Batch Actions', () {
    testWidgets(
      'MultiSelectActionBar renders conditional actions and fires callbacks',
      (tester) async {
        var cleared = false;
        var toggledAll = false;
        var favCalled = false;
        var queueCalled = false;
        var playlistCalled = false;
        var removedCalled = false;

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: Scaffold(
                body: MultiSelectActionBar(
                  selectedCount: 2,
                  totalCount: 5,
                  onClear: () => cleared = true,
                  onToggleSelectAll: () => toggledAll = true,
                  onAddToFavorites: () => favCalled = true,
                  onAddToQueue: () => queueCalled = true,
                  onAddToPlaylist: () => playlistCalled = true,
                  onRemoveFromPlaylist: () => removedCalled = true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('multiselect_clear_btn')));
        await tester.tap(find.byKey(const Key('multiselect_select_all_btn')));
        await tester.tap(find.byKey(const Key('multiselect_fav_btn')));
        await tester.tap(find.byKey(const Key('multiselect_queue_btn')));
        await tester.tap(
          find.byKey(const Key('library_multiselect_add_playlist_btn')),
        );
        await tester.tap(
          find.byKey(const Key('multiselect_remove_playlist_btn')),
        );

        expect(cleared, isTrue);
        expect(toggledAll, isTrue);
        expect(favCalled, isTrue);
        expect(queueCalled, isTrue);
        expect(playlistCalled, isTrue);
        expect(removedCalled, isTrue);

        // Without onRemoveFromPlaylist, remove button is hidden
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: Scaffold(
                body: MultiSelectActionBar(
                  selectedCount: 1,
                  totalCount: 1,
                  onClear: () {},
                  onToggleSelectAll: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('multiselect_remove_playlist_btn')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'LibraryTab long-press multi-select works in Album Detail and batch adds to queue',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final tracks = [
          _track(1, 'Song One', artist: 'Miles', album: 'Kind of Blue'),
          _track(2, 'Song Two', artist: 'Miles', album: 'Kind of Blue'),
        ];
        final spyPlayback = _SpyPlaybackController();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(
                () => _StubLibraryController(
                  LibraryState(permission: 'granted', tracks: tracks),
                ),
              ),
              playbackControllerProvider.overrideWith(() => spyPlayback),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: const Scaffold(body: LibraryTab()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Switch to Albums tab and open Kind of Blue
        await tester.tap(find.byType(Tab).at(1));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Kind of Blue'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('library_album_detail_view')),
          findsOneWidget,
        );

        // Long-press Song One to enter multi-select inside Album Detail
        await tester.longPress(find.text('Song One'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('multi_select_action_bar')),
          findsOneWidget,
        );

        // Tap Song Two to select both
        await tester.tap(find.text('Song Two'));
        await tester.pumpAndSettle();

        // Batch Add to Queue
        await tester.tap(find.byKey(const Key('multiselect_queue_btn')));
        await tester.pumpAndSettle();
        expect(spyPlayback.addedQueues.length, 1);
        expect(spyPlayback.addedQueues.first.length, 2);
        expect(find.byKey(const Key('multi_select_action_bar')), findsNothing);
      },
    );

    test('NavigationBackController clears playlistMultiSelectActive before closing playlist detail', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final ctrl = container.read(navigationBackProvider.notifier);
      ctrl.selectTab(1);
      ctrl.setPlaylistDetailOpen(true);
      ctrl.setPlaylistMultiSelectActive(true);

      expect(container.read(navigationBackProvider).canPopApp, isFalse);

      ctrl.handleBackPress();
      var state = container.read(navigationBackProvider);
      expect(state.playlistMultiSelectActive, isFalse);
      expect(state.playlistDetailOpen, isTrue);
      expect(state.lastBackAction, 'close_playlist_multiselect');

      ctrl.handleBackPress();
      state = container.read(navigationBackProvider);
      expect(state.playlistDetailOpen, isFalse);
      expect(state.lastBackAction, 'close_playlist_detail');
    });

    testWidgets(
      'PlaylistsTab detail view supports long-press multi-select with Remove from Playlist action',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final tracks = [_track(10, 'Track Alpha'), _track(11, 'Track Beta')];
        final spyPlayback = _SpyPlaybackController();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              playbackControllerProvider.overrideWith(() => spyPlayback),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: Scaffold(
                body: PlaylistsTab(
                  initialDetailTitle: 'Roadtrip',
                  initialActiveUserPlaylistId: 42,
                  initialDetailTracks: tracks,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('playlist_detail_more_btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('playlist_menu_select_tracks')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Track Alpha'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('multi_select_action_bar')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('multiselect_remove_playlist_btn')),
          findsOneWidget,
        );

        // Tap Track Beta to select both and add to queue
        await tester.tap(find.text('Track Beta'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('multiselect_queue_btn')));
        await tester.pumpAndSettle();

        expect(spyPlayback.addedQueues.length, 1);
        expect(spyPlayback.addedQueues.first.length, 2);
        expect(find.byKey(const Key('multi_select_action_bar')), findsNothing);
      },
    );
  });
}
