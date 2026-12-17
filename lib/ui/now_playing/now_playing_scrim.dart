import 'dart:math' as math;

import 'package:lirvelo/theme/dynamic_cover_theme_service.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/now_playing/now_playing_palette.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';

/// Composites [overlays] in paint order over [baseCover] to evaluate exact
/// contrast under worst-case artwork (such as pure `#FFFFFF`).
Color compositeScrimOver(Color baseCover, List<Color> overlays) {
  var result = baseCover;
  for (final overlay in overlays) {
    result = Color.alphaBlend(overlay, result);
  }
  return result;
}

Color _guaranteeLightContrast(
  Color foreground,
  Color worstBackground, {
  double minRatio = 4.6,
}) {
  if (wcagContrastRatio(foreground, worstBackground) >= minRatio) {
    return foreground;
  }
  final hct = Hct.fromInt(foreground.toARGB32());
  var tone = math.max(hct.tone, 70.0);
  while (tone <= 100.0) {
    final candidate = Color(Hct.from(hct.hue, hct.chroma, tone).toInt());
    if (wcagContrastRatio(candidate, worstBackground) >= minRatio) {
      return candidate;
    }
    tone += 2.0;
  }
  return const Color(0xFFF8FAFC);
}

Color _darkToneFor(Color color, double maxTone, {double minTone = 6.0}) {
  final hct = Hct.fromInt(color.toARGB32());
  final clampedTone = hct.tone.clamp(minTone, maxTone);
  final clampedChroma = hct.chroma.clamp(0.0, 52.0);
  return Color(Hct.from(hct.hue, clampedChroma, clampedTone).toInt());
}

@immutable
class FullBleedScrimSpec {
  const FullBleedScrimSpec({
    required this.canvasColor,
    required this.topBarScrim,
    required this.midWindowScrim,
    required this.deckScrimStart,
    required this.deckScrimEnd,
    required this.lyricsScrim,
    required this.tintWash,
    required this.primaryFg,
    required this.secondaryFg,
    required this.inactiveIconFg,
    required this.accentFg,
    required this.onAccentFg,
    required this.surfaceOverlay,
    required this.elevatedSurfaceOverlay,
    required this.borderOverlay,
  });

  factory FullBleedScrimSpec.resolve(
    LirveloThemeTokens tokens,
    NowPlayingMeshPalette? palette,
  ) {
    const whiteCover = Color(0xFFFFFFFF);
    final rawTint = palette != null
        ? _darkToneFor(palette.orbPrimary, 20.0, minTone: 10.0)
        : _darkToneFor(tokens.accentColor, 20.0, minTone: 10.0);
    final tintWash = rawTint.withValues(alpha: 0.22);
    final canvasColor = palette != null
        ? _darkToneFor(palette.orbPrimary, 12.0, minTone: 7.0)
        : _darkToneFor(tokens.accentColor, 11.0, minTone: 7.0);

    const topBarScrim = Color(0xCC07090D); // ~80%
    const midWindowScrim = Color(0x1F07090D); // ~12% clear poster window
    const deckScrimStart = Color(0xDB07090D); // ~86%
    final deckScrimEnd = canvasColor;
    const lyricsScrim = Color(0xEB07090D); // ~92%

    final topWorstBg = compositeScrimOver(whiteCover, [tintWash, topBarScrim]);
    final deckWorstBg = compositeScrimOver(whiteCover, [
      tintWash,
      deckScrimStart,
    ]);
    var worstBg =
        topWorstBg.computeLuminance() >= deckWorstBg.computeLuminance()
        ? topWorstBg
        : deckWorstBg;
    if (canvasColor.computeLuminance() > worstBg.computeLuminance()) {
      worstBg = canvasColor;
    }

    final primaryFg = _guaranteeLightContrast(
      const Color(0xFFF8FAFC),
      worstBg,
      minRatio: 7.0,
    );
    final secondaryFg = _guaranteeLightContrast(
      const Color(0xFFDDE4EC),
      worstBg,
      minRatio: 5.5,
    );
    final inactiveIconFg = _guaranteeLightContrast(
      const Color(0xFFC8D2DE),
      worstBg,
      minRatio: 4.8,
    );
    final accentSource = palette?.accentCandidate ?? tokens.accentColor;
    final accentFg = _guaranteeLightContrast(
      accentSource,
      worstBg,
      minRatio: 4.8,
    );
    final onAccentFg =
        wcagContrastRatio(const Color(0xFF0A0D12), accentFg) >=
            wcagContrastRatio(const Color(0xFFF8FAFC), accentFg)
        ? const Color(0xFF0A0D12)
        : const Color(0xFFF8FAFC);

    return FullBleedScrimSpec(
      canvasColor: canvasColor,
      topBarScrim: topBarScrim,
      midWindowScrim: midWindowScrim,
      deckScrimStart: deckScrimStart,
      deckScrimEnd: deckScrimEnd,
      lyricsScrim: lyricsScrim,
      tintWash: tintWash,
      primaryFg: primaryFg,
      secondaryFg: secondaryFg,
      inactiveIconFg: inactiveIconFg,
      accentFg: accentFg,
      onAccentFg: onAccentFg,
      surfaceOverlay: const Color(0xC20C1016),
      elevatedSurfaceOverlay: const Color(0xD9151B24),
      borderOverlay: const Color(0x4DFFFFFF),
    );
  }

