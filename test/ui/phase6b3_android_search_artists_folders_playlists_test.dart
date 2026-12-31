import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/library/playlist_cover_service.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:lirvelo/src/rust/frb_generated.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/playlist_artwork_collage.dart';
import 'package:lirvelo/ui/library/library_tab.dart';
import 'package:lirvelo/ui/playlists/playlists_tab.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubLibraryController extends LibraryController {
  _StubLibraryController(this._initial);
  final LibraryState _initial;
  final List<String> queries = [];

  @override
  Future<LibraryState> build() async => _initial;

  @override
  Future<void> scan() async {}

  @override
  Future<void> requestPermission() async {}

  @override
  Future<void> search(String query, {bool force = false}) async {
    queries.add(query);
    final q = query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _initial.tracks
        : _initial.tracks
              .where(
                (t) =>
                    t.title.toLowerCase().contains(q) ||
                    (t.artist?.toLowerCase().contains(q) ?? false) ||
                    (t.album?.toLowerCase().contains(q) ?? false),
              )
              .toList();
    state = AsyncData(_initial.copyWith(query: query, tracks: filtered));
  }
}

class _RaceLibraryController extends LibraryController {
  _RaceLibraryController(this._initial, this._completers);
  final LibraryState _initial;
  final Map<String, Completer<LibraryState>> _completers;

  @override
  Future<LibraryState> build() async => _initial;

  @override
  Future<LibraryState> loadFromDatabase(LibraryState current) =>
      _completers[current.query]!.future;
}

class _StubPlaybackController extends PlaybackController {
  @override
  Future<PlaybackStateData> build() async => const PlaybackStateData();
}

class _FakePlaylistCovers extends PlaylistCoversController {
  _FakePlaylistCovers(this._initial);
  final PlaylistCoversState _initial;

  @override
  PlaylistCoversState build() => _initial;

  void setCoverForTest(int playlistId, String path) {
    final nextCovers = Map<int, String>.from(state.customCovers)
      ..[playlistId] = path;
    final nextRevs = Map<int, int>.from(state.revisions)
      ..[playlistId] = (state.revisions[playlistId] ?? 0) + 1;
    state = PlaylistCoversState(customCovers: nextCovers, revisions: nextRevs);
  }
}

class _MockPlaylistsApi implements RustLibApi {
  @override
  Future<int> crateApiPlaylistsRemovePlaylistEntries({
    required String dbPath,
    required PlatformInt64 playlistId,
    required Int64List entryIds,
  }) async => entryIds.length;

  @override
  Future<List<rust_pl.PlaylistSummary>> crateApiPlaylistsListPlaylistSummaries({
    required String dbPath,
    required Int64List selectedTrackIds,
  }) async => const [];

  @override
  Future<List<rust.Track>> crateApiLibraryListFavoriteTracks({
    required String dbPath,
  }) async => const [];

  @override
  Future<List<rust_pl.PlaylistEntry>> crateApiPlaylistsGetPlaylistEntries({
    required String dbPath,
    required PlatformInt64 playlistId,
  }) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

rust.Track _track({
  required int id,
  required String title,
  String artist = 'Artist A',
  String album = 'Album A',
  String path = '/storage/emulated/0/Music/Rock/track.flac',
  String? coverPath,
}) => rust.Track(
  id: id,
  path: path,
  title: title,
  artist: artist,
  album: album,
  coverPath: coverPath,
  durationMs: 180000,
  format: 'FLAC',
  fileModified: 1000,
  addedAt: 1000,
  playCount: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => RustLib.initMock(api: _MockPlaylistsApi()));
  tearDownAll(RustLib.dispose);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Phase 6B.3 Search', () {
    test('monotonic query-revision guard discards slower stale search result', () async {
      final alpha = Completer<LibraryState>();
      final beta = Completer<LibraryState>();
      final initial = LibraryState(permission: 'granted', tracks: const []);
      final alphaResult = LibraryState(
        permission: 'granted',
        query: 'alpha',
        tracks: [_track(id: 1, title: 'Alpha Song')],
      );
      final betaResult = LibraryState(
        permission: 'granted',
        query: 'beta',
        tracks: [_track(id: 2, title: 'Beta Song')],
      );

      final container = ProviderContainer(
        overrides: [
          libraryProvider.overrideWith(
            () => _RaceLibraryController(initial, {'alpha': alpha, 'beta': beta}),
          ),
        ],
      );
      addTearDown(container.dispose);

      await container.read(libraryProvider.future);
      final notifier = container.read(libraryProvider.notifier);

      final f1 = notifier.search('alpha');
      final f2 = notifier.search('beta');

      beta.complete(betaResult);
      await f2;
      alpha.complete(alphaResult);
      await f1;

      final latest = container.read(libraryProvider).value!;
      expect(latest.query, 'beta');
      expect(latest.tracks.map((t) => t.title), ['Beta Song']);
    });

