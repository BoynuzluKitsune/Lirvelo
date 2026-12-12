import 'dart:io';

import 'package:lirvelo/core/backup_validator.dart';
import 'package:path/path.dart' as p;

File? companionSettingsFile(File backup) {
  final name = p.basename(backup.path);
  for (final app in ['lirvelo', 'sonea']) {
    final prefix = '${app}_backup';
    if (name == '$prefix.json' ||
        (name.startsWith('${prefix}_') && name.endsWith('.json'))) {
      return File(
        p.join(
          backup.parent.path,
          '${app}_settings${name.substring(prefix.length)}',
        ),
      );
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
