import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/waveform_seekbar.dart';
import 'package:lirvelo/ui/library/library_tab.dart';
import 'package:lirvelo/ui/navigation/main_navigation_shell.dart';
import 'package:lirvelo/ui/now_playing/now_playing_screen.dart';
import 'package:lirvelo/ui/settings/library_health_screen.dart';
import 'package:lirvelo/ui/settings/library_settings_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Library extends LibraryController {
  final queries = <String>[];

  @override
  Future<void> search(String query, {bool force = false}) async {
    queries.add(query);
    state = AsyncData(
      LibraryState(
        permission: 'granted',
        tracks: query.isEmpty ? [_track] : [],
        query: query,
      ),
    );
  }

  @override
  Future<LibraryState> build() async =>
      LibraryState(permission: 'granted', tracks: [_track]);
}

class _Playback extends PlaybackController {
  @override
  Future<PlaybackStateData> build() async => PlaybackStateData(
    currentTrack: _track,
    queue: [_track],
    currentIndex: 0,
    duration: const Duration(minutes: 3),
    position: const Duration(seconds: 30),
  );
}

class _Lyrics extends LyricsController {
  @override
  LyricsState build() => const LyricsState();
}

const _title = 'Evening Walk Through the City';
const _strings = AppStrings(AppLanguage.en);
final _track = rust.Track(
  id: 1,
  path: '/music/evening-walk.flac',
  title: _title,
  artist: 'Ensemble',
  album: 'City Notes',
  durationMs: 180000,
  format: 'FLAC',
  fileModified: 0,
  addedAt: 0,
  playCount: 0,
);

void _fits(WidgetTester tester, Finder finder) {
  expect(finder, findsOneWidget);
  final rect = tester.getRect(finder);
  expect(rect.width, greaterThan(0));
  expect(rect.height, greaterThan(0));
  expect(rect.left, greaterThanOrEqualTo(0));
  expect(rect.top, greaterThanOrEqualTo(0));
  expect(rect.right, lessThanOrEqualTo(360));
  expect(rect.bottom, lessThanOrEqualTo(780));
}

