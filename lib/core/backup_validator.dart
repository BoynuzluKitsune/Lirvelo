import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// Strict size, symlink, and schema validation for JSON backup & settings imports (CWE-20 / CWE-22 / CWE-770).
class SettingsBackupReport {
  const SettingsBackupReport(this.settings, this.missing, this.skipped);
  final Map<String, dynamic> settings;
  final int missing;
  final int skipped;
}

class BackupPreviewSummary {
  const BackupPreviewSummary({
    required this.fileName,
    required this.version,
    required this.exportedAt,
    required this.uniqueTrackRefsCount,
    required this.playlistsCount,
    required this.playlistTracksCount,
    required this.favoritesCount,
    required this.playStatsCount,
    required this.lyricsCount,
    required this.settingsCount,
    required this.hasEmbeddedSettings,
    required this.hasCompanionSettings,
  });

  final String fileName;
  final int version;
  final DateTime? exportedAt;
  final int uniqueTrackRefsCount;
  final int playlistsCount;
  final int playlistTracksCount;
  final int favoritesCount;
  final int playStatsCount;
  final int lyricsCount;
  final int settingsCount;
  final bool hasEmbeddedSettings;
  final bool hasCompanionSettings;
}

class BackupValidator {
  BackupValidator._();

  static const int maxLibraryBackupBytes = 10 * 1024 * 1024; // 10 MiB
  static const settingsSizeLimit = 'BACKUP_SETTINGS_SIZE_LIMIT';
  static const int maxSettingsBackupBytes = 256 * 1024; // 256 KiB
  static const int maxCollectionEntries = 50000;
  static const int maxPlaylists = 2000;
  static const int maxTracksPerPlaylist = 20000;
  static const int _maxBackupId = 9007199254740991;

  /// Exact 1-to-1 allowlist matching `AppSettings.toJson()`.
  static const Set<String> allowedSettingsKeys = {
    'listDensity',
    'textScale',
    'coverCornerStyle',
    'nowPlayingBgEffect',
    'nowPlayingStyle',
    'pauseOnNoisy',
    'interruptionBehavior',
    'skipSeconds',
    'playbackSpeed',
    'library_sort_tracks',
    'library_sort_albums',
    'library_sort_artists',
    'autoScanOnStartup',
    'autoFetchLyrics',
    'online_consent_granted',
    'lyricsFontSize',
    'lyricsAlignment',
    'lyricsAutoScroll',
    'japaneseTransliteration',
    'disableBuiltInDsp',
    'experimentalAudioOffload',
    'nowPlayingSwipeUpAction',
    'autoContinue',
    'repeatMode',
    'theme_dynamic_cover',
    'theme_animation_speed',
    'theme_pure_black',
    'theme_progress_style',
    'theme_liquid_glass',
  };

  static const List<String> _nowPlayingStyleNames = [
    'classic',
    'fullBleed',
    'minimalFocus',
    'lyricsFirst',
    'ambientMesh',
  ];

  /// Normalizes persisted or imported `nowPlayingStyle` values, falling back
  /// cleanly to `'classic'` on unknown future variants.
  static String normalizeNowPlayingStyle(Object? raw) {
    if (raw is String && _nowPlayingStyleNames.contains(raw)) {
      return raw;
    }
    if (raw is int && raw >= 0 && raw < _nowPlayingStyleNames.length) {
      return _nowPlayingStyleNames[raw];
    }
    return 'classic';
  }

  static const List<String> _progressBarStyleNames = [
    'thinLine',
    'waveform',
    'squiggly',
    'segmented',
    'analogRuler',
  ];

  /// Normalizes persisted or imported `theme_progress_style` values, falling
  /// back cleanly to `'thinLine'` on unknown future variants.
  static String normalizeProgressBarStyle(Object? raw) {
    if (raw is String) {
      final normalized = raw.trim();
      if (_progressBarStyleNames.contains(normalized)) return normalized;
      if (normalized == 'ruler') return 'analogRuler';
    }
    if (raw is int && raw >= 0 && raw < _progressBarStyleNames.length) {
      return _progressBarStyleNames[raw];
    }
    return 'thinLine';
  }

  /// Normalizes persisted or imported `theme_liquid_glass` values, falling
  /// back cleanly to `false` (matte-first default) on invalid types.
  static bool normalizeLiquidGlass(Object? raw) => raw is bool ? raw : false;

