import 'dart:io';

import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:path/path.dart' as path;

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
      final oldPrefetch = JustAudioMediaKit.prefetchPlaylist;
      JustAudioMediaKit.prefetchPlaylist = true;
      addTearDown(() => JustAudioMediaKit.prefetchPlaylist = oldPrefetch);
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
      Future<void> until(
        Future<bool> Function() ready,
        String description,
      ) async {
        final clock = Stopwatch()..start();
        while (!await ready()) {
          if (clock.elapsed > const Duration(seconds: 5)) {
            fail(
              '$description timed out: mpv=${await platform.native.getProperty("playlist-playing-pos")} path=${await platform.native.getProperty("path")} handler=${handler.currentState.currentIndex} error=${handler.currentState.errorMessage}',
            );
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }

      Future<void> verify(
        int i, {
        List<rust.Track>? queue,
        bool paused = false,
      }) async {
        final native = platform.native;
        final expected = (queue ?? tracks)[i];
        await until(() async {
          final state = handler.currentState;
          return state.currentIndex == i &&
              state.currentTrack?.id == expected.id &&
              handler.mediaItem.value?.id == '${expected.id}' &&
              native.state.playlist.index == i &&
              await native.getProperty('playlist-playing-pos') == '$i' &&
              await native.getProperty('playlist-pos') == '$i' &&
              path.equals(await native.getProperty('path'), expected.path) &&
              await native.getProperty('pause') == (paused ? 'yes' : 'no');
        }, 'slot $i');
        expect(
          await native.getProperty('filename'),
          path.basename(expected.path),
        );
        expect(handler.currentState.currentTrack?.title, expected.title);
        expect(
          handler.currentState.currentTrack?.coverPath,
          expected.coverPath,
        );
        expect(handler.mediaItem.value?.title, expected.title);
        expect(handler.currentState.errorMessage, isNull);
      }

      Future<void> seekNearEnd(int milliseconds) async {
        // playlist-playing-pos can change before the demuxer can seek.
        // Prove both readiness and the actual seek before timing a collision.
        Future<double> seconds() async =>
            double.tryParse(await platform.native.getProperty('time-pos')) ??
            -1;
        await until(
          () async =>
              await platform.native.getProperty('seekable') == 'yes' &&
              await seconds() > 0.02,
          'seekable demuxer',
        );
        // Arm the race while paused: the null audio sink can otherwise
        // prefetch the successor before the first property read.
        await handler.pause();
        await until(
          () async => await platform.native.getProperty('pause') == 'yes',
          'paused',
        );
        await handler.seek(Duration(milliseconds: milliseconds));
        await until(() async {
          final remaining = double.tryParse(
            await platform.native.getProperty('time-remaining'),
          );
          return remaining != null && remaining >= .2 && remaining <= .5;
        }, 'last 200–500 ms');
        await handler.play();
        await until(
          () async => await platform.native.getProperty('pause') == 'no',
          'resumed',
        );
      }

      await verify(0);
      expect(await platform.native.getProperty('gapless-audio'), 'yes');
      expect(await platform.native.getProperty('audio-stream-silence'), 'yes');
      final graph = await platform.native.getProperty('af');
      await handler.setReplayGainMultiplier(1.25);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(await platform.native.getProperty('af'), graph);
      expect(double.parse(await platform.native.getProperty('volume-gain')), greaterThan(0));
      await handler.setReplayGainMultiplier(1);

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
      await until(
        () async =>
            (handler.currentState.duration.inMilliseconds - 7000).abs() <= 10,
        'duration',
      );
      await verify(8);
      expect(handler.currentState.duration.inMilliseconds, closeTo(7000, 10));
      final advance = handler.stateStream.firstWhere(
        (s) => s.currentIndex == 9,
      );
      await seekNearEnd(6700);
      await advance.timeout(const Duration(seconds: 3));

      await verify(9);
      await Future.wait([
        handler.setQueue(tracks.reversed.toList(), initialIndex: 7),
        handler.setQueue(tracks, initialIndex: 2),
        handler.jumpToIndex(14),
      ]);

      await verify(14);

      // Extended native stress matrix: 20 Next, 20 Previous, 50 mixed, 100 rapid across 0..100ms
      for (final intervalMs in [0, 5, 15, 30, 50, 100]) {
        await handler.jumpToIndex(0);
        await verify(0);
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
      await verify(17, paused: true);
      expect(handler.currentState.isPlaying, isFalse);
      await verify(17, paused: true);

      // Batch append used to rotate the entire suffix by one. All files
      // below share a basename, and two adjacent slots share a path.
      final batch = List.generate(24, (i) {
        final file = File(path.join(dir.path, 'folder $i', 'same.wav'))
          ..parent.createSync();
        file.writeAsBytesSync(_wav(8));
        return rust.Track(
          id: 100 + i,
          path: file.path,
          title: 'Batch $i',
          coverPath: 'cover$i.jpg',
          durationMs: 8000,
          fileModified: 1,
          playCount: 0,
          addedAt: 1,
        );
      });
      batch.insert(3, batch[2]);
      await handler.setQueue([batch.first]);
      await handler.addAllToQueue(batch.skip(1).toList());
      await verify(0, queue: batch);
      for (var i = 1; i <= 5; i++) {
        await handler.skipToNext();
        await verify(i, queue: batch);
      }
      await handler.jumpToIndex(0);
      const intervals = [0, 50, 300, 500];
      final burst = <Future<void>>[];
      for (var i = 0; i < 18; i++) {
        burst.add(handler.skipToNext());
        if (i < 17) {
          await Future<void>.delayed(Duration(milliseconds: intervals[i % 4]));
        }
      }
      await Future.wait(burst);
      await verify(18, queue: batch);
      var slot = 18;
      for (final step in [1, -1]) {
        for (var i = 0; i < 5; i++) {
          await Future<void>.delayed(Duration(milliseconds: intervals[i % 4]));
          await (step == 1 ? handler.skipToNext() : handler.skipToPrevious());
          slot += step;
          await verify(slot, queue: batch);
        }
      }
      // Live shuffle rebuilds both sides of the current item with batch edits.
      await handler.jumpToIndex(5);
      for (final enabled in [true, false]) {
        await handler.setQueueShuffleMode(enabled);
        final order = handler.currentState.queue;
        final active = handler.currentState.currentIndex;
        await verify(active, queue: order);
        await handler.skipToNext();
        await verify(active + 1, queue: order);
        await handler.skipToPrevious();
        await verify(active, queue: order);
      }
      for (final shuffle in [false, true]) {
        for (final repeat in RepeatMode.values) {
          await handler.setQueue(batch, shuffle: shuffle);
          await handler.setQueueRepeatMode(repeat);
          final order = handler.currentState.queue;
          await verify(0, queue: order);
          expect(handler.currentState.isShuffleEnabled, shuffle);
          expect(handler.currentState.repeatMode, repeat);
          for (final ms in intervals) {
            await handler.jumpToIndex(0);
            await verify(0, queue: order);
            await seekNearEnd(7700);
            await Future<void>.delayed(Duration(milliseconds: ms));
            final before = handler.currentState.currentIndex;
            expect(before, repeat == RepeatMode.one ? equals(0) : anyOf(0, 1));
            await handler.skipToNext();
            await verify(before + 1, queue: order);
            await until(
              () async =>
                  handler.currentState.position.inSeconds < 2 &&
                  await platform.native.getProperty('seekable') == 'yes',
              'successor ready',
            );
            await handler.skipToPrevious();
            await verify(before, queue: order);
          }
        }
      }
      await handler.setQueueRepeatMode(RepeatMode.all);
      await handler.setQueue(
        batch,
        initialIndex: batch.length - 1,
        shuffle: false,
      );
      await verify(batch.length - 1, queue: batch);
      await seekNearEnd(7700);
      await verify(0, queue: batch);
      await handler.setQueueRepeatMode(RepeatMode.off);
      await handler.setQueue(batch, shuffle: false);
      await verify(0, queue: batch);
      // Replace mpv's playlist behind the adapter, retaining position zero.
      // The handler must restore the canonical queue even with identical names.
      Future<void> corrupt() async {
        await platform.native.command(['loadfile', batch[1].path, 'replace']);
        await until(
          () async => path.equals(
            await platform.native.getProperty('path'),
            batch[1].path,
          ),
          'injected divergence',
        );
      }

      await corrupt();
      await verify(0, queue: batch);
      await handler.skipToNext();
      await verify(1, queue: batch);
      await handler.jumpToIndex(0);
      await verify(0, queue: batch);
      await corrupt();
      await verify(0, queue: batch);
      await corrupt();
      await until(
        () async =>
            handler.currentState.errorMessage ==
            PlaybackStateData.identityFailure,
        'bounded recovery',
      );
      expect(handler.currentState.isPlaying, isFalse);
      expect(await platform.native.getProperty('pause'), 'yes');
    },
    timeout: const Timeout(Duration(minutes: 3)),
    skip: !Platform.isWindows,
  );
}
