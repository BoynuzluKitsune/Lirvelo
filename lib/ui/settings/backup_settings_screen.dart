import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/core/backup_files.dart';
import 'package:lirvelo/core/backup_validator.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/replay_gain_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/backup.dart' as rust_backup;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/onboarding/onboarding_screen.dart';
import 'package:lirvelo/library/library_refresh.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';

@visibleForTesting
Future<({int dbBytes, int coverBytes, int coverFiles})>
computeBackupStorageStats({
  required String dbPath,
  required String coversPath,
}) {
  return Isolate.run(() {
    var dbSize = 0;
    try {
      final dbFile = File(dbPath);
      if (dbFile.existsSync()) {
        dbSize += dbFile.lengthSync();
      }
      final walFile = File('$dbPath-wal');
      if (walFile.existsSync()) {
        dbSize += walFile.lengthSync();
      }
    } catch (_) {}

    var coverBytes = 0;
    var coverFiles = 0;
    try {
      final coversDir = Directory(coversPath);
      if (coversDir.existsSync()) {
        for (final entity in coversDir.listSync(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is File) {
            coverFiles++;
            try {
              coverBytes += entity.lengthSync();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}

    return (dbBytes: dbSize, coverBytes: coverBytes, coverFiles: coverFiles);
  });
}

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
      final stats = await computeBackupStorageStats(
        dbPath: dbPath,
        coversPath: coversPath,
      );

      if (mounted) {
        setState(() {
          _dbBytes = stats.dbBytes;
          _coverCacheBytes = stats.coverBytes;
          _coverCacheFiles = stats.coverFiles;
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
      if (await coversDir.exists()) {
        await coversDir.delete(recursive: true);
        await coversDir.create(recursive: true);
      }
      ArtworkThumbnail.clearCoverValidityCache();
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

  List<File> _collectBackupJsonFiles(List<Directory> dirs) {
    final seen = <String>{};
    final matched = <File>[];
    for (final dir in dirs) {
      if (!seen.add(dir.path)) continue;
      try {
        if (!dir.existsSync()) continue;
        for (final entity in dir.listSync(followLinks: false)) {
          if (entity is File && companionSettingsFile(entity) != null) {
            matched.add(entity);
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
    final settings = ref.read(appSettingsProvider).toJson();
    try {
      BackupValidator.encodeSettingsBackup(settings);
      final dbPath = await AppPaths.databasePath();
      final targetDir = await AppPaths.backupsDir();
      final ts = DateTime.now().millisecondsSinceEpoch;
      final file = File(p.join(targetDir, 'lirvelo_backup_$ts.json'));

      await rust_backup.exportBackupJson(
        dbPath: dbPath,
        outputFilePath: file.path,
      );

      await writeSettingsBackupAtomically(
        companionSettingsFile(file)!,
        settings,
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
        final message = switch (e) {
          'BACKUP_LIBRARY_SIZE_LIMIT' => strings.backupLibrarySizeLimit(
            BackupValidator.maxLibraryBackupBytes ~/ (1024 * 1024),
          ),
          'BACKUP_LIBRARY_COUNT_LIMIT' => strings.backupLibraryCountLimit(
            BackupValidator.maxPlaylists,
            BackupValidator.maxTracksPerPlaylist,
            BackupValidator.maxCollectionEntries,
          ),
          FormatException(message: BackupValidator.settingsSizeLimit) =>
            strings.backupSettingsSizeLimit(
              BackupValidator.maxSettingsBackupBytes ~/ 1024,
            ),
          _ => strings.errorMessageLabel(e),
        };
        LirveloToast.show(ToastMessage(content: Text(message)));
      }
    }
  }

  Future<void> _importBackup(AppStrings strings) async {
    final refresh = ref.read(libraryRefreshProvider.notifier);
    final settings = ref.read(appSettingsProvider.notifier);
    final expectedSettings = ref.read(appSettingsProvider).toJson();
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

      final jsonFiles = _collectBackupJsonFiles(searchDirs);

      if (jsonFiles.isEmpty) {
        if (mounted) {
          LirveloToast.show(ToastMessage(content: Text(strings.noBackupFound)));
        }
        return;
      }

      await BackupValidator.validateLibraryBackupFile(jsonFiles.first);

      Future<String> restore({required bool replace}) =>
          rust_backup.importBackupJson(
            dbPath: dbPath,
            inputFilePath: jsonFiles.first.path,
            allowPlaylistReplacement: replace,
          );
      String reportJson;
      try {
        reportJson = await restore(replace: false);
      } catch (error) {
        if (error is! String ||
            !error.startsWith('BACKUP_PLAYLIST_REPLACEMENT_REQUIRED: ')) {
          rethrow;
        }
        if (!mounted) return;
        final confirmed = await showMotionDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(strings.backupPlaylistReplacementTitle),
            content: Text(strings.backupPlaylistReplacementBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(strings.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(strings.backupReplacePlaylists),
              ),
            ],
          ),
        );
        if (confirmed != true || !mounted) return;
        reportJson = await restore(replace: true);
      }

      final report = jsonDecode(reportJson) as Map<String, dynamic>;
      final unmatched = report['unmatched_track_references'] as int;
      String settingsStatus;
      try {
        final companion = companionSettingsFile(jsonFiles.first);
        if (companion == null || !await companion.exists()) {
          settingsStatus = strings.backupSettingsMissing;
        } else {
          final result = await BackupValidator.inspectSettingsBackup(
            companion,
            expectedSettings,
          );
          if (result.settings.isNotEmpty) {
            await settings.applyJson(result.settings);
          }
          settingsStatus = strings.backupSettingsReport(
            result.settings.length,
            result.missing,
            result.skipped,
          );
        }
      } catch (e, st) {
        appLog(
          'BackupSettingsScreen',
          'Companion settings restore incomplete',
          e,
          st,
        );
        settingsStatus = strings.backupSettingsIncomplete;
      }

      refresh.backupRestored();
      if (mounted) {
        await showMotionDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(strings.restoreSuccess),
            content: Text(
              [
                strings.backupUnmatchedTracks(unmatched),
                settingsStatus,
              ].join('\n'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text(strings.close),
              ),
            ],
          ),
        );
      }
    } catch (e, st) {
      appLog('BackupSettingsScreen', '_importBackup failed', e, st);
      if (mounted) {
        const conflictMarker = 'LEGACY_PLAYLIST_NAME_CONFLICT: ';
        if (e is String && e.startsWith(conflictMarker)) {
          final name = e.substring(conflictMarker.length);
          await showMotionDialog<void>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: Text(strings.legacyBackupPlaylistConflictTitle),
              content: Text(strings.legacyBackupPlaylistConflict(name)),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: Text(strings.close),
                ),
              ],
            ),
          );
          return;
        }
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
