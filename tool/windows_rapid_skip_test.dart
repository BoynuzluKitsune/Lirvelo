import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/playback/lirvelo_audio_handler.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;

import '../third_party/just_audio_media_kit/test/windows_platform.dart';

// Mono, 16-bit PCM silence at 8 kHz.
Uint8List _wav(int seconds) {
  final size = 16000 * seconds;
  final data = ByteData(44 + size);
  final bytes = data.buffer.asUint8List();
  void word(int offset, int value) =>
      data.setUint32(offset, value, Endian.little);
  bytes.setAll(0, 'RIFF'.codeUnits);
  word(4, 36 + size);
  bytes.setAll(8, 'WAVEfmt '.codeUnits);
  word(16, 16);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  word(24, 8000);
  word(28, 16000);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  bytes.setAll(36, 'data'.codeUnits);
  word(40, size);
  return bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Windows mpv file, index and handler metadata agree after rapid skips',
    () async {
      final dll = File('build/windows/x64/runner/Release/libmpv-2.dll');
      final platform = WindowsTestPlatform(dll.absolute.path);
      final dir = await Directory.systemTemp.createTemp('lirvelo rapid ');
      addTearDown(() => dir.delete(recursive: true));
      final tracks = List.generate(24, (i) {
        final file = File('${dir.path}/$i.wav')
          ..writeAsBytesSync(_wav(5 + i % 3));
        return rust.Track(
          id: i,
          path: file.absolute.path,
          title: 'Song $i',
          coverPath: '$i.jpg',
          durationMs: (5 + i % 3) * 1000,
          fileModified: 1,
          playCount: 0,
          addedAt: 1,
        );
      });
      final handler = LirveloAudioHandler();
      addTearDown(handler.dispose);
      await handler.setQueue(tracks);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      Future<void> verify(int i) async {
        final native = platform.native;
        expect(await native.getProperty('playlist-playing-pos'), '$i');
        expect(await native.getProperty('filename'), '$i.wav');
        expect(await native.getProperty('pause'), 'no');
        expect(platform.native.state.playlist.index, i);
        expect(handler.currentState.currentIndex, i);
        expect(handler.currentState.currentTrack?.id, i);
        expect(handler.currentState.currentTrack?.title, 'Song $i');
        expect(handler.currentState.currentTrack?.coverPath, '$i.jpg');
        expect(handler.mediaItem.value?.id, '$i');
      }

      await verify(0);
      final pending = <Future<void>>[];
      for (var i = 0; i < 18; i++) {
        pending.add(handler.skipToNext());
        await Future<void>.delayed(Duration(milliseconds: i % 5));
      }
      await Future.wait(pending);
      await verify(18);
      await Future.wait([
        for (var i = 0; i < 9; i++) handler.skipToPrevious(),
        for (final i in [18, 3, 9, 22, 11, 17, 8]) handler.skipToQueueItem(i),
      ]);
      await verify(8);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await verify(8);
      expect(handler.currentState.duration.inMilliseconds, closeTo(7000, 10));
      await handler.seek(const Duration(milliseconds: 6700));
      await handler.stateStream
          .firstWhere((s) => s.currentIndex == 9)
          .timeout(const Duration(seconds: 3));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await verify(9);
      await Future.wait([
        handler.setQueue(tracks.reversed.toList(), initialIndex: 7),
        handler.setQueue(tracks, initialIndex: 2),
        handler.jumpToIndex(14),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await verify(14);

      // Extended native stress matrix: 20 Next, 20 Previous, 50 mixed, 100 rapid across 0..100ms
      for (final intervalMs in [0, 5, 15, 30, 50, 100]) {
        await handler.jumpToIndex(0);
        await Future<void>.delayed(const Duration(milliseconds: 80));
        final nexts = <Future<void>>[];
        for (var i = 0; i < 20; i++) {
          nexts.add(handler.skipToNext());
          if (intervalMs > 0 && intervalMs <= 15) {
            await Future<void>.delayed(Duration(milliseconds: intervalMs));
          } else if (intervalMs > 15) {
            await Future<void>.delayed(Duration(milliseconds: intervalMs ~/ 3));
          }
        }
        await Future.wait(nexts);
        await verify(20);

        final prevs = <Future<void>>[];
        for (var i = 0; i < 20; i++) {
          prevs.add(handler.skipToPrevious());
        }
        await Future.wait(prevs);
        await verify(0);
      }

      // 50 mixed Next/Previous + 100 rapid burst (in-bounds interleaved) + pause
      await handler.jumpToIndex(5);
      await Future.wait([
        for (var r = 0; r < 10; r++) ...[
          handler.skipToNext(),
          handler.skipToNext(),
          handler.skipToNext(),
          handler.skipToPrevious(),
          handler.skipToPrevious(),
        ],
      ]);
      await verify(15);

      await Future.wait([
        for (var r = 0; r < 10; r++) ...[
          handler.skipToPrevious(),
          handler.skipToPrevious(),
          handler.skipToPrevious(),
          handler.skipToNext(),
          handler.skipToNext(),
        ],
        for (var r = 0; r < 10; r++) ...[
          handler.skipToNext(),
          handler.skipToNext(),
          handler.skipToNext(),
          handler.skipToPrevious(),
          handler.skipToPrevious(),
        ],
      ]);
      await verify(15);

      // Immediate pause after skip burst
      await Future.wait([
        handler.skipToNext(),
        handler.skipToNext(),
        handler.pause(),
      ]);
      expect(await platform.native.getProperty('playlist-playing-pos'), '17');
      expect(await platform.native.getProperty('pause'), 'yes');
      expect(handler.currentState.currentIndex, 17);
      expect(handler.currentState.isPlaying, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(await platform.native.getProperty('playlist-playing-pos'), '17');
      expect(handler.currentState.currentIndex, 17);
    },
    skip: !Platform.isWindows,
  );
}
