import 'dart:math';

import 'package:flutter/foundation.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/ui/library/library_tab.dart';

import 'perf_tracks.dart';

Map<String, Object> runPerfOperations() {
  final results = <String, Object>{};
  void sample(String name, int repetitions, int Function(int) work) {
    var checksum = 0;
    for (var i = 0; i < repetitions; i++) {
      checksum += work(i);
    }
    final measurements = <double>[];
    if (kProfileMode) {
      for (var iteration = 0; iteration < 7; iteration++) {
        final clock = Stopwatch()..start();
        for (var i = 0; i < repetitions; i++) {
          checksum += work(i);
        }
        measurements.add(clock.elapsedMicroseconds / repetitions);
      }
      measurements.sort();
    }
    results[name] = {
      'operations_per_sample': repetitions,
      'checksum': checksum,
      if (measurements.isNotEmpty) 'median_us_per_operation': measurements[3],
    };
  }

  for (final n in [100, 1000, 10000]) {
    final tracks = perfTracks(n);
    for (final shuffled in [false, true]) {
      final queue = QueueManager(
        tracks: tracks,
        isShuffleEnabled: shuffled,
        random: Random(42),
      );
      final label = 'tracks=$n shuffled=$shuffled';
      final cached = queue.effectiveQueue;
      sample('currentTrack $label', 10000, (_) => queue.currentTrack!.id);
      sample(
        'effectiveQueue_hot $label',
        10000,
        (_) => queue.effectiveQueue.length,
      );
      sample('index_change $label', 10000, (i) {
        queue.jumpToIndex(i % n);
        return queue.currentTrack!.id;
      });
      expect(queue.effectiveQueue, same(cached));
      sample('append_remove_rebuild $label', 50, (_) {
        queue.addToQueue(tracks.first);
        queue.removeFromQueue(n);
        return queue.effectiveQueue.length;
      });
    }
  }
  for (final n in [1000, 10000, 15000]) {
    final tracks = perfTracks(n);
    const filter = LibraryFilterState();
    final allowed = tracks.where(filter.isTrackAllowed).toList();
    sample(
      'library_filter tracks=$n',
      10,
      (_) => tracks.where(filter.isTrackAllowed).toList().length,
    );
    sample('library_dedupe_and_order tracks=$n', 10, (_) {
      final winners = deduplicateTracks(allowed);
      if (winners.length == allowed.length) return winners.length;
      final ids = {for (final winner in winners) winner.id};
      return allowed.where((track) => ids.contains(track.id)).toList().length;
    });
    sample(
      'library_group tracks=$n',
      10,
      (_) => groupLibraryTracksByFolder(allowed, '').length,
    );
    sample(
      'library_group_search tracks=$n',
      10,
      (_) => groupLibraryTracksByFolder(allowed, 'İstanbul').length,
    );
  }
  return results;
}
