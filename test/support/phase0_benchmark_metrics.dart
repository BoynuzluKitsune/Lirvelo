import 'dart:ui';

import 'package:flutter/scheduler.dart';

/// Machine-readable summary for a single benchmark scenario's frame timings.
class FrameMetricsSummary {
  const FrameMetricsSummary({
    required this.sampleCount,
    required this.elapsedUs,
    required this.buildP50Us,
    required this.buildP90Us,
    required this.buildP95Us,
    required this.buildP99Us,
    required this.buildMaxUs,
    required this.buildMeanUs,
    required this.rasterP50Us,
    required this.rasterP90Us,
    required this.rasterP95Us,
    required this.rasterP99Us,
    required this.rasterMaxUs,
    required this.rasterMeanUs,
    required this.totalP50Us,
    required this.totalP90Us,
    required this.totalP95Us,
    required this.totalP99Us,
    required this.totalMaxUs,
    required this.totalMeanUs,
    required this.missed60HzCount,
    required this.missed60HzRatio,
    required this.missed120HzCount,
    required this.missed120HzRatio,
    required this.presentedFps,
  });

  static const int budget60HzUs = 16667;
  static const int budget120HzUs = 8333;

  final int sampleCount;
  final int elapsedUs;

  final int buildP50Us;
  final int buildP90Us;
  final int buildP95Us;
  final int buildP99Us;
  final int buildMaxUs;
  final double buildMeanUs;

  final int rasterP50Us;
  final int rasterP90Us;
  final int rasterP95Us;
  final int rasterP99Us;
  final int rasterMaxUs;
  final double rasterMeanUs;

  final int totalP50Us;
  final int totalP90Us;
  final int totalP95Us;
  final int totalP99Us;
  final int totalMaxUs;
  final double totalMeanUs;

  final int missed60HzCount;
  final double missed60HzRatio;
  final int missed120HzCount;
  final double missed120HzRatio;

  /// Actual observed frames per second over [elapsedUs].
  /// Intentionally distinct from `1e6 / buildDuration`.
  final double presentedFps;

  factory FrameMetricsSummary.fromDurationsUs({
    required List<int> buildUs,
    required List<int> rasterUs,
    required List<int> totalUs,
    required int elapsedUs,
  }) {
    final sampleCount = totalUs.length;
    final sortedBuild = List<int>.from(buildUs)..sort();
    final sortedRaster = List<int>.from(rasterUs)..sort();
    final sortedTotal = List<int>.from(totalUs)..sort();

    final missed60 = totalUs.where((v) => v > budget60HzUs).length;
    final missed120 = totalUs.where((v) => v > budget120HzUs).length;

    return FrameMetricsSummary(
      sampleCount: sampleCount,
      elapsedUs: elapsedUs,
      buildP50Us: _percentile(sortedBuild, 50),
      buildP90Us: _percentile(sortedBuild, 90),
      buildP95Us: _percentile(sortedBuild, 95),
      buildP99Us: _percentile(sortedBuild, 99),
      buildMaxUs: sortedBuild.isEmpty ? 0 : sortedBuild.last,
      buildMeanUs: _mean(sortedBuild),
      rasterP50Us: _percentile(sortedRaster, 50),
      rasterP90Us: _percentile(sortedRaster, 90),
      rasterP95Us: _percentile(sortedRaster, 95),
      rasterP99Us: _percentile(sortedRaster, 99),
      rasterMaxUs: sortedRaster.isEmpty ? 0 : sortedRaster.last,
      rasterMeanUs: _mean(sortedRaster),
      totalP50Us: _percentile(sortedTotal, 50),
      totalP90Us: _percentile(sortedTotal, 90),
      totalP95Us: _percentile(sortedTotal, 95),
      totalP99Us: _percentile(sortedTotal, 99),
      totalMaxUs: sortedTotal.isEmpty ? 0 : sortedTotal.last,
      totalMeanUs: _mean(sortedTotal),
      missed60HzCount: missed60,
      missed60HzRatio: sampleCount == 0 ? 0.0 : missed60 / sampleCount,
      missed120HzCount: missed120,
      missed120HzRatio: sampleCount == 0 ? 0.0 : missed120 / sampleCount,
      presentedFps: elapsedUs > 0 ? sampleCount / (elapsedUs / 1000000.0) : 0.0,
    );
  }

  /// Nearest-rank percentile on a pre-sorted ascending list.
  static int _percentile(List<int> sorted, int p) {
    if (sorted.isEmpty) return 0;
    final rank = ((p / 100.0) * sorted.length).ceil();
    final idx = (rank - 1).clamp(0, sorted.length - 1);
    return sorted[idx];
  }

  static double _mean(List<int> values) {
    if (values.isEmpty) return 0.0;
    var sum = 0;
    for (final v in values) {
      sum += v;
    }
    return sum / values.length;
  }

