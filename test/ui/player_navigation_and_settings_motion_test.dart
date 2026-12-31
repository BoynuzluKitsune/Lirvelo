import 'package:lirvelo/playback/sleep_timer_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/components/lirvelo_glass_surface.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/mini_player/floating_mini_player.dart';
import 'package:lirvelo/ui/navigation/main_navigation_shell.dart';
import 'package:lirvelo/ui/navigation/navigation_back_controller.dart';
import 'package:lirvelo/ui/navigation/player_host.dart';
import 'package:lirvelo/ui/now_playing/now_playing_screen.dart';
import 'package:lirvelo/ui/playlists/playlists_tab.dart';
import 'package:lirvelo/ui/settings/appearance_settings_screen.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';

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

  int pauses = 0;
  (int, int)? reorder;

  @override
  Future<void> pause() async => pauses++;

  @override
  Future<void> reorderQueue(int oldIndex, int newIndex) async {
    reorder = (oldIndex, newIndex);
  }
}

class _NoopLyricsController extends LyricsController {
  @override
  LyricsState build() => const LyricsState();
}

rust.Track _sampleTrack({
  int id = 101,
  String title = 'Uzun ve Anlamlı Bir Şarkı Başlığı Örneği Ki Taşsın Ekrandan',
}) => rust.Track(
  id: id,
  path: '/music/$id.flac',
  title: title,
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
  testWidgets('corner style updates the mini-player surface and artwork', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final track = _sampleTrack(title: 'Alpha');
    final container = ProviderContainer(
      overrides: [
        playbackControllerProvider.overrideWith(
          () => _StubPlaybackController(
            PlaybackStateData(
              currentTrack: track,
              currentIndex: 0,
              queue: [track],
            ),
          ),
        ),
        libraryProvider.overrideWith(
          () => _StubLibraryController(
            LibraryState(permission: 'granted', tracks: [track]),
          ),
        ),
        lyricsControllerProvider.overrideWith(_NoopLyricsController.new),
      ],
    );
    addTearDown(container.dispose);
    final style = ValueNotifier<double>(4);
    addTearDown(style.dispose);
    await container.read(playbackControllerProvider.future);
    await container.read(libraryProvider.future);

    Future<void> mount(Widget home) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: ValueListenableBuilder<double>(
            valueListenable: style,
            builder: (_, radius, _) => MaterialApp(
              themeAnimationDuration: Duration.zero,
              theme: LirveloThemePalette.wada255.dark
                  .copyWith(cornerRadius: radius)
                  .toThemeData(),
              home: home,
            ),
          ),
        ),
      );
      await tester.pump();
    }

    final mini = find.byKey(const Key('floating_mini_player_bar'));
    final miniClip = find
        .descendant(of: mini, matching: find.byType(ClipRRect))
        .first;
    final art = find.byKey(const Key('persistent_player_artwork'));
    double surfaceRadius() =>
        (tester.widget<ClipRRect>(miniClip).borderRadius as BorderRadius)
            .topLeft
            .x;
    double hostedRadius() {
      final textureSize = tester.getSize(art);
      final rrect = tester.widget<ClipRRect>(art).clipper!.getClip(textureSize);
      return rrect.tlRadiusX * tester.getRect(art).width / textureSize.width;
    }

    const modes = [(4.0, 4.0, 2.0), (12.0, 12.0, 8.0), (20.0, 20.0, 14.0)];
    await mount(Scaffold(body: FloatingMiniPlayer(onOpen: () {})));
    for (final (setting, outer, cover) in modes) {
      style.value = setting;
      await tester.pump();
      expect(surfaceRadius(), outer);
      final thumbnail = find.descendant(
        of: mini,
        matching: find.byType(ArtworkThumbnail),
      );
      expect(tester.widget<ArtworkThumbnail>(thumbnail).radius, cover);
    }

    await mount(const MainNavigationShell());
    for (final (setting, outer, cover) in modes) {
      style.value = setting;
      await tester.pump();
      expect(surfaceRadius(), outer);
      final dock = tester.widget<LirveloGlassSurface>(
        find.byKey(const Key('floating_nav_dock')),
      );
      expect(
        tester.widget<ClipRRect>(miniClip).borderRadius,
        dock.borderRadius,
      );
      expect(hostedRadius(), closeTo(cover, 0.01));
      final progress = find.descendant(
        of: miniClip,
        matching: find.byType(LinearProgressIndicator),
      );
      expect(
        tester.getTopLeft(progress).dx,
        closeTo(tester.getTopLeft(miniClip).dx, 0.5),
      );
      expect(
        tester.getBottomLeft(progress).dy,
        closeTo(tester.getBottomLeft(miniClip).dy, 0.5),
      );
    }

    await tester.tap(mini);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final surface = find.byKey(const Key('player_host_surface'));
    double transitioningSurfaceRadius() {
      final box = tester.widget<Positioned>(surface).child as DecoratedBox;
      return ((box.decoration as BoxDecoration).borderRadius! as BorderRadius)
          .topLeft
          .x;
    }

    expect(transitioningSurfaceRadius(), inExclusiveRange(0, 26));
    expect(hostedRadius(), inExclusiveRange(14, 26));
    await tester.pump(const Duration(milliseconds: 450));
    expect(transitioningSurfaceRadius(), 0);
    expect(hostedRadius(), closeTo(26, 0.01));
  });

  for (final language in AppLanguage.values) {
    testWidgets(
      'player recovers from custom timer insets and isolates ticks ($language)',
      (tester) async {
        Future<void> settle() async {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 450));
          await tester.pump();
        }

        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetViewInsets);
        final track = _sampleTrack(title: 'Alpha');
        final playback = _StubPlaybackController(
          PlaybackStateData(
            currentTrack: track,
            currentIndex: 0,
            queue: [
              track,
              _sampleTrack(id: 102, title: 'Beta'),
              _sampleTrack(id: 103, title: 'Gamma'),
            ],
          ),
        );
        var now = DateTime(2026);
        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(() => playback),
            libraryProvider.overrideWith(
              () => _StubLibraryController(
                LibraryState(permission: 'granted', tracks: [track]),
              ),
            ),
            lyricsControllerProvider.overrideWith(_NoopLyricsController.new),
            sleepTimerClockProvider.overrideWithValue(() => now),
            stringsProvider.overrideWithValue(AppStrings(language)),
          ],
        );
        addTearDown(container.dispose);
        await container.read(playbackControllerProvider.future);
        await container.read(libraryProvider.future);
        final palette = LirveloThemePalette.wada255;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: (language == AppLanguage.tr ? palette.dark : palette.light)
                  .toThemeData(),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(1.25)),
                child: child!,
              ),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await settle();
        await tester.tap(find.byKey(const Key('floating_mini_player_bar')));
        await settle();
        final strings = AppStrings(language);
        final timerButton = find.byTooltip(strings.menuSleepTimer);
        final artwork = find.byKey(const Key('persistent_player_artwork'));
        final anchor = find.byKey(
          tester
              .widget<NowPlayingScreen>(find.byType(NowPlayingScreen))
              .artworkAnchor!,
        );
        final artworkSize = tester.getSize(anchor);
        final artworkRect = tester.getRect(artwork);
        expect(artworkRect.width, greaterThan(200));
        for (var i = 0; i < 3; i++) {
          await tester.tap(timerButton);
          await settle();
          final custom = find.text(strings.sleepCustom);
          await tester.ensureVisible(custom);
          await tester.tap(custom);
          await settle();
          tester.view.viewInsets = const FakeViewPadding(bottom: 300);
          await settle();
          expect(find.byType(TextField), findsOneWidget);
          expect(tester.takeException(), isNull);
          final anchored = tester.getRect(anchor);
          final painted = tester.getRect(artwork);
          expect(anchored.width, closeTo(anchored.height, 0.5));
          expect(painted.left, closeTo(anchored.left, 0.5));
          expect(painted.top, closeTo(anchored.top, 0.5));
          expect(painted.width, closeTo(anchored.width, 0.5));
          expect(painted.height, closeTo(anchored.height, 0.5));
          await tester.tap(find.widgetWithText(TextButton, strings.cancel));
          await settle();
          tester.view.resetViewInsets();
          await settle();
          expect(tester.getSize(anchor), artworkSize);
          final recovered = tester.getRect(artwork);
          expect(recovered.topLeft.dx, closeTo(artworkRect.left, 0.5));
          expect(recovered.topLeft.dy, closeTo(artworkRect.top, 0.5));
          expect(recovered.width, closeTo(artworkRect.width, 0.5));
          expect(recovered.height, closeTo(artworkRect.height, 0.5));
        }

        await tester.tap(timerButton);
        await settle();
        await tester.tap(find.text(strings.sleepMinutes(15)));
        await settle();
        expect(find.text('15:00'), findsOneWidget);
        var screenBuilds = 0;
        var badgeBuilds = 0;
        final previousHook = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previousHook?.call(element, builtOnce);
          if (element.widget is NowPlayingScreen) screenBuilds++;
          if (element.widget.key == const Key('sleep_timer_badge')) {
            badgeBuilds++;
          }
        };
        addTearDown(() => debugOnRebuildDirtyWidget = previousHook);
        now = now.add(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('14:59'), findsOneWidget);
        expect(screenBuilds, 0);
        expect(badgeBuilds, 1);
        final lifecycle = container.read(appForegroundProvider.notifier);
        lifecycle.setForeground(false);
        now = now.add(const Duration(minutes: 15));
        lifecycle.setForeground(true);
        await tester.pump();
        expect(find.byKey(const Key('sleep_timer_countdown')), findsNothing);
        expect(playback.pauses, 1);

        await tester.tap(timerButton);
        await settle();
        await tester.tap(find.text(strings.sleepMinutes(15)));
        await settle();
        await tester.tap(timerButton);
        await settle();
        final cancel = find.text(strings.cancelTimer);
        await tester.ensureVisible(cancel);
        await tester.tap(cancel);
        await settle();
        expect(find.byKey(const Key('sleep_timer_countdown')), findsNothing);

        await tester.tap(find.text(strings.nowPlayingSwipeUpShortQueue));
        await settle();
        final handles = find.byType(ReorderableDragStartListener);
        // Proxy top must land inside the first row's top half (Flutter overshoot maps to index+1).
        final destination =
            tester.getCenter(handles.first) + const Offset(0, 8);
        final reorder = await tester.startGesture(
          tester.getCenter(handles.last),
        );
        await tester.pump();
        await reorder.moveBy(const Offset(0, -24));
        await tester.pump();
        await reorder.moveTo(destination);
        await tester.pump(const Duration(milliseconds: 250));
        await reorder.up();
        await settle();
        expect(find.byType(ReorderableListView), findsOneWidget);
        expect(playback.reorder, (2, 1));
      },
    );
  }

  for (final mode in ['normal', 'reduced', 'off']) {
    testWidgets('tab motion retargets with policy $mode', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer(
        overrides: [
          playbackControllerProvider.overrideWith(
            () => _StubPlaybackController(const PlaybackStateData()),
          ),
          libraryProvider.overrideWith(
            () => _StubLibraryController(
              const LibraryState(permission: 'granted'),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(playbackControllerProvider.future);
      await container.read(libraryProvider.future);
      final tokens = LirveloThemePalette.wada255.dark.copyWith(
        reduceMotion: mode == 'reduced',
        animationSpeed: mode == 'off'
            ? AnimationSpeed.off
            : AnimationSpeed.normal,
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: tokens.toThemeData(),
            home: const MainNavigationShell(),
          ),
        ),
      );
      await tester.pump();
      container.read(navigationBackProvider.notifier).initializeRootTab(0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      final tab = find.byType(PlaylistsTab, skipOffstage: false);
      final element = tester.element(tab);
      double shift() => tester
          .widget<Transform>(
            find
                .ancestor(
                  of: tab,
                  matching: find.byType(Transform, skipOffstage: false),
                )
                .last,
          )
          .transform
          .entry(0, 3);
      double opacity() => tester
          .widget<Opacity>(
            find.byWidgetPredicate(
              (widget) => widget is Opacity && widget.key == const ValueKey(1),
              skipOffstage: false,
            ),
          )
          .opacity;
      await tester.tap(find.byKey(const Key('nav_tab_1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 45));
      if (mode == 'off') {
        expect(opacity(), 1);
      } else {
        expect(opacity(), inExclusiveRange(0, 1));
      }
      if (mode == 'normal') {
        expect(shift(), inExclusiveRange(0, 8));
      } else {
        expect(shift(), 0);
      }
      await tester.tap(find.byKey(const Key('nav_tab_2')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 45));
      final reversing = opacity();
      await tester.tap(find.byKey(const Key('nav_tab_1')));
      await tester.pump();
      if (mode != 'off') expect(opacity(), closeTo(reversing, .001));
      await tester.pump(const Duration(milliseconds: 220));
      expect(opacity(), 1);
      expect(shift(), 0);
      expect(tester.element(tab), same(element));
    });
  }
  for (final mode in ['normal', 'reduced', 'off']) {
    testWidgets('persistent artwork and interrupted player motion ($mode)', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 30, bottom: 10);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final track = _sampleTrack();
      final container = ProviderContainer(
        overrides: [
          playbackControllerProvider.overrideWith(
            () => _StubPlaybackController(
              PlaybackStateData(
                currentTrack: track,
                queue: [track],
                currentIndex: 0,
              ),
            ),
          ),
          libraryProvider.overrideWith(
            () => _StubLibraryController(
              LibraryState(permission: 'granted', tracks: [track]),
            ),
          ),
          lyricsControllerProvider.overrideWith(_NoopLyricsController.new),
        ],
      );
      addTearDown(container.dispose);
      await container.read(playbackControllerProvider.future);
      await container.read(libraryProvider.future);
      final tokens = LirveloThemePalette.wada255.dark.copyWith(
        animationSpeed: mode == 'off'
            ? AnimationSpeed.off
            : AnimationSpeed.normal,
        reduceMotion: mode == 'reduced',
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: tokens.toThemeData(),
            home: const MainNavigationShell(),
          ),
        ),
      );
      await tester.pump();
      final artwork = find.byKey(const Key('persistent_player_artwork'));
      final element = tester.element(artwork);
      final mini = tester.getRect(artwork);
      final dock = tester.getRect(
        find
            .descendant(
              of: find.byType(FloatingMiniPlayer),
              matching: find.byType(ClipRRect),
            )
            .first,
      );
      final observer =
          tester.state(find.byType(PlayerHost)) as WidgetsBindingObserver;
      PredictiveBackEvent back(double p) => PredictiveBackEvent.fromMap({
        'progress': p,
        'swipeEdge': 0,
        'touchOffset': [0.0, 100.0],
      });
      expect(observer.handleStartBackGesture(back(0)), isFalse);
      await tester.tap(find.byKey(const Key('floating_mini_player_bar')));
      await tester.pump();
      Future<void> frame(int ms) async {
        await tester.pump(Duration(milliseconds: ms));
        expect(tester.element(artwork), same(element));
        expect(
          tester.getRect(artwork).overlaps(const Rect.fromLTWH(0, 0, 412, 915)),
          isTrue,
        );
      }

      if (mode == 'off') {
        expect(tester.getRect(artwork).width, greaterThan(mini.width));
        await tester.binding.handlePopRoute();
        await frame(0);
        expect(tester.getRect(artwork), mini);
        return;
      }
      await frame(50);
      final early = tester.getRect(artwork);
      await frame(70);
      if (mode == 'reduced') {
        expect(tester.getRect(artwork), early);
        await frame(60);
        final full = tester.getRect(artwork);
        final drag = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('now_playing_dismiss_handle'))),
        );
        await drag.moveBy(const Offset(0, 80));
        await frame(0);
        expect(tester.getRect(artwork), full);
        final fade = find
            .ancestor(
              of: find.byType(NowPlayingScreen),
              matching: find.byType(Opacity),
            )
            .first;
        expect(
          tester.widget<Opacity>(fade).opacity,
          closeTo(1 - 80 / (dock.center.dy - 915 / 2), .001),
        );
        expect(observer.handleStartBackGesture(back(0)), isFalse);
        await drag.cancel();
        await frame(180);
        return;
      }
      expect(early.width, greaterThan(mini.width));
      expect(tester.getRect(artwork).width, greaterThan(early.width));
      await frame(80);
      await frame(200);
      await tester.binding.handlePopRoute();
      await frame(0);
      await frame(50);
      await frame(70);
      await frame(80);
      final reversing = tester.getRect(artwork);
      container.read(widgetOpenNowPlayingProvider.notifier).requestOpen();
      await frame(0);
      expect(tester.getRect(artwork), reversing);
      await frame(50);
      await frame(70);
      await frame(80);
      await frame(500);
      expect(tester.getRect(artwork).width, greaterThan(reversing.width));
      final expanded = tester.getRect(artwork);
      expect(observer.handleStartBackGesture(back(0)), isTrue);
      observer.handleUpdateBackGestureProgress(back(.45));
      await frame(0);
      expect(
        tester.getRect(artwork).width,
        inExclusiveRange(mini.width, expanded.width),
      );
      observer.handleCancelBackGesture();
      await frame(0);
      // Re-grab the returning spring and hold. Its completion cannot advance
      // the controller after the finger has taken ownership.
      await frame(50);
      final drag = await tester.startGesture(const Offset(180, 240));
      final touched = tester.getRect(artwork);
      await frame(200);
      expect(tester.getRect(artwork), touched);
      await drag.moveBy(const Offset(0, 35));
      await frame(0);
      final held = tester.getRect(artwork);
      expect(observer.handleStartBackGesture(back(0)), isFalse);
      await frame(500);
      expect(tester.getRect(artwork), held);
      await drag.cancel();
      await frame(0);
      await frame(1000);
      expect(tester.getRect(artwork), expanded);
      await tester.tap(
        find.descendant(
          of: find.byType(NowPlayingScreen),
          matching: find.byKey(const Key('now_playing_swipe_up_hint')),
        ),
      );
      await frame(350);
      expect(observer.handleStartBackGesture(back(0)), isFalse);
      await tester.binding.handlePopRoute();
      await frame(0);
      await frame(350);
      expect(tester.getRect(artwork), expanded);
      expect(observer.handleStartBackGesture(back(0)), isTrue);
      observer.handleUpdateBackGestureProgress(back(.7));
      observer.handleCommitBackGesture();
      await frame(0);
      await frame(1000);
      await frame(0);
      expect(tester.getRect(artwork), mini);
      final shellContext = tester.element(find.byType(MainNavigationShell));
      Navigator.of(shellContext).push(
        MaterialPageRoute<void>(
          builder: (_) => const AppearanceSettingsScreen(),
        ),
      );
      await tester.pumpAndSettle();
      container.read(widgetOpenNowPlayingProvider.notifier).requestOpen();
      await tester.pump();
      await frame(500);
      // The shell ticker resumes when the covering route finishes exiting.
      await tester.pump();
      await frame(360);
      expect(find.byType(AppearanceSettingsScreen), findsNothing);
      expect(find.byType(NowPlayingScreen), findsOneWidget);
      expect(ModalRoute.of(shellContext)?.isCurrent, isTrue);
    });
  }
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
      await container.read(themeControllerProvider.notifier).resetToDefaults();
      expect(container.read(themeControllerProvider).reduceMotion, isFalse);
      expect(prefs.getBool('theme_reduce_motion'), isNull);
    });

    test('toThemeData switches pageTransitionsTheme based on reduceMotion', () {
      final standard = LirveloThemePalette.wada255.dark.toThemeData();
      expect(
        standard.pageTransitionsTheme.builders[TargetPlatform.android],
        isA<PredictiveBackPageTransitionsBuilder>(),
      );

      final reduced = LirveloThemePalette.wada255.dark
          .copyWith(reduceMotion: true)
          .toThemeData();
      expect(
        reduced.pageTransitionsTheme.builders[TargetPlatform.android],
        isNot(isA<LirveloCupertinoPageTransitionsBuilder>()),
      );
    });

    testWidgets('AppearanceSettingsScreen toggles reduceMotion in TR and EN', (
      tester,
    ) async {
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

      final interfaceRow = find.byKey(
        const Key('settings_interface_motion_row'),
      );
      await tester.scrollUntilVisible(
        interfaceRow,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(interfaceRow);
      await tester.pumpAndSettle();
      await tester.tap(interfaceRow);
      await tester.pumpAndSettle();

      final switchFinder = find.byKey(
        const Key('settings_reduce_motion_switch'),
      );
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
    });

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
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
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
        final dismissHandle = find.byKey(
          const Key('now_playing_dismiss_handle'),
        );
        await tester.drag(dismissHandle, const Offset(0, 40));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(NowPlayingScreen), findsOneWidget);

        // Large downward drag (> threshold) pops NowPlayingScreen.
        await tester.drag(dismissHandle, const Offset(0, 200));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 650));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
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
                  text: 'A Very Long Song Title That Exceeds Available Horizontal Width Easily',
                  style: TextStyle(fontSize: 20),
                  enabled: true,
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          find.descendant(
            of: find.byType(MarqueeTitleText),
            matching: find.byType(CustomPaint),
          ),
          findsOneWidget,
        );

        // Disable via Reduce Motion / background pause.
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 120,
                child: MarqueeTitleText(
                  text: 'A Very Long Song Title That Exceeds Available Horizontal Width Easily',
                  style: TextStyle(fontSize: 20),
                  enabled: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          find.descendant(
            of: find.byType(MarqueeTitleText),
            matching: find.byType(CustomPaint),
          ),
          findsNothing,
        );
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
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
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

        // 1. Full-height Sıradaki queue sheet pins active track & ArtworkThumbnail.
        await tester.tap(
          find.descendant(
            of: find.byType(NowPlayingScreen),
            matching: find.byKey(const Key('now_playing_swipe_up_hint')),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byKey(const Key('queue_sheet_title')), findsOneWidget);
        expect(find.byKey(const Key('queue_pinned_active_track')), findsOneWidget);
        expect(find.byIcon(Icons.music_note_rounded), findsNothing);
        expect(
          find.descendant(
            of: find.byKey(const Key('queue_pinned_active_track')),
            matching: find.byType(ArtworkThumbnail),
          ),
          findsOneWidget,
        );
        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('queue_sheet_header')),
            matching: find.byIcon(Icons.keyboard_arrow_down_rounded),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // 2. Frameless More Actions sheet displays SES / PARÇA sections & compact style row.
        await tester.tap(
          find.descendant(
            of: find.byType(NowPlayingScreen),
            matching: find.byIcon(Icons.more_vert_rounded),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('SES'), findsOneWidget);
        expect(find.text('PARÇA'), findsOneWidget);
        expect(
          find.byKey(const Key('now_playing_menu_style_row')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('now_playing_menu_add_playlist')),
          findsOneWidget,
        );
        final strings = AppStrings(AppLanguage.tr);
        final sleepAction = find.text(strings.menuSleepTimer);
        await tester.ensureVisible(sleepAction);
        await tester.tap(sleepAction);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text(strings.sleepEndOfTrack), findsOneWidget);
        await tester.tap(find.text(strings.sleepCustom));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        final minutes = find.byType(TextField);
        final start = find.widgetWithText(FilledButton, strings.sleepStart);
        await tester.enterText(minutes, '241');
        await tester.pump();
        expect(tester.widget<FilledButton>(start).onPressed, isNull);
        await tester.enterText(minutes, '137');
        await tester.pump();
        await tester.tap(start);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 360));
        await tester.pump();
        expect(
          container.read(sleepTimerControllerProvider).remainingSeconds,
          8220,
        );
        container.read(sleepTimerControllerProvider.notifier).cancelTimer();

        // 3. Tapping Artist name directly pops NowPlayingScreen & jumps to Artist Detail.
        await tester.tap(find.byKey(const Key('now_playing_artist_tap')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pump(kTabScrollDuration);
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
        await tester.pump(kTabScrollDuration);
        expect(find.byType(NowPlayingScreen), findsNothing);
        expect(
          find.byKey(const Key('library_album_detail_view')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'About Lirvelo dialog opens GitHub Issue and Repository URLs via native channel',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final calls = <MethodCall>[];
        const channel = MethodChannel('com.lirvelo.app/library');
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
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          );
        });

        final strings = AppStrings(AppLanguage.tr);
        final tokens = LirveloThemePalette.wada255.dark;

        await tester.pumpWidget(
          MaterialApp(
            theme: tokens.toThemeData(),
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () =>
                      showAboutLirveloDialog(context, strings, tokens),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        expect(find.textContaining('1.7.0'), findsOneWidget);
        await tester.tap(find.byKey(const Key('about_report_issue_tile')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('about_github_repo_tile')));
        await tester.pumpAndSettle();

        final sponsorsTile = find.byKey(
          const Key('about_github_sponsors_tile'),
        );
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
        expect(issueUrl, startsWith('$kLirveloGithubNewBugBaseUrl?'));
        expect(issueUrl, contains('template=bug_report.md'));
        final body = Uri.parse(issueUrl).queryParameters['body']!;
        expect(body, contains(kLirveloVersionFull));
        expect(body, contains('Android 15 (API 35)'));
        expect(calls[1].method, 'openExternalUrl');
        expect(calls[1].arguments, {'url': kLirveloGithubRepoUrl});
        expect(calls[2].method, 'openExternalUrl');
        expect(calls[2].arguments, {'url': kLirveloGithubSponsorsUrl});
        expect(calls[3].method, 'openExternalUrl');
        expect(calls[3].arguments, {'url': kLirveloBuyMeACoffeeUrl});
      },
    );
  });
}
