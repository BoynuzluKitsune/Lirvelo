import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;

enum PlaylistSortMode {
  custom,
  titleAsc,
  titleDesc,
  artistAsc,
  dateNewest,
  dateOldest,
  durationShortest,
  durationLongest;

  String label(AppStrings strings) => switch (this) {
    PlaylistSortMode.custom => strings.sortCustom,
    PlaylistSortMode.titleAsc => strings.sortTitleAsc,
    PlaylistSortMode.titleDesc => strings.sortTitleDesc,
    PlaylistSortMode.artistAsc => strings.sortArtistAsc,
    PlaylistSortMode.dateNewest => strings.sortDateNewest,
    PlaylistSortMode.dateOldest => strings.sortDateOldest,
    PlaylistSortMode.durationShortest => strings.sortDurationShortest,
    PlaylistSortMode.durationLongest => strings.sortDurationLongest,
  };
}

class FavoritesCustomOrderPrefs {
  FavoritesCustomOrderPrefs._();

  static const String prefsKey = 'favorites_custom_order_v1';

  /// Merges [tracks] against [savedOrderIds], prepending newly favorited
  /// track IDs (not yet present in [savedOrderIds]) to index 0 while
  /// preserving the exact relative order of previously ordered tracks below.
  static List<rust.Track> merge(
    List<rust.Track> tracks,
    List<String>? savedOrderIds,
  ) {
    if (savedOrderIds == null || savedOrderIds.isEmpty) {
      return List<rust.Track>.from(tracks);
    }
    final byId = <int, rust.Track>{
      for (final track in tracks) track.id.toInt(): track,
    };
    final savedOrdered = <rust.Track>[];
    final savedIds = <int>{};
    for (final rawId in savedOrderIds) {
      final id = int.tryParse(rawId);
      if (id == null || !savedIds.add(id)) continue;
      final track = byId[id];
      if (track != null) savedOrdered.add(track);
    }
    final newlyAdded = <rust.Track>[];
    final seenNew = <int>{};
    for (final track in tracks) {
      final id = track.id.toInt();
      if (!savedIds.contains(id) && seenNew.add(id)) {
        newlyAdded.add(track);
      }
    }
    return [...newlyAdded, ...savedOrdered];
  }

  static List<rust.Track> applyAndSync(
    List<rust.Track> tracks,
    SharedPreferences prefs,
  ) {
    final saved = prefs.getStringList(prefsKey);
    if (saved == null || saved.isEmpty) return tracks;
    final merged = merge(tracks, saved);
    final mergedIds = [for (final t in merged) t.id.toString()];
    if (!listEquals(mergedIds, saved)) {
      unawaited(prefs.setStringList(prefsKey, mergedIds));
    }
    return merged;
  }

  static Future<void> prependIds(Iterable<int> trackIds) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getStringList(prefsKey);
    if (saved == null || saved.isEmpty) return;
    final existing = saved.toSet();
    final toPrepend = <String>[];
    for (final id in trackIds) {
      final key = id.toString();
      if (existing.add(key)) toPrepend.add(key);
    }
    if (toPrepend.isNotEmpty) {
      await prefs.setStringList(prefsKey, [...toPrepend, ...saved]);
    }
  }

  static Future<void> removeIds(Iterable<int> trackIds) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getStringList(prefsKey);
    if (saved == null || saved.isEmpty) return;
    final toRemove = {for (final id in trackIds) id.toString()};
    final updated = saved.where((id) => !toRemove.contains(id)).toList();
    if (updated.length != saved.length) {
      await prefs.setStringList(prefsKey, updated);
    }
  }
}

class PlaylistSortPrefs {
  PlaylistSortPrefs._();

  static String _key(int playlistId) => 'playlist_sort_mode_v1_$playlistId';

  static PlaylistSortMode read(SharedPreferences prefs, int playlistId) {
    final raw = prefs.getString(_key(playlistId));
    if (raw == null || raw.isEmpty) return PlaylistSortMode.custom;
    for (final mode in PlaylistSortMode.values) {
      if (mode.name == raw) return mode;
    }
    return PlaylistSortMode.custom;
  }

  static Future<void> write(
    SharedPreferences prefs,
    int playlistId,
    PlaylistSortMode mode,
  ) async {
    if (mode == PlaylistSortMode.custom) {
      await prefs.remove(_key(playlistId));
    } else {
      await prefs.setString(_key(playlistId), mode.name);
    }
  }
}

String _normSortKey(String? input) {
  if (input == null || input.trim().isEmpty) return '\uFFFF';
  return input.trim().replaceAll('İ', 'i').replaceAll('I', 'ı').toLowerCase();
}

/// Returns a new list sorted according to [mode] while keeping [customOrdered]
/// untouched. In [PlaylistSortMode.custom], returns an unmodifiable copy of
/// [customOrdered] (the exact SQLite `playlist_entries.position ASC` order).
List<rust.Track> sortPlaylistTracks(
  List<rust.Track> customOrdered,
  PlaylistSortMode mode,
) => sortPlaylistItems(customOrdered, mode, (track) => track);

List<T> sortPlaylistItems<T>(
  List<T> customOrdered,
  PlaylistSortMode mode,
  rust.Track Function(T) trackOf,
) {
  if (customOrdered.length <= 1 || mode == PlaylistSortMode.custom) {
    return List<T>.from(customOrdered);
  }

  final indexed = <(int, rust.Track)>[
    for (int i = 0; i < customOrdered.length; i++)
      (i, trackOf(customOrdered[i])),
  ];

  int compareTitle((int, rust.Track) a, (int, rust.Track) b) {
    final c = _normSortKey(a.$2.title).compareTo(_normSortKey(b.$2.title));
    return c != 0 ? c : a.$1.compareTo(b.$1);
  }

  indexed.sort((a, b) {
    switch (mode) {
      case PlaylistSortMode.custom:
        return a.$1.compareTo(b.$1);
      case PlaylistSortMode.titleAsc:
        return compareTitle(a, b);
      case PlaylistSortMode.titleDesc:
        final c = _normSortKey(b.$2.title).compareTo(_normSortKey(a.$2.title));
        return c != 0 ? c : a.$1.compareTo(b.$1);
      case PlaylistSortMode.artistAsc:
        final c = _normSortKey(a.$2.artist)
            .compareTo(_normSortKey(b.$2.artist));
        return c != 0 ? c : compareTitle(a, b);
      case PlaylistSortMode.dateNewest:
        final c = b.$2.addedAt.compareTo(a.$2.addedAt);
        return c != 0 ? c : b.$1.compareTo(a.$1);
      case PlaylistSortMode.dateOldest:
        final c = a.$2.addedAt.compareTo(b.$2.addedAt);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      case PlaylistSortMode.durationShortest:
        final da = a.$2.durationMs ?? 0x7FFFFFFFFFFFFFFF;
        final db = b.$2.durationMs ?? 0x7FFFFFFFFFFFFFFF;
        final c = da.compareTo(db);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      case PlaylistSortMode.durationLongest:
        final da = a.$2.durationMs ?? -1;
        final db = b.$2.durationMs ?? -1;
        final c = db.compareTo(da);
        return c != 0 ? c : a.$1.compareTo(b.$1);
    }
  });

  return indexed.map((e) => customOrdered[e.$1]).toList(growable: false);
}
