import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:lirvelo/ui/components/record_print.dart';
import 'package:lirvelo/ui/library/library_tab.dart';
import 'package:lirvelo/ui/navigation/main_navigation_shell.dart';
import 'package:lirvelo/ui/playlists/playlists_tab.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubLibraryController extends LibraryController {
  _StubLibraryController(this._initial);
  final LibraryState _initial;

  @override
  Future<LibraryState> build() async => _initial;

  @override
  Future<void> scan() async {}

  @override
  Future<void> requestPermission() async {}

  @override
  Future<void> search(String query, {bool force = false}) async {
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

class _StubPlaybackController extends PlaybackController {
  _StubPlaybackController(this._initial);
  final PlaybackStateData _initial;

  @override
  Future<PlaybackStateData> build() async => _initial;
}

class _StubLyricsController extends LyricsController {
  @override
  LyricsState build() => const LyricsState();
}

rust.Track _track({
  required int id,
  required String title,
  String artist = 'Artist A',
  String album = 'Album A',
  String path = '/storage/emulated/0/Music/Rock/track.flac',
  int durationMs = 210000,
}) => rust.Track(
  id: id,
  path: path,
  title: title,
  artist: artist,
  album: album,
  durationMs: durationMs,
  format: 'FLAC',
  fileModified: 1000,
  addedAt: 1000,
  playCount: id,
);

void _setViewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({'theme_startup_tab': 0});
  });

  group('Wave 1 — Floating bottom chrome clearance', () {
    testWidgets('reclaims mini-player height immediately when no track is active', (
      tester,
    ) async {
      _setViewport(tester, const Size(390, 844));
      final sample = _track(id: 1, title: 'Harbor Light');

      Future<double> mountAndMeasureClearance(rust.Track? active) async {
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              libraryProvider.overrideWith(
                () => _StubLibraryController(
                  LibraryState(permission: 'granted', tracks: [sample]),
                ),
              ),
              playbackControllerProvider.overrideWith(
                () => _StubPlaybackController(
                  PlaybackStateData(
                    currentTrack: active,
                    queue: active == null ? const [] : [active],
                    currentIndex: active == null ? -1 : 0,
                  ),
                ),
              ),
              lyricsControllerProvider.overrideWith(_StubLyricsController.new),
              stringsProvider.overrideWithValue(
                const AppStrings(AppLanguage.tr),
              ),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        final ctx = tester.element(
          find.byType(PlaylistsTab, skipOffstage: false),
        );
        return AndroidBottomChromeMetrics.clearanceOf(ctx);
      }

      final withMini = await mountAndMeasureClearance(sample);
      final withoutMini = await mountAndMeasureClearance(null);
      expect(withMini, greaterThan(withoutMini + 50.0));
      expect(tester.takeException(), isNull);
    });
  });

  group('Wave 1 — Board 01: Library, Albums & Artists dynamic A-Z index', () {
    test('extractPresentIndexLetters returns only present letters and omits # when unused', () {
      expect(
        extractPresentIndexLetters(['Aimer', 'Çelik', 'Özgün', 'Zebra']),
        ['A', 'C', 'O', 'Z'],
      );
      expect(
        extractPresentIndexLetters(['100 gecs', 'Aimer', 'Şebnem']),
        ['A', 'S', '#'],
      );
      expect(extractPresentIndexLetters(const []), isEmpty);
    });

    testWidgets('Artists renders circular avatars, dot subtitle, 3-dot menu, and only present A-Z letters', (
      tester,
    ) async {
      _setViewport(tester, const Size(360, 800));
      final tracks = [
        _track(id: 1, title: 'S1', artist: 'Aimer', album: 'Daydream'),
        _track(id: 2, title: 'S2', artist: 'Aimer', album: 'Walpurgis'),
        _track(id: 3, title: 'S3', artist: 'Zutomayo', album: 'Hisohiso'),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            libraryProvider.overrideWith(
              () => _StubLibraryController(
                LibraryState(
                  permission: 'granted',
                  tracks: tracks,
                  artists: const ['Aimer', 'Zutomayo'],
                ),
              ),
            ),
            playbackControllerProvider.overrideWith(
              () => _StubPlaybackController(const PlaybackStateData()),
            ),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.tr)),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: const Scaffold(body: LibraryTab()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Shuffle icon in top bar uses accentColor
      final shuffleIcon = tester.widget<Icon>(
        find.descendant(
          of: find.byTooltip(const AppStrings(AppLanguage.tr).shuffleAll),
          matching: find.byIcon(ActionIcons.shuffle),
        ),
      );
      expect(
        shuffleIcon.color,
        isNot(LirveloThemePalette.wada255.dark.subtextColor),
      );

      // Switch to Artists tab
      await tester.tap(find.byType(Tab).at(2));
      await tester.pumpAndSettle();

      expect(find.text('2 albüm · 2 şarkı'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('artist_avatar_Aimer')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('artist_row_menu_Aimer')),
        findsOneWidget,
      );

      final strip = find.byKey(const Key('artists_alphabet_scroller_strip'));
      expect(strip, findsOneWidget);
      expect(
        find.descendant(of: strip, matching: find.text('A')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: strip, matching: find.text('Z')),
        findsOneWidget,
      );
      // Absent letters and # must not render
      expect(find.descendant(of: strip, matching: find.text('B')), findsNothing);
      expect(find.descendant(of: strip, matching: find.text('#')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('Wave 1 — Board 02: Search grouped results & Files flat rows', () {
    for (final lang in AppLanguage.values) {
      testWidgets('Grouped search puts Tracks on top of Albums and Artists (${lang.name})', (
        tester,
      ) async {
        _setViewport(tester, const Size(320, 740));
        final strings = AppStrings(lang);
        final tracks = [
          _track(
            id: 1,
            title: 'Luna Song',
            artist: 'Luna',
            album: 'Luna Album',
          ),
        ];

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(
                () => _StubLibraryController(
                  LibraryState(
                    permission: 'granted',
                    tracks: tracks,
                    albums: const ['Luna Album'],
                    artists: const ['Luna'],
                  ),
                ),
              ),
              playbackControllerProvider.overrideWith(
                () => _StubPlaybackController(const PlaybackStateData()),
              ),
              stringsProvider.overrideWithValue(strings),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: const Scaffold(body: LibraryTab()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip(strings.searchPlaceholder));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('library_search_field')),
          'Luna',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('library_grouped_search_results')),
          findsOneWidget,
        );
        final tracksY = tester
            .getTopLeft(find.byKey(const Key('search_section_tracks')))
            .dy;
        final albumsY = tester
            .getTopLeft(find.byKey(const Key('search_section_albums')))
            .dy;
        final artistsY = tester
            .getTopLeft(find.byKey(const Key('search_section_artists')))
            .dy;
        expect(tracksY, lessThan(albumsY));
        expect(albumsY, lessThan(artistsY));
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('Wave 1 — Board 03 & 04: Playlists overview, Custom Playlist & Smart Collections', () {
    for (final width in const [320.0, 360.0, 412.0]) {
      testWidgets('Playlists overview at ${width.toInt()}dp renders banner vinyl, split row, and sort trigger', (
        tester,
      ) async {
        _setViewport(tester, Size(width, 820));
        SharedPreferences.setMockInitialValues({'app_language_code': 'tr'});

        final playlists = [
          const rust_pl.Playlist(
            id: 1,
            name: 'Zebra',
            createdAt: 100,
            updatedAt: 100,
            trackCount: 4,
          ),
          const rust_pl.Playlist(
            id: 2,
            name: 'Alpha',
            createdAt: 200,
            updatedAt: 200,
            trackCount: 8,
          ),
        ];
        final summaries = {
          1: const PlaylistSummaryInfo(
            coverPaths: [],
            totalDurationMs: 12 * 60000,
          ),
          2: const PlaylistSummaryInfo(
            coverPaths: [],
            totalDurationMs: 40 * 60000,
          ),
        };

        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              playbackControllerProvider.overrideWith(
                () => _StubPlaybackController(const PlaybackStateData()),
              ),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: PlaylistsTab(
                initialDbPath: ':memory:',
                initialPlaylists: playlists,
                initialSummaries: summaries,
                initialFavoritesCount: 5,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Top bar order: Import -> List/Grid toggle -> +
        final importX = tester
            .getTopLeft(find.byKey(const Key('playlists_import_btn')))
            .dx;
        final toggleX = tester
            .getTopLeft(find.byKey(const Key('playlists_view_toggle_btn')))
            .dx;
        final addX = tester
            .getTopLeft(find.byKey(const Key('playlists_new_btn')))
            .dx;
        expect(importX, lessThan(toggleX));
        expect(toggleX, lessThan(addX));

        // Featured Favorites banner with static peeking vinyl (0 idle tickers)
        expect(
          find.byKey(const Key('playlists_favorites_peeking_vinyl')),
          findsOneWidget,
        );
        expect(tester.binding.transientCallbackCount, 0);

        // 2-column split row with hairline divider
        expect(
          find.byKey(const Key('playlists_smart_split_row')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('playlists_smart_split_divider')),
          findsOneWidget,
        );

        // Default sort is Name (A–Z): Alpha before Zebra
        expect(find.text('Ad (A–Z)'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('Alpha')).dx,
          lessThan(tester.getTopLeft(find.text('Zebra')).dx),
        );

        // Toggle Grid -> List preserves sort order
        await tester.tap(find.byKey(const Key('playlists_view_toggle_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('playlists_list_view')), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('Alpha')).dy,
          lessThan(tester.getTopLeft(find.text('Zebra')).dy),
        );
        expect(find.text('Ad (A–Z)'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('Custom Playlist Detail shows drag handles only in Custom Order and static peeking vinyl', (
      tester,
    ) async {
      _setViewport(tester, const Size(360, 800));
      SharedPreferences.setMockInitialValues({'app_language_code': 'tr'});

      final tracks = [
        _track(id: 1, title: 'Zeta Song'),
        _track(id: 2, title: 'Alpha Song'),
      ];

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            playbackControllerProvider.overrideWith(
              () => _StubPlaybackController(const PlaybackStateData()),
            ),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: PlaylistsTab(
              initialDbPath: ':memory:',
              initialDetailTitle: 'Isekai',
              initialActiveUserPlaylistId: 42,
              initialDetailEntries: [
                rust_pl.PlaylistEntry(entryId: 1, track: tracks[0]),
                rust_pl.PlaylistEntry(entryId: 2, track: tracks[1]),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('playlist_detail_peeking_vinyl')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('playlist_detail_cover_glow')),
        findsOneWidget,
      );
      expect(find.byType(RecordPrint), findsOneWidget);
      expect(tester.binding.transientCallbackCount, 0);
      expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
      expect(
        find.byWidgetPredicate((w) => w is ReorderableDelayedDragStartListener),
        findsNWidgets(2),
      );

      // Switch sort from Özel Sıralama -> Başlık (A–Z); reorder listeners must disappear
      await tester.tap(find.byKey(const Key('playlist_sort_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('playlist_sort_option_titleAsc')));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
      expect(
        find.byWidgetPredicate((w) => w is ReorderableDelayedDragStartListener),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('Smart Collections show rank numbers ONLY in Most Played and header controls beside title', (
      tester,
    ) async {
      _setViewport(tester, const Size(360, 800));
      SharedPreferences.setMockInitialValues({'app_language_code': 'tr'});

      final tracks = [
        _track(id: 1, title: 'Top One'),
        _track(id: 2, title: 'Top Two'),
        _track(id: 3, title: 'Top Three'),
      ];

      Future<void> pumpCollection(String title) async {
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              playbackControllerProvider.overrideWith(
                () => _StubPlaybackController(const PlaybackStateData()),
              ),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: PlaylistsTab(
                initialDbPath: ':memory:',
                initialDetailTitle: title,
                initialDetailTracks: tracks,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      // Most Played -> rank numbers 1, 2, 3 shown + header row + peeking vinyl
      await pumpCollection('Çok Dinlenenler');
      expect(
        find.byKey(const Key('collection_detail_header_row')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('playlist_detail_peeking_vinyl')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('collection_rank_1')), findsOneWidget);
      expect(find.byKey(const ValueKey('collection_rank_2')), findsOneWidget);
      expect(find.byKey(const ValueKey('collection_rank_3')), findsOneWidget);
      expect(find.byKey(const Key('playlist_sort_btn')), findsNothing);
      expect(tester.binding.transientCallbackCount, 0);

      // Recently Played -> no rank numbers
      await pumpCollection('Son Çalınanlar');
      expect(
        find.byKey(const Key('collection_detail_header_row')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('collection_rank_1')), findsNothing);
      expect(find.byKey(const Key('playlist_sort_btn')), findsNothing);

      // Favorites -> no rank numbers, sort pill available for Custom Order
      await pumpCollection('Favoriler');
      expect(
        find.byKey(const Key('collection_detail_header_row')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('collection_rank_1')), findsNothing);
      expect(find.byKey(const Key('playlist_sort_btn')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
