import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:shared_preferences/shared_preferences.dart';

const Set<String> _kLosslessFormats = {
  'FLAC',
  'WAV',
  'ALAC',
  'WV',
  'WAVPACK',
  'AIFF',
  'AIF',
};

const Set<String> _kUnknownArtists = {
  '',
  'unknown artist',
  'bilinmeyen sanatci',
  'unknown',
  'bilinmeyen',
};

String _normalizeDedupKey(String input) {
  final mapped = StringBuffer();
  for (final rune in input.runes) {
    final ch = String.fromCharCode(rune);
    switch (ch) {
      case 'İ':
      case 'I':
      case 'ı':
      case 'í':
      case 'ì':
      case 'î':
      case 'ï':
      case 'Í':
      case 'Ì':
      case 'Î':
      case 'Ï':
        mapped.write('i');
      case 'ç':
      case 'Ç':
        mapped.write('c');
      case 'ğ':
      case 'Ğ':
        mapped.write('g');
      case 'ö':
      case 'Ö':
      case 'ó':
      case 'ò':
      case 'ô':
      case 'õ':
      case 'Ó':
      case 'Ò':
      case 'Ô':
      case 'Õ':
        mapped.write('o');
      case 'ş':
      case 'Ş':
        mapped.write('s');
      case 'ü':
      case 'Ü':
      case 'ú':
      case 'ù':
      case 'û':
      case 'Ú':
      case 'Ù':
      case 'Û':
        mapped.write('u');
      case 'á':
      case 'à':
      case 'â':
      case 'ä':
      case 'ã':
      case 'Á':
      case 'À':
      case 'Â':
      case 'Ä':
      case 'Ã':
        mapped.write('a');
      case 'é':
      case 'è':
      case 'ê':
      case 'ë':
      case 'É':
      case 'È':
      case 'Ê':
      case 'Ë':
        mapped.write('e');
      case 'ñ':
      case 'Ñ':
        mapped.write('n');
      default:
        mapped.write(ch.toLowerCase());
    }
  }
  final lower = mapped.toString();
  final out = StringBuffer();
  var lastSpace = true;
  for (final unit in lower.runes) {
    final isAlnum =
        (unit >= 0x30 && unit <= 0x39) ||
        (unit >= 0x61 && unit <= 0x7A) ||
        unit >= 0xC0;
    if (isAlnum) {
      out.writeCharCode(unit);
      lastSpace = false;
    } else if (!lastSpace) {
      out.write(' ');
      lastSpace = true;
    }
  }
  return out.toString().trim();
}

bool _isLosslessTrack(rust.Track track) {
  final fmt = track.format?.trim().toUpperCase();
  if (fmt != null && fmt.isNotEmpty) {
    if (_kLosslessFormats.contains(fmt) ||
        fmt.contains('ALAC') ||
        fmt.contains('LOSSLESS')) {
      return true;
    }
  }
  final dotIdx = track.path.lastIndexOf('.');
  if (dotIdx >= 0 && dotIdx + 1 < track.path.length) {
    final ext = track.path.substring(dotIdx + 1).toUpperCase();
    if (_kLosslessFormats.contains(ext)) return true;
  }
  return false;
}

bool _hasDuplicateCopyMarker(String path) {
  final lower = path.toLowerCase();
  return lower.contains(' - copy') ||
      lower.contains('copy of ') ||
      lower.contains(' (1)') ||
      lower.contains(' (2)') ||
      lower.contains(' (3)') ||
      lower.contains('_copy');
}

