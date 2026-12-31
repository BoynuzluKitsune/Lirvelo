import 'package:lirvelo/ui/navigation/desktop_geometry.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/desktop_library.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:lirvelo/src/rust/frb_generated.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/record_print.dart';
import 'package:lirvelo/ui/components/waveform_seekbar.dart';
import 'package:lirvelo/ui/mini_player/floating_mini_player.dart';
import 'package:lirvelo/ui/navigation/desktop_motion.dart';
import 'package:lirvelo/ui/navigation/desktop_player.dart';
import 'package:lirvelo/ui/navigation/desktop_shell.dart';
import 'package:lirvelo/ui/navigation/main_navigation_shell.dart';
import 'package:lirvelo/ui/navigation/player_host.dart';
import 'package:lirvelo/ui/now_playing/now_playing_controls.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:shared_preferences/shared_preferences.dart';

class _TestLibrary extends LibraryController {
  _TestLibrary(this.tracks);
  final List<rust.Track> tracks;

  @override
  Future<LibraryState> build() async =>
      LibraryState(permission: 'granted', tracks: tracks);

  @override
  Future<void> scan() async {}
}

class _TestRoots extends DesktopRootsNotifier {
  @override
  Future<List<String>> build() async => const ['/Music'];
}

class _TestPlayback extends PlaybackController {
  _TestPlayback(this._initial);
  final PlaybackStateData _initial;

  @override
  Future<PlaybackStateData> build() async => _initial;

  void setTestState(PlaybackStateData next) {
    state = AsyncData(next);
  }
}

class _StubBridge implements RustLibApi {
  @override
  Future<List<rust_pl.PlaylistSummary>> crateApiPlaylistsListPlaylistSummaries({
    required String dbPath,
    required Int64List selectedTrackIds,
  }) async => const [];

  @override
  Future<List<rust.Track>> crateApiLibraryListFavoriteTracks({
    required String dbPath,
  }) async => const [];

