import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/settings/appearance_settings_shared.dart';
import 'package:lirvelo/ui/settings/appearance_sub_screens.dart';
import 'package:lirvelo/ui/settings/now_playing_style_picker.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';
import 'package:lirvelo/ui/settings/theme_gallery_screen.dart';
import 'package:material_ui/material_ui.dart';

export 'package:lirvelo/ui/settings/appearance_sub_screens.dart'
    show InterfaceMotionSettingsScreen, SurfaceAndGlowSettingsScreen;

/// Board 08-2: Focused Appearance & Themes root sub-screen.
class AppearanceSettingsScreen extends ConsumerWidget {
  const AppearanceSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);
    final themeController = ref.read(themeControllerProvider.notifier);
    final appSettings = ref.watch(appSettingsProvider);
    final activePalette = LirveloThemePalette.findById(tokens.packId);
    final effectiveGlow = tokens.useDynamicCoverGlow
        ? appSettings.nowPlayingBgEffect
        : NowPlayingBgEffect.off;

    return SettingsSubScreenScaffold(
      title: strings.settingsCategoryAppearance,
      children: [
        const ThemeBrightnessModeBar(),
        const SizedBox(height: 16),

        // Palette row -> ThemeGalleryScreen (Board 09-1)
        InkWell(
          key: const Key('settings_open_theme_gallery_card'),
          borderRadius: BorderRadius.circular(tokens.cardRadius),
          onTap: () {
            Navigator.of(context).push(
              MotionMaterialPageRoute<void>(
                builder: (_) => const ThemeGalleryScreen(),
              ),
            );
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 12),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(tokens.radiusSm),
                  child: Container(
                    width: 52,
                    height: 36,
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: tokens.borderColor.withValues(alpha: 0.7),
                        width: 0.75,
                      ),
                    ),
                    child: Row(
                      children: [
                        for (final swatch in activePalette.paletteSwatches)
                          Expanded(child: Container(color: swatch)),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        strings.themeName(activePalette.id),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tokens.displayStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                          color: tokens.textColor,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${strings.themeGalleryTitle} · ${activePalette.wadaNumber}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontFeatures: kTabularFigures,
                          color: tokens.subtextColor,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  Icons.chevron_right_rounded,
                  color: tokens.subtextColor.withValues(alpha: 0.8),
                ),
              ],
            ),
          ),
        ),
        const SettingsHairlineDivider(),

        // Player style row with inline landscape preview -> unified bottom sheet (05-1)
        InkWell(
          key: const Key('settings_open_now_playing_style_row'),
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          onTap: () => showNowPlayingStyleSheet(
            context: context,
            ref: ref,
            strings: strings,
            tokens: tokens,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            strings.playerStyleSheetTitle,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: tokens.textColor,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${strings.nowPlayingStyleName(appSettings.nowPlayingStyle)} · ${strings.nowPlayingStyleShortDesc(appSettings.nowPlayingStyle)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: tokens.subtextColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      Icons.chevron_right_rounded,
                      color: tokens.subtextColor.withValues(alpha: 0.8),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: tokens.surfaceColor,
                    borderRadius: BorderRadius.circular(tokens.cardRadius),
                    border: Border.all(
                      color: tokens.borderColor.withValues(alpha: 0.45),
                      width: 0.75,
                    ),
                  ),
                  child: Row(
                    children: [
                      NowPlayingStylePreviewThumbnail(
                        style: appSettings.nowPlayingStyle,
                        tokens: tokens,
                        width: 64,
                        height: 44,
                        selected: true,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              strings.onboardingPreviewTrack,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tokens.displayStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: tokens.textColor,
                              ),
                            ),
                            Text(
                              strings.onboardingPreviewArtist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: tokens.subtextColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: tokens.accentColor,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          ActionIcons.play,
                          size: 18,
                          color: tokens.onAccentColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SettingsHairlineDivider(),

        // Progress bar row with live full-width preview -> bottom sheet (09-2)
        InkWell(
          key: const Key('settings_open_progress_bar_sheet_row'),
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          onTap: () => showProgressBarStyleSheet(
            context: context,
            ref: ref,
            strings: strings,
            tokens: tokens,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            strings.seekbarTitle,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: tokens.textColor,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            strings.progressBarStyleLabel(
                              tokens.progressBarStyle,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: tokens.subtextColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      Icons.chevron_right_rounded,
                      color: tokens.subtextColor.withValues(alpha: 0.8),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                StaticProgressBarPreview(
                  style: tokens.progressBarStyle,
                  tokens: tokens,
                  progress: 0.58,
                  height: 20,
                ),
              ],
            ),
          ),
        ),
        const SettingsHairlineDivider(),

        SwitchListTile(
          key: const Key('settings_pure_black_switch'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(
            strings.pureBlackTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Text(
            strings.pureBlackSubtitle,
            style: TextStyle(color: tokens.subtextColor, fontSize: 12),
          ),
          value: tokens.isPureBlack,
          activeThumbColor: tokens.accentColor,
          onChanged: themeController.setPureBlack,
        ),
        const SettingsHairlineDivider(),

        SwitchListTile(
          key: const Key('settings_dynamic_cover_theme_tile'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(
            strings.dynamicCoverThemeTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Text(
            strings.dynamicCoverThemeSubtitle,
            style: TextStyle(color: tokens.subtextColor, fontSize: 12),
          ),
          value: tokens.dynamicCoverTheme,
          activeThumbColor: tokens.accentColor,
          onChanged: themeController.setDynamicCoverTheme,
        ),
        const SettingsHairlineDivider(),

        _AppearanceNavRow(
          key: const Key('settings_surface_finish_row'),
          title: strings.surfaceFinishTitle,
          trailingValue: tokens.useLiquidGlass
              ? strings.surfaceFinishGlass
              : strings.surfaceFinishMatte,
          tokens: tokens,
          onTap: () {
            Navigator.of(context).push(
              MotionMaterialPageRoute<void>(
                builder: (_) => const SurfaceAndGlowSettingsScreen(),
              ),
            );
          },
        ),
        const SettingsHairlineDivider(),

        _AppearanceNavRow(
          key: const Key('settings_player_backdrop_row'),
          title: strings.nowPlayingBgTitle,
          trailingValue: strings.nowPlayingBgLabel(effectiveGlow),
          tokens: tokens,
          onTap: () {
            Navigator.of(context).push(
              MotionMaterialPageRoute<void>(
                builder: (_) => const SurfaceAndGlowSettingsScreen(),
              ),
            );
          },
        ),
        const SettingsHairlineDivider(),

        _AppearanceNavRow(
          key: const Key('settings_interface_motion_row'),
          title: strings.interfaceMotionTitle,
          subtitle: strings.interfaceMotionSubtitle,
          tokens: tokens,
          onTap: () {
            Navigator.of(context).push(
              MotionMaterialPageRoute<void>(
                builder: (_) => const InterfaceMotionSettingsScreen(),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _AppearanceNavRow extends StatelessWidget {
  const _AppearanceNavRow({
    super.key,
    required this.title,
    this.subtitle,
    this.trailingValue,
    required this.tokens,
    required this.onTap,
  });

  final String title;
  final String? subtitle;
  final String? trailingValue;
  final LirveloThemeTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(tokens.radiusMd),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 54),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: tokens.textColor,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (subtitle != null && subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: tokens.subtextColor,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (trailingValue != null && trailingValue!.isNotEmpty) ...[
                const SizedBox(width: 8),
                Flexible(
                  flex: 0,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 140),
                    child: Text(
                      trailingValue!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: tokens.subtextColor,
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: tokens.subtextColor.withValues(alpha: 0.8),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
