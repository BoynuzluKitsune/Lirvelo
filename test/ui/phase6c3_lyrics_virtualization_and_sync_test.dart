import 'dart:async';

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
import 'package:lirvelo/ui/now_playing/ambient_mesh_backdrop.dart';
import 'package:lirvelo/ui/now_playing/lyrics_search_sheet.dart';
import 'package:lirvelo/ui/now_playing/now_playing_palette.dart';
import 'package:lirvelo/ui/now_playing/now_playing_screen.dart';
import 'package:lirvelo/ui/now_playing/now_playing_scrim.dart';
import 'package:lirvelo/ui/now_playing/synced_lyrics_view.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubLibrary extends LibraryController {
  _StubLibrary(this._tracks);
  final List<rust_lib.Track> _tracks;

  @override
  Future<LibraryState> build() async =>
      LibraryState(permission: 'granted', tracks: _tracks);
}

class _FakePlayback extends PlaybackController {
  _FakePlayback(this._initial);
  PlaybackStateData _initial;
  final seeks = <Duration>[];

  @override
  Future<PlaybackStateData> build() async => _initial;

  void setTestState(PlaybackStateData next) {
    _initial = next;
    state = AsyncData(next);
  }

  void emitPosition(Duration pos) {
    _initial = _initial.copyWith(position: pos);
    state = AsyncData(_initial);
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    emitPosition(position);
  }
}

class _FakeLyrics extends LyricsController {
  _FakeLyrics([this._initial = const LyricsState()]);
  LyricsState _initial;

  @override
  LyricsState build() => _initial;

  void setTestState(LyricsState next) {
    _initial = next;
    state = next;
  }

  @override
  Future<List<rust_lyrics.LyricsCandidateDto>> searchCandidates({
    required String query,
    String? artist,
    int? durationSecs,
  }) async => const [];
}

rust_lib.Track _track(int id, {String? coverPath}) => rust_lib.Track(
  id: id,
  path: '/music/$id.flac',
  title: 'Track $id',
  artist: 'Artist $id',
  album: 'Album $id',
  coverPath: coverPath,
  durationMs: 240000,
  fileModified: id,
  addedAt: 1,
  playCount: 0,
);

