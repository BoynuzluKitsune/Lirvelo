/// Inspect via the debugger. All call sites are gated by kDebugMode.
abstract final class PlaybackDebug {
  static int playbackStates = 0;
  static int mediaItems = 0;
  static int positionWrites = 0;

  // Session-level estimates. Android owns the native effects.
  static int effectCreates = 0;
  static int effectReleases = 0;
  static int _attached = 0;

  static void effectsChanged(int count) {
    effectReleases += _attached;
    effectCreates += count;
    _attached = count;
  }
}
