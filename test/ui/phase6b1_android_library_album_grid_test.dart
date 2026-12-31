import 'dart:math' as math;
import 'dart:ui' show Tristate;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/library/library_tab.dart';
import 'package:lirvelo/ui/navigation/main_navigation_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

rust.Track _track({
  required int id,
  required String title,
  required String artist,
  required String album,
  String? folder,
  String? coverPath,
}) {
  final dir = folder ?? 'Folder${id.toString().padLeft(3, '0')}';
  return rust.Track(
    id: id,
    path: '/music/$dir/$title.flac',
    title: title,
    artist: artist,
    album: album,
    coverPath: coverPath,
    durationMs: 210000,
    format: 'FLAC',
    fileModified: 1000,
    addedAt: 1000,
    playCount: 0,
  );
}

List<rust.Track> _albumTracks(int count) => [
  for (var i = 0; i < count; i++)
    _track(
      id: i + 1,
      title: 'Track ${i.toString().padLeft(3, '0')}',
      artist: 'Artist ${i.toString().padLeft(3, '0')}',
      album: 'Album ${i.toString().padLeft(3, '0')}',
      folder: 'Folder_${i.toString().padLeft(3, '0')}',
    ),
];

Future<void> _pumpLibraryTab(
  WidgetTester tester, {
  required List<rust.Track> tracks,
  required Size size,
  rust.Track? currentTrack,
  AppLanguage language = AppLanguage.en,
  double textScale = 1.0,
  EdgeInsets padding = EdgeInsets.zero,
  LirveloThemeTokens? tokens,
  bool wrapInShell = false,
}) async {
  SharedPreferences.setMockInitialValues({'theme_startup_tab': 0});
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  tester.view.padding = FakeViewPadding(
    left: padding.left,
    top: padding.top,
    right: padding.right,
    bottom: padding.bottom,
  );
  tester.view.viewPadding = FakeViewPadding(
    left: padding.left,
    top: padding.top,
    right: padding.right,
    bottom: padding.bottom,
  );
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPadding);
  addTearDown(tester.view.resetViewPadding);

  final effectiveTokens = tokens ?? LirveloThemePalette.wada255.dark;
  final playback = currentTrack == null
      ? const PlaybackStateData()
      : PlaybackStateData(
          currentTrack: currentTrack,
          queue: [currentTrack],
          currentIndex: 0,
          isPlaying: false,
          position: const Duration(seconds: 30),
          duration: const Duration(seconds: 210),
        );

  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        libraryProvider.overrideWith(
          () => _StubLibraryController(
            LibraryState(permission: 'granted', tracks: tracks),
          ),
        ),
        playbackControllerProvider.overrideWith(
          () => _StubPlaybackController(playback),
        ),
        lyricsControllerProvider.overrideWith(_StubLyricsController.new),
        stringsProvider.overrideWithValue(AppStrings(language)),
      ],
      child: MaterialApp(
        themeAnimationDuration: Duration.zero,
        theme: effectiveTokens.toThemeData(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: child!,
        ),
        home: wrapInShell
            ? const MainNavigationShell()
            : const Scaffold(body: LibraryTab()),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  if (wrapInShell) {
    await tester.tap(find.byKey(const Key('nav_tab_0')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }
}

Future<void> _switchToTab(WidgetTester tester, int index) async {
  final tab = find.byType(Tab).at(index);
  await tester.ensureVisible(tab);
  await tester.tap(tab);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 6B.1 responsive album grid breakpoints (frameless Wave 1)', () {
    final cases = <({double width, int cols, double margin, double gap, double side})>[
      (width: 320, cols: 2, margin: 16, gap: 14, side: (320 - 32 - 14) / 2),
      (width: 390, cols: 2, margin: 16, gap: 14, side: (390 - 32 - 14) / 2),
      (width: 519, cols: 2, margin: 16, gap: 14, side: (519 - 32 - 14) / 2),
      (width: 520, cols: 3, margin: 16, gap: 14, side: (520 - 32 - 28) / 3),
      (width: 719, cols: 3, margin: 16, gap: 14, side: (719 - 32 - 28) / 3),
      (width: 720, cols: 4, margin: 16, gap: 14, side: (720 - 32 - 42) / 4),
    ];

    for (final c in cases) {
      testWidgets(
        'width=${c.width} -> cols=${c.cols}, cover=${c.side.toStringAsFixed(2)}',
        (tester) async {
          final tracks = _albumTracks(12);
          await _pumpLibraryTab(
            tester,
            tracks: tracks,
            size: Size(c.width, 900),
          );
          await _switchToTab(tester, 1);

          final firstCover = find.byKey(const ValueKey('library_album_cover_Album 000'));
          final firstRect = tester.getRect(firstCover);
          expect(firstRect.width, closeTo(c.side, 0.5));
          expect(firstRect.height, closeTo(c.side, 0.5));
          expect(firstRect.left, closeTo(c.margin, 0.5));

          final secondCover = find.byKey(const ValueKey('library_album_cover_Album 001'));
          final secondRect = tester.getRect(secondCover);
          expect(secondRect.top, closeTo(firstRect.top, 0.5));
          expect(secondRect.left - firstRect.right, closeTo(c.gap, 0.5));

          // Frameless album tile renders directly on background without outer card border.
          final focusDecorated = tester.widget<DecoratedBox>(
            find.byKey(const ValueKey('library_album_focus_Album 000')),
          );
          expect((focusDecorated.decoration as BoxDecoration).border, isNull);
          final thumb = tester.widget<ArtworkThumbnail>(
            find.descendant(of: firstCover, matching: find.byType(ArtworkThumbnail)),
          );
          expect(thumb.borderWidth, 0);
          expect(thumb.radius, LirveloThemePalette.wada255.dark.radiusMd);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('cover corners follow sharp/soft/rounded tokens.radiusMd', (tester) async {
      final tracks = _albumTracks(4);
      for (final corner in const [4.0, 16.0, 24.0]) {
        final tokens = LirveloThemePalette.wada255.dark.copyWith(cornerRadius: corner);
        await _pumpLibraryTab(
          tester,
          tracks: tracks,
          size: const Size(390, 844),
          tokens: tokens,
        );
        await _switchToTab(tester, 1);

        final thumb = tester.widget<ArtworkThumbnail>(
          find.descendant(
            of: find.byKey(const ValueKey('library_album_cover_Album 000')),
            matching: find.byType(ArtworkThumbnail),
          ),
        );
        expect(thumb.radius, tokens.radiusMd);
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('Phase 6B.1 states, tab strip, virtualization & scroll preservation', () {
    testWidgets('currently playing and keyboard focus states are visible and detail opens on tap', (tester) async {
      final tracks = _albumTracks(6);
      final playing = tracks[1];
      const strings = AppStrings(AppLanguage.en);
      final tokens = LirveloThemePalette.wada255.dark;

      await _pumpLibraryTab(
        tester,
        tracks: tracks,
        size: const Size(390, 844),
        currentTrack: playing,
        tokens: tokens,
      );
      await _switchToTab(tester, 1);

      expect(
        find.byKey(ValueKey('library_album_playing_${playing.album}')),
        findsOneWidget,
      );
      final playingRing = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byKey(ValueKey('library_album_cover_${playing.album}')),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final playingBorder = (playingRing.decoration as BoxDecoration).border as Border;
      expect(playingBorder.top.width, 1.5);

      final playingTitle = tester.widget<Text>(find.text(playing.album!));
      expect(playingTitle.style?.fontWeight, FontWeight.w700);
      expect(playingTitle.style?.color, tokens.foregroundOn(tokens.backgroundColor));

      final semanticsHandle = tester.ensureSemantics();
      final playingSemantics = tester.getSemantics(
        find.bySemanticsLabel(RegExp('${playing.album!}.*${strings.desktopNowPlayingTooltip}')),
      );
      expect(
        playingSemantics.getSemanticsData().flagsCollection.isSelected,
        Tristate.isTrue,
      );
      semanticsHandle.dispose();

      // Keyboard focus shows 2dp foreground ring.
      final firstInkWell = tester.widget<InkWell>(
        find.descendant(
          of: find.byKey(const ValueKey('library_album_focus_Album 000')),
          matching: find.byType(InkWell),
        ),
      );
      firstInkWell.onFocusChange?.call(true);
      await tester.pump();
      final focusedDecor = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('library_album_focus_Album 000')),
      );
      final focusBorder = (focusedDecor.decoration as BoxDecoration).border as Border?;
      expect(focusBorder, isNotNull);
      expect(focusBorder!.top.width, 2.0);
      expect(focusBorder.top.color, tokens.focusOn(tokens.surfaceColor));

      // Tapping opens Album Detail.
      await tester.tap(find.byKey(const ValueKey('library_album_cover_Album 000')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('library_album_detail_view')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('TabBar is scrollable and sort button stays >=48x48 at 320px 2.0x scale', (tester) async {
      final tracks = _albumTracks(10);
      for (final lang in AppLanguage.values) {
        await _pumpLibraryTab(
          tester,
          tracks: tracks,
          size: const Size(320, 720),
          language: lang,
          textScale: 2.0,
        );
        final tabBar = tester.widget<TabBar>(find.byKey(const Key('library_tab_bar')));
        expect(tabBar.isScrollable, isFalse);
        expect(tabBar.indicator, isA<UnderlineTabIndicator>());

        final sortBtn = find.byKey(const Key('library_sort_button'));
        expect(sortBtn.hitTestable(), findsOneWidget);
        final sortSize = tester.getSize(sortBtn);
        expect(sortSize.width, greaterThanOrEqualTo(48.0));
        expect(sortSize.height, greaterThanOrEqualTo(48.0));
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('switching across all 4 tabs preserves each tab scroll offset', (tester) async {
      final tracks = _albumTracks(80);
      await _pumpLibraryTab(
        tester,
        tracks: tracks,
        size: const Size(390, 844),
      );

      final scrollKeys = [
        const Key('library_tracks_listview'),
        const Key('library_albums_grid'),
        const Key('library_artists_list'),
        const Key('library_folders_list'),
      ];
      final savedOffsets = <int, double>{};

      for (var i = 0; i < 4; i++) {
        if (i > 0) await _switchToTab(tester, i);
        final scrollable = find.byKey(scrollKeys[i]);
        expect(scrollable, findsOneWidget);
        final position = tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: scrollable,
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        position.jumpTo(320.0 + i * 40.0);
        await tester.pump();
        savedOffsets[i] = position.pixels;
        expect(savedOffsets[i], greaterThan(200.0));
      }

      for (var i = 0; i < 4; i++) {
        await _switchToTab(tester, i);
        final scrollable = find.byKey(scrollKeys[i]);
        final position = tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: scrollable,
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        expect(position.pixels, closeTo(savedOffsets[i]!, 1.0));
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('500-album grid remains lazily virtualized', (tester) async {
      await _pumpLibraryTab(
        tester,
        tracks: _albumTracks(500),
        size: const Size(390, 844),
      );
      await _switchToTab(tester, 1);

      expect(find.byType(ArtworkThumbnail).evaluate().length, lessThan(30));
      expect(tester.takeException(), isNull);
    });
  });

  group('Phase 6B.1 TR/EN x 100/150/200% scale, landscape & bottom chrome clearance', () {
    final edgeTracks = <rust.Track>[
      _track(
        id: 1,
        title: 'Opening',
        artist: 'A Very Long Artist Name That Should Ellipsize Cleanly',
        album: 'An Extraordinarily Long Album Title Designed To Stress Single Line Truncation Without Overflow',
      ),
      _track(
        id: 2,
        title: 'Night',
        artist: '都市の記憶',
        album: '夜の静けさと遠い街の記憶・完全生産限定盤',
      ),
      for (var i = 3; i <= 16; i++)
        _track(
          id: i,
          title: 'Track $i',
          artist: 'Artist $i',
          album: i == 16 ? 'Final Reachable Album' : 'Album ${i.toString().padLeft(2, '0')}',
        ),
    ];

    for (final lang in AppLanguage.values) {
      for (final scale in const [1.0, 1.5, 2.0]) {
        for (final size in const [Size(390, 844), Size(640, 360)]) {
          for (final miniOn in const [false, true]) {
            testWidgets(
              '${lang.name} scale=$scale size=${size.width.toInt()}x${size.height.toInt()} mini=$miniOn',
              (tester) async {
                await _pumpLibraryTab(
                  tester,
                  tracks: edgeTracks,
                  size: size,
                  language: lang,
                  textScale: scale,
                  padding: const EdgeInsets.only(bottom: 24),
                  currentTrack: miniOn ? edgeTracks.first : null,
                  wrapInShell: true,
                );
                await _switchToTab(tester, 1);

                final grid = find.byKey(const Key('library_albums_grid'));
                final gridView = tester.widget<GridView>(grid);
                final gridPad = gridView.padding as EdgeInsets;
                final expectedClearance = AndroidBottomChromeMetrics.clearanceOf(
                  tester.element(grid),
                );
                expect(gridPad.bottom, closeTo(expectedClearance, 0.5));

                final scrollable = tester.state<ScrollableState>(
                  find
                      .descendant(of: grid, matching: find.byType(Scrollable))
                      .first,
                );
                scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
                await tester.pump();
                await tester.pump(const Duration(milliseconds: 200));

                final lastAlbum = find.byKey(
                  const ValueKey('library_album_focus_夜の静けさと遠い街の記憶・完全生産限定盤'),
                );
                expect(lastAlbum, findsOneWidget);
                final lastRect = tester.getRect(lastAlbum);

                final dock = find.byKey(const Key('floating_nav_dock'));
                final mini = find.byKey(const Key('floating_mini_player_bar'));
                var chromeTop = tester.getTopLeft(dock).dy;
                if (miniOn && mini.evaluate().isNotEmpty) {
                  chromeTop = math.min(chromeTop, tester.getTopLeft(mini).dy);
                }

                expect(lastRect.bottom, lessThanOrEqualTo(chromeTop + 0.5));
                expect(lastAlbum.hitTestable(), findsOneWidget);
                expect(tester.takeException(), isNull);
              },
            );
          }
        }
      }
    }
  });
}
