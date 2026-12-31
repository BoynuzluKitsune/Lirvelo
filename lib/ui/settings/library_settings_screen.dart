import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart' show libraryProvider;
import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/settings/library_health_screen.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';
import 'package:material_ui/material_ui.dart';

/// Board 11-1: Frameless Library & Scanning settings screen.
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
        SettingsSectionHeader(
          title: strings.sectionLibraryScanHeader.toUpperCase(),
        ),
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: Icon(Icons.sync_rounded, color: tokens.accentColor),
          title: Text(
            strings.scanLibraryTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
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
              fontFeatures: kTabularFigures,
            ),
          ),
          trailing: FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: tokens.accentColor,
              foregroundColor: tokens.onAccentColor,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(tokens.buttonRadius),
              ),
            ),
            onPressed: libraryState?.scanning == true
                ? null
                : () => ref.read(libraryProvider.notifier).forceFullScan(),
            child: Text(strings.quickScanButton),
          ),
        ),
        const SettingsHairlineDivider(),
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: Icon(
            Icons.health_and_safety_outlined,
            color: tokens.accentColor,
          ),
          title: Text(
            strings.libraryHealthTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: tokens.subtextColor.withValues(alpha: 0.8),
          ),
          onTap: () => Navigator.of(context).push(
            MotionMaterialPageRoute<void>(
              builder: (_) => const LibraryHealthScreen(),
            ),
          ),
        ),
        const SettingsHairlineDivider(),
        SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(
            strings.autoScanStartupTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          value: appSettings.autoScanOnStartup,
          activeThumbColor: tokens.accentColor,
          onChanged: settingsCtrl.setAutoScanOnStartup,
        ),

        SettingsSectionHeader(
          title: strings.settingsGroupLibraryFilters.toUpperCase(),
        ),
        SwitchListTile(
          key: const Key('settings_hide_duplicates_switch'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(
            strings.hideDuplicatesTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (filterState.hideDuplicates && hiddenCount > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 2, bottom: 2),
                  child: Text(
                    strings.hiddenDuplicatesCount(hiddenCount),
                    key: const Key('settings_hidden_duplicates_badge'),
                    style: TextStyle(
                      color: tokens.accentColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      fontFeatures: kTabularFigures,
                    ),
                  ),
                ),
              Text(
                strings.hideDuplicatesSubtitle,
                style: TextStyle(color: tokens.subtextColor, fontSize: 12),
              ),
            ],
          ),
          value: filterState.hideDuplicates,
          activeThumbColor: tokens.accentColor,
          onChanged: filterController.setHideDuplicates,
        ),
        const SettingsHairlineDivider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 14, 4, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                strings.minDurationTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
              SettingsSegmentedBar<int>(
                selected: filterState.minTrackDurationSec,
                options: [
                  (0, strings.minDurationOff, const Key('lib_filter_dur_0')),
                  (
                    15,
                    strings.secShort(15),
                    const Key('lib_filter_dur_15'),
                  ),
                  (
                    30,
                    strings.secShort(30),
                    const Key('lib_filter_dur_30'),
                  ),
                  (
                    60,
                    strings.secShort(60),
                    const Key('lib_filter_dur_60'),
                  ),
                ],
                onSelected: filterController.setMinDurationSec,
              ),
            ],
          ),
        ),
        const SettingsHairlineDivider(),
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(
            strings.excludedFoldersTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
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
            tooltip: strings.addExcludedFolderTooltip,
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
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: filterState.excludedFolders.map((folder) {
                return InputChip(
                  chipAnimationStyle: LirveloMotionSpec.of(context).chipStyle,
                  label: Text(folder, style: const TextStyle(fontSize: 11.5)),
                  onDeleted: () =>
                      filterController.removeExcludedFolder(folder),
                );
              }).toList(),
            ),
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
