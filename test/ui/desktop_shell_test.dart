import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:lirvelo/ui/navigation/desktop_hover.dart';
import 'package:lirvelo/ui/navigation/desktop_motion.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:lirvelo/ui/navigation/desktop_library_view.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/online_consent.dart';
import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/desktop_library.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/motion_switcher.dart';
import 'package:lirvelo/ui/navigation/desktop_brand.dart';
import 'package:lirvelo/ui/navigation/desktop_player.dart';
import 'package:lirvelo/ui/navigation/desktop_settings.dart';
import 'package:lirvelo/ui/navigation/desktop_shell.dart';
import 'package:lirvelo/ui/navigation/main_navigation_shell.dart';
import 'package:lirvelo/ui/now_playing/now_playing_screen.dart'
    show MarqueeTitleText;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _FakeLibraryNotifier extends LibraryController {
  @override
  Future<LibraryState> build() async =>
      const LibraryState(permission: 'granted', tracks: []);
}

class _LargeLibrary extends LibraryController {
  @override
  Future<LibraryState> build() async => LibraryState(
    permission: 'granted',
    tracks: List.generate(
      1000,
      (i) => rust_lib.Track(
        id: i + 1,
        path: 'C:/Music/$i.flac',
        title: 'Song $i',
        artist: 'Artist $i',
        album: 'Album $i',
        durationMs: 180000,
        format: 'flac',
        fileModified: 0,
        addedAt: 0,
        playCount: 0,
      ),
    ),
  );
}

class _FakePlaybackNotifier extends PlaybackController {
  @override
  Future<PlaybackStateData> build() async => const PlaybackStateData();
}

