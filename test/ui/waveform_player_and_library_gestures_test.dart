import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/waveform_seekbar.dart';
import 'package:lirvelo/ui/library/library_tab.dart';
import 'package:lirvelo/ui/now_playing/now_playing_screen.dart';
import 'package:lirvelo/ui/now_playing/synced_lyrics_view.dart';
import 'package:lirvelo/ui/onboarding/onboarding_screen.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart'
    show kLirveloBuyMeACoffeeUrl;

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

class _StubLyricsController extends LyricsController {
  @override
  LyricsState build() => const LyricsState();
}

rust.Track _track(int id, String title) => rust.Track(
  id: id,
  path: '/music/$title.flac',
  title: title,
  artist: 'Artist $id',
  album: 'Album $id',
  durationMs: 180000,
  format: 'FLAC',
  fileModified: 1000,
  addedAt: 1000,
  playCount: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Sprint 1C Visual, Gesture & Animation Polish', () {
    testWidgets(
      'WaveformSeekbar renders squiggly (playing/paused/reduceMotion) and segmented styles',
      (tester) async {
        final baseTokens = LirveloThemePalette.wada255.dark;
        double? soughtRatio;

        await tester.pumpWidget(
          MaterialApp(
            theme: baseTokens.toThemeData(),
            home: Scaffold(
              body: Center(
                child: WaveformSeekbar(
                  progress: 0.5,
                  style: ProgressBarStyle.squiggly,
                  isPlaying: true,
                  tokens: baseTokens,
                  onSeek: (r) => soughtRatio = r,
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byKey(const Key('seekbar_squiggly_paint')), findsOneWidget);

        await tester.tap(find.byType(WaveformSeekbar));
        expect(soughtRatio, isNotNull);

        // Pause flattens cleanly, reduceMotion stops animation cleanly
        await tester.pumpWidget(
          MaterialApp(
            theme: baseTokens.copyWith(reduceMotion: true).toThemeData(),
            home: Scaffold(
              body: Center(
                child: WaveformSeekbar(
                  progress: 0.5,
                  style: ProgressBarStyle.squiggly,
                  isPlaying: false,
                  tokens: baseTokens.copyWith(reduceMotion: true),
                  onSeek: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byKey(const Key('seekbar_squiggly_paint')), findsOneWidget);

        // Segmented style
        await tester.pumpWidget(
          MaterialApp(
            theme: baseTokens.toThemeData(),
            home: Scaffold(
              body: Center(
                child: WaveformSeekbar(
                  progress: 0.4,
                  style: ProgressBarStyle.segmented,
                  isPlaying: true,
                  tokens: baseTokens,
                  onSeek: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const Key('seekbar_segmented_paint')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    test('NowPlayingSwipeUpAction persists across restarts', () async {
      SharedPreferences.setMockInitialValues({});

      final c1 = ProviderContainer();
      final ctrl1 = c1.read(appSettingsProvider.notifier);
      await ctrl1.setNowPlayingSwipeUpAction(NowPlayingSwipeUpAction.lyrics);
      c1.dispose();

      final c2 = ProviderContainer();
      addTearDown(c2.dispose);
      c2.read(appSettingsProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(
        c2.read(appSettingsProvider).nowPlayingSwipeUpAction,
        NowPlayingSwipeUpAction.lyrics,
      );
    });

    testWidgets(
      'NowPlayingScreen swipe-up opens Queue or switches to Lyrics per setting',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final track = _track(1, 'Alpha');
        final playbackState = PlaybackStateData(
          currentTrack: track,
          queue: [track, _track(2, 'Beta')],
          currentIndex: 0,
          isPlaying: true,
          duration: const Duration(minutes: 3),
        );

        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(
              () => _StubPlaybackController(playbackState),
            ),
            lyricsControllerProvider.overrideWith(_StubLyricsController.new),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: const NowPlayingScreen(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        // Default action = queue
        await tester.fling(
          find.byKey(const Key('now_playing_swipe_up_hint')),
          const Offset(0, -140),
          800,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('Beta'), findsOneWidget);

        // Dismiss queue sheet
        Navigator.of(tester.element(find.byType(NowPlayingScreen))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        // Switch setting to lyrics and swipe up on cover
        await container
            .read(appSettingsProvider.notifier)
            .setNowPlayingSwipeUpAction(NowPlayingSwipeUpAction.lyrics);
        await tester.pump();

        await tester.fling(
          find.byKey(const Key('now_playing_cover_swipe_area')),
          const Offset(0, -160),
          900,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byType(SyncedLyricsView), findsOneWidget);
      },
    );

    testWidgets(
      'Onboarding Step 4 support button opens BuyMeACoffee URL on tap',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final calls = <MethodCall>[];
        const channel = MethodChannel('com.lirvelo.app/library');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (call) async {
            calls.add(call);
            if (call.method == 'openExternalUrl') return true;
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(
                () => _StubLibraryController(const LibraryState()),
              ),
              playbackControllerProvider.overrideWith(
                () => _StubPlaybackController(const PlaybackStateData()),
              ),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: const OnboardingScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Advance to Step 4
        for (var i = 0; i < 3; i++) {
          await tester.tap(find.byKey(const Key('onboarding_next_btn')));
          await tester.pumpAndSettle();
        }

        final supportFinder = find.byKey(
          const Key('onboarding_support_footnote'),
        );
        expect(supportFinder, findsOneWidget);

        await tester.tap(supportFinder);
        await tester.pump();
        expect(
          calls.any(
            (c) =>
                c.method == 'openExternalUrl' &&
                (c.arguments as Map?)?['url'] == kLirveloBuyMeACoffeeUrl,
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'Library alphabet scroller tracks scroll letter and shows bubble while scrubbing',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final tracks = <rust.Track>[
          for (var i = 0; i < 15; i++) _track(i + 1, 'Alpha $i'),
          for (var i = 0; i < 15; i++) _track(i + 16, 'Zulu $i'),
        ];

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(
                () => _StubLibraryController(
                  LibraryState(permission: 'granted', tracks: tracks),
                ),
              ),
              playbackControllerProvider.overrideWith(
                () => _StubPlaybackController(const PlaybackStateData()),
              ),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: const Scaffold(body: LibraryTab()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final strip = find.byKey(const Key('alphabet_scroller_strip'));
        expect(strip, findsOneWidget);

        // Scroll list down toward Z tracks
        await tester.drag(
          find.byKey(const Key('library_tracks_listview')),
          const Offset(0, -1000),
        );
        await tester.pumpAndSettle();

        // Scrub the A-Z strip to verify finger-tracking bubble appears
        final box = tester.getRect(strip);
        final gesture = await tester.startGesture(
          Offset(box.center.dx, box.bottom - 12),
        );
        await gesture.moveBy(const Offset(0, -20));
        await tester.pump(const Duration(milliseconds: 80));
        expect(
          find.byKey(const Key('alphabet_scroller_bubble')),
          findsOneWidget,
        );

        await gesture.up();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('alphabet_scroller_bubble')), findsNothing);
      },
    );
  });
}
