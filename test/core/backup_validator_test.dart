import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/backup_files.dart';
import 'package:lirvelo/core/backup_validator.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:path/path.dart' as p;

void main() {
  group('BackupValidator security & schema checks', () {
    test(
      'settings backup accepts 256 KiB and rejects one extra byte',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'settings-limit-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final file = File(p.join(directory.path, 'settings.json'));
        final empty = {'library_sort_tracks': ''};
        final framing = utf8.encode(jsonEncode(empty)).length;
        final count = BackupValidator.maxSettingsBackupBytes - framing;
        final exact = {'library_sort_tracks': 'x' * count};
        await writeSettingsBackupAtomically(file, exact);
        expect(await file.length(), BackupValidator.maxSettingsBackupBytes);
        expect(
          await BackupValidator.validateAndSanitizeSettingsFile(file),
          exact,
        );

        final tooLarge = {'library_sort_tracks': 'x' * (count + 1)};
        await expectLater(
          writeSettingsBackupAtomically(file, tooLarge),
          throwsFormatException,
        );
        expect(await file.length(), BackupValidator.maxSettingsBackupBytes);
        await file.writeAsString(' ', mode: FileMode.append);
        await expectLater(
          BackupValidator.validateAndSanitizeSettingsFile(file),
          throwsFormatException,
        );
      },
    );

    test('legacy and v2 playlist entry checks reject limit plus one', () {
      for (final version in [1, 2]) {
        final tracks = <Object>[
          for (var i = 0; i < BackupValidator.maxTracksPerPlaylist; i++)
            if (version == 1)
              '/track.flac'
            else
              {'entry_id': i + 1, 'path': '/track.flac'},
        ];
        final backup = {
          'version': version,
          'favorites': [],
          'play_stats': [],
          'playlists': [
            {
              'id': 1,
              'name': 'Mix',
              version == 1 ? 'track_paths' : 'tracks': tracks,
            },
          ],
        };
        expect(
          BackupValidator.validateLibraryBackupJsonString(jsonEncode(backup)),
          isNotEmpty,
        );
        tracks.add(
          version == 1
              ? '/track.flac'
              : {'entry_id': tracks.length + 1, 'path': '/track.flac'},
        );
        expect(
          () => BackupValidator.validateLibraryBackupJsonString(
            jsonEncode(backup),
          ),
          throwsFormatException,
        );
      }
    });

    test(
      'settings restore counts missing, invalid, and unsupported keys',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'settings-report-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final file = File(p.join(directory.path, 'settings.json'));
        await file.writeAsString(
          jsonEncode({
            'skipSeconds': 20,
            'lyricsAutoScroll': 'off',
            'theme_pure_black': true,
            'online_consent_granted': true,
          }),
        );
        final expected = const AppSettings().toJson();
        final result = await BackupValidator.inspectSettingsBackup(
          file,
          expected,
        );
        expect(result.settings, {'skipSeconds': 20});
        expect(result.skipped, 3);
        expect(result.missing, expected.length - 3);
      },
    );

    test(
      'companion restore pairs the original directory, timestamp, and brand',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'lirvelo-backup-pair-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final backup = File('${directory.path}/sonea_backup_123.json');
        final companion = companionSettingsFile(backup)!;
        expect(
          companion.path,
          '${directory.path}${Platform.pathSeparator}sonea_settings_123.json',
        );
        expect(
          companionSettingsFile(
            File('${directory.path}/copy_sonea_backup_123.json'),
          ),
          isNull,
        );
        await writeSettingsBackupAtomically(companion, {'playbackSpeed': 1.25});
        await writeSettingsBackupAtomically(companion, {'playbackSpeed': 1.5});
        expect(
          await BackupValidator.validateAndSanitizeSettingsFile(companion),
          {'playbackSpeed': 1.5},
        );

        final blocked = Directory(p.join(directory.path, 'blocked.json'));
        await blocked.create();
        await expectLater(
          writeSettingsBackupAtomically(File(blocked.path), {
            'playbackSpeed': 1.25,
          }),
          throwsA(isA<FileSystemException>()),
        );
        expect(
          await directory.list().map((item) => item.path).toList(),
          unorderedEquals([companion.path, blocked.path]),
        );
      },
    );

    test('accepts valid v1 library backup JSON', () {
      const valid = '''
      {
        "version": 1,
        "exported_at": 1700000000,
        "favorites": [{"path": "/music/a.flac", "title": "Song A", "artist": "Art", "added_at": 1}],
        "playlists": [{"name": "Mix", "track_paths": ["/music/a.flac"]}],
        "play_stats": [{"path": "/music/a.flac", "play_count": 3, "last_played": 1700000000}]
      }
      ''';
      final decoded = BackupValidator.validateLibraryBackupJsonString(valid);
      expect(decoded['version'], 1);
    });

    test('rejects unsupported schema version, non-object root, and malformed entries', () {
      expect(
        () => BackupValidator.validateLibraryBackupJsonString('[]'),
        throwsFormatException,
      );
      expect(
        () => BackupValidator.validateLibraryBackupJsonString(
          '{"version":3,"favorites":[],"playlists":[],"play_stats":[]}',
        ),
        throwsFormatException,
      );
      expect(
        () => BackupValidator.validateLibraryBackupJsonString(
          '{"version":1,"favorites":[{"path":123}],"playlists":[],"play_stats":[]}',
        ),
        throwsFormatException,
      );
    });

    test('accepts v2 duplicate tracks and rejects duplicate entry IDs', () {
      const backup = '''
        {"version":2,"favorites":[],"play_stats":[],"playlists":[
          {"id":4,"name":"Mix","tracks":[
            {"entry_id":11,"path":"/a.flac"},{"entry_id":12,"path":"/a.flac"}
          ]},
          {"id":5,"name":"Mix","tracks":[]}
        ]}
      ''';
      expect(
        BackupValidator.validateLibraryBackupJsonString(backup)['version'],
        2,
      );
      expect(
        () => BackupValidator.validateLibraryBackupJsonString(
          backup.replaceFirst('"entry_id":12', '"entry_id":11'),
        ),
        throwsFormatException,
      );
      expect(
        () => BackupValidator.validateLibraryBackupJsonString(
          backup.replaceFirst(
            '"entry_id":12',
            '"entry_id":9223372036854775807',
          ),
        ),
        throwsFormatException,
      );
    });

    test('rejects path traversal and empty backup files', () async {
      await expectLater(
        BackupValidator.validateLibraryBackupFile(File('../escape.json')),
        throwsFormatException,
      );

      final tmpDir = Directory.systemTemp.createTempSync('lirvelo_bkp_val_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));
      final emptyFile = File('${tmpDir.path}/empty.json')
        ..writeAsStringSync('');
      await expectLater(
        BackupValidator.validateLibraryBackupFile(emptyFile),
        throwsFormatException,
      );
    });

    test('sanitizes companion settings JSON to strict allowlist', () {
      const raw = '''
      {
        "playbackSpeed": 1.25,
        "autoScanOnStartup": false,
        "gaplessPlayback": false,
        "injectedEvilKey": "rm -rf /",
        "__proto__": {"admin": true}
      }
      ''';
      final sanitized = BackupValidator.validateAndSanitizeSettingsJsonString(
        raw,
      );
      expect(
        sanitized.keys,
        containsAll(['playbackSpeed', 'autoScanOnStartup']),
      );
      expect(sanitized.containsKey('injectedEvilKey'), isFalse);
      expect(sanitized.containsKey('__proto__'), isFalse);
      expect(sanitized.containsKey('gaplessPlayback'), isFalse);
    });

    test('allowlist retains every key serialized by AppSettings.toJson() and theme_pure_black', () {
      final defaults = const AppSettings().toJson();
      final sanitized = BackupValidator.validateAndSanitizeSettingsJsonString(
        jsonEncode({...defaults, 'theme_pure_black': true}),
      );
      expect(
        sanitized.keys.toSet(),
        equals({...defaults.keys, 'theme_pure_black'}),
      );
      expect(sanitized['theme_pure_black'], isTrue);
    });
  });
}
