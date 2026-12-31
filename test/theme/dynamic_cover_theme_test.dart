import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/theme/dynamic_cover_theme_service.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/components/track_selection_badge.dart';
import 'package:lirvelo/ui/settings/settings_tab.dart';

Uint8List _solidRgbaBuffer(int r, int g, int b, {int pixelCount = 64}) {
  final bytes = Uint8List(pixelCount * 4);
  for (var i = 0; i < pixelCount; i++) {
    final offset = i * 4;
    bytes[offset] = r;
    bytes[offset + 1] = g;
    bytes[offset + 2] = b;
    bytes[offset + 3] = 255;
  }
  return bytes;
}

void main() {
  group('extractSeedColorFromRgba', () {
    test(
      'extracts matching hue family for saturated red, blue, and green',
      () async {
        final redSeed = await extractSeedColorFromRgba(
          _solidRgbaBuffer(220, 40, 40),
        );
        final redHue = Hct.fromInt(redSeed).hue;
        expect(redHue < 55.0 || redHue > 330.0, isTrue);

        final blueSeed = await extractSeedColorFromRgba(
          _solidRgbaBuffer(35, 95, 225),
        );
        final blueHue = Hct.fromInt(blueSeed).hue;
        expect(blueHue, inInclusiveRange(220.0, 295.0));

        final greenSeed = await extractSeedColorFromRgba(
          _solidRgbaBuffer(40, 185, 80),
        );
        final greenHue = Hct.fromInt(greenSeed).hue;
        expect(greenHue, inInclusiveRange(110.0, 175.0));
      },
    );

    test(
      'returns neutral fallback for pure grayscale or empty buffer',
      () async {
        final graySeed = await extractSeedColorFromRgba(
          _solidRgbaBuffer(128, 128, 128),
        );
        expect(graySeed, kDefaultDynamicFallbackSeed);

        final emptySeed = await extractSeedColorFromRgba(Uint8List(0));
        expect(emptySeed, kDefaultDynamicFallbackSeed);
      },
    );
  });

  group('applyDynamicSeedToTokens', () {
    const seeds = [
      0xFFD32F2F, // Red
      0xFF1976D2, // Blue
      0xFF2E7D32, // Green
      0xFFF9A825, // Bright yellow/amber (tests light-accent contrast guard)
      kDefaultDynamicFallbackSeed, // Grayscale fallback
    ];

    test('maintains WCAG AA >= 4.5 contrast in dark and light modes', () {
      final darkBase = LirveloThemePalette.wada255.dark.copyWith(
        cornerRadius: 18.0,
        reduceMotion: true,
        progressBarStyle: ProgressBarStyle.squiggly,
        showAlphabetScroller: false,
        dynamicCoverTheme: true,
      );
      final lightBase = LirveloThemePalette.wada255.light.copyWith(
        cornerRadius: 4.0,
        reduceMotion: false,
        progressBarStyle: ProgressBarStyle.segmented,
        showAlphabetScroller: true,
        dynamicCoverTheme: true,
      );

      for (final base in [darkBase, lightBase]) {
        for (final seed in seeds) {
          final derived = applyDynamicSeedToTokens(base: base, seedArgb: seed);

          expect(
            wcagContrastRatio(derived.textColor, derived.backgroundColor),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            wcagContrastRatio(derived.textColor, derived.surfaceColor),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            wcagContrastRatio(derived.onAccentColor, derived.accentColor),
            greaterThanOrEqualTo(4.5),
          );

          // Non-color user preferences remain intact.
          expect(derived.cornerRadius, base.cornerRadius);
          expect(derived.reduceMotion, base.reduceMotion);
          expect(derived.progressBarStyle, base.progressBarStyle);
          expect(derived.showAlphabetScroller, base.showAlphabetScroller);
          expect(derived.displayFontFamily, base.displayFontFamily);
          expect(derived.dynamicCoverTheme, isTrue);
          expect(derived.dynamicSeedArgb, seed);
        }
      }
    });
  });

  group('LirveloThemeTokens.lerpTokens', () {
    test('interpolates colors cleanly at t = 0.0, 0.5, and 1.0', () {
      final a = LirveloThemePalette.wada255.dark;
      final b = applyDynamicSeedToTokens(base: a, seedArgb: 0xFF1976D2);

      final at0 = LirveloThemeTokens.lerpTokens(a, b, 0.0);
      expect(at0.accentColor.toARGB32(), a.accentColor.toARGB32());
      expect(at0.backgroundColor.toARGB32(), a.backgroundColor.toARGB32());

      final atHalf = LirveloThemeTokens.lerpTokens(a, b, 0.5);
      expect(
        atHalf.accentColor.toARGB32(),
        Color.lerp(a.accentColor, b.accentColor, 0.5)!.toARGB32(),
      );
      expect(
        atHalf.surfaceColor.toARGB32(),
        Color.lerp(a.surfaceColor, b.surfaceColor, 0.5)!.toARGB32(),
      );

      final at1 = LirveloThemeTokens.lerpTokens(a, b, 1.0);
      expect(at1.accentColor.toARGB32(), b.accentColor.toARGB32());
      expect(at1.backgroundColor.toARGB32(), b.backgroundColor.toARGB32());
    });
  });

  group('ThemeController.setDynamicCoverTheme', () {
    test(
      'persists setting, re-derives on mode change, and reverts cleanly',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        SharedPreferences.setMockInitialValues({});

        final container = ProviderContainer();
        addTearDown(container.dispose);

        // Allow initial _initPrefs() microtasks to settle.
        container.read(themeControllerProvider);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final ctrl = container.read(themeControllerProvider.notifier);
        await ctrl.setThemeMode(ThemeMode.dark);

        expect(
          container.read(themeControllerProvider).dynamicCoverTheme,
          isFalse,
        );
        final staticDarkAccent = container
            .read(themeControllerProvider)
            .accentColor
            .toARGB32();

        await ctrl.setDynamicCoverTheme(true);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('theme_dynamic_cover'), isTrue);

        ctrl.applyDynamicCoverSeed(0xFFD32F2F);
        final dynamicDark = container.read(themeControllerProvider);
        expect(dynamicDark.dynamicCoverTheme, isTrue);
        expect(dynamicDark.dynamicSeedArgb, 0xFFD32F2F);
        expect(dynamicDark.accentColor.toARGB32(), isNot(staticDarkAccent));

        // Toggling Light mode while dynamic cover theme is active re-derives light colors.
        await ctrl.setThemeMode(ThemeMode.light);
        final dynamicLight = container.read(themeControllerProvider);
        expect(dynamicLight.isLight, isTrue);
        expect(dynamicLight.dynamicSeedArgb, 0xFFD32F2F);
        expect(
          dynamicLight.backgroundColor.toARGB32(),
          isNot(dynamicDark.backgroundColor.toARGB32()),
        );

        // Turning off dynamic cover theme reverts cleanly to static palette.
        await ctrl.setDynamicCoverTheme(false);
        await ctrl.setThemeMode(ThemeMode.dark);
        final reverted = container.read(themeControllerProvider);
        expect(reverted.dynamicCoverTheme, isFalse);
        expect(reverted.dynamicSeedArgb, isNull);
        expect(reverted.accentColor.toARGB32(), staticDarkAccent);
        expect(prefs.getBool('theme_dynamic_cover'), isFalse);
        ctrl.applyDynamicCoverSeed(0xFF00FF00);
        await ctrl.setDynamicCoverTheme(true);
        expect(container.read(themeControllerProvider).dynamicSeedArgb, isNull);
      },
    );
  });

  group('AnimationSpeed motion tokens & persistence', () {
    test('exposes fast, normal, relaxed, and off motion durations plus fluid curve & spring', () {
      final base = LirveloThemePalette.wada255.dark;

      expect(base.motionCurve, const Cubic(0.22, 1.0, 0.36, 1.0));
      final open = LirveloThemeTokens.spatialOpenSpring;
      final dismiss = LirveloThemeTokens.spatialDismissSpring;
      final effects = LirveloThemeTokens.effectsSpring;
      expect(open.mass, 1);
      expect(dismiss.mass, 1);
      expect(effects.mass, 1);
      expect(open.stiffness, 380);
      expect(open.damping, closeTo(31.19, 0.01));
      expect(dismiss.stiffness, 500);
      expect(effects.stiffness, 1600);
      expect(effects.damping, 80);

      final fast = base.copyWith(animationSpeed: AnimationSpeed.fast);
      expect(fast.motionFast, const Duration(milliseconds: 98));
      expect(fast.motionMedium, const Duration(milliseconds: 156));
      expect(fast.motionSlow, const Duration(milliseconds: 208));

      final normal = base.copyWith(animationSpeed: AnimationSpeed.normal);
      expect(normal.motionFast, const Duration(milliseconds: 150));
      expect(normal.motionMedium, const Duration(milliseconds: 240));
      expect(normal.motionSlow, const Duration(milliseconds: 320));

      final relaxed = base.copyWith(animationSpeed: AnimationSpeed.relaxed);
      expect(relaxed.motionFast, const Duration(milliseconds: 203));
      expect(relaxed.motionMedium, const Duration(milliseconds: 324));
      expect(relaxed.motionSlow, const Duration(milliseconds: 432));

      final off = base.copyWith(animationSpeed: AnimationSpeed.off);
      expect(off.motionFast, Duration.zero);
      expect(off.motionMedium, Duration.zero);
      expect(off.motionSlow, Duration.zero);

      final reduced = base.copyWith(
        animationSpeed: AnimationSpeed.relaxed,
        reduceMotion: true,
      );
      expect(reduced.motionFast, Duration.zero);
    });

    test('persists animationSpeed and syncs with reduceMotion', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});

      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(themeControllerProvider);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final ctrl = container.read(themeControllerProvider.notifier);
      await ctrl.setAnimationSpeed(AnimationSpeed.fast);
      expect(
        container.read(themeControllerProvider).animationSpeed,
        AnimationSpeed.fast,
      );
      expect(container.read(themeControllerProvider).reduceMotion, isFalse);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('theme_animation_speed'), AnimationSpeed.fast.index);

      await ctrl.setAnimationSpeed(AnimationSpeed.off);
      expect(container.read(themeControllerProvider).reduceMotion, isTrue);
      expect(prefs.getBool('theme_reduce_motion'), isTrue);
    });
  });

  group('TrackSelectionBadge & SettingsTab language hub', () {
    testWidgets('TrackSelectionBadge toggles check icon cleanly', (
      tester,
    ) async {
      final tokens = LirveloThemePalette.wada255.dark;

      await tester.pumpWidget(
        MaterialApp(
          theme: tokens.toThemeData(),
          home: Scaffold(
            body: Row(
              children: [
                TrackSelectionBadge(isSelected: false, tokens: tokens),
                TrackSelectionBadge(isSelected: true, tokens: tokens),
              ],
            ),
          ),
        ),
      );

      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    });

    testWidgets('SettingsTab top-level language tile switches locale', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'app_language': 'tr'});
      final tokens = LirveloThemePalette.wada255.dark;

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: tokens.toThemeData(),
            home: const SettingsTab(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final hubTile = find.byKey(const Key('settings_hub_language'));
      await tester.scrollUntilVisible(
        hubTile,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(hubTile);
      expect(hubTile, findsOneWidget);

      await tester.tap(hubTile);
      await tester.pumpAndSettle();

      final enOption = find.byKey(const Key('settings_language_option_en'));
      expect(enOption, findsOneWidget);
      await tester.tap(enOption);
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(SettingsTab)),
      );
      expect(container.read(appLanguageProvider), AppLanguage.en);
    });
  });
}
