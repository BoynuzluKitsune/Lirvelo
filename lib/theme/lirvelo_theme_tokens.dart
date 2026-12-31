import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/dynamic_cover_theme_service.dart';

enum LirveloType {
  pageTitle,
  currentTrack,
  rowTitle,
  metadata,
  playerLabel,
  timestamp,
  activeLyrics,
  inactiveLyrics,
}

enum ProgressBarStyle {
  thinLine,
  waveform,
  squiggly,
  segmented,
  analogRuler;

  static ProgressBarStyle decode(Object? raw) {
    if (raw is ProgressBarStyle) return raw;
    if (raw is int && raw >= 0 && raw < values.length) return values[raw];
    if (raw is String) {
      final normalized = raw.trim();
      for (final value in values) {
        if (value.name == normalized) return value;
      }
      if (normalized == 'ruler') return ProgressBarStyle.analogRuler;
    }
    return ProgressBarStyle.thinLine;
  }
}

enum LirveloCornerStyle { sharp, soft, rounded }

enum AnimationSpeed { fast, normal, relaxed, off }

/// Motion policy for timelines, spatial effects, and gesture-driven controllers.
class LirveloMotionSpec {
  const LirveloMotionSpec({required this.speed, this.reduceMotion = false});

  factory LirveloMotionSpec.of(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    final platformReduced =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.reduceMotionOf(context);
    return LirveloMotionSpec(
      speed: tokens.animationSpeed,
      reduceMotion: tokens.reduceMotion || platformReduced,
    );
  }

  final AnimationSpeed speed;
  final bool reduceMotion;

  /// Controllers apply this policy explicitly, including the reduced dissolve.
  static const animationBehavior = AnimationBehavior.preserve;
  static const curveStandard = Cubic(0.20, 0.00, 0.00, 1.00);
  static const curveEnter = Cubic(0.16, 1.00, 0.30, 1.00);

  /// For exiting timelines. Gesture releases use a spring.
  static const curveExit = Cubic(0.40, 0.00, 1.00, 1.00);
  static const flickThreshold = 1.5;
  static const projectionTime = 0.18;

  bool get spatialMotionEnabled => speed != AnimationSpeed.off && !reduceMotion;

  double get _scale => switch (speed) {
    AnimationSpeed.fast => 0.72,
    AnimationSpeed.normal => 1.0,
    AnimationSpeed.relaxed => 1.35,
    AnimationSpeed.off => 0.0,
  };

  Duration get durationInstant => const Duration(milliseconds: 100) * _scale;
  Duration get durationFast => const Duration(milliseconds: 160) * _scale;
  Duration get durationControl => const Duration(milliseconds: 200) * _scale;
  Duration get durationContent => const Duration(milliseconds: 280) * _scale;
  Duration get durationContainer => const Duration(milliseconds: 360) * _scale;
  Duration get durationAmbient => const Duration(milliseconds: 650) * _scale;
  // Semantic timelines share the user speed and reduced-motion policy.
  Duration _timeline(int ms) => fadeDuration(Duration(milliseconds: ms) * _scale);
  Duration get press => _timeline(90);
  Duration get hover => _timeline(120);
  Duration get playPause => fastFade;
  Duration get tabSelection => _timeline(220);
  Duration get trackTransition => _timeline(240);
  Duration get panel => fadeDuration(durationContent);
  Duration get playerCollapse => _timeline(300);
  Duration get playerExpansion => fadeDuration(durationContainer);
  Duration get artworkAtmosphere => _timeline(420);
  Duration get albumDetail => _timeline(380);

  Duration get staggerMicro => spatialMotionEnabled
      ? const Duration(milliseconds: 16) * _scale
      : Duration.zero;
  Duration get staggerContent => spatialMotionEnabled
      ? const Duration(milliseconds: 32) * _scale
      : Duration.zero;

  /// Pass a speed-scaled timeline duration, such as [durationContent].
  Duration reducedDissolve(Duration scaledDuration) {
    if (speed == AnimationSpeed.off) return Duration.zero;
    const cap = Duration(milliseconds: 180);
    return scaledDuration > cap ? cap : scaledDuration;
  }

  Duration fadeDuration(Duration scaledDuration) =>
      reduceMotion ? reducedDissolve(scaledDuration) : scaledDuration;

  Duration get fastFade => fadeDuration(durationFast);
  Duration get controlFade => fadeDuration(durationControl);

  AnimationStyle get dialogStyle => AnimationStyle(
    duration: controlFade,
    reverseDuration: controlFade,
    curve: curveEnter,
    reverseCurve: curveExit,
  );

  ChipAnimationStyle get chipStyle {
    final style = AnimationStyle(duration: fastFade, reverseDuration: fastFade);
    final drawer = spatialMotionEnabled ? style : AnimationStyle.noAnimation;
    return ChipAnimationStyle(
      selectAnimation: style,
      enableAnimation: style,
      avatarDrawerAnimation: drawer,
      deleteDrawerAnimation: drawer,
    );
  }

  SpringDescription? _spring(double stiffness, double ratio) {
    if (!spatialMotionEnabled) return null;
    final s = _scale;
    return SpringDescription.withDampingRatio(
      mass: 1.0,
      stiffness: stiffness / (s * s),
      ratio: ratio,
    );
  }

  SpringDescription? get springControl => _spring(520, 0.90);
  SpringDescription? get springInteractive => _spring(320, 0.88);
  SpringDescription? get springContainer => _spring(260, 0.90);
  SpringDescription? get springDismiss => _spring(340, 0.98);

  /// For standalone opacity and scrim effects outside the player host.
  SpringDescription? get springEffects => _spring(900, 1.00);

  /// Resolves a release using its measured velocity in progress units per second.
  static double resolvePlayerTarget(double progress, double velocity) {
    if (velocity.abs() >= flickThreshold) return velocity > 0 ? 1 : 0;
    return progress + velocity * projectionTime >= 0.5 ? 1 : 0;
  }
}

/// Reusable tabular figures font feature for timers, durations, bitrates, and lyric timestamps.
const List<ui.FontFeature> kTabularFigures = [ui.FontFeature.tabularFigures()];

/// Bundled local font families (used as zero-latency defaults & offline fallbacks).
const String kHeadingFontFamily = 'Plus Jakarta Sans';
const String kBodyFontFamily = 'Inter';

/// Multi-script fallback chain preserving crisp Turkish diacritics (ğ, ü, ş, ı, İ, ö, ç)
/// and CJK/Japanese glyphs across all themes even when completely offline.
const List<String> kLirveloFontFallback = [
  'Plus Jakarta Sans',
  'Inter',
  'Noto Sans',
  'Noto Sans CJK JP',
  'Roboto',
  'sans-serif',
];

bool get _isFlutterTestEnv {
  try {
    return Platform.environment.containsKey('FLUTTER_TEST');
  } catch (_) {
    return false;
  }
}

/// Ensures bundled fonts (`Plus Jakarta Sans` & `Inter`) never trigger
/// runtime `fonts.gstatic.com` network calls on cold start.
void configureLirveloOfflineFonts() {
  GoogleFonts.config.allowRuntimeFetching = false;
}

/// Resolves a curated font family into a [TextStyle] with bundled & multi-script fallbacks.
/// Never throws when offline or inside Flutter widget/unit tests.
TextStyle resolveLirveloFont(String family, {TextStyle? base}) {
  var weight = base?.fontWeight ?? FontWeight.w400;
  if (family == kHeadingFontFamily && weight.value < 600) {
    family = kBodyFontFamily;
  }
  final (low, high) = switch (family) {
    'Space Grotesk' => (300, 700),
    'IBM Plex Sans' => (100, 700),
    'Newsreader' || 'Manrope' => (200, 800),
    'Outfit' || 'Fraunces' => (100, 900),
    'DM Sans' => (100, 1000),
    'Playfair Display' => (400, 900),
    'Lora' => (400, 700),
    kBodyFontFamily => (400, 600),
    kHeadingFontFamily => (600, 700),
    _ => (0, 0),
  };
  final variable =
      high != 0 && family != kBodyFontFamily && family != kHeadingFontFamily;
  if (high != 0) {
    weight = FontWeight(weight.value.clamp(low, high));
  }
  final seed = (base ?? const TextStyle()).copyWith(
    fontFamilyFallback: kLirveloFontFallback,
    fontWeight: weight,
    fontVariations: variable
        ? [ui.FontVariation.weight(weight.value.toDouble())]
        : null,
  );
  if (family == kHeadingFontFamily || family == kBodyFontFamily) {
    return seed.copyWith(fontFamily: family);
  }
  if (_isFlutterTestEnv || !GoogleFonts.config.allowRuntimeFetching) {
    return seed.copyWith(fontFamily: family);
  }
  try {
    final resolved = GoogleFonts.getFont(family, textStyle: seed);
    unawaited(
      GoogleFonts.pendingFonts([resolved]).catchError((Object _) => <void>[]),
    );
    return resolved.copyWith(
      fontFamilyFallback: [
        ...?resolved.fontFamilyFallback,
        ...kLirveloFontFallback,
      ],
    );
  } catch (_) {
    return seed.copyWith(fontFamily: family);
  }
}

