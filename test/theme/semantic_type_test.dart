import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:lirvelo/ui/navigation/desktop_brand.dart';

void main() {
  configureLirveloOfflineFonts();
  final t = LirveloThemePalette.wada255.light;
  test('semantic weights use bundled faces or matching weight axes', () {
    for (final p in LirveloThemePalette.all) {
      for (final role in LirveloType.values) {
        final style = p.dark.textStyleFor(role);
        expect(style.fontFamilyFallback, contains('Noto Sans CJK JP'));
        final weight = style.fontWeight!.value;
        switch (style.fontFamily) {
          case 'Inter':
            expect(weight, isIn([400, 500, 600]));
          case 'Plus Jakarta Sans':
            expect(weight, isIn([600, 700]));
          default:
            expect(style.fontVariations, [
              ui.FontVariation.weight(weight.toDouble()),
            ]);
        }
      }
    }
    expect(t.textStyleFor(LirveloType.metadata).fontFamily, 'Inter');
    expect(
      t.textStyleFor(LirveloType.timestamp).fontFeatures,
      contains(const ui.FontFeature.tabularFigures()),
    );
    expect(t.textStyleFor(LirveloType.pageTitle, desktop: true).fontSize, 32);
    expect(t.textStyleFor(LirveloType.pageTitle).height, 34 / 28);
    expect(t.textStyleFor(LirveloType.playerLabel).letterSpacing, 2);
    expect(
      [ActionIcons.standard, ActionIcons.primaryPlayback, ActionIcons.target],
      [24, 32, 48],
    );
    expect(
      [
        ActionIcons.desktopStandard,
        ActionIcons.desktopPrimaryPlayback,
        ActionIcons.desktopTarget,
      ],
      [20, 28, 32],
    );
  });
  test('tonal correction preserves accessible colors and custom hue', () {
    const accent = Color(0xffe27644);
    final custom = t.copyWith(accentColor: accent);
    expect(custom.foregroundOn(Colors.black), accent);
    final fixed = custom.foregroundOn(Colors.white);
    expect(fixed, isNot(Colors.black));
    expect(
      HSVColor.fromColor(fixed).hue,
      closeTo(HSVColor.fromColor(accent).hue, 0.1),
    );
    expect(1.05 / (fixed.computeLuminance() + 0.05), greaterThanOrEqualTo(4.5));
    expect(custom.accentColor, accent);
    for (final v in [
      t,
      LirveloThemePalette.wada331.dark,
      LirveloThemePalette.wada288.light,
    ]) {
      final bg = v.selectedSurface;
      final fg = v.foregroundOn(bg);
      expect(fg, isNot(isIn([Colors.white, Colors.black])));
    }
  });
  for (final language in AppLanguage.values) {
    for (final scale in [1.0, 1.5, 2.0]) {
      testWidgets('library roles and selected tabs $language $scale', (
        tester,
      ) async {
        final strings = AppStrings(language);
        await tester.pumpWidget(
          MaterialApp(
            theme: t.toThemeData(),
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: Scaffold(
                body: SizedBox(
                  width: 320,
                  child: Column(
                    children: [
                      Text(
                        strings.libraryTitle,
                        style: t.textStyleFor(LirveloType.pageTitle),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      DesktopPillTabs<int>(
                        items: [
                          (0, strings.subTabAlbums),
                          (1, strings.subTabArtists),
                        ],
                        selected: 0,
                        onSelected: (_) {},
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        expect(
          tester.getSize(find.text(strings.libraryTitle)).height,
          closeTo(34 * scale, 1),
        );
        expect(
          tester.widget<Text>(find.text(strings.subTabAlbums)).style!.color,
          t.foregroundOn(t.elevatedSurfaceColor),
        );
        expect(tester.takeException(), isNull);
      });
    }
  }
}
