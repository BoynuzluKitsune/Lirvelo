import 'dart:collection';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/theme/dynamic_cover_theme_service.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';

typedef NowPlayingCoverKey = (String path, Object? revision);

@immutable
class NowPlayingMeshPalette {
  const NowPlayingMeshPalette({
    required this.seedArgb,
    required this.dominantGlow,
    required this.deepBase,
    required this.orbPrimary,
    required this.orbSecondary,
    required this.orbTertiary,
    required this.accentCandidate,
  });

  final int seedArgb;
  final Color dominantGlow;
  final Color deepBase;
  final Color orbPrimary;
  final Color orbSecondary;
  final Color orbTertiary;
  final Color accentCandidate;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is NowPlayingMeshPalette &&
          other.seedArgb == seedArgb &&
          other.dominantGlow == dominantGlow &&
          other.deepBase == deepBase &&
          other.orbPrimary == orbPrimary &&
          other.orbSecondary == orbSecondary &&
          other.orbTertiary == orbTertiary &&
          other.accentCandidate == accentCandidate;

  @override
  int get hashCode => Object.hash(
    seedArgb,
    dominantGlow,
    deepBase,
    orbPrimary,
    orbSecondary,
    orbTertiary,
    accentCandidate,
  );
}

/// Bounded LRU palette extractor & cache keyed by `(coverPath, fileModified)`.
class NowPlayingPaletteService {
  NowPlayingPaletteService._();

  static const int maxCacheEntries = 64;
  static const int maxAuraCacheEntries = 24;
  static final LinkedHashMap<NowPlayingCoverKey, Future<NowPlayingMeshPalette?>>
  _pendingCache = LinkedHashMap();
  static final LinkedHashMap<NowPlayingCoverKey, NowPlayingMeshPalette?>
  _resolvedCache = LinkedHashMap();
  static final LinkedHashMap<NowPlayingCoverKey, ui.Image> _auraImageCache =
      LinkedHashMap();

  @visibleForTesting
  static int extractionCountForTest = 0;

  @visibleForTesting
  static Future<NowPlayingMeshPalette?> Function(NowPlayingCoverKey key)?
  debugExtractorOverride;

  static void clearCache() {
    _pendingCache.clear();
    _resolvedCache.clear();
    // Do not call dispose() on cached SkImages while mounted widgets may still
    // reference them (especially during widget test teardown); GC finalizes them.
    _auraImageCache.clear();
  }

  @visibleForTesting
  static void resetForTest() {
    clearCache();
    extractionCountForTest = 0;
    debugExtractorOverride = null;
  }

  static ui.Image? peekAuraImage(NowPlayingCoverKey? key) {
    if (key == null) return null;
    final img = _auraImageCache.remove(key);
    if (img == null) return null;
    _auraImageCache[key] = img;
    return img;
  }

  static void _putAuraImage(NowPlayingCoverKey key, ui.Image img) {
    _auraImageCache.remove(key);
    if (_auraImageCache.length >= maxAuraCacheEntries) {
      _auraImageCache.remove(_auraImageCache.keys.first);
    }
    _auraImageCache[key] = img;
  }

  static NowPlayingMeshPalette? peekCached(NowPlayingCoverKey key) {
    if (!_resolvedCache.containsKey(key)) return null;
    final value = _resolvedCache.remove(key);
    _resolvedCache[key] = value;
    return value;
  }

  static Future<NowPlayingMeshPalette?> extract(NowPlayingCoverKey key) {
    final existing = _pendingCache.remove(key);
    if (existing != null) {
      _pendingCache[key] = existing;
      return existing;
    }

    late final Future<NowPlayingMeshPalette?> future;
    future = _runExtract(key).then(
      (result) {
        if (_resolvedCache.length >= maxCacheEntries) {
          _resolvedCache.remove(_resolvedCache.keys.first);
        }
        _resolvedCache[key] = result;
        return result;
      },
      onError: (Object error, StackTrace stack) {
        if (identical(_pendingCache[key], future)) {
          _pendingCache.remove(key);
        }
        appLog('NowPlayingPalette', 'palette extraction failed', error, stack);
        return null;
      },
    );

    if (_pendingCache.length >= maxCacheEntries) {
      _pendingCache.remove(_pendingCache.keys.first);
    }
    _pendingCache[key] = future;
    return future;
  }

  static Future<NowPlayingMeshPalette?> _runExtract(NowPlayingCoverKey key) async {
    extractionCountForTest++;
    final override = debugExtractorOverride;
    if (override != null) {
      return override(key);
    }
    return _extractFromFile(key);
  }

