import 'package:lirvelo/ui/now_playing/now_playing_palette.dart';

import 'dart:math' as math;

import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';

export 'package:lirvelo/ui/now_playing/now_playing_palette.dart'
    show extractSeedColorFromRgba, kDefaultDynamicFallbackSeed;

/// Computes the WCAG 2.1 contrast ratio between [a] and [b] (range `1.0` to `21.0`).
double wcagContrastRatio(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  final bright = math.max(l1, l2);
  final dark = math.min(l1, l2);
  return (bright + 0.05) / (dark + 0.05);
}

Color _ensureContrast(Color fg, Color bg, {double minRatio = 4.5}) {
  if (wcagContrastRatio(fg, bg) >= minRatio) {
    return fg;
  }

  final bgIsDark = bg.computeLuminance() < 0.5;
  final hct = Hct.fromInt(fg.toARGB32());
  final targetTone = bgIsDark ? 100.0 : 0.0;
  var tone = hct.tone;

  for (var step = 0; step < 50; step++) {
    tone = bgIsDark ? math.min(100.0, tone + 2.0) : math.max(0.0, tone - 2.0);
    final candidate = Color(Hct.from(hct.hue, hct.chroma, tone).toInt());
    if (wcagContrastRatio(candidate, bg) >= minRatio) {
      return candidate;
    }
    if ((bgIsDark && tone >= targetTone) || (!bgIsDark && tone <= targetTone)) {
      break;
    }
  }

  final fallback = bgIsDark ? Colors.white : Colors.black;
  return wcagContrastRatio(fallback, bg) >= wcagContrastRatio(fg, bg)
      ? fallback
      : fg;
}

/// Derives a cover-adaptive [LirveloThemeTokens] from [seedArgb] while preserving
/// all non-color user preferences on [base].
LirveloThemeTokens applyDynamicSeedToTokens({
  required LirveloThemeTokens base,
  required int seedArgb,
}) {
  final sourceHct = Hct.fromInt(seedArgb);
  final isDark = !base.isLight;
  final DynamicScheme scheme = sourceHct.chroma < 10.0
      ? SchemeNeutral(
          sourceColorHct: sourceHct,
          isDark: isDark,
          contrastLevel: 0.0,
        )
      : SchemeTonalSpot(
          sourceColorHct: sourceHct,
          isDark: isDark,
          contrastLevel: 0.0,
        );

  final bgColor = Color(scheme.surface);
  final surfaceColor = Color(scheme.surfaceContainerLow);
  final elevatedSurfaceColor = Color(scheme.surfaceContainerHigh);
  final accentColor = Color(scheme.primary);
  final secondaryAccentColor = Color(scheme.secondary);
  final tertiaryAccentColor = Color(scheme.tertiary);
  final borderColor = Color(scheme.outlineVariant);

  final textOnBg = _ensureContrast(Color(scheme.onSurface), bgColor);
  final textColor = _ensureContrast(textOnBg, surfaceColor);
  final subtextColor = _ensureContrast(
    Color(scheme.onSurfaceVariant),
    surfaceColor,
  );
  final onAccentColor = _ensureContrast(Color(scheme.onPrimary), accentColor);

  return base.copyWith(
    backgroundColor: bgColor,
    surfaceColor: surfaceColor,
    elevatedSurfaceColor: elevatedSurfaceColor,
    accentColor: accentColor,
    secondaryAccentColor: secondaryAccentColor,
    tertiaryAccentColor: tertiaryAccentColor,
    paletteSwatches: [bgColor, surfaceColor, accentColor, secondaryAccentColor],
    onAccentColorOverride: onAccentColor,
    textColor: textColor,
    subtextColor: subtextColor,
    borderColor: borderColor,
    dynamicSeedArgb: seedArgb,
  );
}

/// Extracts and caches HCT seed colors from album cover image files.
class DynamicCoverThemeService {
  DynamicCoverThemeService._();

  static void clearCache() => NowPlayingPaletteService.clearCache();

  static Future<int?> extractSeedFromFile(
    String? coverPath, {
    Object? revision,
  }) async {
    final path = coverPath?.trim();
    if (path == null || path.isEmpty) return null;
    return (await NowPlayingPaletteService.extract((path, revision)))?.seedArgb;
  }
}
