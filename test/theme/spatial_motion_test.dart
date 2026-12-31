import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/navigation/desktop_motion.dart';
import 'package:lirvelo/ui/now_playing/ambient_mesh_backdrop.dart';
import 'package:lirvelo/ui/now_playing/now_playing_scrim.dart';

void main() {
  configureLirveloOfflineFonts();
  final t = LirveloThemePalette.wada255.dark;
  test('semantic timelines honor speed and reduced motion', () {
    List<int> times(LirveloMotionSpec m) => [
      m.press,
      m.hover,
      m.playPause,
      m.tabSelection,
      m.trackTransition,
      m.panel,
      m.playerCollapse,
      m.playerExpansion,
      m.artworkAtmosphere,
      m.albumDetail,
    ].map((d) => d.inMilliseconds).toList();
    expect(times(const LirveloMotionSpec(speed: AnimationSpeed.normal)), [
      90,
      120,
      160,
      220,
      240,
      280,
      300,
      360,
      420,
      380,
    ]);
    expect(
      times(const LirveloMotionSpec(speed: AnimationSpeed.off)),
      everyElement(0),
    );
    expect(
      times(
        const LirveloMotionSpec(
          speed: AnimationSpeed.relaxed,
          reduceMotion: true,
        ),
      ),
      everyElement(lessThanOrEqualTo(180)),
    );
    expect(
      times(const LirveloMotionSpec(speed: AnimationSpeed.fast)).last,
      lessThan(380),
    );
  });
  for (final vertical in [true, false]) {
    testWidgets('interrupted reveal retains state and settles ($vertical)', (
      tester,
    ) async {
      Widget host(bool visible) => MaterialApp(
        theme: t.toThemeData(),
        home: Center(
          child: DesktopReveal(
            vertical: vertical,
            visible: visible,
            child: const SizedBox.square(dimension: 80),
          ),
        ),
      );
      double alpha() {
        final fade = find.descendant(
          of: find.byType(DesktopReveal),
          matching: find.byType(FadeTransition),
        );
        if (fade.evaluate().isNotEmpty) {
          return tester.widget<FadeTransition>(fade.first).opacity.value;
        }
        return tester
            .widget<Opacity>(
              find.descendant(
                of: find.byType(DesktopReveal),
                matching: find.byType(Opacity),
              ),
            )
            .opacity;
      }
      await tester.pumpWidget(host(false));
      await tester.pumpWidget(host(true));
      await tester.pump(const Duration(milliseconds: 110));
      final partial = alpha();
      expect(partial, inExclusiveRange(0, 1));
      await tester.pumpWidget(host(false));
      expect(alpha(), closeTo(partial, .001));
      await tester.pump(const Duration(milliseconds: 32));
      final reversing = alpha();
      expect(reversing, lessThan(partial));
      await tester.pumpWidget(host(true));
      expect(alpha(), closeTo(reversing, .001));
      await tester.pumpAndSettle();
      expect(alpha(), 1);
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pumpWidget(host(false));
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
    'mesh light tracks centered, split and compact covers across interruptions',
    (tester) async {
      final key = GlobalKey();
      final spec = AmbientMeshColorSpec.fromPalette(tokens: t, palette: null);
      Widget host(bool lyrics, double width) => MaterialApp(
        theme: t.toThemeData(),
        home: Center(
          child: SizedBox(
            width: width,
            height: 400,
            child: Stack(
              fit: StackFit.expand,
              children: [
                DesktopArtworkLight(
                  artworkKey: key,
                  lyrics: lyrics,
                  slidingPanel: true,
                  builder: (center) => AmbientMeshBackdrop(
                    spec: spec,
                    isForeground: true,
                    center: center,
                  ),
                ),
                Positioned(
                  top: 60,
                  left:
                      (lyrics && width >= 776
                          ? 28 + (width - 56 - 24) / 4
                          : width / 2) -
                      40,
                  child: SizedBox.square(key: key, dimension: 80),
                ),
              ],
            ),
          ),
        ),
      );
      Alignment anchor() =>
          (tester
                      .widget<CustomPaint>(
                        find.byKey(const Key('ambient_mesh_canvas')),
                      )
                      .painter!
                  as AmbientMeshPainter)
              .center;
      await tester.pumpWidget(host(false, 800));
      await tester.pumpAndSettle();
      expect(anchor().x, closeTo(0, .001));
      expect(anchor().y, closeTo(-.5, .001));
      await tester.pumpWidget(host(true, 800));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      expect(anchor().x, inExclusiveRange(-.48, 0));
      await tester.pumpWidget(host(true, 640));
      await tester.pumpAndSettle();
      expect(anchor().x, closeTo(0, .001));
      await tester.pumpWidget(host(true, 800));
      await tester.pumpAndSettle();
      expect(anchor().x, closeTo(-.48, .001));
      await tester.pumpWidget(host(false, 800));
      await tester.pumpAndSettle();
      expect(anchor().x, closeTo(0, .001));
      expect(tester.binding.hasScheduledFrame, isFalse);
    },
  );
}
