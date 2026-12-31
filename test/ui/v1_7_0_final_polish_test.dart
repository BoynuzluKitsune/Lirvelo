import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/lyrics.dart' as rust_lyrics;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/components/multi_select_action_bar.dart';
import 'package:lirvelo/ui/navigation/main_navigation_shell.dart';
import 'package:lirvelo/ui/navigation/navigation_back_controller.dart';
import 'package:lirvelo/ui/now_playing/now_playing_controls.dart';
import 'package:lirvelo/ui/now_playing/now_playing_layouts_mobile.dart';
import 'package:lirvelo/ui/now_playing/now_playing_scrim.dart';
import 'package:lirvelo/ui/playlists/playlists_tab.dart';
import 'package:lirvelo/ui/settings/now_playing_style_picker.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:shared_preferences/shared_preferences.dart';

class _StubLibraryController extends LibraryController {
  _StubLibraryController(this._initial);
  final LibraryState _initial;

  @override
  Future<LibraryState> build() async => _initial;
}

class _StubPlaybackController extends PlaybackController {
  _StubPlaybackController(this._initial);
  final PlaybackStateData _initial;

  @override
  Future<PlaybackStateData> build() async => _initial;
}

class _StubLyricsController extends LyricsController {
  _StubLyricsController(this._initial);
  final LyricsState _initial;

  @override
  LyricsState build() => _initial;
}

rust.Track _track(int id, String title) => rust.Track(
  id: id,
  path: '/music/$title.flac',
  title: title,
  artist: 'Artist $id',
  album: 'Album $id',
  durationMs: 210000,
  format: 'FLAC',
  fileModified: 1000,
  addedAt: 1000,
  playCount: 0,
);

