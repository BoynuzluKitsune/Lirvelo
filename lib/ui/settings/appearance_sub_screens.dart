import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/components/lirvelo_logo_mark.dart';
import 'package:lirvelo/ui/components/record_print.dart';
import 'package:lirvelo/ui/settings/appearance_settings_shared.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';
import 'package:material_ui/material_ui.dart';

/// Board 08-3: Interface & Motion split out of Appearance & Themes.
class InterfaceMotionSettingsScreen extends ConsumerWidget {
  const InterfaceMotionSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);
    final themeController = ref.read(themeControllerProvider.notifier);
    final appSettings = ref.watch(appSettingsProvider);
    final settingsCtrl = ref.read(appSettingsProvider.notifier);

    return SettingsSubScreenScaffold(
      title: strings.interfaceMotionTitle,
      children: [
        SettingsSectionHeader(
          title: strings.settingsGroupLayout.toUpperCase(),
        ),
        SettingsSegmentedTile<ListDensity>(
          title: strings.densityTitle,
          value: appSettings.listDensity,
          options: listDensityOptions(strings),
          onChanged: (v) => applyListDensity(ref, v),
        ),
        const SettingsHairlineDivider(),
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
        const SettingsHairlineDivider(),
        SettingsSegmentedTile<LirveloCornerStyle>(
          title: strings.cornerStyleTitle,
          value: tokens.cornerStyle,
          options: cornerStyleOptions(strings),
          onChanged: (v) => applyCornerStyle(ref, v),
        ),
        const SettingsHairlineDivider(),
        SettingsSegmentedTile<int>(
          title: strings.startupTabTitle,
          value: tokens.startupTab == 0 ? 0 : 1,
          options: [(0, strings.tabLibrary), (1, strings.tabPlaylists)],
          onChanged: themeController.setStartupTab,
        ),
        const SizedBox(height: 8),
        SettingsSectionHeader(
          title: strings.settingsGroupMotion.toUpperCase(),
        ),
        SwitchListTile(
          key: const Key('settings_alphabet_scroller_switch'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(
            strings.alphabetScrollerFastTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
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
        const SettingsHairlineDivider(),
        SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(
            strings.formatBadgesTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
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
        const SettingsHairlineDivider(),
        SettingsSegmentedTile<AnimationSpeed>(
          key: const Key('settings_animation_speed_tile'),
          title: strings.animationSpeedTitle,
          value: tokens.animationSpeed,
          options: animationSpeedOptions(strings),
          onChanged: themeController.setAnimationSpeed,
        ),
        const SettingsHairlineDivider(),
        SwitchListTile(
          key: const Key('settings_reduce_motion_switch'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(
            strings.reduceMotionTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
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
        const SettingsHairlineDivider(),
        SettingsSegmentedTile<NowPlayingSwipeUpAction>(
          key: const Key('settings_swipe_up_action_tile'),
          title: strings.nowPlayingSwipeUpTitle,
          value: appSettings.nowPlayingSwipeUpAction,
          options: [
            (NowPlayingSwipeUpAction.queue, strings.nowPlayingSwipeUpQueue),
            (NowPlayingSwipeUpAction.lyrics, strings.nowPlayingSwipeUpLyrics),
          ],
          onChanged: settingsCtrl.setNowPlayingSwipeUpAction,
        ),
      ],
    );
  }
}

/// Board 09-3: Surface texture (`Mat` / `Sıvı Cam`) & player backdrop glow
/// (`Kapalı` / `Hafif Işık` / `Derin Işık`) with live static hero preview.
class SurfaceAndGlowSettingsScreen extends ConsumerWidget {
  const SurfaceAndGlowSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);
    final themeController = ref.read(themeControllerProvider.notifier);
    final appSettings = ref.watch(appSettingsProvider);
    final effectiveGlow = tokens.useDynamicCoverGlow
        ? appSettings.nowPlayingBgEffect
        : NowPlayingBgEffect.off;

    final glowAlpha = switch (effectiveGlow) {
      NowPlayingBgEffect.off => 0.0,
      NowPlayingBgEffect.subtle => 0.24,
      NowPlayingBgEffect.rich => 0.44,
    };

    final heroSurfaceColor = tokens.useLiquidGlass
        ? tokens.accentColor.withValues(alpha: tokens.isLight ? 0.09 : 0.14)
        : tokens.surfaceColor;

    return SettingsSubScreenScaffold(
      title: strings.surfaceAndGlowTitle,
      children: [
        // Hero cover + static peeking vinyl preview (zero idle ticker, zero BackdropFilter)
        Container(
          key: const Key('surface_glow_hero_preview'),
          height: 196,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: heroSurfaceColor,
            borderRadius: BorderRadius.circular(tokens.cardRadius),
            border: Border.all(
              color: tokens.useLiquidGlass
                  ? tokens.accentColor.withValues(alpha: 0.45)
                  : tokens.borderColor.withValues(alpha: 0.55),
              width: tokens.useLiquidGlass ? 1.1 : 0.75,
            ),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (glowAlpha > 0)
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        radius: effectiveGlow == NowPlayingBgEffect.rich
                            ? 0.92
                            : 0.68,
                        colors: [
                          tokens.accentColor.withValues(alpha: glowAlpha),
                          tokens.secondaryAccentColor.withValues(
                            alpha: glowAlpha * 0.42,
                          ),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                ),
              // Static peeking vinyl behind the sleeve
              Transform.translate(
                offset: const Offset(36, 0),
                child: ExcludeSemantics(
                  child: RecordPrint(
                    size: 120,
                    label: tokens.accentColor,
                  ),
                ),
              ),
              // Sleeve artwork card
              Transform.translate(
                offset: const Offset(-20, 0),
                child: Container(
                  width: 124,
                  height: 124,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(tokens.cardRadius),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        tokens.elevatedSurfaceColor,
                        Color.alphaBlend(
                          tokens.accentColor.withValues(alpha: 0.25),
                          tokens.surfaceColor,
                        ),
                      ],
                    ),
                    border: Border.all(
                      color: tokens.borderColor.withValues(alpha: 0.65),
                    ),
                  ),
                  alignment: Alignment.center,
                  child: LirveloLogoMark(
                    size: 46,
                    tight: true,
                    upperColor: tokens.textColor,
                    lowerColor: tokens.accentColor,
                  ),
                ),
              ),
              Positioned(
                top: 12,
                right: 12,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.backgroundColor.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(tokens.radiusPill),
                    border: Border.all(
                      color: tokens.borderColor.withValues(alpha: 0.55),
                    ),
                  ),
                  child: Text(
                    '${tokens.useLiquidGlass ? strings.surfaceFinishGlass : strings.surfaceFinishMatte} · ${strings.nowPlayingBgLabel(effectiveGlow)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: tokens.textColor,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        SettingsSegmentedTile<bool>(
          key: const Key('settings_liquid_glass_tile'),
          title: strings.surfaceFinishTitle,
          subtitle: strings.liquidGlassSubtitle,
          value: tokens.useLiquidGlass,
          options: surfaceFinishOptions(strings),
          onChanged: themeController.setUseLiquidGlass,
        ),
        const SettingsHairlineDivider(),
        SettingsSegmentedTile<NowPlayingBgEffect>(
          title: strings.nowPlayingBgTitle,
          subtitle: strings.nowPlayingBgSubtitle,
          value: effectiveGlow,
          options: nowPlayingBgEffectOptions(strings),
          onChanged: (v) => applyNowPlayingBgEffect(ref, v),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 12),
          child: Text(
            strings.coverGlowIndependentNote,
            style: TextStyle(
              fontSize: 12,
              fontStyle: FontStyle.italic,
              color: tokens.subtextColor,
            ),
          ),
        ),
      ],
    );
  }
}
