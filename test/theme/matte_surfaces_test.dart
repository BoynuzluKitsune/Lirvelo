import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:material_ui/material_ui.dart';

double ratio(Color fg, Color bg) {
  final a = Color.alphaBlend(fg, bg).computeLuminance() + 0.05;
  final b = bg.computeLuminance() + 0.05;
  return math.max(a / b, b / a);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  configureLirveloOfflineFonts();
  test('matte roles across all Wada light, dark and AMOLED variants', () {
    expect(LirveloThemePalette.all, hasLength(10));
    double text = 21, focus = 21;
    for (final p in LirveloThemePalette.all) {
      for (final raw in [p.light, p.dark, p.dark.copyWith(isPureBlack: true)]) {
        final t = raw.applyPureBlackIfNeeded();
        final theme = raw.toThemeData();
        final c = theme.colorScheme;
        expect(raw.toThemeDataFor(c.brightness).colorScheme, c, reason: p.id);
        expect(theme.scaffoldBackgroundColor, t.backgroundColor);
        if (raw.isPureBlack) expect(theme.canvasColor, Colors.black);
        expect(c.surfaceContainerLowest, t.backgroundColor);
        expect(c.surfaceContainer, t.surfaceColor);
        expect(c.surfaceContainerHigh, t.elevatedSurfaceColor);
        expect(c.outlineVariant, t.borderColor);
        expect(c.primary, t.accentColor);
        expect(
          c.primaryContainer,
          Color.alphaBlend(
            t.accentColor.withValues(alpha: 0.22),
            t.surfaceColor,
          ),
        );
        expect(
          t.interactiveSurface,
          Color.alphaBlend(
            t.accentColor.withValues(alpha: 0.16),
            t.surfaceColor,
          ),
        );
        for (final bg in [
          c.surfaceContainerLowest,
          c.surfaceContainerLow,
          c.surface,
          c.surfaceContainerHigh,
          c.surfaceContainerHighest,
          t.interactiveSurface,
          t.selectedSurface,
        ]) {
          focus = math.min(focus, ratio(t.focusOn(bg), bg));
          text = math.min(text, ratio(t.foregroundOn(bg), bg));
        }
        for (final (fg, bg) in [
          (c.onPrimary, c.primary),
          (c.onSecondary, c.secondary),
          (c.onTertiary, c.tertiary),
          (c.onPrimaryContainer, c.primaryContainer),
          (c.onSecondaryContainer, c.secondaryContainer),
          (c.onTertiaryContainer, c.tertiaryContainer),
          (c.onError, c.error),
          (c.error, c.surface),
          (c.onErrorContainer, c.errorContainer),
          (c.onInverseSurface, c.inverseSurface),
          (c.inversePrimary, c.inverseSurface),
          (c.onSurface, c.surface),
          (c.onSurfaceVariant, c.surface),
        ]) {
          text = math.min(text, ratio(fg, bg));
        }
        expect(ratio(c.outline, c.surface), greaterThanOrEqualTo(3));
      }
    }
    debugPrint('MATTE text=$text focus=$focus');
    expect(text, greaterThanOrEqualTo(4.5));
    expect(focus, greaterThanOrEqualTo(3));
  });
  test('derived roles follow copyWith, corners and lerp endpoints', () {
    final a = LirveloThemePalette.wada255.light;
    final b = LirveloThemePalette.wada331.dark;
    for (final (radius, style) in [
      (4.0, LirveloCornerStyle.sharp),
      (12.0, LirveloCornerStyle.soft),
      (20.0, LirveloCornerStyle.rounded),
    ]) {
      final t = a.copyWith(cornerRadius: radius);
      expect(t.cornerStyle, style);
      expect(t.selectedSurface, a.selectedSurface);
      expect(t.packId, a.packId);
    }
    for (final (x, t) in [(0.0, a), (1.0, b)]) {
      final result = a.lerp(b, x);
      expect(result.selectedSurface.toARGB32(), t.selectedSurface.toARGB32());
      expect(result.packId, t.packId);
      expect(result.radiusMd, t.radiusMd);
    }
  });
}
