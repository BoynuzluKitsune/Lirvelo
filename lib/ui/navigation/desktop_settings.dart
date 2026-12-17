import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:lirvelo/core/online_consent.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/desktop_library.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/replay_gain_controller.dart';
import 'package:lirvelo/playback/sleep_timer_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/components/equalizer_dialog.dart';
import 'package:lirvelo/ui/components/lirvelo_logo_mark.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/components/online_consent_dialog.dart';
import 'package:lirvelo/ui/settings/backup_settings_screen.dart';
import 'package:lirvelo/ui/settings/library_health_screen.dart';
import 'package:lirvelo/ui/settings/lyrics_settings_screen.dart';
import 'package:lirvelo/ui/settings/now_playing_style_picker.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';

import 'desktop_brand.dart';
import 'desktop_motion.dart';
import 'desktop_player.dart';

class DesktopSettings extends ConsumerStatefulWidget {
  const DesktopSettings({super.key});

  @override
  ConsumerState<DesktopSettings> createState() => _DesktopSettingsState();
}

class _DesktopSettingsState extends ConsumerState<DesktopSettings> {
  final _search = TextEditingController();
  String? _target;
  final _anchor = GlobalKey();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _show(int category, [String? title]) {
    FocusScope.of(context).unfocus();
    setState(() {
      _search.clear();
      _category = category;
      _target = title;
    });
    if (title == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = _anchor.currentContext;
      if (target != null) {
        final motion = LirveloMotionSpec.of(context);
        Scrollable.ensureVisible(
          target,
          alignment: .35,
          duration: motion.spatialMotionEnabled
              ? motion.durationContent
              : Duration.zero,
          curve: LirveloMotionSpec.curveStandard,
        ).whenComplete(() {
          if (mounted) setState(() => _target = null);
        });
      }
    });
  }

  int _category = 0;

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);
    final categories = [
      (Icons.palette_outlined, strings.desktopSettingsCategoryAppearanceShort),
      (Icons.headphones_outlined, strings.desktopSettingsCategoryAudioShort),
      (Icons.folder_copy_outlined, strings.desktopSettingsCategoryLibraryShort),
      (Icons.lyrics_outlined, strings.desktopSettingsCategoryLyricsShort),
      (Icons.backup_outlined, strings.desktopSettingsCategoryBackupShort),
      (Icons.desktop_windows_outlined, strings.desktopSettingsCategoryDesktop),
      (Icons.info_outline_rounded, strings.desktopSettingsCategoryAboutShort),
    ];

    String fold(String value) =>
        value.replaceAll('İ', 'i').replaceAll('ı', 'i').toLowerCase().trim();
    final query = fold(_search.text);
    final entries = <List<String>>[
      [
        strings.appearanceModeTitle,
        strings.pureBlackTitle,
        strings.dynamicCoverThemeTitle,
        strings.nowPlayingBgTitle,
        strings.nowPlayingStyleTitle,
        strings.densityTitle,
        strings.textScaleTitle,
        strings.startupTabTitle,
        strings.formatBadgesTitle,
        strings.cornerStyleTitle,
        strings.desktopProgressStyleTitle,
        strings.animationSpeedTitle,
        strings.reduceMotionTitle,
      ],
      [
        strings.equalizerTitle,
        strings.replayGainTitle,
        strings.preAmpTitle,
        strings.preventClippingTitle,
        strings.defaultPlaybackSpeedTitle,
        strings.sleepTimerTitle,
        strings.desktopSkipIntervalTitle,
        strings.autoContinueTitle,
        strings.disableBuiltInDspTitle,
      ],
      [
        strings.desktopAddFolder,
        strings.scanLibraryTitle,
        strings.autoScanStartupTitle,
        strings.minDurationTitle,
        strings.hideDuplicatesTitle,
        strings.excludedFoldersTitle,
        strings.libraryHealthTitle,
      ],
      [
        strings.onlineConsentTitle,
        strings.autoFetchLyricsTitle,
        strings.lyricsAutoScrollTitle,
        strings.lyricsAlignmentTitle,
        strings.lyricsFontSizeTitle,
        strings.desktopJapaneseRomajiTitle,
        strings.downloadAllLyricsTitle,
      ],
      [
        strings.desktopSettingsCategoryBackupShort,
        strings.desktopResetSetupWizard,
        strings.resetDefaultsTitle,
      ],
      [strings.desktopMinimizeToTrayTitle, strings.desktopLanguageLabel],
      [
        strings.aboutGithubRepo,
        strings.aboutReportIssue,
        strings.aboutGithubSponsors,
        strings.aboutBuyMeACoffee,
      ],
    ];
    final matches = [
      if (query.isNotEmpty)
        for (final (category, labels) in entries.indexed)
          for (final title in labels)
            if (fold('$title ${categories[category].$2}').contains(query))
              (category, title),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(24, 18, 24, 12),
          decoration: BoxDecoration(
            color: tokens.surfaceColor.withValues(alpha: 0.45),
            border: Border(
              bottom: BorderSide(
                color: tokens.borderColor.withValues(alpha: 0.7),
              ),
            ),
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 880),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          strings.settingsTitle,
                          style: tokens.displayStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.4,
                            color: tokens.textColor,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Flexible(
                        child: TextField(
                          controller: _search,
                          onChanged: (_) => setState(() {}),
                          onSubmitted: (_) {
                            if (matches.isNotEmpty) {
                              _show(matches.first.$1, matches.first.$2);
                            }
                          },
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: strings.searchSettings,
                            prefixIcon: const Icon(
                              Icons.search_rounded,
                              size: 18,
                            ),
                            suffixIcon: _search.text.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: strings.close,
                                    icon: const Icon(
                                      Icons.close_rounded,
                                      size: 17,
                                    ),
                                    onPressed: () => setState(_search.clear),
                                  ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (var i = 0; i < categories.length; i++)
                        Material(
                          color: _category == i
                              ? tokens.elevatedSurfaceColor
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(
                            tokens.controlRadius,
                          ),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(
                              tokens.controlRadius,
                            ),
                            onTap: () => _show(i),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(
                                  tokens.controlRadius,
                                ),
                                border: Border.all(
                                  color: _category == i
                                      ? tokens.borderColor
                                      : Colors.transparent,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    categories[i].$1,
                                    size: 16,
                                    color: _category == i
                                        ? tokens.accentColor
                                        : tokens.subtextColor,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    categories[i].$2,
                                    style: tokens.bodyStyle(
                                      fontSize: 12.5,
                                      fontWeight: _category == i
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color: _category == i
                                          ? tokens.textColor
                                          : tokens.subtextColor,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: DesktopEntrance(
            key: ValueKey(_category),
            child: SingleChildScrollView(
              primary: false,
              key: ValueKey((_category, query.isNotEmpty)),
              padding: const EdgeInsets.fromLTRB(24, 18, 24, 32),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 880),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (query.isNotEmpty) ...[
                        if (matches.isEmpty)
                          Text(strings.desktopNoSettingsMatch),
                        for (final (category, title) in matches)
                          ListTile(
                            leading: Icon(categories[category].$1),
                            title: Text(title),
                            subtitle: Text(categories[category].$2),
                            onTap: () => _show(category, title),
                          ),
                      ] else
                        switch (_category) {
                          0 => const _AppearanceSection(),
                          1 => const _AudioSection(),
                          2 => const _LibrarySection(),
                          3 => const _LyricsSection(),
                          4 => const _BackupSection(),
                          5 => const _DesktopCategorySection(),
                          _ => const _AboutSection(),
                        },
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _AppearanceSection extends ConsumerWidget {
  const _AppearanceSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = ref.watch(themeControllerProvider);
    final settings = ref.watch(appSettingsProvider);
    final settingsCtrl = ref.read(appSettingsProvider.notifier);
    final ctrl = ref.read(themeControllerProvider.notifier);
    final strings = ref.watch(stringsProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _AppearanceLivePreview(tokens: tokens, strings: strings),
        const SizedBox(height: 16),
        _SectionLabel(strings.desktopThemeAndVisualsSection, tokens),
        _DesktopCard(
          tokens: tokens,
          children: [
            _SettingRow(
              tokens: tokens,
              title: strings.appearanceModeTitle,
              trailing: DesktopPillTabs<ThemeMode>(
                compact: true,
                selected: tokens.themeMode,
                onSelected: ctrl.setThemeMode,
                items: [
                  (ThemeMode.system, strings.modeSystem),
                  (ThemeMode.dark, strings.modeDark),
                  (ThemeMode.light, strings.modeLight),
                ],
              ),
            ),
            _SettingDivider(tokens),
            Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    strings.themePacksSection,
                    style: tokens.bodyStyle(
                      color: tokens.textColor,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final palette in LirveloThemePalette.all)
                        _PaletteChip(
                          palette: palette,
                          label: strings.themeName(palette.id),
                          selected: tokens.packId == palette.id,
                          tokens: tokens,
                          onTap: () async {
                            if (tokens.dynamicCoverTheme) {
                              await ctrl.setDynamicCoverTheme(false);
                            }
                            await ctrl.selectPack(palette.id);
                          },
                        ),
                    ],
                  ),
                ],
              ),
            ),
            _SettingDivider(tokens),
            _ToggleRow(
              tokens: tokens,
              title: strings.pureBlackTitle,
              subtitle: strings.pureBlackSubtitle,
              value: tokens.isPureBlack,
              onChanged: ctrl.setPureBlack,
            ),
            _SettingDivider(tokens),
            _ToggleRow(
              tokens: tokens,
              title: strings.dynamicCoverThemeTitle,
              subtitle: strings.dynamicCoverThemeSubtitle,
              value: tokens.dynamicCoverTheme,
              onChanged: ctrl.setDynamicCoverTheme,
            ),
            _SettingDivider(tokens),
            _SettingRow(
              tokens: tokens,
              title: strings.nowPlayingBgTitle,
              trailing: DesktopPillTabs<NowPlayingBgEffect>(
                selected: tokens.useDynamicCoverGlow
                    ? settings.nowPlayingBgEffect
                    : NowPlayingBgEffect.off,
                items: [
                  (NowPlayingBgEffect.off, strings.modeOff),
                  (NowPlayingBgEffect.subtle, strings.nowPlayingBgSubtle),
                  (NowPlayingBgEffect.rich, strings.nowPlayingBgRich),
                ],
                onSelected: (value) {
                  settingsCtrl.setNowPlayingBgEffect(value);
                  ctrl.setUseDynamicCoverGlow(value != NowPlayingBgEffect.off);
                },
              ),
            ),
            _SettingDivider(tokens),
            _SettingRow(
              tokens: tokens,
              title: strings.densityTitle,
              trailing: DesktopPillTabs<ListDensity>(
                selected: settings.listDensity,
                items: [
                  (ListDensity.compact, strings.densityOptionCompact),
                  (ListDensity.normal, strings.densityOptionNormal),
                  (ListDensity.comfortable, strings.densityOptionComfortable),
                ],
                onSelected: (value) {
                  settingsCtrl.setListDensity(value);
                  ctrl.setCompactListMode(value == ListDensity.compact);
                },
              ),
            ),
            _SettingDivider(tokens),
            _SettingRow(
              tokens: tokens,
              title: strings.textScaleTitle,
              trailing: DesktopPillTabs<AppTextScale>(
                key: const Key('desktop_text_scale_tabs'),
                compact: true,
                selected: settings.textScale,
                items: [
                  (AppTextScale.small, strings.sizeSmall),
                  (AppTextScale.normal, strings.sizeMedium),
                  (AppTextScale.large, strings.sizeLarge),
                ],
                onSelected: settingsCtrl.setTextScale,
              ),
            ),
            _SettingDivider(tokens),
            _SettingRow(
              tokens: tokens,
              title: strings.startupTabTitle,
              trailing: DesktopPillTabs<int>(
                key: const Key('desktop_startup_tab_tabs'),
                compact: true,
                selected: tokens.startupTab.clamp(0, 1),
                items: [(0, strings.tabLibrary), (1, strings.tabPlaylists)],
                onSelected: ctrl.setStartupTab,
              ),
            ),
            _SettingDivider(tokens),
            _ToggleRow(
              tokens: tokens,
              title: strings.formatBadgesTitle,
              subtitle: strings.formatBadgesSubtitle,
              value: tokens.showFormatBadges,
              onChanged: ctrl.setShowFormatBadges,
            ),
          ],
        ),
        const SizedBox(height: 14),
        _DesktopCard(
          tokens: tokens,
          children: [
            Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    strings.nowPlayingStyleTitle,
                    style: tokens.bodyStyle(
                      color: tokens.textColor,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    strings.nowPlayingStyleSubtitle,
                    style: tokens.bodyStyle(
                      color: tokens.subtextColor,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 12),
                  NowPlayingStylePicker(
                    selected: settings.nowPlayingStyle,
                    onSelected: settingsCtrl.setNowPlayingStyle,
                    tokens: tokens,
                    strings: strings,
                    desktopShowcase: true,
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        _DesktopCard(
          tokens: tokens,
          children: [
            _SettingRow(
              tokens: tokens,
              title: strings.cornerStyleTitle,
              trailing: DesktopPillTabs<LirveloCornerStyle>(
                compact: true,
                selected: tokens.cornerStyle,
                onSelected: ctrl.setCornerStyle,
                items: [
                  (LirveloCornerStyle.sharp, strings.cornerStyleSharp),
                  (LirveloCornerStyle.soft, strings.cornerStyleSoft),
                  (LirveloCornerStyle.rounded, strings.cornerStyleRounded),
                ],
              ),
            ),
            _SettingDivider(tokens),
            _SettingRow(
              tokens: tokens,
              title: strings.desktopProgressStyleTitle,
              trailing: DesktopPillTabs<ProgressBarStyle>(
                compact: true,
                selected: tokens.progressBarStyle,
                onSelected: ctrl.setProgressBarStyle,
                items: [
                  (ProgressBarStyle.thinLine, strings.desktopProgressThin),
                  (ProgressBarStyle.waveform, strings.desktopProgressWave),
                  (ProgressBarStyle.squiggly, strings.desktopProgressSquiggle),
                  (
                    ProgressBarStyle.segmented,
                    strings.desktopProgressSegmented,
                  ),
                ],
              ),
            ),
            _SettingDivider(tokens),
            _SettingRow(
              tokens: tokens,
              title: strings.animationSpeedTitle,
              trailing: DesktopPillTabs<AnimationSpeed>(
                compact: true,
                selected: tokens.animationSpeed,
                onSelected: ctrl.setAnimationSpeed,
                items: [
                  (AnimationSpeed.fast, strings.animationSpeedFast),
                  (AnimationSpeed.normal, strings.desktopAnimNormal),
                  (AnimationSpeed.relaxed, strings.animationSpeedRelaxed),
                  (AnimationSpeed.off, strings.desktopAnimOff),
                ],
              ),
            ),
            _SettingDivider(tokens),
            _ToggleRow(
              tokens: tokens,
              title: strings.reduceMotionTitle,
              subtitle: strings.reduceMotionSubtitle,
              value: tokens.reduceMotion,
              onChanged: ctrl.setReduceMotion,
            ),
          ],
        ),
      ],
    );
  }
}

class _AudioSection extends ConsumerWidget {
  const _AudioSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = LirveloThemeTokens.of(context);
    final strings = ref.watch(stringsProvider);
    final settings = ref.watch(appSettingsProvider);
    final settingsCtrl = ref.read(appSettingsProvider.notifier);
    final rg = ref.watch(replayGainControllerProvider);
    final rgCtrl = ref.read(replayGainControllerProvider.notifier);
    final currentTrack = ref.watch(
      playbackControllerProvider.select((s) => s.value?.currentTrack),
    );
    final rgReadout = rg.mode != ReplayGainMode.off && currentTrack != null
        ? rgCtrl.describeActiveGain(currentTrack)
        : null;
    final timerState = ref.watch(sleepTimerControllerProvider);
    final timerCtrl = ref.read(sleepTimerControllerProvider.notifier);
    final timerRemaining = timerState.remainingSeconds ?? 0;
    final timerSubtitle = !timerState.isActive
        ? strings.modeOff
        : timerState.isEndOfTrack
        ? strings.sleepEndOfTrack
        : strings.sleepTimerRemaining(
            timerRemaining ~/ 60,
            timerRemaining % 60,
          );

    String fmtDb(double db) =>
        '${db >= 0 ? '+' : ''}${db.toStringAsFixed(1)} dB';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionLabel(strings.desktopPlaybackSection, tokens),
        _DesktopCard(
          tokens: tokens,
          children: [
            _ActionRow(
              tokens: tokens,
              icon: Icons.equalizer_rounded,
              title: strings.equalizerTitle,
              subtitle: strings.equalizerSubtitle,
              buttonLabel: strings.desktopOpenEqualizer,
              onPressed: () => showEqualizerSheet(context),
            ),
            _SettingDivider(tokens),
            _SettingRow(
              tokens: tokens,
              title: strings.replayGainTitle,
              subtitle: strings.replayGainSubtitle,
              trailing: DesktopPillTabs<ReplayGainMode>(
                compact: true,
                selected: rg.mode,
                onSelected: rgCtrl.setMode,
                items: [
                  (ReplayGainMode.off, strings.replayGainOff),
                  (ReplayGainMode.track, strings.replayGainTrack),
                  (ReplayGainMode.album, strings.replayGainAlbum),
                ],
              ),
            ),
            _SettingDivider(tokens),
            _SettingRow(
              tokens: tokens,
              title: strings.preAmpTitle,
              trailing: SizedBox(
                width: 220,
                child: Row(
                  children: [
                    Expanded(
                      child: Slider(
                        value: rg.preAmpGainDb.clamp(-6.0, 6.0),
                        min: -6.0,
                        max: 6.0,
                        divisions: 24,
                        onChanged: rgCtrl.setPreAmpGainDb,
                      ),
                    ),
                    SizedBox(
                      width: 48,
                      child: Text(
                        '${rg.preAmpGainDb >= 0 ? '+' : ''}${rg.preAmpGainDb.toStringAsFixed(1)} dB',
                        textAlign: TextAlign.right,
                        style: tokens.bodyStyle(
                          color: tokens.subtextColor,
                          fontSize: 11.5,
                          fontFeatures: kTabularFigures,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _SettingDivider(tokens),
            _ToggleRow(
              tokens: tokens,
              title: strings.preventClippingTitle,
              subtitle: strings.preventClippingSubtitle,
              value: rg.preventClipping,
              onChanged: rgCtrl.setPreventClipping,
            ),
            if (rgReadout != null) ...[
              _SettingDivider(tokens),
              Padding(
                key: const Key('desktop_replaygain_live_readout'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.tune_rounded,
                      size: 16,
                      color: tokens.accentColor,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        strings.replayGainActiveTrackLabel,
                        style: tokens.bodyStyle(
                          color: tokens.subtextColor,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      '${strings.replayGainTagLabel}: ${rgReadout.tagDb != null ? fmtDb(rgReadout.tagDb!) : strings.replayGainNoTag} · ${strings.replayGainEffectiveLabel}: ${fmtDb(rgReadout.effectiveDb)}',
                      style: tokens.bodyStyle(
                        color: tokens.textColor,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        fontFeatures: kTabularFigures,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 14),
        _DesktopCard(
          tokens: tokens,
          children: [
            _SettingRow(
              tokens: tokens,
              title: strings.defaultPlaybackSpeedTitle,
              trailing: SizedBox(
                width: 220,
                child: Row(
                  children: [
                    Expanded(
                      child: Slider(
                        key: const Key('desktop_playback_speed_slider'),
                        value: settings.playbackSpeed.clamp(0.75, 2.0),
                        min: 0.75,
                        max: 2.0,
                        divisions: 25,
                        onChanged: settingsCtrl.setPlaybackSpeed,
                      ),
                    ),
                    SizedBox(
                      width: 48,
                      child: Text(
                        '${settings.playbackSpeed.toStringAsFixed(2)}x',
                        textAlign: TextAlign.right,
                        style: tokens.bodyStyle(
                          color: tokens.subtextColor,
                          fontSize: 11.5,
                          fontFeatures: kTabularFigures,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _SettingDivider(tokens),
            _SettingRow(
              tokens: tokens,
              title: strings.sleepTimerTitle,
              subtitle: timerSubtitle,
              trailing: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final mins in const [15, 30, 60])
                    OutlinedButton(
                      key: Key('desktop_settings_sleep_${mins}m'),
                      onPressed: () => timerCtrl.startTimer(mins),
                      style: OutlinedButton.styleFrom(
                        foregroundColor:
                            timerState.isActive &&
                                !timerState.isEndOfTrack &&
                                (timerRemaining / 60).ceil() == mins
                            ? tokens.accentColor
                            : tokens.textColor,
                        side: BorderSide(
                          color:
                              timerState.isActive &&
                                  !timerState.isEndOfTrack &&
                                  (timerRemaining / 60).ceil() == mins
                              ? tokens.accentColor
                              : tokens.borderColor,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(strings.minsChipShort(mins)),
                    ),
                  OutlinedButton(
                    key: const Key('desktop_settings_sleep_custom'),
                    onPressed: () => showDesktopCustomSleepTimerDialog(
                      context,
                      ref,
                      strings,
                      tokens,
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: tokens.textColor,
                      side: BorderSide(color: tokens.borderColor),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(strings.sleepCustom),
                  ),
                  if (timerState.isActive)
                    TextButton(
                      key: const Key('desktop_settings_sleep_cancel'),
                      onPressed: timerCtrl.cancelTimer,
                      style: TextButton.styleFrom(
                        foregroundColor: Theme.of(context).colorScheme.error,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(strings.cancelTimer),
                    ),
                ],
              ),
            ),
            _SettingDivider(tokens),
            _SettingRow(
              tokens: tokens,
              title: strings.desktopSkipIntervalTitle,
              trailing: DesktopPillTabs<int>(
                compact: true,
                selected: settings.skipSeconds,
                onSelected: settingsCtrl.setSkipSeconds,
                items: const [(5, '5s'), (10, '10s'), (15, '15s'), (30, '30s')],
              ),
            ),
            _SettingDivider(tokens),
            _ToggleRow(
              tokens: tokens,
              title: strings.autoContinueTitle,
              subtitle: strings.autoContinueSubtitle,
              value: settings.autoContinue,
              onChanged: settingsCtrl.setAutoContinue,
            ),
            _SettingDivider(tokens),
            _ToggleRow(
              tokens: tokens,
              title: strings.disableBuiltInDspTitle,
              subtitle: strings.disableBuiltInDspSubtitle,
              value: settings.disableBuiltInDsp,
              onChanged: settingsCtrl.setDisableBuiltInDsp,
            ),
          ],
        ),
      ],
    );
  }
}

class _LibrarySection extends ConsumerWidget {
  const _LibrarySection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = LirveloThemeTokens.of(context);
    final strings = ref.watch(stringsProvider);
    final rootsAsync = ref.watch(desktopRootsProvider);
    final roots = rootsAsync.value ?? const <String>[];
    final filter = ref.watch(libraryFilterProvider);
    final filterCtrl = ref.read(libraryFilterProvider.notifier);
    final settings = ref.watch(appSettingsProvider);
    final settingsCtrl = ref.read(appSettingsProvider.notifier);
    final lib = ref.watch(libraryProvider).value;
    final allTracks = lib?.tracks ?? const [];
    final isScanning = lib?.scanning == true;
    final hiddenDuplicates = filter.countHiddenDuplicates(allTracks);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionLabel(strings.desktopLibraryManagementSection, tokens),
        _DesktopCard(
          tokens: tokens,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          strings.desktopManagedFoldersTitle,
                          style: tokens.bodyStyle(
                            color: tokens.textColor,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          strings.desktopManagedFoldersSubtitle,
                          style: tokens.bodyStyle(
                            color: tokens.subtextColor,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: () async {
                      await ref
                          .read(libraryProvider.notifier)
                          .requestPermission();
                      await ref.read(desktopRootsProvider.notifier).refresh();
                    },
                    icon: const Icon(
                      Icons.create_new_folder_outlined,
                      size: 16,
                    ),
                    label: Text(strings.desktopAddFolder),
                  ),
                ],
              ),
            ),
            if (roots.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                child: Text(
                  strings.desktopNoFoldersAdded,
                  style: tokens.bodyStyle(
                    color: tokens.subtextColor,
                    fontSize: 12.5,
                  ),
                ),
              )
            else
              for (final root in roots) ...[
                _SettingDivider(tokens),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 9,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.folder_rounded,
                        size: 17,
                        color: tokens.accentColor,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              p.basename(root).isEmpty
                                  ? root
                                  : p.basename(root),
                              style: tokens.bodyStyle(
                                color: tokens.textColor,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              root,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tokens.bodyStyle(
                                color: tokens.subtextColor,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: strings.desktopRemoveFolder,
                        icon: Icon(
                          Icons.delete_outline_rounded,
                          size: 18,
                          color: tokens.subtextColor,
                        ),
                        onPressed: () async {
                          await removeDesktopRoot(root);
                          await ref
                              .read(desktopRootsProvider.notifier)
                              .refresh();
                          await ref.read(libraryProvider.notifier).scan();
                        },
                      ),
                    ],
                  ),
                ),
              ],
          ],
        ),
        const SizedBox(height: 14),
        _DesktopCard(
          tokens: tokens,
          children: [
            _ActionRow(
              key: const Key('desktop_rescan_library_btn_row'),
              tokens: tokens,
              icon: Icons.sync_rounded,
              title: strings.scanLibraryTitle,
              subtitle: isScanning
                  ? '${lib?.processed ?? 0}/${lib?.total ?? 0}'
                  : strings.trackCountLabel(allTracks.length),
              buttonLabel: strings.quickScanButton,
              onPressed: isScanning
                  ? null
                  : () => unawaited(ref.read(libraryProvider.notifier).scan()),
            ),
            _SettingDivider(tokens),
            _ToggleRow(
              key: const Key('desktop_auto_scan_switch'),
              tokens: tokens,
              title: strings.autoScanStartupTitle,
              value: settings.autoScanOnStartup,
              onChanged: settingsCtrl.setAutoScanOnStartup,
            ),
            _SettingDivider(tokens),
            _SettingRow(
              tokens: tokens,
              title: strings.minDurationTitle,
              trailing: DesktopPillTabs<int>(
                compact: true,
                selected: filter.minTrackDurationSec,
                onSelected: filterCtrl.setMinDurationSec,
                items: [
                  (0, strings.minDurationOff),
                  (15, '15s'),
                  (30, '30s'),
                  (60, '60s'),
                ],
              ),
            ),
            _SettingDivider(tokens),
            _ToggleRow(
              tokens: tokens,
              title: strings.hideDuplicatesTitle,
              subtitle: filter.hideDuplicates && hiddenDuplicates > 0
                  ? '${strings.hideDuplicatesSubtitle} · ${strings.hiddenDuplicatesCount(hiddenDuplicates)}'
                  : strings.hideDuplicatesSubtitle,
              value: filter.hideDuplicates,
              onChanged: filterCtrl.setHideDuplicates,
            ),
            _SettingDivider(tokens),
            Column(
              key: const Key('desktop_excluded_folders_section'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _SettingRow(
                  tokens: tokens,
                  title: strings.excludedFoldersTitle,
                  subtitle: filter.excludedFolders.isEmpty
                      ? strings.excludedFoldersSubtitleHint
                      : strings.foldersHiddenLabel(
                          filter.excludedFolders.length,
                        ),
                  trailing: OutlinedButton.icon(
                    key: const Key('desktop_add_excluded_folder_btn'),
                    onPressed: () async {
                      final controller = TextEditingController();
                      final folder = await showMotionDialog<String>(
                        context: context,
                        builder: (dialogContext) => AlertDialog(
                          backgroundColor: tokens.surfaceColor,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              tokens.cardRadius,
                            ),
                            side: BorderSide(color: tokens.borderColor),
                          ),
                          title: Text(strings.excludeFolderDialogTitle),
                          content: TextField(
                            controller: controller,
                            autofocus: true,
                            decoration: InputDecoration(
                              hintText: strings.desktopExcludeFolderHint,
                            ),
                            onSubmitted: (v) => Navigator.pop(dialogContext, v),
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(dialogContext),
                              child: Text(strings.cancel),
                            ),
                            FilledButton(
                              onPressed: () =>
                                  Navigator.pop(dialogContext, controller.text),
                              child: Text(strings.addAction),
                            ),
                          ],
                        ),
                      );
                      controller.dispose();
                      final trimmed = folder?.trim() ?? '';
                      if (trimmed.isNotEmpty) {
                        await filterCtrl.addExcludedFolder(trimmed);
                      }
                    },
                    icon: const Icon(Icons.add_rounded, size: 16),
                    label: Text(strings.desktopAddFolder),
                  ),
                ),
                if (filter.excludedFolders.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final folder in filter.excludedFolders)
                          InputChip(
                            label: Text(
                              folder,
                              style: tokens.bodyStyle(
                                color: tokens.textColor,
                                fontSize: 12,
                              ),
                            ),
                            onDeleted: () =>
                                filterCtrl.removeExcludedFolder(folder),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
            _SettingDivider(tokens),
            _ActionRow(
              tokens: tokens,
              icon: Icons.health_and_safety_outlined,
              title: strings.libraryHealthTitle,
              subtitle: strings.libraryHealthDescription,
              buttonLabel: strings.desktopOpenLibraryHealth,
              onPressed: () => _openDesktopSubScreen(
                context,
                tokens,
                const LibraryHealthScreen(),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _LyricsSection extends ConsumerWidget {
  const _LyricsSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = LirveloThemeTokens.of(context);
    final strings = ref.watch(stringsProvider);
    final settings = ref.watch(appSettingsProvider);
    final settingsCtrl = ref.read(appSettingsProvider.notifier);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionLabel(strings.desktopLyricsPreferencesSection, tokens),
        _DesktopCard(
          tokens: tokens,
          children: [
            ValueListenableBuilder<bool>(
              valueListenable: onlineConsent,
              builder: (context, granted, _) => _ToggleRow(
                tokens: tokens,
                title: strings.onlineConsentTitle,
                subtitle: strings.onlineConsentDescription,
                value: granted,
                onChanged: (v) => updateOnlineConsent(v),
              ),
            ),
            _SettingDivider(tokens),
            _ToggleRow(
              tokens: tokens,
              title: strings.autoFetchLyricsTitle,
              subtitle: strings.autoFetchLyricsSubtitle,
              value: settings.autoFetchLyrics,
              onChanged: (v) async {
                if (!v) {
                  await settingsCtrl.setAutoFetchLyrics(false);
                  return;
                }
                if (await requestOnlineConsent(context, strings) &&
                    context.mounted) {
                  await settingsCtrl.setAutoFetchLyrics(true);
                }
              },
            ),
            _SettingDivider(tokens),
            _ToggleRow(
              tokens: tokens,
              title: strings.lyricsAutoScrollTitle,
              value: settings.lyricsAutoScroll,
              onChanged: settingsCtrl.setLyricsAutoScroll,
            ),
            _SettingDivider(tokens),
            _SettingRow(
              tokens: tokens,
              title: strings.lyricsAlignmentTitle,
              trailing: DesktopPillTabs<LyricsAlignment>(
                compact: true,
                selected: settings.lyricsAlignment,
                onSelected: settingsCtrl.setLyricsAlignment,
                items: [
                  (LyricsAlignment.left, strings.desktopLyricsAlignLeft),
                  (LyricsAlignment.center, strings.desktopLyricsAlignCenter),
                ],
              ),
            ),
            _SettingDivider(tokens),
            _SettingRow(
              tokens: tokens,
              title: strings.lyricsFontSizeTitle,
              trailing: DesktopPillTabs<LyricsFontSize>(
                compact: true,
                selected: settings.lyricsFontSize,
                onSelected: settingsCtrl.setLyricsFontSize,
                items: const [
                  (LyricsFontSize.small, 'S'),
                  (LyricsFontSize.medium, 'M'),
                  (LyricsFontSize.large, 'L'),
                ],
              ),
            ),
            _SettingDivider(tokens),
            _ToggleRow(
              tokens: tokens,
              title: strings.desktopJapaneseRomajiTitle,
              value: settings.japaneseTransliteration,
              onChanged: (v) async {
                await settingsCtrl.setJapaneseTransliteration(v);
                ref
                    .read(lyricsControllerProvider.notifier)
                    .setMode(
                      v ? TransliterationMode.under : TransliterationMode.off,
                    );
              },
            ),
            _SettingDivider(tokens),
            _ActionRow(
              tokens: tokens,
              icon: Icons.download_for_offline_outlined,
              title: strings.downloadAllLyricsTitle,
              buttonLabel: strings.desktopOpenLyricsManager,
              onPressed: () => _openDesktopSubScreen(
                context,
                tokens,
                const LyricsSettingsScreen(),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _BackupSection extends ConsumerWidget {
  const _BackupSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = LirveloThemeTokens.of(context);
    final strings = ref.watch(stringsProvider);
    final settingsCtrl = ref.read(appSettingsProvider.notifier);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionLabel(strings.desktopBackupAndToolsSection, tokens),
        _DesktopCard(
          tokens: tokens,
          children: [
            _ActionRow(
              tokens: tokens,
              icon: Icons.backup_outlined,
              title: strings.desktopSettingsCategoryBackupShort,
              buttonLabel: strings.desktopOpenBackupScreen,
              onPressed: () => _openDesktopSubScreen(
                context,
                tokens,
                const BackupSettingsScreen(),
              ),
            ),
            _SettingDivider(tokens),
            _ActionRow(
              tokens: tokens,
              icon: Icons.auto_fix_high_outlined,
              title: strings.desktopResetSetupWizard,
              buttonLabel: strings.desktopResetSetupWizard,
              onPressed: () => settingsCtrl.resetOnboarding(),
            ),
            _SettingDivider(tokens),
            _ActionRow(
              tokens: tokens,
              icon: Icons.restart_alt_rounded,
              title: strings.resetDefaultsTitle,
              subtitle: strings.resetDefaultsSubtitle,
              buttonLabel: strings.resetDefaultsConfirm,
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: Text(strings.resetDefaultsDialogTitle),
                    content: Text(strings.resetDefaultsDialogBody),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: Text(strings.cancel),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: Text(strings.resetDefaultsConfirm),
                      ),
                    ],
                  ),
                );
                if (ok == true) {
                  await settingsCtrl.resetToDefaults();
                  LirveloToast.show(
                    ToastMessage(content: Text(strings.resetDefaultsSuccess)),
                  );
                }
              },
            ),
          ],
        ),
      ],
    );
  }
}

class _DesktopCategorySection extends ConsumerWidget {
  const _DesktopCategorySection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);
    final settings = ref.watch(appSettingsProvider);
    final lang = ref.watch(appLanguageProvider);

    final shortcuts = [
      (strings.desktopShortcutPlayPause, 'Space'),
      (strings.desktopShortcutSearch, 'Ctrl + F'),
      (strings.desktopShortcutPrevNext, 'Ctrl + ← / →'),
      (strings.desktopShortcutSeek, 'Shift + ← / →'),
      (strings.desktopShortcutVolume, 'Ctrl + ↑ / ↓'),
      (strings.desktopShortcutMute, 'M'),
      (strings.desktopPlayingPanel, 'Ctrl+N'),
      (strings.desktopShortcutQueue, 'Q'),
      (strings.desktopShortcutLyrics, 'L'),
      (strings.desktopShortcutFullscreen, 'F11'),
      (strings.desktopShortcutEscape, 'Esc'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionLabel(strings.desktopSettingsCategoryDesktop, tokens),
        _DesktopCard(
          tokens: tokens,
          children: [
            _ToggleRow(
              key: const Key('desktop_minimize_to_tray_switch'),
              tokens: tokens,
              title: strings.desktopMinimizeToTrayTitle,
              subtitle: strings.desktopMinimizeToTraySubtitle,
              value: settings.minimizeToTrayOnClose,
              onChanged: ref
                  .read(appSettingsProvider.notifier)
                  .setMinimizeToTrayOnClose,
            ),
            _SettingDivider(tokens),
            _SettingRow(
              tokens: tokens,
              title: strings.desktopLanguageLabel,
              subtitle: lang == AppLanguage.tr ? 'Türkçe' : 'English',
              trailing: DesktopPillTabs<AppLanguage>(
                compact: true,
                selected: lang,
                onSelected: (l) =>
                    ref.read(appLanguageProvider.notifier).setLanguage(l),
                items: const [(AppLanguage.tr, 'TR'), (AppLanguage.en, 'EN')],
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _SectionLabel(strings.desktopShortcutsTitle, tokens),
        _DesktopCard(
          tokens: tokens,
          children: [
            for (var i = 0; i < shortcuts.length; i++) ...[
              if (i > 0) _SettingDivider(tokens),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        shortcuts[i].$1,
                        style: tokens.bodyStyle(
                          color: tokens.textColor,
                          fontSize: 13,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.surfaceColor,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: tokens.borderColor),
                      ),
                      child: Text(
                        shortcuts[i].$2,
                        style: tokens.bodyStyle(
                          color: tokens.subtextColor,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          fontFeatures: kTabularFigures,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

Future<void> _openDesktopSubScreen(
  BuildContext context,
  LirveloThemeTokens tokens,
  Widget child,
) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: tokens.surfaceColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: tokens.borderColor),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 780, maxHeight: 620),
        child: ClipRRect(borderRadius: BorderRadius.circular(12), child: child),
      ),
    ),
  );
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text, this.tokens);

  final String text;
  final LirveloThemeTokens tokens;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        text.toUpperCase(),
        style: tokens.bodyStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.2,
          color: tokens.subtextColor,
        ),
      ),
    );
  }
}

class _DesktopCard extends StatelessWidget {
  const _DesktopCard({required this.tokens, required this.children});

  final LirveloThemeTokens tokens;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: tokens.elevatedSurfaceColor,
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        border: Border.all(color: tokens.borderColor.withValues(alpha: 0.7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

class _SettingDivider extends StatelessWidget {
  const _SettingDivider(this.tokens);

  final LirveloThemeTokens tokens;

  @override
  Widget build(BuildContext context) {
    return Divider(height: 1, color: tokens.borderColor.withValues(alpha: 0.5));
  }
}

class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.tokens,
    required this.title,
    this.subtitle,
    required this.trailing,
  });

  final LirveloThemeTokens tokens;
  final String title;
  final String? subtitle;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    final search = context.findAncestorStateOfType<_DesktopSettingsState>();
    return Padding(
      key: search?._target == title ? search?._anchor : null,

      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: tokens.bodyStyle(
                    color: tokens.textColor,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (subtitle != null && subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    style: tokens.bodyStyle(
                      color: tokens.subtextColor,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 16),
          trailing,
        ],
      ),
    );
  }
}

class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    super.key,
    required this.tokens,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final LirveloThemeTokens tokens;
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return _SettingRow(
      tokens: tokens,
      title: title,
      subtitle: subtitle,
      trailing: _DesktopSwitch(
        value: value,
        tokens: tokens,
        onChanged: onChanged,
      ),
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    super.key,
    required this.tokens,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.buttonLabel,
    required this.onPressed,
  });

  final LirveloThemeTokens tokens;
  final IconData icon;
  final String title;
  final String? subtitle;
  final String buttonLabel;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final search = context.findAncestorStateOfType<_DesktopSettingsState>();
    return Padding(
      key: search?._target == title ? search?._anchor : null,

      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      child: Row(
        children: [
          Icon(icon, size: 18, color: tokens.accentColor),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: tokens.bodyStyle(
                    color: tokens.textColor,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (subtitle != null && subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    style: tokens.bodyStyle(
                      color: tokens.subtextColor,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          OutlinedButton(onPressed: onPressed, child: Text(buttonLabel)),
        ],
      ),
    );
  }
}

class _DesktopSwitch extends StatelessWidget {
  const _DesktopSwitch({
    required this.value,
    required this.tokens,
    required this.onChanged,
  });

  final bool value;
  final LirveloThemeTokens tokens;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final motion = LirveloMotionSpec.of(context);
    return Semantics(
      toggled: value,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => onChanged(!value),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
          child: AnimatedContainer(
            curve: LirveloMotionSpec.curveStandard,
            duration: motion.fastFade,
            width: 36,
            height: 20,
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              color: value ? tokens.accentColor : tokens.surfaceColor,
              border: Border.all(
                color: value ? tokens.accentColor : tokens.borderColor,
              ),
            ),
            child: AnimatedAlign(
              duration: motion.spatialMotionEnabled
                  ? motion.durationFast
                  : Duration.zero,
              curve: LirveloMotionSpec.curveStandard,
              alignment: value ? Alignment.centerRight : Alignment.centerLeft,
              child: Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: value ? tokens.onAccentColor : tokens.subtextColor,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PaletteChip extends StatelessWidget {
  const _PaletteChip({
    required this.palette,
    required this.label,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  final LirveloThemePalette palette;
  final String label;
  final bool selected;
  final LirveloThemeTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(tokens.controlRadius),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? tokens.accentColor.withValues(alpha: 0.14)
              : tokens.surfaceColor,
          borderRadius: BorderRadius.circular(tokens.controlRadius),
          border: Border.all(
            color: selected ? tokens.accentColor : tokens.borderColor,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final c in palette.paletteSwatches.take(3))
              Container(
                width: 10,
                height: 10,
                margin: const EdgeInsets.only(right: 3),
                decoration: BoxDecoration(color: c, shape: BoxShape.circle),
              ),
            const SizedBox(width: 4),
            Text(
              label,
              style: tokens.bodyStyle(
                color: selected ? tokens.textColor : tokens.subtextColor,
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AppearanceLivePreview extends StatelessWidget {
  const _AppearanceLivePreview({required this.tokens, required this.strings});

  final LirveloThemeTokens tokens;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final palette = LirveloThemePalette.findById(tokens.packId);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.surfaceColor,
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        border: Border.all(color: tokens.borderColor.withValues(alpha: 0.75)),
        boxShadow: tokens.useDynamicCoverGlow
            ? [
                BoxShadow(
                  color: tokens.accentColor.withValues(alpha: 0.14),
                  blurRadius: 20,
                  offset: const Offset(0, 6),
                ),
              ]
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                strings.desktopPreviewLabel.toUpperCase(),
                style: tokens.bodyStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.2,
                  color: tokens.accentColor,
                ),
              ),
              const Spacer(),
              Text(
                '${palette.wadaNumber} · ${strings.themeName(palette.id)}',
                style: tokens.bodyStyle(
                  fontSize: 11.5,
                  color: tokens.subtextColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(tokens.controlRadius),
                  gradient: LinearGradient(
                    colors: [tokens.accentColor, tokens.secondaryAccentColor],
                  ),
                ),
                child: Icon(
                  Icons.music_note_rounded,
                  color: tokens.onAccentColor,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          'Midnight Signal',
                          style: tokens.bodyStyle(
                            color: tokens.textColor,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (tokens.showFormatBadges) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.elevatedSurfaceColor,
                              borderRadius: BorderRadius.circular(
                                tokens.controlRadius * 0.6,
                              ),
                              border: Border.all(color: tokens.borderColor),
                            ),
                            child: Text(
                              'FLAC · 960 kbps',
                              style: tokens.bodyStyle(
                                color: tokens.subtextColor,
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 6),
                    DesktopProgressTrack(
                      value: 0.62,
                      enabled: false,
                      showThumb: true,
                      tokens: tokens,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AboutSection extends ConsumerWidget {
  const _AboutSection();

  Future<void> _openLink(
    BuildContext context,
    AppStrings strings,
    String url,
  ) async {
    if (!await openLirveloExternalUrl(url) && context.mounted) {
      LirveloToast.show(ToastMessage(content: Text(strings.openLinkFailed)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = LirveloThemeTokens.of(context);
    final strings = ref.watch(stringsProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _DesktopCard(
          tokens: tokens,
          children: [
            Padding(
              padding: const EdgeInsets.all(20),
              child: Row(
                children: [
                  LirveloLogoMark(
                    size: 56,
                    tight: true,
                    upperColor: tokens.textColor,
                    lowerColor: tokens.accentColor,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              'Lirvelo',
                              style: tokens.displayStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w700,
                                color: tokens.textColor,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: tokens.accentColor.withValues(
                                  alpha: 0.14,
                                ),
                                borderRadius: BorderRadius.circular(
                                  tokens.controlRadius,
                                ),
                              ),
                              child: Text(
                                strings.aboutVersion,
                                style: tokens.bodyStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.accentColor,
                                  fontFeatures: kTabularFigures,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          strings.aboutLicenseLabel,
                          style: tokens.bodyStyle(
                            fontSize: 13,
                            color: tokens.subtextColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _SectionLabel(strings.settingsCategoryAbout, tokens),
        _DesktopCard(
          tokens: tokens,
          children: [
            _ActionRow(
              tokens: tokens,
              icon: Icons.code_rounded,
              title: strings.aboutGithubRepo,
              buttonLabel: strings.aboutGithubRepo,
              onPressed: () =>
                  unawaited(_openLink(context, strings, kLirveloGithubRepoUrl)),
            ),
            _SettingDivider(tokens),
            _ActionRow(
              tokens: tokens,
              icon: Icons.bug_report_outlined,
              title: strings.aboutReportIssue,
              buttonLabel: strings.aboutReportIssue,
              onPressed: () async {
                final diagnostics = await fetchDeviceDiagnostics();
                if (!context.mounted) return;
                await _openLink(
                  context,
                  strings,
                  buildPreFilledBugReportUrl(
                    tokens: tokens,
                    androidVersion: diagnostics['androidVersion'],
                    deviceModel: diagnostics['deviceModel'],
                  ),
                );
              },
            ),
            _SettingDivider(tokens),
            _ActionRow(
              tokens: tokens,
              icon: Icons.favorite_border_rounded,
              title: strings.aboutGithubSponsors,
              buttonLabel: strings.aboutGithubSponsors,
              onPressed: () => unawaited(
                _openLink(context, strings, kLirveloGithubSponsorsUrl),
              ),
            ),
            _SettingDivider(tokens),
            _ActionRow(
              tokens: tokens,
              icon: Icons.local_cafe_outlined,
              title: strings.aboutBuyMeACoffee,
              buttonLabel: strings.aboutBuyMeACoffee,
              onPressed: () => unawaited(
                _openLink(context, strings, kLirveloBuyMeACoffeeUrl),
              ),
            ),
            _SettingDivider(tokens),
            _ActionRow(
              tokens: tokens,
              icon: Icons.description_outlined,
              title: MaterialLocalizations.of(context).licensesPageTitle,
              buttonLabel: MaterialLocalizations.of(context).licensesPageTitle,
              onPressed: () {
                showLicensePage(
                  context: context,
                  applicationName: 'Lirvelo',
                  applicationVersion: strings.aboutVersion,
                );
              },
            ),
          ],
        ),
      ],
    );
  }
}
