import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/now_playing/now_playing_palette.dart';
import 'package:flutter/painting.dart';
import 'package:lirvelo/core/app_logger.dart';

const int kAndroidImageCacheMaxEntries = 200;
const int kAndroidImageCacheMaxBytes = 48 << 20; // 48 MiB
const int kDesktopImageCacheMaxEntries = 200;
const int kDesktopImageCacheMaxBytes = 64 << 20; // 64 MiB

/// Configures bounded decoded image memory limits per platform.
void configureLirveloImageCache(ImageCache cache, {required bool isAndroid}) {
  cache
    ..maximumSize = isAndroid
        ? kAndroidImageCacheMaxEntries
        : kDesktopImageCacheMaxEntries
    ..maximumSizeBytes = isAndroid
        ? kAndroidImageCacheMaxBytes
        : kDesktopImageCacheMaxBytes;
}

/// Trims decoded image cache only when the OS signals real memory pressure.
void handleLirveloMemoryPressure(ImageCache cache) {
  final beforeBytes = cache.currentSizeBytes;
  final beforeCount = cache.currentSize;
  NowPlayingPaletteService.clearCache();
  ArtworkThumbnail.clearCoverValidityCache();
  cache.clear();
  cache.clearLiveImages();
  appLog(
    'MemoryHygiene',
    'Trimmed ImageCache on memory pressure (entries=$beforeCount, bytes=$beforeBytes)',
  );
}
