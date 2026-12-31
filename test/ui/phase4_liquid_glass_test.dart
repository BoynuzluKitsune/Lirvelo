import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/backup_files.dart';
import 'package:lirvelo/core/backup_validator.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/desktop_library.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/theme/dynamic_cover_theme_service.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/components/lirvelo_glass_surface.dart';
import 'package:lirvelo/ui/mini_player/floating_mini_player.dart';
import 'package:lirvelo/ui/navigation/desktop_player.dart';
import 'package:lirvelo/ui/navigation/desktop_shell.dart';
import 'package:lirvelo/ui/navigation/main_navigation_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _StubLibrary extends LibraryController {
  _StubLibrary(this._tracks);
  final List<rust_lib.Track> _tracks;

  @override
  Future<LibraryState> build() async =>
      LibraryState(permission: 'granted', tracks: _tracks);
}

class _StubPlayback extends PlaybackController {
  _StubPlayback(this._initial);
  final PlaybackStateData _initial;

  @override
  Future<PlaybackStateData> build() async => _initial;
}

class _StubLyrics extends LyricsController {
  @override
  LyricsState build() => const LyricsState();
}

class _EmptyRoots extends DesktopRootsNotifier {
  @override
  Future<List<String>> build() async => const [];
}

rust_lib.Track _track({int id = 1}) => rust_lib.Track(
  id: id,
  path: '/music/$id.flac',
  title: 'Glass Track $id',
  artist: 'Artist $id',
  album: 'Album $id',
  durationMs: 240000,
  fileModified: 1,
  addedAt: 1,
  playCount: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Phase 4: Liquid Glass state & backup compatibility', () {
    test('defaults to false, persists across restarts, resets, and falls back on invalid pref', () async {
      SharedPreferences.setMockInitialValues({});
      final c1 = ProviderContainer();
      expect(c1.read(themeControllerProvider).useLiquidGlass, isFalse);
      await c1.read(themeControllerProvider.notifier).setUseLiquidGlass(true);
      expect(c1.read(themeControllerProvider).useLiquidGlass, isTrue);
      c1.dispose();

      final c2 = ProviderContainer();
      c2.read(themeControllerProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(c2.read(themeControllerProvider).useLiquidGlass, isTrue);
      await c2.read(themeControllerProvider.notifier).resetToDefaults();
      expect(c2.read(themeControllerProvider).useLiquidGlass, isFalse);
      c2.dispose();

      SharedPreferences.setMockInitialValues({'theme_liquid_glass': 'invalid'});
      final c3 = ProviderContainer();
      addTearDown(c3.dispose);
      c3.read(themeControllerProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(c3.read(themeControllerProvider).useLiquidGlass, isFalse);
    });

    test('BackupValidator allows, round-trips, and safely falls back theme_liquid_glass', () async {
      expect(
        BackupValidator.allowedSettingsKeys,
        contains('theme_liquid_glass'),
      );
      expect(BackupValidator.normalizeLiquidGlass(true), isTrue);
      expect(BackupValidator.normalizeLiquidGlass(false), isFalse);
      expect(BackupValidator.normalizeLiquidGlass('yes'), isFalse);
      expect(BackupValidator.normalizeLiquidGlass(1), isFalse);

      final dir = Directory.systemTemp.createTempSync('lirvelo_p4_backup_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File(p.join(dir.path, 'sonea_settings_99.json'));
      await writeSettingsBackupAtomically(file, {'theme_liquid_glass': true});
      final sanitized = await BackupValidator.validateAndSanitizeSettingsFile(
        file,
      );
      expect(sanitized['theme_liquid_glass'], isTrue);

      final invalid = BackupValidator.validateAndSanitizeSettingsJsonString(
        jsonEncode({'theme_liquid_glass': 'not_bool'}),
      );
      expect(invalid['theme_liquid_glass'], isFalse);

      final legacy = BackupValidator.validateAndSanitizeSettingsJsonString(
        jsonEncode({'skipSeconds': 15}),
      );
      expect(legacy.containsKey('theme_liquid_glass'), isFalse);

      final inspected = BackupValidator.inspectSettingsMap(
        {'theme_liquid_glass': true},
        const AppSettings().toJson(),
      );
      expect(inspected.settings['theme_liquid_glass'], isTrue);
    });
  });

  group('Phase 4: Contrast audit across all 10 palettes (Light / Dark / AMOLED)', () {
    test('guarantees >=4.5:1 text and >=3.0:1 UI over white, black, and saturated backdrops within visible glass alpha bands', () {
      expect(LirveloGlassSpec.defaultSigma, 18.0);
      for (final palette in LirveloThemePalette.all) {
        final variants = <LirveloThemeTokens>[
          palette.light,
          palette.dark,
          palette.dark.copyWith(isPureBlack: true).applyPureBlackIfNeeded(),
        ];
        for (final tokens in variants) {
          final spec = LirveloGlassSpec.resolve(tokens);
          if (tokens.isLight) {
            expect(
              spec.tintColor.a,
              inInclusiveRange(0.62, 0.70),
              reason: '${palette.id} light glass alpha',
            );
          } else {
            expect(
              spec.tintColor.a,
              inInclusiveRange(0.54, 0.62),
              reason: '${palette.id} dark/amoled glass alpha',
            );
          }
          for (final backdrop in LirveloGlassSpec.auditBackdrops) {
            final composited = Color.alphaBlend(spec.tintColor, backdrop);
            expect(
              wcagContrastRatio(spec.primaryFg, composited),
              greaterThanOrEqualTo(4.5),
              reason: '${palette.id} primary on $backdrop',
            );
            expect(
              wcagContrastRatio(spec.secondaryFg, composited),
              greaterThanOrEqualTo(4.5),
              reason: '${palette.id} secondary on $backdrop',
            );
            expect(
              wcagContrastRatio(spec.accentFg, composited),
              greaterThanOrEqualTo(3.0),
              reason: '${palette.id} accent on $backdrop',
            );
          }
        }
      }
    });
  });

  group('Phase 4: Selective BackdropFilter scoping & high-contrast fallback', () {
    testWidgets(
      'LirveloGlassSurface has 0 BackdropFilter when off or high-contrast, clips blur when on, and has 0 idle tickers',
      (tester) async {
        final tokens = LirveloThemePalette.wada255.dark;

        // Disabled (matte default).
        await tester.pumpWidget(
          MaterialApp(
            theme: tokens.toThemeData(),
            home: Scaffold(
              body: LirveloGlassSurface(
                enabled: false,
                tokens: tokens,
                borderRadius: BorderRadius.circular(16),
                child: const Text('Matte'),
              ),
            ),
          ),
        );
        expect(find.byType(BackdropFilter), findsNothing);
        expect(tester.hasRunningAnimations, isFalse);

        // Enabled with normal contrast -> clipped BackdropFilter, 0 idle tickers.
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('glass_on'),
            themeAnimationDuration: Duration.zero,
            theme: tokens.toThemeData(),
            home: Scaffold(
              body: LirveloGlassSurface(
                enabled: true,
                tokens: tokens,
                borderRadius: BorderRadius.circular(16),
                child: const Text('Glass'),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(BackdropFilter), findsOneWidget);
        expect(
          find.ancestor(
            of: find.byType(BackdropFilter),
            matching: find.byType(ClipRRect),
          ),
          findsOneWidget,
        );
        expect(tester.hasRunningAnimations, isFalse);

        // Enabled with high contrast -> falls back cleanly to opaque matte.
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('glass_hc'),
            themeAnimationDuration: Duration.zero,
            theme: tokens.toThemeData(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(highContrast: true),
              child: child!,
            ),
            home: Scaffold(
              body: LirveloGlassSurface(
                enabled: true,
                tokens: tokens,
                borderRadius: BorderRadius.circular(16),
                child: const Text('HighContrast'),
              ),
            ),
          ),
        );
        expect(find.byType(BackdropFilter), findsNothing);
        expect(tester.hasRunningAnimations, isFalse);
      },
    );

    testWidgets(
      'Android MainNavigationShell scopes glass strictly to dock + mini-player and falls back under high contrast without mutating pref',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final track = _track();
        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(() => _StubLibrary([track])),
            playbackControllerProvider.overrideWith(
              () => _StubPlayback(
                PlaybackStateData(
                  currentTrack: track,
                  queue: [track],
                  currentIndex: 0,
                  isPlaying: false,
                ),
              ),
            ),
            lyricsControllerProvider.overrideWith(_StubLyrics.new),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
        );
        addTearDown(container.dispose);

        final highContrast = ValueNotifier<bool>(false);
        addTearDown(highContrast.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: ValueListenableBuilder<bool>(
              valueListenable: highContrast,
              builder: (_, hc, _) => Consumer(
                builder: (_, ref, _) {
                  final theme = ref.watch(themeControllerProvider);
                  return MaterialApp(
                    themeAnimationDuration: Duration.zero,
                    theme: theme.toThemeData(),
                    builder: (context, child) => MediaQuery(
                      data: MediaQuery.of(context).copyWith(highContrast: hc),
                      child: child!,
                    ),
                    home: const MainNavigationShell(),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        // Matte-first default OFF -> 0 BackdropFilter.
        expect(container.read(themeControllerProvider).useLiquidGlass, isFalse);
        expect(find.byType(BackdropFilter), findsNothing);

        // Enable Liquid Glass -> strictly 2 grouped filters (dock + mini-player).
        await tester.runAsync(
          () => container
              .read(themeControllerProvider.notifier)
              .setUseLiquidGlass(true),
        );
        await tester.pump();
        expect(
          find.byKey(const Key('android_floating_chrome_backdrop_group')),
          findsOneWidget,
        );
        expect(find.byType(BackdropFilter), findsNWidgets(2));
        expect(
          find.descendant(
            of: find.byKey(const Key('floating_nav_dock')),
            matching: find.byType(BackdropFilter),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(FloatingMiniPlayer),
            matching: find.byType(BackdropFilter),
          ),
          findsOneWidget,
        );

        // High contrast -> 0 BackdropFilter while preserving saved pref == true.
        highContrast.value = true;
        await tester.pump();
        expect(find.byType(BackdropFilter), findsNothing);
        expect(container.read(themeControllerProvider).useLiquidGlass, isTrue);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Windows DesktopShell applies glass to top bar, bottom bar, and right panel (overlay & docked), never library tiles, and falls back when off or high-contrast',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        tester.view.physicalSize = const Size(960, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        SharedPreferences.setMockInitialValues({'theme_liquid_glass': true});
        final track = _track();
        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(() => _StubLibrary([track])),
            desktopRootsProvider.overrideWith(_EmptyRoots.new),
            playbackControllerProvider.overrideWith(
              () => _StubPlayback(
                PlaybackStateData(
                  currentTrack: track,
                  queue: [track],
                  currentIndex: 0,
                  isPlaying: false,
                ),
              ),
            ),
            lyricsControllerProvider.overrideWith(_StubLyrics.new),
            stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
          ],
        );
        addTearDown(container.dispose);

        container.read(themeControllerProvider);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        expect(container.read(themeControllerProvider).useLiquidGlass, isTrue);

        final highContrast = ValueNotifier<bool>(false);
        addTearDown(highContrast.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: ValueListenableBuilder<bool>(
              valueListenable: highContrast,
              builder: (_, hc, _) => Consumer(
                builder: (_, ref, _) {
                  final theme = ref.watch(themeControllerProvider);
                  return MaterialApp(
                    themeAnimationDuration: Duration.zero,
                    theme: theme.toThemeDataFor(Brightness.dark),
                    builder: (context, child) => MediaQuery(
                      data: MediaQuery.of(context).copyWith(highContrast: hc),
                      child: child!,
                    ),
                    home: Scaffold(
                      body: DesktopShell(
                        index: 0,
                        select: (_) {},
                        pages: const [
                          SizedBox.shrink(),
                          SizedBox.shrink(),
                          SizedBox.shrink(),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        // Bars visibly render frosted glass when enabled.
        expect(
          find.descendant(
            of: find.byKey(const Key('desktop_top_bar_glass')),
            matching: find.byType(BackdropFilter),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('desktop_bottom_bar_glass')),
            matching: find.byType(BackdropFilter),
          ),
          findsOneWidget,
        );

        // Open transient overlay right panel at 960x640 -> BackdropFilter active.
        await tester.tap(find.byTooltip('Queue'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(DesktopRightPanel), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(DesktopRightPanel),
            matching: find.byType(BackdropFilter),
          ),
          findsOneWidget,
        );

        // Resize to docked desktop (1280x800) -> docked right panel also has BackdropFilter.
        tester.view.physicalSize = const Size(1280, 800);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(DesktopRightPanel), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(DesktopRightPanel),
            matching: find.byType(BackdropFilter),
          ),
          findsOneWidget,
        );
        expect(find.byType(BackdropFilter), findsNWidgets(3));

        // High contrast -> 0 BackdropFilter across the entire shell.
        highContrast.value = true;
        await tester.pump();
        expect(find.byType(BackdropFilter), findsNothing);

        // Normal contrast + disabled pref -> 0 BackdropFilter.
        highContrast.value = false;
        await tester.runAsync(
          () => container
              .read(themeControllerProvider.notifier)
              .setUseLiquidGlass(false),
        );
        await tester.pump();
        expect(find.byType(BackdropFilter), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