Future<void> _openPhone(
  WidgetTester tester,
  Size size,
  Widget screen, {
  double scale = 1,
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
  addTearDown(tester.view.resetPadding);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        libraryProvider.overrideWith(_Library.new),
        playbackControllerProvider.overrideWith(_Playback.new),
        lyricsControllerProvider.overrideWith(_Lyrics.new),
        stringsProvider.overrideWithValue(_strings),
      ],
      child: MaterialApp(
        theme: LirveloThemePalette.wada255.dark.toThemeData(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: screen,
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  for (final size in [
    const Size(320, 480),
    const Size(568, 320),
    const Size(640, 360),
  ]) {
    testWidgets('player controls remain reachable at $size', (tester) async {
      await _openPhone(tester, size, const NowPlayingScreen(), scale: 1.6);
      expect(tester.takeException(), isNull);
      final play = find.byTooltip(_strings.tooltipPlay);
      await tester.ensureVisible(play);
      await tester.pump();
      expect(play.hitTestable(), findsOneWidget);
      expect(
        tester
            .getSize(find.byKey(const Key('now_playing_cover_swipe_area')))
            .height,
        greaterThanOrEqualTo(96),
      );
    });
  }

  testWidgets('library viewport clears playback controls and the keyboard', (
    tester,
  ) async {
    await _openPhone(tester, const Size(360, 740), const MainNavigationShell());
    await tester.tap(find.byKey(const Key('nav_tab_0')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final list = find.byKey(const Key('library_tracks_listview'));
    final mini = find.byKey(const Key('floating_mini_player_bar'));
    expect(
      AndroidBottomChromeMetrics.clearanceOf(tester.element(list)),
      greaterThanOrEqualTo(
        tester.getBottomLeft(list).dy - tester.getTopLeft(mini).dy + 12,
      ),
    );
    expect(
      tester
          .getBottomLeft(find.descendant(of: list, matching: find.text(_title)))
          .dy,
      lessThanOrEqualTo(tester.getTopLeft(mini).dy),
    );
    await tester.tap(find.byTooltip(_strings.searchPlaceholder));
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getBottomLeft(list).dy, lessThanOrEqualTo(420));
    expect(tester.getSize(list).height, greaterThan(140));
    expect(mini.hitTestable(), findsNothing);
    expect(
      find.byKey(const Key('floating_nav_dock')).hitTestable(),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('closing library search cancels the pending query', (
    tester,
  ) async {
    await _openPhone(
      tester,
      const Size(568, 320),
      const Scaffold(body: LibraryTab()),
    );
    await tester.tap(find.byTooltip(_strings.searchPlaceholder));
    await tester.pump();
    final field = find.byType(TextField);
    final container = ProviderScope.containerOf(tester.element(field));
    final library = container.read(libraryProvider.notifier) as _Library;
    await tester.enterText(field, 'absent');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.text(_strings.desktopEmptySearch), findsOneWidget);
    expect(find.text(_strings.scanMusicAction), findsNothing);
    await tester.enterText(field, 'stale');
    await tester.tap(find.byTooltip(_strings.close));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(library.queries, ['absent', '']);
    expect(find.text(_title), findsOneWidget);
  });

  testWidgets('rotating the open player preserves the library and dock', (
    tester,
  ) async {
    await _openPhone(tester, const Size(360, 800), const MainNavigationShell());
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 650));
      await tester.pump();
      expect(tester.takeException(), isNull);
    }

    await tester.tap(find.byKey(const Key('nav_tab_0')));
    await settle();
    final mini = find.byKey(const Key('floating_mini_player_bar'));
    await tester.tap(mini);
    await settle();
    tester.view.physicalSize = const Size(568, 320);
    await settle();
    await tester.binding.handlePopRoute();
    await settle();
    expect(find.text(_title).hitTestable(), findsWidgets);
    final list = find.byKey(const Key('library_tracks_listview'));
    expect(tester.getSize(list).height, greaterThan(60));
    expect(
      AndroidBottomChromeMetrics.clearanceOf(tester.element(list)),
      greaterThanOrEqualTo(
        tester.getBottomLeft(list).dy - tester.getTopLeft(mini).dy,
      ),
    );
    expect(
      tester
          .getBottomLeft(find.descendant(of: list, matching: find.text(_title)))
          .dy,
      lessThanOrEqualTo(tester.getTopLeft(mini).dy),
    );
    expect(find.byKey(const Key('nav_tab_2')).hitTestable(), findsOneWidget);
    tester.view.physicalSize = const Size(360, 800);
    await settle();
    expect(tester.getSize(list).height, greaterThan(360));
  });

  for (final language in AppLanguage.values) {
    testWidgets('waveform exposes bounded slider actions in ${language.name}', (
      tester,
    ) async {
      final strings = AppStrings(language);
      final seeks = <double>[];
      var progress = .25;
      const duration = Duration(minutes: 2);
      final tokens = LirveloThemePalette.wada255.dark;
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: StatefulBuilder(
              builder: (_, setState) => SizedBox(
                width: 320,
                child: WaveformSeekbar(
                  progress: progress,
                  duration: duration,
                  seekStep: const Duration(seconds: 15),
                  strings: strings,
                  style: ProgressBarStyle.waveform,
                  isPlaying: false,
                  tokens: tokens,
                  onSeek: (value) {
                    seeks.add(value);
                    setState(() => progress = value);
                  },
                ),
              ),
            ),
          ),
        ),
      );
      final slider = find.bySemanticsLabel(strings.seekbarLabel);
      SemanticsData data() => tester.getSemantics(slider).getSemanticsData();
      void act(SemanticsAction action) {
        final node = tester.getSemantics(slider);
        node.owner!.performAction(node.id, action);
      }

      expect(data().flagsCollection.isSlider, isTrue);
      expect(tester.getSemantics(slider).rect.height, greaterThanOrEqualTo(48));
      expect(
        data().value,
        strings.seekbarPosition(const Duration(seconds: 30), duration),
      );
      expect(
        data().increasedValue,
        strings.seekbarPosition(const Duration(seconds: 45), duration),
      );
      expect(
        data().decreasedValue,
        strings.seekbarPosition(const Duration(seconds: 15), duration),
      );
      act(SemanticsAction.increase);
      await tester.pump();
      act(SemanticsAction.decrease);
      await tester.pump();
      act(SemanticsAction.decrease);
      await tester.pump();
      act(SemanticsAction.decrease);
      await tester.pump();
      expect(seeks, [.375, .25, .125, 0]);
      expect(data().hasAction(SemanticsAction.decrease), isFalse);
      for (var i = 0; i < 8; i++) {
        act(SemanticsAction.increase);
        await tester.pump();
      }
      expect(seeks.last, 1);
      expect(data().hasAction(SemanticsAction.increase), isFalse);
      expect(
        tester.getSize(find.byKey(const Key('seekbar_waveform_paint'))).height,
        36,
      );
    });
  }

  for (final scale in [1.0, 1.35, 2.0]) {
    for (final corner in [
      LirveloCornerStyle.sharp,
      LirveloCornerStyle.rounded,
    ]) {
      testWidgets(
        'release screen layout at ${scale}x with ${corner.name} corners',
        (tester) async {
          SharedPreferences.setMockInitialValues({});
          tester.view.physicalSize = const Size(360, 780);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final tokens = LirveloThemePalette.wada255.dark.copyWith(
            reduceMotion: true,
            progressBarStyle: ProgressBarStyle.waveform,
            cornerRadius: corner == LirveloCornerStyle.sharp ? 4 : 24,
          );

          Future<void> open(Widget page) async {
            await tester.pumpWidget(
              ProviderScope(
                key: ValueKey(page.runtimeType),
                overrides: [
                  libraryProvider.overrideWith(_Library.new),
                  playbackControllerProvider.overrideWith(_Playback.new),
                  lyricsControllerProvider.overrideWith(_Lyrics.new),
                  stringsProvider.overrideWithValue(_strings),
                ],
                child: MaterialApp(
                  theme: tokens.toThemeData(),
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      textScaler: TextScaler.linear(scale),
                      disableAnimations: true,
                    ),
                    child: child!,
                  ),
                  home: page,
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          }

          await open(const Scaffold(body: LibraryTab()));
          _fits(tester, find.byKey(const Key('library_tracks_listview')));
          _fits(tester, find.text(_title));
          expect(find.bySemanticsLabel(RegExp(_title)), findsWidgets);

          await open(const NowPlayingScreen());
          expect(
            LirveloThemeTokens.of(tester.element(find.byType(WaveformSeekbar)))
                .cornerStyle,
            corner,
          );
          final slider = find.bySemanticsLabel(_strings.seekbarLabel);
          _fits(tester, find.byType(WaveformSeekbar));
          expect(
            tester
                .getSemantics(slider)
                .getSemanticsData()
                .flagsCollection
                .isSlider,
            isTrue,
          );
          final target = tester.getRect(find.byType(WaveformSeekbar));
          final paint = tester.getRect(
            find.byKey(const Key('seekbar_waveform_paint')),
          );
          expect(target.height, greaterThanOrEqualTo(48));
          expect(paint.height, 36);
          expect(paint.center, target.center);

          await open(const LibrarySettingsScreen());
          final healthEntry = find.text(_strings.libraryHealthTitle);
          await tester.ensureVisible(healthEntry);
          await tester.pumpAndSettle();
          _fits(tester, healthEntry);
          expect(
            find.bySemanticsLabel(_strings.libraryHealthTitle),
            findsOneWidget,
          );
          await tester.tap(healthEntry);
          await tester.pumpAndSettle();
          expect(find.byType(LibraryHealthScreen), findsOneWidget);
          final start = find.widgetWithText(FilledButton, _strings.healthStart);
          _fits(tester, start);
          expect(
            tester
                .getSemantics(start)
                .getSemanticsData()
                .hasAction(SemanticsAction.tap),
            isTrue,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
