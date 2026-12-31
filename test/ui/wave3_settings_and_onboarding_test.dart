import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/onboarding/onboarding_screen.dart';
import 'package:lirvelo/ui/settings/appearance_settings_screen.dart';
import 'package:lirvelo/ui/settings/audio_settings_screen.dart';
import 'package:lirvelo/ui/settings/backup_settings_screen.dart';
import 'package:lirvelo/ui/settings/library_settings_screen.dart';
import 'package:lirvelo/ui/settings/lyrics_settings_screen.dart';
import 'package:lirvelo/ui/settings/settings_tab.dart';
import 'package:lirvelo/ui/settings/theme_gallery_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubLibraryController extends LibraryController {
  _StubLibraryController(this._initial);
  final LibraryState _initial;

  @override
  Future<LibraryState> build() async => _initial;

  @override
  Future<void> requestPermission() async {}
}

class _StubPlaybackController extends PlaybackController {
  @override
  Future<PlaybackStateData> build() async => const PlaybackStateData();
}

class _NoopLyricsController extends LyricsController {
  @override
  LyricsState build() => const LyricsState();
}

rust.Track _dupTrack(int id, String title, String path) => rust.Track(
  id: id,
  path: path,
  title: title,
  artist: 'Artist A',
  album: 'Album A',
  durationMs: 210000,
  format: 'FLAC',
  sampleRate: 44100,
  bitDepth: 16,
  fileModified: 1000,
  addedAt: 1000,
  playCount: 0,
);

