import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sonea/core/app_lifecycle_provider.dart';
import 'package:sonea/l10n/app_strings.dart';
import 'package:sonea/library/library_controller.dart';
import 'package:sonea/playback/lyrics_controller.dart';
import 'package:sonea/playback/playback_backend.dart';
import 'package:sonea/playback/playback_controller.dart';
import 'package:sonea/src/rust/api/library.dart' as rust;
import 'package:sonea/theme/sonea_theme_tokens.dart';
import 'package:sonea/theme/theme_controller.dart';
import 'package:sonea/ui/components/artwork_thumbnail.dart';
import 'package:sonea/ui/mini_player/floating_mini_player.dart';
import 'package:sonea/ui/navigation/main_navigation_shell.dart';
import 'package:sonea/ui/now_playing/now_playing_screen.dart';
import 'package:sonea/ui/settings/appearance_settings_screen.dart';
import 'package:sonea/ui/settings/settings_widgets.dart';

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

class _StubPlaybackController extends PlaybackController {
  _StubPlaybackController(this._initial);
  final PlaybackStateData _initial;

  @override
  Future<PlaybackStateData> build() async => _initial;
}

class _NoopLyricsController extends LyricsController {
  @override
  LyricsState build() => const LyricsState();
}

rust.Track _sampleTrack() => const rust.Track(
      id: 101,
      path: '/music/test.flac',
      title: 'Uzun ve Anlamlı Bir Şarkı Başlığı Örneği Ki Taşsın Ekrandan',
      artist: 'Sanatçı',
      album: 'Albüm',
      durationMs: 210000,
      format: 'FLAC',
      fileSize: 24000000,
      fileModified: 1700000000,
      addedAt: 1700000000,
      playCount: 0,
    );

