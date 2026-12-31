import 'dart:ui' as ui;

import 'package:lirvelo/theme/dynamic_cover_theme_service.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';

/// Calibrated translucent tint, specular border, and contrast-verified
/// foreground colors for opt-in Liquid Glass floating surfaces.
@immutable
class LirveloGlassSpec {
  const LirveloGlassSpec({
    required this.tintColor,
    required this.surfaceGradient,
    required this.specularBorderColor,
    required this.primaryFg,
    required this.secondaryFg,
    required this.accentFg,
    required this.onAccentFg,
  });

  static const double defaultSigma = 18.0;

  static const List<Color> auditBackdrops = [
    Color(0xFFFFFFFF),
    Color(0xFF000000),
    Color(0xFFFF3B30),
    Color(0xFF00C853),
    Color(0xFF2979FF),
  ];

  final Color tintColor;
  final LinearGradient surfaceGradient;
  final Color specularBorderColor;
  final Color primaryFg;
  final Color secondaryFg;
  final Color accentFg;
  final Color onAccentFg;

  static Color _ensureContrastOnAll(
    Color foreground,
    List<Color> backgrounds, {
    required double minRatio,
    required bool lighten,
  }) {
    bool passes(Color candidate) => backgrounds.every(
      (bg) => wcagContrastRatio(candidate, bg) >= minRatio,
    );
    if (passes(foreground)) return foreground;
    final hct = Hct.fromInt(foreground.toARGB32());
    var tone = hct.tone;
    while (lighten ? tone <= 100.0 : tone >= 0.0) {
      final candidate = Color(Hct.from(hct.hue, hct.chroma, tone).toInt());
      if (passes(candidate)) return candidate;
      tone += lighten ? 2.0 : -2.0;
    }
    final fallback = lighten
        ? const Color(0xFFF8FAFC)
        : const Color(0xFF0F1216);
    if (passes(fallback)) return fallback;
    return lighten ? Colors.white : Colors.black;
  }

  factory LirveloGlassSpec.resolve(
    LirveloThemeTokens tokens, {
    Color? matteSurface,
  }) {
    final lighten = !tokens.isLight;
    final rawBase = tokens.isPureBlack && !tokens.isLight
        ? const Color(0xFF06080A)
        : (matteSurface ?? tokens.surfaceColor);
    final base = tokens.isLight
        ? Color.lerp(rawBase, const Color(0xFFFCFDFD), 0.30)!
        : (tokens.isPureBlack
              ? rawBase
              : Color.lerp(rawBase, const Color(0xFF06080B), 0.55)!);
    final initialAlpha = tokens.isLight
        ? 0.64
        : (tokens.isPureBlack ? 0.56 : 0.58);
    final maxAlpha = tokens.isLight ? 0.70 : 0.62;

    var alpha = initialAlpha;
    Color tintColor = base.withValues(alpha: alpha);
    List<Color> composited = [
      for (final bg in auditBackdrops) Color.alphaBlend(tintColor, bg),
    ];

    // Raise opacity within the translucent glass band only if needed to
    // stabilize legibility over worst-case saturated/white/black backdrops.
    while (alpha < maxAlpha) {
      final primaryCheck = _ensureContrastOnAll(
        tokens.textColor,
        composited,
        minRatio: 4.5,
        lighten: lighten,
      );
      final secondaryCheck = _ensureContrastOnAll(
        tokens.subtextColor,
        composited,
        minRatio: 4.5,
        lighten: lighten,
      );
      final accentCheck = _ensureContrastOnAll(
        tokens.accentColor,
        composited,
        minRatio: 3.0,
        lighten: lighten,
      );
      if (composited.every(
            (bg) => wcagContrastRatio(primaryCheck, bg) >= 4.5,
          ) &&
          composited.every(
            (bg) => wcagContrastRatio(secondaryCheck, bg) >= 4.5,
          ) &&
          composited.every((bg) => wcagContrastRatio(accentCheck, bg) >= 3.0)) {
        break;
      }
      alpha = (alpha + 0.01).clamp(0.0, maxAlpha);
      tintColor = base.withValues(alpha: alpha);
      composited = [
        for (final bg in auditBackdrops) Color.alphaBlend(tintColor, bg),
      ];
    }

    final primaryFg = _ensureContrastOnAll(
      tokens.textColor,
      composited,
      minRatio: 4.5,
      lighten: lighten,
    );
    final secondaryFg = _ensureContrastOnAll(
      tokens.subtextColor,
      composited,
      minRatio: 4.5,
      lighten: lighten,
    );
    final accentFg = _ensureContrastOnAll(
      tokens.accentColor,
      composited,
      minRatio: 3.0,
      lighten: lighten,
    );
    final onAccentFg =
        wcagContrastRatio(const Color(0xFF0A0D12), accentFg) >=
            wcagContrastRatio(const Color(0xFFF8FAFC), accentFg)
        ? const Color(0xFF0A0D12)
        : const Color(0xFFF8FAFC);

    final topSheen = tokens.isLight
        ? const Color(0x47FFFFFF)
        : const Color(0x24FFFFFF);
    final midSheen = tokens.isLight
        ? const Color(0x14FFFFFF)
        : const Color(0x0AFFFFFF);
    final surfaceGradient = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      stops: const [0.0, 0.28, 0.68, 1.0],
      colors: [
        Color.alphaBlend(topSheen, tintColor),
        Color.alphaBlend(midSheen, tintColor),
        tintColor,
        tintColor,
      ],
    );