Widget _app({
  required ProviderContainer container,
  required Widget home,
}) {
  return UncontrolledProviderScope(
    container: container,
    child: Consumer(
      builder: (_, ref, _) {
        final tokens = ref.watch(themeControllerProvider);
        return MaterialApp(
          themeAnimationDuration: Duration.zero,
          theme: tokens.toThemeDataFor(Brightness.light),
          darkTheme: tokens.toThemeDataFor(Brightness.dark),
          themeMode: tokens.themeMode,
          home: home,
        );
      },
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Wave 3 — Appearance split, Progress sheet & Surface/Glow', () {
    testWidgets(
      'AppearanceSettingsScreen opens ThemeGallery, StyleSheet, ProgressSheet, SurfaceAndGlow, and InterfaceMotion',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final container = ProviderContainer();
        addTearDown(container.dispose);

        await tester.pumpWidget(
          _app(container: container, home: const AppearanceSettingsScreen()),
        );
        await tester.pumpAndSettle();

        // Open unified Player style sheet (05-1)
        await tester.tap(
          find.byKey(const Key('settings_open_now_playing_style_row')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('now_playing_style_sheet')), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('now_playing_style_option_classic')),
        );
        await tester.pumpAndSettle();
        expect(
          container.read(appSettingsProvider).nowPlayingStyle,
          NowPlayingStyle.classic,
        );

        // Open Progress Bar Style sheet (09-2)
        await tester.tap(
          find.byKey(const Key('settings_open_progress_bar_sheet_row')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('progress_bar_style_sheet')), findsOneWidget);
        for (final style in ProgressBarStyle.values) {
          expect(
            find.byKey(Key('progress_bar_option_${style.name}')),
            findsOneWidget,
          );
        }
        await tester.tap(find.byKey(const Key('progress_bar_option_waveform')));
        await tester.pumpAndSettle();
        expect(
          container.read(themeControllerProvider).progressBarStyle,
          ProgressBarStyle.waveform,
        );

        // Open Surface & Glow (09-3) and verify independent caption
        final surfaceRow = find.byKey(const Key('settings_surface_finish_row'));
        await tester.scrollUntilVisible(
          surfaceRow,
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(surfaceRow);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('surface_glow_hero_preview')), findsOneWidget);
        expect(
          find.text(container.read(stringsProvider).coverGlowIndependentNote),
          findsOneWidget,
        );
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pumpAndSettle();

        // Open Interface & Motion (08-3)
        final motionRow = find.byKey(
          const Key('settings_interface_motion_row'),
        );
        await tester.scrollUntilVisible(
          motionRow,
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(motionRow);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('settings_alphabet_scroller_switch')),
          findsOneWidget,
        );
        final reduceMotionSwitch = find.byKey(
          const Key('settings_reduce_motion_switch'),
        );
        await tester.scrollUntilVisible(
          reduceMotionSwitch,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(reduceMotionSwitch, findsOneWidget);
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pumpAndSettle();

        // Open Theme Gallery (09-1)
        await tester.scrollUntilVisible(
          find.byKey(const Key('settings_open_theme_gallery_card')),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(
          find.byKey(const Key('settings_open_theme_gallery_card')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ThemeGalleryScreen), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);
        expect(tester.hasRunningAnimations, isFalse);
      },
    );
  });

  group('Wave 3 — Audio EQ, Lyrics, Library & Backup', () {
    testWidgets(
      'AudioSettingsScreen renders inline 5-band EQ and LyricsSettingsScreen renders progress & actions',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(_StubPlaybackController.new),
            lyricsControllerProvider.overrideWith(_NoopLyricsController.new),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          _app(container: container, home: const AudioSettingsScreen()),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('eq_band_slider_0')), findsOneWidget);
        expect(find.byKey(const Key('eq_band_slider_4')), findsOneWidget);
        expect(find.text('+12'), findsOneWidget);
        expect(find.text('-12'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(
          _app(container: container, home: const LyricsSettingsScreen()),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('bulk_lyrics_start_btn')), findsOneWidget);
        expect(
          find.byKey(const Key('clear_auto_lyrics_cache_btn')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'LibrarySettingsScreen shows duplicate count under title and BackupSettingsScreen shows proportional storage bar',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(
              () => _StubLibraryController(
                LibraryState(
                  permission: 'granted',
                  tracks: [
                    _dupTrack(1, 'Same Song', '/music/a.flac'),
                    _dupTrack(2, 'Same Song', '/music/b.flac'),
                  ],
                ),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          _app(container: container, home: const LibrarySettingsScreen()),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('lib_filter_dur_0')), findsOneWidget);
        expect(find.byKey(const Key('lib_filter_dur_30')), findsOneWidget);
        expect(find.byKey(const Key('lib_filter_dur_60')), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(
          _app(container: container, home: const BackupSettingsScreen()),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('backup_storage_bar')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Wave 3 — Language sheet scroll preservation & About bottom sheet', () {
    testWidgets(
      'SettingsTab language sheet keeps English first and preserves scroll position when switching',
      (tester) async {
        tester.view.physicalSize = const Size(360, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(
              () => _StubLibraryController(
                const LibraryState(permission: 'granted'),
              ),
            ),
            playbackControllerProvider.overrideWith(_StubPlaybackController.new),
            lyricsControllerProvider.overrideWith(_NoopLyricsController.new),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          _app(container: container, home: const SettingsTab()),
        );
        await tester.pumpAndSettle();

        final listView = find.byKey(const Key('settings_root_listview'));
        final listScrollable = find
            .descendant(
              of: listView,
              matching: find.byType(Scrollable),
            )
            .first;
        final langRow = find.byKey(const Key('settings_hub_language'));
        await tester.scrollUntilVisible(
          langRow,
          120,
          scrollable: listScrollable,
        );
        await tester.pumpAndSettle();
        final scrollState = tester.state<ScrollableState>(listScrollable);
        final offsetBefore = scrollState.position.pixels;

        await tester.tap(langRow);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('settings_language_sheet')), findsOneWidget);
        final enOpt = find.byKey(const Key('settings_language_option_en'));
        final trOpt = find.byKey(const Key('settings_language_option_tr'));
        expect(
          tester.getTopLeft(enOpt).dy,
          lessThan(tester.getTopLeft(trOpt).dy),
        );
        await tester.tap(trOpt);
        await tester.pumpAndSettle();

        expect(container.read(appLanguageProvider), AppLanguage.tr);
        expect(scrollState.position.pixels, closeTo(offsetBefore, 2.0));

        // Open About bottom sheet (12-2)
        final aboutRow = find.byKey(const Key('settings_hub_about'));
        await tester.ensureVisible(aboutRow);
        await tester.tap(aboutRow);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('about_lirvelo_dialog')), findsOneWidget);
        expect(find.byKey(const Key('about_github_repo_tile')), findsOneWidget);
        expect(find.text('Lisans: GNU GPL-3.0'), findsOneWidget);
      },
    );
  });

  group('Wave 3 — Onboarding permission denied & width matrix', () {
    for (final width in [320.0, 412.0]) {
      for (final lang in [AppLanguage.tr, AppLanguage.en]) {
        testWidgets(
          'OnboardingScreen (${width.toInt()}dp, ${lang.name}) hides track count when permission not granted and uses ProgressBar sheet on Step 3',
          (tester) async {
            SharedPreferences.setMockInitialValues({
              'app_language_code': lang.name,
            });
            tester.view.physicalSize = Size(width, 800);
            tester.view.devicePixelRatio = 1.0;
            addTearDown(() {
              tester.view.resetPhysicalSize();
              tester.view.resetDevicePixelRatio();
            });

            final container = ProviderContainer(
              overrides: [
                libraryProvider.overrideWith(
                  () => _StubLibraryController(
                    const LibraryState(
                      permission: 'denied',
                      tracks: [],
                    ),
                  ),
                ),
                playbackControllerProvider.overrideWith(
                  _StubPlaybackController.new,
                ),
              ],
            );
            addTearDown(container.dispose);

            await tester.pumpWidget(
              _app(container: container, home: const OnboardingScreen()),
            );
            await tester.pumpAndSettle();

            // Step 1: English first
            final enBtn = find.byKey(const Key('onboarding_lang_en'));
            final trBtn = find.byKey(const Key('onboarding_lang_tr'));
            expect(
              tester.getTopLeft(enBtn).dx,
              lessThan(tester.getTopLeft(trBtn).dx),
            );
            expect(tester.takeException(), isNull);

            // Step 2: permission denied -> shows request button, hides track count card
            await tester.tap(find.byKey(const Key('onboarding_next_btn')));
            await tester.pumpAndSettle();
            expect(
              find.byKey(const Key('onboarding_grant_permission_btn')),
              findsOneWidget,
            );
            expect(
              find.byKey(const Key('onboarding_live_scan_card')),
              findsNothing,
            );
            expect(tester.takeException(), isNull);

            // Step 3: progress bar preview row opens bottom sheet
            await tester.tap(find.byKey(const Key('onboarding_next_btn')));
            await tester.pumpAndSettle();
            await tester.tap(find.byKey(const Key('onboarding_progress_bar_row')));
            await tester.pumpAndSettle();
            expect(
              find.byKey(const Key('progress_bar_style_sheet')),
              findsOneWidget,
            );
            await tester.tap(
              find.byKey(const Key('progress_bar_option_analogRuler')),
            );
            await tester.pumpAndSettle();
            expect(
              container.read(themeControllerProvider).progressBarStyle,
              ProgressBarStyle.analogRuler,
            );
            expect(tester.takeException(), isNull);

            // Step 4: static vinyl + 4-row summary + no support footnote
            await tester.tap(find.byKey(const Key('onboarding_next_btn')));
            await tester.pumpAndSettle();
            expect(find.byKey(const Key('onboarding_step4_vinyl')), findsOneWidget);
            expect(
              find.byKey(const Key('onboarding_summary_card')),
              findsOneWidget,
            );
            expect(
              find.byKey(const Key('onboarding_support_footnote')),
              findsNothing,
            );
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  });
}
