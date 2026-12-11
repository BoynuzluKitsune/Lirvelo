import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/components/online_consent_dialog.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';

class LyricsSettingsScreen extends ConsumerWidget {
  const LyricsSettingsScreen({super.key});

  Future<void> _confirmAndClearAutoLyricsCache(
    BuildContext context, {
    required AppStrings strings,
    required LyricsController lyricsNotifier,
  }) async {
    final confirmed = await showMotionDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(strings.clearAutoLyricsDialogTitle),
        content: Text(strings.clearAutoLyricsDialogBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            key: const Key('clear_auto_lyrics_confirm_btn'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(strings.clearAutoLyricsConfirm),
          ),
        ],
      ),
    );

    if (confirmed != true || !context.mounted) return;

    try {
      final cleared = await lyricsNotifier.clearAutoCache();
      if (context.mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.clearAutoLyricsSuccess(cleared))),
        );
      }
    } catch (e, st) {
      appLog(
        'LyricsSettingsScreen',
        '_confirmAndClearAutoLyricsCache failed',
        e,
        st,
      );
      if (context.mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.errorMessageLabel(e))),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);
    final appSettings = ref.watch(appSettingsProvider);
    final settingsCtrl = ref.read(appSettingsProvider.notifier);
    final lyricsState = ref.watch(lyricsControllerProvider);
    final lyricsNotifier = ref.read(lyricsControllerProvider.notifier);

    return SettingsSubScreenScaffold(
      title: strings.settingsCategoryLyrics,
      children: [
        SettingsGroupHeader(title: strings.settingsGroupLyricsDisplay),
        SettingsGroupCard(
          children: [
            SettingsSegmentedTile<LyricsFontSize>(
              title: strings.lyricsFontSizeTitle,
              value: appSettings.lyricsFontSize,
              options: [
                (LyricsFontSize.small, strings.sizeSmall),
                (LyricsFontSize.medium, strings.sizeMedium),
                (LyricsFontSize.large, strings.sizeLarge),
              ],
              onChanged: settingsCtrl.setLyricsFontSize,
            ),
            const SettingsDivider(),
            SettingsSegmentedTile<LyricsAlignment>(
              title: strings.lyricsAlignmentTitle,
              value: appSettings.lyricsAlignment,
              options: [
                (LyricsAlignment.left, strings.alignLeft),
                (LyricsAlignment.center, strings.alignCenter),
              ],
              onChanged: settingsCtrl.setLyricsAlignment,
            ),
            const SettingsDivider(),
            SwitchListTile(
              title: Text(
                strings.lyricsAutoScrollTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              value: appSettings.lyricsAutoScroll,
              activeThumbColor: tokens.accentColor,
              onChanged: settingsCtrl.setLyricsAutoScroll,
            ),
          ],
        ),
        const SizedBox(height: 20),

        SettingsGroupHeader(title: strings.settingsGroupLyricsSources),
        SettingsGroupCard(
          children: [
            SwitchListTile(
              title: Text(
                strings.autoFetchLyricsTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                strings.autoFetchLyricsSubtitle,
                style: TextStyle(color: tokens.subtextColor, fontSize: 12),
              ),
              value: appSettings.autoFetchLyrics,
              activeThumbColor: tokens.accentColor,
              onChanged: settingsCtrl.setAutoFetchLyrics,
            ),
            const SettingsDivider(),
            SwitchListTile(
              title: Text(
                strings.romajiTranslitTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                strings.romajiTranslitSubtitle,
                style: TextStyle(color: tokens.subtextColor, fontSize: 12),
              ),
              value: appSettings.japaneseTransliteration,
              activeThumbColor: tokens.accentColor,
              onChanged: (enabled) {
                settingsCtrl.setJapaneseTransliteration(enabled);
                lyricsNotifier.setMode(
                  enabled ? TransliterationMode.under : TransliterationMode.off,
                );
              },
            ),
            const SettingsDivider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.cloud_download_outlined,
                        size: 20,
                        color: tokens.accentColor,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          strings.downloadAllLyricsTitle,
                          style: TextStyle(
                            color: tokens.textColor,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (lyricsState.coverage != null)
                        Flexible(
                          child: Text(
                            strings.lyricsCoverageBadge(
                              lyricsState.coverage!.syncedCount +
                                  lyricsState.coverage!.plainCount,
                              lyricsState.coverage!.instrumentalCount,
                              lyricsState.coverage!.totalTracks,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.end,
                            style: TextStyle(
                              color: tokens.accentColor,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              fontFeatures: kTabularFigures,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  if (lyricsState.bulkFailed > 0 ||
                      lyricsState.bulkSkipped > 0 ||
                      lyricsState.bulkWasCancelled ||
                      lyricsState.bulkHadError)
                    Text(
                      strings.lyricsBulkDetails(
                        lyricsState.bulkFailed,
                        lyricsState.bulkSkipped,
                        lyricsState.bulkWasCancelled,
                        lyricsState.bulkHadError,
                      ),
                      style: TextStyle(
                        color: tokens.subtextColor,
                        fontSize: 12,
                      ),
                    ),
                  if (lyricsState.isBulkDownloading) ...[
                    LinearProgressIndicator(
                      value: lyricsState.bulkTotal > 0
                          ? (lyricsState.bulkProcessed / lyricsState.bulkTotal)
                                .clamp(0.0, 1.0)
                          : null,
                      valueColor: AlwaysStoppedAnimation<Color>(
                        tokens.accentColor,
                      ),
                      backgroundColor: tokens.borderColor.withValues(
                        alpha: 0.4,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      strings.lyricsBulkProgress(
                        lyricsState.bulkProcessed,
                        lyricsState.bulkTotal,
                        lyricsState.bulkSynced + lyricsState.bulkPlain,
                        lyricsState.bulkInstrumental,
                        lyricsState.bulkNotFound,
                      ),
                      style: TextStyle(
                        color: tokens.subtextColor,
                        fontSize: 12,
                        fontFeatures: kTabularFigures,
                      ),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      key: const Key('bulk_lyrics_cancel_btn'),
                      onPressed: lyricsNotifier.cancelBulkDownload,
                      icon: const Icon(Icons.stop_circle_outlined, size: 18),
                      label: Text(strings.cancel),
                    ),
                  ] else ...[
                    Text(
                      lyricsState.bulkTotal > 0
                          ? strings.lyricsBulkLastRun(
                              lyricsState.bulkProcessed,
                              lyricsState.bulkTotal,
                              lyricsState.bulkSynced + lyricsState.bulkPlain,
                              lyricsState.bulkInstrumental,
                              lyricsState.bulkNotFound,
                            )
                          : strings.lyricsBulkIdleHint,
                      style: TextStyle(
                        color: tokens.subtextColor,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.tonalIcon(
                          key: const Key('bulk_lyrics_start_btn'),
                          onPressed: () async {
                            if (await requestOnlineConsent(context, strings) &&
                                context.mounted) {
                              await lyricsNotifier.startBulkDownload();
                            }
                          },
                          icon: const Icon(Icons.download_rounded, size: 18),
                          label: Text(strings.downloadAllLyricsTitle),
                        ),
                        OutlinedButton.icon(
                          key: const Key('clear_auto_lyrics_cache_btn'),
                          onPressed: () => _confirmAndClearAutoLyricsCache(
                            context,
                            strings: strings,
                            lyricsNotifier: lyricsNotifier,
                          ),
                          icon: const Icon(
                            Icons.cleaning_services_outlined,
                            size: 17,
                          ),
                          label: Text(strings.clearAutoLyricsTitle),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}
