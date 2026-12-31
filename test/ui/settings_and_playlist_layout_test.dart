import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/replay_gain_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/playlists/playlists_tab.dart';
import 'package:lirvelo/ui/settings/appearance_settings_screen.dart';
import 'package:lirvelo/ui/settings/audio_settings_screen.dart';
import 'package:lirvelo/ui/settings/backup_settings_screen.dart';
import 'package:lirvelo/ui/settings/library_settings_screen.dart';
import 'package:lirvelo/ui/settings/lyrics_settings_screen.dart';
import 'package:lirvelo/ui/settings/settings_tab.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';

class _StubLibraryController extends LibraryController {
  _StubLibraryController(this._initial);
  final LibraryState _initial;

  @override
  Future<LibraryState> build() async => _initial;

  @override
  Future<void> scan() async {}
}

class _StubPlaybackController extends PlaybackController {
  @override
  Future<PlaybackStateData> build() async => const PlaybackStateData();
}

class _NoopLyricsController extends LyricsController {
  @override
  LyricsState build() => const LyricsState();
}

rust.Track _track(int id, String title, {String artist = 'Artist A'}) =>
    rust.Track(
      id: id,
      path: '/music/$title.flac',
      title: title,
      artist: artist,
      album: 'Album $id',
      durationMs: 215000,
      format: 'FLAC',
      fileModified: 1000,
      addedAt: 1000,
      playCount: 0,
      fileSize: 22000000,
    );