NowPlayingViewActions _noopActions() => NowPlayingViewActions(
  onClose: () {},
  onSelectTopTab: (_) {},
  onToggleFavorite: (_) {},
  onNavigateToAlbum: (_) {},
  onNavigateToArtist: (_) {},
  onShowSleepTimerSheet: () {},
  onShowQueueSheet: () {},
  onShowMoreMenu: () {},
  onShowLyricsSearch: () {},
  onTriggerSwipeUpAction: () {},
  onDragStart: (_) {},
  onDragUpdate: (_) {},
  onDragEnd: (_) {},
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('v1.7.0 Final Polish Pass', () {
    test('Turkish settingsOnlineAccessSummary is concise', () {
      expect(
        const AppStrings(AppLanguage.tr).settingsOnlineAccessSummary,
        'Şarkı sözleri, kapaklar ve listeler',
      );
    });

    testWidgets(
      'NowPlayingStylePreviewThumbnail renders all 5 styles with ClipRRect and zero overflow',
      (tester) async {
        final tokens = LirveloThemePalette.wada255.dark;
        for (final size in [
          const Size(36, 24),
          const Size(42, 30),
          const Size(64, 44),
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: tokens.toThemeData(),
              home: Scaffold(
                body: Row(
                  children: [
                    for (final style in NowPlayingStyle.values)
                      NowPlayingStylePreviewThumbnail(
                        style: style,
                        tokens: tokens,
                        width: size.width,
                        height: size.height,
                        selected: style == NowPlayingStyle.classic,
                      ),
                  ],
                ),
              ),
            ),
          );
          await tester.pump();
          expect(find.byType(ClipRRect), findsNWidgets(5));
          expect(tester.takeException(), isNull, reason: 'size=$size');
        }
      },
    );

    testWidgets(
      'FullBleedNowPlayingMobile portrait Play/Pause button uses accentColor',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tokens = LirveloThemePalette.wada255.dark;
        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(
              () => _StubPlaybackController(
                PlaybackStateData(currentTrack: _track(1, 'Song')),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: tokens.toThemeData(),
              home: FullBleedNowPlayingMobile(
                topTab: 0,
                coverPath: null,
                title: 'Song',
                artist: 'Artist',
                album: 'Album',
                formatInfo: 'FLAC',
                track: _track(1, 'Song'),
                isPlaying: false,
                isLoading: false,
                isShuffleEnabled: false,
                repeatMode: RepeatMode.off,
                isFavorite: false,
                isForeground: true,
                errorMessage: null,
                palette: null,
                controller: container.read(playbackControllerProvider.notifier),
                strings: const AppStrings(AppLanguage.en),
                tokens: tokens,
                actions: _noopActions(),
              ),
            ),
          ),
        );
        await tester.pump();

        final scrimSpec = FullBleedScrimSpec.resolve(tokens, null);
        final overlayTokens = scrimSpec.toOverlayTokens(tokens);
        final transport = tester.widget<NowPlayingTransportRow>(
          find.byType(NowPlayingTransportRow),
        );
        expect(transport.playButtonBackground, overlayTokens.accentColor);
        expect(transport.playButtonBackground, isNot(scrimSpec.primaryFg));
        expect(transport.playButtonForeground, overlayTokens.onAccentColor);
      },
    );

    testWidgets(
      'LyricsFirstNowPlayingMobile respects center alignment and uses BlendMode.dstIn fade mask',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        SharedPreferences.setMockInitialValues({
          'settings_lyrics_alignment': 'center',
        });
        final track = _track(1, 'Song');
        final lyrics = rust_lyrics.LyricsResult(
          trackId: 1,
          source: 'lrclib',
          isSynced: true,
          isInstrumental: false,
          lines: [
            rust_lyrics.LyricLine(
              timeMs: 0,
              text: 'Centered lyric line',
              transliterated: 'Centered romaji',
            ),
            rust_lyrics.LyricLine(timeMs: 4000, text: 'Second line'),
          ],
        );

        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(
              () => _StubPlaybackController(
                PlaybackStateData(currentTrack: track),
              ),
            ),
            lyricsControllerProvider.overrideWith(
              () => _StubLyricsController(
                LyricsState(
                  trackId: 1,
                  lyrics: lyrics,
                  mode: TransliterationMode.under,
                ),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container
            .read(appSettingsProvider.notifier)
            .setLyricsAlignment(LyricsAlignment.center);

        final tokens = LirveloThemePalette.wada255.dark;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: tokens.toThemeData(),
              home: LyricsFirstNowPlayingMobile(
                coverPath: null,
                title: 'Song',
                artist: 'Artist',
                album: 'Album',
                track: track,
                isPlaying: true,
                isLoading: false,
                isShuffleEnabled: false,
                repeatMode: RepeatMode.off,
                isFavorite: false,
                errorMessage: null,
                showGlow: false,
                richGlow: false,
                glowColor: tokens.accentColor,
                hasGlow: false,
                controller: container.read(playbackControllerProvider.notifier),
                strings: const AppStrings(AppLanguage.tr),
                tokens: tokens,
                actions: _noopActions(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final mask = find.byKey(const Key('lyrics_edge_fade_mask'));
        expect(mask, findsOneWidget);
        expect(tester.widget<ShaderMask>(mask).blendMode, BlendMode.dstIn);

        final lyricText = tester.widget<Text>(find.text('Centered lyric line'));
        expect(lyricText.textAlign, TextAlign.center);
        final romajiText = tester.widget<Text>(find.text('Centered romaji'));
        expect(romajiText.textAlign, TextAlign.center);
      },
    );

    testWidgets(
      'MainNavigationShell renders bottom inset scrim and scrolls active Library tab & sub-tab to top on re-tap',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tracks = [for (var i = 1; i <= 40; i++) _track(i, 'Track $i')];
        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(
              () => _StubLibraryController(
                LibraryState(permission: 'granted', tracks: tracks),
              ),
            ),
            playbackControllerProvider.overrideWith(
              () => _StubPlaybackController(
                PlaybackStateData(currentTrack: tracks.first, queue: tracks),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container
            .read(themeControllerProvider.notifier)
            .setStartupTab(0);
        await container
            .read(themeControllerProvider.notifier)
            .setShowAlphabetScroller(false);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: Consumer(
              builder: (_, ref, _) {
                final tokens = ref.watch(themeControllerProvider);
                return MaterialApp(
                  themeAnimationDuration: Duration.zero,
                  theme: tokens.toThemeData(),
                  home: const MediaQuery(
                    data: MediaQueryData(
                      size: Size(390, 844),
                      padding: EdgeInsets.only(bottom: 24),
                    ),
                    child: MainNavigationShell(),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await container
            .read(themeControllerProvider.notifier)
            .setShowAlphabetScroller(false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          find.byKey(const Key('android_bottom_inset_scrim')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('library_tracks_scrollbar')),
          findsOneWidget,
        );

        final scrollable = find
            .descendant(
              of: find.byKey(const Key('library_tracks_listview')),
              matching: find.byType(Scrollable),
            )
            .first;
        final scrollState = tester.state<ScrollableState>(scrollable);
        scrollState.position.jumpTo(500);
        await tester.pump();
        expect(scrollState.position.pixels, greaterThan(0));

        // Re-tap active Library bottom dock tab -> scrolls back to 0.0
        container.read(navigationBackProvider.notifier).triggerTabScrollToTop(0);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(scrollState.position.pixels, 0.0);

        // Scroll again and re-tap active Tracks sub-tab -> scrolls back to 0.0
        scrollState.position.jumpTo(400);
        await tester.pump();
        expect(scrollState.position.pixels, greaterThan(0));
        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('library_tab_bar')),
            matching: find.text(const AppStrings(AppLanguage.en).subTabTracks),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(scrollState.position.pixels, 0.0);
      },
    );

    testWidgets(
      'PlayerHost rejects diagonal bottom-left swipe without shifting open player',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final track = _track(1, 'Song');
        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(
              () => _StubPlaybackController(
                PlaybackStateData(currentTrack: track, queue: [track]),
              ),
            ),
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
            child: MaterialApp(
              themeAnimationDuration: Duration.zero,
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.byKey(const Key('floating_mini_player_bar')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));

        final fullRect = const Offset(0, 0) & const Size(390, 844);
        final surface = find.byKey(const Key('player_host_surface'));
        expect(tester.getRect(surface), fullRect);

        // Diagonal bottom-left gesture: dx=-40, dy=20 (ratio 0.5 < 1.35)
        final gesture = await tester.startGesture(const Offset(200, 300));
        await gesture.moveBy(const Offset(-40, 20));
        await tester.pump();
        expect(tester.getRect(surface), fullRect);
        await gesture.cancel();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.getRect(surface), fullRect);
      },
    );

    testWidgets(
      'Favoriler detail shows sort pill, drag handles, heart toggle, and keeps MultiSelectActionBar pinned after scroll',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final favTracks = [for (var i = 1; i <= 25; i++) _track(i, 'Fav $i')];
        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(
              () => _StubPlaybackController(const PlaybackStateData()),
            ),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.tr)),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              themeAnimationDuration: Duration.zero,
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

        expect(find.byKey(const Key('playlist_sort_btn')), findsOneWidget);
        expect(
          find.byKey(const Key('playlist_custom_reorder_list')),
          findsOneWidget,
        );
        expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
        expect(
          find.byWidgetPredicate(
            (w) => w is ReorderableDelayedDragStartListener,
          ),
          findsWidgets,
        );
        expect(find.byKey(const Key('favorites_row_heart_1')), findsOneWidget);

        // Enter multi-select via top ⋮ menu ("Parça seç") since long-press reorders under custom order
        await tester.tap(find.byKey(const Key('playlist_detail_more_btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('playlist_menu_select_tracks')));
        await tester.pumpAndSettle();
        final bar = find.byType(MultiSelectActionBar);
        expect(bar, findsOneWidget);
        final topBeforeScroll = tester.getTopLeft(bar).dy;

        // Scroll down and verify MultiSelectActionBar stays pinned at top
        await tester.drag(
          find.byKey(const Key('playlist_custom_reorder_list')),
          const Offset(0, -600),
        );
        await tester.pumpAndSettle();
        expect(bar, findsOneWidget);
        expect(tester.getTopLeft(bar).dy, topBeforeScroll);
      },
    );
  });
}
