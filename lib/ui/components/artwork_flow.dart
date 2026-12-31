import 'package:material_ui/material_ui.dart';

/// Reads the slots after layout so safe areas, lyrics, and rotation are reflected
/// in the same painted frame. The artwork itself keeps fixed decode constraints.
class ArtworkFlow extends FlowDelegate {
  const ArtworkFlow({
    required super.repaint,
    required this.mini,
    required this.full,
    required this.progress,
    required this.spatial,
  });
  final Rect? Function() mini, full;
  final double progress;
  final bool spatial;
  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      BoxConstraints.tight(const Size.square(320));

  @override
  void paintChildren(FlowPaintingContext context) {
    final from = mini();
    final to = progress > 0 ? full() : null;
    final hasFrom = from != null && !from.isEmpty;
    final hasTo = to != null && !to.isEmpty;
    void paint(int i, Rect rect, double opacity) {
      context.paintChild(
        i,
        opacity: opacity.clamp(0.0, 1.0),
        transform: Matrix4.identity()
          ..translateByDouble(rect.left, rect.top, 0, 1)
          ..scaleByDouble(rect.width / 320, rect.height / 320, 1, 1),
      );
    }

    if (progress <= 0) {
      if (hasFrom) paint(0, from, 1);
    } else if (!hasTo) {
      if (hasFrom) paint(0, from, 1 - progress);
    } else if (!hasFrom) {
      // Source tile is unmounted/invisible: fade cleanly to destination.
      paint(0, to, progress);
    } else if (spatial) {
      paint(0, Rect.lerp(from, to, progress.clamp(0.0, 1.0))!, 1);
    } else {
      paint(0, to, progress);
      if (context.childCount > 1) paint(1, from, 1 - progress);
    }
  }

  @override
  bool shouldRepaint(ArtworkFlow oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.spatial != spatial;
}
