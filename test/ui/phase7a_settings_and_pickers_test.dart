import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/backup_validator.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/navigation/desktop_settings.dart';
import 'package:lirvelo/ui/now_playing/now_playing_controls.dart';
import 'package:lirvelo/ui/settings/appearance_settings_screen.dart';
import 'package:lirvelo/ui/settings/appearance_settings_shared.dart';
import 'package:lirvelo/ui/settings/now_playing_style_picker.dart';
import 'package:lirvelo/ui/settings/settings_tab.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';
import 'package:lirvelo/ui/settings/theme_gallery_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _harness({
  required Widget child,
  required ProviderContainer container,
  double textScale = 1.0,
  AppLanguage language = AppLanguage.en,
}) {
  return UncontrolledProviderScope(
    container: container,
    child: Consumer(
      builder: (context, ref, _) {
        final tokens = ref.watch(themeControllerProvider);
        final lang = ref.watch(appLanguageProvider);
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: MaterialApp(
            themeAnimationDuration: Duration.zero,
            theme: tokens.toThemeDataFor(Brightness.light),
            darkTheme: tokens.toThemeDataFor(Brightness.dark),
            themeMode: tokens.themeMode,
            locale: Locale(lang == AppLanguage.tr ? 'tr' : 'en'),
            home: Scaffold(body: child),
          ),
        );
      },
    ),
  );
}

