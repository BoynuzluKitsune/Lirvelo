import 'dart:ui' show AppLifecycleState;

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// On Windows a visible window can lose focus to a popup or another app.
/// Only pause its tickers once the window is actually hidden.
bool uiIsVisible(AppLifecycleState state, {required bool windows}) =>
    state == AppLifecycleState.resumed ||
    (windows && state == AppLifecycleState.inactive);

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
