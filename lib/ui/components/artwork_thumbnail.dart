import 'package:lirvelo/ui/now_playing/now_playing_palette.dart';

import 'dart:collection';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/navigation/desktop_sleeve.dart';
import 'package:lirvelo/ui/components/lirvelo_logo_mark.dart';

const List<int> kArtworkDecodeBuckets = <int>[
  96,
  128,
  192,
  256,
  384,
  512,
  768,
  1024,
  1440,
];

/// Maps a requested physical pixel decode size to a deterministic discrete bucket
/// so neighboring logical sizes and minor window resizes share the same ResizeImage key.
int bucketArtworkDecodeSize(
  num requestedPx, {
  int minBucket = 96,
  int maxBucket = 1024,
}) {
  final target = requestedPx.isFinite && requestedPx > 0
      ? requestedPx.ceil()
      : minBucket;
  final clamped = target.clamp(minBucket, maxBucket);
  for (final bucket in kArtworkDecodeBuckets) {
    if (bucket >= clamped && bucket <= maxBucket) return bucket;
  }
  return maxBucket;
}

/// Consistent, memory-bounded album artwork widget with dynamic corner radius
/// and resilient disk verification / fallback styling.
class ArtworkThumbnail extends StatelessWidget {
  const ArtworkThumbnail({
    super.key,
    required this.coverPath,
    required this.size,
    required this.tokens,
    this.radius,
    this.borderColor,
    this.borderWidth = 1.0,
    this.cacheWidth,
    this.cacheRevision = 0,
    this.sleeveName,
    this.filterQuality = FilterQuality.low,
    this.preserveAspectDecode = false,
  });

  final String? coverPath;
  final double size;
  final LirveloThemeTokens tokens;
  final double? radius;
  final Color? borderColor;
  final double borderWidth;
  final int? cacheWidth;
  final int cacheRevision;
  final String? sleeveName;
  final FilterQuality filterQuality;
  final bool preserveAspectDecode;

  static String sleeveFor(String? album, String title) {
    final name = album?.trim();
    return name == null || name.isEmpty ? title : name;
  }

  static const int maxCoverValidityCacheEntries = 2048;
  static final LinkedHashMap<String, bool> _coverValidityCache =
      LinkedHashMap<String, bool>();

  @visibleForTesting
  static int coverValidityDiskChecksForTest = 0;

  @visibleForTesting
  static int get coverValidityCacheLength => _coverValidityCache.length;

  static void invalidateCoverPath(String? path) {
    final trimmed = path?.trim();
    if (trimmed == null || trimmed.isEmpty) return;
    NowPlayingPaletteService.invalidate(trimmed);
    _coverValidityCache.remove(trimmed);
  }

  static void markCoverInvalid(String? path) {
    final trimmed = path?.trim();
    if (trimmed == null || trimmed.isEmpty) return;
    _putCoverValidity(trimmed, false);
  }

  static void markCoverValid(String? path) {
    final trimmed = path?.trim();
    if (trimmed == null || trimmed.isEmpty) return;
    _putCoverValidity(trimmed, true);
  }

  static void clearCoverValidityCache() {
    _coverValidityCache.clear();
  }

  static void _putCoverValidity(String path, bool isValid) {
    _coverValidityCache.remove(path);
    if (_coverValidityCache.length >= maxCoverValidityCacheEntries) {
      _coverValidityCache.remove(_coverValidityCache.keys.first);
    }
    _coverValidityCache[path] = isValid;
  }

  /// Non-blocking cache lookup with zero synchronous disk I/O.
  /// Uncached paths return true optimistically; Image.errorBuilder marks failures invalid.
  static bool isValidCoverFile(String? path) {
    final trimmed = path?.trim();
    if (trimmed == null || trimmed.isEmpty) return false;
    final cached = _coverValidityCache.remove(trimmed);
    if (cached != null) {
      _coverValidityCache[trimmed] = cached;
      return cached;
    }
    return true;
  }

  /// Async disk validation backed by the bounded LRU cache.
  static Future<bool> validateCoverFile(String? path) async {
    final trimmed = path?.trim();
    if (trimmed == null || trimmed.isEmpty) return false;
    final cached = _coverValidityCache.remove(trimmed);
    if (cached != null) {
      _coverValidityCache[trimmed] = cached;
      return cached;
    }
    coverValidityDiskChecksForTest++;
    bool valid;
    try {
      final f = File(trimmed);
      valid = await f.exists() && await f.length() > 0;
    } catch (_) {
      valid = false;
    }
    _putCoverValidity(trimmed, valid);
    return valid;
  }