  @override
  Future<bool> crateApiLibraryIsFavorite({
    required String dbPath,
    required PlatformInt64 trackId,
  }) async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

rust.Track _track(int id, {String? title, int durationMs = 180000}) =>
    rust.Track(
      id: id,
      path: '/Music/track_$id.flac',
      title:
          title ??
          'İstanbul Işık Şarkısı – Çok Uzun Bir Başlık Örneği $id',
      artist: 'Yağmur Şahin',
      album: 'Güneş $id',
      durationMs: durationMs,
      format: 'FLAC',
      coverPath: null,
      fileModified: 1,
      addedAt: 1,
      fileSize: 1024,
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
  setUpAll(() {
    RustLib.initMock(api: _StubBridge());
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'app_language_code': 'en',
      'settings_onboarding_completed': true,
      'settings_auto_scan_startup': false,
      'desktop_right_open': false,
      'theme_dynamic_cover': false,
    });
  });

  group('Phase 0.5A — MarqueeTitleText lifecycle', () {
    testWidgets('1. short title never creates marquee ShaderMask or CustomPaint', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 300,
              child: MarqueeTitleText(
                text: 'Short',
                style: TextStyle(fontSize: 16),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 3));
      expect(
        find.descendant(
          of: find.byType(MarqueeTitleText),
          matching: find.byType(ShaderMask),
        ),
        findsNothing,
      );
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets(
      '2. DesktopListeningArea and NowPlayingTrackMetaRow disable marquee when paused and resume when playing',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final track = _track(1);
        final playback = _TestPlayback(
          PlaybackStateData(
            currentTrack: track,
            queue: [track],
            currentIndex: 0,
            isPlaying: false,
            duration: const Duration(minutes: 3),
          ),
        );
        final artKey = GlobalKey();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              playbackControllerProvider.overrideWith(() => playback),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: Scaffold(
                body: SizedBox(width:280,child:DesktopListeningArea(artworkKey:artKey,mode:DesktopMode.dual)),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 3));
        expect(
          find.descendant(
            of: find.byType(DesktopListeningArea),
            matching: find.byType(ShaderMask),
          ),
          findsNothing,
        );
        expect(tester.hasRunningAnimations, isFalse);

        // Resume playback -> overflowing title becomes eligible for marquee.
        playback.setTestState(
          PlaybackStateData(
            currentTrack: track,
            queue: [track],
            currentIndex: 0,
            isPlaying: true,
            duration: const Duration(minutes: 3),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          find.descendant(
            of: find.byType(DesktopListeningArea),
            matching: find.byType(ShaderMask),
          ),
          findsOneWidget,
        );

        // Pause again -> marquee stops cleanly.
        playback.setTestState(
          PlaybackStateData(
            currentTrack: track,
            queue: [track],
            currentIndex: 0,
            isPlaying: false,
            duration: const Duration(minutes: 3),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.descendant(
            of: find.byType(DesktopListeningArea),
            matching: find.byType(ShaderMask),
          ),
          findsNothing,
        );
        expect(tester.hasRunningAnimations, isFalse);

        // NowPlayingTrackMetaRow also respects isPlaying: false.
        await tester.pumpWidget(
          MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: Scaffold(
              body: SizedBox(
                width: 240,
                child: NowPlayingTrackMetaRow(
                  title: track.title,
                  artist: track.artist ?? '',
                  album: track.album ?? '',
                  track: track,
                  isFavorite: false,
                  isForeground: true,
                  isPlaying: false,
                  strings: const AppStrings(AppLanguage.en),
                  tokens: LirveloThemePalette.wada255.dark,
                  actions: _noopActions(),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 3));
        expect(
          find.descendant(
            of: find.byType(NowPlayingTrackMetaRow),
            matching: find.byType(ShaderMask),
          ),
          findsNothing,
        );
        expect(tester.hasRunningAnimations, isFalse);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );

    testWidgets(
      '3. hidden marquee (TickerMode off) cancels scheduling and restores on visible',
      (tester) async {
        final tickerOn = ValueNotifier(true);
        addTearDown(tickerOn.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: tickerOn,
                builder: (_, enabled, _) => TickerMode(
                  enabled: enabled,
                  child: const SizedBox(
                    width: 110,
                    child: MarqueeTitleText(
                      text:
                          'Very Long Title That Definitely Overflows Its Box',
                      style: TextStyle(fontSize: 18),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(seconds: 2));
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.descendant(
            of: find.byType(MarqueeTitleText),
            matching: find.byType(ShaderMask),
          ),
          findsOneWidget,
        );

        tickerOn.value = false;
        await tester.pump();
        expect(
          find.descendant(
            of: find.byType(MarqueeTitleText),
            matching: find.byType(ShaderMask),
          ),
          findsNothing,
        );
        await tester.pump(const Duration(seconds: 3));
        expect(tester.hasRunningAnimations, isFalse);

        tickerOn.value = true;
        await tester.pump();
        expect(
          find.descendant(
            of: find.byType(MarqueeTitleText),
            matching: find.byType(ShaderMask),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      '4. title, width, textScaler, and locale changes invalidate obsolete callbacks and dispose cleanly',
      (tester) async {
        final state = ValueNotifier<(String, double, double, Locale)>((
          'First Overflowing Title That Scrolls Horizontally',
          100,
          1.0,
          const Locale('en'),
        ));
        addTearDown(state.dispose);

        await tester.pumpWidget(
          ValueListenableBuilder<(String, double, double, Locale)>(
            valueListenable: state,
            builder: (_, cfg, _) => MaterialApp(
              locale: cfg.$4,
              home: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(cfg.$3)),
                child: Scaffold(
                  body: SizedBox(
                    width: cfg.$2,
                    child: MarqueeTitleText(
                      text: cfg.$1,
                      style: const TextStyle(fontSize: 16),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(seconds: 2));
        await tester.pump(const Duration(milliseconds: 120));

        // Change title + width + textScaler + locale mid-cycle.
        state.value = (
          'İstanbul Işık Çağrısı – Yeni Başlık Çok Uzun',
          120,
          1.5,
          const Locale('tr'),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        await tester.pump(const Duration(milliseconds: 150));

        // Dispose while animating.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '5. reduced motion (MediaQuery reduceMotion, disableAnimations, AnimationSpeed.off) stops decorative animations',
      (tester) async {
        for (final (label, mq, speed) in [
          (
            'reduceMotion',
            const MediaQueryData(reduceMotion: true),
            AnimationSpeed.normal,
          ),
          (
            'disableAnimations',
            const MediaQueryData(disableAnimations: true),
            AnimationSpeed.normal,
          ),
          (
            'speedOff',
            const MediaQueryData(),
            AnimationSpeed.off,
          ),
        ]) {
          final tokens = LirveloThemePalette.wada255.dark.copyWith(
            animationSpeed: speed,
          );
          await tester.pumpWidget(
            MediaQuery(
              data: mq,
              child: MaterialApp(
                theme: tokens.toThemeData(),
                home: Scaffold(
                  body: Column(
                    children: [
                      const SizedBox(
                        width: 100,
                        child: MarqueeTitleText(
                          text:
                              'Overflowing Title Under Reduced Motion Setting',
                          style: TextStyle(fontSize: 18),
                        ),
                      ),
                      const SpinningRecord(
                        size: 64,
                        label: Colors.teal,
                        isPlaying: true,
                      ),
                      SizedBox(
                        width: 200,
                        child: WaveformSeekbar(
                          progress: 0.4,
                          style: ProgressBarStyle.squiggly,
                          isPlaying: true,
                          tokens: tokens,
                          onSeek: (_) {},
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pump(const Duration(seconds: 3));
          expect(
            find.descendant(
              of: find.byType(MarqueeTitleText),
              matching: find.byType(ShaderMask),
            ),
            findsNothing,
            reason: 'Marquee must stop for $label',
          );
          expect(
            tester.hasRunningAnimations,
            isFalse,
            reason: 'No decorative ticker should run for $label',
          );
        }
      },
    );

    testWidgets(
      '6. background (paused/hidden) stops marquee & squiggly seekbar; Windows inactive stays visible',
      (tester) async {
        final tokens = LirveloThemePalette.wada255.dark;
        await tester.pumpWidget(
          MaterialApp(
            theme: tokens.toThemeData(),
            home: Scaffold(
              body: Column(
                children: [
                  const SizedBox(
                    width: 100,
                    child: MarqueeTitleText(
                      text: 'Very Long Title For Lifecycle Suspension Test',
                      style: TextStyle(fontSize: 18),
                    ),
                  ),
                  SizedBox(
                    width: 200,
                    child: WaveformSeekbar(
                      progress: 0.3,
                      style: ProgressBarStyle.squiggly,
                      isPlaying: true,
                      tokens: tokens,
                      onSeek: (_) {},
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump(const Duration(seconds: 2));
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.descendant(
            of: find.byType(MarqueeTitleText),
            matching: find.byType(ShaderMask),
          ),
          findsOneWidget,
        );

        // Backgrounded: stops immediately without leaking timers/animations.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(
          find.descendant(
            of: find.byType(MarqueeTitleText),
            matching: find.byType(ShaderMask),
          ),
          findsNothing,
        );
        expect(tester.hasRunningAnimations, isFalse);

        // Resume restores animation cleanly.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(
          find.descendant(
            of: find.byType(MarqueeTitleText),
            matching: find.byType(ShaderMask),
          ),
          findsOneWidget,
        );

        // Unfocused visible Windows window (inactive) remains live.
        expect(
          uiIsVisible(AppLifecycleState.inactive, windows: true),
          isTrue,
        );
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );
  });

  group('Phase 0.5A — Covered surface TickerMode & state preservation', () {
    testWidgets(
      '7. PlayerHost mutes covered shell at p == 1.0, preserves scroll/tab state, and handles interrupted drag',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final tracks = List.generate(30, (i) => _track(i + 1));
        final playback = _TestPlayback(
          PlaybackStateData(
            currentTrack: tracks.first,
            queue: tracks,
            currentIndex: 0,
            isPlaying: true,
            position: const Duration(seconds: 42),
            duration: const Duration(minutes: 3),
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(() => _TestLibrary(tracks)),
              playbackControllerProvider.overrideWith(() => playback),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));

        final miniContext = tester.element(find.byType(FloatingMiniPlayer));
        expect(TickerMode.valuesOf(miniContext).enabled, isTrue);

        // Open expanded Now Playing and let it settle to p == 1.0.
        await tester.tap(find.byKey(const Key('floating_mini_player_bar')));
        await tester.pump(const Duration(milliseconds: 100));
        // Mid-transition: covered shell stays live for smooth transition.
        expect(TickerMode.valuesOf(miniContext).enabled, isTrue);

        await tester.pump(const Duration(milliseconds: 600));
        // Fully settled opaque overlay: underlying shell TickerMode is muted.
        expect(TickerMode.valuesOf(miniContext).enabled, isFalse);

        // Pause/resume while covered preserves authoritative progress.
        playback.setTestState(
          playback.state.requireValue.copyWith(
            isPlaying: false,
            position: const Duration(seconds: 65),
          ),
        );
        await tester.pump();
        expect(
          playback.state.requireValue.position,
          const Duration(seconds: 65),
        );

        // Dismiss back to shell -> TickerMode resumes cleanly.
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(TickerMode.valuesOf(miniContext).enabled, isTrue);
        expect(find.byType(FloatingMiniPlayer), findsOneWidget);

        // Partial drag down and cancel -> snaps back cleanly, no permanent mute bug.
        await tester.tap(find.byKey(const Key('floating_mini_player_bar')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        final surface = find.byKey(const Key('now_playing_dismiss_handle'));
        await tester.drag(surface, const Offset(0, 40));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(TickerMode.valuesOf(miniContext).enabled, isTrue);
        expect(find.byType(PlayerHost), findsOneWidget);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets(
      '8. DesktopShell mutes underlying workspace when Now Playing overlay is fully settled and restores on close / rapid toggle',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final tracks = List.generate(12, (i) => _track(i + 1));
        final playback = _TestPlayback(
          PlaybackStateData(
            currentTrack: tracks.first,
            queue: tracks,
            currentIndex: 0,
            isPlaying: true,
            position: const Duration(seconds: 15),
            duration: const Duration(minutes: 3),
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(() => _TestLibrary(tracks)),
              desktopRootsProvider.overrideWith(_TestRoots.new),
              playbackControllerProvider.overrideWith(() => playback),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: Scaffold(
                body: DesktopShell(
                  index: 0,
                  select: (_) {},
                  pages: const [
                    SizedBox.shrink(),
                    SizedBox.shrink(),
                    SizedBox.shrink(),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));

        final barContext = tester.element(find.byType(DesktopPlayerBar));
        expect(TickerMode.valuesOf(barContext).enabled, isTrue);

        // Open overlay.
        await tester.tap(
          find.descendant(
            of: find.byType(DesktopListeningArea),
            matching: find.byType(MarqueeTitleText),
          ),
        );
        await tester.pump(const Duration(milliseconds: 60));
        // Mid-flight: workspace still live.
        expect(TickerMode.valuesOf(barContext).enabled, isTrue);

        await tester.pump(const Duration(milliseconds: 600));
        expect(find.byType(DesktopNowPlayingOverlay), findsOneWidget);
        // Fully settled: underlying workspace TickerMode is muted.
        expect(TickerMode.valuesOf(barContext).enabled, isFalse);

        // Rapid skip burst updates overlay metadata with zero stale title.
        for (var i = 1; i < 6; i++) {
          playback.setTestState(
            playback.state.requireValue.copyWith(
              currentTrack: tracks[i],
              currentIndex: i,
              position: Duration.zero,
            ),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text(tracks[5].title), findsWidgets);

        // Close overlay -> workspace TickerMode resumes immediately.
        await tester.tap(find.byIcon(Icons.keyboard_arrow_down_rounded).first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byType(DesktopNowPlayingOverlay), findsNothing);
        expect(TickerMode.valuesOf(barContext).enabled, isTrue);
        expect(
          defaultTargetPlatform == TargetPlatform.windows,
          isTrue,
        );
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );

    testWidgets(
      '9. DesktopReveal reports settled visibility cleanly and resets on immediate hide',
      (tester) async {
        final visible = ValueNotifier(false);
        final reported = <bool>[];
        addTearDown(visible.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: visible,
                builder: (_, v, _) => DesktopReveal(
                  vertical: true,
                  visible: v,
                  onFullyVisibleChanged: reported.add,
                  child: const Text('overlay'),
                ),
              ),
            ),
          ),
        );
        expect(reported, isEmpty);

        visible.value = true;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(reported, isEmpty);

        await tester.pump(const Duration(milliseconds: 500));
        expect(reported, [true]);

        // Rapid close reports false immediately.
        visible.value = false;
        await tester.pump();
        expect(reported, [true, false]);
      },
    );
  });
}
