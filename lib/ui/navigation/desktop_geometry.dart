import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

enum DesktopMode {
  narrow(0, 0, 40, 64, 12, 12, 128, 0),
  short(800, 480, 44, 68, 12, 12, 128, 192),
  dual(960, 580, 48, 76, 16, 16, 144, 252),
  docked(1200, 680, 52, 84, 20, 16, 144, 312),
  wide(1440, 800, 56, 96, 24, 24, 160, 456);

  const DesktopMode(
    this.minWidth,
    this.minHeight,
    this.header,
    this.bar,
    this.pad,
    this.gap,
    this.tile,
    this.cover,
  );
  final double minWidth, minHeight, header, bar, pad, gap, tile, cover;

  static DesktopMode resolve(Size size, [DesktopMode? previous]) {
    return values.reversed.firstWhere((mode) {
      final growing = previous != null && mode.index > previous.index;
      return size.width >= mode.minWidth + (growing ? 24 : 0) &&
          size.height >= mode.minHeight + (growing ? 16 : 0);
    });
  }

  double coverSide(
    double bodyWidth,
    double bodyHeight, {
    double textScale = 1.0,
  }) => math.min(
    cover,
    math.min(
      (left(bodyWidth) - 2 * pad) / 1.14,
      bodyHeight - header - bar - 2 * pad - 88 * textScale,
    ),
  );

  double left(double w) => switch (this) {
    wide => (w * .29).clamp(400, 560),
    docked => (w * .26).clamp(312, 376),
    dual => (w * .28).clamp(256, 320),
    short => (w * .26).clamp(208, 248),
    narrow => 0,
  };
  double panel(double w, double preferred, {bool restoring = false}) {
    if (index < docked.index) return 0;
    final min = this == wide ? 336.0 : 288.0;
    final max = math.min(
      this == wide ? 440.0 : 336.0,
      w - left(w) - 2 * pad - 3 * tile - 2 * gap - (restoring ? 24 : 0),
    );
    if (max < min) return 0;
    return (preferred > 0
            ? preferred
            : this == wide
            ? w * .24
            : min)
        .clamp(min, max);
  }

  int columns(double available, int? previous) {
    final n = ((available + gap) / (tile + gap)).floor().clamp(1, 8);
    if (previous != null &&
        n == previous + 1 &&
        available < n * tile + (n - 1) * gap + 12) {
      return previous;
    }
    return n;
  }
}

/// Geometry specification for the desktop expanded player (Ref 4).
class DesktopExpandedGeometry {
  const DesktopExpandedGeometry({
    required this.split,
    required this.stageMaxWidth,
    required this.coverFraction,
    required this.gapFraction,
    required this.lyricsFraction,
    required this.maxCoverCap,
    required this.coverSquare,
    required this.lyricsMaxLineWidth,
  });

  final bool split;
  final double stageMaxWidth;
  final double coverFraction;
  final double gapFraction;
  final double lyricsFraction;
  final double maxCoverCap;
  final double coverSquare;
  final double lyricsMaxLineWidth;

  static DesktopExpandedGeometry resolve({
    required Size viewport,
    required double bodyHeight,
    double infoHeight = 96,
    bool fullscreen = false,
    double lyricsFontSize = 30,
  }) {
    final split = viewport.width >= 960 && viewport.height >= 580;
    final stageMaxWidth = fullscreen
        ? math.min(viewport.width, 1840.0)
        : viewport.width;
    final coverFraction = fullscreen ? 0.38 : 0.40;
    final gapFraction = fullscreen ? 0.06 : 0.0;
    final lyricsFraction = fullscreen ? 0.56 : 0.60;
    final maxCoverCap = fullscreen ? 600.0 : 520.0;
    final coverWidth = stageMaxWidth * coverFraction;
    final coverSquare = math
        .min(
          maxCoverCap,
          math.min((coverWidth - 48) / 1.14, bodyHeight - infoHeight - 48),
        )
        .clamp(120.0, maxCoverCap);
    final lyricsMaxLineWidth = fullscreen
        ? 36.0 * lyricsFontSize
        : double.infinity;
    return DesktopExpandedGeometry(
      split: split,
      stageMaxWidth: stageMaxWidth,
      coverFraction: coverFraction,
      gapFraction: gapFraction,
      lyricsFraction: lyricsFraction,
      maxCoverCap: maxCoverCap,
      coverSquare: coverSquare,
      lyricsMaxLineWidth: lyricsMaxLineWidth,
    );
  }
}
