import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/motion_bottom_sheet.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final mode in ['normal', 'reduced', 'off']) {
    testWidgets('sheet follows header and list drags ($mode)', (tester) async {
      const header = Key('header');
      const list = Key('list');
      final observer = _PopObserver();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: LirveloThemePalette.wada255.dark
              .copyWith(
                animationSpeed: mode == 'off'
                    ? AnimationSpeed.off
                    : AnimationSpeed.normal,
              )
              .toThemeData(),
          navigatorObservers: [observer],
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(disableAnimations: mode == 'reduced'),
            child: child!,
          ),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showMotionBottomSheet<void>(
                context: context,
                builder: (_) => SizedBox(
                  height: 280,
                  child: Column(
                    children: [
                      const SizedBox(
                        key: header,
                        width: 160,
                        height: 48,
                        child: ColoredBox(color: Colors.transparent),
                      ),
                      Expanded(
                        child: ListView.builder(
                          key: list,
                          controller: scroll,
                          itemExtent: 48,
                          itemCount: 30,
                          itemBuilder: (_, index) => Text('$index'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      Future<void> open() async {
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
      }

      await open();
      final original = tester.getTopLeft(find.byKey(header));
      var drag = await tester.startGesture(
        tester.getCenter(find.byKey(header)),
      );
      await drag.moveBy(const Offset(0, 36));
      await tester.pump();
      expect(
        tester.getTopLeft(find.byKey(header)).dy,
        greaterThan(original.dy),
      );
      await tester.pump(const Duration(milliseconds: 250));
      await drag.up();
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byKey(header)), original);

      scroll.jumpTo(220);
      await tester.pump();
      await tester.drag(find.byKey(list), const Offset(0, 80));
      await tester.pumpAndSettle();
      expect(scroll.offset, lessThan(220));
      expect(tester.getTopLeft(find.byKey(header)), original);

      scroll.jumpTo(0);
      await tester.pump();
      drag = await tester.startGesture(tester.getCenter(find.byKey(list)));
      await drag.moveBy(const Offset(0, 30));
      await drag.moveBy(const Offset(0, 115));
      await tester.pump();
      expect(
        tester.getTopLeft(find.byKey(header)).dy,
        greaterThan(original.dy + 90),
      );
      await drag.up();
      await tester.pumpAndSettle();
      expect(observer.pops, 1);
      expect(find.byKey(header), findsNothing);

      await open();
      await tester.drag(find.byKey(header), const Offset(0, 180));
      await tester.pumpAndSettle();
      expect(observer.pops, 2);
      expect(find.text('Open'), findsOneWidget);
    });
  }
}

class _PopObserver extends NavigatorObserver {
  int pops = 0;

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => pops++;
}
