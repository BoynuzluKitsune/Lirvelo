import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/src/rust/api/lyrics.dart' as rust_lyrics;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/navigation/main_navigation_shell.dart';
import 'package:lirvelo/ui/now_playing/now_playing_screen.dart';
import 'package:lirvelo/ui/now_playing/synced_lyrics_view.dart';
import 'package:lirvelo/ui/settings/now_playing_style_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubLibrary extends LibraryController {
  _StubLibrary(this._tracks);
  final List<rust_lib.Track> _tracks;

  @override
  Future<LibraryState> build() async =>
      LibraryState(permission: 'granted', tracks: _tracks);
}

class _SpyPlayback extends PlaybackController {
  _SpyPlayback(this._initial);
  PlaybackStateData _initial;
  (int, int)? lastReorder;

  @override
  Future<PlaybackStateData> build() async => _initial;

  @override
  Future<void> reorderQueue(int oldIndex, int newIndex) async {
    lastReorder = (oldIndex, newIndex);
    final updated = List<rust_lib.Track>.from(_initial.queue);
    final moved = updated.removeAt(oldIndex);
    updated.insert(newIndex, moved);
    _initial = _initial.copyWith(queue: updated);
    state = AsyncData(_initial);
  }
}

class _StubLyrics extends LyricsController {
  _StubLyrics([this._initial = const LyricsState()]);
  final LyricsState _initial;

  @override
  LyricsState build() => _initial;
}

rust_lib.Track _track(
  int id, {
  String title = 'Midnight Signal',
  String artist = 'Taeko Onuki',
  String album = 'Sunshower',
}) => rust_lib.Track(
  id: id,
  path: '/music/$id.flac',
  title: title,
  artist: artist,
  album: album,
  durationMs: 210000,
  format: 'FLAC',
  fileModified: id * 100,
  addedAt: 1000,
  playCount: 0,
);

