import 'dart:convert';
import 'dart:io';

import 'package:lirvelo/core/backup_validator.dart';
import 'package:path/path.dart' as p;

File? companionSettingsFile(File backup) {
  final name = p.basename(backup.path);
  for (final app in ['lirvelo', 'sonea']) {
    for (final prefix in ['${app}_backup', '${app}_safety_backup']) {
      if (name == '$prefix.json' ||
          (name.startsWith('${prefix}_') && name.endsWith('.json'))) {
        final suffix = name.substring(prefix.length);
        final settingsPrefix = prefix.contains('safety')
            ? '${app}_safety_settings'
            : '${app}_settings';
        return File(p.join(backup.parent.path, '$settingsPrefix$suffix'));
      }
    }
  }
  return null;
}

Future<void> writeSettingsBackupAtomically(
  File destination,
  Map<String, dynamic> settings,
) async {
  final bytes = BackupValidator.encodeSettingsBackup(settings);
  final stagingDir = await destination.parent.createTemp('.lirvelo-backup-');
  final stagingFile = File(p.join(stagingDir.path, 'settings.json'));
  try {
    await stagingFile.writeAsBytes(bytes, flush: true);
    await stagingFile.rename(destination.path);
  } finally {
    if (await stagingFile.exists()) await stagingFile.delete();
    await stagingDir.delete();
  }
}

Future<File> writeCombinedBackupFileAtomically({
  required File sourceLibraryBackup,
  required File destination,
  required Map<String, dynamic> settings,
}) async {
  BackupValidator.encodeSettingsBackup(settings);
  final raw = await sourceLibraryBackup.readAsString();
  final decoded = BackupValidator.validateLibraryBackupJsonString(raw);
  decoded['settings'] = settings;
  final encoded = utf8.encode(const JsonEncoder.withIndent('  ').convert(decoded));
  if (encoded.length > BackupValidator.maxLibraryBackupBytes) {
    throw 'BACKUP_LIBRARY_SIZE_LIMIT';
  }
  await writeBackupBytesAtomically(destination, encoded);
  return destination;
}

Future<void> writeBackupBytesAtomically(File destination, List<int> bytes) async {
  final stagingDir = await destination.parent.createTemp('.lirvelo-backup-');
  final stagingFile = File(p.join(stagingDir.path, 'backup.json'));
  try {
    await stagingFile.writeAsBytes(bytes, flush: true);
    // Replace on the same volume. Never remove the last good backup first.
    await stagingFile.rename(destination.path);
  } finally {
    if (await stagingFile.exists()) await stagingFile.delete();
    await stagingDir.delete();
  }
}

Future<File> createPreRestoreSafetyBackup({
  required String dbPath,
  required String backupsDir,
  required Map<String, dynamic> settings,
  required Future<void> Function(String dbPath, String outputPath)
  exportLibraryJson,
}) async {
  final dir = Directory(backupsDir);
  await dir.create(recursive: true);
  final ts = DateTime.now().millisecondsSinceEpoch;
  final safetyFile = File(p.join(dir.path, 'lirvelo_safety_backup_$ts.json'));
  await exportLibraryJson(dbPath, safetyFile.path);
  final companion = companionSettingsFile(safetyFile);
  if (companion != null) {
    await writeSettingsBackupAtomically(companion, settings);
  }
  return safetyFile;
}
