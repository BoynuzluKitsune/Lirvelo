import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/main.dart';
import 'package:material_ui/material_ui.dart';

class _SystemTextScaler extends TextScaler {
  const _SystemTextScaler();

  @override
  double scale(double fontSize) => fontSize * (fontSize < 20 ? 1.5 : 1.2);

  @override
  double get textScaleFactor => 1.5;
}

void main() {
  testWidgets('combines nonlinear system scaling, app scaling, and a cap', (
    tester,
  ) async {
    late TextScaler scaler;
    Future<void> pumpWithMultiplier(double multiplier) => tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(textScaler: _SystemTextScaler()),
        child: AppTextScaling(
          multiplier: multiplier,
          child: Builder(
            builder: (context) {
              scaler = MediaQuery.textScalerOf(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    await pumpWithMultiplier(1.2);
    expect(scaler.scale(12), closeTo(21.6, 0.0001));
    expect(scaler.scale(24), closeTo(34.56, 0.0001));
    await pumpWithMultiplier(1.5);
    expect(scaler.scale(12), 24);
    expect(scaler.scale(24), closeTo(43.2, 0.0001));
  });
}