  static NowPlayingMeshPalette fromColor(
    Color seedColor, {
    bool isChromatic = true,
  }) {
    final hct = Hct.fromInt(seedColor.toARGB32());
    final chromatic = isChromatic && hct.chroma >= 8.0;
    final hue = chromatic ? hct.hue : 216.0;
    final secondaryHue = (hue + 34.0) % 360.0;
    final tertiaryHue = (hue + 312.0) % 360.0;
    final primaryChroma = chromatic ? hct.chroma.clamp(22.0, 56.0) : 8.0;
    final secondaryChroma = chromatic ? (primaryChroma * 0.82).clamp(16.0, 46.0) : 7.0;
    final tertiaryChroma = chromatic ? (primaryChroma * 0.72).clamp(14.0, 42.0) : 6.0;

    final hsv = HSVColor.fromColor(seedColor);
    final dominantGlow = chromatic
        ? HSVColor.fromAHSV(
            1.0,
            hsv.hue,
            hsv.saturation.clamp(0.45, 0.85),
            hsv.value.clamp(0.45, 0.78),
          ).toColor()
        : Colors.transparent;

    return NowPlayingMeshPalette(
      seedArgb: seedColor.toARGB32(),
      dominantGlow: dominantGlow,
      deepBase: Color(Hct.from(hue, chromatic ? 16.0 : 5.0, 8.0).toInt()),
      orbPrimary: Color(Hct.from(hue, primaryChroma, 22.0).toInt()),
      orbSecondary: Color(Hct.from(secondaryHue, secondaryChroma, 19.0).toInt()),
      orbTertiary: Color(Hct.from(tertiaryHue, tertiaryChroma, 16.0).toInt()),
      accentCandidate: Color(
        Hct.from(hue, chromatic ? hct.chroma.clamp(30.0, 72.0) : 14.0, 78.0)
            .toInt(),
      ),
    );
  }

  static Future<NowPlayingMeshPalette?> _extractFromFile(
    NowPlayingCoverKey key,
  ) async {
    ui.Codec? codec;
    ui.Image? image;
    var retainedInCache = false;
    try {
      final file = File(key.$1);
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;

      // Decode once at low resolution (42x42): feeds both palette quantization
      // and Ambient Mesh hardware-upscaled organic aura without BackdropFilter.
      codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 42,
        targetHeight: 42,
      );
      final frame = await codec.getNextFrame();
      image = frame.image;
      final byteData = await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (byteData == null || byteData.lengthInBytes < 4) return null;

      final pixels = <int>[];
      Color? bestVivid;
      double maxSat = -1.0;

      for (int i = 0; i <= byteData.lengthInBytes - 4; i += 4) {
        final r = byteData.getUint8(i);
        final g = byteData.getUint8(i + 1);
        final b = byteData.getUint8(i + 2);
        final a = byteData.getUint8(i + 3);
        if (a < 16) continue;
        final argb = (a << 24) | (r << 16) | (g << 8) | b;
        pixels.add(argb);

        final hsv = HSVColor.fromColor(Color.fromARGB(255, r, g, b));
        if (hsv.value > 0.20 && hsv.saturation > maxSat) {
          maxSat = hsv.saturation;
          bestVivid = Color.fromARGB(255, r, g, b);
        }
      }

      if (pixels.isEmpty) return null;
      final quantized = await QuantizerCelebi().quantize(pixels, 64);
      final scored = Score.score(
        quantized.colorToCount,
        desired: 1,
        fallbackColorARGB: kDefaultDynamicFallbackSeed,
      );
      final scoredColor = Color(
        scored.isNotEmpty ? scored.first : kDefaultDynamicFallbackSeed,
      );
      final scoredHct = Hct.fromInt(scoredColor.toARGB32());
      final isChromatic = scoredHct.chroma >= 10.0 || maxSat > 0.12;
      final paletteBase = fromColor(
        scoredHct.chroma >= 10.0 ? scoredColor : (bestVivid ?? scoredColor),
        isChromatic: isChromatic,
      );

      if (maxSat > 0.05 && bestVivid != null) {
        final vividHsv = HSVColor.fromColor(bestVivid);
        final glow = HSVColor.fromAHSV(
          1.0,
          vividHsv.hue,
          vividHsv.saturation.clamp(0.45, 0.85),
          vividHsv.value.clamp(0.45, 0.78),
        ).toColor();
        _putAuraImage(key, image);
        retainedInCache = true;
        return NowPlayingMeshPalette(
          seedArgb: paletteBase.seedArgb,
          dominantGlow: glow,
          deepBase: paletteBase.deepBase,
          orbPrimary: paletteBase.orbPrimary,
          orbSecondary: paletteBase.orbSecondary,
          orbTertiary: paletteBase.orbTertiary,
          accentCandidate: paletteBase.accentCandidate,
        );
      }
      _putAuraImage(key, image);
      retainedInCache = true;
      return paletteBase;
    } catch (e) {
      appLog('NowPlayingPalette', 'dominant color extraction failed', e);
      return null;
    } finally {
      if (!retainedInCache) {
        image?.dispose();
      }
      codec?.dispose();
    }
  }
}

Future<Color?> albumAmbientColor(NowPlayingCoverKey revision) async {
  final palette = await NowPlayingPaletteService.extract(revision);
  return palette?.dominantGlow;
}
