import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';

/// Neutral editorial slate fallback for grayscale, sepia, or ultra-low-chroma covers.
const int kDefaultDynamicFallbackSeed = 0xFF6E7175;

/// Extracts a single dominant, UI-suitable ARGB seed color from raw RGBA8888 bytes.
///
/// Designed as a pure top-level function so it can run inside `Isolate.run`.
Future<int> extractSeedColorFromRgba(Uint8List rgbaBytes) async {
  if (rgbaBytes.length < 4) {
    return kDefaultDynamicFallbackSeed;
  }

  final pixels = <int>[];
  final limit = rgbaBytes.length - 3;
  for (var i = 0; i < limit; i += 4) {
    final a = rgbaBytes[i + 3];
    if (a < 16) continue;
    final r = rgbaBytes[i];
    final g = rgbaBytes[i + 1];
    final b = rgbaBytes[i + 2];
    pixels.add((a << 24) | (r << 16) | (g << 8) | b);
  }

  if (pixels.isEmpty) {
    return kDefaultDynamicFallbackSeed;
  }

  final quantized = await QuantizerCelebi().quantize(pixels, 128);
  final scored = Score.score(
    quantized.colorToCount,
    desired: 1,
    fallbackColorARGB: kDefaultDynamicFallbackSeed,
  );
  final top = scored.isNotEmpty ? scored.first : kDefaultDynamicFallbackSeed;
  if (Hct.fromInt(top).chroma < 10.0) {
    return kDefaultDynamicFallbackSeed;
  }
  return top;
}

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

  static const int _maxCacheEntries = 64;
  static final LinkedHashMap<String, int> _seedCache =
      LinkedHashMap<String, int>();

  static void clearCache() => _seedCache.clear();

  static Future<int?> extractSeedFromFile(String? coverPath) async {
    if (coverPath == null || coverPath.trim().isEmpty) {
      return null;
    }

    try {
      final file = File(coverPath);
      final stat = await file.stat();
      if (stat.type == FileSystemEntityType.notFound || stat.size <= 0) {
        return null;
      }

      final cacheKey =
          '$coverPath|${stat.modified.millisecondsSinceEpoch}|${stat.size}';
      final cached = _seedCache.remove(cacheKey);
      if (cached != null) {
        _seedCache[cacheKey] = cached;
        return cached;
      }

      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) {
        return null;
      }

      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 64,
        targetHeight: 64,
      );
      final frame = await codec.getNextFrame();
      ByteData? rgbaData;
      try {
        rgbaData = await frame.image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
      } finally {
        frame.image.dispose();
        codec.dispose();
      }

      if (rgbaData == null || rgbaData.lengthInBytes < 4) {
        return null;
      }

      final rgbaBytes = rgbaData.buffer.asUint8List(
        rgbaData.offsetInBytes,
        rgbaData.lengthInBytes,
      );
      final seed = await Isolate.run(() => extractSeedColorFromRgba(rgbaBytes));

      if (_seedCache.length >= _maxCacheEntries) {
        _seedCache.remove(_seedCache.keys.first);
      }
      _seedCache[cacheKey] = seed;
      return seed;
    } catch (_) {
      return null;
    }
  }
}