  @override
  Widget build(BuildContext context) {
    final effectiveRadius = radius ?? tokens.radiusSm;
    final effectiveBorder =
        borderColor ?? tokens.borderColor.withValues(alpha: 0.6);
    final trimmedPath = coverPath?.trim();
    final hasValidCover = isValidCoverFile(trimmedPath);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final rawDim = cacheWidth ?? (size * dpr).ceil();
    final decodeDim = preserveAspectDecode
        ? bucketArtworkDecodeSize(rawDim, minBucket: 512, maxBucket: 1440)
        : bucketArtworkDecodeSize(rawDim, minBucket: 96, maxBucket: 1024);

    final fallback = sleeveName != null
        ? DesktopSleeve(name: sleeveName!, size: size, radius: 0)
        : Container(
            color: tokens.elevatedSurfaceColor,
            alignment: Alignment.center,
            child: LirveloLogoMark(
              tight: true,
              size: (size * 0.52).clamp(20.0, 84.0),
              upperColor: tokens.textColor.withValues(alpha: 0.7),
              lowerColor: tokens.accentColor.withValues(alpha: 0.85),
            ),
          );

    final content = RepaintBoundary(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(effectiveRadius),
          border: Border.all(color: effectiveBorder, width: borderWidth),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(
            (effectiveRadius - borderWidth).clamp(0.0, 32.0),
          ),
          child: hasValidCover
              ? Image(
                  image: preserveAspectDecode
                      ? highResArtworkImage(
                          trimmedPath!,
                          decodeDim,
                          cacheRevision,
                        )
                      : artworkImage(trimmedPath!, decodeDim, cacheRevision),
                  key: ValueKey('art_${trimmedPath}_$cacheRevision'),
                  filterQuality: filterQuality,
                  fit: BoxFit.cover,
                  gaplessPlayback: false,
                  errorBuilder: (_, _, _) {
                    _putCoverValidity(trimmedPath, false);
                    return fallback;
                  },
                )
              : KeyedSubtree(
                  key: ValueKey(
                    'art_fallback_${trimmedPath ?? 'none'}_$cacheRevision',
                  ),
                  child: fallback,
                ),
        ),
      ),
    );

    return content;
  }
}

ImageProvider artworkImage(String path, int size, int revision) {
  final bucket = bucketArtworkDecodeSize(size, minBucket: 96, maxBucket: 1024);
  return ResizeImage(
    _ArtworkFileImage(path, revision),
    width: bucket,
    height: bucket,
  );
}

ImageProvider highResArtworkImage(String path, int maxWidthPx, int revision) {
  final bucket = bucketArtworkDecodeSize(
    maxWidthPx,
    minBucket: 512,
    maxBucket: 1440,
  );
  return ResizeImage(_ArtworkFileImage(path, revision), width: bucket);
}

class _ArtworkFileImage extends FileImage {
  _ArtworkFileImage(String path, this.revision) : super(File(path));
  final int revision;

  @override
  bool operator ==(Object other) =>
      other is _ArtworkFileImage &&
      super == other &&
      revision == other.revision;

  @override
  int get hashCode => Object.hash(super.hashCode, revision);
}

/// Retains the current cover while the replacement's bounded decode runs.
class PlayerArtwork extends StatefulWidget {
  const PlayerArtwork({
    super.key,
    required this.coverPath,
    required this.size,
    required this.tokens,
    required this.cacheWidth,
    this.cacheRevision = 0,
    this.sleeveName,
    this.radius,
    this.filterQuality = FilterQuality.low,
    this.preserveAspectDecode = false,
  });
  final String? coverPath;
  final double size;
  final LirveloThemeTokens tokens;
  final int cacheWidth;
  final int cacheRevision;
  final String? sleeveName;
  final double? radius;
  final FilterQuality filterQuality;
  final bool preserveAspectDecode;

  @override
  State<PlayerArtwork> createState() => _PlayerArtworkState();
}

class _PlayerArtworkState extends State<PlayerArtwork> {
  // Commit the fallback design with the image it belongs to after preloading.
  late (String?, int, String?) _current = (
    widget.coverPath,
    widget.cacheRevision,
    widget.sleeveName,
  );
  int _generation = 0;

  @override
  void didUpdateWidget(PlayerArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = (widget.coverPath, widget.cacheRevision, widget.sleeveName);
    if (next !=
        (oldWidget.coverPath, oldWidget.cacheRevision, oldWidget.sleeveName)) {
      _load(next);
    }
  }

  Future<void> _load((String?, int, String?) next) async {
    final generation = ++_generation;
    final path = next.$1?.trim();
    if (path == null || path.isEmpty) {
      if (mounted && generation == _generation) setState(() => _current = next);
      return;
    }
    await precacheImage(
      widget.preserveAspectDecode
          ? highResArtworkImage(path, widget.cacheWidth, next.$2)
          : artworkImage(path, widget.cacheWidth, next.$2),
      context,
      onError: (_, _) {},
    );
    if (mounted && generation == _generation) setState(() => _current = next);
  }

  @override
  Widget build(BuildContext context) {
    final motion = LirveloMotionSpec.of(context);
    return SizedBox.square(
      dimension: widget.size,
      child: AnimatedSwitcher(
        duration: motion.trackTransition,
        layoutBuilder: (current, previous) => Stack(
          fit: StackFit.expand,
          children: [if (previous.isNotEmpty) previous.last, ?current],
        ),
        child: ArtworkThumbnail(
          key: ValueKey(_current),
          sleeveName: _current.$3,
          coverPath: _current.$1,
          size: widget.size,
          tokens: widget.tokens,
          cacheWidth: widget.cacheWidth,
          cacheRevision: _current.$2,
          radius: widget.radius,
          filterQuality: widget.filterQuality,
          preserveAspectDecode: widget.preserveAspectDecode,
        ),
      ),
    );
  }
}
