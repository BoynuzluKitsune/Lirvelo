import 'package:lirvelo/ui/components/motion_tween.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/settings/appearance_settings_shared.dart';

/// Shared 3-segment independent brightness selector (`System | Light | Dark`).
class ThemeBrightnessModeBar extends ConsumerWidget {
  const ThemeBrightnessModeBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = LirveloThemeTokens.of(context);
    final themeMode = ref.watch(
      themeControllerProvider.select((s) => s.themeMode),
    );
    final themeController = ref.read(themeControllerProvider.notifier);
    final strings = ref.watch(stringsProvider);

    return Container(
      key: const Key('theme_mode_selector_bar'),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: tokens.surfaceColor,
        borderRadius: BorderRadius.circular(tokens.controlRadius),
        border: Border.all(color: tokens.borderColor.withValues(alpha: 0.75)),
      ),
      child: Row(
        children: [
          _segment(
            key: const Key('theme_mode_btn_system'),
            label: strings.modeSystem,
            icon: Icons.brightness_auto_rounded,
            selected: themeMode == ThemeMode.system,
            tokens: tokens,
            onTap: () => themeController.setThemeMode(ThemeMode.system),
          ),
          _segment(
            key: const Key('theme_mode_btn_light'),
            label: strings.modeLight,
            icon: Icons.light_mode_rounded,
            selected: themeMode == ThemeMode.light,
            tokens: tokens,
            onTap: () => themeController.setThemeMode(ThemeMode.light),
          ),
          _segment(
            key: const Key('theme_mode_btn_dark'),
            label: strings.modeDark,
            icon: Icons.dark_mode_rounded,
            selected: themeMode == ThemeMode.dark,
            tokens: tokens,
            onTap: () => themeController.setThemeMode(ThemeMode.dark),
          ),
        ],
      ),
    );
  }

  Widget _segment({
    required Key key,
    required String label,
    required IconData icon,
    required bool selected,
    required LirveloThemeTokens tokens,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        child: GestureDetector(
          key: key,
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: MotionSelectionSurface(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            decoration: BoxDecoration(
              color: selected
                  ? tokens.accentColor.withValues(alpha: 0.16)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(
                (tokens.controlRadius - 4.0).clamp(2.0, 26.0),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  icon,
                  size: 15,
                  color: selected ? tokens.accentColor : tokens.subtextColor,
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected ? tokens.accentColor : tokens.subtextColor,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Dedicated full-screen 2-column gallery for all 10 Sanzo Wada 4-color palettes
/// with live Dark / Light / System mode switching.
class ThemeGalleryScreen extends ConsumerWidget {
  const ThemeGalleryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = LirveloThemeTokens.of(context);
    final themeController = ref.read(themeControllerProvider.notifier);
    final strings = ref.watch(stringsProvider);
    final activeBrightness = Theme.of(context).brightness;

    return Scaffold(
      backgroundColor: tokens.backgroundColor,
      appBar: AppBar(
        backgroundColor: tokens.backgroundColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          icon: Icon(Icons.arrow_back_rounded, color: tokens.textColor),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          strings.themeGalleryTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: tokens.displayStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
            color: tokens.textColor,
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 6, 16, 6),
              child: ThemeBrightnessModeBar(),
            ),
            Expanded(
              child: ListView(
                key: const Key('wada_theme_gallery_grid'),
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                children: [
                  AppearanceLivePreviewStrip(tokens: tokens, strings: strings),
                  const SizedBox(height: 12),
                  Text(
                    strings.themeCollectionSubtitle,
                    style: tokens.bodyStyle(
                      fontSize: 12,
                      color: tokens.subtextColor,
                    ),
                  ),
                  const SizedBox(height: 12),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final textScale =
                          MediaQuery.textScalerOf(context).scale(12.0) / 12.0;
                      final singleColumn =
                          constraints.maxWidth < 300 || textScale >= 1.8;
                      final palettes = LirveloThemePalette.all;
                      if (singleColumn) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var i = 0; i < palettes.length; i++) ...[
                              if (i > 0) const SizedBox(height: 10),
                              WadaPaletteCard(
                                key: Key('wada_theme_card_${palettes[i].id}'),
                                palette: palettes[i],
                                tokens: tokens.copyWith(
                                  themeMode:
                                      activeBrightness == Brightness.light
                                      ? ThemeMode.light
                                      : ThemeMode.dark,
                                ),
                                strings: strings,
                                selected: palettes[i].id == tokens.packId,
                                onSelect: () =>
                                    themeController.selectPack(palettes[i].id),
                              ),
                            ],
                          ],
                        );
                      }
                      final rowCount = (palettes.length + 1) ~/ 2;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var row = 0; row < rowCount; row++) ...[
                            if (row > 0) const SizedBox(height: 10),
                            IntrinsicHeight(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Expanded(
                                    child: WadaPaletteCard(
                                      key: Key(
                                        'wada_theme_card_${palettes[row * 2].id}',
                                      ),
                                      palette: palettes[row * 2],
                                      tokens: tokens,
                                      strings: strings,
                                      selected:
                                          palettes[row * 2].id == tokens.packId,
                                      onSelect: () => themeController
                                          .selectPack(palettes[row * 2].id),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  if (row * 2 + 1 < palettes.length)
                                    Expanded(
                                      child: WadaPaletteCard(
                                        key: Key(
                                          'wada_theme_card_${palettes[row * 2 + 1].id}',
                                        ),
                                        palette: palettes[row * 2 + 1],
                                        tokens: tokens,
                                        strings: strings,
                                        selected:
                                            palettes[row * 2 + 1].id ==
                                            tokens.packId,
                                        onSelect: () =>
                                            themeController.selectPack(
                                              palettes[row * 2 + 1].id,
                                            ),
                                      ),
                                    )
                                  else
                                    const Spacer(),
                                ],
                              ),
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
