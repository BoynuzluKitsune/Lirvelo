import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/artwork_flow.dart';
import 'package:lirvelo/ui/library/library_tab.dart';
import 'package:lirvelo/ui/mini_player/floating_mini_player.dart';
import 'package:lirvelo/ui/navigation/main_navigation_shell.dart';
import 'package:lirvelo/ui/navigation/player_host.dart';
import 'package:lirvelo/ui/now_playing/now_playing_screen.dart';
import 'package:lirvelo/ui/playlists/playlists_tab.dart';
import 'package:lirvelo/ui/settings/settings_tab.dart';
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

rust_lib.Track _sampleTrack({
  String title = 'Midnight Signal Over the Quiet Harbor',
  String artist = 'Taeko Onuki & Friends',
}) => rust_lib.Track(
  id: 1,
  path: '/music/test_track.flac',
  title: title,
  artist: artist,
  album: 'Sunshower',
  durationMs: 240000,
  bitrate: 960,
  format: 'flac',
  fileModified: 0,
  playCount: 0,
  addedAt: 0,
);

Widget _wrapShell({
  required rust_lib.Track? track,
  required LirveloThemeTokens tokens,
  required AppLanguage language,
  double textScale = 1.0,
  EdgeInsets viewPadding = EdgeInsets.zero,
  EdgeInsets viewInsets = EdgeInsets.zero,
}) {
  return ProviderScope(
    overrides: [
      libraryProvider.overrideWith(_StubLibraryNotifier.new),
      playbackControllerProvider.overrideWith(
        () => _StubPlaybackNotifier(
          PlaybackStateData(
            currentTrack: track,
            queue: track == null ? const [] : [track],
            currentIndex: track == null ? -1 : 0,
            isPlaying: false,
            position: const Duration(seconds: 60),
            duration: const Duration(seconds: 240),
          ),
        ),
      ),
      lyricsControllerProvider.overrideWith(_StubLyricsNotifier.new),
      stringsProvider.overrideWithValue(AppStrings(language)),
    ],
    child: MaterialApp(
      theme: tokens.toThemeData(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          viewPadding: viewPadding,
          padding: viewPadding,
          viewInsets: viewInsets,
        ),
        child: child!,
      ),
      home: const MainNavigationShell(),
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'theme_startup_tab': 0});
  });

  testWidgets(
    'two-surface geometry, safe-inset applied once, tablet maxWidth 600, and clearance metric',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _wrapShell(
          track: _sampleTrack(),
          tokens: LirveloThemePalette.wada255.dark,
          language: AppLanguage.en,
          viewPadding: const EdgeInsets.only(bottom: 24),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();

      final dockRect = tester.getRect(
        find.byKey(const Key('floating_nav_dock')),
      );
      final miniRect = tester.getRect(
        find.byKey(const Key('floating_mini_player_bar')),
      );

      // Floating Stack overlay (no opaque bottomNavigationBar wall):
      // 52dp dock + 8dp bottom gap above 24dp safe inset, 8dp transparent gap between mini-player & dock.
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
      expect(scaffold.bottomNavigationBar, isNull);
      expect(dockRect.bottom, closeTo(844 - 24, 0.5));
      expect(dockRect.height, 52.0 + 8.0);
      expect(miniRect.height, greaterThanOrEqualTo(54.0));
      expect(dockRect.top - miniRect.bottom, closeTo(8.0, 1.0));
      expect(dockRect.left, closeTo(0.0, 0.5));
      expect(390 - dockRect.right, closeTo(0.0, 0.5));

      final activeTabCtx = tester.element(
        find.byType(PlaylistsTab, skipOffstage: false),
      );
      expect(
        AndroidBottomChromeMetrics.clearanceOf(activeTabCtx),
        closeTo(24.0 + dockRect.height + 8.0 + miniRect.height + 16.0, 1.0),
      );

      // Tablet width caps both surfaces at maxWidth 600 centered.
      tester.view.physicalSize = const Size(900, 800);
      await tester.pump();
      final tabletDock = tester.getRect(
        find.byKey(const Key('floating_nav_dock')),
      );
      final tabletMini = tester.getRect(
        find.byKey(const Key('floating_mini_player_bar')),
      );
      expect(tabletDock.width, closeTo(600.0, 0.5));
      expect(tabletMini.width, closeTo(600.0, 0.5));
      expect(tabletDock.center.dx, closeTo(450.0, 0.5));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'keyboard open hides floating surfaces via Offstage and TickerMode',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _wrapShell(
          track: _sampleTrack(),
          tokens: LirveloThemePalette.wada255.dark,
          language: AppLanguage.en,
          viewInsets: const EdgeInsets.only(bottom: 280),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();

      expect(
        find.byKey(const Key('floating_nav_dock')).hitTestable(),
        findsNothing,
      );
      expect(
        find.byKey(const Key('floating_mini_player_bar')).hitTestable(),
        findsNothing,
      );
      final activeTabCtx = tester.element(
        find.byType(PlaylistsTab, skipOffstage: false),
      );
      expect(AndroidBottomChromeMetrics.clearanceOf(activeTabCtx), 16.0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'TickerMode silences offstage tabs and covered shell, and skips ClipRRect at p == 1.0',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _wrapShell(
          track: _sampleTrack(),
          tokens: LirveloThemePalette.wada255.dark,
          language: AppLanguage.en,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();

      expect(
        TickerMode.valuesOf(
          tester.element(find.byType(PlaylistsTab, skipOffstage: false)),
        ).enabled,
        isTrue,
      );
      expect(
        TickerMode.valuesOf(
          tester.element(find.byType(LibraryTab, skipOffstage: false)),
        ).enabled,
        isFalse,
      );
      expect(
        TickerMode.valuesOf(
          tester.element(find.byType(SettingsTab, skipOffstage: false)),
        ).enabled,
        isFalse,
      );

      // Expand full Now Playing sheet.
      await tester.tap(find.byKey(const Key('floating_mini_player_bar')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      expect(
        TickerMode.valuesOf(
          tester.element(find.byType(PlaylistsTab, skipOffstage: false)),
        ).enabled,
        isFalse,
      );
      // Verify no _PlayerClip ClipRRect directly wraps NowPlayingScreen at p == 1.0.
      final nowPlayingParent = tester.widget(
        find
            .ancestor(
              of: find.byType(NowPlayingScreen),
              matching: find.byType(IgnorePointer),
            )
            .first,
      );
      expect(nowPlayingParent, isA<IgnorePointer>());
      expect(
        find.ancestor(
          of: find.byType(NowPlayingScreen),
          matching: find.byType(ClipRRect),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  test('ArtworkFlow.shouldRepaint and PlayerArtworkClip.shouldReclip compare inputs', () {
    final repaint = ValueNotifier<int>(0);
    addTearDown(repaint.dispose);
    Rect? noRect() => null;

    final flowA = ArtworkFlow(
      repaint: repaint,
      mini: noRect,
      full: noRect,
      progress: 0.2,
      spatial: true,
    );
    final flowSame = ArtworkFlow(
      repaint: repaint,
      mini: noRect,
      full: noRect,
      progress: 0.2,
      spatial: true,
    );
    final flowDiffProgress = ArtworkFlow(
      repaint: repaint,
      mini: noRect,
      full: noRect,
      progress: 0.5,
      spatial: true,
    );
    expect(flowA.shouldRepaint(flowSame), isFalse);
    expect(flowA.shouldRepaint(flowDiffProgress), isTrue);

    final clipA = PlayerArtworkClip(
      reclip: repaint,
      mini: noRect,
      full: noRect,
      progress: 0.2,
      spatial: true,
      smallRadius: 8,
      largeRadius: 16,
    );
    final clipSame = PlayerArtworkClip(
      reclip: repaint,
      mini: noRect,
      full: noRect,
      progress: 0.2,
      spatial: true,
      smallRadius: 8,
      largeRadius: 16,
    );
    final clipDiffRadius = PlayerArtworkClip(
      reclip: repaint,
      mini: noRect,
      full: noRect,
      progress: 0.2,
      spatial: true,
      smallRadius: 8,
      largeRadius: 20,
    );
    expect(clipA.shouldReclip(clipSame), isFalse);
    expect(clipA.shouldReclip(clipDiffRadius), isTrue);
  });

  testWidgets('cancelled horizontal mini-player swipe springs back cleanly', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playbackControllerProvider.overrideWith(
            () => _StubPlaybackNotifier(
              PlaybackStateData(
                currentTrack: _sampleTrack(),
                queue: [_sampleTrack()],
                currentIndex: 0,
                isPlaying: false,
              ),
            ),
          ),
          stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
        ],
        child: MaterialApp(
          theme: LirveloThemePalette.wada255.dark.toThemeData(),
          home: const Scaffold(body: Center(child: FloatingMiniPlayer())),
        ),
      ),
    );
    await tester.pump();

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('floating_mini_player_bar'))),
    );
    await gesture.moveBy(const Offset(24, 0));
    await tester.pump();
    await gesture.cancel();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    '390x844 and 320x640 matrix across TR/EN, Light/Dark/AMOLED, and 1.0x/1.5x/2.0x has zero overflow',
    (tester) async {
      final sizes = [const Size(390, 844), const Size(320, 640)];
      final themes = [
        LirveloThemePalette.wada255.light,
        LirveloThemePalette.wada255.dark,
        LirveloThemePalette.wada255.dark
            .copyWith(isPureBlack: true)
            .applyPureBlackIfNeeded(),
      ];
      final scales = [1.0, 1.5, 2.0];
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final size in sizes) {
        tester.view.physicalSize = size;
        for (final lang in AppLanguage.values) {
          for (final theme in themes) {
            for (final scale in scales) {
              await tester.pumpWidget(
                _wrapShell(
                  track: _sampleTrack(),
                  tokens: theme,
                  language: lang,
                  textScale: scale,
                ),
              );
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 150));
              expect(
                tester.takeException(),
                isNull,
                reason:
                    'Overflow at ${size.width}x${size.height} ${lang.name} ${theme.themeMode.name} ${scale}x',
              );
            }
          }
        }
      }
    },
  );
}
