import 'dart:io';

import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:shared_preferences/shared_preferences.dart';

/// Shared filtering policy applied consistently across UI library lists,
/// playback helpers, and Android Auto browsing/search.
class LibraryQueryPolicy {
  static const int defaultMinTrackDurationSec = 30;
  static const bool defaultHideDuplicates = true;

  static const String minDurationPrefsKey = 'filter_min_duration_sec';
  static const String excludedFoldersPrefsKey = 'filter_excluded_folders';
  static const String hideDuplicatesPrefsKey = 'filter_hide_duplicates';

  const LibraryQueryPolicy({
    this.minTrackDurationSec = defaultMinTrackDurationSec,
    this.excludedFolders = const [],
    this.hideDuplicates = defaultHideDuplicates,
  });

  const LibraryQueryPolicy.unfiltered()
    : minTrackDurationSec = 0,
      excludedFolders = const [],
      hideDuplicates = false;

  final int minTrackDurationSec;
  final List<String> excludedFolders;
  final bool hideDuplicates;

  static Future<LibraryQueryPolicy> loadFromPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    return LibraryQueryPolicy(
      minTrackDurationSec:
          prefs.getInt(minDurationPrefsKey) ?? defaultMinTrackDurationSec,
      excludedFolders: prefs.getStringList(excludedFoldersPrefsKey) ?? const [],
      hideDuplicates:
          prefs.getBool(hideDuplicatesPrefsKey) ?? defaultHideDuplicates,
    );
  }

  static String _normalizeFolder(String raw) {
    var s = raw.trim().replaceAll('\\', '/');
    while (s.length > 1 && s.endsWith('/')) {
      if (s.length == 3 &&
          RegExp(r'^[a-zA-Z]:').hasMatch(s)) {
        break;
      }
      s = s.substring(0, s.length - 1);
    }
    final isWindowsDrive = RegExp(r'^[a-zA-Z]:').hasMatch(s);
    return (Platform.isWindows || isWindowsDrive) ? s.toLowerCase() : s;
  }

  bool isTrackAllowed(rust.Track track) {
    if (minTrackDurationSec > 0) {
      final durSec = (track.durationMs ?? 0) / 1000;
      if (durSec < minTrackDurationSec) return false;
    }

    if (excludedFolders.isNotEmpty) {
      final parent = _normalizeFolder(File(track.path).parent.path);
      if (excludedFolders.any((f) => _normalizeFolder(f) == parent)) {
        return false;
      }
    }

    return true;
  }

  List<rust.Track> apply(List<rust.Track> tracks) {
    final allowed = tracks.where(isTrackAllowed).toList();
    if (!hideDuplicates) return allowed;
    return deduplicateTracks(allowed);
  }

  rust.BrowseFilterPolicy toRustFilter() => rust.BrowseFilterPolicy(
    minDurationMs: minTrackDurationSec * 1000,
    excludedFolders: excludedFolders,
    hideDuplicates: hideDuplicates,
  );
}
