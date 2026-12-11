import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/components/track_selection_badge.dart';

void main() {
  for (final speed in AnimationSpeed.values) {
    testWidgets('selection highlight follows ${speed.name} speed', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final tokens = LirveloThemePalette.wada255.dark.copyWith(
        animationSpeed: speed,
      );
      final motion = LirveloMotionSpec(speed: speed, reduceMotion: true);
      Widget badge(bool selected) => MaterialApp(
        theme: tokens.toThemeData(),
        home: TrackSelectionBadge(isSelected: selected, tokens: tokens),
      );
      await tester.pumpWidget(badge(false));
      await tester.pumpWidget(badge(true));
      Color? color() {
        final surface = find.descendant(
          of: find.byType(TrackSelectionBadge),
          matching: find.byType(Container),
        );
        return (tester.widget<Container>(surface).decoration as BoxDecoration)
            .color;
      }

      if (speed != AnimationSpeed.off) {
        await tester.pump(motion.fastFade ~/ 2);
        expect(color(), isNot(Colors.transparent));
        expect(color(), isNot(tokens.accentColor));
        await tester.pump(motion.fastFade);
      }
      expect(color(), tokens.accentColor);
    });
  }

  for (final mode in ['normal', 'reduced', 'off']) {
    testWidgets('dialog follows the $mode timeline both ways', (tester) async {
      final tokens = LirveloThemePalette.wada255.dark.copyWith(
        animationSpeed: mode == 'off'
            ? AnimationSpeed.off
            : AnimationSpeed.normal,
      );
      late BuildContext caller;
      await tester.pumpWidget(
        MaterialApp(
          theme: tokens.toThemeData(),
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: mode == 'reduced'),
            child: Builder(
              builder: (context) {
                caller = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      final duration = LirveloMotionSpec.of(caller).controlFade;
      showMotionDialog<void>(
        context: caller,
        builder: (_) => const AlertDialog(),
      );
      await tester.pump();
      final dialog = find.byType(AlertDialog);
      final route = ModalRoute.of(tester.element(dialog))! as DialogRoute<void>;
      expect(route.transitionDuration, duration);

      if (duration > Duration.zero) {
        await tester.pump(duration ~/ 2);
        expect(route.animation!.value, closeTo(0.5, 0.01));
        await tester.pump(duration ~/ 2);
      }
      expect(route.animation!.value, 1);
      Navigator.of(caller).pop();
      await tester.pump();
      if (duration > Duration.zero) {
        await tester.pump(duration ~/ 2);
        expect(route.animation!.value, closeTo(0.5, 0.01));
        await tester.pump(duration ~/ 2);
      }
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
    });

    testWidgets('toast entry, hold and exit in $mode mode', (tester) async {
      final tokens = LirveloThemePalette.wada255.dark.copyWith(
        animationSpeed: mode == 'off'
            ? AnimationSpeed.off
            : AnimationSpeed.normal,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: tokens.toThemeData(),
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: mode == 'reduced'),
            child: LirveloToast(child: const SizedBox()),
          ),
        ),
      );
      LirveloToast.show(const ToastMessage(content: Text('track')));
      await tester.pump();
      final fade = find
          .ancestor(
            of: find.text('track'),
            matching: find.byType(FadeTransition),
          )
          .first;
      double opacity() => tester.widget<FadeTransition>(fade).opacity.value;
      await tester.pump(const Duration(milliseconds: 60));
      if (mode == 'off') {
        expect(opacity(), 1);
      } else {
        expect(opacity(), inExclusiveRange(0, 1));
      }
      await tester.pump(const Duration(milliseconds: 240));
      await tester.pump(const Duration(milliseconds: 1440));
      expect(opacity(), 1);
      await tester.pump(const Duration(milliseconds: 80));
      if (mode == 'off') {
        expect(opacity(), 1);
      } else {
        expect(opacity(), inExclusiveRange(0, 1));
      }
      await tester.pump(const Duration(milliseconds: 79));
      expect(find.text('track'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.text('track'), findsNothing);
    });
  }
}