/// A dual-mode curated 4-color Sanzo Wada palette (*A Dictionary of Color Combinations*, 1933–34)
/// providing handcrafted Dark and Light editorial token sets with bespoke typography.
class LirveloThemePalette {
  const LirveloThemePalette({
    required this.id,
    required this.wadaNumber,
    required this.paletteSwatches,
    required this.displayFontFamily,
    required this.bodyFontFamily,
    required this.dark,
    required this.light,
  });

  final String id;
  final String wadaNumber;
  final List<Color> paletteSwatches;
  final String displayFontFamily;
  final String bodyFontFamily;
  final LirveloThemeTokens dark;
  final LirveloThemeTokens light;

  String get fontPairingLabel => displayFontFamily == bodyFontFamily
      ? displayFontFamily
      : '$displayFontFamily + $bodyFontFamily';

  /// Default dark token set (kept as convenience alias for call sites).
  LirveloThemeTokens get tokens => dark;

  LirveloThemeTokens forBrightness(Brightness brightness) =>
      brightness == Brightness.light ? light : dark;

  /// 1. No. 255 — Kuro & Asagi (Default)
  static const wada255 = LirveloThemePalette(
    id: 'wada_255',
    wadaNumber: 'No. 255',
    paletteSwatches: [
      Color(0xFF0B0C0E),
      Color(0xFF78C7C7),
      Color(0xFFC2B038),
      Color(0xFFB85A14),
    ],
    displayFontFamily: 'Plus Jakarta Sans',
    bodyFontFamily: 'Plus Jakarta Sans',
    dark: LirveloThemeTokens(
      packId: 'wada_255',
      wadaNumber: 'No. 255',
      backgroundColor: Color(0xFF0B0C0E),
      surfaceColor: Color(0xFF121518),
      elevatedSurfaceColor: Color(0xFF1A1E23),
      accentColor: Color(0xFF78C7C7),
      secondaryAccentColor: Color(0xFFC2B038),
      tertiaryAccentColor: Color(0xFFB85A14),
      paletteSwatches: [
        Color(0xFF0B0C0E),
        Color(0xFF78C7C7),
        Color(0xFFC2B038),
        Color(0xFFB85A14),
      ],
      onAccentColorOverride: Color(0xFF0B0C0E),
      textColor: Color(0xFFF2F5F5),
      subtextColor: Color(0xFF8FA3A3),
      borderColor: Color(0xFF242B30),
      displayFontFamily: 'Plus Jakarta Sans',
      bodyFontFamily: 'Plus Jakarta Sans',
      cornerRadius: 16.0,
      isLight: false,
    ),
    light: LirveloThemeTokens(
      packId: 'wada_255',
      wadaNumber: 'No. 255',
      backgroundColor: Color(0xFFF3F6F5),
      surfaceColor: Color(0xFFE7EEED),
      elevatedSurfaceColor: Color(0xFFFFFFFF),
      accentColor: Color(0xFF1F7A7A),
      secondaryAccentColor: Color(0xFF8A7918),
      tertiaryAccentColor: Color(0xFFB85A14),
      paletteSwatches: [
        Color(0xFF0B0C0E),
        Color(0xFF78C7C7),
        Color(0xFFC2B038),
        Color(0xFFB85A14),
      ],
      onAccentColorOverride: Color(0xFFFFFFFF),
      textColor: Color(0xFF12181A),
      subtextColor: Color(0xFF4F6366),
      borderColor: Color(0xFFCFDAD8),
      displayFontFamily: 'Plus Jakarta Sans',
      bodyFontFamily: 'Plus Jakarta Sans',
      cornerRadius: 16.0,
      isLight: true,
    ),
  );

  /// 2. No. 340 — Taisho Avant-Garde
  static const wada340 = LirveloThemePalette(
    id: 'wada_340',
    wadaNumber: 'No. 340',
    paletteSwatches: [
      Color(0xFF0B0C0E),
      Color(0xFF1EA67E),
      Color(0xFFE8451E),
      Color(0xFFB0B8B6),
    ],
    displayFontFamily: 'Space Grotesk',
    bodyFontFamily: 'Inter',
    dark: LirveloThemeTokens(
      packId: 'wada_340',
      wadaNumber: 'No. 340',
      backgroundColor: Color(0xFF0B0C0E),
      surfaceColor: Color(0xFF121615),
      elevatedSurfaceColor: Color(0xFF1A201E),
      accentColor: Color(0xFF1EA67E),
      secondaryAccentColor: Color(0xFFE8451E),
      tertiaryAccentColor: Color(0xFFB0B8B6),
      paletteSwatches: [
        Color(0xFF0B0C0E),
        Color(0xFF1EA67E),
        Color(0xFFE8451E),
        Color(0xFFB0B8B6),
      ],
      onAccentColorOverride: Color(0xFF061611),
      textColor: Color(0xFFF3F6F5),
      subtextColor: Color(0xFF9AA6A3),
      borderColor: Color(0xFF252E2B),
      displayFontFamily: 'Space Grotesk',
      bodyFontFamily: 'Inter',
      cornerRadius: 12.0,
      isLight: false,
    ),
    light: LirveloThemeTokens(
      packId: 'wada_340',
      wadaNumber: 'No. 340',
      backgroundColor: Color(0xFFF4F5F3),
      surfaceColor: Color(0xFFE8ECE9),
      elevatedSurfaceColor: Color(0xFFFFFFFF),
      accentColor: Color(0xFF137A5B),
      secondaryAccentColor: Color(0xFFC83412),
      tertiaryAccentColor: Color(0xFF5E6B68),
      paletteSwatches: [
        Color(0xFF0B0C0E),
        Color(0xFF1EA67E),
        Color(0xFFE8451E),
        Color(0xFFB0B8B6),
      ],
      onAccentColorOverride: Color(0xFFFFFFFF),
      textColor: Color(0xFF111615),
      subtextColor: Color(0xFF4E5C58),
      borderColor: Color(0xFFD0D8D4),
      displayFontFamily: 'Space Grotesk',
      bodyFontFamily: 'Inter',
      cornerRadius: 12.0,
      isLight: true,
    ),
  );

  /// 3. No. 303 — Showa Studio
  static const wada303 = LirveloThemePalette(
    id: 'wada_303',
    wadaNumber: 'No. 303',
    paletteSwatches: [
      Color(0xFF171C16),
      Color(0xFFE8451E),
      Color(0xFFEEE098),
      Color(0xFFB0B8B6),
    ],
    displayFontFamily: 'IBM Plex Sans',
    bodyFontFamily: 'IBM Plex Sans',
    dark: LirveloThemeTokens(
      packId: 'wada_303',
      wadaNumber: 'No. 303',
      backgroundColor: Color(0xFF171C16),
      surfaceColor: Color(0xFF1F261E),
      elevatedSurfaceColor: Color(0xFF283127),
      accentColor: Color(0xFFE8451E),
      secondaryAccentColor: Color(0xFFEEE098),
      tertiaryAccentColor: Color(0xFFB0B8B6),
      paletteSwatches: [
        Color(0xFF171C16),
        Color(0xFFE8451E),
        Color(0xFFEEE098),
        Color(0xFFB0B8B6),
      ],
      onAccentColorOverride: Color(0xFF0B0C0E),
      textColor: Color(0xFFF5F3E8),
      subtextColor: Color(0xFFA7B0A4),
      borderColor: Color(0xFF333E31),
      displayFontFamily: 'IBM Plex Sans',
      bodyFontFamily: 'IBM Plex Sans',
      cornerRadius: 10.0,
      isLight: false,
    ),
    light: LirveloThemeTokens(
      packId: 'wada_303',
      wadaNumber: 'No. 303',
      backgroundColor: Color(0xFFF4F2E8),
      surfaceColor: Color(0xFFE9E6D8),
      elevatedSurfaceColor: Color(0xFFFCFBF6),
      accentColor: Color(0xFFC73614),
      secondaryAccentColor: Color(0xFF8C7A1F),
      tertiaryAccentColor: Color(0xFF546152),
      paletteSwatches: [
        Color(0xFF171C16),
        Color(0xFFE8451E),
        Color(0xFFEEE098),
        Color(0xFFB0B8B6),
      ],
      onAccentColorOverride: Color(0xFFFFFFFF),
      textColor: Color(0xFF181E17),
      subtextColor: Color(0xFF556153),
      borderColor: Color(0xFFD4D0BE),
      displayFontFamily: 'IBM Plex Sans',
      bodyFontFamily: 'IBM Plex Sans',
      cornerRadius: 10.0,
      isLight: true,
    ),
  );

