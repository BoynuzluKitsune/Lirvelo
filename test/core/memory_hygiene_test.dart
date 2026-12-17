import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/memory_hygiene.dart';
import 'package:lirvelo/library/desktop_library.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/main.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubPlaybackController extends PlaybackController {
  @override
  Future<PlaybackStateData> build() async => const PlaybackStateData();
}

class _StubLibraryController extends LibraryController {
  @override
  Future<LibraryState> build() async => const LibraryState(permission: 'granted');
}

class _StubLyricsController extends LyricsController {
  @override
  LyricsState build() => const LyricsState();
}

class _StubDesktopRootsNotifier extends DesktopRootsNotifier {
  @override
  Future<List<String>> build() async => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('2C: configureLirveloImageCache applies Android (48 MiB) and Desktop (64 MiB) bounds', () {
    final cache = ImageCache();
    configureLirveloImageCache(cache, isAndroid: true);
    expect(cache.maximumSize, kAndroidImageCacheMaxEntries);
    expect(cache.maximumSizeBytes, kAndroidImageCacheMaxBytes);

    configureLirveloImageCache(cache, isAndroid: false);
    expect(cache.maximumSize, kDesktopImageCacheMaxEntries);
    expect(cache.maximumSizeBytes, kDesktopImageCacheMaxBytes);
  });

  testWidgets('2C: LirveloApp preserves ImageCache on background lifecycle and trims only on memory pressure', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tempDir = Directory.systemTemp.createTempSync('lirvelo_mem_hygiene_');
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), null);
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (call) async {
          return tempDir.path;
        });

    SharedPreferences.setMockInitialValues({'settings_onboarding_completed': true});
    final cache = PaintingBinding.instance.imageCache;
    cache.clear();
    configureLirveloImageCache(cache, isAndroid: true);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playbackControllerProvider.overrideWith(_StubPlaybackController.new),
          libraryProvider.overrideWith(_StubLibraryController.new),
          lyricsControllerProvider.overrideWith(_StubLyricsController.new),
          desktopRootsProvider.overrideWith(_StubDesktopRootsNotifier.new),
        ],
        child: const LirveloApp(),
      ),
    );
    await tester.pump();

    final testImage = await tester.runAsync(() => createTestImage(width: 4, height: 4));
    expect(testImage, isNotNull);
    cache.putIfAbsent(
      'phase2_memory_hygiene_key',
      () => OneFrameImageStreamCompleter(
        SynchronousFuture<ImageInfo>(ImageInfo(image: testImage!)),
      ),
    );
    expect(cache.currentSize, greaterThan(0));

    // Background transition must NOT unconditionally evict ImageCache.
    tester.binding.handleAppLifecycleStateChanged(ui.AppLifecycleState.paused);
    await tester.pump();
    expect(cache.currentSize, greaterThan(0));

    // Real memory-pressure callback DOES trim ImageCache.
    tester.binding.handleMemoryPressure();
    await tester.pump();
    expect(cache.currentSize, 0);
  });
}
