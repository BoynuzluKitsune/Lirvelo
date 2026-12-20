import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart'
    show RenderParagraph, RenderRepaintBoundary;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:lirvelo/core/backup_files.dart';
import 'package:lirvelo/core/backup_validator.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/desktop_library.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/src/rust/api/lyrics.dart' as rust_lyrics;
import 'package:lirvelo/theme/dynamic_cover_theme_service.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/components/playback_motion.dart';
import 'package:lirvelo/ui/now_playing/synced_lyrics_view.dart';
import 'package:lirvelo/ui/components/waveform_seekbar.dart';
import 'package:lirvelo/ui/navigation/desktop_brand.dart';
import 'package:lirvelo/ui/navigation/desktop_player.dart';
import 'package:lirvelo/ui/navigation/desktop_settings.dart';
import 'package:lirvelo/ui/now_playing/ambient_mesh_backdrop.dart';
import 'package:lirvelo/ui/now_playing/lyrics_search_sheet.dart';
import 'package:lirvelo/ui/now_playing/now_playing_palette.dart';
import 'package:lirvelo/ui/now_playing/now_playing_screen.dart';
import 'package:lirvelo/ui/now_playing/now_playing_scrim.dart';
import 'package:lirvelo/ui/settings/appearance_settings_screen.dart';
import 'package:lirvelo/ui/settings/now_playing_style_picker.dart';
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

class _CountingPlaybackNotifier extends PlaybackController {
  _CountingPlaybackNotifier(this._initial, {this.onBuild});
  PlaybackStateData _initial;
  final VoidCallback? onBuild;

  @override
  Future<PlaybackStateData> build() async {
    onBuild?.call();
    return _initial;
  }

