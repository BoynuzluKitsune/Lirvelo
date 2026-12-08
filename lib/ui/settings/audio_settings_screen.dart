import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sonea/l10n/app_strings.dart';
import 'package:sonea/playback/replay_gain_controller.dart';
import 'package:sonea/playback/sleep_timer_controller.dart';
import 'package:sonea/settings/app_settings_controller.dart';
import 'package:sonea/theme/sonea_theme_tokens.dart';
import 'package:sonea/ui/components/equalizer_dialog.dart';
import 'package:sonea/ui/settings/settings_widgets.dart';

class AudioSettingsScreen extends ConsumerWidget {
  const AudioSettingsScreen({super.key});

  String _formatDb(double db) {
    final sign = db >= 0 ? '+' : '';
    return '$sign${db.toStringAsFixed(1)} dB';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(stringsProvider);
    final tokens = SoneaThemeTokens.of(context);
    final appSettings = ref.watch(appSettingsProvider);
    final settingsCtrl = ref.read(appSettingsProvider.notifier);
    final rgState = ref.watch(replayGainControllerProvider);
    final rgController = ref.read(replayGainControllerProvider.notifier);
    final timerState = ref.watch(sleepTimerControllerProvider);
    final timerController = ref.read(sleepTimerControllerProvider.notifier);

    return SettingsSubScreenScaffold(
      title: strings.settingsCategoryAudio,
      children: [
        // 5-Band Equalizer quick entry
        SettingsGroupCard(
          children: [
            SettingsHubTile(
              key: const Key('settings_open_equalizer_tile'),
              icon: Icons.equalizer_rounded,
              iconColor: tokens.accentColor,
              title: strings.equalizerTitle,
              subtitle: strings.equalizerSubtitle,
              onTap: () => showDialog<void>(
                context: context,
                builder: (_) => const EqualizerDialog(),
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),

        // ReplayGain Group
        SettingsGroupHeader(title: strings.settingsGroupReplayGain),
        SettingsGroupCard(
          children: [
            SettingsSegmentedTile<ReplayGainMode>(
              title: strings.replayGainTitle,
              subtitle: strings.replayGainSubtitle,
              value: rgState.mode,
              options: [
                (ReplayGainMode.off, strings.replayGainOff),
                (ReplayGainMode.track, strings.replayGainTrack),
                (ReplayGainMode.album, strings.replayGainAlbum),
              ],
              onChanged: rgController.setMode,
            ),
            const SettingsDivider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          strings.preAmpTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: tokens.textColor,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _formatDb(rgState.preAmpGainDb),
                        style: TextStyle(
                          color: tokens.accentColor,
                          fontWeight: FontWeight.w700,
                          fontFeatures: kTabularFigures,
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    key: const Key('settings_replaygain_preamp_slider'),
                    value: rgState.preAmpGainDb.clamp(-6.0, 6.0),
                    min: -6.0,
                    max: 6.0,
                    divisions: 24,
                    activeColor: tokens.accentColor,
                    onChanged: rgController.setPreAmpGainDb,
                  ),
                ],
              ),
            ),
            const SettingsDivider(),
            SwitchListTile(
              key: const Key('settings_replaygain_clipping_switch'),
              title: Text(
                strings.preventClippingTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                strings.preventClippingSubtitle,
                style: TextStyle(
                  color: tokens.subtextColor,
                  fontSize: 12,
                ),
              ),
              value: rgState.preventClipping,
              activeThumbColor: tokens.accentColor,
              onChanged: rgController.setPreventClipping,
            ),
          ],
        ),
        const SizedBox(height: 20),

        // Playback Behavior & Sleep Timer Group
        SettingsGroupHeader(title: strings.settingsGroupPlayback),
        SettingsGroupCard(
          children: [
            SwitchListTile(
              title: Text(
                strings.gaplessPlaybackTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                strings.gaplessPlaybackSubtitle,
                style: TextStyle(
                  color: tokens.subtextColor,
                  fontSize: 12,
                ),
              ),
              value: appSettings.gaplessPlayback,
              activeThumbColor: tokens.accentColor,
              onChanged: settingsCtrl.setGaplessPlayback,
            ),
            const SettingsDivider(),
            SwitchListTile(
              key: const Key('settings_auto_continue_switch'),
              title: Text(
                strings.autoContinueTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                strings.autoContinueSubtitle,
                style: TextStyle(
                  color: tokens.subtextColor,
                  fontSize: 12,
                ),
              ),
              value: appSettings.autoContinue,
              activeThumbColor: tokens.accentColor,
              onChanged: settingsCtrl.setAutoContinue,
            ),
            const SettingsDivider(),
            SwitchListTile(
              title: Text(
                strings.pauseOnDisconnectTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                strings.pauseOnDisconnectSubtitle,
                style: TextStyle(
                  color: tokens.subtextColor,
                  fontSize: 12,
                ),
              ),
              value: appSettings.pauseOnNoisy,
              activeThumbColor: tokens.accentColor,
              onChanged: settingsCtrl.setPauseOnNoisy,
            ),
            const SettingsDivider(),
            SettingsSegmentedTile<AudioInterruptionBehavior>(
              title: strings.interruptionBehaviorTitle,
              value: appSettings.interruptionBehavior,
              options: [
                (AudioInterruptionBehavior.duck, strings.interruptionDuck),
                (AudioInterruptionBehavior.pause, strings.interruptionPause),
              ],
              onChanged: settingsCtrl.setInterruptionBehavior,
            ),
            const SettingsDivider(),
            SettingsSegmentedTile<int>(
              title: strings.seekSkipIntervalTitle,
              value: appSettings.skipSeconds,
              options: [
                (5, strings.secShort(5)),
                (10, strings.secShort(10)),
                (15, strings.secShort(15)),
                (30, strings.secShort(30)),
              ],
              onChanged: settingsCtrl.setSkipSeconds,
            ),
            const SettingsDivider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          strings.defaultPlaybackSpeedTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: tokens.textColor,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${appSettings.playbackSpeed.toStringAsFixed(2)}x',
                        style: TextStyle(
                          color: tokens.accentColor,
                          fontWeight: FontWeight.w700,
                          fontFeatures: kTabularFigures,
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    value: appSettings.playbackSpeed,
                    min: 0.75,
                    max: 2.0,
                    divisions: 25,
                    activeColor: tokens.accentColor,
                    onChanged: settingsCtrl.setPlaybackSpeed,
                  ),
                ],
              ),
            ),
            const SettingsDivider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.bedtime_outlined,
                        size: 20,
                        color: timerState.isActive
                            ? tokens.accentColor
                            : tokens.subtextColor,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          strings.sleepTimerTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: tokens.textColor,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        timerState.isActive
                            ? (timerState.isEndOfTrack
                                ? strings.sleepEndOfTrack
                                : strings.sleepMinutes(
                                    ((timerState.remainingSeconds ?? 0) / 60)
                                        .ceil(),
                                  ))
                            : strings.modeOff,
                        style: TextStyle(
                          color: timerState.isActive
                              ? tokens.accentColor
                              : tokens.subtextColor,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          fontFeatures: kTabularFigures,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      if (timerState.isActive)
                        OutlinedButton.icon(
                          onPressed: timerController.cancelTimer,
                          icon: const Icon(Icons.close_rounded, size: 16),
                          label: Text(strings.cancelTimer),
                        )
                      else ...[
                        for (final mins in const [15, 30, 60])
                          ActionChip(
                            label: Text(
                              strings.minsChipShort(mins),
                              style: const TextStyle(
                                fontSize: 12,
                                fontFeatures: kTabularFigures,
                              ),
                            ),
                            onPressed: () => timerController.startTimer(mins),
                          ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}