    testWidgets('IME open keeps first result, clear and back tappable; closing restores scroll offset', (tester) async {
      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);

      final tracks = [
        for (var i = 0; i < 40; i++)
          _track(
            id: i + 1,
            title: i == 0 ? 'Match Target' : 'Track ${i.toString().padLeft(2, '0')}',
          ),
      ];
      final stubLib = _StubLibraryController(
        LibraryState(permission: 'granted', tracks: tracks),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            libraryProvider.overrideWith(() => stubLib),
            playbackControllerProvider.overrideWith(_StubPlaybackController.new),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: const Scaffold(body: LibraryTab()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final list = find.byKey(const Key('library_tracks_listview'));
      final pos = tester
          .state<ScrollableState>(
            find.descendant(of: list, matching: find.byType(Scrollable)).first,
          )
          .position;
      pos.jumpTo(280.0);
      await tester.pump();
      expect(pos.pixels, closeTo(280.0, 1.0));

      // Open search + IME
      const en = AppStrings(AppLanguage.en);
      await tester.tap(find.byTooltip(en.searchPlaceholder));
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();

      await tester.enterText(find.byKey(const Key('library_search_field')), 'Match');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();

      expect(find.text('Match Target').hitTestable(), findsOneWidget);
      expect(find.byKey(const Key('library_search_clear_btn')).hitTestable(), findsOneWidget);
      expect(find.byKey(const Key('library_search_back_btn')).hitTestable(), findsOneWidget);

      await tester.tap(find.byKey(const Key('library_search_clear_btn')));
      await tester.pump();
      expect(stubLib.queries.last, '');

      await tester.tap(find.byKey(const Key('library_search_back_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(pos.pixels, closeTo(280.0, 1.0));
      expect(tester.takeException(), isNull);
    });
  });

  group('Phase 6B.3 Artists & Folders', () {
    test('Turkish folding and duplicate basename disambiguation in groupLibraryTracksByFolder', () {
      final tracks = [
        _track(
          id: 1,
          title: 'Işıklar',
          artist: 'Şebnem',
          path: '/storage/emulated/0/Music/Rock/Live/01.flac',
        ),
        _track(
          id: 2,
          title: 'Gece',
          artist: 'Ahmet',
          path: '/storage/emulated/0/Music/Jazz/Live/02.flac',
        ),
        _track(
          id: 3,
          title: 'İstanbul',
          artist: 'Orhan',
          path: '/storage/emulated/0/Music/VeryLongCategoryName/SubdirectoryArchive/Discography2026/Live/03.flac',
        ),
      ];

      final all = groupLibraryTracksByFolder(tracks, '');
      expect(all, hasLength(3));
      expect(all.map((f) => f.path).toSet(), hasLength(3));
      expect(all.map((f) => f.relativePath).toSet(), hasLength(3));

      final trMatch = groupLibraryTracksByFolder(tracks, 'istanbul');
      expect(trMatch, hasLength(1));
      expect(trMatch.first.path, contains('Discography2026'));

      final dotlessMatch = groupLibraryTracksByFolder(tracks, 'ışık');
      expect(dotlessMatch, hasLength(1));
      expect(dotlessMatch.first.path, contains('/Rock/Live'));
    });

    testWidgets('Artist detail separates Albums & Tracks and Folder browser shows current path + back', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final tracks = [
        _track(
          id: 1,
          title: 'Track One',
          artist: 'Miles',
          album: 'Kind of Blue',
          path: '/storage/emulated/0/Music/Jazz/Live/01.flac',
        ),
        _track(
          id: 2,
          title: 'Track Two',
          artist: 'Miles',
          album: 'Bitches Brew',
          path: '/storage/emulated/0/Music/Rock/Live/02.flac',
        ),
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            libraryProvider.overrideWith(
              () => _StubLibraryController(
                LibraryState(permission: 'granted', tracks: tracks),
              ),
            ),
            playbackControllerProvider.overrideWith(_StubPlaybackController.new),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: const Scaffold(body: LibraryTab()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open Artists tab -> Miles -> verify Albums + Tracks sections
      await tester.tap(find.byType(Tab).at(2));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Miles'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('library_artist_detail_view')), findsOneWidget);
      expect(find.byKey(const Key('artist_detail_albums_section')), findsOneWidget);
      expect(find.byKey(const Key('artist_detail_tracks_section')), findsOneWidget);

      // Tap artist album card -> opens Album Detail
      await tester.tap(find.byKey(const ValueKey('artist_detail_album_Kind of Blue')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('library_album_detail_view')), findsOneWidget);

      // Open Files tab -> verify distinct keys for duplicate "Live" basenames
      await tester.tap(find.byKey(const Key('album_detail_back_button')));
      await tester.pumpAndSettle();
      final filesTab = find.byType(Tab).at(3);
      await tester.ensureVisible(filesTab);
      await tester.tap(filesTab);
      await tester.pumpAndSettle();
      final jazzLive = find.byKey(
        const ValueKey('library_folder_item_/storage/emulated/0/Music/Jazz/Live'),
      );
      final rockLive = find.byKey(
        const ValueKey('library_folder_item_/storage/emulated/0/Music/Rock/Live'),
      );
      expect(jazzLive, findsOneWidget);
      expect(rockLive, findsOneWidget);

      await tester.tap(jazzLive);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('library_folder_detail_view')), findsOneWidget);
      expect(find.byKey(const Key('folder_detail_current_path')), findsOneWidget);

      await tester.tap(find.byKey(const Key('folder_detail_back_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('library_folders_list')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Phase 6B.3 Mobile Playlists', () {
    testWidgets('empty playlist shows Add Tracks action; 1 vs 2+ tracks & cover revision invalidate collage', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Empty playlist
      final emptyContainer = ProviderContainer(
        overrides: [
          playbackControllerProvider.overrideWith(_StubPlaybackController.new),
          libraryProvider.overrideWith(
            () => _StubLibraryController(
              LibraryState(permission: 'granted', tracks: [_track(id: 9, title: 'Candidate')]),
            ),
          ),
          stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
        ],
      );
      addTearDown(emptyContainer.dispose);
      await emptyContainer.read(libraryProvider.future);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          key: UniqueKey(),
          container: emptyContainer,
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: const Scaffold(
              body: PlaylistsTab(
                initialDbPath: ':memory:',
                initialDetailTitle: 'Empty Mix',
                initialActiveUserPlaylistId: 1,
                initialDetailTracks: [],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('playlist_empty_add_tracks_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('playlist_empty_add_tracks_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('playlist_add_tracks_sheet')), findsOneWidget);
      Navigator.of(tester.element(find.byKey(const Key('playlist_add_tracks_sheet')))).pop();
      await tester.pumpAndSettle();

      // 1-track single cover -> remove / cover revision invalidates collage
      final coversCtrl = _FakePlaylistCovers(const PlaylistCoversState());
      final t1 = _track(id: 1, title: 'One', coverPath: '/tmp/c1.jpg');
      final t2 = _track(id: 2, title: 'Two', coverPath: '/tmp/c2.jpg');

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            playbackControllerProvider.overrideWith(_StubPlaybackController.new),
            playlistCoversProvider.overrideWith(() => coversCtrl),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: Scaffold(
              body: PlaylistsTab(
                initialDbPath: ':memory:',
                initialDetailTitle: 'Mix',
                initialActiveUserPlaylistId: 2,
                initialDetailEntries: [
                  rust_pl.PlaylistEntry(entryId: 101, track: t1),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final hero1 = tester.widget<PlaylistArtworkCollage>(
        find.byKey(const Key('playlist_detail_hero_artwork')),
      );
      expect(hero1.coverPaths, ['/tmp/c1.jpg']);
      final rev1 = hero1.cacheRevision;

      coversCtrl.setCoverForTest(2, '/tmp/custom.jpg');
      await tester.pump();
      final hero1b = tester.widget<PlaylistArtworkCollage>(
        find.byKey(const Key('playlist_detail_hero_artwork')),
      );
      expect(hero1b.cacheRevision, isNot(rev1));

      // 2-track balanced collage
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            playbackControllerProvider.overrideWith(_StubPlaybackController.new),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: Scaffold(
              body: PlaylistsTab(
                initialDbPath: ':memory:',
                initialDetailTitle: 'Duo Mix',
                initialActiveUserPlaylistId: 3,
                initialDetailEntries: [
                  rust_pl.PlaylistEntry(entryId: 201, track: t1),
                  rust_pl.PlaylistEntry(entryId: 202, track: t2),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final hero2 = tester.widget<PlaylistArtworkCollage>(
        find.byKey(const Key('playlist_detail_hero_artwork')),
      );
      expect(hero2.coverPaths, ['/tmp/c1.jpg', '/tmp/c2.jpg']);
      expect(
        find.descendant(
          of: find.byKey(const Key('playlist_detail_hero_artwork')),
          matching: find.byType(Image),
        ),
        findsNWidgets(2),
      );
      expect(tester.takeException(), isNull);
    });

    for (final lang in AppLanguage.values) {
      for (final scale in const [1.0, 1.5, 2.0]) {
        testWidgets('PlaylistsTab overview & detail ${lang.name} scale=$scale zero overflow', (tester) async {
          tester.view.physicalSize = const Size(360, 780);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final playlists = [
            rust_pl.Playlist(
              id: 1,
              name: 'Uzun Çalma Listesi Başlığı Testi',
              createdAt: 0,
              updatedAt: 0,
              trackCount: 2,
            ),
          ];
          final summaries = {
            1: const PlaylistSummaryInfo(coverPaths: [], totalDurationMs: 360000),
          };
          await tester.pumpWidget(
            ProviderScope(
              key: UniqueKey(),
              overrides: [
                playbackControllerProvider.overrideWith(_StubPlaybackController.new),
                stringsProvider.overrideWithValue(AppStrings(lang)),
              ],
              child: MaterialApp(
                theme: LirveloThemePalette.wada255.dark.toThemeData(),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    textScaler: TextScaler.linear(scale),
                  ),
                  child: child!,
                ),
                home: PlaylistsTab(
                  initialDbPath: ':memory:',
                  initialPlaylists: playlists,
                  initialSummaries: summaries,
                  initialFavoritesCount: 4,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('Favorites supports manual drag-and-drop reorder under Custom Order and persists order', (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final favTracks = [
        _track(id: 101, title: 'Alpha'),
        _track(id: 102, title: 'Beta'),
        _track(id: 103, title: 'Gamma'),
      ];
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            playbackControllerProvider.overrideWith(_StubPlaybackController.new),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.tr)),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: Scaffold(
              body: PlaylistsTab(
                initialDbPath: ':memory:',
                initialDetailTitle: 'Favoriler',
                initialDetailTracks: favTracks,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final listFinder = find.byKey(const Key('playlist_custom_reorder_list'));
      expect(listFinder, findsOneWidget);
      expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
      expect(
        find.byWidgetPredicate((w) => w is ReorderableDelayedDragStartListener),
        findsNWidgets(3),
      );

      final reorderList = tester.widget<ReorderableListView>(listFinder);
      reorderList.onReorderItem?.call(0, 2);
      await tester.pumpAndSettle();

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getStringList('favorites_custom_order_v1'),
        ['102', '103', '101'],
      );
      expect(tester.takeException(), isNull);
    });
  });
}