/// Returns `true` if [candidate] deterministically beats [existing]:
/// Lossless (`FLAC/WAV/ALAC/WV/AIFF`) > larger file size/bitrate > has embedded artwork > shorter/cleaner path.
bool _isBetterDuplicateCopy(rust.Track candidate, rust.Track existing) {
  final candLossless = _isLosslessTrack(candidate);
  final existLossless = _isLosslessTrack(existing);
  if (candLossless != existLossless) return candLossless;

  final candSize = (candidate.fileSize ?? 0) > 0 ? candidate.fileSize! : 0;
  final existSize = (existing.fileSize ?? 0) > 0 ? existing.fileSize! : 0;
  if (candSize != existSize) return candSize > existSize;

  final candBitrate = (candidate.bitrate ?? 0) > 0 ? candidate.bitrate! : 0;
  final existBitrate = (existing.bitrate ?? 0) > 0 ? existing.bitrate! : 0;
  if (candBitrate != existBitrate) return candBitrate > existBitrate;

  final candCover = (candidate.coverPath?.trim().isNotEmpty ?? false);
  final existCover = (existing.coverPath?.trim().isNotEmpty ?? false);
  if (candCover != existCover) return candCover;

  final candCopyMarker = _hasDuplicateCopyMarker(candidate.path);
  final existCopyMarker = _hasDuplicateCopyMarker(existing.path);
  if (candCopyMarker != existCopyMarker) return !candCopyMarker;

  if (candidate.path.length != existing.path.length) {
    return candidate.path.length < existing.path.length;
  }

  return candidate.path.compareTo(existing.path) < 0;
}

/// O(N) 2-tier non-destructive duplicate track deduplication.
///
/// - Tier 1 (tagged): normalized non-empty `(title, artist)` + duration within `±2` seconds.
/// - Tier 2 (untagged): identical `(fileSize, durationMs ~/ 1000)` when both are > 0.
/// - Deterministically keeps the single best copy without deleting anything from disk.
List<rust.Track> deduplicateTracks(List<rust.Track> tracks) {
  if (tracks.length <= 1) return List<rust.Track>.from(tracks);

  final kept = <rust.Track>[];
  final taggedBuckets = <String, List<int>>{};
  final untaggedBuckets = <String, int>{};

  for (final track in tracks) {
    final normTitle = _normalizeDedupKey(track.title);
    final normArtist = _normalizeDedupKey(track.artist ?? '');

    if (normTitle.isNotEmpty && !_kUnknownArtists.contains(normArtist)) {
      final durMs = track.durationMs ?? 0;
      final key = '$normTitle\u001F$normArtist';
      final slots = taggedBuckets.putIfAbsent(key, () => <int>[]);
      int? matchedSlot;
      for (final idx in slots) {
        final existingDur = kept[idx].durationMs ?? 0;
        final withinRange = (durMs > 0 && existingDur > 0)
            ? (durMs - existingDur).abs() <= 2000
            : (durMs <= 0 && existingDur <= 0);
        if (withinRange) {
          matchedSlot = idx;
          break;
        }
      }
      if (matchedSlot != null) {
        if (_isBetterDuplicateCopy(track, kept[matchedSlot])) {
          kept[matchedSlot] = track;
        }
      } else {
        final newIdx = kept.length;
        kept.add(track);
        slots.add(newIdx);
      }
    } else {
      final size = track.fileSize ?? 0;
      final durMs = track.durationMs ?? 0;
      if (size > 0 && durMs > 0) {
        final key = '$size:${durMs ~/ 1000}';
        final existingSlot = untaggedBuckets[key];
        if (existingSlot != null) {
          if (_isBetterDuplicateCopy(track, kept[existingSlot])) {
            kept[existingSlot] = track;
          }
        } else {
          final newIdx = kept.length;
          kept.add(track);
          untaggedBuckets[key] = newIdx;
        }
      } else {
        kept.add(track);
      }
    }
  }

  return kept;
}

class LibraryFilterState {
  static const int defaultMinTrackDurationSec = 30;
  static const bool defaultHideDuplicates = true;

  const LibraryFilterState({
    this.minTrackDurationSec = defaultMinTrackDurationSec,
    this.excludedFolders = const [],
    this.hideDuplicates = defaultHideDuplicates,
  });

  final int minTrackDurationSec; // 0 (Off), 15, 30, 60
  final List<String> excludedFolders;
  final bool hideDuplicates;

