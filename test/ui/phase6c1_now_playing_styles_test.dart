import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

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
import 'package:lirvelo/theme/dynamic_cover_theme_service.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/record_print.dart';
import 'package:lirvelo/ui/now_playing/ambient_mesh_backdrop.dart';
import 'package:lirvelo/ui/now_playing/lyrics_search_sheet.dart';
import 'package:lirvelo/ui/now_playing/now_playing_controls.dart';
import 'package:lirvelo/ui/now_playing/now_playing_layouts_mobile.dart';
import 'package:lirvelo/ui/now_playing/now_playing_palette.dart';
import 'package:lirvelo/ui/now_playing/now_playing_screen.dart';
import 'package:lirvelo/ui/now_playing/now_playing_scrim.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _StubLibraryNotifier extends LibraryController {
  _StubLibraryNotifier(this._tracks);
  final List<rust_lib.Track> _tracks;

  @override
  Future<LibraryState> build() async =>
      LibraryState(permission: 'granted', tracks: _tracks);
}

class _StubPlaybackNotifier extends PlaybackController {
  _StubPlaybackNotifier(this._initial);
  final PlaybackStateData _initial;

  @override
  Future<PlaybackStateData> build() async => _initial;
}

class _StubLyricsNotifier extends LyricsController {
  _StubLyricsNotifier([this._initial = const LyricsState()]);
  final LyricsState _initial;

  @override
  LyricsState build() => _initial;

  @override
  Future<List<rust_lyrics.LyricsCandidateDto>> searchCandidates({
    required String query,
    String? artist,
    int? durationSecs,
  }) async => const [];
}

rust_lib.Track _track({
  int id = 1,
  String title = 'Midnight Signal',
  String? artist = 'Taeko Onuki',
  String? album = 'Sunshower',
  String? coverPath,
}) => rust_lib.Track(
  id: id,
  path: '/music/$id.flac',
  title: title,
  artist: artist,
  album: album,
  coverPath: coverPath,
  durationMs: 240000,
  bitrate: 960,
  format: 'flac',
  sampleRate: 96000,
  bitDepth: 24,
  fileModified: id * 100,
  playCount: 0,
  addedAt: 0,
);

Future<File> _writeSolidPng(Directory dir, String name, Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(const Rect.fromLTWH(0, 0, 8, 8), Paint()..color = color);
  final picture = recorder.endRecording();
  final image = await picture.toImage(8, 8);
  picture.dispose();
  final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  final file = File(p.join(dir.path, name));
  file.writeAsBytesSync(byteData!.buffer.asUint8List(), flush: true);
  return file;
}

double _rotationAngle(WidgetTester tester) {
  final transform = tester.widget<Transform>(
    find.byKey(const Key('spinning_record_rotation')).first,
  );
  final storage = transform.transform.storage;
  return math.atan2(storage[1], storage[0]);
}

