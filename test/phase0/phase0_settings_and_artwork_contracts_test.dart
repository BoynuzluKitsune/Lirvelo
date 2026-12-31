import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/backup_files.dart';
import 'package:lirvelo/core/backup_validator.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/navigation/main_navigation_shell.dart';
import 'package:lirvelo/ui/now_playing/now_playing_palette.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:shared_preferences/shared_preferences.dart';

class _StubLibrary extends LibraryController {
  _StubLibrary(this.tracks);
  final List<rust.Track> tracks;

  @override
  Future<LibraryState> build() async =>
      LibraryState(permission: 'granted', tracks: tracks);

  @override
  Future<void> scan() async {}
}

class _ControllablePlayback extends PlaybackController {
  _ControllablePlayback(this._initial);
  final PlaybackStateData _initial;

  @override
  Future<PlaybackStateData> build() async => _initial;

  void switchTo(int index) {
    final cur = state.requireValue;
    state = AsyncData(
      cur.copyWith(
        currentIndex: index,
        currentTrack: cur.queue[index],
        position: Duration.zero,
      ),
    );
  }
}

rust.Track _track(int id, {String? coverPath, int fileModified = 100}) =>
    rust.Track(
      id: id,
      path: '/music/track_$id.flac',
      title: 'Track $id',
      artist: 'Artist $id',
      album: 'Album $id',
      durationMs: 180000,
      format: 'FLAC',
      coverPath: coverPath,
      fileModified: fileModified,
      addedAt: 1,
      fileSize: 1024,
      playCount: 0,
    );