  static Future<String> _readBoundedBackup(
    File file, {
    required int maxBytes,
  }) async {
    if (!p.isAbsolute(file.path) ||
        p.split(file.path).contains('..') ||
        file.path.contains(RegExp(r'[\x00\r\n]')) ||
        utf8.encode(file.path).length > 1024 ||
        p.extension(file.path).toLowerCase() != '.json') {
      throw const FormatException('Invalid backup file path.');
    }
    final entityType = await FileSystemEntity.type(
      file.path,
      followLinks: false,
    );
    if (entityType != FileSystemEntityType.file) {
      throw const FormatException(
        'Backup path must be a regular non-symlink file.',
      );
    }
    final stat = await file.stat();
    final invalidSize = FormatException(
      'Backup file size must be between 1 byte and ${maxBytes ~/ 1024} KB.',
    );
    if (stat.size <= 0 || stat.size > maxBytes) throw invalidSize;

    final bytes = BytesBuilder(copy: false);
    await for (final chunk in file.openRead(0, maxBytes + 1)) {
      bytes.add(chunk);
      if (bytes.length > maxBytes) throw invalidSize;
    }
    if (bytes.isEmpty) throw invalidSize;
    return utf8.decode(bytes.takeBytes());
  }

  /// Validates a library backup file's size, symlink safety, and JSON schema before Rust import.
  static Future<void> validateLibraryBackupFile(File file) async {
    final raw = await _readBoundedBackup(file, maxBytes: maxLibraryBackupBytes);
    validateLibraryBackupJsonString(raw);
  }