    final specularBase = tokens.isLight
        ? const Color(0x7AFFFFFF)
        : const Color(0x38FFFFFF);
    final specularBorderColor = Color.alphaBlend(
      specularBase,
      tokens.borderColor.withValues(alpha: tokens.isLight ? 0.55 : 0.35),
    );

    return LirveloGlassSpec(
      tintColor: tintColor,
      surfaceGradient: surfaceGradient,
      specularBorderColor: specularBorderColor,
      primaryFg: primaryFg,
      secondaryFg: secondaryFg,
      accentFg: accentFg,
      onAccentFg: onAccentFg,
    );
  }

  LirveloThemeTokens toGlassTokens(LirveloThemeTokens base) => base.copyWith(
    textColor: primaryFg,
    subtextColor: secondaryFg,
    accentColor: accentFg,
    onAccentColorOverride: onAccentFg,
    borderColor: specularBorderColor,
  );
}

/// Selective, opt-in Liquid Glass surface wrapper.
///
/// - When [enabled] is `false` or [MediaQuery.highContrastOf] is `true`,
///   renders an opaque matte surface with **zero** [BackdropFilter] nodes.
/// - When active, strictly clips low-sigma blur inside [borderRadius], uses
///   [BackdropFilter.grouped] only when [grouped] is true and a [BackdropGroup]
///   ancestor is mounted, and applies contrast-verified tint & border tokens.
class LirveloGlassSurface extends StatelessWidget {
  const LirveloGlassSurface({
    super.key,
    required this.enabled,
    required this.tokens,
    required this.child,
    this.borderRadius = BorderRadius.zero,
    this.matteColor,
    this.matteGradient,
    this.matteBorder,
    this.glassBorder,
    this.boxShadow,
    this.constraints,
    this.height,
    this.width,
    this.margin,
    this.animationDuration,
    this.grouped = false,
    this.clipKey,
    this.sigma = LirveloGlassSpec.defaultSigma,
  });

  final bool enabled;
  final LirveloThemeTokens tokens;
  final Widget child;
  final BorderRadius borderRadius;
  final Color? matteColor;
  final Gradient? matteGradient;
  final BoxBorder? matteBorder;
  final BoxBorder? glassBorder;
  final List<BoxShadow>? boxShadow;
  final BoxConstraints? constraints;
  final double? height;
  final double? width;
  final EdgeInsetsGeometry? margin;
  final Duration? animationDuration;
  final bool grouped;
  final Key? clipKey;
  final double sigma;

  @override
  Widget build(BuildContext context) {
    final activeGlass = enabled && !MediaQuery.highContrastOf(context);

    if (!activeGlass) {
      final decoration = BoxDecoration(
        color: matteColor ?? tokens.surfaceColor,
        gradient: matteGradient,
        borderRadius: borderRadius == BorderRadius.zero ? null : borderRadius,
        border: matteBorder,
        boxShadow: boxShadow,
      );
      final content = (borderRadius != BorderRadius.zero || clipKey != null)
          ? ClipRRect(key: clipKey, borderRadius: borderRadius, child: child)
          : child;
      if (animationDuration != null) {
        return AnimatedContainer(
          duration: animationDuration!,
          curve: LirveloMotionSpec.curveStandard,
          margin: margin,
          constraints: constraints,
          height: height,
          width: width,
          decoration: decoration,
          child: content,
        );
      }
      return Container(
        margin: margin,
        constraints: constraints,
        height: height,
        width: width,
        decoration: decoration,
        child: content,
      );
    }

    final spec = LirveloGlassSpec.resolve(tokens, matteSurface: matteColor);
    final glassTokens = spec.toGlassTokens(tokens);
    final themedChild = Theme(
      data: glassTokens.toThemeDataFor(
        tokens.isLight ? Brightness.light : Brightness.dark,
      ),
      child: child,
    );
    final effectiveBorder =
        glassBorder ?? Border.all(color: spec.specularBorderColor, width: 1.0);
    final filter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma);
    final useGrouped = grouped && BackdropGroup.of(context) != null;

    final painted = DecoratedBox(
      decoration: BoxDecoration(
        gradient: spec.surfaceGradient,
        borderRadius: borderRadius == BorderRadius.zero ? null : borderRadius,
        border: effectiveBorder,
      ),
      child: themedChild,
    );

    final blurred = ClipRRect(
      key: clipKey,
      borderRadius: borderRadius,
      child: useGrouped
          ? BackdropFilter.grouped(filter: filter, child: painted)
          : BackdropFilter(filter: filter, child: painted),
    );

    return Container(
      margin: margin,
      constraints: constraints,
      height: height,
      width: width,
      decoration: boxShadow == null
          ? null
          : BoxDecoration(
              borderRadius: borderRadius == BorderRadius.zero
                  ? null
                  : borderRadius,
              boxShadow: boxShadow,
            ),
      child: blurred,
    );
  }
}