  final Color canvasColor;
  final Color topBarScrim;
  final Color midWindowScrim;
  final Color deckScrimStart;
  final Color deckScrimEnd;
  final Color lyricsScrim;
  final Color tintWash;
  final Color primaryFg;
  final Color secondaryFg;
  final Color inactiveIconFg;
  final Color accentFg;
  final Color onAccentFg;
  final Color surfaceOverlay;
  final Color elevatedSurfaceOverlay;
  final Color borderOverlay;

  LirveloThemeTokens toOverlayTokens(LirveloThemeTokens base) => base.copyWith(
    isLight: false,
    backgroundColor: canvasColor,
    surfaceColor: surfaceOverlay,
    elevatedSurfaceColor: elevatedSurfaceOverlay,
    accentColor: accentFg,
    onAccentColorOverride: onAccentFg,
    textColor: primaryFg,
    subtextColor: secondaryFg,
    borderColor: borderOverlay,
  );
}

@immutable
class AmbientMeshColorSpec {
  static const topBarScrim = Color(0xB806080D);
  const AmbientMeshColorSpec({
    required this.deepBase,
    required this.orbPrimary,
    required this.orbSecondary,
    required this.orbTertiary,
    required this.tintWash,
    required this.veil,
    required this.cardSurface,
    required this.cardSurfaceTop,
    required this.rimColor,
    required this.ambientGlowColor,
    required this.primaryFg,
    required this.secondaryFg,
    required this.inactiveIconFg,
    required this.accentFg,
    required this.onAccentFg,
    required this.borderOverlay,
  });

  factory AmbientMeshColorSpec.fromPalette({
    required LirveloThemeTokens tokens,
    required NowPlayingMeshPalette? palette,
    Color? fallbackSpotColor,
    bool desktop = false,
  }) {
    final effectivePalette =
        palette ??
        NowPlayingPaletteService.fromColor(
          fallbackSpotColor ?? tokens.accentColor,
          isChromatic: fallbackSpotColor != null,
        );

    final deepBase = _darkToneFor(
      effectivePalette.deepBase,
      desktop ? 19.0 : 10.0,
      minTone: desktop ? 15.0 : 5.0,
    );
    final orbPrimary = _darkToneFor(
      effectivePalette.orbPrimary,
      desktop ? 43.0 : 24.0,
      minTone: desktop ? 39.0 : 12.0,
    );
    final orbSecondary = _darkToneFor(
      effectivePalette.orbSecondary,
      desktop ? 38.0 : 21.0,
      minTone: desktop ? 34.0 : 10.0,
    );
    final orbTertiary = _darkToneFor(
      effectivePalette.orbTertiary,
      desktop ? 33.0 : 19.0,
      minTone: desktop ? 29.0 : 9.0,
    );
    final tintWash = orbPrimary.withValues(alpha: 0.22);
    const veil = Color(0xB806080D);
    const cardSurface = Color(0x99080B11);
    final cardSurfaceTop = Color.alphaBlend(
      orbPrimary.withValues(alpha: 0.22),
      const Color(0x8F121722),
    );
    const rimColor = Color(0x22FFFFFF); // crisp ~13.5% luminous rim
    final ambientGlowColor = effectivePalette.dominantGlow != Colors.transparent
        ? effectivePalette.dominantGlow
        : effectivePalette.accentCandidate;

    final worstWhiteAura = compositeScrimOver(deepBase, [
      const Color(0x80FFFFFF),
      tintWash,
      veil,
    ]);
    final candidates = [
      Color.alphaBlend(veil, Colors.white),
      Color.alphaBlend(veil, deepBase),
      Color.alphaBlend(veil, orbPrimary),
      Color.alphaBlend(veil, orbSecondary),
      Color.alphaBlend(veil, orbTertiary),
      worstWhiteAura,
    ];
    final worstBg = candidates.reduce(
      (a, b) => a.computeLuminance() >= b.computeLuminance() ? a : b,
    );

    final primaryFg = _guaranteeLightContrast(
      const Color(0xFFF6F8FB),
      worstBg,
      minRatio: 7.0,
    );
    final secondaryFg = _guaranteeLightContrast(
      const Color(0xFFD9E1EB),
      worstBg,
      minRatio: 5.5,
    );
    final inactiveIconFg = _guaranteeLightContrast(
      const Color(0xFFC4CEDB),
      worstBg,
      minRatio: 4.8,
    );
    final accentFg = _guaranteeLightContrast(
      effectivePalette.accentCandidate,
      worstBg,
      minRatio: 4.8,
    );
    final onAccentFg =
        wcagContrastRatio(const Color(0xFF090C11), accentFg) >=
            wcagContrastRatio(const Color(0xFFF8FAFC), accentFg)
        ? const Color(0xFF090C11)
        : const Color(0xFFF8FAFC);

    return AmbientMeshColorSpec(
      deepBase: deepBase,
      orbPrimary: orbPrimary,
      orbSecondary: orbSecondary,
      orbTertiary: orbTertiary,
      tintWash: tintWash,
      veil: veil,
      cardSurface: cardSurface,
      cardSurfaceTop: cardSurfaceTop,
      rimColor: rimColor,
      ambientGlowColor: ambientGlowColor,
      primaryFg: primaryFg,
      secondaryFg: secondaryFg,
      inactiveIconFg: inactiveIconFg,
      accentFg: accentFg,
      onAccentFg: onAccentFg,
      borderOverlay: const Color(0x30FFFFFF),
    );
  }

