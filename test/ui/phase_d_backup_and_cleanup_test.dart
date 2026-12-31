import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/backup_files.dart';
import 'package:lirvelo/core/backup_validator.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/library/metadata_editor_dialog.dart';
import 'package:lirvelo/ui/settings/backup_settings_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _RenameFailure implements File {
  _RenameFailure(this.file);

  final File file;

  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) => file.writeAsBytes(bytes, mode: mode, flush: flush);

  @override
  Future<File> rename(String newPath) async =>
      throw FileSystemException('Simulated rename failure', newPath);

  @override
  Future<bool> exists() => file.exists();

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      file.delete(recursive: recursive);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('lirvelo_phase_d_');
  });

  tearDown(() async {
    try {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('failed backup replacement preserves the old file and cleans staging', () async {
    final destination = File(p.join(tempDir.path, 'existing.json'));
    await destination.writeAsString('original');
    final parent = Zone.current;
    await expectLater(
      IOOverrides.runZoned(
        () => writeBackupBytesAtomically(destination, utf8.encode('new')),
        createFile: (path) => _RenameFailure(parent.run(() => File(path))),
      ),
      throwsA(isA<FileSystemException>().having(
        (e) => e.message, 'message', 'Simulated rename failure',
      )),
    );
    expect(await destination.readAsString(), 'original');
    expect(await tempDir.list().length, 1);
    await writeBackupBytesAtomically(destination, utf8.encode('new'));
    expect(await destination.readAsString(), 'new');
    expect(await tempDir.list().length, 1);
  });

  test('BackupValidator.inspectLibraryBackupForPreview reports exact counts for embedded and legacy companion backups', () async {
    final expected = const AppSettings().toJson();

    final legacyBackup = File(p.join(tempDir.path, 'sonea_backup_123.json'));
    final legacySettings = File(p.join(tempDir.path, 'sonea_settings_123.json'));
    await legacyBackup.writeAsString(
      jsonEncode({
        'version': 1,
        'exported_at': 1700000000,
        'favorites': [
          {'path': '/m/a.flac', 'title': 'A', 'added_at': 1},
          {'path': '/m/b.flac', 'title': 'B', 'added_at': 2},
        ],
        'playlists': [
          {
            'name': 'Mix',
            'track_paths': ['/m/a.flac', '/m/c.flac'],
          },
        ],
        'play_stats': [
          {'path': '/m/a.flac', 'play_count': 4},
        ],
      }),
    );
    await legacySettings.writeAsString(
      jsonEncode({'skipSeconds': 15, 'playbackSpeed': 1.25}),
    );

    final previewLegacy = await BackupValidator.inspectLibraryBackupForPreview(
      legacyBackup,
      expectedSettings: expected,
      companionSettings: companionSettingsFile(legacyBackup),
    );
    expect(previewLegacy.version, 1);
    expect(previewLegacy.uniqueTrackRefsCount, 3);
    expect(previewLegacy.playlistsCount, 1);
    expect(previewLegacy.playlistTracksCount, 2);
    expect(previewLegacy.favoritesCount, 2);
    expect(previewLegacy.playStatsCount, 1);
    expect(previewLegacy.lyricsCount, 0);
    expect(previewLegacy.hasEmbeddedSettings, isFalse);
    expect(previewLegacy.hasCompanionSettings, isTrue);
    expect(previewLegacy.settingsCount, 2);
  });

  test('createPreRestoreSafetyBackup creates timestamped library and companion settings backup', () async {
    final backupsDir = p.join(tempDir.path, 'backups');
    final safety = await createPreRestoreSafetyBackup(
      dbPath: p.join(tempDir.path, 'lib.sqlite'),
      backupsDir: backupsDir,
      settings: {'skipSeconds': 20},
      exportLibraryJson: (dbPath, outPath) async {
        await File(outPath).writeAsString(
          jsonEncode({
            'version': 2,
            'exported_at': 1700000001,
            'favorites': [],
            'playlists': [],
            'play_stats': [],
          }),
        );
      },
    );
    expect(await safety.exists(), isTrue);
    expect(p.basename(safety.path), startsWith('lirvelo_safety_backup_'));
    final companion = companionSettingsFile(safety)!;
    expect(await companion.exists(), isTrue);
  });

  testWidgets('BackupSettingsScreen export shows categories and import previews + creates safety backup', (
    tester,
  ) async {
    final backupsDir = p.join(tempDir.path, 'backups');
    Directory(backupsDir).createSync(recursive: true);
    final extBackup = File(p.join(tempDir.path, 'external_backup.json'));
    extBackup.writeAsStringSync(
      jsonEncode({
        'version': 2,
        'exported_at': 1700000123,
        'favorites': [
          {'path': '/m/x.flac', 'title': 'X', 'added_at': 1},
        ],
        'playlists': [],
        'play_stats': [],
        'settings': {'skipSeconds': 30},
      }),
    );

    final events = <String>[];
    String? savedName;

    Future<void> waitForKey(Key key) async {
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
        if (find.byKey(key).evaluate().isNotEmpty) {
          await tester.pump(const Duration(milliseconds: 300));
          return;
        }
      }
      fail('Timed out waiting for widget $key');
    }

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: LirveloThemePalette.wada255.dark.toThemeData(),
          home: BackupSettingsScreen(
            resolveDbPathForTest: () async => p.join(tempDir.path, 'db.sqlite'),
            resolveBackupsDirForTest: () async => backupsDir,
            exportLibraryJsonForTest: (db, outPath) async {
              events.add('export:${p.basename(outPath)}');
              File(outPath).writeAsStringSync(
                jsonEncode({
                  'version': 2,
                  'exported_at': 1700000200,
                  'favorites': [],
                  'playlists': [],
                  'play_stats': [],
                }),
              );
            },
            saveExternalBackupForTest: ({
              required String sourcePath,
              required String suggestedName,
            }) async {
              events.add('save_external');
              savedName = suggestedName;
              return suggestedName;
            },
            pickExternalBackupForTest: () async {
              events.add('pick_external');
              return extBackup.path;
            },
            importLibraryJsonForTest: ({
              required String dbPath,
              required String inputPath,
              required bool allowPlaylistReplacement,
            }) async {
              events.add('import:${p.basename(inputPath)}');
              return jsonEncode({'unmatched_track_references': 0});
            },
          ),
        ),
      ),
    );
    await waitForKey(const Key('backup_export_tile'));

    // Export flow: shows included categories dialog -> calls external save hook.
    await tester.tap(find.byKey(const Key('backup_export_tile')));
    await waitForKey(const Key('backup_export_external_btn'));
    await tester.tap(find.byKey(const Key('backup_export_external_btn')));
    for (var i = 0; i < 40 && !events.contains('save_external'); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
    }
    expect(savedName, isNotNull);
    expect(events, contains('save_external'));

    // Import flow: chooses external file -> shows preview -> creates safety backup BEFORE import.
    events.clear();
    await tester.tap(find.byKey(const Key('backup_import_tile')));
    await waitForKey(const Key('backup_pick_external_btn'));
    await tester.tap(find.byKey(const Key('backup_pick_external_btn')));
    await waitForKey(const Key('backup_preview_dialog'));
    expect(find.byKey(const Key('backup_confirm_restore_btn')), findsOneWidget);
    await tester.tap(find.byKey(const Key('backup_confirm_restore_btn')));
    for (var i = 0;
        i < 40 && !events.any((e) => e.startsWith('import:'));
        i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
    }

    final safetyIdx = events.indexWhere((e) => e.startsWith('export:lirvelo_safety_backup_'));
    final importIdx = events.indexWhere((e) => e.startsWith('import:external_backup.json'));
    expect(safetyIdx, greaterThanOrEqualTo(0));
    expect(importIdx, greaterThan(safetyIdx));
    final filename = events[safetyIdx].substring('export:'.length);
    final safety = File(p.join(backupsDir, filename));
    final settingsFile = companionSettingsFile(safety)!;
    final snapshot = jsonDecode(settingsFile.readAsStringSync()) as Map;
    expect(snapshot['theme_liquid_glass'], isA<bool>());
    expect(snapshot['theme_progress_style'], isA<String>());
  });

  test('cleanupStalePickedCovers removes unapplied files and preserves kept file', () async {
    final stale = await File(p.join(tempDir.path, 'stale.jpg')).writeAsBytes([1]);
    final keep = await File(p.join(tempDir.path, 'keep.jpg')).writeAsBytes([2]);
    await cleanupStalePickedCovers([stale.path, keep.path], keepPath: keep.path);
    expect(await stale.exists(), isFalse);
    expect(await keep.exists(), isTrue);
  });
}