  Map<String, Object> toJson() => {
    'sample_count': sampleCount,
    'elapsed_us': elapsedUs,
    'presented_fps': double.parse(presentedFps.toStringAsFixed(2)),
    'build_us': {
      'p50': buildP50Us,
      'p90': buildP90Us,
      'p95': buildP95Us,
      'p99': buildP99Us,
      'max': buildMaxUs,
      'mean': double.parse(buildMeanUs.toStringAsFixed(1)),
    },
    'raster_us': {
      'p50': rasterP50Us,
      'p90': rasterP90Us,
      'p95': rasterP95Us,
      'p99': rasterP99Us,
      'max': rasterMaxUs,
      'mean': double.parse(rasterMeanUs.toStringAsFixed(1)),
    },
    'total_us': {
      'p50': totalP50Us,
      'p90': totalP90Us,
      'p95': totalP95Us,
      'p99': totalP99Us,
      'max': totalMaxUs,
      'mean': double.parse(totalMeanUs.toStringAsFixed(1)),
    },
    'missed_60hz': {
      'count': missed60HzCount,
      'ratio': double.parse(missed60HzRatio.toStringAsFixed(4)),
    },
    'missed_120hz': {
      'count': missed120HzCount,
      'ratio': double.parse(missed120HzRatio.toStringAsFixed(4)),
    },
  };
}

/// Process and ImageCache memory snapshot without forcing GC.
class MemoryCheckpoint {
  const MemoryCheckpoint({
    required this.label,
    required this.rssBytes,
    required this.maxRssBytes,
    required this.imageCacheCount,
    required this.imageCacheBytes,
  });

  final String label;
  final int rssBytes;
  final int maxRssBytes;
  final int imageCacheCount;
  final int imageCacheBytes;

  Map<String, Object> toJson() => {
    'label': label,
    'rss_bytes': rssBytes,
    'max_rss_bytes': maxRssBytes,
    'image_cache_count': imageCacheCount,
    'image_cache_bytes': imageCacheBytes,
  };
}

class ScenarioRunReport {
  const ScenarioRunReport({
    required this.name,
    required this.runIndex,
    required this.metrics,
    this.notes = const {},
  });

  final String name;
  final int runIndex;
  final FrameMetricsSummary metrics;
  final Map<String, Object> notes;

  Map<String, Object> toJson() => {
    'name': name,
    'run_index': runIndex,
    'metrics': metrics.toJson(),
    if (notes.isNotEmpty) 'notes': notes,
  };
}

class BenchmarkReport {
  const BenchmarkReport({
    required this.environment,
    required this.memoryCheckpoints,
    required this.scenarios,
    required this.artworkExtractionCount,
    required this.dartOperations,
  });

  final Map<String, Object> environment;
  final List<MemoryCheckpoint> memoryCheckpoints;
  final List<ScenarioRunReport> scenarios;
  final int artworkExtractionCount;
  final Map<String, Object> dartOperations;

  Map<String, Object> toJson() => {
    'environment': environment,
    'artwork_extraction_count': artworkExtractionCount,
    'memory_checkpoints': memoryCheckpoints.map((m) => m.toJson()).toList(),
    'scenarios': scenarios.map((s) => s.toJson()).toList(),
    'dart_operations': dartOperations,
  };
}

/// Guards frame timing registration so a scenario never registers duplicate
/// callbacks and always cleans up after itself.
class BenchmarkTimingCollector {
  BenchmarkTimingCollector({
    void Function(TimingsCallback callback)? addCallback,
    void Function(TimingsCallback callback)? removeCallback,
  }) : _addCallback =
           addCallback ?? SchedulerBinding.instance.addTimingsCallback,
       _removeCallback =
           removeCallback ?? SchedulerBinding.instance.removeTimingsCallback;

  final void Function(TimingsCallback callback) _addCallback;
  final void Function(TimingsCallback callback) _removeCallback;

  bool _attached = false;
  final List<FrameTiming> _frames = <FrameTiming>[];
  late final TimingsCallback _callback = _onTimings;

  bool get isAttached => _attached;
  List<FrameTiming> get frames => List<FrameTiming>.unmodifiable(_frames);

  void _onTimings(List<FrameTiming> batch) {
    _frames.addAll(batch);
  }

  /// Idempotent attach: calling twice never registers duplicate callbacks.
  void attach() {
    if (_attached) return;
    _frames.clear();
    _addCallback(_callback);
    _attached = true;
  }

  /// Idempotent detach: safe to call in `finally` blocks even if never attached.
  void detach() {
    if (!_attached) return;
    _removeCallback(_callback);
    _attached = false;
  }

  FrameMetricsSummary summarize({
    required int elapsedUs,
    int? startUs,
    int? endUs,
  }) {
    final selected = _frames.where((frame) {
      if (startUs == null && endUs == null) return true;
      final vsync = frame.timestampInMicroseconds(FramePhase.vsyncStart);
      if (startUs != null && vsync < startUs) return false;
      if (endUs != null && vsync > endUs) return false;
      return true;
    }).toList();

    return FrameMetricsSummary.fromDurationsUs(
      buildUs: selected.map((f) => f.buildDuration.inMicroseconds).toList(),
      rasterUs: selected.map((f) => f.rasterDuration.inMicroseconds).toList(),
      totalUs: selected.map((f) => f.totalSpan.inMicroseconds).toList(),
      elapsedUs: elapsedUs,
    );
  }
}