void _setViewport360(WidgetTester tester) {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('iOS-Style Settings Hub & Sub-Screens (360dp overflow-free)', () {
    testWidgets(
      'Settings Hub renders all 6 categories in TR & EN, supports search, and opens About dialog',
      (tester) async {
        _setViewport360(tester);
        SharedPreferences.setMockInitialValues({'app_language_code': 'tr'});

        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(
              () => _StubLibraryController(
                LibraryState(
                  permission: 'granted',
                  tracks: [_track(1, 'Alpha'), _track(2, 'Beta')],
                ),
              ),
            ),
            playbackControllerProvider.overrideWith(
              _StubPlaybackController.new,
            ),
            lyricsControllerProvider.overrideWith(_NoopLyricsController.new),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: Consumer(
              builder: (_, ref, _) {
                final tokens = ref.watch(themeControllerProvider);
                return MaterialApp(
                  themeAnimationDuration: Duration.zero,
                  theme: tokens.toThemeDataFor(Brightness.light),
                  darkTheme: tokens.toThemeDataFor(Brightness.dark),
                  themeMode: tokens.themeMode,
                  home: const SettingsTab(),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('settings_hub_appearance')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('settings_appearance_swatch_strip')),
          findsOneWidget,
        );
        for (var i = 0; i < 4; i++) {
          expect(
            find.byKey(Key('settings_appearance_swatch_$i')),
            findsOneWidget,
          );
        }
        expect(
          find.byKey(const Key('settings_appearance_hero_vinyl')),
          findsOneWidget,
        );
        expect(tester.hasRunningAnimations, isFalse);
        expect(find.byType(SettingsGroupCard), findsNothing);
        expect(find.byKey(const Key('settings_hub_audio')), findsOneWidget);
        expect(find.byKey(const Key('settings_hub_lyrics')), findsOneWidget);
        expect(find.byKey(const Key('settings_hub_library')), findsOneWidget);
        expect(
          find.byKey(const Key('settings_hub_online_access')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('settings_hub_backup')), findsOneWidget);
        expect(find.byKey(const Key('settings_hub_language')), findsOneWidget);
        expect(find.byKey(const Key('settings_hub_about')), findsOneWidget);
        expect(find.text('MÜZİK'), findsOneWidget);
        expect(find.text('UYGULAMA'), findsOneWidget);
        expect(find.text('Türkçe'), findsOneWidget);
        expect(find.text('v1.7.0 · GPL-3.0'), findsOneWidget);
        final heroCard = find.byKey(const Key('settings_hub_appearance'));
        for (final style in LirveloCornerStyle.values) {
          await container
              .read(themeControllerProvider.notifier)
              .setCornerStyle(style);
          await tester.pumpAndSettle();
          final tokens = container.read(themeControllerProvider);
          final material = tester.widget<Material>(
            find
                .descendant(of: heroCard, matching: find.byType(Material))
                .first,
          );
          expect(
            (material.shape! as RoundedRectangleBorder).borderRadius,
            BorderRadius.circular(tokens.cardRadius),
          );
        }
        expect(find.text('Görünüm ve Tema'), findsOneWidget);
        expect(find.text('Ses ve Oynatma'), findsOneWidget);
        expect(find.text('Hakkında'), findsOneWidget);

        // Open About dialog cleanly
        final aboutTile = find.byKey(const Key('settings_hub_about'));
        await tester.ensureVisible(aboutTile);
        await tester.tap(aboutTile);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('about_lirvelo_dialog')), findsOneWidget);
        expect(find.text('Lisans: GNU GPL-3.0'), findsOneWidget);
        await tester.tap(find.text('Kapat'));
        await tester.pumpAndSettle();

        // Switch language to EN and verify search matches Audio ReplayGain and navigates
        await container
            .read(appLanguageProvider.notifier)
            .setLanguage(AppLanguage.en);
        await tester.pumpAndSettle();
        expect(find.text('Appearance & Themes'), findsOneWidget);
        expect(find.text('MUSIC'), findsOneWidget);
        expect(find.text('APP'), findsOneWidget);
        expect(find.text('English'), findsOneWidget);

        final searchField = find.byKey(const Key('settings_search_field'));
        await tester.ensureVisible(searchField);
        await tester.pumpAndSettle();
        expect(searchField.hitTestable(), findsOneWidget);
        await tester.enterText(searchField, 'replaygain');
        await tester.pumpAndSettle();
        expect(find.text('SEARCH RESULTS'), findsOneWidget);
        await tester.tap(find.text('Volume Normalization (ReplayGain)'));
        await tester.pumpAndSettle();

        expect(find.byType(AudioSettingsScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'all 5 Settings sub-screens render cleanly at 360dp with zero overflows',
      (tester) async {
        _setViewport360(tester);
        SharedPreferences.setMockInitialValues({'app_language_code': 'tr'});

        final screens = <Widget>[
          const AppearanceSettingsScreen(),
          const AudioSettingsScreen(),
          const LyricsSettingsScreen(),
          const LibrarySettingsScreen(),
          const BackupSettingsScreen(),
        ];

        for (final screen in screens) {
          final container = ProviderContainer(
            overrides: [
              libraryProvider.overrideWith(
                () => _StubLibraryController(
                  LibraryState(
                    permission: 'granted',
                    tracks: [_track(1, 'Song A'), _track(2, 'Song B')],
                  ),
                ),
              ),
              playbackControllerProvider.overrideWith(
                _StubPlaybackController.new,
              ),
              lyricsControllerProvider.overrideWith(_NoopLyricsController.new),
            ],
          );

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                themeAnimationDuration: Duration.zero,
                theme: LirveloThemePalette.wada255.dark.toThemeData(),
                home: screen,
              ),
            ),
          );
          await tester.pumpAndSettle();

          if (screen is AudioSettingsScreen) {
            final listScroll = find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            );
            final preamp = find.byKey(
              const Key('settings_replaygain_preamp_slider'),
            );
            final clipping = find.byKey(
              const Key('settings_replaygain_clipping_switch'),
            );
            await tester.scrollUntilVisible(
              preamp,
              200,
              scrollable: listScroll,
            );
            expect(preamp, findsOneWidget);
            if (clipping.evaluate().isEmpty) {
              await tester.scrollUntilVisible(
                clipping,
                100,
                scrollable: listScroll,
              );
            }
            await tester.ensureVisible(clipping);
            await tester.pumpAndSettle();
            expect(clipping, findsOneWidget);
            await tester.tap(clipping);
            await tester.pumpAndSettle();
            expect(
              container.read(replayGainControllerProvider).preventClipping,
              isFalse,
            );
          }

          expect(
            tester.takeException(),
            isNull,
            reason: '${screen.runtimeType}',
          );
          container.dispose();
        }
      },
    );
  });

  group('Editorial Playlists Overview & Detail (360dp overflow-free)', () {
    testWidgets(
      'Overview defaults to 2-column grid, toggles & persists list view, and renders pinned Favorites card at 360dp',
      (tester) async {
        _setViewport360(tester);
        SharedPreferences.setMockInitialValues({'app_language_code': 'tr'});

        final playlists = [
          const rust_pl.Playlist(
            id: 1,
            name: 'Gece Yürüyüşü',
            createdAt: 100,
            updatedAt: 100,
            trackCount: 18,
          ),
          const rust_pl.Playlist(
            id: 2,
            name: 'Klasik Seçkiler ve Enstrümantal',
            createdAt: 200,
            updatedAt: 200,
            trackCount: 42,
          ),
        ];
        final summaries = {
          1: const PlaylistSummaryInfo(
            coverPaths: [],
            totalDurationMs: 54 * 60000,
          ),
          2: const PlaylistSummaryInfo(
            coverPaths: [],
            totalDurationMs: 145 * 60000,
          ),
        };

        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(
              _StubPlaybackController.new,
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              themeAnimationDuration: Duration.zero,
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: PlaylistsTab(
                initialPlaylists: playlists,
                initialSummaries: summaries,
                initialFavoritesCount: 12,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('playlists_favorites_card')),
          findsOneWidget,
        );
        expect(find.text('Favoriler'), findsOneWidget);
        expect(find.text('12 şarkı'), findsOneWidget);
        expect(find.byKey(const Key('playlists_grid_view')), findsOneWidget);
        expect(find.byKey(const Key('playlists_list_view')), findsNothing);
        expect(find.text('Gece Yürüyüşü'), findsOneWidget);

        // Toggle to List view and verify SharedPreferences persistence
        await tester.tap(find.byKey(const Key('playlists_view_toggle_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('playlists_list_view')), findsOneWidget);
        expect(find.byKey(const Key('playlists_grid_view')), findsNothing);

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('playlists_view_grid'), isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Editorial Playlist Detail renders 210x210 artwork, Play/Shuffle pills, sort chip, and ReorderableListView at 360dp',
      (tester) async {
        _setViewport360(tester);
        SharedPreferences.setMockInitialValues({'app_language_code': 'tr'});

        final tracks = [
          _track(1, 'İlk Parça', artist: 'Sanatçı 1'),
          _track(2, 'İkinci Parça', artist: 'Sanatçı 2'),
          _track(3, 'Üçüncü Parça', artist: 'Sanatçı 3'),
        ];

        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(
              _StubPlaybackController.new,
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              themeAnimationDuration: Duration.zero,
              theme: LirveloThemePalette.wada288.dark.toThemeData(),
              home: PlaylistsTab(
                initialDetailTitle: 'Akşam Koleksiyonu',
                initialDetailTracks: tracks,
                initialActiveUserPlaylistId: 7,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('playlist_detail_header')), findsOneWidget);
        final heroArt = find.byKey(const Key('playlist_detail_hero_artwork'));
        expect(heroArt, findsOneWidget);
        final artSize = tester.getSize(heroArt);
        expect(artSize.width, 210);
        expect(artSize.height, 210);

        expect(
          find.byKey(const Key('playlist_detail_play_btn')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('playlist_detail_shuffle_btn')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('playlist_sort_btn')), findsOneWidget);
        expect(
          find.byKey(const Key('playlist_detail_more_btn')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('playlist_custom_reorder_list')),
          findsOneWidget,
        );
        expect(find.text('Akşam Koleksiyonu'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
