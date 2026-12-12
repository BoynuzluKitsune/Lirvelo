import 'dart:collection';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/src/rust/api/library.dart';

class _ObservedQueue extends QueueManager {
  _ObservedQueue(List<Track> tracks, {required bool shuffled})
    : super(tracks: tracks, isShuffleEnabled: shuffled, random: Random(42));

  final reads = HashSet<List<Track>>.identity();

  @override
  List<Track> get effectiveQueue {
    final queue = super.effectiveQueue;
    reads.add(queue);
    return queue;
  }
}

void main() {
  test('benchmark 1,000 hot reads on 10,000 tracks', () {
    final tracks = List.generate(
      10000,
      (id) => Track(
        id: id,
        path: '/music/$id.flac',
        title: 'Track $id',
        fileModified: 0,
        addedAt: 0,
        playCount: 0,
      ),
    );
    for (final shuffled in [false, true]) {
      final queue = _ObservedQueue(tracks, shuffled: shuffled);
      final timer = Stopwatch()..start();
      for (var i = 0; i < 1000; i++) {
        queue.currentTrack;
      }
      timer.stop();
      final currentLists = queue.reads.length;
      final currentUs = timer.elapsedMicroseconds;
      final cached = queue.effectiveQueue;
      queue.reads.clear();
      timer
        ..reset()
        ..start();
      for (var i = 0; i < 1000; i++) {
        queue.effectiveQueue;
      }
      timer.stop();
      final effectiveLists = queue.reads
          .where((list) => !identical(list, cached))
          .length;
      // Count distinct returned lists by identity, including indirect reads.
      // ignore: avoid_print
      print(
        'shuffle=$shuffled currentTrack=$currentLists lists/${currentUs}us '
        'effectiveQueue=$effectiveLists lists/${timer.elapsedMicroseconds}us',
      );
      expect(currentLists, 0);
      expect(effectiveLists, 0);
      expect(queue.reads.single, same(cached));
      expect(() => cached.add(tracks.first), throwsUnsupportedError);

      final first = queue.currentTrack;
      queue.next();
      expect(queue.effectiveQueue, same(cached));
      expect(queue.currentTrack, cached[1]);
      queue.jumpToIndex(0);
      queue.setShuffleMode(!shuffled);
      final changed = queue.effectiveQueue;
      expect(changed, isNot(same(cached)));
      expect(queue.currentTrack, first);
      queue.playNext(tracks.last);
      expect(queue.effectiveQueue[queue.currentIndex + 1], same(tracks.last));
      expect(queue.effectiveQueue, isNot(same(changed)));
      expect(cached, hasLength(10000));
      queue.removeFromQueue(queue.currentIndex + 1);
      expect(queue.effectiveQueue, hasLength(10000));
    }
  });
}
