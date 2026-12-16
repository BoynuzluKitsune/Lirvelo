import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/library/desktop_library.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'A disk replaced during enumeration cannot overwrite or prune tracks',
    () async {
      final root = await Directory.systemTemp.createTemp('lirvelo-');
      addTearDown(() => root.delete(recursive: true));
      await File(p.join(root.path, 'track.mp3')).create();
      var checks = 0;
      final data = await desktopSnapshot([
        root.path,
      ], matches: (_) async => ++checks == 1);
      expect(data['files'], isEmpty);
      expect((data['volumes'] as List).single['completed'], isFalse);
    },
  );

  test(
    'Nested music folders preserve Unicode and deduplicate overlapping roots',
    () async {
      final root = await Directory.systemTemp.createTemp('lirvelo-');
      addTearDown(() => root.delete(recursive: true));
      final album = await Directory('${root.path}/İstanbul').create();
      final song = await File('${album.path}/Şarkı.FLAC').create();
      await File('${album.path}/notes.txt').create();
      final data = await desktopSnapshot([
        root.path,
        album.path,
      ], matches: (_) async => true);
      final files = data['files'] as List;
      expect(files, hasLength(1));
      expect(p.equals(files.single['path'] as String, song.path), isTrue);
      expect(files.single['fileModified'], isA<int>());
      expect(
        (data['volumes'] as List).every((v) => v['completed'] == true),
        isTrue,
      );
    },
  );

  test('An unavailable drive never authorizes pruning', () async {
    final root = await Directory.systemTemp.createTemp('lirvelo-');
    await root.delete();
    final data = await desktopSnapshot([root.path], matches: (_) async => true);
    expect((data['volumes'] as List).single, {
      'scope': root.path,
      'completed': false,
    });
    expect(data['files'], isEmpty);
    expect(
      (await desktopSnapshot(
        [],
        matches: (_) async => true,
      ))['permissionGranted'],
      isFalse,
    );
  });

  test('Removing a folder cleans up stored root and volume binding', () async {
    SharedPreferences.setMockInitialValues({
      'windowsMusicFolders': [r'C:\Music', r'D:\Lossless'],
      r'volume:C:\Music': r'\\?\Volume{1}\',
      r'volume:D:\Lossless': r'\\?\Volume{2}\',
    });
    await removeDesktopRoot(r'C:\Music');
    expect(await desktopRoots(), [r'D:\Lossless']);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(r'volume:C:\Music'), isNull);
    expect(prefs.getString(r'volume:D:\Lossless'), r'\\?\Volume{2}\');
  });

  test('applyDesktopSetupDefaults imports installer preferences and removes json', () async {
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('lirvelo-setup-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File(p.join(dir.path, 'setup_defaults.json'));
    await file.writeAsString(
      jsonEncode({
        'language': 'tr',
        'themeMode': 'amoled',
        'onlineConsent': false,
        'minimizeToTray': true,
      }),
    );
    await applyDesktopSetupDefaults(overrideSupportDir: dir.path);
    expect(await file.exists(), isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('app_language_code'), 'tr');
    expect(prefs.getString('theme_appearance_mode'), 'dark');
    expect(prefs.getBool('theme_pure_black'), isTrue);
    expect(prefs.getBool('desktop_minimize_to_tray'), isTrue);
  });
}