  final Color deepBase;
  final Color orbPrimary;
  final Color orbSecondary;
  final Color orbTertiary;
  final Color tintWash;
  final Color veil;
  final Color cardSurface;
  final Color cardSurfaceTop;
  final Color rimColor;
  final Color ambientGlowColor;
  final Color primaryFg;
  final Color secondaryFg;
  final Color inactiveIconFg;
  final Color accentFg;
  final Color onAccentFg;
  final Color borderOverlay;

  static AmbientMeshColorSpec lerp(
    AmbientMeshColorSpec a,
    AmbientMeshColorSpec b,
    double t,
  ) {
    return AmbientMeshColorSpec(
      deepBase: Color.lerp(a.deepBase, b.deepBase, t)!,
      orbPrimary: Color.lerp(a.orbPrimary, b.orbPrimary, t)!,
      orbSecondary: Color.lerp(a.orbSecondary, b.orbSecondary, t)!,
      orbTertiary: Color.lerp(a.orbTertiary, b.orbTertiary, t)!,
      tintWash: Color.lerp(a.tintWash, b.tintWash, t)!,
      veil: Color.lerp(a.veil, b.veil, t)!,
      cardSurface: Color.lerp(a.cardSurface, b.cardSurface, t)!,
      cardSurfaceTop: Color.lerp(a.cardSurfaceTop, b.cardSurfaceTop, t)!,
      rimColor: Color.lerp(a.rimColor, b.rimColor, t)!,
      ambientGlowColor: Color.lerp(a.ambientGlowColor, b.ambientGlowColor, t)!,
      primaryFg: Color.lerp(a.primaryFg, b.primaryFg, t)!,
      secondaryFg: Color.lerp(a.secondaryFg, b.secondaryFg, t)!,
      inactiveIconFg: Color.lerp(a.inactiveIconFg, b.inactiveIconFg, t)!,
      accentFg: Color.lerp(a.accentFg, b.accentFg, t)!,
      onAccentFg: Color.lerp(a.onAccentFg, b.onAccentFg, t)!,
      borderOverlay: Color.lerp(a.borderOverlay, b.borderOverlay, t)!,
    );
  }

  LirveloThemeTokens toOverlayTokens(LirveloThemeTokens base) => base.copyWith(
    isLight: false,
    backgroundColor: deepBase,
    surfaceColor: cardSurface,
    elevatedSurfaceColor: const Color(0x8C121720),
    accentColor: accentFg,
    onAccentColorOverride: onAccentFg,
    textColor: primaryFg,
    subtextColor: secondaryFg,
    borderColor: borderOverlay,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AmbientMeshColorSpec &&
          other.deepBase == deepBase &&
          other.orbPrimary == orbPrimary &&
          other.orbSecondary == orbSecondary &&
          other.orbTertiary == orbTertiary &&
          other.tintWash == tintWash &&
          other.veil == veil &&
          other.cardSurface == cardSurface &&
          other.cardSurfaceTop == cardSurfaceTop &&
          other.rimColor == rimColor &&
          other.ambientGlowColor == ambientGlowColor &&
          other.primaryFg == primaryFg &&
          other.secondaryFg == secondaryFg &&
          other.inactiveIconFg == inactiveIconFg &&
          other.accentFg == accentFg &&
          other.onAccentFg == onAccentFg &&
          other.borderOverlay == borderOverlay;

  @override
  int get hashCode => Object.hash(
    deepBase,
    orbPrimary,
    orbSecondary,
    orbTertiary,
    tintWash,
    veil,
    cardSurface,
    cardSurfaceTop,
    rimColor,
    ambientGlowColor,
    primaryFg,
    secondaryFg,
    inactiveIconFg,
    accentFg,
    onAccentFg,
    borderOverlay,
  );
}
