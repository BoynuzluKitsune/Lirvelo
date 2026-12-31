import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/replay_gain_controller.dart';
import 'package:lirvelo/playback/sleep_timer_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:lirvelo/ui/components/equalizer_dialog.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';
import 'package:material_ui/material_ui.dart';

/// Boards 10-1 & 10-2: Frameless Audio & Playback screen with inline 5-band EQ.
class AudioSettingsScreen extends ConsumerWidget {
  const AudioSettingsScreen({super.key});

  String _formatDb(double db) {
    final sign = db >= 0 ? '+' : '';
    return '$sign${db.toStringAsFixed(1)} dB';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);
    final appSettings = ref.watch(appSettingsProvider);
    final settingsCtrl = ref.read(appSettingsProvider.notifier);
    final rgState = ref.watch(replayGainControllerProvider);
    final rgController = ref.read(replayGainControllerProvider.notifier);
    final currentTrack = ref.watch(
      playbackControllerProvider.select((s) => s.value?.currentTrack),
    );
    final rgReadout = currentTrack != null
        ? rgController.describeActiveGain(currentTrack)
        : null;
    final timerState = ref.watch(sleepTimerControllerProvider);
    final timerController = ref.read(sleepTimerControllerProvider.notifier);

    return SettingsSubScreenScaffold(
      title: strings.settingsCategoryAudio,
      children: [
        // EKOLAYZER — inline 5-band EQ directly visible (Board 10-1)
        SettingsSectionHeader(
          title: strings.settingsGroupEqualizer.toUpperCase(),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: EqualizerPanel(frameless: true),
        ),
        const SettingsHairlineDivider(),
        SwitchListTile(
          key: const Key('settings_disable_builtin_dsp_switch'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(
            strings.disableBuiltInDspTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Text(
            strings.disableBuiltInDspSubtitle,
            style: TextStyle(color: tokens.subtextColor, fontSize: 12),
          ),
          value: appSettings.disableBuiltInDsp,
          activeThumbColor: tokens.accentColor,
          onChanged: settingsCtrl.setDisableBuiltInDsp,
        ),
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) ...[
          const SettingsHairlineDivider(),
          SwitchListTile(
            key: const Key('settings_experimental_audio_offload_switch'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            title: Text(
              strings.experimentalAudioOffloadTitle,
              style: TextStyle(
                color: tokens.textColor,
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            subtitle: Text(
              strings.experimentalAudioOffloadSubtitle,
              style: TextStyle(color: tokens.subtextColor, fontSize: 12),
            ),
            value: appSettings.experimentalAudioOffload,
            activeThumbColor: tokens.accentColor,
            onChanged: settingsCtrl.setExperimentalAudioOffload,
          ),
        ],

        // SES DENGELEME (ReplayGain)
        SettingsSectionHeader(
          title: strings.settingsGroupReplayGain.toUpperCase(),
        ),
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
        const SettingsHairlineDivider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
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
                        fontSize: 14.5,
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
                semanticFormatterCallback: (v) =>
                    '${v >= 0 ? '+' : ''}${v.toStringAsFixed(1)} dB',
                onChanged: rgController.setPreAmpGainDb,
              ),
            ],
          ),
        ),
        const SettingsHairlineDivider(),
        SwitchListTile(
          key: const Key('settings_replaygain_clipping_switch'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(
            strings.preventClippingTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Text(
            strings.preventClippingSubtitle,
            style: TextStyle(color: tokens.subtextColor, fontSize: 12),
          ),
          value: rgState.preventClipping,
          activeThumbColor: tokens.accentColor,
          onChanged: rgController.setPreventClipping,
        ),
        if (rgReadout != null) ...[
          const SettingsHairlineDivider(),
          Padding(
            key: const Key('settings_replaygain_live_readout'),
            padding: const EdgeInsets.fromLTRB(4, 10, 4, 12),
            child: Row(
              children: [
                Icon(ActionIcons.tune, size: 16, color: tokens.accentColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    strings.replayGainActiveTrackLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: tokens.subtextColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${strings.replayGainTagLabel}: ${rgReadout.tagDb != null ? _formatDb(rgReadout.tagDb!) : strings.replayGainNoTag} · ${strings.replayGainEffectiveLabel}: ${_formatDb(rgReadout.effectiveDb)}',
                  style: TextStyle(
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

        // OYNATMA (Board 10-2)
        SettingsSectionHeader(
          title: strings.settingsGroupPlayback.toUpperCase(),
        ),
        SwitchListTile(
          key: const Key('settings_auto_continue_switch'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(
            strings.autoContinueTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Text(
            strings.autoContinueSubtitle,
            style: TextStyle(color: tokens.subtextColor, fontSize: 12),
          ),
          value: appSettings.autoContinue,
          activeThumbColor: tokens.accentColor,
          onChanged: settingsCtrl.setAutoContinue,
        ),
        const SettingsHairlineDivider(),
        SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(
            strings.pauseOnDisconnectTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Text(
            strings.pauseOnDisconnectSubtitle,
            style: TextStyle(color: tokens.subtextColor, fontSize: 12),
          ),
          value: appSettings.pauseOnNoisy,
          activeThumbColor: tokens.accentColor,
          onChanged: settingsCtrl.setPauseOnNoisy,
        ),
        const SettingsHairlineDivider(),
        SettingsSegmentedTile<AudioInterruptionBehavior>(
          title: strings.interruptionBehaviorTitle,
          value: appSettings.interruptionBehavior,
          options: [
            (AudioInterruptionBehavior.duck, strings.interruptionDuck),
            (AudioInterruptionBehavior.pause, strings.interruptionPause),
          ],
          onChanged: settingsCtrl.setInterruptionBehavior,
        ),
        const SettingsHairlineDivider(),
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
        const SettingsHairlineDivider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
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
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    strings.formatPlaybackSpeedBadge(appSettings.playbackSpeed),
                    style: TextStyle(
                      color: tokens.accentColor,
                      fontWeight: FontWeight.w700,
                      fontFeatures: kTabularFigures,
                    ),
                  ),
                ],
              ),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTickMarkColor: tokens.onAccentColor.withValues(
                    alpha: 0.7,
                  ),
                  inactiveTickMarkColor: tokens.subtextColor.withValues(
                    alpha: 0.45,
                  ),
                  tickMarkShape: const RoundSliderTickMarkShape(
                    tickMarkRadius: 1.6,
                  ),
                ),
                child: Slider(
                  value: appSettings.playbackSpeed,
                  min: 0.75,
                  max: 2.0,
                  divisions: 25,
                  activeColor: tokens.accentColor,
                  semanticFormatterCallback: (v) =>
                      strings.formatPlaybackSpeedBadge(v),
                  onChanged: settingsCtrl.setPlaybackSpeed,
                ),
              ),
            ],
          ),
        ),
        const SettingsHairlineDivider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    ActionIcons.sleepTimer,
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
                        fontSize: 14.5,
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
              const SizedBox(height: 10),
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
                        chipAnimationStyle: LirveloMotionSpec.of(context)
                            .chipStyle,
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
    );
  }
}