  void setTestState(PlaybackStateData next) {
    _initial = next;
    state = AsyncData(next);
  }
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

class _EmptyRootsNotifier extends DesktopRootsNotifier {
  @override
  Future<List<String>> build() async => const [];
}

rust_lib.Track _sampleTrack({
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

Future<File> _writeWhitePngSync(Directory dir, String name) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 8, 8),
    Paint()..color = const Color(0xFFFFFFFF),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(8, 8);
  picture.dispose();
  final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  final file = File(p.join(dir.path, name));
  file.writeAsBytesSync(byteData!.buffer.asUint8List(), flush: true);
  return file;
}

Future<List<int>> _pixel(
  WidgetTester tester,
  Finder boundary,
  Offset point,
) async {
  final layer = tester.renderObject<RenderRepaintBoundary>(boundary);
  final data = await tester.runAsync(() async {
    final image = await layer.toImage();
    try {
      final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final index = 4 * (point.dy.floor() * image.width + point.dx.floor());
      return List.generate(4, (i) => pixels!.getUint8(index + i));
    } finally {
      image.dispose();
    }
  });
  return data!;
}

void _expectCircularPlay(WidgetTester tester, NowPlayingStyle style) {
  final square = find.byKey(const Key('now_playing_play_button'));
  final expected = Size.square(style == NowPlayingStyle.lyricsFirst ? 56 : 68);
  if (square.evaluate().isNotEmpty) {
    expect(tester.getSize(square), expected, reason: style.name);
    final box = tester.widget<SizedBox>(square).child! as DecoratedBox;
    expect((box.decoration as BoxDecoration).shape, BoxShape.circle);
    final icon = tester.widget<IconButton>(
      find.descendant(of: square, matching: find.byType(IconButton)),
    );
    expect(
      icon.style!.shape!.resolve({WidgetState.hovered}),
      isA<CircleBorder>(),
    );
  } else {
    final button = find.ancestor(
      of: find.byType(PlayPauseIcon),
      matching: find.byType(FilledButton),
    );
    expect(tester.getSize(button), expected, reason: style.name);
    expect(
      tester.widget<FilledButton>(button).style!.shape!.resolve({}),
      isA<CircleBorder>(),
    );
  }
}

void main() {
  testWidgets('Marquee masks only overflowing titles with an alpha fade', (
    tester,
  ) async {
    Future<void> render(String title) => tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 120,
            child: MarqueeTitleText(
              text: title,
              style: const TextStyle(fontSize: 18),
            ),
          ),
        ),
      ),
    );
    await render('Short');
    final mask = find.descendant(
      of: find.byType(MarqueeTitleText),
      matching: find.byType(ShaderMask),
    );
    expect(mask, findsNothing);
    await render('Midnight Signal — Extended Studio Session');
    expect(tester.widget<ShaderMask>(mask).blendMode, BlendMode.dstIn);
    await render('Short');
    expect(mask, findsNothing);
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NowPlayingPaletteService.resetForTest();
    AmbientMeshPainter.paintCountForTest = 0;
  });

  tearDown(() {
    NowPlayingPaletteService.resetForTest();
  });

  for (final desktop in [true, false]) {
    testWidgets(
      'Live cover color isolation and shared style button desktop=$desktop',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = desktop
            ? const Size(1280, 800)
            : const Size(420, 900);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final track = _sampleTrack(coverPath: '/tmp/live.jpg');
        final playback = _CountingPlaybackNotifier(
          PlaybackStateData(
            currentTrack: track,
            queue: [track],
            currentIndex: 0,
          ),
        );
        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(() => _StubLibraryNotifier([track])),
            desktopRootsProvider.overrideWith(_EmptyRootsNotifier.new),
            playbackControllerProvider.overrideWith(() => playback),
            lyricsControllerProvider.overrideWith(_StubLyricsNotifier.new),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
        );
        addTearDown(container.dispose);
        await tester.runAsync(() async {
          await container.read(playbackControllerProvider.future);
        });
        final art = GlobalKey();
        final palette = NowPlayingPaletteService.fromColor(
          const Color(0xFFFF0022),
        );
        var calls = 0;
        NowPlayingPaletteService.debugExtractorOverride = (_) async {
          calls++;
          return palette;
        };
        Future<void> render(
          bool enabled, {
          bool light = false,
          bool contrast = false,
          bool oled = false,
        }) async {
          final base = light
              ? LirveloThemePalette.wada255.light
              : LirveloThemePalette.wada255.dark;
          final theme = base.copyWith(
            dynamicCoverTheme: enabled,
            reduceMotion: true,
            backgroundColor: oled ? Colors.black : base.backgroundColor,
          );
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                themeAnimationDuration: Duration.zero,
                theme: theme.toThemeDataFor(
                  light ? Brightness.light : Brightness.dark,
                ),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(highContrast: contrast),
                  child: child!,
                ),
                home: RepaintBoundary(
                  key: const Key('live_surface'),
                  child: desktop
                      ? DesktopNowPlayingOverlay(
                          artworkKey: art,
                          onClose: () {},
                        )
                      : const NowPlayingScreen(),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          expect(tester.takeException(), isNull);
          expect(
            find
                .descendant(
                  of: find.byKey(
                    Key(
                      desktop ? 'desktop_np_style_btn' : 'mobile_np_style_btn',
                    ),
                  ),
                  matching: find.byIcon(Icons.view_carousel_outlined),
                )
                .hitTestable(),
            findsOneWidget,
          );
        }

        Future<void> select(NowPlayingStyle style) async {
          await tester.runAsync(() async {
            await container
                .read(appSettingsProvider.notifier)
                .setNowPlayingStyle(style);
          });
        }

        for (final style in NowPlayingStyle.values) {
          await select(style);
          await render(false);
          expect(calls, 0, reason: style.name);
        }
        await select(NowPlayingStyle.ambientMesh);
        Color orb() => tester
            .widget<AmbientMeshBackdrop>(find.byType(AmbientMeshBackdrop))
            .spec
            .orbPrimary;
        await render(false);
        final original = orb();
        await render(true);
        expect(calls, 1);
        expect(orb(), isNot(original));
        await render(false);
        expect(orb(), original);
        expect(calls, 1);
        if (desktop) {
          await select(NowPlayingStyle.minimalFocus);
          for (final light in [true, false]) {
            for (final oled in light ? [false] : [false, true]) {
              for (final contrast in [false, true]) {
                for (final enabled in [false, true]) {
                  await render(
                    enabled,
                    light: light,
                    contrast: contrast,
                    oled: oled,
                  );
                  final bar = find.byKey(const Key('minimal_toolbar'));
                  final surface = find.byKey(const Key('live_surface'));
                  final rgba = await _pixel(
                    tester,
                    surface,
                    tester.getTopLeft(bar) -
                        tester.getTopLeft(surface) +
                        const Offset(1, 1),
                  );
                  final bg = Color.fromARGB(rgba[3], rgba[0], rgba[1], rgba[2]);
                  expect(bg, tester.widget<Material>(bar).color!);
                  expect(bg.a, 1);
                  for (final name in [
                    'style',
                    'toggle_lyrics',
                    'eq',
                    'speed',
                    'sleep',
                    'queue',
                  ]) {
                    expect(
                      find.byKey(Key('desktop_np_${name}_btn')).hitTestable(),
                      findsOneWidget,
                    );
                  }
                  for (final icon in tester.widgetList<Icon>(
                    find.descendant(of: bar, matching: find.byType(Icon)),
                  )) {
                    expect(
                      wcagContrastRatio(icon.color!, bg),
                      greaterThanOrEqualTo(3),
                    );
                  }
                  for (final label in tester.widgetList<Text>(
                    find.descendant(of: bar, matching: find.byType(Text)),
                  )) {
                    expect(
                      wcagContrastRatio(label.style!.color!, bg),
                      greaterThanOrEqualTo(4.5),
                      reason: label.data,
                    );
                  }
                }
              }
            }
          }
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  group('Phase 3A: NowPlayingStyle persistence & backup compatibility', () {
    test(
      'persists all 5 styles across restarts and resets to ambientMesh',
      () async {
        for (final style in NowPlayingStyle.values) {
          SharedPreferences.setMockInitialValues({});
          final c1 = ProviderContainer();
          await c1.read(appSettingsProvider.notifier).setNowPlayingStyle(style);
          expect(
            c1.read(appSettingsProvider).toJson()['nowPlayingStyle'],
            style.name,
          );
          c1.dispose();

          final c2 = ProviderContainer();
          c2.read(appSettingsProvider);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(c2.read(appSettingsProvider).nowPlayingStyle, style);

          await c2.read(appSettingsProvider.notifier).resetToDefaults();
          expect(
            c2.read(appSettingsProvider).nowPlayingStyle,
            NowPlayingStyle.ambientMesh,
          );
          c2.dispose();
        }
      },
    );

    test('BackupValidator round-trips, tolerates legacy missing keys, and falls back to classic on unknown values', () async {
      final dir = Directory.systemTemp.createTempSync('lirvelo_p3_backup_');
      addTearDown(() => dir.deleteSync(recursive: true));

      expect(BackupValidator.allowedSettingsKeys, contains('nowPlayingStyle'));

      // 1. Round-trip valid style
      final file = File(p.join(dir.path, 'sonea_settings_1.json'));
      final exported = const AppSettings(
        nowPlayingStyle: NowPlayingStyle.ambientMesh,
      ).toJson();
      await writeSettingsBackupAtomically(file, exported);
      final sanitized = await BackupValidator.validateAndSanitizeSettingsFile(
        file,
      );
      expect(sanitized['nowPlayingStyle'], 'ambientMesh');

      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(appSettingsProvider.notifier).applyJson(sanitized);
      expect(
        container.read(appSettingsProvider).nowPlayingStyle,
        NowPlayingStyle.ambientMesh,
      );

      // 2. Legacy backup without nowPlayingStyle remains valid & leaves default ambientMesh or preserves saved classic
      SharedPreferences.setMockInitialValues({});
      final legacyContainer = ProviderContainer();
      addTearDown(legacyContainer.dispose);
      final legacySanitized =
          BackupValidator.validateAndSanitizeSettingsJsonString(
            jsonEncode({'skipSeconds': 15, 'playbackSpeed': 1.25}),
          );
      expect(legacySanitized.containsKey('nowPlayingStyle'), isFalse);
      await legacyContainer
          .read(appSettingsProvider.notifier)
          .applyJson(legacySanitized);
      expect(
        legacyContainer.read(appSettingsProvider).nowPlayingStyle,
        NowPlayingStyle.ambientMesh,
      );
      await legacyContainer
          .read(appSettingsProvider.notifier)
          .setNowPlayingStyle(NowPlayingStyle.classic);
      await legacyContainer
          .read(appSettingsProvider.notifier)
          .applyJson(legacySanitized);
      expect(
        legacyContainer.read(appSettingsProvider).nowPlayingStyle,
        NowPlayingStyle.classic,
      );

      // 3. Unknown future style name or out-of-range int falls back cleanly to classic
      final unknownSanitized =
          BackupValidator.validateAndSanitizeSettingsJsonString(
            jsonEncode({'nowPlayingStyle': 'hologram_v9'}),
          );
      expect(unknownSanitized['nowPlayingStyle'], 'classic');

      final inspected = await BackupValidator.inspectSettingsBackup(
        file
          ..writeAsStringSync(jsonEncode({'nowPlayingStyle': 'unknown_mode'})),
        const AppSettings().toJson(),
      );
      expect(inspected.settings['nowPlayingStyle'], 'classic');
      expect(NowPlayingStyle.decode('hologram_v9'), NowPlayingStyle.classic);
      expect(NowPlayingStyle.decode(999), NowPlayingStyle.classic);
    });
  });

  group('Phase 3B/3C/3D: Layout matrix across viewports, text scales, and corner styles', () {
    testWidgets(
      'Mobile NowPlayingScreen renders all 5 styles across 360x640, 390x844, landscape 640x360, 4 text scales, and both corner styles with zero overflows',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        tester.view.devicePixelRatio = 1.0;

        final track = _sampleTrack();
        final lyricsState = const LyricsState(
          trackId: 1,
          lyrics: rust_lyrics.LyricsResult(
            trackId: 1,
            isSynced: true,
            source: 'lrclib',
            isInstrumental: false,
            lines: [
              rust_lyrics.LyricLine(timeMs: 0, text: 'First lyric line'),
              rust_lyrics.LyricLine(timeMs: 4000, text: 'Second lyric line'),
            ],
          ),
        );

        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(() => _StubLibraryNotifier([track])),
            playbackControllerProvider.overrideWith(
              () => _CountingPlaybackNotifier(
                PlaybackStateData(
                  currentTrack: track,
                  queue: [track],
                  currentIndex: 0,
                  isPlaying: false,
                ),
              ),
            ),
            lyricsControllerProvider.overrideWith(
              () => _StubLyricsNotifier(lyricsState),
            ),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
        );
        addTearDown(container.dispose);
        await tester.runAsync(() async {
          await container.read(playbackControllerProvider.future);
        });

        final viewConfig = ValueNotifier<(double scale, double radius)>((
          1.0,
          4.0,
        ));
        addTearDown(viewConfig.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: ValueListenableBuilder<(double scale, double radius)>(
              valueListenable: viewConfig,
              builder: (_, cfg, _) => MaterialApp(
                themeAnimationDuration: Duration.zero,
                theme: LirveloThemePalette.wada255.dark
                    .copyWith(cornerRadius: cfg.$2, reduceMotion: true)
                    .toThemeData(),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(cfg.$1)),
                  child: child!,
                ),
                home: const NowPlayingScreen(),
              ),
            ),
          ),
        );

        const viewports = [Size(360, 640), Size(390, 844), Size(640, 360)];
        const scales = [0.85, 1.0, 1.3, 1.5];
        const cornerRadii = [4.0, 20.0]; // Sharp & Rounded

        for (final size in viewports) {
          tester.view.physicalSize = size;
          for (final style in NowPlayingStyle.values) {
            await tester.runAsync(() async {
              await container
                  .read(appSettingsProvider.notifier)
                  .setNowPlayingStyle(style);
            });
            for (final scale in scales) {
              for (final radius in cornerRadii) {
                viewConfig.value = (scale, radius);
                await tester.pump();
                await tester.pump();

                expect(
                  tester.takeException(),
                  isNull,
                  reason:
                      'Mobile overflow in $style at $size scale=$scale radius=$radius',
                );
                expect(find.text('Midnight Signal'), findsWidgets);
                expect(find.byTooltip('Play'), findsOneWidget);
                _expectCircularPlay(tester, style);
                expect(find.byTooltip('Previous'), findsOneWidget);
                expect(find.byTooltip('Next'), findsOneWidget);
                expect(find.byTooltip('Close'), findsOneWidget);
                final switcher = find.byTooltip('Now Playing Style');
                expect(switcher.hitTestable(), findsOneWidget);
                if (style == NowPlayingStyle.lyricsFirst) {
                  final play = find.byKey(const Key('now_playing_play_button'));
                  expect(tester.getCenter(play).dx, closeTo(size.width / 2, 1));
                  final queue = find.byIcon(Icons.queue_music_rounded);
                  expect(
                    tester.getBottomLeft(queue).dy,
                    lessThanOrEqualTo(tester.getTopLeft(play).dy),
                  );
                } else if (style != NowPlayingStyle.minimalFocus) {
                  final pill = tester.getRect(
                    find.byKey(const Key('now_playing_tab_pill')),
                  );
                  expect(pill.center.dx, closeTo(size.width / 2, 1));
                  expect(
                    pill.right,
                    lessThanOrEqualTo(tester.getTopLeft(switcher).dx),
                  );
                }

                expect(find.byType(Slider), findsWidgets);
                if (style == NowPlayingStyle.minimalFocus) {
                  expect(
                    find.byKey(const Key('minimal_focus_gallery_frame')),
                    findsOneWidget,
                  );
                  expect(
                    find.byKey(const Key('minimal_focus_index_datum')),
                    findsOneWidget,
                  );
                  expect(find.text('01 / 01'), findsOneWidget);
                  expect(
                    tester
                        .widget<IsolatedSeekBar>(find.byType(IsolatedSeekBar))
                        .hairline,
                    isTrue,
                  );
                }
              }
            }
            if (size == const Size(360, 640)) {
              await tester.tap(find.byTooltip('Now Playing Style'));
              await tester.pumpAndSettle();
              final next = NowPlayingStyle
                  .values[(style.index + 1) % NowPlayingStyle.values.length];
              await tester.tap(
                find.widgetWithText(
                  CheckedPopupMenuItem<NowPlayingStyle>,
                  container.read(stringsProvider).nowPlayingStyleName(next),
                ),
              );
              await tester.pumpAndSettle();
              expect(container.read(appSettingsProvider).nowPlayingStyle, next);
              expect(tester.takeException(), isNull);
            }
          }
        }
      },
    );

    testWidgets(
      'Windows DesktopNowPlayingOverlay renders all 5 styles across three viewports with lyrics toggles, both themes, high contrast and four scales',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        tester.view.devicePixelRatio = 1.0;

        final track = _sampleTrack();
        final lyricsState = const LyricsState(
          trackId: 1,
          lyrics: rust_lyrics.LyricsResult(
            trackId: 1,
            isSynced: true,
            source: 'lrclib',
            isInstrumental: false,
            lines: [
              rust_lyrics.LyricLine(timeMs: 0, text: 'Desktop synced line 1'),
            ],
          ),
        );

        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(() => _StubLibraryNotifier([track])),
            playbackControllerProvider.overrideWith(
              () => _CountingPlaybackNotifier(
                PlaybackStateData(
                  currentTrack: track,
                  queue: [track],
                  currentIndex: 0,
                  isPlaying: false,
                ),
              ),
            ),
            lyricsControllerProvider.overrideWith(
              () => _StubLyricsNotifier(lyricsState),
            ),
            desktopRootsProvider.overrideWith(_EmptyRootsNotifier.new),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
        );
        addTearDown(container.dispose);
        await tester.runAsync(() async {
          await container.read(playbackControllerProvider.future);
        });

        final viewConfig =
            ValueNotifier<
              (double scale, double radius, bool light, bool contrast)
            >((1.0, 4.0, false, false));
        addTearDown(viewConfig.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child:
                ValueListenableBuilder<
                  (double scale, double radius, bool light, bool contrast)
                >(
                  valueListenable: viewConfig,
                  builder: (_, cfg, _) => MaterialApp(
                    themeAnimationDuration: Duration.zero,
                    theme:
                        (cfg.$3
                                ? LirveloThemePalette.wada255.light
                                : LirveloThemePalette.wada255.dark)
                            .copyWith(
                              cornerRadius: cfg.$2,
                              reduceMotion: !cfg.$3,
                            )
                            .toThemeDataFor(
                              cfg.$3 ? Brightness.light : Brightness.dark,
                            ),
                    builder: (context, child) => MediaQuery(
                      data: MediaQuery.of(context).copyWith(
                        highContrast: cfg.$4,
                        textScaler: TextScaler.linear(cfg.$1),
                      ),
                      child: child!,
                    ),
                    home: DesktopNowPlayingOverlay(
                      artworkKey: GlobalKey(),
                      onClose: () {},
                    ),
                  ),
                ),
          ),
        );

        const viewports = [Size(800, 540), Size(1280, 800), Size(1920, 1080)];
        const scales = [0.85, 1.0, 1.3];
        const cornerRadii = [4.0, 20.0];

        for (final size in viewports) {
          tester.view.physicalSize = size;
          for (final style in NowPlayingStyle.values) {
            await tester.runAsync(() async {
              await container
                  .read(appSettingsProvider.notifier)
                  .setNowPlayingStyle(style);
            });
            for (final scale in scales) {
              for (final radius in cornerRadii) {
                viewConfig.value = (scale, radius, false, false);
                await tester.pump();
                await tester.pump();

                expect(
                  tester.takeException(),
                  isNull,
                  reason:
                      'Desktop overflow in $style at $size scale=$scale radius=$radius',
                );
                expect(find.text('Midnight Signal'), findsWidgets);
                expect(find.byType(PlayPauseIcon), findsOneWidget);
                _expectCircularPlay(tester, style);
                expect(find.byTooltip('Previous'), findsOneWidget);
                expect(find.byTooltip('Next'), findsOneWidget);
                expect(find.byTooltip('Close'), findsOneWidget);
                expect(find.byType(DesktopProgressTrack), findsOneWidget);
                final switcher = find.byKey(const Key('desktop_np_style_btn'));
                expect(
                  switcher.hitTestable(),
                  findsOneWidget,
                  reason: style.name,
                );
                final location = tester.getCenter(switcher);
                expect(location.dx, greaterThan(size.width * .75));
                expect(location.dy, lessThan(90));
                final icon = tester.widget<Icon>(
                  find.descendant(
                    of: switcher,
                    matching: find.byIcon(Icons.view_carousel_outlined),
                  ),
                );
                final theme = LirveloThemePalette.wada255.dark;
                final background = switch (style) {
                  NowPlayingStyle.fullBleed => Color.alphaBlend(
                    FullBleedScrimSpec.resolve(theme, null).topBarScrim,
                    Colors.white,
                  ),
                  NowPlayingStyle.ambientMesh => Color.alphaBlend(
                    AmbientMeshColorSpec.topBarScrim,
                    Colors.white,
                  ),
                  NowPlayingStyle.minimalFocus => Colors.black,
                  _ => theme.backgroundColor,
                };
                expect(
                  wcagContrastRatio(icon.color!, background),
                  greaterThanOrEqualTo(3),
                  reason: style.name,
                );
                final play = tester.getCenter(find.byType(PlayPauseIcon));
                final button = style == NowPlayingStyle.minimalFocus
                    ? find.byKey(const Key('now_playing_play_button'))
                    : find.ancestor(
                        of: find.byType(PlayPauseIcon),
                        matching: find.byType(FilledButton),
                      );
                expect(
                  button.hitTestable(),
                  findsOneWidget,
                  reason: style.name,
                );
                final bounds = tester.getRect(button);
                expect(
                  bounds.top,
                  greaterThan(tester.getBottomLeft(switcher).dy),
                );
                expect(bounds.bottom, lessThanOrEqualTo(size.height));

                final prev = tester.getCenter(find.byTooltip('Previous'));
                final next = tester.getCenter(find.byTooltip('Next'));
                expect(
                  play.dx,
                  closeTo((prev.dx + next.dx) / 2, 1),
                  reason: style.name,
                );
                if (style == NowPlayingStyle.fullBleed) {
                  final mask = tester.widget<ShaderMask>(
                    find.byKey(const Key('desktop_full_bleed_scrim')),
                  );
                  expect(mask.blendMode, BlendMode.dstIn);
                  if (scale == 1 && radius == 4) {
                    final poster = find
                        .ancestor(
                          of: find.byKey(const Key('desktop_full_bleed_scrim')),
                          matching: find.byType(RepaintBoundary),
                        )
                        .first;
                    final posterSize = tester.getSize(poster);
                    expect(
                      (await _pixel(
                        tester,
                        poster,
                        Offset(posterSize.width * .25, posterSize.height * .5),
                      )).last,
                      255,
                    );
                    expect(
                      (await _pixel(
                        tester,
                        poster,
                        Offset(posterSize.width * .98, posterSize.height * .5),
                      )).last,
                      0,
                    );
                  }
                  expect(tester.takeException(), isNull);
                }
                if (style == NowPlayingStyle.ambientMesh) {
                  expect(find.byType(BackdropFilter), findsNothing);
                }

                if (style == NowPlayingStyle.minimalFocus) {
                  expect(
                    find.byKey(const Key('desktop_minimal_gallery_frame')),
                    findsOneWidget,
                  );
                  expect(
                    find.byKey(const Key('desktop_minimal_index_datum')),
                    findsOneWidget,
                  );
                  expect(find.text('01 / 01'), findsOneWidget);
                  expect(
                    tester
                        .widget<DesktopPlaybackTimeline>(
                          find.byType(DesktopPlaybackTimeline),
                        )
                        .hairline,
                    isTrue,
                  );
                }
              }
            }
            final toggle = find.byKey(
              const Key('desktop_np_toggle_lyrics_btn'),
            );
            for (final light in [false, true]) {
              for (final contrast in [false, true]) {
                for (final scale in [1.0, 1.5]) {
                  viewConfig.value = (scale, 20, light, contrast);
                  await tester.pumpAndSettle();
                  final initial = tester.widget<IconButton>(toggle).isSelected!;
                  for (final visible in [!initial, initial]) {
                    await tester.tap(toggle.hitTestable());
                    await tester.pumpAndSettle();
                    final scenario =
                        '$style $size light=$light contrast=$contrast scale=$scale lyrics=$visible';
                    expect(tester.takeException(), isNull, reason: scenario);
                    expect(
                      tester.widget<IconButton>(toggle).isSelected,
                      visible,
                    );
                    expect(
                      find.byType(SyncedLyricsView),
                      visible ? findsOneWidget : findsNothing,
                      reason: scenario,
                    );
                    expect(
                      find.byType(PlayPauseIcon).hitTestable(),
                      findsOneWidget,
                      reason: scenario,
                    );
                    _expectCircularPlay(tester, style);
                    expect(
                      tester.binding.transientCallbackCount,
                      0,
                      reason: scenario,
                    );
                  }
                }
              }
            }
            await tester.tap(find.byKey(const Key('desktop_np_style_btn')));
            await tester.pumpAndSettle();
            final next = NowPlayingStyle
                .values[(style.index + 1) % NowPlayingStyle.values.length];
            await tester.tap(
              find.byKey(Key('desktop_np_style_opt_${next.name}')),
            );
            await tester.pumpAndSettle();
            expect(container.read(appSettingsProvider).nowPlayingStyle, next);
            expect(tester.takeException(), isNull);
          }
        }
      },
    );

    testWidgets(
      'Lyrics-First empty-lyrics fallback reuses LyricsSearchSheet cleanly at 360x640',
      (tester) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final track = _sampleTrack();
        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(() => _StubLibraryNotifier([track])),
            playbackControllerProvider.overrideWith(
              () => _CountingPlaybackNotifier(
                PlaybackStateData(
                  currentTrack: track,
                  queue: [track],
                  currentIndex: 0,
                ),
              ),
            ),
            lyricsControllerProvider.overrideWith(
              () => _StubLyricsNotifier(const LyricsState(trackId: 1)),
            ),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
        );
        addTearDown(container.dispose);
        await tester.runAsync(() async {
          await container.read(playbackControllerProvider.future);
          await container
              .read(appSettingsProvider.notifier)
              .setNowPlayingStyle(NowPlayingStyle.lyricsFirst);
        });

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

        final searchBtn = find.byKey(const Key('lyrics_search_empty_btn'));
        expect(searchBtn, findsOneWidget);
        await tester.ensureVisible(searchBtn);
        await tester.tap(searchBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.byType(LyricsSearchSheet), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Classic keeps the actual cover visible through flight, lyrics toggles and rapid skips',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final dir = Directory.systemTemp.createTempSync('lirvelo_classic_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final file = await tester.runAsync(
          () => _writeWhitePngSync(dir, 'cover.png'),
        );
        final a = _sampleTrack();
        final b = _sampleTrack(id: 2, title: 'Second', coverPath: file!.path);
        PlaybackStateData playing(rust_lib.Track track) => PlaybackStateData(
          currentTrack: track,
          queue: [a, b],
          currentIndex: track == a ? 0 : 1,
        );
        final playback = _CountingPlaybackNotifier(playing(a));
        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(() => playback),
            libraryProvider.overrideWith(() => _StubLibraryNotifier([a, b])),
            lyricsControllerProvider.overrideWith(_StubLyricsNotifier.new),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
        );
        addTearDown(container.dispose);
        await tester.runAsync(() async {
          await container.read(playbackControllerProvider.future);
          await container
              .read(appSettingsProvider.notifier)
              .setNowPlayingStyle(NowPlayingStyle.classic);
        });
        final flight = ValueNotifier(true);
        addTearDown(flight.dispose);
        const stage = Key('classic_stage');
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeDataFor(
                Brightness.dark,
              ),
              home: RepaintBoundary(
                key: stage,
                child: ValueListenableBuilder<bool>(
                  valueListenable: flight,
                  builder: (_, flying, child) =>
                      DesktopFlightScope(flying: flying, child: child!),
                  child: DesktopNowPlayingOverlay(
                    artworkKey: GlobalKey(),
                    onClose: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final cover = find.byKey(const Key('desktop_classic_cover'));
        final toggle = find.byKey(const Key('desktop_np_toggle_lyrics_btn'));
        final shadow =
            tester
                    .widget<Container>(
                      find
                          .ancestor(of: cover, matching: find.byType(Container))
                          .first,
                    )
                    .decoration
                as BoxDecoration;
        final artwork = tester.widget<DesktopArtwork>(
          find.descendant(of: cover, matching: find.byType(DesktopArtwork)),
        );
        expect(shadow.boxShadow, isNotEmpty);
        expect(shadow.borderRadius, BorderRadius.circular(artwork.radius!));
        final dimension = tester.getSize(cover).width.ceil();
        final context = tester.element(cover);
        await tester.runAsync(
          () => precacheImage(
            artworkImage(file.path, dimension, b.fileModified.toInt()),
            context,
          ),
        );
        Future<void> verifyCover() async {
          expect(
            find.descendant(of: cover, matching: find.byType(ArtworkThumbnail)),
            findsOneWidget,
          );
          expect(
            await _pixel(tester, find.byKey(stage), tester.getCenter(cover)),
            [255, 255, 255, 255],
          );
          expect(tester.takeException(), isNull);
        }

        playback.setTestState(playing(b));
        await tester.pump();
        expect(find.byType(SyncedLyricsView), findsOneWidget);
        await verifyCover();
        flight.value = false;
        await tester.pump();
        for (final visible in [false, true]) {
          await tester.tap(toggle);
          await tester.pump();
          expect(
            find.byType(SyncedLyricsView),
            visible ? findsOneWidget : findsNothing,
          );
          await verifyCover();
          playback.setTestState(playing(a));
          await tester.pump();
          playback.setTestState(playing(b));
          await tester.pump();
          await verifyCover();
        }
      },
    );

    testWidgets(
      'Full-Bleed decodes cover art at high resolution with FilterQuality.high on Mobile & Desktop',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('lirvelo_p3_fb_hires_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final coverFile = await tester.runAsync(
          () => _writeWhitePngSync(dir, 'hires.png'),
        );
        final track = _sampleTrack(id: 7, coverPath: coverFile!.path);

        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(() => _StubLibraryNotifier([track])),
            playbackControllerProvider.overrideWith(
              () => _CountingPlaybackNotifier(
                PlaybackStateData(
                  currentTrack: track,
                  queue: [track],
                  currentIndex: 0,
                ),
              ),
            ),
            lyricsControllerProvider.overrideWith(_StubLyricsNotifier.new),
            desktopRootsProvider.overrideWith(_EmptyRootsNotifier.new),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
        );
        addTearDown(container.dispose);
        await tester.runAsync(() async {
          await container.read(playbackControllerProvider.future);
          await container
              .read(appSettingsProvider.notifier)
              .setNowPlayingStyle(NowPlayingStyle.fullBleed);
        });

        tester.view.physicalSize = const Size(390 * 2, 844 * 2);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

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
        final mobileKey = Key(
          'full_bleed_cover_${coverFile.path}_${track.fileModified}',
        );
        final mobileImg = tester.widget<Image>(find.byKey(mobileKey));
        expect(mobileImg.filterQuality, FilterQuality.high);
        expect(mobileImg.image, isA<ResizeImage>());
        final mobileResize = mobileImg.image as ResizeImage;
        expect(mobileResize.width, inInclusiveRange(720, 1440));
        expect(mobileResize.height, isNull);

        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeDataFor(
                Brightness.dark,
              ),
              home: DesktopNowPlayingOverlay(
                artworkKey: GlobalKey(),
                onClose: () {},
              ),
            ),
          ),
        );
        await tester.pump();
        final desktopKey = Key(
          'desktop_full_bleed_cover_${coverFile.path}_${track.fileModified}',
        );
        final desktopImg = tester.widget<Image>(find.byKey(desktopKey));
        expect(desktopImg.filterQuality, FilterQuality.high);
        expect(desktopImg.image, isA<ResizeImage>());
        final desktopResize = desktopImg.image as ResizeImage;
        expect(desktopResize.width, inInclusiveRange(900, 1440));
        expect(desktopResize.height, isNull);

        expect(tester.takeException(), isNull);
      },
    );
  });

  group(
    'Phase 3B/3D: WCAG AA >= 4.5:1 contrast over pure-white (#FFFFFF) cover',
    () {
      testWidgets(
        'Full-Bleed and Ambient Mesh guarantee >= 4.5:1 contrast over real #FFFFFF PNG cover in Light & Dark modes',
        (tester) async {
          final dir = Directory.systemTemp.createTempSync('lirvelo_p3_white_');
          addTearDown(() => dir.deleteSync(recursive: true));
          final whiteFile = await tester.runAsync(
            () => _writeWhitePngSync(dir, 'white_cover.png'),
          );
          final extracted = await tester.runAsync(
            () => NowPlayingPaletteService.extract((whiteFile!.path, 1)),
          );

          const pureWhite = Color(0xFFFFFFFF);
          for (final tokens in [
            LirveloThemePalette.wada255.light,
            LirveloThemePalette.wada255.dark,
          ]) {
            final fb = FullBleedScrimSpec.resolve(tokens, extracted);
            final worstFbTop = compositeScrimOver(pureWhite, [
              fb.tintWash,
              fb.topBarScrim,
            ]);
            final worstFbDeck = compositeScrimOver(pureWhite, [
              fb.tintWash,
              fb.deckScrimStart,
            ]);
            expect(
              wcagContrastRatio(fb.primaryFg, worstFbTop),
              greaterThanOrEqualTo(4.5),
            );
            expect(
              wcagContrastRatio(fb.primaryFg, worstFbDeck),
              greaterThanOrEqualTo(4.5),
            );
            expect(
              wcagContrastRatio(fb.secondaryFg, worstFbDeck),
              greaterThanOrEqualTo(4.5),
            );
            expect(
              wcagContrastRatio(fb.inactiveIconFg, worstFbDeck),
              greaterThanOrEqualTo(4.5),
            );
            expect(
              wcagContrastRatio(fb.accentFg, worstFbDeck),
              greaterThanOrEqualTo(4.5),
            );

            final mesh = AmbientMeshColorSpec.fromPalette(
              tokens: tokens,
              palette: extracted,
            );
            expect(
              wcagContrastRatio(
                mesh.inactiveIconFg,
                Color.alphaBlend(AmbientMeshColorSpec.topBarScrim, pureWhite),
              ),
              greaterThanOrEqualTo(3),
            );
            expect(
              wcagContrastRatio(fb.inactiveIconFg, worstFbTop),
              greaterThanOrEqualTo(3),
            );
            final worstMesh =
                [
                  Color.alphaBlend(mesh.veil, pureWhite),
                  Color.alphaBlend(mesh.veil, mesh.deepBase),
                  Color.alphaBlend(mesh.veil, mesh.orbPrimary),
                  Color.alphaBlend(mesh.veil, mesh.orbSecondary),
                  Color.alphaBlend(mesh.veil, mesh.orbTertiary),
                  compositeScrimOver(mesh.deepBase, [
                    const Color(0x80FFFFFF),
                    mesh.tintWash,
                    mesh.veil,
                  ]),
                ].reduce(
                  (a, b) =>
                      a.computeLuminance() >= b.computeLuminance() ? a : b,
                );
            expect(
              wcagContrastRatio(mesh.primaryFg, worstMesh),
              greaterThanOrEqualTo(4.5),
            );
            expect(
              wcagContrastRatio(mesh.secondaryFg, worstMesh),
              greaterThanOrEqualTo(4.5),
            );
            expect(
              wcagContrastRatio(mesh.inactiveIconFg, worstMesh),
              greaterThanOrEqualTo(4.5),
            );
            expect(
              wcagContrastRatio(mesh.accentFg, worstMesh),
              greaterThanOrEqualTo(4.5),
            );
            expect(
              NowPlayingPaletteService.peekAuraImage((whiteFile!.path, 1)),
              isNotNull,
            );

            // Also render actual widgets with white cover in Light/Dark & inspect rendered text/icon colors.
            final track = _sampleTrack(
              title: 'Dawn',
              artist: 'Kai',
              album: 'Sky',
              coverPath: whiteFile.path,
            );
            final container = ProviderContainer(
              overrides: [
                libraryProvider.overrideWith(
                  () => _StubLibraryNotifier([track]),
                ),
                playbackControllerProvider.overrideWith(
                  () => _CountingPlaybackNotifier(
                    PlaybackStateData(currentTrack: track, queue: [track]),
                  ),
                ),
                lyricsControllerProvider.overrideWith(_StubLyricsNotifier.new),
                stringsProvider.overrideWithValue(
                  const AppStrings(AppLanguage.en),
                ),
              ],
            );
            addTearDown(container.dispose);
            await tester.runAsync(() async {
              await container.read(playbackControllerProvider.future);
            });

            for (final style in [
              NowPlayingStyle.fullBleed,
              NowPlayingStyle.ambientMesh,
            ]) {
              await tester.runAsync(() async {
                await container
                    .read(appSettingsProvider.notifier)
                    .setNowPlayingStyle(style);
              });
              await tester.pumpWidget(
                UncontrolledProviderScope(
                  container: container,
                  child: MaterialApp(
                    theme: tokens.toThemeData(),
                    home: const NowPlayingScreen(),
                  ),
                ),
              );
              await tester.pump();
              await tester.pump();

              final titleWidget = tester.widget<Text>(find.text('Dawn').first);
              final artistWidget = tester.widget<Text>(find.text('Kai').first);
              final worstBg = style == NowPlayingStyle.fullBleed
                  ? worstFbDeck
                  : worstMesh;
              expect(
                wcagContrastRatio(titleWidget.style!.color!, worstBg),
                greaterThanOrEqualTo(4.5),
              );
              expect(
                wcagContrastRatio(artistWidget.style!.color!, worstBg),
                greaterThanOrEqualTo(4.5),
              );
              expect(tester.takeException(), isNull);
            }
          }
        },
      );
    },
  );

  group('Phase 3D: Palette cache, stale-skip discard, and Ambient Mesh performance gates', () {
    testWidgets(
      'Palette extraction caches per key and discards stale async results on rapid skip',
      (tester) async {
        final completerA = Completer<NowPlayingMeshPalette?>();
        final completerB = Completer<NowPlayingMeshPalette?>();
        final paletteA = NowPlayingPaletteService.fromColor(
          const Color(0xFFD9381E),
        );
        final paletteB = NowPlayingPaletteService.fromColor(
          const Color(0xFF1E88E5),
        );

        NowPlayingPaletteService.debugExtractorOverride = (key) {
          if (key.$1.contains('cover_a')) return completerA.future;
          return completerB.future;
        };

        final trackA = _sampleTrack(
          id: 10,
          title: 'Track A',
          coverPath: '/tmp/cover_a.jpg',
        );
        final trackB = _sampleTrack(
          id: 11,
          title: 'Track B',
          coverPath: '/tmp/cover_b.jpg',
        );
        final playback = _CountingPlaybackNotifier(
          PlaybackStateData(
            currentTrack: trackA,
            queue: [trackA, trackB],
            currentIndex: 0,
          ),
        );

        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(
              () => _StubLibraryNotifier([trackA, trackB]),
            ),
            playbackControllerProvider.overrideWith(() => playback),
            lyricsControllerProvider.overrideWith(_StubLyricsNotifier.new),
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
                  .copyWith(dynamicCoverTheme: true)
                  .toThemeData(),
              home: const NowPlayingScreen(),
            ),
          ),
        );
        await tester.pump();
        expect(NowPlayingPaletteService.extractionCountForTest, 1);

        // Rapidly skip to Track B before Track A resolves.
        playback.setTestState(
          PlaybackStateData(
            currentTrack: trackB,
            queue: [trackA, trackB],
            currentIndex: 1,
          ),
        );
        await tester.pump();
        expect(NowPlayingPaletteService.extractionCountForTest, 2);

        // Track B resolves first.
        completerB.complete(paletteB);
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));
        final expectedSpecB = AmbientMeshColorSpec.fromPalette(
          tokens: LirveloThemePalette.wada255.dark,
          palette: paletteB,
        );
        final backdropAfterB = tester.widget<AmbientMeshBackdrop>(
          find.byType(AmbientMeshBackdrop),
        );
        expect(backdropAfterB.spec.orbPrimary, expectedSpecB.orbPrimary);

        // Stale Track A resolves late -> MUST be discarded!
        completerA.complete(paletteA);
        await tester.pump();
        await tester.pump();
        final backdropAfterStale = tester.widget<AmbientMeshBackdrop>(
          find.byType(AmbientMeshBackdrop),
        );
        expect(backdropAfterStale.spec.orbPrimary, expectedSpecB.orbPrimary);

        // Skipping back to Track A hits cache -> extractionCountForTest stays 2!
        playback.setTestState(
          PlaybackStateData(
            currentTrack: trackA,
            queue: [trackA, trackB],
            currentIndex: 0,
          ),
        );
        await tester.pump();
        expect(NowPlayingPaletteService.extractionCountForTest, 2);
        final expectedSpecA = AmbientMeshColorSpec.fromPalette(
          tokens: LirveloThemePalette.wada255.dark,
          palette: paletteA,
        );
        final backdropBackToA = tester.widget<AmbientMeshBackdrop>(
          find.byType(AmbientMeshBackdrop),
        );
        expect(backdropBackToA.spec.orbPrimary, expectedSpecA.orbPrimary);
        await tester.pump(const Duration(milliseconds: 700));
      },
    );

    testWidgets(
      'Ambient Mesh runs zero continuous ticker during steady playback and snaps under Reduce Motion, disableAnimations, AnimationSpeed.off, backgrounded, and TickerMode off',
      (tester) async {
        final paletteA = NowPlayingPaletteService.fromColor(
          const Color(0xFFD9381E),
        );
        final paletteB = NowPlayingPaletteService.fromColor(
          const Color(0xFF1E88E5),
        );
        NowPlayingPaletteService.debugExtractorOverride = (key) async =>
            key.$1.contains('cover_a') ? paletteA : paletteB;

        final trackA = _sampleTrack(
          id: 1,
          title: 'Song A',
          coverPath: '/tmp/cover_a.jpg',
        );
        final trackB = _sampleTrack(
          id: 2,
          title: 'Song B',
          coverPath: '/tmp/cover_b.jpg',
        );
        final playback = _CountingPlaybackNotifier(
          PlaybackStateData(
            currentTrack: trackA,
            queue: [trackA, trackB],
            currentIndex: 0,
            isPlaying: true,
          ),
        );

        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(
              () => _StubLibraryNotifier([trackA, trackB]),
            ),
            playbackControllerProvider.overrideWith(() => playback),
            lyricsControllerProvider.overrideWith(_StubLyricsNotifier.new),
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

        final modeConfig =
            ValueNotifier<
              (
                bool reduceMotion,
                AnimationSpeed speed,
                bool disableAnims,
                bool tickerEnabled,
              )
            >((false, AnimationSpeed.normal, false, true));
        addTearDown(modeConfig.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: ValueListenableBuilder(
              valueListenable: modeConfig,
              builder: (_, cfg, _) => MaterialApp(
                themeAnimationDuration: Duration.zero,
                theme: LirveloThemePalette.wada255.dark
                    .copyWith(
                      dynamicCoverTheme: true,
                      reduceMotion: cfg.$1,
                      animationSpeed: cfg.$2,
                    )
                    .toThemeData(),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(disableAnimations: cfg.$3),
                  child: TickerMode(enabled: cfg.$4, child: child!),
                ),
                home: const NowPlayingScreen(),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));
        expect(tester.hasRunningAnimations, isFalse);

        // 1. Steady playback position updates schedule 0 mesh ticks & 0 repaints!
        AmbientMeshPainter.paintCountForTest = 0;
        for (var sec = 1; sec <= 5; sec++) {
          playback.setTestState(
            PlaybackStateData(
              currentTrack: trackA,
              queue: [trackA, trackB],
              currentIndex: 0,
              isPlaying: true,
              position: Duration(seconds: sec),
            ),
          );
          await tester.pump(const Duration(seconds: 1));
        }
        expect(AmbientMeshPainter.paintCountForTest, 0);
        expect(tester.hasRunningAnimations, isFalse);

        // 2. Track change in normal mode produces a bounded transition that stops.
        AmbientMeshPainter.paintCountForTest = 0;
        playback.setTestState(
          PlaybackStateData(
            currentTrack: trackB,
            queue: [trackA, trackB],
            currentIndex: 1,
            isPlaying: false,
          ),
        );
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        await tester.pump(const Duration(milliseconds: 120));
        expect(AmbientMeshPainter.paintCountForTest, greaterThanOrEqualTo(2));
        await tester.pump(const Duration(milliseconds: 700));
        expect(tester.hasRunningAnimations, isFalse);

        // 3. Guardrail instant-snap checks on track change:
        Future<void> expectInstantSnap({
          required bool reduceMotion,
          required AnimationSpeed speed,
          required bool disableAnims,
          required bool tickerEnabled,
          required bool foreground,
          required rust_lib.Track nextTrack,
        }) async {
          container.read(appForegroundProvider.notifier).setForeground(true);
          modeConfig.value = (reduceMotion, speed, disableAnims, tickerEnabled);
          await tester.pump();
          if (!foreground) {
            container.read(appForegroundProvider.notifier).setForeground(false);
            await tester.pump();
          }
          playback.setTestState(
            PlaybackStateData(
              currentTrack: nextTrack,
              queue: [trackA, trackB],
              currentIndex: nextTrack == trackA ? 0 : 1,
            ),
          );
          await tester.pump();
          await tester.pump();
          AmbientMeshPainter.paintCountForTest = 0;
          await tester.pump(const Duration(milliseconds: 80));
          await tester.pump(const Duration(milliseconds: 120));
          expect(AmbientMeshPainter.paintCountForTest, 0);
          await tester.pump(const Duration(milliseconds: 200));
          container.read(appForegroundProvider.notifier).setForeground(true);
        }

        await expectInstantSnap(
          reduceMotion: true,
          speed: AnimationSpeed.normal,
          disableAnims: false,
          tickerEnabled: true,
          foreground: true,
          nextTrack: trackA,
        );
        await expectInstantSnap(
          reduceMotion: false,
          speed: AnimationSpeed.off,
          disableAnims: false,
          tickerEnabled: true,
          foreground: true,
          nextTrack: trackB,
        );
        await expectInstantSnap(
          reduceMotion: false,
          speed: AnimationSpeed.normal,
          disableAnims: true,
          tickerEnabled: true,
          foreground: true,
          nextTrack: trackA,
        );
        await expectInstantSnap(
          reduceMotion: false,
          speed: AnimationSpeed.normal,
          disableAnims: false,
          tickerEnabled: false,
          foreground: true,
          nextTrack: trackB,
        );
        await expectInstantSnap(
          reduceMotion: false,
          speed: AnimationSpeed.normal,
          disableAnims: false,
          tickerEnabled: true,
          foreground: false,
          nextTrack: trackA,
        );
      },
    );
  });

  group('Phase 3E: Lightweight Style Preview Selector (Mobile & Desktop)', () {
    testWidgets(
      'renders phone-frame carousel on mobile and 2-column stage showcase on desktop in TR & EN with zero text truncation or extra controllers',
      (tester) async {
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        for (final lang in AppLanguage.values) {
          for (final textScale in const [1.0, 1.3]) {
            var playbackBuilds = 0;
            final container = ProviderContainer(
              overrides: [
                libraryProvider.overrideWith(
                  () => _StubLibraryNotifier(const []),
                ),
                playbackControllerProvider.overrideWith(
                  () => _CountingPlaybackNotifier(
                    const PlaybackStateData(),
                    onBuild: () => playbackBuilds++,
                  ),
                ),
                desktopRootsProvider.overrideWith(_EmptyRootsNotifier.new),
                stringsProvider.overrideWithValue(AppStrings(lang)),
              ],
            );
            addTearDown(container.dispose);

            // Mobile AppearanceSettingsScreen at 360dp
            tester.view.physicalSize = const Size(360, 740);
            tester.view.devicePixelRatio = 1.0;
            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: MaterialApp(
                  themeAnimationDuration: Duration.zero,
                  theme: LirveloThemePalette.wada255.dark.toThemeData(),
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(textScaler: TextScaler.linear(textScale)),
                    child: child!,
                  ),
                  home: const AppearanceSettingsScreen(),
                ),
              ),
            );
            await tester.pumpAndSettle();

            expect(
              find.byKey(const Key('now_playing_style_carousel')),
              findsOneWidget,
            );
            final pickerFinder = find.byType(NowPlayingStylePicker);
            for (final ro in tester.renderObjectList<RenderParagraph>(
              find.descendant(of: pickerFinder, matching: find.byType(Text)),
            )) {
              expect(
                ro.didExceedMaxLines,
                isFalse,
                reason:
                    'Mobile style picker truncated text "${ro.text.toPlainText()}" ($lang, scale=$textScale)',
              );
            }

            final initialBuilds = playbackBuilds;
            for (final style in NowPlayingStyle.values) {
              final card = find.byKey(
                Key('now_playing_style_card_${style.name}'),
              );
              await tester.ensureVisible(card);
              await tester.tap(card);
              await tester.pumpAndSettle();
              expect(
                container.read(appSettingsProvider).nowPlayingStyle,
                style,
              );
              expect(
                find.text(AppStrings(lang).nowPlayingStyleName(style)),
                findsOneWidget,
              );
            }
            expect(playbackBuilds, initialBuilds);
            expect(tester.takeException(), isNull);

            // Desktop Settings Appearance showcase at 1280x800
            tester.view.physicalSize = const Size(1280, 800);
            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: MaterialApp(
                  themeAnimationDuration: Duration.zero,
                  theme: LirveloThemePalette.wada255.dark.toThemeDataFor(
                    Brightness.dark,
                  ),
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(textScaler: TextScaler.linear(textScale)),
                    child: child!,
                  ),
                  home: const Scaffold(body: DesktopSettings()),
                ),
              ),
            );
            await tester.pumpAndSettle();

            expect(
              find.byKey(const Key('now_playing_desktop_stage_preview')),
              findsOneWidget,
            );
            for (final ro in tester.renderObjectList<RenderParagraph>(
              find.descendant(
                of: find.byType(NowPlayingStylePicker),
                matching: find.byType(Text),
              ),
            )) {
              expect(
                ro.didExceedMaxLines,
                isFalse,
                reason:
                    'Desktop style picker truncated text "${ro.text.toPlainText()}" ($lang, scale=$textScale)',
              );
            }

            for (final style in NowPlayingStyle.values.reversed) {
              final card = find.byKey(
                Key('now_playing_style_card_${style.name}'),
              );
              await tester.ensureVisible(card);
              await tester.tap(card);
              await tester.pumpAndSettle();
              expect(
                container.read(appSettingsProvider).nowPlayingStyle,
                style,
              );
            }
            expect(playbackBuilds, initialBuilds);
            expect(tester.takeException(), isNull);
          }
        }
      },
    );
  });
}