List<rust_lyrics.LyricLine> _syncedLines(int count, {int stepMs = 3000}) =>
    List.generate(
      count,
      (i) => rust_lyrics.LyricLine(
        timeMs: (i + 1) * stepMs,
        text: 'Verse line #$i with realistic lyrical phrasing for wrapping',
      ),
      growable: false,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    NowPlayingPaletteService.resetForTest();
  });

  tearDown(() async {
    NowPlayingPaletteService.resetForTest();
  });

  test('parseEnhancedWordSpans parses real timestamps and returns null for plain LRC', () {
    expect(parseEnhancedWordSpans('No inline timestamps here'), isNull);
    final spans = parseEnhancedWordSpans('<00:01.00>WordA <00:02.50>WordB');
    expect(spans, isNotNull);
    expect(spans!.length, 2);
    expect(spans[0].timeMs, 1000);
    expect(spans[1].timeMs, 2500);
    expect(spans.map((s) => s.text).join(), 'WordA WordB');
  });

  testWidgets(
    'virtualizes 350 lyric lines with no ShaderMask and bounded mounted tiles',
    (tester) async {
      final track = _track(1);
      final playback = _FakePlayback(
        PlaybackStateData(
          currentTrack: track,
          queue: [track],
          isPlaying: false,
          position: const Duration(milliseconds: 3000),
          duration: const Duration(minutes: 18),
        ),
      );
      final lyrics = _FakeLyrics(
        LyricsState(
          trackId: 1,
          lyrics: rust_lyrics.LyricsResult(
            trackId: 1,
            isSynced: true,
            isInstrumental: false,
            lines: _syncedLines(350),
            source: 'cache',
          ),
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            playbackControllerProvider.overrideWith(() => playback),
            lyricsControllerProvider.overrideWith(() => lyrics),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: const Scaffold(
              body: SizedBox(height: 400, width: 360, child: SyncedLyricsView()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('synced_lyrics_list')), findsOneWidget);
      final maskFinder = find.byKey(const Key('lyrics_edge_fade_mask'));
      expect(maskFinder, findsOneWidget);
      expect(tester.widget<ShaderMask>(maskFinder).blendMode, BlendMode.dstIn);
      expect(find.byKey(const Key('lyrics_edge_fade_top')), findsNothing);
      expect(find.byKey(const Key('lyrics_edge_fade_bottom')), findsNothing);

      final mountedTiles = find
          .byWidgetPredicate(
            (w) =>
                w.key is ValueKey<String> &&
                (w.key! as ValueKey<String>).value.startsWith('lyric_line_'),
          )
          .evaluate()
          .length;
      expect(mountedTiles, greaterThan(0));
      expect(mountedTiles, lessThan(30));
      expect(tester.hasRunningAnimations, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'reserves bold 700 height so active-line change causes 0.0px neighbor jump',
    (tester) async {
      final track = _track(2);
      final lines = List.generate(
        12,
        (i) => rust_lyrics.LyricLine(
          timeMs: (i + 1) * 4000,
          text: 'A long wrapped line number $i that wraps cleanly across lines',
        ),
      );
      final playback = _FakePlayback(
        PlaybackStateData(
          currentTrack: track,
          queue: [track],
          isPlaying: false,
          position: const Duration(milliseconds: 4000), // line 0 active
          duration: const Duration(minutes: 2),
        ),
      );
      final lyrics = _FakeLyrics(
        LyricsState(
          trackId: 2,
          lyrics: rust_lyrics.LyricsResult(
            trackId: 2,
            isSynced: true,
            isInstrumental: false,
            lines: lines,
            source: 'cache',
          ),
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            playbackControllerProvider.overrideWith(() => playback),
            lyricsControllerProvider.overrideWith(() => lyrics),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark
                .copyWith(reduceMotion: true)
                .toThemeData(),
            home: const Scaffold(
              body: SizedBox(height: 600, width: 320, child: SyncedLyricsView()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final line1Before = tester.getRect(find.byKey(const ValueKey('lyric_line_1')));
      final line2Before = tester.getRect(find.byKey(const ValueKey('lyric_line_2')));

      // Advance to line 1 active (switches line 1 from 400 -> 700).
      playback.emitPosition(const Duration(milliseconds: 8000));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));

      final line1After = tester.getRect(find.byKey(const ValueKey('lyric_line_1')));
      final line2After = tester.getRect(find.byKey(const ValueKey('lyric_line_2')));

      expect(line1After.height, closeTo(line1Before.height, 0.01));
      expect(line2After.height, closeTo(line2Before.height, 0.01));
      // Relative gap between line 1 and line 2 stays identical (0.0px jump).
      expect(
        line2After.top - line1After.bottom,
        closeTo(line2Before.top - line1Before.bottom, 0.01),
      );
      expect(tester.hasRunningAnimations, isFalse);
    },
  );

  testWidgets(
    'manual scroll pauses auto-follow, Return button resumes, and tap seeks to timestamp',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final track = _track(3);
      final lines = _syncedLines(60, stepMs: 2000);
      final playback = _FakePlayback(
        PlaybackStateData(
          currentTrack: track,
          queue: [track],
          isPlaying: true,
          position: const Duration(milliseconds: 4000), // line 1
          duration: const Duration(minutes: 3),
        ),
      );
      final lyrics = _FakeLyrics(
        LyricsState(
          trackId: 3,
          lyrics: rust_lyrics.LyricsResult(
            trackId: 3,
            isSynced: true,
            isInstrumental: false,
            lines: lines,
            source: 'cache',
          ),
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            playbackControllerProvider.overrideWith(() => playback),
            lyricsControllerProvider.overrideWith(() => lyrics),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark
                .copyWith(reduceMotion: true)
                .toThemeData(),
            home: const Scaffold(
              body: SizedBox(height: 360, width: 360, child: SyncedLyricsView()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final list = find.byKey(const Key('synced_lyrics_list'));
      await tester.drag(list, const Offset(0, -320));
      await tester.pumpAndSettle();

      final returnBtn = find.byKey(const Key('lyrics_return_to_active_btn'));
      expect(returnBtn, findsOneWidget);
      expect(tester.getSize(returnBtn).height, greaterThanOrEqualTo(48.0));

      final offsetAfterManualScroll = tester.widget<ListView>(list).controller!.offset;
      // Advancing playback must NOT yank scroll back while user is scrolling.
      playback.emitPosition(const Duration(milliseconds: 24000));
      await tester.pumpAndSettle();
      expect(
        tester.widget<ListView>(list).controller!.offset,
        closeTo(offsetAfterManualScroll, 0.5),
      );
      expect(returnBtn, findsOneWidget);

      // Tapping return resumes auto-follow and hides the pill.
      await tester.tap(returnBtn);
      await tester.pumpAndSettle();
      expect(returnBtn, findsNothing);

      // Tapping a mounted line seeks to its exact timestamp.
      final targetLine = find.byKey(const ValueKey('lyric_line_12'));
      await tester.ensureVisible(targetLine);
      await tester.pump();
      await tester.tap(targetLine);
      await tester.pump();
      expect(playback.seeks.last, Duration(milliseconds: lines[12].timeMs.toInt()));
    },
  );

  testWidgets(
    'handles plain text, word-timed LRC, instrumental, loading, not-found, error, and <=36em desktop measure',
    (tester) async {
      final track = _track(4);
      final playback = _FakePlayback(
        PlaybackStateData(
          currentTrack: track,
          queue: [track],
          position: const Duration(milliseconds: 1200),
          duration: const Duration(minutes: 3),
        ),
      );
      final lyrics = _FakeLyrics(
        const LyricsState(
          trackId: 4,
          lyrics: rust_lyrics.LyricsResult(
            trackId: 4,
            isSynced: false,
            isInstrumental: false,
            lines: [],
            plainText: 'Plain first line\nPlain second line\nPlain third line',
            source: 'manual',
          ),
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            playbackControllerProvider.overrideWith(() => playback),
            lyricsControllerProvider.overrideWith(() => lyrics),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark
                .copyWith(reduceMotion: true)
                .toThemeData(),
            home: const Scaffold(
              body: SizedBox(
                height: 460,
                width: 900,
                child: SyncedLyricsView(
                  desktopExpanded: true,
                  forceLeftAlign: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Plain text: free scroll, no auto-follow pill.
      expect(find.textContaining('Plain first line'), findsOneWidget);
      expect(find.byKey(const Key('lyrics_return_to_active_btn')), findsNothing);

      // Loading state.
      lyrics.setTestState(const LyricsState(trackId: 4, isLoading: true));
      await tester.pump();
      expect(find.byKey(const Key('lyrics_loading_view')), findsOneWidget);

      // Error state.
      lyrics.setTestState(
        const LyricsState(trackId: 4, error: 'network_failure'),
      );
      await tester.pump();
      expect(find.byKey(const Key('lyrics_error_view')), findsOneWidget);

      // Not-found / consent-required state with LyricsSearchSheet menu accessible.
      lyrics.setTestState(const LyricsState(trackId: 4));
      await tester.pump();
      expect(
        find.byKey(const Key('lyrics_consent_required_view')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('lyrics_desktop_actions_menu')), findsOneWidget);

      // Instrumental state.
      lyrics.setTestState(
        const LyricsState(
          trackId: 4,
          lyrics: rust_lyrics.LyricsResult(
            trackId: 4,
            isSynced: false,
            isInstrumental: true,
            lines: [],
            source: 'heuristic',
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('lyrics_instrumental_view')), findsOneWidget);

      // Real word-timed enhanced LRC + <= 36 em desktop measure check.
      lyrics.setTestState(
        const LyricsState(
          trackId: 4,
          lyrics: rust_lyrics.LyricsResult(
            trackId: 4,
            isSynced: true,
            isInstrumental: false,
            source: 'cache',
            lines: [
              rust_lyrics.LyricLine(
                timeMs: 1000,
                text: '<00:01.00>WordA <00:02.00>WordB',
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('WordA WordB'), findsOneWidget);
      final tileWidth = tester
          .getSize(find.byKey(const ValueKey('lyric_line_0')))
          .width;
      expect(tileWidth, greaterThan(0));
      final measureBox = find
          .descendant(
            of: find.byKey(const ValueKey('lyric_line_0')),
            matching: find.byType(ConstrainedBox),
          )
          .first;
      expect(
        tester.widget<ConstrainedBox>(measureBox).constraints.maxWidth,
        lessThanOrEqualTo(36.0 * 36.0),
      );

      // Search sheet opens from header button.
      await tester.tap(find.byKey(const Key('lyrics_search_header_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(LyricsSearchSheet), findsOneWidget);
    },
  );

  testWidgets(
    '18 rapid skips with out-of-order delayed palette & lyrics converge cleanly on track 18',
    (tester) async {
      final tracks = List.generate(
        18,
        (i) => _track(i + 1, coverPath: '/tmp/rapid_${i + 1}.jpg'),
      );
      final pendingPalettes = <String, Completer<NowPlayingMeshPalette?>>{};
      NowPlayingPaletteService.debugExtractorOverride = (key) {
        return pendingPalettes
            .putIfAbsent(key.$1, Completer<NowPlayingMeshPalette?>.new)
            .future;
      };

      final playback = _FakePlayback(
        PlaybackStateData(
          currentTrack: tracks.first,
          queue: tracks,
          currentIndex: 0,
          position: const Duration(seconds: 2),
          duration: const Duration(minutes: 4),
        ),
      );
      final lyrics = _FakeLyrics(const LyricsState(trackId: 1, isLoading: true));

      final container = ProviderContainer(
        overrides: [
          libraryProvider.overrideWith(() => _StubLibrary(tracks)),
          playbackControllerProvider.overrideWith(() => playback),
          lyricsControllerProvider.overrideWith(() => lyrics),
          stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(() async {
        await container.read(playbackControllerProvider.future);
        await container
            .read(appSettingsProvider.notifier)
            .setNowPlayingStyle(NowPlayingStyle.ambientMesh);
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark
                .copyWith(dynamicCoverTheme: true, reduceMotion: true)
                .toThemeData(),
            home: const NowPlayingScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Lyrics'));
      await tester.pump();

      // Fire 17 rapid skips (track 1 -> track 18).
      for (var i = 1; i < tracks.length; i++) {
        playback.setTestState(
          PlaybackStateData(
            currentTrack: tracks[i],
            queue: tracks,
            currentIndex: i,
            position: Duration(seconds: i),
            duration: const Duration(minutes: 4),
          ),
        );
        await tester.pump();
      }

      // Track 18 lyrics & palette resolve first.
      final finalPalette = NowPlayingPaletteService.fromColor(
        const Color(0xFF00B894),
      );
      final finalSpec = AmbientMeshColorSpec.fromPalette(
        tokens: LirveloThemePalette.wada255.dark,
        palette: finalPalette,
      );
      lyrics.setTestState(
        const LyricsState(
          trackId: 18,
          lyrics: rust_lyrics.LyricsResult(
            trackId: 18,
            isSynced: true,
            isInstrumental: false,
            source: 'cache',
            lines: [
              rust_lyrics.LyricLine(timeMs: 1000, text: 'Final track 18 lyric'),
            ],
          ),
        ),
      );
      pendingPalettes['/tmp/rapid_18.jpg']?.complete(finalPalette);
      await tester.pump();
      await tester.pump();

      // Earlier tracks' palettes resolve LATE & out-of-order.
      for (var i = 1; i <= 17; i++) {
        pendingPalettes['/tmp/rapid_$i.jpg']?.complete(
          NowPlayingPaletteService.fromColor(const Color(0xFFFF0000)),
        );
      }
      await tester.pump();
      await tester.pump();

      // Stale lyrics for track 5 arrive late -> MUST be hidden by track-ID guard!
      lyrics.setTestState(
        const LyricsState(
          trackId: 5,
          lyrics: rust_lyrics.LyricsResult(
            trackId: 5,
            isSynced: true,
            isInstrumental: false,
            source: 'cache',
            lines: [
              rust_lyrics.LyricLine(timeMs: 1000, text: 'STALE track 5 lyric'),
            ],
          ),
        ),
      );
      await tester.pump();

      expect(find.text('STALE track 5 lyric'), findsNothing);
      expect(
        find.byKey(const Key('lyrics_consent_required_view')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<AmbientMeshBackdrop>(find.byType(AmbientMeshBackdrop))
            .spec
            .orbPrimary,
        finalSpec.orbPrimary,
      );
      expect(
        container.read(playbackControllerProvider).value?.currentTrack?.id,
        18,
      );
      expect(
        container.read(playbackControllerProvider).value?.currentIndex,
        17,
      );

      // Re-apply track 18 lyrics -> renders immediately and cleanly.
      lyrics.setTestState(
        const LyricsState(
          trackId: 18,
          lyrics: rust_lyrics.LyricsResult(
            trackId: 18,
            isSynced: true,
            isInstrumental: false,
            source: 'cache',
            lines: [
              rust_lyrics.LyricLine(timeMs: 1000, text: 'Final track 18 lyric'),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Final track 18 lyric'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