void _setPhone(WidgetTester tester, {Size size = const Size(390, 844)}) {
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    debugDefaultTargetPlatformOverride = null;
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<ProviderContainer> _makeContainer(
  WidgetTester tester, {
  required List<rust_lib.Track> queue,
  int currentIndex = 0,
  NowPlayingStyle style = NowPlayingStyle.ambientMesh,
  AppLanguage language = AppLanguage.tr,
  LyricsState lyrics = const LyricsState(),
}) async {
  SharedPreferences.setMockInitialValues({'theme_startup_tab': 0});
  final spy = _SpyPlayback(
    PlaybackStateData(
      currentTrack: queue[currentIndex],
      queue: queue,
      currentIndex: currentIndex,
      isPlaying: false,
      position: const Duration(seconds: 10),
      duration: const Duration(minutes: 3, seconds: 30),
    ),
  );
  final container = ProviderContainer(
    overrides: [
      libraryProvider.overrideWith(() => _StubLibrary(queue)),
      playbackControllerProvider.overrideWith(() => spy),
      lyricsControllerProvider.overrideWith(() => _StubLyrics(lyrics)),
      stringsProvider.overrideWithValue(AppStrings(language)),
    ],
  );
  addTearDown(container.dispose);
  await tester.runAsync(() async {
    await container.read(playbackControllerProvider.future);
    await container.read(appSettingsProvider.notifier).setNowPlayingStyle(style);
  });
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Wave 2 — Board 05: Unified style sheet & frameless track menu', () {
    testWidgets(
      'Top-bar style button and Track menu compact row both open the unified 5-style sheet',
      (tester) async {
        _setPhone(tester);
        final track = _track(1, artist: 'SAME', album: 'same');
        final container = await _makeContainer(
          tester,
          queue: [track],
          style: NowPlayingStyle.ambientMesh,
          language: AppLanguage.tr,
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: const NowPlayingScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open unified sheet from top bar
        await tester.tap(find.byKey(const Key('mobile_np_style_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('now_playing_style_sheet')), findsOneWidget);
        expect(find.text('Oynatıcı stili'), findsOneWidget);
        expect(find.text('Ambiyans Ağı'), findsOneWidget);
        expect(find.text('Kapaktan gelen renkler'), findsOneWidget);
        expect(
          find.byKey(const Key('now_playing_style_check_ambientMesh')),
          findsOneWidget,
        );

        // Select Klasik Plak
        await tester.tap(
          find.byKey(const Key('now_playing_style_option_classic')),
        );
        await tester.pumpAndSettle();
        expect(
          container.read(appSettingsProvider).nowPlayingStyle,
          NowPlayingStyle.classic,
        );

        // Open frameless Şarkı menüsü
        await tester.tap(find.byIcon(Icons.more_vert_rounded));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('now_playing_more_menu_sheet')),
          findsOneWidget,
        );
        // Deduplicated Artist == Album header
        expect(
          find.descendant(
            of: find.byKey(const Key('now_playing_menu_header')),
            matching: find.text('SAME'),
          ),
          findsOneWidget,
        );
        // Turkish speed badge formatting (1,0×)
        expect(find.text('1,0×'), findsOneWidget);
        // No oversized horizontal style carousel inside track menu
        expect(find.byType(NowPlayingStylePreviewCard), findsNothing);
        // Compact style row opens the same unified sheet
        await tester.ensureVisible(
          find.byKey(const Key('now_playing_menu_style_row')),
        );
        await tester.tap(find.byKey(const Key('now_playing_menu_style_row')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('now_playing_style_sheet')), findsOneWidget);
        expect(
          find.byKey(const Key('now_playing_style_check_classic')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    test('formatPlaybackSpeedBadge formats TR comma+× and EN dot+x', () {
      const tr = AppStrings(AppLanguage.tr);
      const en = AppStrings(AppLanguage.en);
      expect(tr.formatPlaybackSpeedBadge(1.0), '1,0×');
      expect(tr.formatPlaybackSpeedBadge(1.25), '1,25×');
      expect(en.formatPlaybackSpeedBadge(1.0), '1.0x');
      expect(en.formatPlaybackSpeedBadge(1.5), '1.5x');
    });
  });

  group('Wave 2 — Board 05-2: SyncedLyricsView without dark fade bands', () {
    for (final style in const [
      NowPlayingStyle.ambientMesh,
      NowPlayingStyle.fullBleed,
    ]) {
      testWidgets(
        '${style.name} renders lyrics with zero edge-fade dark boxes and zero ShaderMask',
        (tester) async {
          _setPhone(tester);
          final track = _track(1);
          final lyrics = LyricsState(
            trackId: 1,
            lyrics: rust_lyrics.LyricsResult(
              trackId: 1,
              isSynced: true,
              isInstrumental: false,
              source: 'lrclib',
              lines: const [
                rust_lyrics.LyricLine(timeMs: 1000, text: 'First lyric line'),
                rust_lyrics.LyricLine(timeMs: 5000, text: 'Second lyric line'),
                rust_lyrics.LyricLine(timeMs: 9000, text: 'Third lyric line'),
              ],
            ),
          );
          final container = await _makeContainer(
            tester,
            queue: [track],
            style: style,
            lyrics: lyrics,
          );
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: LirveloThemePalette.wada255.dark.toThemeData(),
                home: const NowPlayingScreen(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.text('Sözler'));
          await tester.pumpAndSettle();

          expect(find.byType(SyncedLyricsView), findsOneWidget);
          expect(find.byKey(const Key('lyrics_edge_fade_top')), findsNothing);
          expect(find.byKey(const Key('lyrics_edge_fade_bottom')), findsNothing);
          final maskFinder = find.byKey(const Key('lyrics_edge_fade_mask'));
          expect(maskFinder, findsOneWidget);
          expect(
            tester.widget<ShaderMask>(maskFinder).blendMode,
            BlendMode.dstIn,
          );
          expect(tester.hasRunningAnimations, isFalse);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });

  group('Wave 2 — Board 06 & 07: Minimal Focus, Lyrics-First & Sıradaki queue', () {
    testWidgets(
      'Minimal Focus hides ⋮ clutter, centers Heart below title, and opens Track menu on cover long-press',
      (tester) async {
        _setPhone(tester);
        final track = _track(1);
        final container = await _makeContainer(
          tester,
          queue: [track],
          style: NowPlayingStyle.minimalFocus,
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: const NowPlayingScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.more_vert_rounded), findsNothing);
        expect(
          find.byKey(const Key('minimal_focus_favorite_btn')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('now_playing_tab_pill')), findsOneWidget);
        expect(
          find.byKey(const Key('now_playing_swipe_up_hint')),
          findsOneWidget,
        );

        await tester.longPress(
          find.byKey(const Key('now_playing_cover_swipe_area')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('now_playing_more_menu_sheet')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Lyrics-First shows left-aligned Sözler/Kapak tabs switching between lyrics and cover',
      (tester) async {
        _setPhone(tester);
        final track = _track(1);
        final lyrics = LyricsState(
          trackId: 1,
          lyrics: const rust_lyrics.LyricsResult(
            trackId: 1,
            isSynced: true,
            isInstrumental: false,
            source: 'lrclib',
            lines: [
              rust_lyrics.LyricLine(timeMs: 1000, text: 'Opening verse'),
            ],
          ),
        );
        final container = await _makeContainer(
          tester,
          queue: [track],
          style: NowPlayingStyle.lyricsFirst,
          lyrics: lyrics,
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: const NowPlayingScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('lyrics_first_tab_bar')), findsOneWidget);
        expect(find.byType(SyncedLyricsView), findsOneWidget);

        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('lyrics_first_tab_bar')),
            matching: find.text('Kapak'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SyncedLyricsView), findsNothing);
        expect(
          find.byKey(const Key('now_playing_cover_swipe_area')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Sıradaki queue pins active non-draggable track and reorders upcoming tracks',
      (tester) async {
        _setPhone(tester);
        final queue = [
          _track(1, title: 'Active Song'),
          _track(2, title: 'Next One'),
          _track(3, title: 'Next Two'),
        ];
        final container = await _makeContainer(
          tester,
          queue: queue,
          currentIndex: 0,
          style: NowPlayingStyle.ambientMesh,
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: const NowPlayingScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('now_playing_swipe_up_hint')));
        await tester.pumpAndSettle();

        final pinned = find.byKey(const Key('queue_pinned_active_track'));
        expect(pinned, findsOneWidget);
        expect(
          find.descendant(of: pinned, matching: find.text('Active Song')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: pinned,
            matching: find.byKey(const Key('queue_active_eq_indicator')),
          ),
          findsOneWidget,
        );
        // Active pinned row has NO drag handle
        expect(
          find.descendant(
            of: pinned,
            matching: find.byIcon(Icons.drag_handle_rounded),
          ),
          findsNothing,
        );
        // Upcoming tracks DO have drag handles
        expect(find.byKey(const ValueKey('queue_drag_handle_1')), findsOneWidget);
        expect(find.byKey(const ValueKey('queue_drag_handle_2')), findsOneWidget);
        // Persistent bottom transport zone present
        expect(find.byKey(const Key('queue_bottom_transport')), findsOneWidget);

        // Reorder upcoming index 0 -> 1 (absolute 1 -> 2)
        final list = tester.widget<ReorderableListView>(
          find.byKey(const Key('queue_upcoming_list')),
        );
        list.onReorderItem?.call(0, 1);
        await tester.pumpAndSettle();
        final spy =
            container.read(playbackControllerProvider.notifier) as _SpyPlayback;
        expect(spy.lastReorder, (1, 2));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Wave 2 — Swipe-to-dismiss diagonal & cancel fix', () {
    testWidgets(
      'Vertical drag cancel, below-threshold release, and horizontal diagonal swipe all snap back to 0.0 offset',
      (tester) async {
        _setPhone(tester);
        final track = _track(1);
        final container = await _makeContainer(
          tester,
          queue: [track],
          style: NowPlayingStyle.classic,
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.byKey(const Key('floating_mini_player_bar')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));

        final surface = find.byKey(const Key('player_host_surface'));
        final handle = find.byKey(const Key('now_playing_dismiss_handle'));
        final fullRect = const Offset(0, 0) & const Size(390, 844);

        // 1. Vertical drag + cancel snaps cleanly back to full (0.0 top offset, zero bottom gap)
        final cancelGesture = await tester.startGesture(tester.getCenter(handle));
        await cancelGesture.moveBy(const Offset(0, 60));
        await tester.pump();
        await cancelGesture.cancel();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.getRect(surface), fullRect);

        // 2. Small below-threshold vertical drag + release snaps cleanly back to 0.0 offset
        await tester.drag(handle, const Offset(0, 32));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.getRect(surface), fullRect);

        // 3. Horizontal-dominant diagonal swipe does NOT shift or dismiss the sheet
        final diagGesture = await tester.startGesture(tester.getCenter(handle));
        await diagGesture.moveBy(const Offset(40, 14));
        await tester.pump();
        expect(tester.getRect(surface), fullRect);
        await diagGesture.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.getRect(surface), fullRect);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