  /// 4. No. 288 — Kenpou Vinyl
  static const wada288 = LirveloThemePalette(
    id: 'wada_288',
    wadaNumber: 'No. 288',
    paletteSwatches: [
      Color(0xFF0B0C0E),
      Color(0xFFF59614),
      Color(0xFF5E2F42),
      Color(0xFF4A3316),
    ],
    displayFontFamily: 'Newsreader',
    bodyFontFamily: 'Inter',
    dark: LirveloThemeTokens(
      packId: 'wada_288',
      wadaNumber: 'No. 288',
      backgroundColor: Color(0xFF0B0C0E),
      surfaceColor: Color(0xFF16120E),
      elevatedSurfaceColor: Color(0xFF211A14),
      accentColor: Color(0xFFF59614),
      secondaryAccentColor: Color(0xFF5E2F42),
      tertiaryAccentColor: Color(0xFF4A3316),
      paletteSwatches: [
        Color(0xFF0B0C0E),
        Color(0xFFF59614),
        Color(0xFF5E2F42),
        Color(0xFF4A3316),
      ],
      onAccentColorOverride: Color(0xFF0B0C0E),
      textColor: Color(0xFFFAF3E8),
      subtextColor: Color(0xFFB5A08B),
      borderColor: Color(0xFF33271D),
      displayFontFamily: 'Newsreader',
      bodyFontFamily: 'Inter',
      cornerRadius: 16.0,
      isLight: false,
    ),
    light: LirveloThemeTokens(
      packId: 'wada_288',
      wadaNumber: 'No. 288',
      backgroundColor: Color(0xFFF7F1E8),
      surfaceColor: Color(0xFFECE2D4),
      elevatedSurfaceColor: Color(0xFFFDF9F4),
      accentColor: Color(0xFFC26B00),
      secondaryAccentColor: Color(0xFF6B344B),
      tertiaryAccentColor: Color(0xFF4A3316),
      paletteSwatches: [
        Color(0xFF0B0C0E),
        Color(0xFFF59614),
        Color(0xFF5E2F42),
        Color(0xFF4A3316),
      ],
      onAccentColorOverride: Color(0xFF120B04),
      textColor: Color(0xFF1F1711),
      subtextColor: Color(0xFF665344),
      borderColor: Color(0xFFDACBB9),
      displayFontFamily: 'Newsreader',
      bodyFontFamily: 'Inter',
      cornerRadius: 16.0,
      isLight: true,
    ),
  );

  /// 5. No. 331 — Kachi Indigo
  static const wada331 = LirveloThemePalette(
    id: 'wada_331',
    wadaNumber: 'No. 331',
    paletteSwatches: [
      Color(0xFF10102A),
      Color(0xFFC9265B),
      Color(0xFF8E5EB8),
      Color(0xFF3B248C),
    ],
    displayFontFamily: 'Outfit',
    bodyFontFamily: 'Outfit',
    dark: LirveloThemeTokens(
      packId: 'wada_331',
      wadaNumber: 'No. 331',
      backgroundColor: Color(0xFF10102A),
      surfaceColor: Color(0xFF171738),
      elevatedSurfaceColor: Color(0xFF21204C),
      accentColor: Color(0xFFC9265B),
      secondaryAccentColor: Color(0xFF8E5EB8),
      tertiaryAccentColor: Color(0xFF3B248C),
      paletteSwatches: [
        Color(0xFF10102A),
        Color(0xFFC9265B),
        Color(0xFF8E5EB8),
        Color(0xFF3B248C),
      ],
      onAccentColorOverride: Color(0xFFFFFFFF),
      textColor: Color(0xFFF4F1FA),
      subtextColor: Color(0xFFA7A1C4),
      borderColor: Color(0xFF2E2D63),
      displayFontFamily: 'Outfit',
      bodyFontFamily: 'Outfit',
      cornerRadius: 18.0,
      isLight: false,
    ),
    light: LirveloThemeTokens(
      packId: 'wada_331',
      wadaNumber: 'No. 331',
      backgroundColor: Color(0xFFF3F1F9),
      surfaceColor: Color(0xFFE7E3F3),
      elevatedSurfaceColor: Color(0xFFFCFBFF),
      accentColor: Color(0xFFB51D4F),
      secondaryAccentColor: Color(0xFF5E3894),
      tertiaryAccentColor: Color(0xFF3B248C),
      paletteSwatches: [
        Color(0xFF10102A),
        Color(0xFFC9265B),
        Color(0xFF8E5EB8),
        Color(0xFF3B248C),
      ],
      onAccentColorOverride: Color(0xFFFFFFFF),
      textColor: Color(0xFF161430),
      subtextColor: Color(0xFF585278),
      borderColor: Color(0xFFD1CAE4),
      displayFontFamily: 'Outfit',
      bodyFontFamily: 'Outfit',
      cornerRadius: 18.0,
      isLight: true,
    ),
  );

  /// 6. No. 271 — Tetsu Jade
  static const wada271 = LirveloThemePalette(
    id: 'wada_271',
    wadaNumber: 'No. 271',
    paletteSwatches: [
      Color(0xFF101E1B),
      Color(0xFF8CC7A1),
      Color(0xFF1E7E84),
      Color(0xFFB81D4E),
    ],
    displayFontFamily: 'DM Sans',
    bodyFontFamily: 'DM Sans',
    dark: LirveloThemeTokens(
      packId: 'wada_271',
      wadaNumber: 'No. 271',
      backgroundColor: Color(0xFF101E1B),
      surfaceColor: Color(0xFF162925),
      elevatedSurfaceColor: Color(0xFF1E3631),
      accentColor: Color(0xFF8CC7A1),
      secondaryAccentColor: Color(0xFF1E7E84),
      tertiaryAccentColor: Color(0xFFB81D4E),
      paletteSwatches: [
        Color(0xFF101E1B),
        Color(0xFF8CC7A1),
        Color(0xFF1E7E84),
        Color(0xFFB81D4E),
      ],
      onAccentColorOverride: Color(0xFF0B1714),
      textColor: Color(0xFFEDF6F2),
      subtextColor: Color(0xFF8FAEA5),
      borderColor: Color(0xFF28453F),
      displayFontFamily: 'DM Sans',
      bodyFontFamily: 'DM Sans',
      cornerRadius: 16.0,
      isLight: false,
    ),
    light: LirveloThemeTokens(
      packId: 'wada_271',
      wadaNumber: 'No. 271',
      backgroundColor: Color(0xFFEFF6F3),
      surfaceColor: Color(0xFFE1EDE8),
      elevatedSurfaceColor: Color(0xFFFAFDFA),
      accentColor: Color(0xFF186B70),
      secondaryAccentColor: Color(0xFF2E7A52),
      tertiaryAccentColor: Color(0xFFA81845),
      paletteSwatches: [
        Color(0xFF101E1B),
        Color(0xFF8CC7A1),
        Color(0xFF1E7E84),
        Color(0xFFB81D4E),
      ],
      onAccentColorOverride: Color(0xFFFFFFFF),
      textColor: Color(0xFF11221E),
      subtextColor: Color(0xFF4B665E),
      borderColor: Color(0xFFC6DAD2),
      displayFontFamily: 'DM Sans',
      bodyFontFamily: 'DM Sans',
      cornerRadius: 16.0,
      isLight: true,
    ),
  );