  LibraryFilterState copyWith({
    int? minTrackDurationSec,
    List<String>? excludedFolders,
    bool? hideDuplicates,
  }) {
    return LibraryFilterState(
      minTrackDurationSec: minTrackDurationSec ?? this.minTrackDurationSec,
      excludedFolders: excludedFolders ?? this.excludedFolders,
      hideDuplicates: hideDuplicates ?? this.hideDuplicates,
    );
  }

  bool isTrackAllowed(rust.Track track) {
    if (minTrackDurationSec > 0) {
      final durSec = (track.durationMs ?? 0) / 1000;
      if (durSec < minTrackDurationSec) return false;
    }

    if (excludedFolders.isNotEmpty) {
      final parent = File(track.path).parent.path;
      if (excludedFolders.contains(parent)) return false;
    }

    return true;
  }

  /// Applies duration/folder filters and optional 2-tier duplicate hiding.
  List<rust.Track> applyToLibraryTracks(List<rust.Track> tracks) {
    final allowed = tracks.where(isTrackAllowed).toList();
    if (!hideDuplicates) return allowed;
    return deduplicateTracks(allowed);
  }

  /// Returns how many duplicate copies are currently hidden among allowed tracks.
  int countHiddenDuplicates(List<rust.Track> tracks) {
    if (!hideDuplicates) return 0;
    final allowed = tracks.where(isTrackAllowed).toList();
    if (allowed.length <= 1) return 0;
    final deduped = deduplicateTracks(allowed);
    return allowed.length - deduped.length;
  }
}

final libraryFilterProvider =
    NotifierProvider<LibraryFilterController, LibraryFilterState>(
      LibraryFilterController.new,
    );

class LibraryFilterController extends Notifier<LibraryFilterState> {
  static const _kMinDurKey = 'filter_min_duration_sec';
  static const _kExcludedFoldersKey = 'filter_excluded_folders';
  static const _kHideDuplicatesKey = 'filter_hide_duplicates';

  @override
  LibraryFilterState build() {
    _loadFromPrefs();
    return const LibraryFilterState();
  }

  Future<void> _loadFromPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final minDur =
        prefs.getInt(_kMinDurKey) ??
        LibraryFilterState.defaultMinTrackDurationSec;
    final excluded = prefs.getStringList(_kExcludedFoldersKey) ?? [];
    final hideDups =
        prefs.getBool(_kHideDuplicatesKey) ??
        LibraryFilterState.defaultHideDuplicates;

    state = LibraryFilterState(
      minTrackDurationSec: minDur,
      excludedFolders: excluded,
      hideDuplicates: hideDups,
    );
  }

  Future<void> resetToDefaults() async {
    state = const LibraryFilterState();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kMinDurKey);
    await prefs.remove(_kExcludedFoldersKey);
    await prefs.remove(_kHideDuplicatesKey);
  }

  Future<void> setHideDuplicates(bool enabled) async {
    state = state.copyWith(hideDuplicates: enabled);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kHideDuplicatesKey, enabled);
  }

  Future<void> setMinDurationSec(int seconds) async {
    state = state.copyWith(minTrackDurationSec: seconds);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kMinDurKey, seconds);
  }

  Future<void> toggleExcludedFolder(String folderPath) async {
    final list = List<String>.from(state.excludedFolders);
    if (list.contains(folderPath)) {
      list.remove(folderPath);
    } else {
      list.add(folderPath);
    }
    state = state.copyWith(excludedFolders: list);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kExcludedFoldersKey, list);
  }

  Future<void> addExcludedFolder(String folderPath) async {
    if (!state.excludedFolders.contains(folderPath)) {
      final list = List<String>.from(state.excludedFolders)..add(folderPath);
      state = state.copyWith(excludedFolders: list);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_kExcludedFoldersKey, list);
    }
  }

  Future<void> removeExcludedFolder(String folderPath) async {
    if (state.excludedFolders.contains(folderPath)) {
      final list = List<String>.from(state.excludedFolders)..remove(folderPath);
      state = state.copyWith(excludedFolders: list);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_kExcludedFoldersKey, list);
    }
  }
}
