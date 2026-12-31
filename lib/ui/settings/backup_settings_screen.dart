import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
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

const _backupLibraryChannel = MethodChannel('com.lirvelo.app/library');
const _backupDesktopChannel = MethodChannel('com.lirvelo.app/desktop');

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
  const BackupSettingsScreen({
    super.key,
    this.resolveDbPathForTest,
    this.resolveBackupsDirForTest,
    this.exportLibraryJsonForTest,
    this.importLibraryJsonForTest,
    this.saveExternalBackupForTest,
    this.pickExternalBackupForTest,
  });

  final Future<String> Function()? resolveDbPathForTest;
  final Future<String> Function()? resolveBackupsDirForTest;
  final Future<void> Function(String dbPath, String outputPath)?
  exportLibraryJsonForTest;
  final Future<String> Function({
    required String dbPath,
    required String inputPath,
    required bool allowPlaylistReplacement,
  })?
  importLibraryJsonForTest;
  final Future<String?> Function({
    required String sourcePath,
    required String suggestedName,
  })?
  saveExternalBackupForTest;
  final Future<String?> Function()? pickExternalBackupForTest;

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

  Future<String> _dbPath() =>
      widget.resolveDbPathForTest?.call() ?? AppPaths.databasePath();

  Future<String> _backupsDir() =>
      widget.resolveBackupsDirForTest?.call() ?? AppPaths.backupsDir();

  Future<void> _exportLibraryJson(String dbPath, String outputPath) =>
      widget.exportLibraryJsonForTest?.call(dbPath, outputPath) ??
      rust_backup.exportBackupJson(dbPath: dbPath, outputFilePath: outputPath);

  Future<String> _importLibraryJson({
    required String dbPath,
    required String inputPath,
    required bool allowPlaylistReplacement,
  }) =>
      widget.importLibraryJsonForTest?.call(
        dbPath: dbPath,
        inputPath: inputPath,
        allowPlaylistReplacement: allowPlaylistReplacement,
      ) ??
      rust_backup.importBackupJson(
        dbPath: dbPath,
        inputFilePath: inputPath,
        allowPlaylistReplacement: allowPlaylistReplacement,
      );

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  String _formatTimestamp(DateTime? dt) {
    if (dt == null) return '-';
    final l = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${l.year}-${two(l.month)}-${two(l.day)} ${two(l.hour)}:${two(l.minute)}';
  }

  Future<void> _refreshStorageStats() async {
    if (_storageLoading) return;
    if (mounted) setState(() => _storageLoading = true);
    try {
      final dbPath = await _dbPath();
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

  Future<List<File>> _collectBackupJsonFiles(List<Directory> dirs) async {
    final seen = <String>{};
    final matched = <File>[];
    for (final dir in dirs) {
      if (!seen.add(dir.path)) continue;
      try {
        if (!await dir.exists()) continue;
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is File && companionSettingsFile(entity) != null) {
            matched.add(entity);
          }
        }
      } catch (e) {
        appLog('BackupSettingsScreen', 'Skipping unreadable backup dir', e);
      }
    }
    final withMtime = <(File, DateTime)>[];
    for (final file in matched) {
      try {
        final stat = await file.stat();
        withMtime.add((file, stat.modified));
      } catch (e) {
        appLog('BackupSettingsScreen', 'Backup stat failed', e);
        withMtime.add((file, DateTime.fromMillisecondsSinceEpoch(0)));
      }
    }
    withMtime.sort((a, b) => b.$2.compareTo(a.$2));
    return withMtime.map((e) => e.$1).toList();
  }

  Future<String?> _saveBackupExternally({
    required File stagedFile,
    required String suggestedName,
  }) async {
    if (widget.saveExternalBackupForTest != null) {
      return widget.saveExternalBackupForTest!(
        sourcePath: stagedFile.path,
        suggestedName: suggestedName,
      );
    }
    if (defaultTargetPlatform == TargetPlatform.windows) {
      final destPath = await _backupDesktopChannel.invokeMethod<String>(
        'saveBackupFile',
        {'suggestedName': suggestedName},
      );
      if (destPath == null || destPath.trim().isEmpty) return null;
      final destFile = File(destPath);
      final bytes = await stagedFile.readAsBytes();
      await destFile.parent.create(recursive: true);
      await writeBackupBytesAtomically(destFile, bytes);
      return p.basename(destFile.path);
    }
    return _backupLibraryChannel.invokeMethod<String>('saveBackupFile', {
      'sourcePath': stagedFile.path,
      'suggestedName': suggestedName,
    });
  }

  Future<String?> _pickExternalBackup() async {
    if (widget.pickExternalBackupForTest != null) {
      return widget.pickExternalBackupForTest!();
    }
    if (defaultTargetPlatform == TargetPlatform.windows) {
      return _backupDesktopChannel.invokeMethod<String>('pickBackupFile');
    }
    return _backupLibraryChannel.invokeMethod<String>('pickBackupFile');
  }

  Map<String, dynamic> _captureBackupSettings() {
    final themeState = ref.read(themeControllerProvider);
    return {
      ...ref.read(appSettingsProvider).toJson(),
      'theme_liquid_glass': themeState.useLiquidGlass,
      'theme_progress_style': themeState.progressBarStyle.name,
    };
  }

  Future<void> _exportBackup(AppStrings strings) async {
    final choice = await showMotionDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(strings.backupExportDialogTitle),
        content: Text(strings.backupExportDialogBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(strings.cancel),
          ),
          TextButton(
            key: const Key('backup_export_local_btn'),
            onPressed: () => Navigator.of(dialogContext).pop('local'),
            child: Text(strings.backupSaveLocally),
          ),
          FilledButton(
            key: const Key('backup_export_external_btn'),
            onPressed: () => Navigator.of(dialogContext).pop('external'),
            child: Text(strings.backupChooseExternalLocation),
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return;

    final settings = _captureBackupSettings();
    try {
      BackupValidator.encodeSettingsBackup(settings);
      final dbPath = await _dbPath();
      final ts = DateTime.now().millisecondsSinceEpoch;
      final suggestedName = 'lirvelo_backup_$ts.json';

      if (choice == 'external') {
        final stagingDir = await Directory.systemTemp.createTemp(
          'lirvelo_ext_bkp_',
        );
        final rawLibFile = File(p.join(stagingDir.path, 'library.json'));
        final combinedFile = File(p.join(stagingDir.path, suggestedName));
        try {
          await _exportLibraryJson(dbPath, rawLibFile.path);
          await writeCombinedBackupFileAtomically(
            sourceLibraryBackup: rawLibFile,
            destination: combinedFile,
            settings: settings,
          );
          final savedLabel = await _saveBackupExternally(
            stagedFile: combinedFile,
            suggestedName: suggestedName,
          );
          if (savedLabel != null && mounted) {
            LirveloToast.show(
              ToastMessage(
                content: Text('${strings.backupSuccess}: $savedLabel'),
              ),
            );
          }
        } finally {
          if (await stagingDir.exists()) {
            await stagingDir.delete(recursive: true);
          }
        }
        return;
      }

      final targetDir = await _backupsDir();
      final file = File(p.join(targetDir, suggestedName));
      await _exportLibraryJson(dbPath, file.path);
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

  Future<(File file, bool cleanupStaging)?> _selectBackupFileToImport(
    AppStrings strings,
    String dbPath,
    String backupsDir,
  ) async {
    final supportDir = File(dbPath).parent;
    final searchDirs = <Directory>[
      Directory(backupsDir),
      Directory(p.join(supportDir.path, 'backups')),
      supportDir,
      if (defaultTargetPlatform == TargetPlatform.android)
        Directory('/sdcard/Download'),
    ];
    final jsonFiles = await _collectBackupJsonFiles(searchDirs);
    if (!mounted) return null;

    final chosen = await showMotionDialog<Object>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(strings.backupSelectSourceTitle),
        content: SizedBox(
          width: 340,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FilledButton.icon(
                  key: const Key('backup_pick_external_btn'),
                  onPressed: () =>
                      Navigator.of(dialogContext).pop('__external__'),
                  icon: const Icon(ActionIcons.openFolder, size: 18),
                  label: Text(strings.backupBrowseExternalFile),
                ),
                if (jsonFiles.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    strings.backupLocalBackupsLabel,
                    style: Theme.of(dialogContext).textTheme.labelMedium,
                  ),
                  const SizedBox(height: 4),
                  for (final file in jsonFiles)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.description_outlined, size: 18),
                      title: Text(
                        p.basename(file.path),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => Navigator.of(dialogContext).pop(file),
                    ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(strings.cancel),
          ),
        ],
      ),
    );
    if (chosen == null || !mounted) return null;
    if (chosen == '__external__') {
      final pickedPath = await _pickExternalBackup();
      if (pickedPath == null || pickedPath.trim().isEmpty) return null;
      return (
        File(pickedPath),
        defaultTargetPlatform == TargetPlatform.android,
      );
    }
    return (chosen as File, false);
  }

  Future<void> _importBackup(AppStrings strings) async {
    final refresh = ref.read(libraryRefreshProvider.notifier);
    final settings = ref.read(appSettingsProvider.notifier);
    final expectedSettings = ref.read(appSettingsProvider).toJson();
    File? selectedFile;
    var cleanupStaging = false;
    try {
      final dbPath = await _dbPath();
      final backupsDir = await _backupsDir();
      final picked = await _selectBackupFileToImport(
        strings,
        dbPath,
        backupsDir,
      );
      if (picked == null || !mounted) return;
      selectedFile = picked.$1;
      cleanupStaging = picked.$2;

      final companion = companionSettingsFile(selectedFile);
      final preview = await BackupValidator.inspectLibraryBackupForPreview(
        selectedFile,
        expectedSettings: expectedSettings,
        companionSettings: companion,
      );
      if (!mounted) return;
      final confirmedPreview = await showMotionDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          key: const Key('backup_preview_dialog'),
          title: Text(strings.backupPreviewTitle),
          content: Text(
            strings.backupPreviewSummary(
              fileName: preview.fileName,
              dateLabel: _formatTimestamp(preview.exportedAt),
              tracks: preview.uniqueTrackRefsCount,
              playlists: preview.playlistsCount,
              playlistEntries: preview.playlistTracksCount,
              favorites: preview.favoritesCount,
              playStats: preview.playStatsCount,
              lyrics: preview.lyricsCount,
              settings: preview.settingsCount,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(strings.cancel),
            ),
            FilledButton(
              key: const Key('backup_confirm_restore_btn'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(strings.backupConfirmRestore),
            ),
          ],
        ),
      );
      if (confirmedPreview != true || !mounted) return;

      final safetyFile = await createPreRestoreSafetyBackup(
        dbPath: dbPath,
        backupsDir: backupsDir,
        settings: _captureBackupSettings(),
        exportLibraryJson: _exportLibraryJson,
      );

      Future<String> restore({required bool replace}) => _importLibraryJson(
        dbPath: dbPath,
        inputPath: selectedFile!.path,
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
        final rawLib = await selectedFile.readAsString();
        final decodedLib = jsonDecode(rawLib) as Map<String, dynamic>;
        final embedded = decodedLib['settings'];
        if (embedded is Map<String, dynamic>) {
          final result = BackupValidator.inspectSettingsMap(
            embedded,
            expectedSettings,
          );
          if (result.settings.isNotEmpty) {
            await settings.applyJson(result.settings);
            if (result.settings.containsKey('theme_progress_style')) {
              await ref
                  .read(themeControllerProvider.notifier)
                  .setProgressBarStyle(
                    ProgressBarStyle.decode(
                      result.settings['theme_progress_style'],
                    ),
                  );
            }
            if (result.settings.containsKey('theme_liquid_glass')) {
              await ref
                  .read(themeControllerProvider.notifier)
                  .setUseLiquidGlass(
                    BackupValidator.normalizeLiquidGlass(
                      result.settings['theme_liquid_glass'],
                    ),
                  );
            }
          }
          settingsStatus = strings.backupSettingsReport(
            result.settings.length,
            result.missing,
            result.skipped,
          );
        } else if (companion == null || !await companion.exists()) {
          settingsStatus = strings.backupSettingsMissing;
        } else {
          final result = await BackupValidator.inspectSettingsBackup(
            companion,
            expectedSettings,
          );
          if (result.settings.isNotEmpty) {
            await settings.applyJson(result.settings);
            if (result.settings.containsKey('theme_progress_style')) {
              await ref
                  .read(themeControllerProvider.notifier)
                  .setProgressBarStyle(
                    ProgressBarStyle.decode(
                      result.settings['theme_progress_style'],
                    ),
                  );
            }
            if (result.settings.containsKey('theme_liquid_glass')) {
              await ref
                  .read(themeControllerProvider.notifier)
                  .setUseLiquidGlass(
                    BackupValidator.normalizeLiquidGlass(
                      result.settings['theme_liquid_glass'],
                    ),
                  );
            }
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
          'Settings restore incomplete',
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
                strings.backupSafetyCreatedNote(p.basename(safetyFile.path)),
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
    } finally {
      if (cleanupStaging && selectedFile != null) {
        try {
          if (await selectedFile.exists()) await selectedFile.delete();
          final parent = selectedFile.parent;
          if (p.basename(parent.path).startsWith('backup-import-') &&
              await parent.exists()) {
            await parent.delete();
          }
        } catch (_) {}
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
    final totalBytes = _coverCacheBytes + _dbBytes;
    final coverRatio = totalBytes > 0
        ? (_coverCacheBytes / totalBytes).clamp(0.0, 1.0)
        : 0.5;
    final coverFlex = totalBytes > 0
        ? (_coverCacheBytes > 0 ? (coverRatio * 1000).round().clamp(40, 960) : 0)
        : 500;
    final dbFlex = totalBytes > 0
        ? (_dbBytes > 0 ? (1000 - coverFlex).clamp(40, 960) : 0)
        : 500;

    return SettingsSubScreenScaffold(
      title: strings.settingsCategoryBackup,
      children: [
        SettingsSectionHeader(
          title: strings.settingsGroupStorage.toUpperCase(),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 4, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.image_outlined, color: tokens.accentColor),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          strings.coverCacheDbTitle,
                          style: TextStyle(
                            color: tokens.textColor,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _storageLoading
                              ? strings.calculatingLabel
                              : _formatBytes(totalBytes),
                          style: TextStyle(
                            color: tokens.subtextColor,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            fontFeatures: kTabularFigures,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: strings.refreshTooltip,
                    icon: Icon(
                      Icons.refresh_rounded,
                      size: 20,
                      color: tokens.subtextColor,
                    ),
                    onPressed: _refreshStorageStats,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              // Proportional 2-segment bar: Covers vs Database on same scale
              ClipRRect(
                key: const Key('backup_storage_bar'),
                borderRadius: BorderRadius.circular(tokens.radiusPill),
                child: SizedBox(
                  height: 8,
                  child: Row(
                    children: [
                      if (coverFlex > 0)
                        Expanded(
                          flex: coverFlex,
                          child: Container(color: tokens.accentColor),
                        ),
                      if (coverFlex > 0 && dbFlex > 0)
                        const SizedBox(width: 2),
                      if (dbFlex > 0)
                        Expanded(
                          flex: dbFlex,
                          child: Container(color: tokens.secondaryAccentColor),
                        ),
                      if (coverFlex == 0 && dbFlex == 0)
                        Expanded(
                          child: Container(
                            color: tokens.borderColor.withValues(alpha: 0.45),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 14,
                runSpacing: 4,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: tokens.accentColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${strings.storageCoversLegend}: ${_formatBytes(_coverCacheBytes)} (${strings.fileCountLabel(_coverCacheFiles)})',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: tokens.subtextColor,
                          fontFeatures: kTabularFigures,
                        ),
                      ),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: tokens.secondaryAccentColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${strings.storageDatabaseLegend}: ${_formatBytes(_dbBytes)}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: tokens.subtextColor,
                          fontFeatures: kTabularFigures,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  side: BorderSide(
                    color: tokens.borderColor.withValues(alpha: 0.75),
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(tokens.buttonRadius),
                  ),
                ),
                onPressed: () => _clearCoverCache(strings),
                icon: const Icon(Icons.cleaning_services_outlined, size: 17),
                label: Text(
                  strings.clearCoverCacheButton,
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
            ],
          ),
        ),
        const SettingsHairlineDivider(),
        ListTile(
          key: const Key('backup_export_tile'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: Icon(Icons.upload_file_rounded, color: tokens.accentColor),
          title: Text(
            strings.exportBackup,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Text(
            strings.exportBackupSubtitle,
            style: TextStyle(color: tokens.subtextColor, fontSize: 12),
          ),
          onTap: () => _exportBackup(strings),
        ),
        const SettingsHairlineDivider(),
        ListTile(
          key: const Key('backup_import_tile'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: Icon(Icons.download_rounded, color: tokens.accentColor),
          title: Text(
            strings.importBackup,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Text(
            strings.importBackupSubtitle,
            style: TextStyle(color: tokens.subtextColor, fontSize: 12),
          ),
          onTap: () => _importBackup(strings),
        ),

        SettingsSectionHeader(
          title: strings.settingsGroupSetup.toUpperCase(),
        ),
        ListTile(
          key: const Key('settings_rerun_wizard_tile'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: Icon(Icons.auto_awesome_outlined, color: tokens.accentColor),
          title: Text(
            strings.rerunSetupWizardTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Text(
            strings.rerunSetupWizardSubtitle,
            style: TextStyle(color: tokens.subtextColor, fontSize: 12),
          ),
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: tokens.subtextColor.withValues(alpha: 0.8),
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
        const SettingsHairlineDivider(),
        ListTile(
          key: const Key('settings_reset_defaults_tile'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: Icon(Icons.restart_alt_rounded, color: tokens.accentColor),
          title: Text(
            strings.resetDefaultsTitle,
            style: TextStyle(
              color: tokens.textColor,
              fontSize: 14.5,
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
    );
  }
}