  /// 7. No. 329 — Kakitsubata Dusk
  static const wada329 = LirveloThemePalette(
    id: 'wada_329',
    wadaNumber: 'No. 329',
    paletteSwatches: [
      Color(0xFF1A2226),
      Color(0xFFF2B84B),
      Color(0xFFB5A3B8),
      Color(0xFF3D1236),
    ],
    displayFontFamily: 'Fraunces',
    bodyFontFamily: 'Inter',
    dark: LirveloThemeTokens(
      packId: 'wada_329',
      wadaNumber: 'No. 329',
      backgroundColor: Color(0xFF1A2226),
      surfaceColor: Color(0xFF222C31),
      elevatedSurfaceColor: Color(0xFF2C383E),
      accentColor: Color(0xFFF2B84B),
      secondaryAccentColor: Color(0xFFB5A3B8),
      tertiaryAccentColor: Color(0xFF3D1236),
      paletteSwatches: [
        Color(0xFF1A2226),
        Color(0xFFF2B84B),
        Color(0xFFB5A3B8),
        Color(0xFF3D1236),
      ],
      onAccentColorOverride: Color(0xFF161B1E),
      textColor: Color(0xFFF6F2F7),
      subtextColor: Color(0xFFA8A2AD),
      borderColor: Color(0xFF3B4950),
      displayFontFamily: 'Fraunces',
      bodyFontFamily: 'Inter',
      cornerRadius: 18.0,
      isLight: false,
    ),
    light: LirveloThemeTokens(
      packId: 'wada_329',
      wadaNumber: 'No. 329',
      backgroundColor: Color(0xFFF4F1F5),
      surfaceColor: Color(0xFFE9E3EC),
      elevatedSurfaceColor: Color(0xFFFCF9FD),
      accentColor: Color(0xFF7D266F),
      secondaryAccentColor: Color(0xFFB07B14),
      tertiaryAccentColor: Color(0xFF3D1236),
      paletteSwatches: [
        Color(0xFF1A2226),
        Color(0xFFF2B84B),
        Color(0xFFB5A3B8),
        Color(0xFF3D1236),
      ],
      onAccentColorOverride: Color(0xFFFFFFFF),
      textColor: Color(0xFF1B2126),
      subtextColor: Color(0xFF5B5663),
      borderColor: Color(0xFFD4CBD8),
      displayFontFamily: 'Fraunces',
      bodyFontFamily: 'Inter',
      cornerRadius: 18.0,
      isLight: true,
    ),
  );

  /// 8. No. 263 — Kuriume Ceramic
  static const wada263 = LirveloThemePalette(
    id: 'wada_263',
    wadaNumber: 'No. 263',
    paletteSwatches: [
      Color(0xFF1A2226),
      Color(0xFFE0A672),
      Color(0xFFB0DAC8),
      Color(0xFFA63A14),
    ],
    displayFontFamily: 'Manrope',
    bodyFontFamily: 'Manrope',
    dark: LirveloThemeTokens(
      packId: 'wada_263',
      wadaNumber: 'No. 263',
      backgroundColor: Color(0xFF1A2226),
      surfaceColor: Color(0xFF232B2F),
      elevatedSurfaceColor: Color(0xFF2E373C),
      accentColor: Color(0xFFE0A672),
      secondaryAccentColor: Color(0xFFB0DAC8),
      tertiaryAccentColor: Color(0xFFA63A14),
      paletteSwatches: [
        Color(0xFF1A2226),
        Color(0xFFE0A672),
        Color(0xFFB0DAC8),
        Color(0xFFA63A14),
      ],
      onAccentColorOverride: Color(0xFF161B1E),
      textColor: Color(0xFFF6F1EC),
      subtextColor: Color(0xFFABA49D),
      borderColor: Color(0xFF3E484D),
      displayFontFamily: 'Manrope',
      bodyFontFamily: 'Manrope',
      cornerRadius: 14.0,
      isLight: false,
    ),
    light: LirveloThemeTokens(
      packId: 'wada_263',
      wadaNumber: 'No. 263',
      backgroundColor: Color(0xFFF5F0EB),
      surfaceColor: Color(0xFFEAE1D8),
      elevatedSurfaceColor: Color(0xFFFDFBF8),
      accentColor: Color(0xFFA63A14),
      secondaryAccentColor: Color(0xFF2B7A63),
      tertiaryAccentColor: Color(0xFF784925),
      paletteSwatches: [
        Color(0xFF1A2226),
        Color(0xFFE0A672),
        Color(0xFFB0DAC8),
        Color(0xFFA63A14),
      ],
      onAccentColorOverride: Color(0xFFFFFFFF),
      textColor: Color(0xFF1E2428),
      subtextColor: Color(0xFF5E5750),
      borderColor: Color(0xFFD7CCC1),
      displayFontFamily: 'Manrope',
      bodyFontFamily: 'Manrope',
      cornerRadius: 14.0,
      isLight: true,
    ),
  );

  /// 9. No. 348 — Haishoku Finale
  static const wada348 = LirveloThemePalette(
    id: 'wada_348',
    wadaNumber: 'No. 348',
    paletteSwatches: [
      Color(0xFF171C16),
      Color(0xFFC4C18E),
      Color(0xFF2E5929),
      Color(0xFF3D1236),
    ],
    displayFontFamily: 'Playfair Display',
    bodyFontFamily: 'Inter',
    dark: LirveloThemeTokens(
      packId: 'wada_348',
      wadaNumber: 'No. 348',
      backgroundColor: Color(0xFF171C16),
      surfaceColor: Color(0xFF1F261E),
      elevatedSurfaceColor: Color(0xFF293228),
      accentColor: Color(0xFFC4C18E),
      secondaryAccentColor: Color(0xFF2E5929),
      tertiaryAccentColor: Color(0xFF3D1236),
      paletteSwatches: [
        Color(0xFF171C16),
        Color(0xFFC4C18E),
        Color(0xFF2E5929),
        Color(0xFF3D1236),
      ],
      onAccentColorOverride: Color(0xFF141813),
      textColor: Color(0xFFF4F3E9),
      subtextColor: Color(0xFFA7AA96),
      borderColor: Color(0xFF364234),
      displayFontFamily: 'Playfair Display',
      bodyFontFamily: 'Inter',
      cornerRadius: 16.0,
      isLight: false,
    ),
    light: LirveloThemeTokens(
      packId: 'wada_348',
      wadaNumber: 'No. 348',
      backgroundColor: Color(0xFFF3F2E9),
      surfaceColor: Color(0xFFE7E5D7),
      elevatedSurfaceColor: Color(0xFFFAF9F3),
      accentColor: Color(0xFF2E5929),
      secondaryAccentColor: Color(0xFF632158),
      tertiaryAccentColor: Color(0xFF6E6A3A),
      paletteSwatches: [
        Color(0xFF171C16),
        Color(0xFFC4C18E),
        Color(0xFF2E5929),
        Color(0xFF3D1236),
      ],
      onAccentColorOverride: Color(0xFFFFFFFF),
      textColor: Color(0xFF191E18),
      subtextColor: Color(0xFF585C4E),
      borderColor: Color(0xFFD2D0BE),
      displayFontFamily: 'Playfair Display',
      bodyFontFamily: 'Inter',
      cornerRadius: 16.0,
      isLight: true,
    ),
  );