void main() {
  setUp(() {
    configureLirveloOfflineFonts();
    NowPlayingPaletteService.resetForTest();
    ArtworkThumbnail.clearCoverValidityCache();
  });

  tearDown(() {
    NowPlayingPaletteService.resetForTest();
    debugDefaultTargetPlatformOverride = null;
  });

  group('Contract A — Settings & persistence gaps', () {
    test('NowPlayingStyle preserves exact 0..4 enum ordering, decodes all ints/strings, and falls back to classic on unknown', () {
      expect(NowPlayingStyle.values, const [
        NowPlayingStyle.classic,
        NowPlayingStyle.fullBleed,
        NowPlayingStyle.minimalFocus,
        NowPlayingStyle.lyricsFirst,
        NowPlayingStyle.ambientMesh,
      ]);
      expect(NowPlayingStyle.classic.index, 0);
      expect(NowPlayingStyle.fullBleed.index, 1);
      expect(NowPlayingStyle.minimalFocus.index, 2);
      expect(NowPlayingStyle.lyricsFirst.index, 3);
      expect(NowPlayingStyle.ambientMesh.index, 4);

      for (final style in NowPlayingStyle.values) {
        expect(NowPlayingStyle.decode(style.index), style);
        expect(NowPlayingStyle.decode(style.name), style);
      }

      expect(NowPlayingStyle.decode(-1), NowPlayingStyle.classic);
      expect(NowPlayingStyle.decode(99), NowPlayingStyle.classic);
      expect(NowPlayingStyle.decode('legacy_invalid'), NowPlayingStyle.classic);
      expect(NowPlayingStyle.decode(null), NowPlayingStyle.classic);
    });

    test('ThemeController persists all theme preferences across restart and resets all fields to baseline defaults', () async {
      SharedPreferences.setMockInitialValues({});
      final c1 = ProviderContainer();
      addTearDown(c1.dispose);

      final notifier1 = c1.read(themeControllerProvider.notifier);
      await c1.read(themeControllerProvider.notifier).selectPack('wada_303');
      await notifier1.setThemeMode(ThemeMode.light);
      await notifier1.setPureBlack(true);
      await notifier1.setDynamicCoverTheme(true);
      await notifier1.setUseDynamicCoverGlow(false);
      await notifier1.setAnimationSpeed(AnimationSpeed.relaxed);
      await notifier1.setCornerStyle(LirveloCornerStyle.sharp);

      final c2 = ProviderContainer();
      addTearDown(c2.dispose);
      // Let async _initPrefs complete.
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      c2.read(themeControllerProvider);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      final loaded = c2.read(themeControllerProvider);
      expect(loaded.packId, 'wada_303');
      expect(loaded.themeMode, ThemeMode.light);
      expect(loaded.isPureBlack, isTrue);
      expect(loaded.dynamicCoverTheme, isTrue);
      expect(loaded.useDynamicCoverGlow, isFalse);
      expect(loaded.animationSpeed, AnimationSpeed.relaxed);
      expect(loaded.reduceMotion, isFalse);
      expect(loaded.cornerRadius, 4.0);

      await c2.read(themeControllerProvider.notifier).resetToDefaults();
      final reset = c2.read(themeControllerProvider);
      expect(reset.packId, 'wada_255');
      expect(reset.themeMode, ThemeMode.system);
      expect(reset.isPureBlack, isFalse);
      expect(reset.dynamicCoverTheme, isFalse);
      expect(reset.useDynamicCoverGlow, isTrue);
      expect(reset.animationSpeed, AnimationSpeed.normal);
      expect(reset.reduceMotion, isFalse);
    });

    test('AppSettingsController persists newer fields, resets to ambientMesh, and restores legacy sonea_settings companion', () async {
      SharedPreferences.setMockInitialValues({});
      final c1 = ProviderContainer();
      addTearDown(c1.dispose);
      final ctrl1 = c1.read(appSettingsProvider.notifier);
      await ctrl1.setDisableBuiltInDsp(true);
      await ctrl1.setMinimizeToTrayOnClose(true);
      await ctrl1.completeOnboarding();
      await ctrl1.setNowPlayingStyle(NowPlayingStyle.lyricsFirst);

      final c2 = ProviderContainer();
      addTearDown(c2.dispose);
      c2.read(appSettingsProvider);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      final loaded = c2.read(appSettingsProvider);
      expect(loaded.disableBuiltInDsp, isTrue);
      expect(loaded.minimizeToTrayOnClose, isTrue);
      expect(loaded.hasCompletedOnboarding, isTrue);
      expect(loaded.nowPlayingStyle, NowPlayingStyle.lyricsFirst);

      await c2.read(appSettingsProvider.notifier).resetToDefaults();
      final afterReset = c2.read(appSettingsProvider);
      expect(afterReset.nowPlayingStyle, NowPlayingStyle.ambientMesh);
      expect(afterReset.disableBuiltInDsp, isFalse);
      expect(afterReset.minimizeToTrayOnClose, isFalse);

      // Legacy sonea_backup / sonea_settings companion pairing & restore.
      final legacyBackup = File('/tmp/sonea_backup_20250101.json');
      final companion = companionSettingsFile(legacyBackup);
      expect(companion, isNotNull);
      expect(
        companion!.path.replaceAll('\\', '/'),
        endsWith('/sonea_settings_20250101.json'),
      );

      final report = BackupValidator.inspectSettingsMap({
        'nowPlayingStyle': 2,
        'disableBuiltInDsp': true,
        'theme_pure_black': true,
        'unknown_legacy_key': 'ignored',
      }, c2.read(appSettingsProvider).toJson());
      await c2.read(appSettingsProvider.notifier).applyJson(report.settings);
      final restored = c2.read(appSettingsProvider);
      expect(restored.nowPlayingStyle, NowPlayingStyle.minimalFocus);
      expect(restored.disableBuiltInDsp, isTrue);
    });
  });

  group('Contract B — Artwork revision & mobile rapid-skip sync', () {
    test('artworkImage key includes revision and NowPlayingPaletteService re-extracts on new revision', () async {
      final tempDir = await Directory.systemTemp.createTemp('lirvelo_rev_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      final coverFile = File('${tempDir.path}/cover.png');
      await coverFile.writeAsBytes(const [1, 2, 3]);

      final imgV0 = artworkImage(coverFile.path, 64, 0);
      final imgV1 = artworkImage(coverFile.path, 64, 1);
      expect(imgV0, isNot(equals(imgV1)));

      final redPalette = NowPlayingPaletteService.fromColor(
        const Color(0xFFD91E36),
      );
      final bluePalette = NowPlayingPaletteService.fromColor(
        const Color(0xFF1B4FD8),
      );

      var calls = 0;
      NowPlayingPaletteService.debugExtractorOverride = (key) async {
        calls++;
        return key.$2 == 1 ? redPalette : bluePalette;
      };

      final p1 = await NowPlayingPaletteService.extract((coverFile.path, 1));
      expect(calls, 1);
      expect(p1, equals(redPalette));

      // Same revision hits cache.
      final p1Cached = await NowPlayingPaletteService.extract((
        coverFile.path,
        1,
      ));
      expect(calls, 1);
      expect(p1Cached, equals(redPalette));

      // Overwrite + invalidate + bumped revision triggers fresh extraction.
      await coverFile.writeAsBytes(const [4, 5, 6]);
      ArtworkThumbnail.invalidateCoverPath(coverFile.path);
      final p2 = await NowPlayingPaletteService.extract((coverFile.path, 2));
      expect(calls, 2);
      expect(p2, equals(bluePalette));
    });

    testWidgets(
      'mobile rapid skip ignores stale out-of-order palette results and keeps current track identity',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'theme_dynamic_cover': true,
          'theme_dynamic_glow': true,
          'settings_now_playing_style': 'ambientMesh',
        });

        final completers = <String, Completer<NowPlayingMeshPalette?>>{};
        NowPlayingPaletteService.debugExtractorOverride = (key) {
          final c = Completer<NowPlayingMeshPalette?>();
          completers[key.$1] = c;
          return c.future;
        };

        final tracks = List.generate(
          4,
          (i) => _track(i + 1, coverPath: '/covers/track_${i + 1}.png'),
        );
        final playback = _ControllablePlayback(
          PlaybackStateData(
            currentTrack: tracks.first,
            queue: tracks,
            currentIndex: 0,
            isPlaying: true,
            duration: const Duration(minutes: 3),
          ),
        );

        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(() => _StubLibrary(tracks)),
            playbackControllerProvider.overrideWith(() => playback),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));

        // Open mobile Now Playing screen.
        await tester.tap(find.byKey(const Key('floating_mini_player_bar')));
        await tester.pump(const Duration(milliseconds: 450));

        // Rapidly skip 0 -> 1 -> 2 -> 3.
        playback.switchTo(1);
        await tester.pump();
        playback.switchTo(2);
        await tester.pump();
        playback.switchTo(3);
        await tester.pump();

        // Complete track 4 first, then complete stale track 1 later.
        final finalPalette = NowPlayingPaletteService.fromColor(
          const Color(0xFF1B4FD8),
        );
        final stalePalette = NowPlayingPaletteService.fromColor(
          const Color(0xFFD91E36),
        );
        completers['/covers/track_4.png']?.complete(finalPalette);
        await tester.pump();
        completers['/covers/track_1.png']?.complete(stalePalette);
        completers['/covers/track_2.png']?.complete(stalePalette);
        completers['/covers/track_3.png']?.complete(stalePalette);
        await tester.pump(const Duration(milliseconds: 450));

        expect(find.text('Track 4'), findsWidgets);
        expect(find.text('Artist 4'), findsWidgets);
        expect(find.text('Track 1'), findsNothing);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  });
}
