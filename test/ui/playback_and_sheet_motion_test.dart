import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/motion_bottom_sheet.dart';
import 'package:lirvelo/ui/components/playback_motion.dart';
import 'package:lirvelo/ui/components/waveform_seekbar.dart';
import 'package:lirvelo/ui/now_playing/now_playing_screen.dart';

void main() {
  final tokens = LirveloThemeTokens.defaultFallback;

  testWidgets('press and favorite settle from interrupted scales', (
    tester,
  ) async {
    Widget controls(bool playing, bool favorite, {bool reduced = false}) =>
        MaterialApp(
          theme: tokens.copyWith(reduceMotion: reduced).toThemeData(),
          themeAnimationDuration: Duration.zero,
          home: Scaffold(
            body: Row(
              children: [
                PlaybackMotion(
                  key: const Key('play'),
                  child: IconButton(
                    onPressed: () {},
                    icon: PlayPauseIcon(playing: playing, color: Colors.red),
                  ),
                ),
                PlaybackMotion(
                  key: const Key('like'),
                  favorite: favorite,
                  child: const SizedBox.square(dimension: 48),
                ),
              ],
            ),
          ),
        );
    double scale(String key) => tester
        .widget<Transform>(
          find
              .descendant(
                of: find.byKey(Key(key)),
                matching: find.byType(Transform),
              )
              .first,
        )
        .transform
        .entry(0, 0);
    await tester.pumpWidget(controls(false, false));
    final touch = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('play'))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 45));
    expect(scale('play'), inExclusiveRange(.94, 1));
    await tester.pump(const Duration(milliseconds: 45));
    expect(scale('play'), .94);
    await touch.up();
    await tester.pumpWidget(controls(true, true));
    await tester.pump(const Duration(milliseconds: 60));
    expect(scale('play'), greaterThan(.94));
    final pop = scale('like');
    expect(pop, inExclusiveRange(1, 1.14));
    await tester.pumpWidget(controls(false, false));
    expect(scale('like'), closeTo(pop, .001));
    await tester.pump(const Duration(milliseconds: 160));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    expect(scale('play'), 1);
    expect(scale('like'), 1);
    await tester.pumpWidget(controls(true, true, reduced: true));
    final reducedTouch = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('play'))),
    );
    await tester.pump(const Duration(milliseconds: 80));
    expect(scale('play'), 1);
    expect(scale('like'), 1);
    await reducedTouch.up();
  });

  testWidgets('waveform drag previews immediately and commits once', (
    tester,
  ) async {
    final seeks = <double>[];
    Widget seekbar(double position) => MaterialApp(
      theme: tokens.toThemeData(),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 400,
            child: WaveformSeekbar(
              progress: position,
              style: ProgressBarStyle.waveform,
              isPlaying: false,
              tokens: tokens,
              onSeek: seeks.add,
            ),
          ),
        ),
      ),
    );
    double preview() =>
        (tester
                    .widget<CustomPaint>(
                      find.byKey(const Key('seekbar_waveform_paint')),
                    )
                    .painter!
                as WaveformPainter)
            .progress;
    await tester.pumpWidget(seekbar(.2));
    final bar = tester.getRect(find.byType(WaveformSeekbar));
    final drag = await tester.startGesture(
      Offset(bar.left + 40, bar.center.dy),
    );
    await drag.moveBy(const Offset(80, 0));
    await drag.moveTo(Offset(bar.left + 280, bar.center.dy));
    await tester.pump();
    expect(preview(), closeTo(.7, .001));
    await tester.pumpWidget(seekbar(.3));
    expect(preview(), closeTo(.7, .001));
    expect(seeks, isEmpty);
    await drag.up();
    expect(seeks.single, closeTo(.7, .001));
  });

  testWidgets('ambient color retargets at the current interpolated color', (
    tester,
  ) async {
    const red = Color(0xffff0000),
        green = Color(0xff00ff00),
        blue = Color(0xff0000ff);
    Widget glow(Color color) => MaterialApp(
      theme: tokens.copyWith(dynamicCoverTheme: true).toThemeData(),
      home: AlbumAmbientBackground(color: color, hasGlow: true),
    );
    Color color() =>
        (tester
                    .widget<DecoratedBox>(
                      find.descendant(
                        of: find.byType(AlbumAmbientBackground),
                        matching: find.byType(DecoratedBox),
                      ),
                    )
                    .decoration
                as BoxDecoration)
            .gradient!
            .colors
            .first;
    await tester.pumpWidget(glow(red));
    final initial = color();
    await tester.pumpWidget(glow(green));
    await tester.pump(const Duration(milliseconds: 200));
    final mixed = color();
    expect(mixed, isNot(initial));
    await tester.pumpWidget(glow(blue));
    expect(color(), mixed);
    await tester.pump(const Duration(milliseconds: 200));
    expect(color().b, greaterThan(mixed.b));
  });

  for (final reduced in [false, true]) {
    testWidgets('sheet uses calibrated timing (reduce motion $reduced)', (
      tester,
    ) async {
      late ModalBottomSheetRoute<void> route;
      await tester.pumpWidget(
        MaterialApp(
          theme: tokens.copyWith(reduceMotion: reduced).toThemeData(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showMotionBottomSheet<void>(
                  context: context,
                  builder: (context) {
                    route =
                        ModalRoute.of(context)! as ModalBottomSheetRoute<void>;
                    return const SizedBox(height: 200, child: Text('Sheet'));
                  },
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pump();
      final duration = Duration(milliseconds: reduced ? 180 : 360);
      expect(route.transitionDuration, duration);
      expect(route.reverseTransitionDuration, duration);
      if (!reduced) {
        expect(route.sheetAnimationStyle!.curve, LirveloMotionSpec.curveEnter);
      }
      await tester.pump(const Duration(milliseconds: 50));
      final top = tester.getTopLeft(find.text('Sheet')).dy;
      await tester.pump(const Duration(milliseconds: 80));
      if (reduced) {
        expect(tester.getTopLeft(find.text('Sheet')).dy, top);
      } else {
        expect(tester.getTopLeft(find.text('Sheet')).dy, lessThan(top));
      }
      await tester.pump(duration);
    });
  }
}