  /// 10. No. 343 — Shiracha Editorial
  static const wada343 = LirveloThemePalette(
    id: 'wada_343',
    wadaNumber: 'No. 343',
    paletteSwatches: [
      Color(0xFFEFE8D4),
      Color(0xFF133F66),
      Color(0xFFA63A14),
      Color(0xFF524E2E),
    ],
    displayFontFamily: 'Lora',
    bodyFontFamily: 'IBM Plex Sans',
    dark: LirveloThemeTokens(
      packId: 'wada_343',
      wadaNumber: 'No. 343',
      backgroundColor: Color(0xFF14181C),
      surfaceColor: Color(0xFF1C2229),
      elevatedSurfaceColor: Color(0xFF252E38),
      accentColor: Color(0xFFE29A67),
      secondaryAccentColor: Color(0xFF6CA6D9),
      tertiaryAccentColor: Color(0xFFC4BE8B),
      paletteSwatches: [
        Color(0xFFEFE8D4),
        Color(0xFF133F66),
        Color(0xFFA63A14),
        Color(0xFF524E2E),
      ],
      onAccentColorOverride: Color(0xFF14181C),
      textColor: Color(0xFFF3EFE2),
      subtextColor: Color(0xFFA5A190),
      borderColor: Color(0xFF313C47),
      displayFontFamily: 'Lora',
      bodyFontFamily: 'IBM Plex Sans',
      cornerRadius: 14.0,
      isLight: false,
    ),
    light: LirveloThemeTokens(
      packId: 'wada_343',
      wadaNumber: 'No. 343',
      backgroundColor: Color(0xFFEFE8D4),
      surfaceColor: Color(0xFFE5DCBF),
      elevatedSurfaceColor: Color(0xFFFAF6EA),
      accentColor: Color(0xFF133F66),
      secondaryAccentColor: Color(0xFFA63A14),
      tertiaryAccentColor: Color(0xFF524E2E),
      paletteSwatches: [
        Color(0xFFEFE8D4),
        Color(0xFF133F66),
        Color(0xFFA63A14),
        Color(0xFF524E2E),
      ],
      onAccentColorOverride: Color(0xFFFAF6EA),
      textColor: Color(0xFF1D2326),
      subtextColor: Color(0xFF524E2E),
      borderColor: Color(0xFFD1C6A8),
      displayFontFamily: 'Lora',
      bodyFontFamily: 'IBM Plex Sans',
      cornerRadius: 14.0,
      isLight: true,
    ),
  );

  static const List<LirveloThemePalette> all = [
    wada255,
    wada340,
    wada303,
    wada288,
    wada331,
    wada271,
    wada329,
    wada263,
    wada348,
    wada343,
  ];

  /// Safely resolves a palette by ID; migrates any removed legacy theme IDs
  /// (e.g. `glacier`, `obsidian`, `midnight_oled`, etc.) cleanly to [wada255].
  static LirveloThemePalette findById(String? id) {
    if (id == null || id.isEmpty) return wada255;
    for (final p in all) {
      if (p.id == id) return p;
    }
    return wada255;
  }
}

class LirveloThemeTokens extends ThemeExtension<LirveloThemeTokens> {
  const LirveloThemeTokens({
    required this.packId,
    required this.wadaNumber,
    required this.backgroundColor,
    required this.surfaceColor,
    required this.elevatedSurfaceColor,
    required this.accentColor,
    required this.secondaryAccentColor,
    required this.tertiaryAccentColor,
    required this.paletteSwatches,
    required this.textColor,
    required this.subtextColor,
    required this.borderColor,
    required this.displayFontFamily,
    required this.bodyFontFamily,
    required this.cornerRadius,
    required this.isLight,
    this.onAccentColorOverride,
    this.themeMode = ThemeMode.system,
    this.progressBarStyle = ProgressBarStyle.thinLine,
    this.useDynamicCoverGlow = true,
    this.showFormatBadges = false,
    this.showTrackDuration = true,
    this.compactListMode = false,
    this.showAlphabetScroller = true,
    this.startupTab = 1,
    this.reduceMotion = false,
    this.animationSpeed = AnimationSpeed.normal,
    this.dynamicCoverTheme = false,
    this.dynamicSeedArgb,
    this.isPureBlack = false,
    this.useLiquidGlass = false,
  });

  final String packId;
  final String wadaNumber;
  final Color backgroundColor;
  final Color surfaceColor;
  final Color elevatedSurfaceColor;
  final Color accentColor;
  final Color secondaryAccentColor;
  final Color tertiaryAccentColor;
  final List<Color> paletteSwatches;
  final Color? onAccentColorOverride;
  final Color textColor;
  final Color subtextColor;
  final Color borderColor;
  final String displayFontFamily;
  final String bodyFontFamily;
  final double cornerRadius;
  final bool isLight;

  final ThemeMode themeMode;
  final ProgressBarStyle progressBarStyle;
  final bool useDynamicCoverGlow;
  final bool showFormatBadges;
  final bool showTrackDuration;
  final bool compactListMode;
  final bool showAlphabetScroller;
  final int startupTab; // 0 = Library, 1 = Playlists (Home), 2 = Files
  final bool reduceMotion;
  final AnimationSpeed animationSpeed;
  final bool dynamicCoverTheme;
  final int? dynamicSeedArgb;
  final bool isPureBlack;
  final bool useLiquidGlass;

  double get listDensityHeight => compactListMode ? 52.0 : 64.0;
  bool get isDark => !isLight;

  bool get _motionOff => reduceMotion || animationSpeed == AnimationSpeed.off;

  Duration _motion(int fast, int normal, int relaxed) {
    if (_motionOff) return Duration.zero;
    return Duration(
      milliseconds: switch (animationSpeed) {
        AnimationSpeed.fast => fast,
        AnimationSpeed.relaxed => relaxed,
        _ => normal,
      },
    );
  }

  Duration get motionFast => _motion(98, 150, 203);
  Duration get motionMedium => _motion(156, 240, 324);
  Duration get motionSlow => _motion(208, 320, 432);
  Curve get motionCurve => const Cubic(0.22, 1.0, 0.36, 1.0);
  static final spatialOpenSpring = SpringDescription.withDampingRatio(
    mass: 1.0,
    stiffness: 380.0,
    ratio: 0.80,
  );
  static final spatialDismissSpring = SpringDescription.withDampingRatio(
    mass: 1.0,
    stiffness: 500.0,
    ratio: 1.0,
  );
  static final effectsSpring = SpringDescription.withDampingRatio(
    mass: 1.0,
    stiffness: 1600.0,
    ratio: 1.0,
  );

  AnimationStyle get sheetAnimationStyle => AnimationStyle(
    duration: motionMedium,
    reverseDuration: motionFast,
    curve: motionCurve,
  );

  String get fontPairingLabel => displayFontFamily == bodyFontFamily
      ? displayFontFamily
      : '$displayFontFamily + $bodyFontFamily';

  static const double space4 = 4;
  static const double space8 = 8;
  static const double space12 = 12;
  static const double space16 = 16;
  static const double space24 = 24;
  static const double space32 = 32;

  // backgroundColor, surfaceColor and elevatedSurfaceColor are the canvas,
  // embedded navigation and floating planes. borderColor is decorative only.
  Color _tint(Color tint, double opacity) =>
      Color.alphaBlend(tint.withValues(alpha: opacity), surfaceColor);

  /// A localized pool of light. Never recolor the underlying matte canvas.
  RadialGradient? artworkLight(
    BuildContext context, {
    required Color base,
    required double strength,
    required Alignment center,
    Color? source,
    double radius = 1.05,
  }) {
    if (!dynamicCoverTheme ||
        MediaQuery.highContrastOf(context) ||
        (source == null && dynamicSeedArgb == null)) {
      return null;
    }
    final seed = HSVColor.fromColor(source ?? Color(dynamicSeedArgb!));
    final neutral = seed.saturation < .10 || seed.value < .08;
    final hue = neutral ? HSVColor.fromColor(accentColor).hue : seed.hue;
    final light = HSVColor.fromAHSV(
      1,
      hue,
      neutral ? .22 : seed.saturation.clamp(.38, .68),
      isLight ? .54 : .86,
    ).toColor();
    Color stop(Color color, double amount) {
      final bg = Color.alphaBlend(color.withValues(alpha: amount), base);
      return wcagContrastRatio(textColor, bg) >= 4.5 &&
              wcagContrastRatio(subtextColor, bg) >= 4.5
          ? bg
          : base;
    }

    final peak = stop(light, strength);
    return RadialGradient(
      center: center,
      radius: radius,
      colors: [
        peak,
        stop(Color.lerp(light, secondaryAccentColor, .28)!, strength * .52),
        base,
      ],
      stops: const [0, .42, 1],
    );
  }

  Duration atmosphereDuration(BuildContext context) {
    final motion = LirveloMotionSpec.of(context);
    return dynamicCoverTheme &&
            motion.spatialMotionEnabled &&
            !MediaQuery.highContrastOf(context)
        ? motion.artworkAtmosphere
        : Duration.zero;
  }

