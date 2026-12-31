import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/desktop_library.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/record_print.dart';
import 'package:lirvelo/ui/library/library_tab.dart';
import 'package:lirvelo/ui/mini_player/floating_mini_player.dart';
import 'package:lirvelo/ui/navigation/desktop_player.dart';
import 'package:lirvelo/ui/navigation/main_navigation_shell.dart';
import 'package:lirvelo/ui/now_playing/now_playing_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubLibraryNotifier extends LibraryController {
  @override
  Future<LibraryState> build() async =>
      LibraryState(permission: 'granted', tracks: [_sampleTrack()]);
}

class _StubPlaybackNotifier extends PlaybackController {
  _StubPlaybackNotifier(this._initial);

  final PlaybackStateData _initial;

  @override
  Future<PlaybackStateData> build() async => _initial;
}

class _StubLyricsNotifier extends LyricsController {
  @override
  LyricsState build() => const LyricsState();
}

class _EmptyRootsNotifier extends DesktopRootsNotifier {
  @override
  Future<List<String>> build() async => const [];
}

rust_lib.Track _sampleTrack() => const rust_lib.Track(
  id: 1,
  path: '/music/test_track.flac',
  title: 'Midnight Signal',
  artist: 'Taeko Onuki',
  album: 'Sunshower',
  durationMs: 240000,
  bitrate: 960,
  format: 'flac',
  fileModified: 0,
  playCount: 0,
  addedAt: 0,
);

