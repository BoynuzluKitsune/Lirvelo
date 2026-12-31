import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/playlist_sort_mode.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/multi_select_action_bar.dart';
import 'package:lirvelo/ui/playlists/playlists_tab.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubPlaybackController extends PlaybackController {
  @override
  Future<PlaybackStateData> build() async => const PlaybackStateData();
}

rust.Track _track({
  required int id,
  required String title,
  String artist = 'Artist',
  String album = 'Album',
}) => rust.Track(
  id: id,
  path: '/music/$id.flac',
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
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Playlist & Smart Collection Reorder + Live Search', () {
    testWidgets(
      'Favoriler hides permanent drag handles, wraps full rows in ReorderableDelayedDragStartListener, and persists reorder',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tracks = [
          _track(id: 1, title: 'Alpha'),
          _track(id: 2, title: 'Beta'),
          _track(id: 3, title: 'Gamma'),
        ];

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              playbackControllerProvider.overrideWith(
                _StubPlaybackController.new,
              ),
              stringsProvider.overrideWithValue(
                const AppStrings(AppLanguage.tr),
              ),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: Scaffold(
                body: PlaylistsTab(
                  initialDbPath: ':memory:',
                  initialDetailTitle: 'Favoriler',
                  initialDetailTracks: tracks,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
        expect(
          find.byWidgetPredicate(
            (w) => w is ReorderableDelayedDragStartListener,
          ),
          findsNWidgets(3),
        );

        final reorderList = tester.widget<ReorderableListView>(
          find.byKey(const Key('playlist_custom_reorder_list')),
        );
        reorderList.onReorderItem?.call(0, 2);
        await tester.pumpAndSettle();

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getStringList('favorites_custom_order_v1'), [
          '2',
          '3',
          '1',
        ]);
      },
    );

    testWidgets(
      'Custom playlist supports live search by title/artist/album, disables reorder while filtered, and restores on close',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final t1 = _track(
          id: 11,
          title: 'Starlight',
          artist: 'Hikaru',
          album: 'Midnight',
        );
        final t2 = _track(
          id: 12,
          title: 'Ocean Waves',
          artist: 'Kenshi',
          album: 'Blue Horizon',
        );
        final t3 = _track(
          id: 13,
          title: 'Sakura Rain',
          artist: 'Yuki',
          album: 'Spring',
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              playbackControllerProvider.overrideWith(
                _StubPlaybackController.new,
              ),
              stringsProvider.overrideWithValue(
                const AppStrings(AppLanguage.en),
              ),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: Scaffold(
                body: PlaylistsTab(
                  initialDbPath: ':memory:',
                  initialDetailTitle: 'Chill Mix',
                  initialActiveUserPlaylistId: 7,
                  initialDetailTracks: [t1, t2, t3],
                  initialDetailEntries: [
                    rust_pl.PlaylistEntry(entryId: 201, track: t1),
                    rust_pl.PlaylistEntry(entryId: 202, track: t2),
                    rust_pl.PlaylistEntry(entryId: 203, track: t3),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // No idle drag handles under custom order
        expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
        expect(
          find.byKey(const Key('playlist_custom_reorder_list')),
          findsOneWidget,
        );

        // Open search pill and filter by album
        await tester.tap(find.byKey(const Key('playlist_detail_search_btn')));
        await tester.pumpAndSettle();
        final field = find.byKey(const Key('playlist_detail_search_field'));
        expect(field, findsOneWidget);

        await tester.enterText(field, 'horizon');
        await tester.pumpAndSettle();
        expect(find.text('Ocean Waves'), findsOneWidget);
        expect(find.text('Starlight'), findsNothing);
        expect(find.text('Sakura Rain'), findsNothing);
        // ReorderableListView disabled while filtering
        expect(
          find.byKey(const Key('playlist_custom_reorder_list')),
          findsNothing,
        );

        // Non-matching query shows empty-search state
        await tester.enterText(field, 'zzzzzz');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('playlist_search_empty_state')),
          findsOneWidget,
        );

        // Clear query, then close search -> restores full list & reorderable list
        await tester.tap(
          find.byKey(const Key('playlist_detail_search_clear_btn')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Starlight'), findsOneWidget);
        expect(
          find.byKey(const Key('playlist_custom_reorder_list')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('playlist_detail_search_clear_btn')),
        );
        await tester.pumpAndSettle();
        expect(field, findsNothing);
      },
    );

    testWidgets(
      'Select tracks in top ⋮ menu enters multi-select under custom order in TR & EN',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        for (final lang in [AppLanguage.tr, AppLanguage.en]) {
          final tracks = [
            _track(id: 1, title: 'One'),
            _track(id: 2, title: 'Two'),
          ];
          await tester.pumpWidget(
            ProviderScope(
              key: UniqueKey(),
              overrides: [
                playbackControllerProvider.overrideWith(
                  _StubPlaybackController.new,
                ),
                stringsProvider.overrideWithValue(AppStrings(lang)),
              ],
              child: MaterialApp(
                theme: LirveloThemePalette.wada255.dark.toThemeData(),
                home: Scaffold(
                  body: PlaylistsTab(
                    initialDbPath: ':memory:',
                    initialDetailTitle: lang == AppLanguage.tr
                        ? 'Favoriler'
                        : 'Favorites',
                    initialDetailTracks: tracks,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('playlist_detail_more_btn')));
          await tester.pumpAndSettle();
          expect(
            find.text(AppStrings(lang).selectTracksAction),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const Key('playlist_menu_select_tracks')));
          await tester.pumpAndSettle();
          expect(find.byType(MultiSelectActionBar), findsOneWidget);
        }
      },
    );

    test(
      'FavoritesCustomOrderPrefs prepends newly favorited tracks and preserves existing order',
      () async {
        SharedPreferences.setMockInitialValues({
          FavoritesCustomOrderPrefs.prefsKey: ['2', '1'],
        });
        final prefs = await SharedPreferences.getInstance();
        final tracks = [
          _track(id: 3, title: 'Newest'),
          _track(id: 1, title: 'Alpha'),
          _track(id: 2, title: 'Beta'),
        ];

        final merged = FavoritesCustomOrderPrefs.applyAndSync(tracks, prefs);
        expect(merged.map((t) => t.id).toList(), [3, 2, 1]);
        expect(prefs.getStringList(FavoritesCustomOrderPrefs.prefsKey), [
          '3',
          '2',
          '1',
        ]);

        // Prepending skips already-saved IDs without disturbing their position.
        await FavoritesCustomOrderPrefs.prependIds([4, 2]);
        expect(prefs.getStringList(FavoritesCustomOrderPrefs.prefsKey), [
          '4',
          '3',
          '2',
          '1',
        ]);

        await FavoritesCustomOrderPrefs.removeIds([3]);
        expect(prefs.getStringList(FavoritesCustomOrderPrefs.prefsKey), [
          '4',
          '2',
          '1',
        ]);
      },
    );

    testWidgets(
      'Favoriler syncs and displays newly favorited track at index 0 above saved custom order',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          FavoritesCustomOrderPrefs.prefsKey: ['2', '1'],
        });
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tracks = [
          _track(id: 3, title: 'Newest Fav'),
          _track(id: 1, title: 'Alpha'),
          _track(id: 2, title: 'Beta'),
        ];

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              playbackControllerProvider.overrideWith(
                _StubPlaybackController.new,
              ),
              stringsProvider.overrideWithValue(
                const AppStrings(AppLanguage.tr),
              ),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: Scaffold(
                body: PlaylistsTab(
                  initialDbPath: ':memory:',
                  initialDetailTitle: 'Favoriler',
                  initialDetailTracks: tracks,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final newestY = tester.getTopLeft(find.text('Newest Fav')).dy;
        final betaY = tester.getTopLeft(find.text('Beta')).dy;
        final alphaY = tester.getTopLeft(find.text('Alpha')).dy;
        expect(newestY, lessThan(betaY));
        expect(betaY, lessThan(alphaY));

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getStringList(FavoritesCustomOrderPrefs.prefsKey), [
          '3',
          '2',
          '1',
        ]);
      },
    );

    test(
      'computeReorderAutoScrollVelocity is zero in middle and monotonically accelerates toward edges',
      () {
        const height = 800.0;
        const zone = 130.0;

        // Middle safe zone produces zero velocity.
        expect(
          computeReorderAutoScrollVelocity(
            pointerLocalY: 400.0,
            viewportHeight: height,
          ),
          0.0,
        );
        expect(
          computeReorderAutoScrollVelocity(
            pointerLocalY: zone,
            viewportHeight: height,
          ),
          0.0,
        );
        expect(
          computeReorderAutoScrollVelocity(
            pointerLocalY: height - zone,
            viewportHeight: height,
          ),
          0.0,
        );

        // Top edge: negative velocity growing in magnitude toward 0.0.
        final topInner = computeReorderAutoScrollVelocity(
          pointerLocalY: zone - 1.0,
          viewportHeight: height,
        );
        final topMid = computeReorderAutoScrollVelocity(
          pointerLocalY: zone * 0.5,
          viewportHeight: height,
        );
        final topOuter = computeReorderAutoScrollVelocity(
          pointerLocalY: 0.0,
          viewportHeight: height,
        );
        final topPast = computeReorderAutoScrollVelocity(
          pointerLocalY: -40.0,
          viewportHeight: height,
        );
        expect(topInner, lessThan(0.0));
        expect(topMid, lessThan(topInner));
        expect(topOuter, lessThan(topMid));
        expect(topOuter, closeTo(-2200.0, 0.01));
        expect(topPast, closeTo(-2200.0, 0.01));

        // Bottom edge: positive velocity growing in magnitude toward height.
        final botInner = computeReorderAutoScrollVelocity(
          pointerLocalY: height - zone + 1.0,
          viewportHeight: height,
        );
        final botMid = computeReorderAutoScrollVelocity(
          pointerLocalY: height - zone * 0.5,
          viewportHeight: height,
        );
        final botOuter = computeReorderAutoScrollVelocity(
          pointerLocalY: height,
          viewportHeight: height,
        );
        final botPast = computeReorderAutoScrollVelocity(
          pointerLocalY: height + 40.0,
          viewportHeight: height,
        );
        expect(botInner, greaterThan(0.0));
        expect(botMid, greaterThan(botInner));
        expect(botOuter, greaterThan(botMid));
        expect(botOuter, closeTo(2200.0, 0.01));
        expect(botPast, closeTo(2200.0, 0.01));
      },
    );

    testWidgets(
      'Progressive reorder auto-scroll advances on edge drag and leaves zero active tickers after drop',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tracks = [
          for (var i = 1; i <= 50; i++) _track(id: i, title: 'Track $i'),
        ];
        final entries = [
          for (var i = 1; i <= 50; i++)
            rust_pl.PlaylistEntry(entryId: 100 + i, track: tracks[i - 1]),
        ];

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              playbackControllerProvider.overrideWith(
                _StubPlaybackController.new,
              ),
              stringsProvider.overrideWithValue(
                const AppStrings(AppLanguage.tr),
              ),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: Scaffold(
                body: PlaylistsTab(
                  initialDbPath: ':memory:',
                  initialDetailTitle: 'Long Mix',
                  initialActiveUserPlaylistId: 9,
                  initialDetailTracks: tracks,
                  initialDetailEntries: entries,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.binding.transientCallbackCount, 0);

        final scrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byKey(const Key('playlist_custom_reorder_list')),
            matching: find.byType(Scrollable),
          ),
        );
        final startOffset = scrollable.position.pixels;

        final target = tester.getCenter(find.text('Track 1'));
        final gesture = await tester.startGesture(target);
        // Wait for delayed multi-drag long-press threshold (~500ms).
        await tester.pump(const Duration(milliseconds: 600));
        // Drag into the bottom edge zone (viewport height 844).
        await gesture.moveTo(Offset(target.dx, 830.0));
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(scrollable.position.pixels, greaterThan(startOffset));

        // Release drag and allow drop settle animation to complete.
        await gesture.up();
        await tester.pumpAndSettle();
        expect(tester.binding.transientCallbackCount, 0);
      },
    );
  });
}