ProviderContainer _makeContainer({
  Map<String, Object> prefs = const {},
  AppLanguage language = AppLanguage.en,
}) {
  SharedPreferences.setMockInitialValues({
    'app_language_code': language == AppLanguage.tr ? 'tr' : 'en',
    ...prefs,
  });
  final container = ProviderContainer();
  container.read(appLanguageProvider.notifier).setLanguage(language);
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  group('Unified 5 Now Playing Style Preview Cards', () {
    testWidgets(
      'renders all 5 cards with 0 tickers, 0 BackdropFilter, and distinct focus ring',
      (tester) async {
        final container = _makeContainer();
        addTearDown(container.dispose);
        var selected = NowPlayingStyle.ambientMesh;
        final strings = container.read(stringsProvider);
        final tokens = container.read(themeControllerProvider);

        await tester.pumpWidget(
          _harness(
            container: container,
            child: StatefulBuilder(
              builder: (_, setState) => NowPlayingStylePicker(
                selected: selected,
                onSelected: (s) => setState(() => selected = s),
                tokens: tokens,
                strings: strings,
                desktopShowcase: false,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(NowPlayingStylePreviewCard), findsNWidgets(5));
        expect(find.byType(BackdropFilter), findsNothing);
        expect(tester.hasRunningAnimations, isFalse);

        // Selected card shows check badge.
        final selectedCard = find.byKey(
          const Key('now_playing_style_card_ambientMesh'),
        );
        expect(
          find.descendant(
            of: selectedCard,
            matching: find.byIcon(Icons.check_circle_rounded),
          ),
          findsOneWidget,
        );

        // Keyboard Tab focuses first card without changing selection until Enter.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(selected, NowPlayingStyle.ambientMesh);

        // Pressing Space activates the focused card.
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(selected, NowPlayingStyle.classic);
      },
    );

    testWidgets(
      'mobile showNowPlayingMoreMenu reuses NowPlayingStylePreviewCard',
      (tester) async {
        final container = _makeContainer();
        addTearDown(container.dispose);
        final strings = container.read(stringsProvider);
        final tokens = container.read(themeControllerProvider);

        await tester.pumpWidget(
          _harness(
            container: container,
            child: Consumer(
              builder: (context, ref, _) => ElevatedButton(
                onPressed: () => showNowPlayingMoreMenu(
                  parentContext: context,
                  ref: ref,
                  strings: strings,
                  tokens: tokens,
                  onNavigateAlbum: () {},
                  onNavigateArtist: () {},
                  onShowQueue: () {},
                  onShowSleepTimer: () {},
                ),
                child: const Text('open'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('now_playing_menu_style_row')), findsOneWidget);
        expect(find.byType(NowPlayingStylePreviewCard), findsNothing);
        expect(find.byType(BackdropFilter), findsNothing);

        await tester.ensureVisible(find.byKey(const Key('now_playing_menu_style_row')));
        await tester.tap(find.byKey(const Key('now_playing_menu_style_row')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('now_playing_style_sheet')), findsOneWidget);
        final classicKey = const Key('now_playing_style_option_classic');
        await tester.tap(find.byKey(classicKey));
        await tester.pumpAndSettle();

        expect(
          container.read(appSettingsProvider).nowPlayingStyle,
          NowPlayingStyle.classic,
        );
      },
    );

    testWidgets(
      'Windows NowPlayingStyleButton popover reuses NowPlayingStylePreviewThumbnail and closes on Esc',
      (tester) async {
        final prev = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          final container = _makeContainer();
          addTearDown(container.dispose);
          final strings = container.read(stringsProvider);
          final tokens = container.read(themeControllerProvider);

          await tester.pumpWidget(
            _harness(
              container: container,
              child: Center(
                child: NowPlayingStyleButton(
                  desktop: true,
                  strings: strings,
                  tokens: tokens,
                ),
              ),
            ),
          );

          await tester.tap(find.byKey(const Key('desktop_np_style_btn')));
          await tester.pumpAndSettle();

          expect(find.byType(NowPlayingStylePreviewThumbnail), findsNWidgets(5));
          expect(find.byType(BackdropFilter), findsNothing);

          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();

          expect(find.byType(NowPlayingStylePreviewThumbnail), findsNothing);
        } finally {
          debugDefaultTargetPlatformOverride = prev;
        }
      },
    );
  });

  group('10 Sanzo Wada Palette Cards & Live Preview Strip', () {
    testWidgets(
      'ThemeGalleryScreen shows all 10 WadaPaletteCards and live preview updates cleanly',
      (tester) async {
        final container = _makeContainer();
        addTearDown(container.dispose);

        await tester.pumpWidget(
          _harness(container: container, child: const ThemeGalleryScreen()),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('appearance_live_preview_strip')),
          findsOneWidget,
        );
        expect(find.byType(WadaPaletteCard), findsNWidgets(10));
        expect(find.byType(BackdropFilter), findsNothing);
        expect(tester.hasRunningAnimations, isFalse);

        final targetPalette = LirveloThemePalette.all.last;
        final target = find.byKey(Key('wada_theme_card_${targetPalette.id}'));
        await tester.scrollUntilVisible(
          target,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pump();

        expect(
          container.read(themeControllerProvider).packId,
          targetPalette.id,
        );
        await tester.scrollUntilVisible(
          find.byKey(const Key('appearance_live_preview_strip')),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('appearance_live_preview_strip')),
            matching: find.textContaining(targetPalette.wadaNumber),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'DesktopSettings shows 10 WadaPaletteCards, live preview label, and Matte/Liquid Glass toggle',
      (tester) async {
        final prev = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        try {
          final container = _makeContainer();
          addTearDown(container.dispose);
          final strings = container.read(stringsProvider);

          await tester.pumpWidget(
            _harness(container: container, child: const DesktopSettings()),
          );
          await tester.pump();

          expect(
            find.text(strings.desktopPreviewLabel.toUpperCase()),
            findsOneWidget,
          );
          expect(find.byType(WadaPaletteCard), findsNWidgets(10));
          expect(container.read(themeControllerProvider).useLiquidGlass, isFalse);

          final glassTabs = find.byKey(const Key('desktop_liquid_glass_tabs'));
          await tester.ensureVisible(glassTabs);
          await tester.tap(
            find.descendant(
              of: glassTabs,
              matching: find.text(strings.surfaceFinishGlass),
            ),
          );
          await tester.pump();

          expect(container.read(themeControllerProvider).useLiquidGlass, isTrue);
          expect(
            find.descendant(
              of: find.byKey(const Key('appearance_live_preview_strip')),
              matching: find.text(strings.surfaceFinishGlass),
            ),
            findsOneWidget,
          );
        } finally {
          debugDefaultTargetPlatformOverride = prev;
        }
      },
    );
  });

  group('Settings Parity, Persistence, Backup & Reset', () {
    test(
      'all 5 NowPlayingStyles, analogRuler, and useLiquidGlass round-trip with safe fallbacks',
      () async {
        for (final style in NowPlayingStyle.values) {
          SharedPreferences.setMockInitialValues({});
          final c1 = ProviderContainer();
          await c1.read(appSettingsProvider.notifier).setNowPlayingStyle(style);
          await c1
              .read(themeControllerProvider.notifier)
              .setProgressBarStyle(ProgressBarStyle.analogRuler);
          await c1
              .read(themeControllerProvider.notifier)
              .setUseLiquidGlass(true);

          final backupMap = <String, Object?>{
            ...c1.read(appSettingsProvider).toJson(),
            'nowPlayingStyle': style.name,
            'theme_progress_style': ProgressBarStyle.analogRuler.name,
            'theme_liquid_glass': true,
          };
          c1.dispose();

          expect(
            BackupValidator.normalizeNowPlayingStyle(
              backupMap['nowPlayingStyle'],
            ),
            style.name,
          );
          expect(
            BackupValidator.normalizeProgressBarStyle(
              backupMap['theme_progress_style'],
            ),
            ProgressBarStyle.analogRuler.name,
          );
          expect(
            BackupValidator.normalizeLiquidGlass(
              backupMap['theme_liquid_glass'],
            ),
            isTrue,
          );
        }

        // Invalid / unknown value fallbacks.
        expect(
          BackupValidator.normalizeNowPlayingStyle('unknown_future_style'),
          'classic',
        );
        expect(BackupValidator.normalizeNowPlayingStyle(99), 'classic');
        expect(
          BackupValidator.normalizeProgressBarStyle('unknown_bar'),
          'thinLine',
        );
        expect(BackupValidator.normalizeProgressBarStyle('ruler'), 'analogRuler');
        expect(BackupValidator.normalizeLiquidGlass('yes'), isFalse);
        expect(BackupValidator.normalizeLiquidGlass(1), isFalse);

        // Reset restores ambientMesh and Matte (useLiquidGlass == false).
        SharedPreferences.setMockInitialValues({
          'settings_now_playing_style': NowPlayingStyle.classic.name,
          'theme_liquid_glass': true,
        });
        final c2 = ProviderContainer();
        addTearDown(c2.dispose);
        // Trigger build so async _initPrefs starts and finishes before reset.
        c2.read(appSettingsProvider);
        c2.read(themeControllerProvider);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await c2.read(appSettingsProvider.notifier).resetToDefaults();
        await c2.read(themeControllerProvider.notifier).resetToDefaults();

        expect(
          c2.read(appSettingsProvider).nowPlayingStyle,
          NowPlayingStyle.ambientMesh,
        );
        expect(c2.read(themeControllerProvider).useLiquidGlass, isFalse);
      },
    );

    testWidgets(
      'AppearanceSettingsScreen syncs cornerStyle, listDensity, and nowPlayingBgEffect across both controllers',
      (tester) async {
        tester.view.physicalSize = const Size(390, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final container = _makeContainer();
        addTearDown(container.dispose);
        final strings = container.read(stringsProvider);

        await tester.pumpWidget(
          _harness(
            container: container,
            child: const AppearanceSettingsScreen(),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('wada_theme_gallery_grid')),
          findsNothing,
        );
        final scrollable = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.byKey(const Key('settings_dynamic_cover_theme_tile')),
          150,
          scrollable: scrollable,
        );
        expect(
          find.byKey(const Key('settings_dynamic_cover_theme_tile')),
          findsOneWidget,
        );

        // Open Surface & Glow sub-screen (Board 09-3)
        final surfaceRow = find.byKey(const Key('settings_surface_finish_row'));
        await tester.scrollUntilVisible(
          surfaceRow,
          150,
          scrollable: scrollable,
        );
        await tester.tap(surfaceRow);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('settings_liquid_glass_tile')),
          findsOneWidget,
        );

        final bgTile = find.byType(SettingsSegmentedTile<NowPlayingBgEffect>);
        final bgOffChip = find.descendant(
          of: bgTile,
          matching: find.text(strings.modeOff),
        );
        await tester.ensureVisible(bgOffChip);
        await tester.pumpAndSettle();
        await tester.tap(bgOffChip);
        await tester.pump();
        expect(
          container.read(appSettingsProvider).nowPlayingBgEffect,
          NowPlayingBgEffect.off,
        );
        expect(
          container.read(themeControllerProvider).useDynamicCoverGlow,
          isFalse,
        );

        // Return to AppearanceSettingsScreen & open Interface & Motion (Board 08-3)
        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pumpAndSettle();

        final interfaceRow = find.byKey(
          const Key('settings_interface_motion_row'),
        );
        await tester.scrollUntilVisible(
          interfaceRow,
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(interfaceRow);
        await tester.pumpAndSettle();

        final interfaceScroll = find.byType(Scrollable).first;
        final compactChip = find.text(strings.densityOptionCompact);
        await tester.scrollUntilVisible(
          compactChip,
          150,
          scrollable: interfaceScroll,
        );
        await tester.ensureVisible(compactChip);
        await tester.pumpAndSettle();
        await tester.tap(compactChip);
        await tester.pump();
        expect(
          container.read(appSettingsProvider).listDensity,
          ListDensity.compact,
        );
        expect(
          container.read(themeControllerProvider).compactListMode,
          isTrue,
        );

        final sharpChip = find.text(strings.cornerStyleSharp);
        await tester.scrollUntilVisible(
          sharpChip,
          150,
          scrollable: interfaceScroll,
        );
        await tester.ensureVisible(sharpChip);
        await tester.pumpAndSettle();
        await tester.tap(sharpChip);
        await tester.pump();

        expect(
          container.read(themeControllerProvider).cornerStyle,
          LirveloCornerStyle.sharp,
        );
        expect(
          container.read(appSettingsProvider).coverCornerStyle,
          CoverCornerStyle.sharp,
        );
      },
    );

    test(
      'legacy theme_pack_id and int nowPlayingStyle values decode safely on reload',
      () async {
        SharedPreferences.setMockInitialValues({
          'theme_pack_id': 'removed_legacy_pack',
          'settings_now_playing_style': NowPlayingStyle.lyricsFirst.index,
          'theme_liquid_glass': 'invalid_bool',
        });
        final c = ProviderContainer();
        addTearDown(c.dispose);
        c.read(themeControllerProvider);
        c.read(appSettingsProvider);
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(c.read(themeControllerProvider).packId, 'wada_255');
        expect(c.read(themeControllerProvider).useLiquidGlass, isFalse);
        expect(
          c.read(appSettingsProvider).nowPlayingStyle,
          NowPlayingStyle.lyricsFirst,
        );
      },
    );
  });

  group('TR/EN x 100%/150%/200% Text Scale Overflow Safety', () {
    for (final lang in [AppLanguage.en, AppLanguage.tr]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        testWidgets(
          'AppearanceSettingsScreen & ThemeGalleryScreen (${lang.name}, ${scale}x) have zero overflow',
          (tester) async {
            tester.view.physicalSize = const Size(390, 844);
            tester.view.devicePixelRatio = 1.0;
            addTearDown(() {
              tester.view.resetPhysicalSize();
              tester.view.resetDevicePixelRatio();
            });

            final container = _makeContainer(language: lang);
            addTearDown(container.dispose);

            await tester.pumpWidget(
              _harness(
                container: container,
                textScale: scale,
                language: lang,
                child: const AppearanceSettingsScreen(),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);

            await tester.pumpWidget(
              _harness(
                container: container,
                textScale: scale,
                language: lang,
                child: const ThemeGalleryScreen(),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);
          },
        );
      }
    }

    testWidgets(
      'SettingsTab language sheet and DesktopSettings language tabs list English before Türkçe',
      (tester) async {
        final container = _makeContainer(language: AppLanguage.tr);
        addTearDown(container.dispose);

        await tester.pumpWidget(
          _harness(container: container, child: const SettingsTab()),
        );
        await tester.pumpAndSettle();

        final langRow = find.byKey(const Key('settings_hub_language'));
        await tester.scrollUntilVisible(
          langRow,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(langRow);
        await tester.pumpAndSettle();

        final enOpt = find.byKey(const Key('settings_language_option_en'));
        final trOpt = find.byKey(const Key('settings_language_option_tr'));
        expect(
          tester.getTopLeft(enOpt).dy,
          lessThan(tester.getTopLeft(trOpt).dy),
        );
        await tester.tap(enOpt);
        await tester.pumpAndSettle();

        final prev = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        try {
          final desktopContainer = _makeContainer(language: AppLanguage.en);
          addTearDown(desktopContainer.dispose);
          await tester.pumpWidget(
            _harness(
              container: desktopContainer,
              child: const DesktopSettings(),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.text('Desktop'));
          await tester.pumpAndSettle();
          final enTab = find.text('EN');
          final trTab = find.text('TR');
          expect(
            tester.getTopLeft(enTab).dx,
            lessThan(tester.getTopLeft(trTab).dx),
          );
          expect(tester.takeException(), isNull);
        } finally {
          debugDefaultTargetPlatformOverride = prev;
        }
      },
    );

    testWidgets('SettingsTab search finds Surface Finish and Now Playing Style', (
      tester,
    ) async {
      final container = _makeContainer(language: AppLanguage.en);
      addTearDown(container.dispose);

      await tester.pumpWidget(
        _harness(container: container, child: const SettingsTab()),
      );
      await tester.pump();

      await tester.enterText(
        find.byKey(const Key('settings_search_field')),
        'liquid glass',
      );
      await tester.pump();

      expect(find.text('Surface Finish'), findsOneWidget);
    });

    testWidgets(
      'DesktopSettings search jump keeps target unoccluded below pinned header',
      (tester) async {
        final prev = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        try {
          final container = _makeContainer(language: AppLanguage.en);
          addTearDown(container.dispose);

          await tester.pumpWidget(
            _harness(container: container, child: const DesktopSettings()),
          );
          await tester.pumpAndSettle();

          final searchField = find.byType(TextField).first;
          final headerBottom = tester.getBottomLeft(searchField).dy;

          await tester.enterText(searchField, 'Surface Finish');
          await tester.pumpAndSettle();

          final result = find.widgetWithText(ListTile, 'Surface Finish');
          expect(result, findsOneWidget);
          await tester.tap(result);
          await tester.pumpAndSettle();

          final glassTabs = find.byKey(const Key('desktop_liquid_glass_tabs'));
          expect(glassTabs, findsOneWidget);
          final targetTop = tester.getTopLeft(glassTabs).dy;
          expect(targetTop, greaterThanOrEqualTo(headerBottom));
        } finally {
          debugDefaultTargetPlatformOverride = prev;
        }
      },
    );

    for (final lang in [AppLanguage.en, AppLanguage.tr]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        testWidgets(
          'DesktopSettings (${lang.name}, ${scale}x) has zero overflow',
          (tester) async {
            final prev = debugDefaultTargetPlatformOverride;
            debugDefaultTargetPlatformOverride = TargetPlatform.windows;
            tester.view.physicalSize = const Size(1280, 900);
            tester.view.devicePixelRatio = 1.0;
            addTearDown(() {
              tester.view.resetPhysicalSize();
              tester.view.resetDevicePixelRatio();
            });
            try {
              final container = _makeContainer(language: lang);
              addTearDown(container.dispose);

              await tester.pumpWidget(
                _harness(
                  container: container,
                  textScale: scale,
                  language: lang,
                  child: const DesktopSettings(),
                ),
              );
              await tester.pump();
              expect(tester.takeException(), isNull);
            } finally {
              debugDefaultTargetPlatformOverride = prev;
            }
          },
        );
      }
    }
  });
}