double _rotationAngle(WidgetTester tester) {
  final transform = tester.widget<Transform>(
    find.byKey(const Key('spinning_record_rotation')).first,
  );
  final storage = transform.transform.storage;
  return math.atan2(storage[1], storage[0]);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    'slim bottom dock and mini player geometry & 2.0x text scale safety',
    (tester) async {
      SharedPreferences.setMockInitialValues({'theme_startup_tab': 0});
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final track = _sampleTrack();
      Future<void> mountShell(double scale) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(_StubLibraryNotifier.new),
              playbackControllerProvider.overrideWith(
                () => _StubPlaybackNotifier(
                  PlaybackStateData(
                    currentTrack: track,
                    queue: [track],
                    currentIndex: 0,
                    isPlaying: false,
                  ),
                ),
              ),
              lyricsControllerProvider.overrideWith(_StubLyricsNotifier.new),
              stringsProvider.overrideWithValue(
                const AppStrings(AppLanguage.en),
              ),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
      }

      await mountShell(1.0);
      final dockFinder = find.byKey(const Key('floating_nav_dock'));
      final dockRect = tester.getRect(dockFinder);
      final dockInnerRect = tester.getRect(
        find
            .descendant(of: dockFinder, matching: find.byType(DecoratedBox))
            .first,
      );
      final miniCard = find
          .descendant(
            of: find.byType(FloatingMiniPlayer),
            matching: find.byType(DecoratedBox),
          )
          .first;
      final miniRect = tester.getRect(miniCard);
      final playRect = tester.getRect(
        find.byKey(const Key('mini_player_play_disc')),
      );

      expect(dockInnerRect.height, 52.0);
      expect(miniRect.height, inInclusiveRange(54.0, 64.0));
      expect(miniRect.top, lessThan(dockRect.top));
      expect(dockInnerRect.left, closeTo(12.0, 0.5));
      expect(miniRect.left, closeTo(dockInnerRect.left, 0.5));
      expect(miniRect.right, closeTo(dockInnerRect.right, 0.5));
      expect(dockInnerRect.top - miniRect.bottom, closeTo(8.0, 0.5));
      final miniProgress = find.descendant(
        of: find.byType(FloatingMiniPlayer),
        matching: find.byType(LinearProgressIndicator),
      );
      expect(
        tester.getBottomLeft(miniProgress).dy,
        closeTo(miniRect.bottom, 1.0),
      );
      final play = find.byKey(const Key('mini_player_play_disc'));
      final decoration =
          tester.widget<Container>(play).decoration as BoxDecoration;
      expect(decoration.shape, BoxShape.circle);
      final playTarget = find.descendant(
        of: find.byKey(const Key('mini_player_play_button')),
        matching: find.byType(IconButton),
      );
      expect(tester.getSize(playTarget), const Size.square(42));
      final action = tester.widget<IconButton>(playTarget);
      expect(
        action.style!.shape!.resolve({WidgetState.focused}),
        isA<CircleBorder>(),
      );
      expect(playRect.width, inInclusiveRange(40.0, 44.0));
      expect(playRect.height, inInclusiveRange(40.0, 44.0));
      expect(dockRect.bottom - miniRect.top, inInclusiveRange(112.0, 134.0));
      expect(tester.takeException(), isNull);

      // Verify 2.0x text scale on LibraryTab + FloatingMiniPlayer with zero overflow.
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('scale_2x_scope'),
          overrides: [
            libraryProvider.overrideWith(_StubLibraryNotifier.new),
            playbackControllerProvider.overrideWith(
              () => _StubPlaybackNotifier(
                PlaybackStateData(
                  currentTrack: track,
                  queue: [track],
                  currentIndex: 0,
                  isPlaying: false,
                ),
              ),
            ),
            lyricsControllerProvider.overrideWith(_StubLyricsNotifier.new),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2.0)),
              child: child!,
            ),
            home: Scaffold(
              body: const LibraryTab(),
              bottomNavigationBar: FloatingMiniPlayer(onOpen: () {}),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(
        find.byKey(const Key('floating_mini_player_bar')).hitTestable(),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('mini_player_play_button')).hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'SpinningRecord rotates smoothly, preserves angle on pause, and resumes',
    (tester) async {
      final playing = ValueNotifier<bool>(true);
      addTearDown(playing.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: LirveloThemePalette.wada255.dark.toThemeData(),
          home: Scaffold(
            body: Center(
              child: ValueListenableBuilder<bool>(
                valueListenable: playing,
                builder: (_, isPlaying, _) => SpinningRecord(
                  size: 160,
                  label: Colors.teal,
                  isPlaying: isPlaying,
                ),
              ),
            ),
          ),
        ),
      );

      await tester.pump();
      expect(_rotationAngle(tester), closeTo(0.0, 0.001));

      await tester.pump(const Duration(seconds: 3));
      final pausedAngle = _rotationAngle(tester);
      expect(pausedAngle, greaterThan(0.5));

      playing.value = false;
      await tester.pump();
      expect(_rotationAngle(tester), closeTo(pausedAngle, 0.001));

      await tester.pump(const Duration(seconds: 2));
      expect(_rotationAngle(tester), closeTo(pausedAngle, 0.001));

      playing.value = true;
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(_rotationAngle(tester), greaterThan(pausedAngle + 0.3));
    },
  );

  testWidgets(
    'SpinningRecord stops all ticks for reduceMotion, disableAnimations, AnimationSpeed.off, TickerMode, and lifecycle',
    (tester) async {
      Future<void> expectStatic({
        required LirveloThemeTokens tokens,
        bool disableAnimations = false,
        bool tickerEnabled = true,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            themeAnimationDuration: Duration.zero,
            theme: tokens.toThemeData(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(disableAnimations: disableAnimations),
              child: child!,
            ),
            home: TickerMode(
              enabled: tickerEnabled,
              child: const Scaffold(
                body: Center(
                  child: SpinningRecord(
                    size: 160,
                    label: Colors.teal,
                    isPlaying: true,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final start = _rotationAngle(tester);
        await tester.pump(const Duration(seconds: 2));
        expect(_rotationAngle(tester), closeTo(start, 0.0001));
      }

      await expectStatic(
        tokens: LirveloThemePalette.wada255.dark.copyWith(reduceMotion: true),
      );
      await expectStatic(
        tokens: LirveloThemePalette.wada255.dark,
        disableAnimations: true,
      );
      await expectStatic(
        tokens: LirveloThemePalette.wada255.dark.copyWith(
          animationSpeed: AnimationSpeed.off,
        ),
      );
      await expectStatic(
        tokens: LirveloThemePalette.wada255.dark,
        tickerEnabled: false,
      );

      // Lifecycle pause/hidden stops ticks while keeping current angle.
      await tester.pumpWidget(
        MaterialApp(
          theme: LirveloThemePalette.wada255.dark.toThemeData(),
          home: const Scaffold(
            body: Center(
              child: SpinningRecord(
                size: 160,
                label: Colors.teal,
                isPlaying: true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      final beforePause = _rotationAngle(tester);
      expect(beforePause, greaterThan(0.2));

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(_rotationAngle(tester), closeTo(beforePause, 0.0001));

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(_rotationAngle(tester), greaterThan(beforePause + 0.2));
    },
  );

  testWidgets(
    'Android NowPlayingScreen and Windows DesktopNowPlayingOverlay both spin vinyl while playing',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'settings_now_playing_style': 'classic',
      });
      final track = _sampleTrack();

      // 1. Android NowPlayingScreen
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('android_now_playing_scope'),
          overrides: [
            libraryProvider.overrideWith(_StubLibraryNotifier.new),
            playbackControllerProvider.overrideWith(
              () => _StubPlaybackNotifier(
                PlaybackStateData(
                  currentTrack: track,
                  queue: [track],
                  currentIndex: 0,
                  isPlaying: true,
                ),
              ),
            ),
            lyricsControllerProvider.overrideWith(_StubLyricsNotifier.new),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: const NowPlayingScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(SpinningRecord), findsOneWidget);
      final androidStart = _rotationAngle(tester);
      await tester.pump(const Duration(seconds: 2));
      expect(_rotationAngle(tester), greaterThan(androidStart + 0.2));

      // 2. Windows DesktopNowPlayingOverlay
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      tester.view.physicalSize = const Size(1280, 800);
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('windows_now_playing_scope'),
          overrides: [
            libraryProvider.overrideWith(_StubLibraryNotifier.new),
            playbackControllerProvider.overrideWith(
              () => _StubPlaybackNotifier(
                PlaybackStateData(
                  currentTrack: track,
                  queue: [track],
                  currentIndex: 0,
                  isPlaying: true,
                ),
              ),
            ),
            lyricsControllerProvider.overrideWith(_StubLyricsNotifier.new),
            desktopRootsProvider.overrideWith(_EmptyRootsNotifier.new),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: DesktopNowPlayingOverlay(
              artworkKey: GlobalKey(),
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(SpinningRecord), findsOneWidget);
      final windowsStart = _rotationAngle(tester);
      await tester.pump(const Duration(seconds: 2));
      expect(_rotationAngle(tester), greaterThan(windowsStart + 0.2));
      expect(tester.takeException(), isNull);
    },
  );
}
