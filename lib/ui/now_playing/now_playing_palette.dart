import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:lirvelo/core/app_logger.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';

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
  static final LinkedHashMap<
    NowPlayingCoverKey,
    (NowPlayingMeshPalette, int, int)
  >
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

  static void invalidate(String path) {
    _pendingCache.removeWhere((k, _) => k.$1 == path);
    _resolvedCache.removeWhere((k, _) => k.$1 == path);
    _auraImageCache.removeWhere((k, _) => k.$1 == path);
  }

  static NowPlayingMeshPalette? peekCached(NowPlayingCoverKey key) =>
      _resolvedCache[key]?.$1;

  static Future<NowPlayingMeshPalette?> extract(NowPlayingCoverKey key) {
    final pending = _pendingCache[key];
    if (pending != null) return pending;
    late final Future<NowPlayingMeshPalette?> future;
    bool current() => identical(_pendingCache[key], future);
    future = _resolve(key, current).whenComplete(() {
      if (current()) _pendingCache.remove(key);
    });
    if (_pendingCache.length >= maxCacheEntries) {
      _pendingCache.remove(_pendingCache.keys.first);
    }
    _pendingCache[key] = future;
    return future;
  }

  static Future<NowPlayingMeshPalette?> _resolve(
    NowPlayingCoverKey key,
    bool Function() current,
  ) async {
    try {
      final override = debugExtractorOverride;
      final stat = override == null ? await File(key.$1).stat() : null;
      if (stat != null && !current()) return null;
      final modified = stat?.modified.microsecondsSinceEpoch ?? 0;
      final size = stat?.size ?? 0;
      final cached = _resolvedCache.remove(key);
      if (cached != null && cached.$2 == modified && cached.$3 == size) {
        _resolvedCache[key] = cached;
        return cached.$1;
      }
      _auraImageCache.remove(key);
      if (stat != null &&
          (stat.type != FileSystemEntityType.file || size <= 0)) {
        return null;
      }
      extractionCountForTest++;
      final palette = override != null
          ? await override(key)
          : await _extractFromFile(key, current, stat!);
      if (!current() || palette == null) return null;
      if (_resolvedCache.length >= maxCacheEntries) {
        _resolvedCache.remove(_resolvedCache.keys.first);
      }
      _resolvedCache[key] = (palette, modified, size);
      return palette;
    } catch (error, stack) {
      appLog('NowPlayingPalette', 'palette extraction failed', error, stack);
      return null;
    }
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
    final secondaryChroma = chromatic
        ? (primaryChroma * 0.82).clamp(16.0, 46.0)
        : 7.0;
    final tertiaryChroma = chromatic
        ? (primaryChroma * 0.72).clamp(14.0, 42.0)
        : 6.0;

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
      orbSecondary: Color(
        Hct.from(secondaryHue, secondaryChroma, 19.0).toInt(),
      ),
      orbTertiary: Color(Hct.from(tertiaryHue, tertiaryChroma, 16.0).toInt()),
      accentCandidate: Color(
        Hct.from(
          hue,
          chromatic ? hct.chroma.clamp(30.0, 72.0) : 14.0,
          78.0,
        ).toInt(),
      ),
    );
  }

  // Keep native image and codec handles out of the worker closure.
  static Future<NowPlayingMeshPalette> _quantize(Uint8List rgba) =>
      Isolate.run(() async {
        final seed = await extractSeedColorFromRgba(rgba);
        return fromColor(
          Color(seed),
          isChromatic: seed != kDefaultDynamicFallbackSeed,
        );
      });

  static Future<NowPlayingMeshPalette?> _extractFromFile(
    NowPlayingCoverKey key,
    bool Function() current,
    FileStat original,
  ) async {
    ui.Codec? codec;
    ui.Image? image;
    var retainedInCache = false;
    try {
      final file = File(key.$1);
      final bytes = await file.readAsBytes();
      if (!current() || bytes.isEmpty) return null;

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
      if (!current() || byteData == null || byteData.lengthInBytes < 4) {
        return null;
      }

      final palette = await _quantize(Uint8List.sublistView(byteData));
      if (!current()) return null;
      final latest = await file.stat();
      if (!current() ||
          latest.modified != original.modified ||
          latest.size != original.size) {
        return null;
      }
      _putAuraImage(key, image);
      retainedInCache = true;
      return palette;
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
