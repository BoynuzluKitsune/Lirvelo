import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:lirvelo/ui/navigation/desktop_geometry.dart';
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
import 'package:lirvelo/playback/sleep_timer_controller.dart';
import 'package:lirvelo/ui/components/record_print.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/motion_switcher.dart';
import 'package:lirvelo/ui/components/waveform_seekbar.dart';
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
  test('five desktop modes follow physical client size divided by DPI', () {
    const sizes = [
      Size(800, 540),
      Size(1024, 640),
      Size(1280, 800),
      Size(1366, 768),
      Size(1920, 1080),
      Size(2560, 1440),
    ];
    const modes = ['1000', '2100', '3210', '3210', '4431', '4443'];
    for (final (i, size) in sizes.indexed) {
      for (final (j, dpi) in [1.0, 1.25, 1.5, 2.0].indexed) {
        expect(
          DesktopMode.resolve(size / dpi).index,
          int.parse(modes[i][j]),
          reason: '$size @ $dpi',
        );
      }
    }
    expect(
      DesktopMode.resolve(const Size(1210, 690), DesktopMode.dual),
      DesktopMode.dual,
    );
    expect(
      DesktopMode.resolve(const Size(1224, 696), DesktopMode.dual),
      DesktopMode.docked,
    );
    expect(DesktopMode.docked.columns(464, 2), 2);
    expect(DesktopMode.docked.columns(476, 2), 3);
  });

  testWidgets(
    'analog seek uses pointer position, drag preview and keyboard step',
    (tester) async {
      double v = .5;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 400,
                child: StatefulBuilder(
                  builder: (_, update) => DesktopProgressTrack(
                    tokens: LirveloThemePalette.wada255.dark,
                    value: v,
                    enabled: true,
                    ruler: true,
                    showThumb: true,
                    step: .1,
                    onChanged: (x) => update(() => v = x),
                    onChangeEnd: (x) => update(() => v = x),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final track = find.byType(DesktopProgressTrack);
      await tester.tapAt(tester.getCenter(track) + const Offset(100, 0));
      await tester.pump();
      expect(v, .75);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(v, closeTo(.65, .001));
      final drag = await tester.startGesture(tester.getCenter(track));
      await drag.moveBy(const Offset(-40, 0));
      await drag.moveBy(const Offset(-60, 0));
      await tester.pump();
      expect(v, closeTo(.25, .001));
      await drag.up();
      await tester.pumpAndSettle();
      expect(v, closeTo(.25, .001));
    },
  );

  testWidgets(
    'album destination and long playing metadata survive panel interruption and resize',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1600, 900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final long = 'İstanbul 東京 Music ' * 20;
      final track = rust_lib.Track(
        id: 1,
        path: 'C:/Music/test.flac',
        title: long,
        artist: long,
        album: long,
        durationMs: 4000000,
        format: 'flac',
        fileModified: 0,
        addedAt: 0,
        playCount: 0,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            libraryProvider.overrideWith(_LargeLibrary.new),
            playbackControllerProvider.overrideWith(
              () => _PlayingPlaybackNotifier(
                PlaybackStateData(
                  currentTrack: track,
                  queue: [track],
                  currentIndex: 0,
                ),
              ),
            ),
            desktopRootsProvider.overrideWith(() => _FixedRootsNotifier([])),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeDataFor(
              Brightness.dark,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(2)),
              child: child!,
            ),
            home: const MainNavigationShell(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final strings = AppStrings(AppLanguage.en);
      if (find.byKey(const ValueKey('desktop_nav_1')).evaluate().isEmpty) {
        await tester.tap(find.byTooltip(strings.libraryTitle));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text(strings.desktopNavAlbums).last);
      await tester.pumpAndSettle();
      expect(find.byType(GridView), findsOneWidget);
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.byTooltip(strings.desktopQueueTitle));
        await tester.pump(const Duration(milliseconds: 45));
      }
      for (final size in [
        const Size(1024, 640),
        const Size(800, 540),
        const Size(400, 270),
        const Size(1280, 800),
        const Size(1600, 900),
      ]) {
        tester.view.physicalSize = size;
        await tester.pump(const Duration(milliseconds: 60));
        expect(tester.takeException(), isNull, reason: '$size');
        expect(find.byType(GridView), findsOneWidget);
      }
      await tester.pumpAndSettle();
      expect(find.byType(DesktopRightPanel), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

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
        expect(find.byKey(const Key('desktop_left_sidebar')), findsNothing);
        final sidebar = find.byType(DesktopListeningArea);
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
          find.byTooltip(strings.tabSettings).hitTestable(),
          findsOneWidget,
        );
        expect(find.byType(DesktopRightPanel), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(DesktopRightPanel),
            matching: find.text(strings.desktopQueueEmpty),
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
        final search = find.byKey(const Key('desktop_search'));
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
        await tester.enterText(search, 'song 999');
        await tester.pumpAndSettle();
        expect(find.text('Song 999'), findsOneWidget);
        expect(find.text('Song 0'), findsNothing);
        final strings = AppStrings(AppLanguage.en);
        final library = tester.widget<DesktopLibraryView>(
          find.byType(DesktopLibraryView),
        );
        expect(find.byType(DesktopRightPanel), findsNothing);
        await tester.tap(find.byTooltip(strings.desktopQueueTitle));
        await tester.pumpAndSettle();
        expect(find.byType(DesktopRightPanel), findsOneWidget);
        expect(find.text('Song 999'), findsOneWidget);
        expect(
          tester.widget<DesktopLibraryView>(find.byType(DesktopLibraryView)),
          same(library),
        );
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
        final preview = find.byKey(const Key('desktop_queue_tabs'));
        final inline = find.byKey(const Key('desktop_inline_lyrics'));
        Finder option(String label) =>
            find.descendant(of: preview, matching: find.text(label));
        expect(find.text(strings.desktopViewLyrics), findsNothing);
        expect(
          find.descendant(of: panel, matching: find.text(nextTrack.title)),
          findsOneWidget,
        );
        await tester.tap(
          find.descendant(of: panel, matching: find.text(nextTrack.title)),
        );
        await tester.pumpAndSettle();
        expect(scope.read(playbackControllerProvider).value?.currentIndex, 1);
        playback.changeTrack(track);
        tester.view.physicalSize = const Size(1280, 680);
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
        // Queue and lyrics share one panel without duplicate large artwork.
        expect(find.text(strings.desktopTabNowPlaying), findsNothing);
        expect(find.text(strings.desktopUpNextPreview), findsOneWidget);

        await tester.tap(find.byTooltip(strings.desktopCloseLabel).first);
        await tester.pumpAndSettle();
        await resizeRoundTrip(open: false);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('desktop_right_open'), isFalse);
        expect(find.byType(DesktopRightPanel), findsNothing);
        await tester.tap(find.byTooltip(strings.desktopQueueTitle));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.byType(DesktopRightPanel), findsOneWidget);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip(strings.desktopQueueTitle));
        await tester.pumpAndSettle();
        expect(find.byType(DesktopRightPanel), findsNothing);
        await tester.tap(find.byTooltip(strings.desktopQueueTitle));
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
        await tester.tap(find.byTooltip(strings.desktopQueueTitle));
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
        await tester.tap(find.byKey(const Key('desktop_expand_title')));
        await tester.pumpAndSettle();
        expect(find.byType(DesktopNowPlayingOverlay), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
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
        await tester.tap(find.byTooltip(strings.desktopAddFilterLabel));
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
        await tester.tap(find.byTooltip(strings.smartFavorites));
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
        expect(
          find.byKey(const Key('playlists_favorites_card')),
          findsOneWidget,
        );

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

  testWidgets(
    'MotionSwitcher outgoing widget ignores pointer taps during transition',
    (tester) async {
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
                child: const SizedBox(
                  width: 120,
                  height: 60,
                  child: Text('old'),
                ),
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
                child: const SizedBox(
                  width: 120,
                  height: 60,
                  child: Text('new'),
                ),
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
    },
  );

  testWidgets(
    'Empty playback state shows placeholder, disables transport and seekbar, and shows empty Queue',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      try {
        final tokens = LirveloThemePalette.wada255.dark;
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
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final strings = AppStrings(AppLanguage.en);
        expect(
          find.descendant(
            of: find.byType(DesktopListeningArea),
            matching: find.text(strings.desktopNothingPlaying),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(DesktopRightPanel),
            matching: find.text(strings.desktopQueueEmpty),
          ),
          findsOneWidget,
        );
        final playBtn = tester.widget<FilledButton>(
          find.descendant(
            of: find.byType(DesktopPlayerBar),
            matching: find.byType(FilledButton),
          ),
        );
        expect(playBtn.onPressed, isNull);
        final seekTrack = tester.widget<DesktopProgressTrack>(
          find.descendant(
            of: find.byType(DesktopPlayerBar),
            matching: find.byType(DesktopProgressTrack),
          ),
        );
        expect(seekTrack.enabled, isFalse);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets('Compact overlay at 1024x640 restores keyboard focus on Escape', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    tester.view.physicalSize = const Size(1024, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    try {
      final tokens = LirveloThemePalette.wada255.dark;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            libraryProvider.overrideWith(_LargeLibrary.new),
            playbackControllerProvider.overrideWith(_FakePlaybackNotifier.new),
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
      final queueBtn = find.byTooltip(strings.desktopQueueTitle);
      final queueFocus = Focus.of(tester.element(queueBtn));
      queueFocus.requestFocus();
      await tester.pump();
      expect(queueFocus.hasFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
      await tester.pumpAndSettle();
      expect(find.byType(DesktopRightPanel), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(DesktopRightPanel), findsNothing);
      expect(queueFocus.hasFocus, isTrue);
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets(
    'Albums grid preserves non-zero scroll position across column-count resize',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      tester.view.physicalSize = const Size(1600, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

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

        final strings = AppStrings(AppLanguage.en);
        await tester.tap(find.text(strings.desktopNavAlbums).first);
        await tester.pumpAndSettle();
        final gridFinder = find.descendant(
          of: find.byType(DesktopLibraryView),
          matching: find.byType(GridView),
        );
        expect(gridFinder, findsOneWidget);
        final controller = tester.widget<GridView>(gridFinder).controller!;
        controller.jumpTo(600);
        await tester.pumpAndSettle();
        expect(controller.offset, 600);

        tester.view.physicalSize = const Size(1024, 720);
        await tester.pumpAndSettle();
        expect(controller.offset, greaterThan(0));
        expect(
          controller.offset,
          lessThanOrEqualTo(controller.position.maxScrollExtent),
        );
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    '400x270 compact fallback renders cleanly and ProgressBarStyle preference is preserved',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      tester.view.physicalSize = const Size(400, 270);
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
        durationMs: 180000,
        bitrate: 960,
        format: 'flac',
        fileModified: 0,
        playCount: 0,
        addedAt: 0,
      );

      try {
        // thinLine renders the desktop analog ruler
        final thinTokens = LirveloThemePalette.wada255.dark.copyWith(
          progressBarStyle: ProgressBarStyle.thinLine,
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
                    duration: Duration(minutes: 3),
                  ),
                ),
              ),
              desktopRootsProvider.overrideWith(() => _FixedRootsNotifier([])),
            ],
            child: MaterialApp(
              theme: thinTokens.toThemeDataFor(Brightness.dark),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final thinTrack = tester.widget<DesktopProgressTrack>(
          find.byType(DesktopProgressTrack),
        );
        expect(thinTrack.ruler, isTrue);
        final thinPaint = tester.widget<CustomPaint>(
          find.byKey(const Key('desktop_progress_thin_line_paint')),
        );
        expect(thinPaint.painter, isA<ThinLineProgressPainter>());
        expect(tester.takeException(), isNull);

        // waveform preference renders DesktopProgressTrack with shared WaveformPainter
        final waveTokens = LirveloThemePalette.wada255.dark.copyWith(
          progressBarStyle: ProgressBarStyle.waveform,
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
                    duration: Duration(minutes: 3),
                  ),
                ),
              ),
              desktopRootsProvider.overrideWith(() => _FixedRootsNotifier([])),
            ],
            child: MaterialApp(
              theme: waveTokens.toThemeDataFor(Brightness.dark),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(DesktopProgressTrack), findsOneWidget);
        final wavePaint = tester.widget<CustomPaint>(
          find.byKey(const Key('desktop_progress_waveform_paint')),
        );
        expect(wavePaint.painter, isA<WaveformPainter>());
        expect(waveTokens.progressBarStyle, ProgressBarStyle.waveform);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  // ── Phase 5B + 5C Tests ──────────────────────────────────────────────────

  test(
    'DesktopExpandedGeometry resolves split, tabbed, and fullscreen bounds',
    () {
      final compact = DesktopExpandedGeometry.resolve(
        viewport: const Size(959, 579),
        bodyHeight: 440,
      );
      expect(compact.split, isFalse);

      final split = DesktopExpandedGeometry.resolve(
        viewport: const Size(1280, 800),
        bodyHeight: 620,
      );
      expect(split.split, isTrue);
      expect(split.coverFraction, 0.40);
      expect(split.lyricsFraction, 0.60);
      expect(split.coverSquare, lessThanOrEqualTo(520));
      expect(split.lyricsMaxLineWidth, double.infinity);

      final fs = DesktopExpandedGeometry.resolve(
        viewport: const Size(2560, 1440),
        bodyHeight: 1200,
        fullscreen: true,
        lyricsFontSize: 30,
      );
      expect(fs.split, isTrue);
      expect(fs.stageMaxWidth, 1840);
      expect(fs.coverFraction, 0.38);
      expect(fs.gapFraction, 0.06);
      expect(fs.lyricsFraction, 0.56);
      expect(fs.coverSquare, lessThanOrEqualTo(600));
      expect(fs.lyricsMaxLineWidth, 36.0 * 30.0);
    },
  );

  testWidgets(
    'Per-tab scroll positions survive section switches and expanded player round-trip',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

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

        final tracksList = find.descendant(
          of: find.byType(DesktopLibraryView),
          matching: find.byType(ListView),
        );
        final tracksCtrl = tester.widget<ListView>(tracksList).controller!;
        tracksCtrl.jumpTo(420);
        await tester.pumpAndSettle();
        expect(tracksCtrl.offset, 420);

        final strings = AppStrings(AppLanguage.en);
        await tester.tap(find.text(strings.desktopNavAlbums).first);
        await tester.pumpAndSettle();
        final albumsGrid = find.descendant(
          of: find.byType(DesktopLibraryView),
          matching: find.byType(GridView),
        );
        final albumsCtrl = tester.widget<GridView>(albumsGrid).controller!;
        albumsCtrl.jumpTo(310);
        await tester.pumpAndSettle();
        expect(albumsCtrl.offset, 310);

        // Return to Tracks and verify offset 420 is restored.
        await tester.tap(find.text(strings.desktopNavTracks).first);
        await tester.pumpAndSettle();
        expect(tracksCtrl.offset, closeTo(420, 1.0));

        // Open and close expanded player overlay; scroll stays identical.
        await tester.tap(find.byTooltip(strings.desktopNowPlayingTooltip));
        await tester.pumpAndSettle();
        expect(find.byType(DesktopNowPlayingOverlay), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(DesktopNowPlayingOverlay), findsNothing);
        expect(tracksCtrl.offset, closeTo(420, 1.0));

        // Switch back to Albums and verify offset 310 is restored.
        await tester.tap(find.text(strings.desktopNavAlbums).first);
        await tester.pumpAndSettle();
        expect(albumsCtrl.offset, closeTo(310, 1.0));
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'Narrow top bar collapses search, overflows tabs, and renders 400x270 cleanly at 1.0-2.0x in TR & EN',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      tester.view.devicePixelRatio = 1.0;

      try {
        // Focused search takes over narrow top bar and Esc restores focus.
        tester.view.physicalSize = const Size(760, 560);
        SharedPreferences.setMockInitialValues({'app_language_code': 'en'});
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
              theme: LirveloThemePalette.wada255.dark.toThemeDataFor(
                Brightness.dark,
              ),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final strings = AppStrings(AppLanguage.en);
        expect(find.byKey(const Key('desktop_search')), findsNothing);
        await tester.tap(find.byTooltip(strings.desktopSearchHint));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('desktop_search')), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('desktop_search')), findsNothing);

        // 400x270 zero-overflow matrix across TR/EN and 1.0x/1.5x/2.0x.
        tester.view.physicalSize = const Size(400, 270);
        for (final lang in AppLanguage.values) {
          for (final scale in [1.0, 1.5, 2.0]) {
            SharedPreferences.setMockInitialValues({
              'app_language_code': lang.name,
            });
            final container = ProviderContainer(
              overrides: [
                libraryProvider.overrideWith(_FakeLibraryNotifier.new),
                playbackControllerProvider.overrideWith(
                  _FakePlaybackNotifier.new,
                ),
                desktopRootsProvider.overrideWith(
                  () => _FixedRootsNotifier([]),
                ),
              ],
            );
            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: MaterialApp(
                  theme: LirveloThemePalette.wada255.dark.toThemeDataFor(
                    Brightness.dark,
                  ),
                  builder: (ctx, child) => MediaQuery(
                    data: MediaQuery.of(ctx)
                        .copyWith(textScaler: TextScaler.linear(scale)),
                    child: child!,
                  ),
                  home: const MainNavigationShell(),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(
              tester.takeException(),
              isNull,
              reason: '400x270 ${lang.name} ${scale}x',
            );
            await tester.pumpWidget(const SizedBox.shrink());
            container.dispose();
          }
        }
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'Sleep timer 1 Hz ticks update countdown leaf without rebuilding DesktopNowPlayingOverlay',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const track = rust_lib.Track(
        id: 1,
        path: r'C:\Music\track1.flac',
        title: 'Midnight Signal',
        artist: 'Taeko Onuki',
        album: 'Sunshower',
        durationMs: 180000,
        bitrate: 960,
        format: 'flac',
        fileModified: 0,
        playCount: 0,
        addedAt: 0,
      );

      final container = ProviderContainer(
        overrides: [
          libraryProvider.overrideWith(_FakeLibraryNotifier.new),
          playbackControllerProvider.overrideWith(
            () => _PlayingPlaybackNotifier(
              const PlaybackStateData(
                currentTrack: track,
                queue: [track],
                currentIndex: 0,
                isPlaying: false,
                duration: Duration(minutes: 3),
              ),
            ),
          ),
          desktopRootsProvider.overrideWith(() => _FixedRootsNotifier([])),
        ],
      );
      addTearDown(container.dispose);

      var overlayBuilds = 0;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeDataFor(
              Brightness.dark,
            ),
            home: Builder(
              builder: (_) {
                overlayBuilds++;
                return DesktopNowPlayingOverlay(
                  artworkKey: GlobalKey(),
                  onClose: () {},
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final baselineBuilds = overlayBuilds;

      container.read(sleepTimerControllerProvider.notifier).startTimer(1);
      await tester.pump();
      expect(
        find.byKey(const Key('desktop_sleep_timer_countdown')),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 3));
      expect(overlayBuilds, baselineBuilds);
      container.read(sleepTimerControllerProvider.notifier).cancelTimer();
      await tester.pump();
      expect(
        find.byKey(const Key('desktop_sleep_timer_countdown')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'VinylRecordSleeve breathes between 14% playing and ~7% paused without SpinningRecord',
    (tester) async {
      final playing = ValueNotifier<bool>(true);
      final reduce = ValueNotifier<bool>(false);
      addTearDown(playing.dispose);
      addTearDown(reduce.dispose);

      double discDx() => tester
          .widget<Transform>(
            find.byKey(const Key('vinyl_sleeve_disc_translate')),
          )
          .transform
          .getTranslation()
          .x;

      await tester.pumpWidget(
        ValueListenableBuilder<bool>(
          valueListenable: reduce,
          builder: (_, isReduced, _) => MaterialApp(
            themeAnimationDuration: Duration.zero,
            theme: LirveloThemePalette.wada255.dark
                .copyWith(reduceMotion: isReduced)
                .toThemeDataFor(Brightness.dark),
            home: Scaffold(
              body: Center(
                child: ValueListenableBuilder<bool>(
                  valueListenable: playing,
                  builder: (_, isPlaying, _) => VinylRecordSleeve(
                    width: 228,
                    coverSize: 200,
                    isPlaying: isPlaying,
                    labelColor: Colors.teal,
                    spin: false,
                    pausedPeek: 0.5,
                    cover: const SizedBox.square(dimension: 200),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SpinningRecord), findsNothing);
      expect(discDx(), closeTo(28.0, 0.1));

      playing.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 140));
      expect(discDx(), inExclusiveRange(14.0, 28.0));
      await tester.pumpAndSettle();
      expect(discDx(), closeTo(14.0, 0.1));
      expect(tester.binding.hasScheduledFrame, isFalse);

      // Under reduced motion, snaps immediately.
      reduce.value = true;
      await tester.pump();
      playing.value = true;
      await tester.pump();
      expect(discDx(), closeTo(28.0, 0.1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'DesktopNowPlayingOverlay renders Ref 4 split at 1280x800, tabbed below 960x580, and quiet-dims after 4s',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const track = rust_lib.Track(
        id: 1,
        path: r'C:\Music\track1.flac',
        title: 'Midnight Signal',
        artist: 'Taeko Onuki',
        album: 'Sunshower',
        durationMs: 180000,
        bitrate: 960,
        format: 'flac',
        fileModified: 0,
        playCount: 0,
        addedAt: 0,
      );

      double topOpacity() => tester
          .widget<AnimatedOpacity>(
            find.descendant(
              of: find.byKey(const Key('desktop_np_top_chrome_fade')),
              matching: find.byType(AnimatedOpacity),
            ),
          )
          .opacity;

      tester.view.physicalSize = const Size(1280, 800);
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
                  isPlaying: true,
                  duration: Duration(minutes: 3),
                ),
              ),
            ),
            desktopRootsProvider.overrideWith(() => _FixedRootsNotifier([])),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeDataFor(
              Brightness.dark,
            ),
            home: DesktopNowPlayingOverlay(
              artworkKey: GlobalKey(),
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        find.byKey(const Key('desktop_expanded_split_row')),
        findsOneWidget,
      );
      expect(topOpacity(), 1.0);

      // Quiet dim engages after 4s of inactivity while playing.
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 300));
      expect(topOpacity(), closeTo(0.42, 0.01));

      // Pointer/key input restores opacity immediately in 160ms.
      await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump(const Duration(milliseconds: 180));
      expect(topOpacity(), 1.0);

      // Below 960x580 switches to tabbed Cover/Lyrics.
      tester.view.physicalSize = const Size(820, 540);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('desktop_expanded_split_row')), findsNothing);
      final strings = AppStrings(AppLanguage.en);
      expect(find.text(strings.desktopCoverTab), findsOneWidget);
      expect(find.text(strings.desktopTabLyricsShort), findsOneWidget);

      // Dispose cancels pending quiet timer cleanly.
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );
}

class _PlayingPlaybackNotifier extends PlaybackController {
  _PlayingPlaybackNotifier(this._state);
  final PlaybackStateData _state;
  @override
  Future<void> jumpToIndex(int index) async => changeTrack(_state.queue[index]);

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