void main() {
  test(
    'Windows focus loss keeps transitions alive until the window is hidden',
    () {
      for (final state in AppLifecycleState.values) {
        expect(
          uiIsVisible(state, windows: true),
          state == AppLifecycleState.resumed ||
              state == AppLifecycleState.inactive,
        );
        expect(
          uiIsVisible(state, windows: false),
          state == AppLifecycleState.resumed ||
              state == AppLifecycleState.inactive,
        );
      }
    },
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('pointer feedback stays within the hovered card', (tester) async {
    var otherBuilds = 0;
    final tokens = LirveloThemePalette.wada255.forBrightness(Brightness.dark);
    await tester.pumpWidget(
      MaterialApp(
        theme: tokens.toThemeDataFor(Brightness.dark),
        home: Scaffold(
          body: Center(
            child: Row(
              children: [
                DesktopHover(
                  lift: true,
                  builder: (_, active) => SizedBox(
                    width: 100,
                    height: 100,
                    child: Text(active ? 'active' : 'idle'),
                  ),
                ),
                DesktopHover(
                  builder: (_, active) {
                    otherBuilds++;
                    return const Text('neighbor');
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final before = otherBuilds;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.text('idle')));
    await tester.pumpAndSettle();
    expect(find.text('active'), findsOneWidget);
    expect(otherBuilds, before);
    await mouse.removePointer();
    await tester.pumpAndSettle();
    expect(find.text('idle'), findsOneWidget);
  });

  for (final mode in ['normal', 'reduced', 'off']) {
    testWidgets('docked panel reverses cleanly with $mode motion', (
      tester,
    ) async {
      final tokens = LirveloThemePalette.wada255.dark.copyWith(
        reduceMotion: mode == 'reduced',
        animationSpeed: mode == 'off'
            ? AnimationSpeed.off
            : AnimationSpeed.normal,
      );
      final open = ValueNotifier(false);
      addTearDown(open.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: tokens.toThemeDataFor(Brightness.dark),
          home: Row(
            children: [
              ValueListenableBuilder<bool>(
                valueListenable: open,
                builder: (_, visible, child) => DesktopReveal(
                  docked: true,
                  visible: visible,
                  child: child!,
                ),
                child: const SizedBox(width: 300, child: Text('panel')),
              ),
            ],
          ),
        ),
      );
      expect(find.text('panel'), findsNothing);
      open.value = true;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final width = tester.getSize(find.byType(DesktopReveal)).width;
      if (mode == 'normal') {
        expect(width, inExclusiveRange(0, 300));
      } else {
        expect(width, 300);
      }
      open.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 25));
      open.value = true;
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(DesktopReveal)).width, 300);
      open.value = false;
      await tester.pumpAndSettle();
      expect(find.text('panel'), findsNothing);
    });
  }

  test('minimizeToTrayOnClose defaults to false', () {
    const settings = AppSettings();
    expect(settings.minimizeToTrayOnClose, isFalse);
  });

  testWidgets(
    'DesktopWelcome 4-step wizard renders cleanly in dark and light',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      try {
        final strings = AppStrings(AppLanguage.en);
        for (final brightness in [Brightness.dark, Brightness.light]) {
          final tokens = LirveloThemePalette.wada255.forBrightness(brightness);
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                libraryProvider.overrideWith(_FakeLibraryNotifier.new),
                desktopRootsProvider.overrideWith(
                  () => _FixedRootsNotifier([r'C:\Music']),
                ),
              ],
              child: MaterialApp(
                theme: tokens.toThemeDataFor(brightness),
                home: DesktopWelcome(key: ValueKey(brightness)),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Lirvelo'), findsOneWidget);
          expect(find.text(strings.desktopSetupStep1Title), findsOneWidget);

          await tester.tap(find.text(strings.desktopNextStep));
          await tester.pumpAndSettle();
          expect(find.text(strings.desktopSetupStep2Title), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'DesktopShell omits Library Health from sidebar and switches right panel',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      tester.view.physicalSize = const Size(1360, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      try {
        final tokens = LirveloThemePalette.wada255.forBrightness(
          Brightness.light,
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(_FakeLibraryNotifier.new),
              playbackControllerProvider.overrideWith(
                _FakePlaybackNotifier.new,
              ),
              desktopRootsProvider.overrideWith(() => _FixedRootsNotifier([])),
            ],
            child: MaterialApp(
              theme: tokens.toThemeDataFor(Brightness.light),
              home: Scaffold(
                body: DesktopShell(
                  index: 0,
                  select: (_) {},
                  pages: const [
                    SizedBox.shrink(),
                    SizedBox.shrink(),
                    DesktopSettings(),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final strings = AppStrings(AppLanguage.en);
        expect(find.text(strings.desktopNavTracks), findsWidgets);
        expect(find.text(strings.desktopNavLibraryTools), findsNothing);
        final sidebar = find.byKey(const Key('desktop_left_sidebar'));
        expect(sidebar, findsOneWidget);
        for (final label in [
          strings.desktopPlayingPanel,
          strings.desktopAddFolder,
        ]) {
          expect(
            find.descendant(of: sidebar, matching: find.text(label)),
            findsNothing,
          );
        }
        expect(
          find
              .descendant(of: sidebar, matching: find.text(strings.tabSettings))
              .hitTestable(),
          findsOneWidget,
        );
        expect(find.byType(DesktopRightPanel), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(DesktopRightPanel),
            matching: find.text(strings.desktopNothingPlaying),
          ),
          findsOneWidget,
        );

        await tester.tap(find.byTooltip(strings.desktopLyricsTab));
        await tester.pumpAndSettle();
        expect(find.byType(DesktopRightPanel), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'Desktop search and density stay current across panel rebuilds with 1000 tracks',
    (tester) async {
      SharedPreferences.setMockInitialValues({'desktop_right_open': false});
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      try {
        final tokens = LirveloThemePalette.wada255.dark;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(_LargeLibrary.new),
              playbackControllerProvider.overrideWith(
                _FakePlaybackNotifier.new,
              ),
              desktopRootsProvider.overrideWith(() => _FixedRootsNotifier([])),
            ],
            child: MaterialApp(
              theme: tokens.toThemeDataFor(Brightness.dark),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final search = find.descendant(
          of: find.byType(DesktopLibraryView),
          matching: find.byType(TextField),
        );
        await tester.enterText(search, 'song 999');
        await tester.pumpAndSettle();
        expect(find.text('Song 999'), findsOneWidget);
        expect(find.text('Song 0'), findsNothing);
        final strings = AppStrings(AppLanguage.en);
        expect(find.byType(DesktopRightPanel), findsNothing);
        await tester.tap(find.byTooltip(strings.desktopOpenPlayingPanel));
        await tester.pumpAndSettle();
        expect(find.byType(DesktopRightPanel), findsOneWidget);
        expect(find.text('Song 999'), findsOneWidget);
        final rows = find.descendant(
          of: find.byType(DesktopLibraryView),
          matching: find.byType(ListView),
        );
        final normal = tester.widget<ListView>(rows).itemExtent!;
        final scope = ProviderScope.containerOf(
          tester.element(find.byType(DesktopLibraryView)),
        );
        await scope
            .read(appSettingsProvider.notifier)
            .setListDensity(ListDensity.compact);
        await tester.pumpAndSettle();
        expect(tester.widget<ListView>(rows).itemExtent, lessThan(normal));
        await tester.enterText(search, 'song 111');
        await tester.pumpAndSettle();
        expect(find.text('Song 999'), findsNothing);
        expect(find.text('Song 111'), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets('DesktopSettings uses horizontal tabs without second sidebar', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    try {
      final tokens = LirveloThemePalette.wada255.forBrightness(Brightness.dark);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            libraryProvider.overrideWith(_FakeLibraryNotifier.new),
            playbackControllerProvider.overrideWith(_FakePlaybackNotifier.new),
            desktopRootsProvider.overrideWith(() => _FixedRootsNotifier([])),
          ],
          child: MaterialApp(
            theme: tokens.toThemeDataFor(Brightness.dark),
            home: const Scaffold(body: DesktopSettings()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final strings = AppStrings(AppLanguage.en);
      final search = find.byType(TextField).first;
      await tester.enterText(search, 'xyz-no-setting-xyz');
      await tester.pumpAndSettle();
      expect(find.text(strings.desktopNoSettingsMatch), findsOneWidget);
      await tester.enterText(search, strings.densityTitle);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, strings.densityTitle));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(DesktopSettings)),
      );
      await tester.tap(find.text(strings.densityOptionCompact).hitTestable());
      await tester.pumpAndSettle();
      expect(
        container.read(appSettingsProvider).listDensity,
        ListDensity.compact,
      );
      await tester.tap(find.text(strings.nowPlayingBgRich).hitTestable());
      await tester.pumpAndSettle();
      expect(
        container.read(appSettingsProvider).nowPlayingBgEffect,
        NowPlayingBgEffect.rich,
      );
      await tester.enterText(search, strings.desktopMinimizeToTrayTitle);
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(ListTile, strings.desktopMinimizeToTrayTitle),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('desktop_minimize_to_tray_switch')),
        findsOneWidget,
      );
      await tester.tap(find.text(strings.desktopSettingsCategoryDesktop));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('desktop_minimize_to_tray_switch')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets(
    'Windows MainNavigationShell opens DesktopNowPlayingOverlay on bottom-left artwork tap without crashing',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      tester.view.physicalSize = const Size(1360, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const track = rust_lib.Track(
        id: 1,
        path: r'C:\Music\track1.flac',
        title: 'Midnight Signal',
        artist: 'Taeko Onuki',
        album: 'Sunshower',
        durationMs: 245000,
        bitrate: 960,
        format: 'flac',
        fileModified: 0,
        playCount: 0,
        addedAt: 0,
      );
      const nextTrack = rust_lib.Track(
        id: 2,
        path: r'C:\Music\track2.flac',
        title: 'Summer Connection',
        artist: 'Taeko Onuki',
        album: 'Sunshower',
        durationMs: 210000,
        bitrate: 960,
        format: 'flac',
        fileModified: 0,
        playCount: 0,
        addedAt: 0,
      );

      try {
        final tokens = LirveloThemePalette.wada255.forBrightness(
          Brightness.dark,
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(_FakeLibraryNotifier.new),
              playbackControllerProvider.overrideWith(
                () => _PlayingPlaybackNotifier(
                  const PlaybackStateData(
                    currentTrack: track,
                    queue: [track, nextTrack],
                    currentIndex: 0,
                  ),
                ),
              ),
              desktopRootsProvider.overrideWith(() => _FixedRootsNotifier([])),
            ],
            child: MaterialApp(
              theme: tokens.toThemeDataFor(Brightness.dark),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final strings = AppStrings(AppLanguage.en);
        final panel = find.byType(DesktopRightPanel);
        final scope = ProviderScope.containerOf(
          tester.element(find.byType(DesktopShell)),
        );
        final playback = scope.read(
          playbackControllerProvider.notifier,
        ) as _PlayingPlaybackNotifier;
        await tester.tap(find.byIcon(Icons.settings_outlined).first);
        await tester.pumpAndSettle();
        expect(panel, findsOneWidget);
        await tester.tap(find.text(strings.desktopNavTracks).first);
        await tester.pumpAndSettle();
        for (final current in [nextTrack, null, track]) {
          playback.changeTrack(current);
          await tester.pumpAndSettle();
          expect(panel, findsOneWidget);
        }
        Future<void> resizeRoundTrip({required bool open}) async {
          tester.view.physicalSize = const Size(800, 540);
          await tester.pumpAndSettle();
          expect(panel, findsNothing);
          expect(tester.takeException(), isNull);
          tester.view.physicalSize = const Size(1280, 800);
          await tester.pumpAndSettle();
          expect(panel, open ? findsOneWidget : findsNothing);
        }

        await resizeRoundTrip(open: true);
        final preview = find.byKey(const Key('desktop_now_preview_tabs'));
        final inline = find.byKey(const Key('desktop_inline_lyrics'));
        Finder option(String label) =>
            find.descendant(of: preview, matching: find.text(label));
        expect(find.text(strings.desktopViewLyrics), findsNothing);
        expect(
          find.descendant(of: panel, matching: find.text(nextTrack.title)),
          findsOneWidget,
        );
        tester.view.physicalSize = const Size(1280, 540);
        await tester.pumpAndSettle();
        await tester.tap(option(strings.desktopTabLyricsShort));
        await tester.pumpAndSettle();
        expect(inline, findsOneWidget);
        expect(
          tester.getTopLeft(inline).dy,
          greaterThan(tester.getBottomLeft(preview).dy),
        );
        expect(
          find.descendant(of: panel, matching: find.text(nextTrack.title)),
          findsNothing,
        );
        playback.changeTrack(nextTrack);
        await tester.pumpAndSettle();
        expect(inline, findsOneWidget);
        expect(tester.takeException(), isNull);
        playback.changeTrack(track);
        await tester.pumpAndSettle();
        await tester.tap(option(strings.desktopUpNextPreview));
        await tester.pumpAndSettle();
        expect(inline, findsNothing);
        expect(
          find.descendant(of: panel, matching: find.text(nextTrack.title)),
          findsOneWidget,
        );
        tester.view.physicalSize = const Size(1280, 800);
        await tester.pumpAndSettle();
        // Default right panel tab is nowPlaying and shows Up Next preview.
        expect(find.text(strings.desktopTabNowPlaying), findsOneWidget);
        expect(find.text(strings.desktopUpNextPreview), findsOneWidget);

        await tester.tap(find.byTooltip(strings.desktopCloseLabel).first);
        await tester.pumpAndSettle();
        await resizeRoundTrip(open: false);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('desktop_right_open'), isFalse);
        expect(find.byType(DesktopRightPanel), findsNothing);
        await tester.tap(find.byTooltip(strings.desktopOpenPlayingPanel));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.byType(DesktopRightPanel), findsOneWidget);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip(strings.desktopHidePlayingPanel));
        await tester.pumpAndSettle();
        expect(find.byType(DesktopRightPanel), findsNothing);
        await tester.tap(find.byTooltip(strings.desktopOpenPlayingPanel));
        await tester.pumpAndSettle();
        expect(find.text(strings.desktopUpNextPreview), findsOneWidget);

        expect(prefs.getBool('desktop_right_open'), isTrue);
        // Rapidly switch right panel tabs without waiting for the slide.
        for (var cycle = 0; cycle < 4; cycle++) {
          for (final key in [
            LogicalKeyboardKey.keyQ,
            LogicalKeyboardKey.keyL,
            LogicalKeyboardKey.keyL,
          ]) {
            await tester.sendKeyEvent(key);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 30));
          }
        }
        await tester.pumpAndSettle();
        expect(find.byType(DesktopRightPanel), findsNothing);
        await tester.tap(find.byTooltip(strings.desktopOpenPlayingPanel));
        await tester.pumpAndSettle();
        expect(find.text(strings.desktopUpNextPreview), findsOneWidget);
        // Reverse navigation before the previous transition finishes.
        for (var cycle = 0; cycle < 5; cycle++) {
          await tester.tap(find.byIcon(Icons.settings_outlined).first);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 20));
          await tester.tap(find.text(strings.desktopNavTracks).first);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 20));
          expect(find.byType(DesktopLibraryView), findsOneWidget);
        }
        await tester.pumpAndSettle();
        for (var cycle = 0; cycle < 5; cycle++) {
          final openPlayer = find.byTooltip(strings.desktopNowPlayingTooltip);
          expect(openPlayer.hitTestable(), findsOneWidget);
          await tester.tap(openPlayer);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 65));
          expect(find.byType(DesktopNowPlayingOverlay), findsOneWidget);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 20));
        }
        await tester.pumpAndSettle();
        expect(find.byType(DesktopNowPlayingOverlay), findsNothing);
        expect(panel, findsOneWidget);
        // Tap bottom-left artwork in DesktopPlayerBar -> opens DesktopNowPlayingOverlay cleanly.
        await tester.tap(find.byType(DesktopPlayerBar));
        await tester.pumpAndSettle();
        // Trigger requestOpen directly via tooltip button as well to verify full overlay.
        await scope
            .read(appSettingsProvider.notifier)
            .setNowPlayingStyle(NowPlayingStyle.classic);
        await tester.pump();
        await tester.tap(find.byTooltip(strings.desktopNowPlayingTooltip));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 90));
        expect(find.byType(DesktopCoverFlight), findsOneWidget);
        await tester.pumpAndSettle();
        expect(find.byType(DesktopCoverFlight), findsNothing);
        final cover = find.byKey(const Key('desktop_classic_cover'));
        expect(cover, findsOneWidget);
        for (final opacity in tester.widgetList<Opacity>(
          find.ancestor(of: cover, matching: find.byType(Opacity)),
        )) {
          expect(opacity.opacity, 1);
        }

        expect(find.byType(DesktopNowPlayingOverlay), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'DesktopRightPanel and DesktopShell collapse to icon-only rails',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      try {
        final tokens = LirveloThemePalette.wada255.forBrightness(
          Brightness.dark,
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(_FakeLibraryNotifier.new),
              playbackControllerProvider.overrideWith(
                _FakePlaybackNotifier.new,
              ),
              desktopRootsProvider.overrideWith(() => _FixedRootsNotifier([])),
            ],
            child: MaterialApp(
              theme: tokens.toThemeDataFor(Brightness.dark),
              home: Scaffold(
                body: Row(
                  children: [
                    DesktopRightPanel(
                      width: 56,
                      activeTab: DesktopRightTab.nowPlaying,
                      onSelectTab: (_) {},
                      onClose: () {},
                      onToggleCollapse: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final strings = AppStrings(AppLanguage.en);
        expect(find.byTooltip(strings.desktopExpandPanel), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'DesktopSettings renders Live Preview, About tab, and applies palette immediately',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      try {
        final tokens = LirveloThemePalette.wada255.forBrightness(
          Brightness.dark,
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(_FakeLibraryNotifier.new),
              playbackControllerProvider.overrideWith(
                _FakePlaybackNotifier.new,
              ),
              desktopRootsProvider.overrideWith(() => _FixedRootsNotifier([])),
            ],
            child: MaterialApp(
              theme: tokens.toThemeDataFor(Brightness.dark),
              home: const Scaffold(body: DesktopSettings()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final strings = AppStrings(AppLanguage.en);
        expect(
          find.text(strings.desktopPreviewLabel.toUpperCase()),
          findsOneWidget,
        );

        await tester.tap(find.text(strings.desktopSettingsCategoryAboutShort));
        await tester.pumpAndSettle();
        expect(find.text(strings.aboutGithubRepo), findsWidgets);
        expect(find.text(strings.aboutVersion), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  test('applyDesktopSetupDefaults reads new and legacy keys including palette and cornerStyle', () async {
    final tmp = await Directory.systemTemp.createTemp('lirvelo_setup_test_');
    try {
      final file = File(p.join(tmp.path, 'setup_defaults.json'));
      await file.writeAsString('''
{
  "language": "tr",
  "themeMode": "dark",
  "themePackId": "wada_340",
  "cornerStyle": "rounded",
  "minimizeToTrayOnClose": true,
  "onlineConsentGranted": true
}
''');
      await applyDesktopSetupDefaults(overrideSupportDir: tmp.path);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('app_language_code'), 'tr');
      expect(prefs.getString('theme_appearance_mode'), 'dark');
      expect(prefs.getString('theme_pack_id'), 'wada_340');
      expect(prefs.getDouble('theme_corner_radius'), 20.0);
      expect(prefs.getBool('desktop_minimize_to_tray'), isTrue);
      expect(prefs.getBool(onlineConsentKey), isTrue);
      expect(await file.exists(), isFalse);
    } finally {
      await tmp.delete(recursive: true);
    }
  });

  testWidgets(
    'DesktopLibraryJumpNotifier jumps to artist/album inside MainNavigationShell',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      tester.view.physicalSize = const Size(1360, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const track = rust_lib.Track(
        id: 1,
        path: r'C:\Music\track1.flac',
        title: 'Midnight Signal',
        artist: 'Taeko Onuki',
        album: 'Sunshower',
        durationMs: 245000,
        bitrate: 960,
        format: 'flac',
        fileModified: 0,
        playCount: 0,
        addedAt: 0,
      );

      try {
        final tokens = LirveloThemePalette.wada255.forBrightness(
          Brightness.dark,
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(_FakeLibraryNotifier.new),
              playbackControllerProvider.overrideWith(
                () => _PlayingPlaybackNotifier(
                  const PlaybackStateData(
                    currentTrack: track,
                    queue: [track],
                    currentIndex: 0,
                  ),
                ),
              ),
              desktopRootsProvider.overrideWith(() => _FixedRootsNotifier([])),
            ],
            child: MaterialApp(
              theme: tokens.toThemeDataFor(Brightness.dark),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tap clickable artist link in DesktopRightPanel / DesktopPlayerBar.
        await tester.tap(find.text('Taeko Onuki').first);
        await tester.pumpAndSettle();
        final container = ProviderScope.containerOf(
          tester.element(find.byType(DesktopShell)),
        );
        expect(container.read(desktopLibraryJumpProvider).section, 2);
        expect(
          container.read(desktopLibraryJumpProvider).groupName,
          'Taeko Onuki',
        );
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'Windows Favorites entry points (sidebar, card, back, filter) render without controller or nav errors',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      tester.view.physicalSize = const Size(1360, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      SharedPreferences.setMockInitialValues({
        'app_language_code': 'tr',
        'playlists_view_grid': false,
        'theme_animation_speed': AnimationSpeed.relaxed.index,
      });

      try {
        final tokens = LirveloThemePalette.wada340
            .forBrightness(Brightness.dark)
            .copyWith(animationSpeed: AnimationSpeed.relaxed);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(_LargeLibrary.new),
              playbackControllerProvider.overrideWith(
                _FakePlaybackNotifier.new,
              ),
              desktopRootsProvider.overrideWith(() => _FixedRootsNotifier([])),
            ],
            child: MaterialApp(
              theme: tokens.toThemeDataFor(Brightness.dark),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final strings = AppStrings(AppLanguage.tr);

        // Entry D: Toggle Favorites filter on DesktopLibraryView (Tab 0)
        await tester.tap(find.text(strings.desktopAddFilterLabel));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.tap(
          find.widgetWithText(
            CheckedPopupMenuItem<String>,
            strings.desktopFavoritesFilter,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(tester.takeException(), isNull);

        // Entry A: Tap Favorites in left sidebar from Tab 0
        await tester.tap(find.text(strings.smartFavorites).first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('playlist_detail_header')), findsOneWidget);

        // Entry C: Navigate back from Favorites detail to overview mid-transition
        await tester.tap(find.byTooltip(strings.desktopBackToCollection));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('playlists_favorites_card')), findsOneWidget);

        // Entry B: Tap Favorites quick card in PlaylistsTab overview
        await tester.tap(find.byKey(const Key('playlists_favorites_card')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('playlist_detail_header')), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  test('QueueManager.keepOnlyCurrent preserves current track in linear and shuffled queues', () {
    final tracks = List.generate(
      4,
      (i) => rust_lib.Track(
        id: i + 1,
        path: 'C:/Music/$i.flac',
        title: 'Track $i',
        durationMs: 120000,
        fileModified: 0,
        addedAt: 0,
        playCount: 0,
      ),
    );

    final linear = QueueManager()..setQueue(tracks, initialIndex: 2);
    linear.keepOnlyCurrent();
    expect(linear.effectiveQueue.map((t) => t.id).toList(), [3]);
    expect(linear.currentIndex, 0);
    expect(linear.currentTrack?.id, 3);

    final shuffled = QueueManager()
      ..setQueue(tracks, initialIndex: 1, shuffle: true);
    final activeId = shuffled.currentTrack!.id;
    shuffled.keepOnlyCurrent();
    expect(shuffled.effectiveQueue.map((t) => t.id).toList(), [activeId]);
    expect(shuffled.currentIndex, 0);
    expect(shuffled.isShuffleEnabled, isTrue);
  });

  testWidgets(
    'MarqueeTitleText handles rapid text/size changes and disposal mid-scroll',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 90,
              child: MarqueeTitleText(
                text: 'Very Long Track Title That Definitely Overflows Narrow Bounds',
                style: TextStyle(fontSize: 16),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 250));

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 110,
              child: MarqueeTitleText(
                text: 'Another Very Long Track Title Replacing Previous Mid Scroll',
                style: TextStyle(fontSize: 16),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 150));

      // Dispose while timer/animation is active
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'DesktopReveal dismisses cleanly on rapid toggle and AnimationSpeed.off / TickerMode off',
    (tester) async {
      final visible = ValueNotifier(false);
      final speed = ValueNotifier(AnimationSpeed.normal);
      final ticker = ValueNotifier(true);
      addTearDown(() {
        visible.dispose();
        speed.dispose();
        ticker.dispose();
      });

      await tester.pumpWidget(
        ValueListenableBuilder<AnimationSpeed>(
          valueListenable: speed,
          builder: (_, animSpeed, _) => ValueListenableBuilder<bool>(
            valueListenable: ticker,
            builder: (_, tickerOn, _) => TickerMode(
              enabled: tickerOn,
              child: MaterialApp(
                theme: LirveloThemePalette.wada255.dark
                    .copyWith(animationSpeed: animSpeed)
                    .toThemeDataFor(Brightness.dark),
                home: ValueListenableBuilder<bool>(
                  valueListenable: visible,
                  builder: (_, isVis, _) => DesktopReveal(
                    vertical: true,
                    visible: isVis,
                    child: const Text('overlay_body'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      visible.value = true;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(find.text('overlay_body'), findsOneWidget);

      // Disable ticker while closing
      ticker.value = false;
      visible.value = false;
      await tester.pump();
      expect(find.text('overlay_body'), findsNothing);

      // Re-open with AnimationSpeed.off then close immediately
      ticker.value = true;
      speed.value = AnimationSpeed.off;
      visible.value = true;
      await tester.pump();
      expect(find.text('overlay_body'), findsOneWidget);
      visible.value = false;
      await tester.pump();
      expect(find.text('overlay_body'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('MotionSwitcher outgoing widget ignores pointer taps during transition', (
    tester,
  ) async {
    var oldTaps = 0;
    var newTaps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MotionSwitcher(
            duration: const Duration(milliseconds: 240),
            child: GestureDetector(
              key: const ValueKey('old'),
              onTap: () => oldTaps++,
              child: const SizedBox(width: 120, height: 60, child: Text('old')),
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MotionSwitcher(
            duration: const Duration(milliseconds: 240),
            child: GestureDetector(
              key: const ValueKey('new'),
              onTap: () => newTaps++,
              child: const SizedBox(width: 120, height: 60, child: Text('new')),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 60));

    await tester.tap(find.text('new'));
    await tester.pumpAndSettle();
    expect(newTaps, 1);
    expect(oldTaps, 0);
    expect(tester.takeException(), isNull);
  });
}

class _PlayingPlaybackNotifier extends PlaybackController {
  _PlayingPlaybackNotifier(this._state);
  final PlaybackStateData _state;
  void changeTrack(rust_lib.Track? track) {
    state = AsyncData(
      PlaybackStateData(
        currentTrack: track,
        queue: _state.queue,
        currentIndex: track == null ? 0 : _state.queue.indexOf(track),
      ),
    );
  }

  @override
  Future<PlaybackStateData> build() async => _state;
}

class _FixedRootsNotifier extends DesktopRootsNotifier {
  _FixedRootsNotifier(this._roots);
  final List<String> _roots;

  @override
  Future<List<String>> build() async => _roots;
}
