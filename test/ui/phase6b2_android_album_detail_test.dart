import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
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

class _SpyPlaybackController extends PlaybackController {
  _SpyPlaybackController(this._initial);
  final PlaybackStateData _initial;

  List<rust.Track>? lastPlayedList;
  int? lastPlayedIndex;
  List<rust.Track>? lastShuffledList;

  @override
  Future<PlaybackStateData> build() async => _initial;

  @override
  Future<void> playTrackList(List<rust.Track> tracks, int startIndex) async {
    lastPlayedList = tracks;
    lastPlayedIndex = startIndex;
  }

  @override
  Future<void> playShuffled(List<rust.Track> tracks) async {
    lastShuffledList = tracks;
  }
}

class _StubLyricsController extends LyricsController {
  @override
  LyricsState build() => const LyricsState();
}

rust.Track _track({
  required int id,
  required String title,
  String artist = 'Radiohead',
  String album = 'OK Computer',
  int? year = 1997,
  int durationMs = 240000,
  String? coverPath,
}) => rust.Track(
  id: id,
  path: '/music/$album/$id-$title.flac',
  title: title,
  artist: artist,
  album: album,
  year: year,
  durationMs: durationMs,
  coverPath: coverPath,
  format: 'FLAC',
  fileModified: 1000,
  addedAt: 1000,
  playCount: 0,
);

List<rust.Track> _albumTracks({
  int count = 18,
  String album = 'OK Computer',
  String artist = 'Radiohead',
  int? year = 1997,
  String? coverPath,
}) => [
  for (var i = 1; i <= count; i++)
    _track(
      id: i,
      title: i == count ? 'Final Track $i' : 'Track ${i.toString().padLeft(2, '0')}',
      artist: artist,
      album: album,
      year: year,
      coverPath: coverPath,
    ),
];

