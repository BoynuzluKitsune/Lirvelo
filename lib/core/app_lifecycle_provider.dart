import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Tracks whether the Lirvelo UI is actively resumed in the foreground.
///
/// Used to pause background UI animations (marquee text, cover glow, progress
/// repaints) when the app moves to inactive/paused/hidden/detached states so
/// screen-off or background playback causes zero GPU/frame overhead.
class AppForegroundNotifier extends Notifier<bool> {
  @override
  bool build() => true;

  void setForeground(bool isForeground) {
    if (state != isForeground) {
      state = isForeground;
    }
  }
}

final appForegroundProvider = NotifierProvider<AppForegroundNotifier, bool>(
  AppForegroundNotifier.new,
);