  Color get interactiveSurface => _tint(accentColor, 0.16);
  Color get selectedSurface => _tint(accentColor, 0.22);

  /// Pass the final opaque surface, including any selection or hover tint.
  Color foregroundOn(
    Color background, {
    Color? preferred,
    double minimum = 4.5,
  }) {
    final candidate = preferred ?? accentColor;
    final bg = background.computeLuminance() + 0.05;
    final fg =
        Color.alphaBlend(candidate, background).computeLuminance() + 0.05;
    if (fg >= bg * minimum || bg >= fg * minimum) return candidate;
    // Mixing toward a neutral endpoint keeps the RGB hue. Only failed
    // candidates pay for the three bounded checks.
    final endpoint = bg * bg >= 0.05 * 1.05 ? Colors.black : Colors.white;
    final opaque = candidate.withValues(alpha: 1);
    for (final amount in const [0.12, 0.28, 0.52]) {
      final tone = Color.lerp(opaque, endpoint, amount)!;
      final value = tone.computeLuminance() + 0.05;
      if (value >= bg * minimum || bg >= value * minimum) return tone;
    }
    return endpoint;
  }

  Color focusOn(Color background) => foregroundOn(background, minimum: 3);

  /// Active corner style derived from [cornerRadius]:
  /// Sharp (<= 6), Soft (6..18), Rounded (>= 18).
  LirveloCornerStyle get cornerStyle {
    if (cornerRadius <= 6.0) return LirveloCornerStyle.sharp;
    if (cornerRadius >= 18.0) return LirveloCornerStyle.rounded;
    return LirveloCornerStyle.soft;
  }

  /// Small radius for compact artwork thumbnails, format badges, and chips.
  double get radiusSm => switch (cornerStyle) {
    LirveloCornerStyle.sharp => 2.0,
    LirveloCornerStyle.soft => 8.0,
    LirveloCornerStyle.rounded => 14.0,
  };

  /// Medium radius for cards, playlist rows, album tiles, mini player, and buttons.
  double get radiusMd => switch (cornerStyle) {
    LirveloCornerStyle.sharp => 4.0,
    LirveloCornerStyle.soft => 12.0,
    LirveloCornerStyle.rounded => 20.0,
  };

  /// Large radius for Now Playing artwork, dialogs, bottom sheets, and nav dock.
  double get radiusLg => switch (cornerStyle) {
    LirveloCornerStyle.sharp => 4.0,
    LirveloCornerStyle.soft => 16.0,
    LirveloCornerStyle.rounded => 26.0,
  };

  /// Pill radius for search inputs, segmented switches, and floating containers.
  double get radiusPill => switch (cornerStyle) {
    LirveloCornerStyle.sharp => 4.0,
    LirveloCornerStyle.soft => 14.0,
    LirveloCornerStyle.rounded => 26.0,
  };

  double get cardRadius => radiusMd;
  double get controlRadius => radiusPill;
  double get buttonRadius => radiusMd;

  static LirveloThemeTokens get defaultFallback =>
      LirveloThemePalette.wada255.dark;

  static LirveloThemeTokens of(BuildContext context) {
    final ext = Theme.of(context).extension<LirveloThemeTokens>();
    if (ext != null) return ext;
    final brightness = Theme.of(context).brightness;
    return LirveloThemePalette.wada255.forBrightness(brightness);
  }

  /// Resolves the active [LirveloThemeTokens] for [platformBrightness] honoring [themeMode].
  LirveloThemeTokens resolveForPlatform(Brightness platformBrightness) {
    final effectiveBrightness = switch (themeMode) {
      ThemeMode.light => Brightness.light,
      ThemeMode.dark => Brightness.dark,
      ThemeMode.system => platformBrightness,
    };
    return withBrightness(effectiveBrightness);
  }

  /// Returns this palette's Light or Dark token variant preserving all user preferences.
  LirveloThemeTokens withBrightness(Brightness brightness) {
    final palette = LirveloThemePalette.findById(packId);
    final base = palette.forBrightness(brightness);
    final resolved = base.copyWith(
      cornerRadius: cornerRadius,
      themeMode: themeMode,
      progressBarStyle: progressBarStyle,
      useDynamicCoverGlow: useDynamicCoverGlow,
      showFormatBadges: showFormatBadges,
      showTrackDuration: showTrackDuration,
      compactListMode: compactListMode,
      showAlphabetScroller: showAlphabetScroller,
      startupTab: startupTab,
      reduceMotion: reduceMotion,
      animationSpeed: animationSpeed,
      dynamicCoverTheme: dynamicCoverTheme,
      dynamicSeedArgb: dynamicSeedArgb,
      isPureBlack: isPureBlack,
      useLiquidGlass: useLiquidGlass,
    );
    final withSeed = (dynamicCoverTheme && dynamicSeedArgb != null)
        ? applyDynamicSeedToTokens(base: resolved, seedArgb: dynamicSeedArgb!)
        : resolved;
    return withSeed.applyPureBlackIfNeeded();
  }

  /// Applies true `#000000` AMOLED Pure Black surfaces when [isPureBlack] is active in dark mode.
  LirveloThemeTokens applyPureBlackIfNeeded() {
    if (!isPureBlack || isLight) return this;
    return copyWith(
      backgroundColor: const Color(0xFF000000),
      surfaceColor: const Color(0xFF0A0A0A),
      elevatedSurfaceColor: const Color(0xFF121212),
      borderColor: const Color(0xFF1F1F1F),
    );
  }

  TextStyle textStyleFor(LirveloType role, {bool desktop = false}) {
    final (size, line, weight) = switch (role) {
      LirveloType.pageTitle =>
        desktop ? (32, 40, FontWeight.w700) : (28, 34, FontWeight.w700),
      LirveloType.currentTrack =>
        desktop ? (24, 30, FontWeight.w600) : (22, 28, FontWeight.w600),
      LirveloType.rowTitle => (15, 20, FontWeight.w600),
      LirveloType.metadata || LirveloType.timestamp => (
        desktop ? 14 : 13,
        desktop ? 20 : 18,
        FontWeight.w400,
      ),
      LirveloType.playerLabel => (desktop ? 12 : 11, 16, FontWeight.w600),
      LirveloType.activeLyrics || LirveloType.inactiveLyrics => (
        desktop ? 30 : 22,
        desktop ? 44 : 32,
        role == LirveloType.activeLyrics ? FontWeight.w700 : FontWeight.w400,
      ),
    };
    final title =
        role == LirveloType.pageTitle || role == LirveloType.currentTrack;
    return resolveLirveloFont(
      title ? displayFontFamily : bodyFontFamily,
      base: TextStyle(
        fontSize: size.toDouble(),
        height: line / size,
        fontWeight: weight,
        letterSpacing: role == LirveloType.playerLabel ? 2 : 0,
        fontFeatures: role == LirveloType.timestamp
            ? const [ui.FontFeature.tabularFigures()]
            : null,
        color:
            role == LirveloType.metadata || role == LirveloType.inactiveLyrics
            ? subtextColor
            : textColor,
      ),
    );
  }

  /// Builds a display-font [TextStyle] using this theme's bespoke display typography.
  TextStyle displayStyle({
    double? fontSize,
    FontWeight? fontWeight,
    double? letterSpacing,
    double? height,
    Color? color,
    List<ui.FontFeature>? fontFeatures,
  }) {
    return resolveLirveloFont(
      displayFontFamily,
      base: TextStyle(
        fontSize: fontSize,
        fontWeight: fontWeight,
        letterSpacing: letterSpacing,
        height: height,
        color: color ?? textColor,
        fontFeatures: fontFeatures,
      ),
    );
  }

  /// Builds a body-font [TextStyle] using this theme's bespoke body typography.
  TextStyle bodyStyle({
    double? fontSize,
    FontWeight? fontWeight,
    double? letterSpacing,
    double? height,
    Color? color,
    List<ui.FontFeature>? fontFeatures,
  }) {
    return resolveLirveloFont(
      bodyFontFamily,
      base: TextStyle(
        fontSize: fontSize,
        fontWeight: fontWeight,
        letterSpacing: letterSpacing,
        height: height,
        color: color ?? textColor,
        fontFeatures: fontFeatures,
      ),
    );
  }

