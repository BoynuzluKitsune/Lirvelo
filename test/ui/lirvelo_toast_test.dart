import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';

void main() {
  testWidgets('toast is a replacing, expiring live region in the portal', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => LirveloToast(child: child!),
        home: const Scaffold(),
      ),
    );
    expect(find.byType(OverlayPortal), findsOneWidget);

    LirveloToast.show(const ToastMessage(content: Text('First')));
    await tester.pump();
    expect(find.text('First'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text('First'),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Semantics && widget.properties.liveRegion == true,
        ),
      ),
      findsOneWidget,
    );

    await tester.pump(const Duration(seconds: 1));
    LirveloToast.show(const ToastMessage(content: Text('Second')));
    await tester.pump();
    expect(find.text('First'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Second'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.text('Second'), findsNothing);
  });
}