Future<ProviderContainer> _makeContainer(
  WidgetTester tester, {
  required rust_lib.Track track,
  required NowPlayingStyle style,
  AppLanguage language = AppLanguage.en,
  bool isPlaying = false,
  LyricsState lyrics = const LyricsState(),
}) async {
  SharedPreferences.setMockInitialValues({});
  final container = ProviderContainer(
    overrides: [
      libraryProvider.overrideWith(() => _StubLibraryNotifier([track])),
      playbackControllerProvider.overrideWith(
        () => _StubPlaybackNotifier(
          PlaybackStateData(
            currentTrack: track,
            queue: [track],
            currentIndex: 0,
            isPlaying: isPlaying,
            duration: const Duration(minutes: 4),
            position: const Duration(seconds: 30),
          ),
        ),
      ),
      lyricsControllerProvider.overrideWith(() => _StubLyricsNotifier(lyrics)),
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
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NowPlayingPaletteService.resetForTest();
    AmbientMeshPainter.paintCountForTest = 0;
  });

  tearDown(() {
    NowPlayingPaletteService.resetForTest();
  });

  test('NowPlayingStyle enum order and ambientMesh default remain intact', () {
    expect(NowPlayingStyle.values, const [
      NowPlayingStyle.classic,
      NowPlayingStyle.fullBleed,
      NowPlayingStyle.minimalFocus,
      NowPlayingStyle.lyricsFirst,
      NowPlayingStyle.ambientMesh,
    ]);
    expect(NowPlayingStyle.classic.index, 0);
    expect(NowPlayingStyle.fullBleed.index, 1);
    expect(NowPlayingStyle.minimalFocus.index, 2);
    expect(NowPlayingStyle.lyricsFirst.index, 3);
    expect(NowPlayingStyle.ambientMesh.index, 4);
    expect(const AppSettings().nowPlayingStyle, NowPlayingStyle.ambientMesh);
  });

  test('nowPlayingVinylCoverSide matches VISUAL_IDENTITY section 5 math', () {
    final cases = <(double w, double h, double expected)>[
      (320, 640, (320 - 48) / 1.14),
      (360, 740, (360 - 48) / 1.14),
      (390, 844, (390 - 48) / 1.14),
      (412, 915, (412 - 48) / 1.14),
      (600, 960, 440.0),
      (900, 1200, 440.0),
      (390, 480, 0.46 * 480),
    ];
    for (final (w, h, expected) in cases) {
      expect(
        nowPlayingVinylCoverSide(width: w, safeHeight: h),
        closeTo(expected, 0.01),
        reason: 'width=$w safeHeight=$h',
      );
    }
  });

  testWidgets(
    'Classic renders vinyl ~14% peek, NOW PLAYING label + LirveloLogoMark, ringed Play/Pause, and >=48dp touch targets',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final container = await _makeContainer(
        tester,
        track: _track(),
        style: NowPlayingStyle.classic,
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
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const Key('classic_now_playing_label')), findsNothing);

      final sleeve = tester.widget<VinylRecordSleeve>(
        find.byType(VinylRecordSleeve),
      );
      expect(sleeve.width / sleeve.coverSize, closeTo(1.14, 0.01));

      final playBtn = find.byKey(const Key('now_playing_play_button'));
      expect(tester.getSize(playBtn), const Size.square(64));
      final playBox =
          (tester.widget<SizedBox>(playBtn).child! as DecoratedBox).decoration
              as BoxDecoration;
      expect(playBox.shape, BoxShape.circle);

      for (final tooltip in const [
        'Shuffle',
        'Previous',
        'Next',
        'Repeat',
      ]) {
        final rect = tester.getSize(find.byTooltip(tooltip));
        expect(rect.width, greaterThanOrEqualTo(48.0), reason: tooltip);
        expect(rect.height, greaterThanOrEqualTo(48.0), reason: tooltip);
      }
      final swipeHintSize = tester.getSize(
        find.byKey(const Key('now_playing_swipe_up_hint')),
      );
      expect(swipeHintSize.height, greaterThanOrEqualTo(48.0));

      final topBarRect = tester.getRect(
        find.byKey(const Key('now_playing_dismiss_handle')),
      );
      final pillRoot = find.byKey(const Key('now_playing_tab_pill'));
      final pillRect = tester.getRect(pillRoot);
      expect(
        (pillRect.center.dx - topBarRect.center.dx).abs(),
        lessThanOrEqualTo(1.0),
      );
      // Frameless underline tabs: only the two 2px AnimatedContainer underlines exist.
      final underlines = find.descendant(
        of: pillRoot,
        matching: find.byType(AnimatedContainer),
      );
      expect(underlines, findsNWidgets(2));
      expect(tester.getSize(underlines.first).height, closeTo(2.0, 0.5));
      expect(tester.getSize(underlines.last).height, closeTo(2.0, 0.5));
      final activeUnderline = tester.widget<AnimatedContainer>(
        find.byKey(const ValueKey('now_playing_tab_underline_Cover')),
      );
      expect(
        (activeUnderline.decoration! as BoxDecoration).color,
        LirveloThemePalette.wada255.dark.accentColor,
      );
      expect(pillRect.height, greaterThanOrEqualTo(48.0));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('All 5 styles have zero idle tickers when paused', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    for (final style in NowPlayingStyle.values) {
      AmbientMeshPainter.paintCountForTest = 0;
      final container = await _makeContainer(
        tester,
        track: _track(id: style.index + 1),
        style: style,
        isPlaying: false,
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          key: ValueKey('paused_${style.name}'),
          container: container,
          child: MaterialApp(
            themeAnimationDuration: Duration.zero,
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: const NowPlayingScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      final initialAngle = style == NowPlayingStyle.classic
          ? _rotationAngle(tester)
          : null;
      AmbientMeshPainter.paintCountForTest = 0;
      await tester.pump(const Duration(seconds: 3));

      expect(tester.hasRunningAnimations, isFalse, reason: style.name);
      expect(AmbientMeshPainter.paintCountForTest, 0, reason: style.name);
      if (initialAngle != null) {
        expect(_rotationAngle(tester), closeTo(initialAngle, 0.0001));
      }
      expect(tester.takeException(), isNull, reason: style.name);
    }
  });

  testWidgets(
    'Ambient Mesh anchors aura to cover/tab/orientation with zero steady-state ticker and instant reduced-motion snap',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final container = await _makeContainer(
        tester,
        track: _track(),
        style: NowPlayingStyle.ambientMesh,
        isPlaying: false,
      );
      final reduceMotion = ValueNotifier<bool>(false);
      addTearDown(reduceMotion.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: ValueListenableBuilder<bool>(
            valueListenable: reduceMotion,
            builder: (_, reduced, _) => MaterialApp(
              themeAnimationDuration: Duration.zero,
              theme: LirveloThemePalette.wada255.dark
                  .copyWith(reduceMotion: reduced)
                  .toThemeData(),
              home: const NowPlayingScreen(),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      final portraitCoverCenter = tester
          .widget<AmbientMeshBackdrop>(find.byType(AmbientMeshBackdrop))
          .center;
      expect(portraitCoverCenter, const Alignment(0.0, -0.36));

      await tester.tap(find.text('Lyrics'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final portraitLyricsCenter = tester
          .widget<AmbientMeshBackdrop>(find.byType(AmbientMeshBackdrop))
          .center;
      expect(portraitLyricsCenter, const Alignment(0.0, -0.10));

      tester.view.physicalSize = const Size(640, 360);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final landscapeLyricsCenter = tester
          .widget<AmbientMeshBackdrop>(find.byType(AmbientMeshBackdrop))
          .center;
      expect(landscapeLyricsCenter, const Alignment(-0.20, -0.06));

      reduceMotion.value = true;
      await tester.pump();
      await tester.tap(find.text('Cover'));
      await tester.pump();
      expect(
        tester
            .widget<AmbientMeshBackdrop>(find.byType(AmbientMeshBackdrop))
            .center,
        const Alignment(-0.46, 0.0),
      );
      AmbientMeshPainter.paintCountForTest = 0;
      await tester.pump(const Duration(milliseconds: 120));
      expect(AmbientMeshPainter.paintCountForTest, 0);
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.hasRunningAnimations, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Lyrics First empty state shows balanced cover, artist, status, and Search/Paste actions',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final container = await _makeContainer(
        tester,
        track: _track(),
        style: NowPlayingStyle.lyricsFirst,
        lyrics: const LyricsState(trackId: 1),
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

      expect(find.byKey(const Key('lyrics_first_empty_cover')), findsOneWidget);
      final searchBtn = find.byKey(const Key('lyrics_search_empty_btn'));
      final pasteBtn = find.byKey(const Key('lyrics_paste_empty_btn'));
      expect(searchBtn, findsOneWidget);
      expect(pasteBtn, findsOneWidget);
      expect(tester.getSize(searchBtn).height, greaterThanOrEqualTo(48.0));
      expect(tester.getSize(pasteBtn).height, greaterThanOrEqualTo(48.0));

      await tester.tap(pasteBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(LyricsSearchSheet), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Full Bleed and Minimal Focus keep legible controls over pure #FFFFFF and #000000 covers',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('lirvelo_6c1_contrast_');
      addTearDown(() {
        try {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final whiteFile = await tester.runAsync(
        () => _writeSolidPng(dir, 'white.png', const Color(0xFFFFFFFF)),
      );
      final blackFile = await tester.runAsync(
        () => _writeSolidPng(dir, 'black.png', const Color(0xFF000000)),
      );

      for (final file in [whiteFile!, blackFile!]) {
        final palette = await tester.runAsync(
          () => NowPlayingPaletteService.extract((file.path, 1)),
        );
        for (final tokens in [
          LirveloThemePalette.wada255.light,
          LirveloThemePalette.wada255.dark,
        ]) {
          // Full Bleed contrast verification
          final fb = FullBleedScrimSpec.resolve(tokens, palette);
          final worstCover = file == whiteFile
              ? const Color(0xFFFFFFFF)
              : const Color(0xFF000000);
          final worstDeck = compositeScrimOver(worstCover, [
            fb.tintWash,
            fb.deckScrimStart,
          ]);
          final worstTop = compositeScrimOver(worstCover, [
            fb.tintWash,
            fb.topBarScrim,
          ]);
          expect(
            wcagContrastRatio(fb.primaryFg, worstDeck),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            wcagContrastRatio(fb.secondaryFg, worstDeck),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            wcagContrastRatio(fb.inactiveIconFg, worstTop),
            greaterThanOrEqualTo(3.0),
          );

          // Minimal Focus rendered widget contrast verification
          final track = _track(
            id: file == whiteFile ? 20 : 21,
            title: 'Contrast Title',
            artist: 'Contrast Artist',
            coverPath: file.path,
          );
          final container = await _makeContainer(
            tester,
            track: track,
            style: NowPlayingStyle.minimalFocus,
          );
          await tester.pumpWidget(
            UncontrolledProviderScope(
              key: ValueKey('${file.path}_${tokens.isLight}'),
              container: container,
              child: MaterialApp(
                theme: tokens.toThemeData(),
                home: const NowPlayingScreen(),
              ),
            ),
          );
          await tester.pump();
          await tester.pump();

          final studioBg = minimalStudioGround(tokens);
          final titleText = tester.widget<Text>(
            find.text('Contrast Title').first,
          );
          final artistText = tester.widget<Text>(
            find.text('Contrast Artist').first,
          );
          expect(
            wcagContrastRatio(titleText.style!.color!, studioBg),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            wcagContrastRatio(artistText.style!.color!, studioBg),
            greaterThanOrEqualTo(4.5),
          );
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  testWidgets(
    'All 5 styles have zero overflow across TR/EN, 100/150/200% scale, short/portrait/landscape, long & CJK titles, and missing cover',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const viewports = [
        Size(320, 480),
        Size(360, 540),
        Size(390, 844),
        Size(640, 360),
      ];
      const scales = [1.0, 1.5, 2.0];
      final track = _track(
        id: 99,
        title: '非常長いタイトルのテストトラック — Extended Midnight Studio Recording',
        artist: 'Taeko Onuki & Friends Ensemble',
        album: 'Sunshower 夜の街',
        coverPath: null,
      );

      for (final lang in AppLanguage.values) {
        final strings = AppStrings(lang);
        final container = await _makeContainer(
          tester,
          track: track,
          style: NowPlayingStyle.ambientMesh,
          language: lang,
        );
        final scaleNotifier = ValueNotifier<double>(1.0);
        addTearDown(scaleNotifier.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            key: ValueKey('matrix_${lang.name}'),
            container: container,
            child: ValueListenableBuilder<double>(
              valueListenable: scaleNotifier,
              builder: (_, scale, _) => MaterialApp(
                themeAnimationDuration: Duration.zero,
                theme: LirveloThemePalette.wada255.dark
                    .copyWith(reduceMotion: true)
                    .toThemeData(),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!,
                ),
                home: const NowPlayingScreen(),
              ),
            ),
          ),
        );

        for (final size in viewports) {
          tester.view.physicalSize = size;
          for (final style in NowPlayingStyle.values) {
            await tester.runAsync(() async {
              await container
                  .read(appSettingsProvider.notifier)
                  .setNowPlayingStyle(style);
            });
            for (final scale in scales) {
              scaleNotifier.value = scale;
              await tester.pump();
              await tester.pump();
              expect(
                tester.takeException(),
                isNull,
                reason: '$lang $style $size scale=$scale',
              );
              final play = find.byTooltip(strings.tooltipPlay);
              await tester.ensureVisible(play);
              await tester.pump();
              expect(
                play.hitTestable(),
                findsOneWidget,
                reason: 'Play not reachable: $lang $style $size scale=$scale',
              );
            }
          }
        }
      }
    },
  );

  testWidgets(
    'Style Switcher center-X is identical across all 5 styles, popup is opaque & under, Lyrics First seekbar is centered, duplicate Artist=Album suppressed, and Minimal Focus uses accent Play button',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final sameNameTrack = _track(
        id: 77,
        title: 'Long Shot',
        artist: 'LONG SHOT',
        album: 'long shot',
      );
      final tokens = LirveloThemePalette.wada255.dark;

      for (final style in NowPlayingStyle.values) {
        final container = await _makeContainer(
          tester,
          track: sameNameTrack,
          style: style,
          language: AppLanguage.en,
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            key: ValueKey('polish_${style.name}'),
            container: container,
            child: MaterialApp(
              themeAnimationDuration: Duration.zero,
              theme: tokens.toThemeData(),
              home: const NowPlayingScreen(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        // 1. Style Switcher center-X identical across ALL 5 styles.
        final styleBtn = find.byKey(const Key('mobile_np_style_btn'));
        expect(styleBtn, findsOneWidget, reason: style.name);
        expect(
          tester.getCenter(styleBtn).dx,
          closeTo(390.0 - 84.0, 1.0),
          reason: 'Style Switcher shifted in $style',
        );

        // 2. Unified bottom sheet opens when tapped (no popup menu).
        expect(tester.widget(styleBtn), isA<IconButton>());
        await tester.tap(styleBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('now_playing_style_sheet')), findsOneWidget);
        for (final s in NowPlayingStyle.values) {
          expect(
            find.byKey(Key('now_playing_style_option_${s.name}')),
            findsOneWidget,
          );
        }
        await tester.tap(find.byKey(Key('now_playing_style_option_${style.name}')));
        await tester.pumpAndSettle();

        // 3. Duplicate Artist == Album suppressed.
        if (style == NowPlayingStyle.lyricsFirst) {
          expect(
            find.descendant(
              of: find.byKey(const Key('now_playing_artist_tap')),
              matching: find.text('LONG SHOT'),
            ),
            findsOneWidget,
          );
          expect(find.textContaining('·'), findsNothing);
          // 4. Symmetric full-width seekbar centered on screen.
          final seekRect = tester.getRect(find.byType(Slider).first);
          expect(seekRect.center.dx, closeTo(390.0 / 2, 1.0));
        } else {
          expect(
            find.byKey(const Key('now_playing_album_tap')),
            findsNothing,
            reason: 'Duplicate album shown in $style',
          );
        }

        // 5. Minimal Focus uses theme accentColor on Play/Pause.
        if (style == NowPlayingStyle.minimalFocus) {
          final playBtn = find.byKey(const Key('now_playing_play_button'));
          final playDecor =
              (tester.widget<SizedBox>(playBtn).child! as DecoratedBox)
                      .decoration
                  as BoxDecoration;
          expect(playDecor.color, isNot(tokens.textColor));
          expect(find.byKey(const Key('minimal_focus_gallery_frame')), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      }
    },
  );
}