Future<_SpyPlaybackController> _openAlbumDetail(
  WidgetTester tester, {
  required List<rust.Track> tracks,
  String albumName = 'OK Computer',
  Size size = const Size(390, 844),
  EdgeInsets padding = const EdgeInsets.only(top: 24, bottom: 24),
  AppLanguage language = AppLanguage.en,
  double textScale = 1.0,
  bool reduceMotion = false,
  bool wrapInShell = false,
  rust.Track? currentTrack,
  bool isPlaying = false,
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

  final spy = _SpyPlaybackController(
    currentTrack == null
        ? const PlaybackStateData()
        : PlaybackStateData(
            currentTrack: currentTrack,
            queue: tracks,
            currentIndex: tracks.indexWhere((t) => t.id == currentTrack.id),
            isPlaying: isPlaying,
            position: const Duration(seconds: 40),
            duration: const Duration(seconds: 240),
          ),
  );
  final tokens = LirveloThemePalette.wada255.dark.copyWith(
    reduceMotion: reduceMotion,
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
        playbackControllerProvider.overrideWith(() => spy),
        lyricsControllerProvider.overrideWith(_StubLyricsController.new),
        stringsProvider.overrideWithValue(AppStrings(language)),
      ],
      child: MaterialApp(
        themeAnimationDuration: Duration.zero,
        theme: tokens.toThemeData(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: reduceMotion,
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
  final albumsTab = find.byType(Tab).at(1);
  await tester.ensureVisible(albumsTab);
  await tester.tap(albumsTab);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.tap(find.byKey(ValueKey('library_album_cover_$albumName')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  expect(find.byKey(const Key('library_album_detail_view')), findsOneWidget);
  return spy;
}

ScrollPosition _detailScrollPosition(WidgetTester tester) {
  final scrollView = find.byKey(const Key('album_detail_scroll_view'));
  return tester
      .state<ScrollableState>(
        find
            .descendant(of: scrollView, matching: find.byType(Scrollable))
            .first,
      )
      .position;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 6B.2 compact 1.6.1 album detail header & accessibility', () {
    testWidgets('compact card header exposes single back/menu/play/shuffle with >=48x48 targets', (tester) async {
      final tracks = _albumTracks(count: 20);
      await _openAlbumDetail(tester, tracks: tracks);

      for (final btnKey in const [
        Key('album_detail_back_button'),
        Key('album_detail_play_button'),
        Key('album_detail_shuffle_button'),
        Key('album_detail_menu_button'),
      ]) {
        final sz = tester.getSize(find.byKey(btnKey));
        expect(sz.width, greaterThanOrEqualTo(48.0));
        expect(sz.height, greaterThanOrEqualTo(48.0));
      }

      // Single back button tooltip exposed to screen readers.
      final semanticsHandle = tester.ensureSemantics();
      await tester.pump();
      expect(find.byTooltip('Back to Albums'), findsOneWidget);
      semanticsHandle.dispose();

      // Edge-to-edge hero cover bleeds to top=0 with overlaid back/menu.
      final hero = find.byKey(const Key('album_detail_hero_cover'));
      expect(hero, findsOneWidget);
      expect(tester.getTopLeft(hero).dy, closeTo(0.0, 0.5));

      // First track row sits cleanly below the hero header action pills.
      final firstTrack = tester.getRect(find.byKey(const ValueKey('album_detail_track_row_0')));
      final playBtn = tester.getRect(find.byKey(const Key('album_detail_play_button')));
      expect(firstTrack.top, greaterThan(playBtn.bottom));
      expect(tester.takeException(), isNull);
    });
  });

  group('Phase 6B.2 liner-notes metadata, numbered tracks & queue context', () {
    testWidgets('liner-notes omits year cleanly when missing and includes it when present', (tester) async {
      await _openAlbumDetail(tester, tracks: _albumTracks(count: 3, year: 1997));
      final withYear = tester.widget<Text>(find.byKey(const Key('album_detail_metadata'))).data!;
      expect(withYear, contains('1997'));
      expect(withYear, contains('3 tracks'));

      await _openAlbumDetail(tester, tracks: _albumTracks(count: 3, year: null));
      final withoutYear = tester.widget<Text>(find.byKey(const Key('album_detail_metadata'))).data!;
      expect(withoutYear, isNot(startsWith('·')));
      expect(withoutYear, isNot(contains('1997')));
      expect(withoutYear, contains('3 tracks'));
    });

    testWidgets('numbered track list, active indicator (0 idle ticker when paused), and play/shuffle context', (tester) async {
      final tracks = _albumTracks(count: 5);
      final spy = await _openAlbumDetail(
        tester,
        tracks: tracks,
        currentTrack: tracks[1],
        isPlaying: false,
      );

      expect(find.byKey(const ValueKey('album_track_number_1')), findsOneWidget);
      expect(find.byKey(const ValueKey('album_track_number_2')), findsNothing);
      expect(find.byKey(const ValueKey('album_track_playing_indicator_2')), findsOneWidget);
      expect(find.byKey(const ValueKey('album_track_number_3')), findsOneWidget);
      expect(tester.binding.transientCallbackCount, 0);

      final menuSize = tester.getSize(find.byKey(const ValueKey('album_track_menu_1')));
      expect(menuSize.width, greaterThanOrEqualTo(48.0));
      expect(menuSize.height, greaterThanOrEqualTo(48.0));

      // Tap track 3 (index 2) -> exact album queue + index 2.
      await tester.tap(find.byKey(const ValueKey('album_detail_track_row_2')));
      await tester.pump();
      expect(spy.lastPlayedList, tracks);
      expect(spy.lastPlayedIndex, 2);

      // Expanded Play & Shuffle.
      await tester.tap(find.byKey(const Key('album_detail_play_button')));
      await tester.pump();
      expect(spy.lastPlayedList, tracks);
      expect(spy.lastPlayedIndex, 0);

      await tester.tap(find.byKey(const Key('album_detail_shuffle_button')));
      await tester.pump();
      expect(spy.lastShuffledList, tracks);
      expect(tester.takeException(), isNull);
    });
  });

  group('Phase 6B.2 TR/EN x 100/150/200% x missing cover x long/CJK title x chrome clearance', () {
    const longCjkAlbum =
        '夜の静けさと遠い街の記憶・Very Long Album Title Edition For Wrapping Stress Test';
    final matrixTracks = _albumTracks(
      count: 14,
      album: longCjkAlbum,
      artist: '都市の記憶 & Ensemble',
      coverPath: null,
    );

    for (final lang in AppLanguage.values) {
      for (final scale in const [1.0, 1.5, 2.0]) {
        for (final miniOn in const [false, true]) {
          testWidgets(
            '${lang.name} scale=$scale mini=$miniOn',
            (tester) async {
              await _openAlbumDetail(
                tester,
                tracks: matrixTracks,
                albumName: longCjkAlbum,
                language: lang,
                textScale: scale,
                wrapInShell: true,
                currentTrack: miniOn ? matrixTracks.first : null,
              );

              final pos = _detailScrollPosition(tester);
              pos.jumpTo(pos.maxScrollExtent);
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 200));

              final lastTrack = find.byKey(
                ValueKey('album_detail_track_row_${matrixTracks.length - 1}'),
              );
              expect(lastTrack, findsOneWidget);
              final lastRect = tester.getRect(lastTrack);
              final dock = find.byKey(const Key('floating_nav_dock'));
              final mini = find.byKey(const Key('floating_mini_player_bar'));
              var chromeTop = tester.getTopLeft(dock).dy;
              if (miniOn && mini.evaluate().isNotEmpty) {
                chromeTop = math.min(chromeTop, tester.getTopLeft(mini).dy);
              }
              expect(lastRect.bottom, lessThanOrEqualTo(chromeTop + 0.5));
              expect(lastTrack.hitTestable(), findsOneWidget);
              expect(tester.takeException(), isNull);
            },
          );
        }
      }
    }
  });
}