  /// Validates parsed library backup JSON structure.
  static Map<String, dynamic> validateLibraryBackupJsonString(String rawJson) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Backup root must be a JSON object.');
    }

    final version = decoded['version'];
    if (version is! int || (version != 1 && version != 2)) {
      throw FormatException('Unsupported backup version: $version');
    }

    final favorites = decoded['favorites'];
    final playlists = decoded['playlists'];
    final playStats = decoded['play_stats'];

    if (favorites is! List || playlists is! List || playStats is! List) {
      throw const FormatException(
        'Backup must contain favorites, playlists, and play_stats lists.',
      );
    }
    if (favorites.length > maxCollectionEntries ||
        playlists.length > maxPlaylists ||
        playStats.length > maxCollectionEntries) {
      throw const FormatException(
        'Backup exceeds maximum supported entry count.',
      );
    }

    for (final fav in favorites) {
      if (fav is! Map || fav['path'] is! String || fav['title'] is! String) {
        throw const FormatException('Invalid favorite entry in backup.');
      }
    }
    final playlistIds = <int>{};
    final entryIds = <int>{};
    for (final pl in playlists) {
      if (pl is! Map || pl['name'] is! String) {
        throw const FormatException('Invalid playlist entry in backup.');
      }
      final tracks = pl['tracks'];
      final paths = pl['track_paths'];
      if (version == 1) {
        if ((paths is! List && tracks is! List) ||
            (paths is List && paths.length > maxTracksPerPlaylist) ||
            (tracks is List && tracks.length > maxTracksPerPlaylist)) {
          throw const FormatException('Invalid legacy playlist in backup.');
        }
        continue;
      }
      final id = pl['id'];
      if (id is! int ||
          id <= 0 ||
          id > _maxBackupId ||
          !playlistIds.add(id) ||
          tracks is! List ||
          tracks.length > maxTracksPerPlaylist ||
          (paths != null && (paths is! List || paths.isNotEmpty))) {
        throw const FormatException(
          'Invalid or duplicate v2 playlist ID or track list.',
        );
      }
      for (final entry in tracks) {
        if (entry is! Map || entry['path'] is! String) {
          throw const FormatException('Invalid track reference in backup.');
        }
        final entryId = entry['entry_id'];
        if (entryId is! int ||
            entryId <= 0 ||
            entryId > _maxBackupId ||
            !entryIds.add(entryId)) {
          throw const FormatException(
            'Invalid or duplicate playlist entry ID.',
          );
        }
      }
    }
    for (final ps in playStats) {
      if (ps is! Map || ps['path'] is! String || ps['play_count'] is! int) {
        throw const FormatException('Invalid play_stats entry in backup.');
      }
    }

    return decoded;
  }

  static List<int> encodeSettingsBackup(Map<String, dynamic> settings) {
    final bytes = utf8.encode(jsonEncode(settings));
    if (bytes.length > maxSettingsBackupBytes) {
      throw const FormatException(settingsSizeLimit);
    }
    return bytes;
  }

  static SettingsBackupReport inspectSettingsMap(
    Map<String, dynamic> decoded,
    Map<String, dynamic> expected,
  ) {
    final settings = <String, dynamic>{};
    for (final entry in decoded.entries) {
      final value = entry.value;
      if (entry.key == 'nowPlayingStyle') {
        if (value is String || value is int) {
          settings[entry.key] = normalizeNowPlayingStyle(value);
        }
        continue;
      }
      if (entry.key == 'theme_progress_style') {
        if (value is String || value is int) {
          settings[entry.key] = normalizeProgressBarStyle(value);
        }
        continue;
      }
      if (entry.key == 'theme_liquid_glass') {
        if (value is bool) {
          settings[entry.key] = value;
        }
        continue;
      }
      final valid = switch (expected[entry.key]) {
        bool() => value is bool,
        int() => value is int,
        num() => value is num,
        String() => value is String,
        _ => false,
      };
      // Restore can revoke consent. Enabling it requires the normal prompt.
      if (valid && (entry.key != 'online_consent_granted' || value == false)) {
        settings[entry.key] = value;
      }
    }
    return SettingsBackupReport(
      settings,
      expected.keys.where((key) => !decoded.containsKey(key)).length,
      decoded.length - settings.length,
    );
  }

  static Future<BackupPreviewSummary> inspectLibraryBackupForPreview(
    File file, {
    required Map<String, dynamic> expectedSettings,
    File? companionSettings,
  }) async {
    final raw = await _readBoundedBackup(file, maxBytes: maxLibraryBackupBytes);
    final decoded = validateLibraryBackupJsonString(raw);
    final stat = await file.stat();
    final version = decoded['version'] as int;
    final exportedAtRaw = decoded['exported_at'];
    final exportedAt = (exportedAtRaw is int && exportedAtRaw > 0)
        ? DateTime.fromMillisecondsSinceEpoch(exportedAtRaw * 1000)
        : stat.modified;

    final favorites = decoded['favorites'] as List;
    final playlists = decoded['playlists'] as List;
    final playStats = decoded['play_stats'] as List;
    final lyricsList = decoded['lyrics'] is List ? decoded['lyrics'] as List : const [];

    final uniquePaths = <String>{};
    for (final fav in favorites) {
      if (fav is Map && fav['path'] is String) {
        final path = (fav['path'] as String).trim();
        if (path.isNotEmpty) uniquePaths.add(path);
      }
    }
    var playlistTracksCount = 0;
    for (final pl in playlists) {
      if (pl is! Map) continue;
      final tracks = pl['tracks'];
      final paths = pl['track_paths'];
      if (tracks is List) {
        playlistTracksCount += tracks.length;
        for (final entry in tracks) {
          if (entry is Map && entry['path'] is String) {
            final path = (entry['path'] as String).trim();
            if (path.isNotEmpty) uniquePaths.add(path);
          }
        }
      }
      if (paths is List) {
        playlistTracksCount += paths.length;
        for (final entry in paths) {
          if (entry is String && entry.trim().isNotEmpty) {
            uniquePaths.add(entry.trim());
          }
        }
      }
    }
    for (final ps in playStats) {
      if (ps is Map && ps['path'] is String) {
        final path = (ps['path'] as String).trim();
        if (path.isNotEmpty) uniquePaths.add(path);
      }
    }

    var hasEmbeddedSettings = false;
    var hasCompanionSettings = false;
    var settingsCount = 0;
    final embedded = decoded['settings'];
    if (embedded is Map<String, dynamic>) {
      hasEmbeddedSettings = true;
      settingsCount = inspectSettingsMap(embedded, expectedSettings).settings.length;
    } else if (companionSettings != null && await companionSettings.exists()) {
      try {
        final report = await inspectSettingsBackup(
          companionSettings,
          expectedSettings,
        );
        hasCompanionSettings = true;
        settingsCount = report.settings.length;
      } catch (_) {}
    }

    return BackupPreviewSummary(
      fileName: p.basename(file.path),
      version: version,
      exportedAt: exportedAt,
      uniqueTrackRefsCount: uniquePaths.length,
      playlistsCount: playlists.length,
      playlistTracksCount: playlistTracksCount,
      favoritesCount: favorites.length,
      playStatsCount: playStats.length,
      lyricsCount: lyricsList.length,
      settingsCount: settingsCount,
      hasEmbeddedSettings: hasEmbeddedSettings,
      hasCompanionSettings: hasCompanionSettings,
    );
  }

  static Future<SettingsBackupReport> inspectSettingsBackup(
    File file,
    Map<String, dynamic> expected,
  ) async {
    final raw = await _readBoundedBackup(
      file,
      maxBytes: maxSettingsBackupBytes,
    );
    final decoded = _decodeSettings(raw);
    return inspectSettingsMap(decoded, expected);
  }

  /// Validates and allowlist-filters companion settings JSON before applying to AppSettings.
  static Future<Map<String, dynamic>> validateAndSanitizeSettingsFile(
    File file,
  ) async {
    final raw = await _readBoundedBackup(
      file,
      maxBytes: maxSettingsBackupBytes,
    );
    return validateAndSanitizeSettingsJsonString(raw);
  }

  static Map<String, dynamic> validateAndSanitizeSettingsJsonString(
    String rawJson,
  ) {
    final decoded = _decodeSettings(rawJson);
    final sanitized = <String, dynamic>{};
    for (final entry in decoded.entries) {
      if (allowedSettingsKeys.contains(entry.key)) {
        sanitized[entry.key] = switch (entry.key) {
          'nowPlayingStyle' => normalizeNowPlayingStyle(entry.value),
          'theme_progress_style' => normalizeProgressBarStyle(entry.value),
          'theme_liquid_glass' => normalizeLiquidGlass(entry.value),
          _ => entry.value,
        };
      }
    }
    return sanitized;
  }

  static Map<String, dynamic> _decodeSettings(String rawJson) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException(
        'Settings backup root must be a JSON object.',
      );
    }
    return decoded;
  }
}
