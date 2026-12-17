import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/settings/now_playing_style_picker.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';
import 'package:lirvelo/ui/settings/theme_gallery_screen.dart';

class AppearanceSettingsScreen extends ConsumerWidget {
  const AppearanceSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);
    final themeController = ref.read(themeControllerProvider.notifier);
    final appSettings = ref.watch(appSettingsProvider);
    final settingsCtrl = ref.read(appSettingsProvider.notifier);
    final activePalette = LirveloThemePalette.findById(tokens.packId);

    return SettingsSubScreenScaffold(
      title: strings.settingsCategoryAppearance,
      children: [
        const ThemeBrightnessModeBar(),
        const SizedBox(height: 12),

        // Active Sanzo Wada Theme Entry Card -> ThemeGalleryScreen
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
          child: Container(
            padding: const EdgeInsets.all(13),
            decoration: BoxDecoration(
              color: tokens.surfaceColor,
              borderRadius: BorderRadius.circular(tokens.cardRadius),
              border: Border.all(
                color: tokens.borderColor.withValues(alpha: 0.78),
                width: 0.75,
              ),
            ),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(tokens.radiusSm),
                  child: Container(
                    width: 56,
                    height: 44,
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: tokens.borderColor.withValues(alpha: 0.8),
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
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.elevatedSurfaceColor,
                              borderRadius: BorderRadius.circular(
                                tokens.radiusSm,
                              ),
                              border: Border.all(
                                color: tokens.borderColor.withValues(
                                  alpha: 0.7,
                                ),
                              ),
                            ),
                            child: Text(
                              activePalette.wadaNumber,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                fontFeatures: kTabularFigures,
                                color: tokens.accentColor,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              strings.themeGalleryTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: tokens.subtextColor,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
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
                        activePalette.fontPairingLabel,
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
                const SizedBox(width: 8),
                Icon(Icons.chevron_right_rounded, color: tokens.subtextColor),
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),

        SettingsGroupHeader(title: strings.nowPlayingStyleTitle),
        SettingsGroupCard(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: NowPlayingStylePicker(
                selected: appSettings.nowPlayingStyle,
                onSelected: settingsCtrl.setNowPlayingStyle,
                tokens: tokens,
                strings: strings,
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),

        SettingsGroupHeader(title: strings.settingsGroupDisplay),
        SettingsGroupCard(
          children: [
            SettingsSegmentedTile<ProgressBarStyle>(
              title: strings.seekbarTitle,
              value: tokens.progressBarStyle,
              options: [
                (ProgressBarStyle.thinLine, strings.seekbarLineShort),
                (ProgressBarStyle.waveform, strings.seekbarWaveform),
                (ProgressBarStyle.squiggly, strings.seekbarSquiggly),
                (ProgressBarStyle.segmented, strings.seekbarSegmented),
              ],
              onChanged: themeController.setProgressBarStyle,
            ),
            const SettingsDivider(),
            SwitchListTile(
              key: const Key('settings_pure_black_switch'),
              title: Text(
                strings.pureBlackTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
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
            const SettingsDivider(),
            SettingsSegmentedTile<NowPlayingBgEffect>(
              title: strings.nowPlayingBgTitle,
              value: appSettings.nowPlayingBgEffect,
              options: [
                (NowPlayingBgEffect.off, strings.modeOff),
                (NowPlayingBgEffect.subtle, strings.nowPlayingBgSubtle),
                (NowPlayingBgEffect.rich, strings.nowPlayingBgRich),
              ],
              onChanged: (v) {
                settingsCtrl.setNowPlayingBgEffect(v);
                themeController.setUseDynamicCoverGlow(
                  v != NowPlayingBgEffect.off,
                );
              },
            ),
            const SettingsDivider(),
            SettingsSegmentedTile<NowPlayingSwipeUpAction>(
              key: const Key('settings_swipe_up_action_tile'),
              title: strings.nowPlayingSwipeUpTitle,
              value: appSettings.nowPlayingSwipeUpAction,
              options: [
                (NowPlayingSwipeUpAction.queue, strings.nowPlayingSwipeUpQueue),
                (
                  NowPlayingSwipeUpAction.lyrics,
                  strings.nowPlayingSwipeUpLyrics,
                ),
              ],
              onChanged: settingsCtrl.setNowPlayingSwipeUpAction,
            ),
            const SettingsDivider(),
            SwitchListTile(
              key: const Key('settings_alphabet_scroller_switch'),
              title: Text(
                strings.alphabetScrollerFastTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                strings.alphabetScrollerFastSubtitle,
                style: TextStyle(color: tokens.subtextColor, fontSize: 12),
              ),
              value: tokens.showAlphabetScroller,
              activeThumbColor: tokens.accentColor,
              onChanged: themeController.setShowAlphabetScroller,
            ),
            const SettingsDivider(),
            SwitchListTile(
              title: Text(
                strings.formatBadgesTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                strings.formatBadgesSubtitle,
                style: TextStyle(color: tokens.subtextColor, fontSize: 12),
              ),
              value: tokens.showFormatBadges,
              activeThumbColor: tokens.accentColor,
              onChanged: themeController.setShowFormatBadges,
            ),
            const SettingsDivider(),
            SettingsSegmentedTile<AnimationSpeed>(
              key: const Key('settings_animation_speed_tile'),
              title: strings.animationSpeedTitle,
              value: tokens.animationSpeed,
              options: [
                (AnimationSpeed.fast, strings.animationSpeedFast),
                (AnimationSpeed.normal, strings.densityOptionNormal),
                (AnimationSpeed.relaxed, strings.animationSpeedRelaxed),
                (AnimationSpeed.off, strings.modeOff),
              ],
              onChanged: themeController.setAnimationSpeed,
            ),
            const SettingsDivider(),
            SwitchListTile(
              key: const Key('settings_reduce_motion_switch'),
              title: Text(
                strings.reduceMotionTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                strings.reduceMotionSubtitle,
                style: TextStyle(color: tokens.subtextColor, fontSize: 12),
              ),
              value: tokens.reduceMotion,
              activeThumbColor: tokens.accentColor,
              onChanged: themeController.setReduceMotion,
            ),
          ],
        ),
        const SizedBox(height: 20),

        SettingsGroupHeader(title: strings.settingsGroupInterface),
        SettingsGroupCard(
          children: [
            SettingsSegmentedTile<ListDensity>(
              title: strings.densityTitle,
              value: appSettings.listDensity,
              options: [
                (ListDensity.compact, strings.densityOptionCompact),
                (ListDensity.normal, strings.densityOptionNormal),
                (ListDensity.comfortable, strings.densityOptionComfortable),
              ],
              onChanged: (v) {
                settingsCtrl.setListDensity(v);
                themeController.setCompactListMode(v == ListDensity.compact);
              },
            ),
            const SettingsDivider(),
            SettingsSegmentedTile<AppTextScale>(
              title: strings.textScaleTitle,
              value: appSettings.textScale,
              options: [
                (AppTextScale.small, strings.sizeSmall),
                (AppTextScale.normal, strings.densityOptionNormal),
                (AppTextScale.large, strings.sizeLarge),
              ],
              onChanged: settingsCtrl.setTextScale,
            ),
            const SettingsDivider(),
            SettingsSegmentedTile<LirveloCornerStyle>(
              title: strings.cornerStyleTitle,
              value: tokens.cornerStyle,
              options: [
                (LirveloCornerStyle.sharp, strings.cornerStyleSharp),
                (LirveloCornerStyle.soft, strings.cornerStyleSoft),
                (LirveloCornerStyle.rounded, strings.cornerStyleRounded),
              ],
              onChanged: (v) {
                themeController.setCornerStyle(v);
                settingsCtrl.setCoverCornerStyle(switch (v) {
                  LirveloCornerStyle.sharp => CoverCornerStyle.sharp,
                  LirveloCornerStyle.soft => CoverCornerStyle.soft,
                  LirveloCornerStyle.rounded => CoverCornerStyle.rounded,
                });
              },
            ),
            const SettingsDivider(),
            SettingsSegmentedTile<int>(
              title: strings.startupTabTitle,
              value: tokens.startupTab == 0 ? 0 : 1,
              options: [(0, strings.tabLibrary), (1, strings.tabPlaylists)],
              onChanged: themeController.setStartupTab,
            ),
          ],
        ),
      ],
    );
  }
}
