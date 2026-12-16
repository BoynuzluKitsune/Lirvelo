import 'dart:io';
import 'dart:typed_data' hide Int64List;

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary, Int64List;
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/src/rust/frb_generated.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:path/path.dart' as p;

void main() {
  test('Windows release DLL retains favorites across a missing volume', () async {
    final dll = File('build/windows/x64/runner/Release/rust_lib_lirvelo.dll')
        .absolute;
    await RustLib.init(externalLibrary: ExternalLibrary.open(dll.path));
    // The Rust connection pool holds SQLite files open until the process exits.
    // Keep this isolated fixture in the disposable Flutter build tree.
    final root = await Directory('build').absolute
        .createTemp('lirvelo-native-');
    final db = p.join(root.path, 'library.db');
    final music = await Directory(p.join(root.path, 'Müzik')).create();
    final song = File(p.join(music.path, 'Şarkı.wav'));
    // One second of mono PCM silence.
    final bytes = ByteData(44 + 16000);
    bytes.buffer.asUint8List().setAll(0, 'RIFF    WAVEfmt '.codeUnits);
    bytes.setUint32(4, bytes.lengthInBytes - 8, Endian.little);
    bytes.setUint32(16, 16, Endian.little);
    bytes.setUint16(20, 1, Endian.little);
    bytes.setUint16(22, 1, Endian.little);
    bytes.setUint32(24, 8000, Endian.little);
    bytes.setUint32(28, 16000, Endian.little);
    bytes.setUint16(32, 2, Endian.little);
    bytes.setUint16(34, 16, Endian.little);
    bytes.buffer.asUint8List().setAll(36, 'data'.codeUnits);
    bytes.setUint32(40, 16000, Endian.little);
    await song.writeAsBytes(bytes.buffer.asUint8List());
    await rust.initializeDatabase(dbPath: db);
    Future<void> scan(bool present) async {
      await rust
          .scanPaths(
            dbPath: db,
            cacheDir: p.join(root.path, 'cache'),
            paths: [
              if (present) rust.MediaPath(path: song.path, fileModified: 1),
            ],
            volumes: [rust.ScanVolume(scope: music.path, completed: present)],
          )
          .drain<void>();
    }

    await scan(true);
    final track = (await rust.searchTracks(dbPath: db, query: '')).single;
    expect(track.path, song.path);
    await rust.addTracksToFavorites(
      dbPath: db,
      trackIds: Int64List.fromList([track.id]),
    );
    await scan(false);
    await scan(true);
    expect((await rust.listFavoriteTracks(dbPath: db)).single.id, track.id);
  });
}
