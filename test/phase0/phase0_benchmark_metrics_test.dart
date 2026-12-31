import 'dart:ui';

import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/phase0_benchmark_metrics.dart';

void main() {
  group('FrameMetricsSummary', () {
    test('handles empty samples cleanly without NaN or divide-by-zero', () {
      final summary = FrameMetricsSummary.fromDurationsUs(
        buildUs: const [],
        rasterUs: const [],
        totalUs: const [],
        elapsedUs: 0,
      );

      expect(summary.sampleCount, 0);
      expect(summary.buildP50Us, 0);
      expect(summary.buildP99Us, 0);
      expect(summary.buildMaxUs, 0);
      expect(summary.rasterP95Us, 0);
      expect(summary.totalMaxUs, 0);
      expect(summary.missed60HzCount, 0);
      expect(summary.missed60HzRatio, 0.0);
      expect(summary.missed120HzCount, 0);
      expect(summary.missed120HzRatio, 0.0);
      expect(summary.presentedFps, 0.0);
    });

    test(
      'computes exact nearest-rank percentiles and 60/120 Hz miss ratios',
      () {
        // 100 samples: 1000, 2000, ..., 100000 us (unordered input check).
        final totalUs = List<int>.generate(100, (i) => (100 - i) * 1000);
        final buildUs = List<int>.generate(100, (i) => (i + 1) * 100);
        final rasterUs = List<int>.generate(100, (i) => (i + 1) * 200);

        final summary = FrameMetricsSummary.fromDurationsUs(
          buildUs: buildUs,
          rasterUs: rasterUs,
          totalUs: totalUs,
          elapsedUs: 2000000, // 2 seconds -> 50 presented FPS
        );

        expect(summary.sampleCount, 100);
        expect(summary.buildP50Us, 5000);
        expect(summary.buildP90Us, 9000);
        expect(summary.buildP95Us, 9500);
        expect(summary.buildP99Us, 9900);
        expect(summary.buildMaxUs, 10000);
        expect(summary.rasterP50Us, 10000);
        expect(summary.rasterP99Us, 19800);
        expect(summary.totalP50Us, 50000);
        expect(summary.totalP99Us, 99000);
        expect(summary.totalMaxUs, 100000);

        // > 16667 us => 17000..100000 (84 samples)
        expect(summary.missed60HzCount, 84);
        expect(summary.missed60HzRatio, closeTo(0.84, 0.0001));
        // > 8333 us => 9000..100000 (92 samples)
        expect(summary.missed120HzCount, 92);
        expect(summary.missed120HzRatio, closeTo(0.92, 0.0001));

        // Presented FPS is derived from sampleCount/elapsedUs, NOT build duration.
        expect(summary.presentedFps, closeTo(50.0, 0.01));
        expect(summary.toJson()['presented_fps'], 50.0);
      },
    );
  });

  group('BenchmarkTimingCollector', () {
    test(
      'attach and detach are idempotent and prevent duplicate registration',
      () {
        var addCount = 0;
        var removeCount = 0;
        TimingsCallback? activeCallback;

        final collector = BenchmarkTimingCollector(
          addCallback: (cb) {
            addCount++;
            activeCallback = cb;
          },
          removeCallback: (cb) {
            removeCount++;
            expect(cb, same(activeCallback));
            activeCallback = null;
          },
        );

        expect(collector.isAttached, isFalse);
        collector.detach();
        expect(removeCount, 0);

        collector.attach();
        collector.attach();
        expect(addCount, 1);
        expect(collector.isAttached, isTrue);

        collector.detach();
        collector.detach();
        expect(removeCount, 1);
        expect(collector.isAttached, isFalse);
      },
    );

    test(
      'summarize filters FrameTiming entries strictly within [startUs, endUs]',
      () {
        TimingsCallback? activeCallback;
        final collector = BenchmarkTimingCollector(
          addCallback: (cb) => activeCallback = cb,
          removeCallback: (_) => activeCallback = null,
        );

        collector.attach();
        activeCallback!([
          FrameTiming(
            vsyncStart: 1000,
            buildStart: 1000,
            buildFinish: 3000,
            rasterStart: 3000,
            rasterFinish: 6000,
            rasterFinishWallTime: 6000,
          ),
          FrameTiming(
            vsyncStart: 5000,
            buildStart: 5000,
            buildFinish: 7000,
            rasterStart: 7000,
            rasterFinish: 11000,
            rasterFinishWallTime: 11000,
          ),
          FrameTiming(
            vsyncStart: 9000,
            buildStart: 9000,
            buildFinish: 12000,
            rasterStart: 12000,
            rasterFinish: 19000,
            rasterFinishWallTime: 19000,
          ),
        ]);

        final windowed = collector.summarize(
          elapsedUs: 5000,
          startUs: 4000,
          endUs: 6000,
        );
        expect(windowed.sampleCount, 1);
        expect(windowed.buildP50Us, 2000);
        expect(windowed.rasterP50Us, 4000);
        expect(windowed.totalP50Us, 6000);
        collector.detach();
      },
    );
  });

  group('BenchmarkReport serialization', () {
    test('exports structured machine-readable JSON map', () {
      const report = BenchmarkReport(
        environment: {'platform': 'windows', 'build_mode': 'profile'},
        memoryCheckpoints: [
          MemoryCheckpoint(
            label: 'cold_start',
            rssBytes: 100,
            maxRssBytes: 120,
            imageCacheCount: 2,
            imageCacheBytes: 4096,
          ),
        ],
        scenarios: [
          ScenarioRunReport(
            name: 's1_long_track_list_scroll',
            runIndex: 1,
            metrics: FrameMetricsSummary(
              sampleCount: 1,
              elapsedUs: 16000,
              buildP50Us: 2000,
              buildP90Us: 2000,
              buildP95Us: 2000,
              buildP99Us: 2000,
              buildMaxUs: 2000,
              buildMeanUs: 2000,
              rasterP50Us: 3000,
              rasterP90Us: 3000,
              rasterP95Us: 3000,
              rasterP99Us: 3000,
              rasterMaxUs: 3000,
              rasterMeanUs: 3000,
              totalP50Us: 5000,
              totalP90Us: 5000,
              totalP95Us: 5000,
              totalP99Us: 5000,
              totalMaxUs: 5000,
              totalMeanUs: 5000,
              missed60HzCount: 0,
              missed60HzRatio: 0,
              missed120HzCount: 0,
              missed120HzRatio: 0,
              presentedFps: 62.5,
            ),
          ),
        ],
        artworkExtractionCount: 3,
        dartOperations: {'ok': true},
      );

      final json = report.toJson();
      expect(json['artwork_extraction_count'], 3);
      expect((json['memory_checkpoints'] as List).length, 1);
      expect((json['scenarios'] as List).length, 1);
      expect((json['environment'] as Map)['build_mode'], 'profile');
    });
  });
}
