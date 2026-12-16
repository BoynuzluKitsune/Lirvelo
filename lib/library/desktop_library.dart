import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/core/online_consent.dart';

import 'package:file_selector/file_selector.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

const _key = 'windowsMusicFolders';
const audioExtensions = {
  '.mp3',
  '.flac',
  '.wav',
  '.ogg',
  '.opus',
  '.m4a',
  '.aac',
  '.aiff',
  '.wv',
};

Future<void> applyDesktopSetupDefaults({String? overrideSupportDir}) async {
  try {
    final support = overrideSupportDir ?? await AppPaths.supportDir();
    final file = File(p.join(support, 'setup_defaults.json'));
    if (!await file.exists()) return;
    final raw = await file.readAsString();
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) {
      final prefs = await SharedPreferences.getInstance();
      final lang = decoded['language'];
      if (lang == 'tr' || lang == 'en') {
        await prefs.setString('app_language_code', lang as String);
      }
      final theme = decoded['themeMode'];
      if (theme == 'amoled') {
        await prefs.setString('theme_appearance_mode', 'dark');
        await prefs.setBool('theme_pure_black', true);
      } else if (theme == 'dark' || theme == 'light' || theme == 'system') {
        await prefs.setString('theme_appearance_mode', theme as String);
        await prefs.setBool('theme_pure_black', false);
      }
      final tray = decoded['minimizeToTrayOnClose'] ?? decoded['minimizeToTray'];
      if (tray is bool) {
        await prefs.setBool('desktop_minimize_to_tray', tray);
      }
      final consent =
          decoded['onlineConsentGranted'] ?? decoded['onlineConsent'];
      if (consent is bool) {
        try {
          await updateOnlineConsent(consent);
        } catch (_) {
          await prefs.setBool(onlineConsentKey, consent);
        }
      }
      final packId = decoded['themePackId'];
      if (packId is String && packId.isNotEmpty) {
        await prefs.setString('theme_pack_id', packId);
      }
      final cornerStyle = decoded['cornerStyle'];
      if (cornerStyle is String) {
        final radius = switch (cornerStyle) {
          'sharp' => 4.0,
          'soft' => 12.0,
          'rounded' => 20.0,
          _ => null,
        };
        if (radius != null) {
          await prefs.setDouble('theme_corner_radius', radius);
        }
      }
    }
    await file.delete();
  } catch (_) {}
}

Future<List<String>> desktopRoots() async =>
    (await SharedPreferences.getInstance()).getStringList(_key) ?? [];

final desktopRootsProvider =
    AsyncNotifierProvider<DesktopRootsNotifier, List<String>>(
      DesktopRootsNotifier.new,
    );

class DesktopRootsNotifier extends AsyncNotifier<List<String>> {
  @override
  Future<List<String>> build() => desktopRoots();

  Future<void> refresh() async {
    state = AsyncData(await desktopRoots());
  }

  Future<void> add(String root) async {
    await addDesktopRoot(root);
    state = AsyncData(await desktopRoots());
  }

  Future<void> remove(String root) async {
    await removeDesktopRoot(root);
    state = AsyncData(await desktopRoots());
  }
}

const _desktop = MethodChannel('com.lirvelo.app/desktop');
Future<String?> _volumeId(String root) =>
    _desktop.invokeMethod<String>('volumeId', root);

Future<Map<Object?, Object?>> scanDesktopRoots() async {
  final prefs = await SharedPreferences.getInstance();
  return desktopSnapshot(
    await desktopRoots(),
    matches: (root) async {
      final expected = prefs.getString('volume:$root');
      return expected != null && expected == await _volumeId(root);
    },
  );
}

Future<void> chooseDesktopRoot() async {
  final root = await getDirectoryPath();
  if (root == null) return;
  await addDesktopRoot(root);
}

Future<void> addDesktopRoot(String root) async {
  final roots = await desktopRoots();
  if (roots.any((r) => p.equals(r, root) || p.isWithin(r, root))) return;
  final prefs = await SharedPreferences.getInstance();
  final id = await _volumeId(root);
  if (id == null) {
    throw PlatformException(
      code: 'unidentified_volume',
      message: 'Choose a folder on a local drive.',
    );
  }
  await prefs.setString('volume:$root', id);
  await prefs.setStringList(_key, [...roots, root]);
}

Future<void> removeDesktopRoot(String root) async {
  final prefs = await SharedPreferences.getInstance();
  final roots = prefs.getStringList(_key) ?? [];
  final updated = roots.where((r) => !p.equals(r, root)).toList();
  await prefs.remove('volume:$root');
  await prefs.setStringList(_key, updated);
}

Future<Map<Object?, Object?>> desktopSnapshot(
  List<String> roots, {
  required Future<bool> Function(String) matches,
}) async {
  final files = <String, Map<String, Object>>{};
  final volumes = <Map<String, Object>>[];
  for (final root in roots) {
    if (!await matches(root)) {
      volumes.add({'scope': root, 'completed': false});
      continue;
    }
    final batch = <String, Map<String, Object>>{};
    var completed = true;
    try {
      await for (final entity in Directory(
        root,
      ).list(recursive: true, followLinks: false)) {
        if (entity is! File ||
            !audioExtensions.contains(p.extension(entity.path).toLowerCase())) {
          continue;
        }
        final stat = await entity.stat();
        if (stat.type != FileSystemEntityType.file) {
          completed = false;
          continue;
        }
        batch[p.canonicalize(entity.path)] = {
          'path': entity.path,
          'fileModified': stat.modified.millisecondsSinceEpoch,
        };
      }
    } on FileSystemException {
      completed = false;
    }
    if (await matches(root)) {
      files.addAll(batch);
    } else {
      completed = false;
    }
    volumes.add({'scope': root, 'completed': completed});
  }
  return {
    'permissionGranted': roots.isNotEmpty,
    'files': files.values.toList(),
    'volumes': volumes,
  };
}

Future<String?> pickDesktopCover(String target) async {
  final input = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(label: 'Artwork', extensions: ['jpg', 'jpeg', 'png', 'webp']),
    ],
  );
  if (input == null) return null;
  final data = await input.readAsBytes();
  final codec = await ui.instantiateImageCodec(
    data,
    targetWidth: 512,
    allowUpscaling: false,
  );
  try {
    final frame = await codec.getNextFrame();
    try {
      final bytes = await frame.image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      if (bytes == null) return null;
      final output = File(p.setExtension(target, '.png'));
      if (p.equals(input.path, output.path)) return null;
      await output.writeAsBytes(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
        flush: true,
      );
      return output.path;
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}
