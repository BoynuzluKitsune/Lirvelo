import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/core/backup_validator.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart' show libraryProvider;
import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/replay_gain_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/backup.dart' as rust_backup;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/onboarding/onboarding_screen.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';

class BackupSettingsScreen extends ConsumerStatefulWidget {
  const BackupSettingsScreen({super.key});

  @override
  ConsumerState<BackupSettingsScreen> createState() =>
      _BackupSettingsScreenState();
}

class _BackupSettingsScreenState extends ConsumerState<BackupSettingsScreen> {
  int _coverCacheBytes = 0;
  int _coverCacheFiles = 0;
  int _dbBytes = 0;
  bool _storageLoading = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refreshStorageStats());
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  Future<void> _refreshStorageStats() async {
    if (_storageLoading) return;
    if (mounted) setState(() => _storageLoading = true);
    try {
      final dbPath = await AppPaths.databasePath();
      final coversPath = await AppPaths.coversDir();

      int dbSize = 0;
      final dbFile = File(dbPath);
      if (dbFile.existsSync()) {
        dbSize = dbFile.lengthSync();
      }
      final walFile = File('$dbPath-wal');
      if (walFile.existsSync()) {
        dbSize += walFile.lengthSync();
      }

      int coverBytes = 0;
      int coverFiles = 0;
      final coversDir = Directory(coversPath);
      if (coversDir.existsSync()) {
        for (final entity in coversDir.listSync(recursive: true)) {
          if (entity is File) {
            coverFiles++;
            coverBytes += entity.lengthSync();
          }
        }
      }

      if (mounted) {
        setState(() {
          _dbBytes = dbSize;
          _coverCacheBytes = coverBytes;
          _coverCacheFiles = coverFiles;
          _storageLoading = false;
        });
      }
    } catch (e) {
      appLog('BackupSettingsScreen', '_refreshStorageStats failed: $e');
      if (mounted) setState(() => _storageLoading = false);
    }
  }

  Future<void> _clearCoverCache(AppStrings strings) async {
    try {
      final coversPath = await AppPaths.coversDir();
      final coversDir = Directory(coversPath);
      if (coversDir.existsSync()) {
        await coversDir.delete(recursive: true);
        await coversDir.create(recursive: true);
      }
      PaintingBinding.instance.imageCache.clear();
      await _refreshStorageStats();
      if (mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.coverCacheCleared)),
        );
      }
    } catch (e) {
      if (mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.errorMessageLabel(e))),
        );
      }
    }
  }

  List<File> _collectBackupJsonFiles(
    List<Directory> dirs,
    List<String> nameFragments,
  ) {
    final seen = <String>{};
    final matched = <File>[];
    for (final dir in dirs) {
      if (!seen.add(dir.path)) continue;
      try {
        if (!dir.existsSync()) continue;
        for (final entity in dir.listSync(followLinks: false)) {
          if (entity is File) {
            final name = p.basename(entity.path);
            if (name.endsWith('.json') && nameFragments.any(name.contains)) {
              matched.add(entity);
            }
          }
        }
      } catch (e) {
        appLog('BackupSettingsScreen', 'Skipping unreadable backup dir', e);
      }
    }
    matched.sort((a, b) {
      try {
        return b.lastModifiedSync().compareTo(a.lastModifiedSync());
      } catch (e) {
        appLog('BackupSettingsScreen', 'Backup mtime compare failed', e);
        return 0;
      }
    });
    return matched;
  }

  Future<void> _exportBackup(AppStrings strings) async {
    try {
      final dbPath = await AppPaths.databasePath();
      final targetDir = await AppPaths.backupsDir();
      final ts = DateTime.now().millisecondsSinceEpoch;
      final file = File(p.join(targetDir, 'lirvelo_backup_$ts.json'));

      await rust_backup.exportBackupJson(
        dbPath: dbPath,
        outputFilePath: file.path,
      );

      final settingsFile = File(p.join(targetDir, 'lirvelo_settings_$ts.json'));
      await settingsFile.writeAsString(
        jsonEncode(ref.read(appSettingsProvider).toJson()),
      );

      if (mounted) {
        LirveloToast.show(
          ToastMessage(
            content: Text('${strings.backupSuccess}: ${p.basename(file.path)}'),
          ),
        );
      }
    } catch (e, st) {
      appLog('BackupSettingsScreen', '_exportBackup failed', e, st);
      if (mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.errorMessageLabel(e))),
        );
      }
    }
  }

  Future<void> _importBackup(AppStrings strings) async {
    try {
      final dbPath = await AppPaths.databasePath();
      final primaryBackupDir = Directory(await AppPaths.backupsDir());
      final supportDir = File(dbPath).parent;
      final searchDirs = <Directory>[
        primaryBackupDir,
        Directory(p.join(supportDir.path, 'backups')),
        supportDir,
        Directory('/sdcard/Download'),
      ];

      final jsonFiles = _collectBackupJsonFiles(searchDirs, const [
        'lirvelo_backup',
        'sonea_backup',
      ]);

      if (jsonFiles.isEmpty) {
        if (mounted) {
          LirveloToast.show(ToastMessage(content: Text(strings.noBackupFound)));
        }
        return;
      }

      await BackupValidator.validateLibraryBackupFile(jsonFiles.first);

      await rust_backup.importBackupJson(
        dbPath: dbPath,
        inputFilePath: jsonFiles.first.path,
      );

      ref.invalidate(libraryProvider);

      final settingsFiles = _collectBackupJsonFiles(searchDirs, const [
        'lirvelo_settings',
        'sonea_settings',
      ]);
      if (settingsFiles.isNotEmpty) {
        try {
          final sanitized =
              await BackupValidator.validateAndSanitizeSettingsFile(
                settingsFiles.first,
              );
          if (sanitized.isNotEmpty) {
            await ref.read(appSettingsProvider.notifier).applyJson(sanitized);
          }
        } catch (e, st) {
          appLog(
            'BackupSettingsScreen',
            'Companion settings restore skipped',
            e,
            st,
          );
        }
      }

      if (mounted) {
        LirveloToast.show(ToastMessage(content: Text(strings.restoreSuccess)));
      }
    } catch (e, st) {
      appLog('BackupSettingsScreen', '_importBackup failed', e, st);
      if (mounted) {
        LirveloToast.show(
          ToastMessage(content: Text(strings.errorMessageLabel(e))),
        );
      }
    }
  }

  Future<void> _confirmAndResetDefaults(AppStrings strings) async {
    final confirmed = await showMotionDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(strings.resetDefaultsDialogTitle),
        content: Text(strings.resetDefaultsDialogBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            key: const Key('settings_reset_confirm_btn'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(strings.resetDefaultsConfirm),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    await Future.wait([
      ref.read(appLanguageProvider.notifier).resetToSystemDefault(),
      ref.read(themeControllerProvider.notifier).resetToDefaults(),
      ref.read(appSettingsProvider.notifier).resetToDefaults(),
      ref.read(libraryFilterProvider.notifier).resetToDefaults(),
      ref.read(replayGainControllerProvider.notifier).resetToDefaults(),
    ]);
    ref
        .read(lyricsControllerProvider.notifier)
        .setMode(TransliterationMode.under);

    if (mounted) {
      final updatedStrings = ref.read(stringsProvider);
      LirveloToast.show(
        ToastMessage(content: Text(updatedStrings.resetDefaultsSuccess)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);

    return SettingsSubScreenScaffold(
      title: strings.settingsCategoryBackup,
      children: [
        SettingsGroupHeader(title: strings.settingsGroupStorage),
        SettingsGroupCard(
          children: [
            ListTile(
              leading: Icon(Icons.image_outlined, color: tokens.accentColor),
              title: Text(
                strings.coverCacheDbTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                _storageLoading
                    ? strings.calculatingLabel
                    : strings.storageSummaryLine(
                        _formatBytes(_coverCacheBytes),
                        strings.fileCountLabel(_coverCacheFiles),
                        _formatBytes(_dbBytes),
                      ),
                style: TextStyle(
                  color: tokens.subtextColor,
                  fontSize: 12,
                  fontFeatures: kTabularFigures,
                ),
              ),
              trailing: IconButton(
                icon: Icon(
                  Icons.refresh_rounded,
                  size: 20,
                  color: tokens.subtextColor,
                ),
                onPressed: _refreshStorageStats,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _clearCoverCache(strings),
                      icon: const Icon(
                        Icons.cleaning_services_outlined,
                        size: 17,
                      ),
                      label: Text(
                        strings.clearCoverCacheButton,
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SettingsDivider(),
            ListTile(
              leading: Icon(
                Icons.upload_file_rounded,
                color: tokens.accentColor,
              ),
              title: Text(
                strings.exportBackup,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                strings.exportBackupSubtitle,
                style: TextStyle(color: tokens.subtextColor, fontSize: 12),
              ),
              onTap: () => _exportBackup(strings),
            ),
            const SettingsDivider(),
            ListTile(
              leading: Icon(Icons.download_rounded, color: tokens.accentColor),
              title: Text(
                strings.importBackup,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                strings.importBackupSubtitle,
                style: TextStyle(color: tokens.subtextColor, fontSize: 12),
              ),
              onTap: () => _importBackup(strings),
            ),
          ],
        ),
        const SizedBox(height: 20),

        SettingsGroupHeader(title: strings.settingsGroupSetup),
        SettingsGroupCard(
          children: [
            ListTile(
              key: const Key('settings_rerun_wizard_tile'),
              leading: Icon(
                Icons.auto_awesome_outlined,
                color: tokens.accentColor,
              ),
              title: Text(
                strings.rerunSetupWizardTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                strings.rerunSetupWizardSubtitle,
                style: TextStyle(color: tokens.subtextColor, fontSize: 12),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: tokens.subtextColor,
              ),
              onTap: () {
                Navigator.of(context).push(
                  MotionMaterialPageRoute<void>(
                    builder: (routeContext) => OnboardingScreen(
                      onCompleted: () {
                        if (Navigator.of(routeContext).canPop()) {
                          Navigator.of(routeContext).pop();
                        }
                      },
                    ),
                  ),
                );
              },
            ),
            const SettingsDivider(),
            ListTile(
              key: const Key('settings_reset_defaults_tile'),
              leading: Icon(
                Icons.restart_alt_rounded,
                color: tokens.accentColor,
              ),
              title: Text(
                strings.resetDefaultsTitle,
                style: TextStyle(
                  color: tokens.textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                strings.resetDefaultsSubtitle,
                style: TextStyle(color: tokens.subtextColor, fontSize: 12),
              ),
              onTap: () => _confirmAndResetDefaults(strings),
            ),
          ],
        ),
      ],
    );
  }
}