  /// High-contrast foreground color suitable for text/icons placed on [accentColor].
  Color get onAccentColor {
    final custom = onAccentColorOverride;
    if (custom != null) return custom;
    final lum = accentColor.computeLuminance();
    final contrastWithWhite = (1.0 + 0.05) / (lum + 0.05);
    final contrastWithBlack = (lum + 0.05) / 0.05;
    return contrastWithWhite >= contrastWithBlack ? Colors.white : Colors.black;
  }

  @override
  LirveloThemeTokens copyWith({
    String? packId,
    String? wadaNumber,
    Color? backgroundColor,
    Color? surfaceColor,
    Color? elevatedSurfaceColor,
    Color? accentColor,
    Color? secondaryAccentColor,
    Color? tertiaryAccentColor,
    List<Color>? paletteSwatches,
    Color? onAccentColorOverride,
    Color? textColor,
    Color? subtextColor,
    Color? borderColor,
    String? displayFontFamily,
    String? bodyFontFamily,
    double? cornerRadius,
    bool? isLight,
    ThemeMode? themeMode,
    ProgressBarStyle? progressBarStyle,
    bool? useDynamicCoverGlow,
    bool? showFormatBadges,
    bool? showTrackDuration,
    bool? compactListMode,
    bool? showAlphabetScroller,
    int? startupTab,
    bool? reduceMotion,
    AnimationSpeed? animationSpeed,
    bool? dynamicCoverTheme,
    int? dynamicSeedArgb,
    bool? isPureBlack,
    bool? useLiquidGlass,
    bool clearDynamicSeed = false,
  }) {
    return LirveloThemeTokens(
      packId: packId ?? this.packId,
      wadaNumber: wadaNumber ?? this.wadaNumber,
      backgroundColor: backgroundColor ?? this.backgroundColor,
      surfaceColor: surfaceColor ?? this.surfaceColor,
      elevatedSurfaceColor: elevatedSurfaceColor ?? this.elevatedSurfaceColor,
      accentColor: accentColor ?? this.accentColor,
      secondaryAccentColor: secondaryAccentColor ?? this.secondaryAccentColor,
      tertiaryAccentColor: tertiaryAccentColor ?? this.tertiaryAccentColor,
      paletteSwatches: paletteSwatches ?? this.paletteSwatches,
      onAccentColorOverride:
          onAccentColorOverride ?? this.onAccentColorOverride,
      textColor: textColor ?? this.textColor,
      subtextColor: subtextColor ?? this.subtextColor,
      borderColor: borderColor ?? this.borderColor,
      displayFontFamily: displayFontFamily ?? this.displayFontFamily,
      bodyFontFamily: bodyFontFamily ?? this.bodyFontFamily,
      cornerRadius: cornerRadius ?? this.cornerRadius,
      isLight: isLight ?? this.isLight,
      themeMode: themeMode ?? this.themeMode,
      progressBarStyle: progressBarStyle ?? this.progressBarStyle,
      useDynamicCoverGlow: useDynamicCoverGlow ?? this.useDynamicCoverGlow,
      showFormatBadges: showFormatBadges ?? this.showFormatBadges,
      showTrackDuration: showTrackDuration ?? this.showTrackDuration,
      compactListMode: compactListMode ?? this.compactListMode,
      showAlphabetScroller: showAlphabetScroller ?? this.showAlphabetScroller,
      startupTab: startupTab ?? this.startupTab,
      reduceMotion: reduceMotion ?? this.reduceMotion,
      animationSpeed: animationSpeed ?? this.animationSpeed,
      dynamicCoverTheme: dynamicCoverTheme ?? this.dynamicCoverTheme,
      dynamicSeedArgb: clearDynamicSeed
          ? null
          : (dynamicSeedArgb ?? this.dynamicSeedArgb),
      isPureBlack: isPureBlack ?? this.isPureBlack,
      useLiquidGlass: useLiquidGlass ?? this.useLiquidGlass,
    );
  }

  static LirveloThemeTokens lerpTokens(
    LirveloThemeTokens a,
    LirveloThemeTokens b,
    double t,
  ) => a.lerp(b, t);

  @override
  LirveloThemeTokens lerp(ThemeExtension<LirveloThemeTokens>? other, double t) {
    if (other is! LirveloThemeTokens) return this;
    final lerpedOnAccent =
        (onAccentColorOverride == null && other.onAccentColorOverride == null)
        ? null
        : Color.lerp(onAccentColor, other.onAccentColor, t);
    return LirveloThemeTokens(
      packId: t < 0.5 ? packId : other.packId,
      wadaNumber: t < 0.5 ? wadaNumber : other.wadaNumber,
      backgroundColor: Color.lerp(backgroundColor, other.backgroundColor, t)!,
      surfaceColor: Color.lerp(surfaceColor, other.surfaceColor, t)!,
      elevatedSurfaceColor: Color.lerp(
        elevatedSurfaceColor,
        other.elevatedSurfaceColor,
        t,
      )!,
      accentColor: Color.lerp(accentColor, other.accentColor, t)!,
      secondaryAccentColor: Color.lerp(
        secondaryAccentColor,
        other.secondaryAccentColor,
        t,
      )!,
      tertiaryAccentColor: Color.lerp(
        tertiaryAccentColor,
        other.tertiaryAccentColor,
        t,
      )!,
      paletteSwatches: t < 0.5 ? paletteSwatches : other.paletteSwatches,
      onAccentColorOverride: lerpedOnAccent,
      textColor: Color.lerp(textColor, other.textColor, t)!,
      subtextColor: Color.lerp(subtextColor, other.subtextColor, t)!,
      borderColor: Color.lerp(borderColor, other.borderColor, t)!,
      displayFontFamily: t < 0.5 ? displayFontFamily : other.displayFontFamily,
      bodyFontFamily: t < 0.5 ? bodyFontFamily : other.bodyFontFamily,
      cornerRadius: lerpDouble(cornerRadius, other.cornerRadius, t)!,
      isLight: t < 0.5 ? isLight : other.isLight,
      themeMode: t < 0.5 ? themeMode : other.themeMode,
      progressBarStyle: t < 0.5 ? progressBarStyle : other.progressBarStyle,
      useDynamicCoverGlow: t < 0.5
          ? useDynamicCoverGlow
          : other.useDynamicCoverGlow,
      showFormatBadges: t < 0.5 ? showFormatBadges : other.showFormatBadges,
      showTrackDuration: t < 0.5 ? showTrackDuration : other.showTrackDuration,
      compactListMode: t < 0.5 ? compactListMode : other.compactListMode,
      showAlphabetScroller: t < 0.5
          ? showAlphabetScroller
          : other.showAlphabetScroller,
      startupTab: t < 0.5 ? startupTab : other.startupTab,
      reduceMotion: t < 0.5 ? reduceMotion : other.reduceMotion,
      animationSpeed: t < 0.5 ? animationSpeed : other.animationSpeed,
      isPureBlack: t < 0.5 ? isPureBlack : other.isPureBlack,
      dynamicCoverTheme: t < 0.5 ? dynamicCoverTheme : other.dynamicCoverTheme,
      dynamicSeedArgb: t < 0.5 ? dynamicSeedArgb : other.dynamicSeedArgb,
      useLiquidGlass: t < 0.5 ? useLiquidGlass : other.useLiquidGlass,
    );
  }

  static double? lerpDouble(double? a, double? b, double t) {
    if (a == null && b == null) return null;
    a ??= 0.0;
    b ??= 0.0;
    return a + (b - a) * t;
  }