void main() {
  group('Sprint 3 Motion, Reduce Motion & Performance', () {
    test('ThemeController persists reduceMotion and resets cleanly', () async {
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer();
      addTearDown(container.dispose);

      // Default is false.
      expect(container.read(themeControllerProvider).reduceMotion, isFalse);

      await container
          .read(themeControllerProvider.notifier)
          .setReduceMotion(true);
      expect(container.read(themeControllerProvider).reduceMotion, isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('theme_reduce_motion'), isTrue);

      // Preserved across pack & mode changes.
      await container
          .read(themeControllerProvider.notifier)
          .selectPack('wada_340');
      expect(container.read(themeControllerProvider).reduceMotion, isTrue);

      // Reset clears reduceMotion.
      await container
          .read(themeControllerProvider.notifier)
          .resetToDefaults();
      expect(container.read(themeControllerProvider).reduceMotion, isFalse);
      expect(prefs.getBool('theme_reduce_motion'), isNull);
    });

    test('toThemeData switches pageTransitionsTheme based on reduceMotion', () {
      final standard = SoneaThemePalette.wada255.dark.toThemeData();
      expect(
        standard.pageTransitionsTheme.builders[TargetPlatform.android],
        isA<SoneaCupertinoPageTransitionsBuilder>(),
      );

      final reduced = SoneaThemePalette.wada255.dark
          .copyWith(reduceMotion: true)
          .toThemeData();
      expect(
        reduced.pageTransitionsTheme.builders[TargetPlatform.android],
        isNot(isA<SoneaCupertinoPageTransitionsBuilder>()),
      );
    });

    testWidgets(
      'AppearanceSettingsScreen toggles reduceMotion in TR and EN',
      (tester) async {
        SharedPreferences.setMockInitialValues({'app_language_code': 'tr'});
        final container = ProviderContainer();
        addTearDown(container.dispose);
        await container
            .read(appLanguageProvider.notifier)
            .setLanguage(AppLanguage.tr);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: Consumer(
              builder: (context, ref, _) {
                final tokens = ref.watch(themeControllerProvider);
                return MaterialApp(
                  theme: tokens.toThemeData(),
                  home: const AppearanceSettingsScreen(),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        final switchFinder =
            find.byKey(const Key('settings_reduce_motion_switch'));
        await tester.scrollUntilVisible(
          switchFinder,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(switchFinder);
        await tester.pumpAndSettle();
        expect(find.text('Düşük Güç Modu'), findsOneWidget);
        expect(container.read(themeControllerProvider).reduceMotion, isFalse);

        await tester.tap(switchFinder);
        await tester.pumpAndSettle();
        expect(container.read(themeControllerProvider).reduceMotion, isTrue);

        // Switching to EN updates label cleanly.
        await container
            .read(appLanguageProvider.notifier)
            .setLanguage(AppLanguage.en);
        await tester.pumpAndSettle();
        expect(find.text('Reduce Motion'), findsOneWidget);
      },
    );

    testWidgets(
      'NowPlayingScreen dismisses on vertical drag down past threshold',
      (tester) async {
        SharedPreferences.setMockInitialValues({'app_language_code': 'tr'});
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final t1 = _sampleTrack();
        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(
              () => _StubPlaybackController(
                PlaybackStateData(
                  currentTrack: t1,
                  queue: [t1],
                  currentIndex: 0,
                  isPlaying: false,
                ),
              ),
            ),
            libraryProvider.overrideWith(
              () => _StubLibraryController(
                LibraryState(permission: 'granted', tracks: [t1]),
              ),
            ),
            lyricsControllerProvider.overrideWith(_NoopLyricsController.new),
          ],
        );
        addTearDown(container.dispose);
        await container
            .read(appLanguageProvider.notifier)
            .setLanguage(AppLanguage.tr);
        await container.read(playbackControllerProvider.future);
        await container.read(libraryProvider.future);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              themeAnimationDuration: Duration.zero,
              theme: SoneaThemePalette.wada255.dark.toThemeData(),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Tap MiniPlayer bar to push NowPlayingScreen.
        await tester.tap(find.byKey(const Key('floating_mini_player_bar')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(NowPlayingScreen), findsOneWidget);
        expect(find.byType(FloatingMiniPlayer), findsOneWidget);

        // Small vertical nudge (< threshold) snaps back without dismissing.
        final dismissHandle =
            find.byKey(const Key('now_playing_dismiss_handle'));
        await tester.drag(dismissHandle, const Offset(0, 40));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(NowPlayingScreen), findsOneWidget);

        // Large downward drag (> threshold) pops NowPlayingScreen.
        await tester.drag(dismissHandle, const Offset(0, 180));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(NowPlayingScreen), findsNothing);
      },
    );

    testWidgets(
      'MarqueeTitleText pauses marquee scrolling when disabled or backgrounded',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 120,
                child: MarqueeTitleText(
                  text:
                      'A Very Long Song Title That Exceeds Available Horizontal Width Easily',
                  style: TextStyle(fontSize: 20),
                  enabled: true,
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(SingleChildScrollView), findsOneWidget);

        // Disable via Reduce Motion / background pause.
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 120,
                child: MarqueeTitleText(
                  text:
                      'A Very Long Song Title That Exceeds Available Horizontal Width Easily',
                  style: TextStyle(fontSize: 20),
                  enabled: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(SingleChildScrollView), findsNothing);
      },
    );

    test('appForegroundProvider defaults to true and updates cleanly', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(container.read(appForegroundProvider), isTrue);
      container.read(appForegroundProvider.notifier).setForeground(false);
      expect(container.read(appForegroundProvider), isFalse);
    });

    testWidgets(
      'Queue sheet renders ArtworkThumbnail, More sheet is grouped, and Artist/Album subtitle taps jump to Library',
      (tester) async {
        SharedPreferences.setMockInitialValues({'app_language_code': 'tr'});
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final t1 = _sampleTrack();
        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(
              () => _StubPlaybackController(
                PlaybackStateData(
                  currentTrack: t1,
                  queue: [t1],
                  currentIndex: 0,
                  isPlaying: false,
                ),
              ),
            ),
            libraryProvider.overrideWith(
              () => _StubLibraryController(
                LibraryState(permission: 'granted', tracks: [t1]),
              ),
            ),
            lyricsControllerProvider.overrideWith(_NoopLyricsController.new),
          ],
        );
        addTearDown(container.dispose);
        await container
            .read(appLanguageProvider.notifier)
            .setLanguage(AppLanguage.tr);
        await container.read(playbackControllerProvider.future);
        await container.read(libraryProvider.future);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              themeAnimationDuration: Duration.zero,
              theme: SoneaThemePalette.wada255.dark.toThemeData(),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Open NowPlayingScreen.
        await tester.tap(find.byKey(const Key('floating_mini_player_bar')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(NowPlayingScreen), findsOneWidget);

        // 1. Queue bottom sheet renders header count and ArtworkThumbnail (no music_note_rounded).
        await tester.tap(
          find.descendant(
            of: find.byType(NowPlayingScreen),
            matching: find.byIcon(Icons.queue_music_rounded),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('Oynatma Sırası (1)'), findsOneWidget);
        expect(find.byIcon(Icons.music_note_rounded), findsNothing);
        expect(
          find.descendant(
            of: find.byType(ReorderableListView),
            matching: find.byType(ArtworkThumbnail),
          ),
          findsOneWidget,
        );
        await tester.tap(find.byIcon(Icons.close_rounded).first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // 2. More Actions sheet displays grouped blocks & track header ArtworkThumbnail.
        await tester.tap(find.byIcon(Icons.more_vert_rounded));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('KÜTÜPHANE VE SIRA'), findsOneWidget);
        expect(find.text('SES'), findsOneWidget);
        expect(find.text('PARÇA'), findsOneWidget);
        expect(
          find.byKey(const Key('now_playing_menu_add_playlist')),
          findsOneWidget,
        );
        await tester.tapAt(const Offset(10, 10));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        // 3. Tapping Artist name directly pops NowPlayingScreen & jumps to Artist Detail.
        await tester.tap(find.byKey(const Key('now_playing_artist_tap')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        expect(find.byType(NowPlayingScreen), findsNothing);
        expect(
          find.byKey(const Key('library_artist_detail_view')),
          findsOneWidget,
        );

        // 4. Re-open NowPlayingScreen and tap Album name directly -> jumps to Album Detail.
        await tester.tap(find.byKey(const Key('floating_mini_player_bar')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.tap(find.byKey(const Key('now_playing_album_tap')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        expect(find.byType(NowPlayingScreen), findsNothing);
        expect(
          find.byKey(const Key('library_album_detail_view')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'About Sonea dialog opens GitHub Issue and Repository URLs via native channel',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final calls = <MethodCall>[];
        const channel = MethodChannel('com.sonea.app/library');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (call) async {
            if (call.method == 'getDeviceDiagnostics') {
              return <String, String>{
                'androidVersion': 'Android 15 (API 35)',
                'deviceModel': 'Pixel 8',
              };
            }
            calls.add(call);
            return true;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final strings = AppStrings(AppLanguage.tr);
        final tokens = SoneaThemePalette.wada255.dark;

        await tester.pumpWidget(
          MaterialApp(
            theme: tokens.toThemeData(),
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () =>
                      showAboutSoneaDialog(context, strings, tokens),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('about_report_issue_tile')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('about_github_repo_tile')));
        await tester.pumpAndSettle();

        final sponsorsTile = find.byKey(const Key('about_github_sponsors_tile'));
        await tester.ensureVisible(sponsorsTile);
        await tester.pumpAndSettle();
        await tester.tap(sponsorsTile);
        await tester.pumpAndSettle();

        final bmcTile = find.byKey(const Key('about_buy_me_a_coffee_tile'));
        await tester.ensureVisible(bmcTile);
        await tester.pumpAndSettle();
        await tester.tap(bmcTile);
        await tester.pumpAndSettle();

        expect(calls.length, 4);
        expect(calls[0].method, 'openExternalUrl');
        final issueArgs = Map<Object?, Object?>.from(calls[0].arguments as Map);
        final issueUrl = issueArgs['url'] as String;
        expect(issueUrl, startsWith('$kSoneaGithubNewBugBaseUrl?'));
        expect(issueUrl, contains('template=bug_report.md'));
        final body = Uri.parse(issueUrl).queryParameters['body']!;
        expect(body, contains(kSoneaVersionFull));
        expect(body, contains('Android 15 (API 35)'));
        expect(calls[1].method, 'openExternalUrl');
        expect(calls[1].arguments, {'url': kSoneaGithubRepoUrl});
        expect(calls[2].method, 'openExternalUrl');
        expect(calls[2].arguments, {'url': kSoneaGithubSponsorsUrl});
        expect(calls[3].method, 'openExternalUrl');
        expect(calls[3].arguments, {'url': kSoneaBuyMeACoffeeUrl});
      },
    );
  });
}
