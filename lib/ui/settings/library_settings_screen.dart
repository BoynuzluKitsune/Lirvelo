import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart' show libraryProvider;
import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';
import 'package:lirvelo/ui/settings/library_health_screen.dart';

class LibrarySettingsScreen extends ConsumerWidget {
  const LibrarySettingsScreen({super.key});

  Future<void> _showAddExcludedFolderDialog(
    BuildContext context,
    AppStrings strings,
    LibraryFilterController filterController,
  ) async {
    final path = await showMotionDialog<String>(
      context: context,
      builder: (_) => _FolderPathDialog(strings: strings),
    );
    if (path != null && path.trim().isNotEmpty && context.mounted) {
      await filterController.addExcludedFolder(path.trim());
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);
    final appSettings = ref.watch(appSettingsProvider);
    final settingsCtrl = ref.read(appSettingsProvider.notifier);
    final filterState = ref.watch(libraryFilterProvider);
    final filterController = ref.read(libraryFilterProvider.notifier);
    final libraryState = ref.watch(libraryProvider).value;

    final allTracks = libraryState?.tracks ?? const [];
    final hiddenCount = filterState.countHiddenDuplicates(allTracks);

    return SettingsSubScreenScaffold(
      title: strings.settingsCategoryLibrary,
      children: [
        SettingsGroupHeader(title: strings.sectionLibraryScanHeader),
        SettingsGroupCard(
          children: [
            ListTile(
              leading: Icon(Icons.sync_rounded, color: tokens.accentColor),
              title: Text(
                strings.scanLibraryTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                libraryState?.scanning == true
                    ? strings.scanProgress(
                        libraryState!.processed,
                        libraryState.total,
                        libraryState.unreadable,
                      )
                    : (libraryState?.error ??
                          strings.tracksIndexedLabel(
                            libraryState?.tracks.length ?? 0,
                          )),
                style: TextStyle(
                  color: libraryState?.error != null
                      ? Theme.of(context).colorScheme.error
                      : tokens.subtextColor,
                  fontSize: 12,
                ),
              ),
              trailing: FilledButton.tonal(
                onPressed: libraryState?.scanning == true
                    ? null
                    : () => ref.read(libraryProvider.notifier).forceFullScan(),
                child: Text(strings.quickScanButton),
              ),
            ),
            const SettingsDivider(),
            ListTile(
              leading: Icon(
                Icons.health_and_safety_outlined,
                color: tokens.accentColor,
              ),
              title: Text(strings.libraryHealthTitle),
              trailing: const Icon(Icons.chevron_right_rounded),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(tokens.controlRadius),
              ),
              onTap: () => Navigator.of(context).push(
                MotionMaterialPageRoute<void>(
                  builder: (_) => const LibraryHealthScreen(),
                ),
              ),
            ),
            const SettingsDivider(),
            SwitchListTile(
              title: Text(
                strings.autoScanStartupTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              value: appSettings.autoScanOnStartup,
              activeThumbColor: tokens.accentColor,
              onChanged: settingsCtrl.setAutoScanOnStartup,
            ),
          ],
        ),
        const SizedBox(height: 20),

        SettingsGroupHeader(title: strings.settingsGroupLibraryFilters),
        SettingsGroupCard(
          children: [
            SwitchListTile(
              key: const Key('settings_hide_duplicates_switch'),
              title: Row(
                children: [
                  Expanded(
                    child: Text(
                      strings.hideDuplicatesTitle,
                      style: TextStyle(
                        color: tokens.textColor,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (filterState.hideDuplicates && hiddenCount > 0)
                    Container(
                      key: const Key('settings_hidden_duplicates_badge'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.accentColor.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(
                          tokens.controlRadius,
                        ),
                      ),
                      child: Text(
                        strings.hiddenDuplicatesCount(hiddenCount),
                        style: TextStyle(
                          color: tokens.accentColor,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          fontFeatures: kTabularFigures,
                        ),
                      ),
                    ),
                ],
              ),
              subtitle: Text(
                filterState.hideDuplicates && hiddenCount > 0
                    ? '${strings.hideDuplicatesSubtitle} · ${strings.hiddenDuplicatesCount(hiddenCount)}'
                    : strings.hideDuplicatesSubtitle,
                style: TextStyle(color: tokens.subtextColor, fontSize: 12),
              ),
              value: filterState.hideDuplicates,
              activeThumbColor: tokens.accentColor,
              onChanged: filterController.setHideDuplicates,
            ),
            const SettingsDivider(),
            SettingsSegmentedTile<int>(
              title: strings.minDurationTitle,
              value: filterState.minTrackDurationSec,
              options: [
                (0, strings.minDurationOff),
                (15, strings.secShort(15)),
                (30, strings.secShort(30)),
                (60, strings.secShort(60)),
              ],
              onChanged: filterController.setMinDurationSec,
            ),
            const SettingsDivider(),
            ListTile(
              title: Text(
                strings.excludedFoldersTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                filterState.excludedFolders.isEmpty
                    ? strings.excludedFoldersSubtitleHint
                    : strings.foldersHiddenLabel(
                        filterState.excludedFolders.length,
                      ),
                style: TextStyle(color: tokens.subtextColor, fontSize: 12),
              ),
              trailing: IconButton(
                icon: Icon(Icons.add_rounded, color: tokens.accentColor),
                onPressed: () => _showAddExcludedFolderDialog(
                  context,
                  strings,
                  filterController,
                ),
              ),
            ),
            if (filterState.excludedFolders.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: filterState.excludedFolders.map((folder) {
                    return InputChip(
                      chipAnimationStyle: LirveloMotionSpec.of(context)
                          .chipStyle,
                      label: Text(
                        folder,
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      onDeleted: () =>
                          filterController.removeExcludedFolder(folder),
                    );
                  }).toList(),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _FolderPathDialog extends StatefulWidget {
  const _FolderPathDialog({required this.strings});

  final AppStrings strings;

  @override
  State<_FolderPathDialog> createState() => _FolderPathDialogState();
}

class _FolderPathDialogState extends State<_FolderPathDialog> {
  final _controller = TextEditingController(
    text: '/storage/emulated/0/Notifications',
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.strings.excludeFolderDialogTitle),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(
          hintText: '/storage/emulated/0/WhatsApp/Media/WhatsApp Audio',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(widget.strings.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: Text(widget.strings.addAction),
        ),
      ],
    );
  }
}
