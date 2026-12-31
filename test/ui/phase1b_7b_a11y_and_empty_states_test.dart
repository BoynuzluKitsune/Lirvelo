import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/online_consent.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/navigation/desktop_player.dart';
import 'package:lirvelo/ui/now_playing/lyrics_search_sheet.dart';
import 'package:lirvelo/ui/now_playing/now_playing_controls.dart';
import 'package:lirvelo/ui/settings/theme_gallery_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

rust.Track _track(int id, String title) => rust.Track(
  id: id,
  path: '/music/$title.flac',
  title: title,
  artist: 'Artist $id',
  album: 'Album $id',
  durationMs: 180000,
  fileSize: 1024,
  fileModified: 1,
  addedAt: 0,
  playCount: 0,
);

class _FakePlaybackController extends PlaybackController {
  _FakePlaybackController(this._initial);

  final PlaybackStateData _initial;
  bool errorCleared = false;

  @override
  Future<PlaybackStateData> build() async => _initial;

  @override
  void clearError() {
    errorCleared = true;
  }
}

Widget _harness({
  required ProviderContainer container,
  required Widget child,
  double textScale = 1.0,
  AppLanguage language = AppLanguage.en,
}) {
  return UncontrolledProviderScope(
    container: container,
    child: Consumer(
      builder: (context, ref, _) {
        final tokens = ref.watch(themeControllerProvider);
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: MaterialApp(
            themeAnimationDuration: Duration.zero,
            theme: tokens.toThemeDataFor(Brightness.light),
            darkTheme: tokens.toThemeDataFor(Brightness.dark),
            themeMode: tokens.themeMode,
            locale: Locale(language == AppLanguage.tr ? 'tr' : 'en'),
            home: Scaffold(body: child),
          ),
        );
      },
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 1B Stateful IconButton, Slider & Tab Semantics', () {
    testWidgets(
      'NowPlayingTrackMetaRow favorite tooltip reflects state dynamically',
      (tester) async {
        SharedPreferences.setMockInitialValues({'app_language_code': 'en'});
        final container = ProviderContainer();
        addTearDown(container.dispose);
        final strings = const AppStrings(AppLanguage.en);
        final tokens = container.read(themeControllerProvider);
        final track = _track(1, 'Track One');

        final actions = NowPlayingViewActions(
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

        await tester.pumpWidget(
          _harness(
            container: container,
            child: NowPlayingTrackMetaRow(
              title: track.title,
              artist: track.artist!,
              album: track.album!,
              track: track,
              isFavorite: false,
              isForeground: true,
              strings: strings,
              tokens: tokens,
              actions: actions,
            ),
          ),
        );
        expect(find.byTooltip(strings.desktopFavoriteAdd), findsOneWidget);
        expect(find.byTooltip(strings.desktopFavoriteRemove), findsNothing);

        await tester.pumpWidget(
          _harness(
            container: container,
            child: NowPlayingTrackMetaRow(
              title: track.title,
              artist: track.artist!,
              album: track.album!,
              track: track,
              isFavorite: true,
              isForeground: true,
              strings: strings,
              tokens: tokens,
              actions: actions,
            ),
          ),
        );
        expect(find.byTooltip(strings.desktopFavoriteRemove), findsOneWidget);
        expect(find.byTooltip(strings.desktopFavoriteAdd), findsNothing);
      },
    );

    testWidgets(
      'NowPlayingVolumeRow mute tooltip toggles dynamically and Slider announces percent',
      (tester) async {
        SharedPreferences.setMockInitialValues({'app_language_code': 'en'});
        final fakePlayback = _FakePlaybackController(
          const PlaybackStateData(volume: 0.65, isMuted: false),
        );
        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(() => fakePlayback),
          ],
        );
        addTearDown(container.dispose);
        final strings = const AppStrings(AppLanguage.en);
        final tokens = container.read(themeControllerProvider);

        await tester.pumpWidget(
          _harness(
            container: container,
            child: NowPlayingVolumeRow(
              volume: 0.65,
              isMuted: false,
              controller: fakePlayback,
              strings: strings,
              tokens: tokens,
            ),
          ),
        );
        expect(find.byTooltip(strings.tooltipMute), findsOneWidget);
        final slider = tester.widget<Slider>(find.byType(Slider));
        expect(slider.semanticFormatterCallback, isNotNull);
        expect(slider.semanticFormatterCallback!(0.65), '65%');

        await tester.pumpWidget(
          _harness(
            container: container,
            child: NowPlayingVolumeRow(
              volume: 0.65,
              isMuted: true,
              controller: fakePlayback,
              strings: strings,
              tokens: tokens,
            ),
          ),
        );
        expect(find.byTooltip(strings.tooltipUnmute), findsOneWidget);
      },
    );

    testWidgets(
      'ThemeBrightnessModeBar exposes selected semantics for active tab',
      (tester) async {
        SharedPreferences.setMockInitialValues({'app_language_code': 'en'});
        final container = ProviderContainer();
        addTearDown(container.dispose);
        final handle = tester.ensureSemantics();

        await tester.pumpWidget(
          _harness(
            container: container,
            child: const ThemeBrightnessModeBar(),
          ),
        );
        await tester.pumpAndSettle();

        final systemNode = tester.getSemantics(
          find.byKey(const Key('theme_mode_btn_system')),
        );
        final lightNode = tester.getSemantics(
          find.byKey(const Key('theme_mode_btn_light')),
        );
        expect(systemNode.flagsCollection.isSelected.name, 'isTrue');
        expect(lightNode.flagsCollection.isSelected.name, 'isFalse');
        handle.dispose();
      },
    );
  });

  group('Phase 7B Empty & Error States + Fail-Closed Offline Consent', () {
    testWidgets(
      'NowPlayingErrorBanner exposes rescan recovery action and labeled close button',
      (tester) async {
        SharedPreferences.setMockInitialValues({'app_language_code': 'en'});
        final fakePlayback = _FakePlaybackController(const PlaybackStateData());
        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(() => fakePlayback),
            libraryProvider.overrideWith(_EmptyLibraryController.new),
          ],
        );
        addTearDown(container.dispose);
        final strings = const AppStrings(AppLanguage.en);
        final tokens = container.read(themeControllerProvider);

        await tester.pumpWidget(
          _harness(
            container: container,
            child: NowPlayingErrorBanner(
              message: 'File missing',
              controller: fakePlayback,
              tokens: tokens,
            ),
          ),
        );
        expect(
          find.byKey(const Key('now_playing_error_rescan_btn')),
          findsOneWidget,
        );
        expect(find.byTooltip(strings.close), findsOneWidget);

        await tester.tap(find.byTooltip(strings.close));
        await tester.pump();
        expect(fakePlayback.errorCleared, isTrue);
      },
    );

    testWidgets(
      'DesktopRightPanel empty queue shows empty message without meaningless See all',
      (tester) async {
        final prev = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          SharedPreferences.setMockInitialValues({'app_language_code': 'en'});
          final container = ProviderContainer(
            overrides: [
              playbackControllerProvider.overrideWith(
                () => _FakePlaybackController(const PlaybackStateData()),
              ),
            ],
          );
          addTearDown(container.dispose);
          final strings = const AppStrings(AppLanguage.en);

          await tester.pumpWidget(
            _harness(
              container: container,
              child: SizedBox(
                height: 600,
                child: DesktopRightPanel(
                  width: 320,
                  activeTab: DesktopRightTab.queue,
                  onSelectTab: (_) {},
                  onClose: () {},
                ),
              ),
            ),
          );
          await tester.pump();

          expect(find.text(strings.desktopQueueEmpty), findsOneWidget);
          expect(find.text(strings.desktopSeeAllQueue), findsNothing);
        } finally {
          debugDefaultTargetPlatformOverride = prev;
        }
      },
    );

    testWidgets(
      'LyricsSearchSheet stays fail-closed when onlineConsent is false and offers local paste',
      (tester) async {
        SharedPreferences.setMockInitialValues({'app_language_code': 'en'});
        expect(onlineConsent.value, isFalse);
        final container = ProviderContainer();
        addTearDown(container.dispose);

        await tester.pumpWidget(
          _harness(
            container: container,
            child: LyricsSearchSheet(track: _track(7, 'Offline Track')),
          ),
        );
        await tester.pumpAndSettle();

        final strings = const AppStrings(AppLanguage.en);
        // Consent prompt is shown before any network call runs.
        expect(find.text(strings.onlineConsentTitle), findsOneWidget);
        await tester.tap(find.text(strings.cancel));
        await tester.pumpAndSettle();

        expect(onlineConsent.value, isFalse);
        expect(find.text(strings.lyricsOfflineConsentHint), findsOneWidget);
        final pasteBtn = find.byKey(const Key('lyrics_offline_paste_btn'));
        expect(pasteBtn, findsOneWidget);

        await tester.tap(pasteBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('lyrics_paste_input_field')),
          findsOneWidget,
        );
      },
    );
  });

  group('Phase 7B Windows Text Scale & Narrow Viewport Guards', () {
    for (final (lang, scale, size) in [
      (AppLanguage.tr, 1.5, const Size(1280, 720)),
      (AppLanguage.tr, 2.0, const Size(1280, 720)),
      (AppLanguage.en, 2.0, const Size(1280, 720)),
      (AppLanguage.en, 1.0, const Size(400, 270)),
    ]) {
      testWidgets(
        'DesktopPlayerBar (${lang.name}, ${scale}x, ${size.width.toInt()}x${size.height.toInt()}) has zero overflow',
        (tester) async {
          final prev = debugDefaultTargetPlatformOverride;
          debugDefaultTargetPlatformOverride = TargetPlatform.windows;
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });
          try {
            SharedPreferences.setMockInitialValues({
              'app_language_code': lang == AppLanguage.tr ? 'tr' : 'en',
            });
            final container = ProviderContainer(
              overrides: [
                playbackControllerProvider.overrideWith(
                  () => _FakePlaybackController(
                    PlaybackStateData(
                      currentTrack: _track(42, 'Long Responsive Title'),
                    ),
                  ),
                ),
              ],
            );
            addTearDown(container.dispose);

            await tester.pumpWidget(
              _harness(
                container: container,
                textScale: scale,
                language: lang,
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: DesktopPlayerBar(
                    artworkKey: GlobalKey(),
                    panelOpen: false,
                    activePanelTab: DesktopRightTab.queue,
                    onToggleQueue: () {},
                    onToggleLyrics: () {},
                    compact: size.width < 600,
                  ),
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);
          } finally {
            debugDefaultTargetPlatformOverride = prev;
          }
        },
      );
    }
  });
}

class _EmptyLibraryController extends LibraryController {
  @override
  Future<LibraryState> build() async =>
      const LibraryState(permission: 'granted');

  @override
  Future<void> scan() async {}
}
