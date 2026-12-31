import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/components/online_consent_dialog.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';
import 'package:material_ui/material_ui.dart';

/// Board 10-3: Frameless Lyrics settings screen (`GÖRÜNÜM` & `OTOMATİK VE ÇEVRİMDIŞI`).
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

    final cov = lyricsState.coverage;
    final coveredCount = cov != null
        ? cov.syncedCount + cov.plainCount + cov.instrumentalCount
        : 0;
    final totalCount = cov?.totalTracks ?? 0;
    final progressValue = lyricsState.isBulkDownloading
        ? (lyricsState.bulkTotal > 0
              ? (lyricsState.bulkProcessed / lyricsState.bulkTotal)
                    .clamp(0.0, 1.0)
              : null)
        : (totalCount > 0 ? (coveredCount / totalCount).clamp(0.0, 1.0) : 0.0);

    return SettingsSubScreenScaffold(
      title: strings.settingsCategoryLyrics,
      children: [
        SettingsSectionHeader(
          title: strings.settingsGroupLyricsDisplay.toUpperCase(),
        ),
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
        const SettingsHairlineDivider(),
        SettingsSegmentedTile<LyricsAlignment>(
          title: strings.lyricsAlignmentTitle,
          value: appSettings.lyricsAlignment,
          options: [
            (LyricsAlignment.left, strings.alignLeft),
            (LyricsAlignment.center, strings.alignCenter),
          ],
          onChanged: settingsCtrl.setLyricsAlignment,
        ),
        const SettingsHairlineDivider(),
        SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(
            strings.lyricsAutoScrollTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          value: appSettings.lyricsAutoScroll,
          activeThumbColor: tokens.accentColor,
          onChanged: settingsCtrl.setLyricsAutoScroll,
        ),

        SettingsSectionHeader(
          title: strings.settingsGroupLyricsSources.toUpperCase(),
        ),
        SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(
            strings.autoFetchLyricsTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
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
        const SettingsHairlineDivider(),
        SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(
            strings.romajiTranslitTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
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
        const SettingsHairlineDivider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 14, 4, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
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
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (cov != null)
                    Text(
                      '$coveredCount / $totalCount',
                      style: TextStyle(
                        color: tokens.accentColor,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        fontFeatures: kTabularFigures,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(tokens.radiusPill),
                child: LinearProgressIndicator(
                  minHeight: 5,
                  value: progressValue,
                  valueColor: AlwaysStoppedAnimation<Color>(tokens.accentColor),
                  backgroundColor: tokens.borderColor.withValues(alpha: 0.4),
                ),
              ),
              const SizedBox(height: 8),
              if (lyricsState.bulkFailed > 0 ||
                  lyricsState.bulkSkipped > 0 ||
                  lyricsState.bulkWasCancelled ||
                  lyricsState.bulkHadError)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    strings.lyricsBulkDetails(
                      lyricsState.bulkFailed,
                      lyricsState.bulkSkipped,
                      lyricsState.bulkWasCancelled,
                      lyricsState.bulkHadError,
                    ),
                    style: TextStyle(color: tokens.subtextColor, fontSize: 12),
                  ),
                ),
              if (lyricsState.isBulkDownloading) ...[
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
                const SizedBox(height: 12),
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
                  style: TextStyle(color: tokens.subtextColor, fontSize: 12),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      key: const Key('bulk_lyrics_start_btn'),
                      style: FilledButton.styleFrom(
                        backgroundColor: tokens.accentColor,
                        foregroundColor: tokens.onAccentColor,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            tokens.buttonRadius,
                          ),
                        ),
                      ),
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
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(
                          color: tokens.borderColor.withValues(alpha: 0.75),
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            tokens.buttonRadius,
                          ),
                        ),
                      ),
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
    );
  }
}