  /// Bespoke per-theme typography hierarchy pairing [displayFontFamily] for headings
  /// and [bodyFontFamily] for body/UI with Turkish & CJK fallbacks.
  TextTheme _buildTextTheme() {
    return TextTheme(
      displayLarge: displayStyle(
        fontSize: 32,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.8,
        height: 1.15,
        color: textColor,
      ),
      displayMedium: displayStyle(
        fontSize: 28,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.6,
        height: 1.18,
        color: textColor,
      ),
      displaySmall: displayStyle(
        fontSize: 24,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.5,
        height: 1.2,
        color: textColor,
      ),
      headlineLarge: displayStyle(
        fontSize: 26,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.6,
        height: 1.2,
        color: textColor,
      ),
      headlineMedium: displayStyle(
        fontSize: 22,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.4,
        height: 1.25,
        color: textColor,
      ),
      headlineSmall: displayStyle(
        fontSize: 19,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.3,
        height: 1.25,
        color: textColor,
      ),
      titleLarge: displayStyle(
        fontSize: 19,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.3,
        height: 1.25,
        color: textColor,
      ),
      titleMedium: displayStyle(
        fontSize: 15,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.15,
        height: 1.3,
        color: textColor,
      ),
      titleSmall: bodyStyle(
        fontSize: 13.5,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.1,
        height: 1.3,
        color: textColor,
      ),
      bodyLarge: bodyStyle(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        height: 1.4,
        color: textColor,
      ),
      bodyMedium: bodyStyle(
        fontSize: 14,
        fontWeight: FontWeight.w400,
        height: 1.4,
        color: textColor,
      ),
      bodySmall: bodyStyle(
        fontSize: 12,
        fontWeight: FontWeight.w400,
        height: 1.35,
        color: subtextColor,
      ),
      labelLarge: bodyStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.1,
        color: textColor,
      ),
      labelMedium: bodyStyle(
        fontSize: 12,
        fontWeight: FontWeight.w500,
        color: subtextColor,
      ),
      labelSmall: bodyStyle(
        fontSize: 11,
        fontWeight: FontWeight.w500,
        fontFeatures: kTabularFigures,
        color: subtextColor,
      ),
    );
  }

  ThemeData toThemeDataFor(Brightness brightness) =>
      withBrightness(brightness)._buildThemeData();

  ThemeData toThemeData() => applyPureBlackIfNeeded()._buildThemeData();

  ThemeData _buildThemeData() {
    final motion = LirveloMotionSpec(
      speed: animationSpeed,
      reduceMotion: reduceMotion,
    );
    final brightness = isLight ? Brightness.light : Brightness.dark;
    final baseScheme = isLight
        ? const ColorScheme.light()
        : const ColorScheme.dark();
    final textTheme = _buildTextTheme();
    final secondaryContainer = _tint(secondaryAccentColor, 0.16);
    final tertiaryContainer = _tint(tertiaryAccentColor, 0.16);
    final error = foregroundOn(surfaceColor, preferred: baseScheme.error);
    final errorContainer = _tint(error, 0.16);
    final primaryFontFamily =
        textTheme.bodyMedium?.fontFamily ?? bodyFontFamily;

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      fontFamily: primaryFontFamily,
      fontFamilyFallback: kLirveloFontFallback,
      scaffoldBackgroundColor: backgroundColor,
      canvasColor: backgroundColor,
      dividerColor: borderColor,
      textTheme: textTheme,
      colorScheme: baseScheme.copyWith(
        primary: accentColor,
        onPrimary: foregroundOn(accentColor, preferred: onAccentColor),
        primaryContainer: selectedSurface,
        onPrimaryContainer: foregroundOn(selectedSurface),
        secondary: secondaryAccentColor,
        onSecondary: foregroundOn(secondaryAccentColor, preferred: textColor),
        secondaryContainer: secondaryContainer,
        onSecondaryContainer: foregroundOn(
          secondaryContainer,
          preferred: secondaryAccentColor,
        ),
        tertiary: tertiaryAccentColor,
        onTertiary: foregroundOn(tertiaryAccentColor, preferred: textColor),
        tertiaryContainer: tertiaryContainer,
        onTertiaryContainer: foregroundOn(
          tertiaryContainer,
          preferred: tertiaryAccentColor,
        ),
        error: error,
        onError: foregroundOn(error, preferred: baseScheme.onError),
        errorContainer: errorContainer,
        onErrorContainer: foregroundOn(errorContainer, preferred: error),
        surface: surfaceColor,
        surfaceDim: isLight ? elevatedSurfaceColor : backgroundColor,
        surfaceBright: isLight ? backgroundColor : elevatedSurfaceColor,
        surfaceContainerLowest: backgroundColor,
        surfaceContainerLow: Color.lerp(backgroundColor, surfaceColor, 0.5),
        surfaceContainer: surfaceColor,
        surfaceContainerHigh: elevatedSurfaceColor,
        surfaceContainerHighest: elevatedSurfaceColor,
        surfaceTint: Colors.transparent,
        inverseSurface: textColor,
        onInverseSurface: foregroundOn(textColor, preferred: surfaceColor),
        inversePrimary: foregroundOn(textColor),
        onSurface: textColor,
        onSurfaceVariant: subtextColor,
        outline: foregroundOn(surfaceColor, preferred: borderColor, minimum: 3),
        outlineVariant: borderColor,
      ),
      cardTheme: CardThemeData(
        color: surfaceColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(cardRadius),
          side: BorderSide(color: borderColor.withValues(alpha: 0.7)),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(buttonRadius),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(buttonRadius),
          ),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surfaceColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusLg),
        ),
        titleTextStyle: textTheme.titleLarge,
        contentTextStyle: textTheme.bodyMedium?.copyWith(color: subtextColor),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surfaceColor,
        modalBackgroundColor: surfaceColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(radiusLg)),
        ),
      ),
      pageTransitionsTheme: PageTransitionsTheme(
        builders: {
          TargetPlatform.android: _AndroidPageTransitions(motion),
          TargetPlatform.iOS: motion.spatialMotionEnabled
              ? LirveloCupertinoPageTransitionsBuilder(
                  duration: motion.durationContent,
                )
              : _DissolvePageTransitions(motion.controlFade),
        },
      ),
      extensions: [this],
    );
  }
}

class _AndroidPageTransitions extends PredictiveBackPageTransitionsBuilder {
  const _AndroidPageTransitions(this.motion);
  final LirveloMotionSpec motion;

  @override
  Duration get transitionDuration =>
      motion.fadeDuration(motion.durationContent);

  @override
  Duration get reverseTransitionDuration => transitionDuration;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (motion.spatialMotionEnabled) {
      return super.buildTransitions(
        route,
        context,
        animation,
        secondaryAnimation,
        child,
      );
    }
    // Keep Material's gesture detector mounted even during a programmatic fade.
    return ValueListenableBuilder<bool>(
      valueListenable: route.navigator!.userGestureInProgressNotifier,
      child: child,
      builder: (context, gesturing, child) => super.buildTransitions(
        route,
        context,
        gesturing ? animation : kAlwaysCompleteAnimation,
        gesturing ? secondaryAnimation : kAlwaysDismissedAnimation,
        FadeTransition(
          opacity: gesturing ? kAlwaysCompleteAnimation : animation,
          child: child,
        ),
      ),
    );
  }
}

class LirveloCupertinoPageTransitionsBuilder extends PageTransitionsBuilder {
  const LirveloCupertinoPageTransitionsBuilder({
    this.duration = const Duration(milliseconds: 280),
  });
  final Duration duration;

  @override
  Duration get transitionDuration => duration;

  @override
  Duration get reverseTransitionDuration => duration;

  static final Animatable<Offset> _primaryLinearTween = Tween<Offset>(
    begin: const Offset(1.0, 0.0),
    end: Offset.zero,
  );

  static final Animatable<Offset> _primaryCurvedTween = Tween<Offset>(
    begin: const Offset(1.0, 0.0),
    end: Offset.zero,
  ).chain(CurveTween(curve: const Cubic(0.22, 1.0, 0.36, 1.0)));

  static final Animatable<Offset> _secondaryLinearTween = Tween<Offset>(
    begin: Offset.zero,
    end: const Offset(-0.28, 0.0),
  );

  static final Animatable<Offset> _secondaryCurvedTween = Tween<Offset>(
    begin: Offset.zero,
    end: const Offset(-0.28, 0.0),
  ).chain(CurveTween(curve: const Cubic(0.22, 1.0, 0.36, 1.0)));

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final isGesture = route.popGestureInProgress;
    return SlideTransition(
      position: secondaryAnimation.drive(
        isGesture ? _secondaryLinearTween : _secondaryCurvedTween,
      ),
      child: SlideTransition(
        position: animation.drive(
          isGesture ? _primaryLinearTween : _primaryCurvedTween,
        ),
        child: child,
      ),
    );
  }
}

class _DissolvePageTransitions extends PageTransitionsBuilder {
  const _DissolvePageTransitions(this.duration);
  final Duration duration;

  @override
  Duration get transitionDuration => duration;

  @override
  Duration get reverseTransitionDuration => duration;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => FadeTransition(opacity: animation, child: child);
}
