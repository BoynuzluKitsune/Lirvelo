import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/memory_hygiene.dart';
import 'package:lirvelo/theme/dynamic_cover_theme_service.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/now_playing/now_playing_controls.dart';
import 'package:lirvelo/ui/now_playing/now_playing_palette.dart';
import 'package:material_ui/material_ui.dart';

Future<void> writeCover(File file, Color color) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawColor(color, BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(8, 8);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  await file.writeAsBytes(bytes!.buffer.asUint8List());
  image.dispose();
  picture.dispose();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  configureLirveloOfflineFonts();
  setUp(NowPlayingPaletteService.resetForTest);
  tearDown(NowPlayingPaletteService.resetForTest);
  test(
    'both consumers share one worker, pressure rejects an old completion',
    () async {
      const key = ('sample', 1);
      final stale = Completer<NowPlayingMeshPalette?>();
      final newest = NowPlayingPaletteService.fromColor(Colors.blue);
      NowPlayingPaletteService.debugExtractorOverride = (_) => stale.future;
      final old = NowPlayingPaletteService.extract(key);
      final seed = DynamicCoverThemeService.extractSeedFromFile(
        'sample',
        revision: 1,
      );
      expect(NowPlayingPaletteService.extractionCountForTest, 1);
      handleLirveloMemoryPressure(ImageCache());
      NowPlayingPaletteService.debugExtractorOverride = (_) async => newest;
      expect(await NowPlayingPaletteService.extract(key), newest);
      stale.complete(NowPlayingPaletteService.fromColor(Colors.red));
      expect(await old, isNull);
      expect(await seed, isNull);
      expect(NowPlayingPaletteService.peekCached(key), newest);
      ArtworkThumbnail.invalidateCoverPath('sample');
      expect(NowPlayingPaletteService.peekCached(key), isNull);
    },
  );
  test('missing and corrupt covers retry, real file changes replace palette and aura', () async {
    final dir = await Directory.systemTemp.createTemp('lirvelo_light_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/cover.png');
    final key = (file.path, 1);
    expect(await NowPlayingPaletteService.extract(key), isNull);
    await file.writeAsBytes([1, 2, 3]);
    expect(await NowPlayingPaletteService.extract(key), isNull);
    final seeds = <int>[];
    for (final color in [
      Colors.black,
      Colors.white,
      Colors.grey,
      const Color(0xffff0000),
      const Color(0xff0000ff),
    ]) {
      await writeCover(file, color);
      await file.setLastModified(DateTime.utc(2025, 1, seeds.length + 1));
      final result = await NowPlayingPaletteService.extract(key);
      seeds.add(result!.seedArgb);
      expect(NowPlayingPaletteService.peekAuraImage(key), isNotNull);
      expect(
        await DynamicCoverThemeService.extractSeedFromFile(
          file.path,
          revision: 1,
        ),
        result.seedArgb,
      );
    }
    expect(seeds.take(3), everyElement(kDefaultDynamicFallbackSeed));
    expect(seeds.last, isNot(seeds[3]));
    expect(NowPlayingPaletteService.extractionCountForTest, 6);
    handleLirveloMemoryPressure(ImageCache());
    expect(NowPlayingPaletteService.peekAuraImage(key), isNull);
    expect(NowPlayingPaletteService.peekCached(key), isNull);
  });
  testWidgets(
    'production album light follows off, subtle, rich and high contrast',
    (tester) async {
      Future<RadialGradient?> render({
        bool enabled = true,
        bool glow = true,
        bool rich = false,
        bool contrast = false,
      }) async {
        final t = LirveloThemePalette.wada255.dark.copyWith(
          dynamicCoverTheme: enabled,
          reduceMotion: true,
        );
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(highContrast: contrast),
            child: Theme(
              data: t.toThemeData(),
              child: AlbumAmbientBackground(
                color: Colors.teal,
                hasGlow: glow,
                rich: rich,
              ),
            ),
          ),
        );
        final box = tester.widget<DecoratedBox>(find.byType(DecoratedBox));
        return (box.decoration as BoxDecoration).gradient as RadialGradient?;
      }

      expect(await render(enabled: false), isNull);
      expect(await render(glow: false), isNull);
      expect(await render(contrast: true), isNull);
      final subtle = (await render())!;
      final rich = (await render(rich: true))!;
      expect(rich.colors.first, isNot(subtle.colors.first));
      expect(
        rich.colors.last,
        LirveloThemePalette.wada255.dark.backgroundColor,
      );
      expect(NowPlayingPaletteService.extractionCountForTest, 0);
    },
  );
}
