import 'dart:convert';

import 'package:audio_service/audio_service.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/src/rust/api/library.dart' as db;
import 'package:lirvelo/src/rust/api/playlists.dart' as playlists;
import 'package:shared_preferences/shared_preferences.dart';

class AutoLibrary {
  AutoLibrary(this._path);
  final String? Function() _path;
  String get _db => _path() ?? (throw StateError('Library not ready'));

  Future<AppStrings> strings() async {
    final prefs = await SharedPreferences.getInstance();
    return AppStrings(switch (prefs.getString('app_language_code')) {
      'tr' => AppLanguage.tr,
      'en' => AppLanguage.en,
      _ => AppLanguageNotifier.detectSystemLanguage(),
    });
  }

  Future<List<db.Track>> tracks(String query) =>
      db.searchTracks(dbPath: _db, query: query);
  Future<List<String>> albums() => db.listAlbums(dbPath: _db, query: '');
  Future<List<String>> artists() => db.listArtists(dbPath: _db, query: '');
  Future<Map<int, String>> lists() async => {
    for (final p in await playlists.listPlaylists(dbPath: _db)) p.id: p.name,
  };
  Future<List<db.Track>> playlist(int id) =>
      playlists.getPlaylistTracks(dbPath: _db, playlistId: id);
  Future<List<db.Track>> favorites() => db.listFavoriteTracks(dbPath: _db);
  Future<List<db.Track>> recent() =>
      db.listRecentlyPlayedTracks(dbPath: _db, limit: 500);
}

class AndroidAutoBrowser {
  AndroidAutoBrowser(this.library, this.play);
  final AutoLibrary library;
  final Future<void> Function(List<db.Track>, int) play;
  static const pageSize = 50;
  static const _prefix = 'auto:';
  static const _track = 'auto:track:';

  String _label(String name) => String.fromCharCodes(name.runes.take(160));
  String _encode(String text) => base64Url.encode(utf8.encode(text));
  MediaItem _folder(String id, String title) =>
      MediaItem(id: '$_prefix$id', title: _label(title), playable: false);

  Future<List<db.Track>> _queue(String context) async {
    switch (context) {
      case 'songs':
        return library.tracks('');
      case 'favorites':
        return library.favorites();
      case 'recent':
        return library.recent();
    }
    final parts = context.split(':');
    if (parts.length != 2 || parts.last.isEmpty || parts.last.length > 1024) {
      return [];
    }
    if (parts.first == 'playlist') {
      final id = int.tryParse(parts.last);
      return id == null || id <= 0 ? [] : await library.playlist(id);
    }
    if (!const {'album', 'artist', 'search'}.contains(parts.first)) return [];
    final value = utf8.decode(base64Url.decode(parts.last));
    if (value.trim().isEmpty) return [];
    final matches = await library.tracks(value);
    if (parts.first == 'search') return matches;
    return matches
        .where(
          (t) => (parts.first == 'album' ? t.album : t.artist)?.trim() == value,
        )
        .toList();
  }

  Future<Iterable<MediaItem>> _items(String context) async {
    switch (context) {
      case 'root':
        final s = await library.strings();
        return [
          _folder('songs', s.autoSongs),
          _folder('albums', s.subTabAlbums),
          _folder('artists', s.subTabArtists),
          _folder('playlists', s.playlistsTitle),
          _folder('favorites', s.smartFavorites),
          _folder('recent', s.smartRecentlyPlayed),
        ];
      case 'albums':
      case 'artists':
        final names = context == 'albums'
            ? await library.albums()
            : await library.artists();
        final kind = context == 'albums' ? 'album' : 'artist';
        return names
            .where((n) => n.trim().isNotEmpty && utf8.encode(n).length <= 768)
            .map((n) => _folder('$kind:${_encode(n)}', n));
      case 'playlists':
        return (await library.lists()).entries.map(
          (e) => _folder('playlist:${e.key}', e.value),
        );
    }
    return _playableItems(context, await _queue(context));
  }

  // Count duplicate playlist entries even when a browser skips earlier pages.
  Iterable<MediaItem> _playableItems(
    String context,
    List<db.Track> tracks,
  ) sync* {
    final occurrences = <int, int>{};
    for (final t in tracks) {
      final occurrence = occurrences.update(
        t.id,
        (v) => v + 1,
        ifAbsent: () => 0,
      );
      yield MediaItem(
        id: '$_track${t.id}:$occurrence:$context',
        title: _label(t.title),
        album: t.album == null ? null : _label(t.album!),
        artist: t.artist == null ? null : _label(t.artist!),
        playable: true,
      );
    }
  }

  Future<List<MediaItem>> getChildren(
    String parent, [
    Map<String, dynamic>? options,
  ]) async {
    try {
      if (parent.length > 1100) return [];
      var context = switch (parent) {
        AudioService.browsableRootId => 'root',
        AudioService.recentRootId => 'recent',
        _ when parent.startsWith(_prefix) => parent.substring(_prefix.length),
        _ => '',
      };
      if (context.isEmpty || parent == 'auto:root') return [];
      var offset = 0;
      if (context.startsWith('more:')) {
        final separator = context.indexOf(':', 5);
        if (separator < 0) return [];
        offset = int.tryParse(context.substring(5, separator)) ?? -1;
        if (offset < 1 || offset > 0x7fffffff) return [];
        context = context.substring(separator + 1);
      }
      final page =
          options?['android.media.browse.extra.PAGE'] ??
          options?['EXTRA_PAGE'] ??
          0;
      final requested =
          options?['android.media.browse.extra.PAGE_SIZE'] ??
          options?['EXTRA_PAGE_SIZE'] ??
          pageSize;
      if (page is! int ||
          requested is! int ||
          page < 0 ||
          page > 0x7fffffff ||
          requested < 1) {
        return [];
      }
      final size = requested.clamp(1, pageSize);
      final items = (await _items(context)).skip(offset + page * size);
      if (options?.keys.any((key) => key.contains('PAGE')) == true ||
          context.startsWith('search:')) {
        return items.take(size).toList();
      }
      // Some hosts never request pages, so keep the remaining songs reachable.
      final batch = items.take(pageSize + 1).toList();
      if (batch.length > pageSize) {
        batch.removeRange(pageSize - 1, batch.length);
        batch.add(
          _folder(
            'more:${offset + batch.length}:$context',
            (await library.strings()).autoMore,
          ),
        );
      }
      return batch;
    } catch (e) {
      appLog('AndroidAuto', 'Browse unavailable', e);
      return [];
    }
  }

  Future<void> playFromMediaId(String id) async {
    if (!id.startsWith(_track) || id.length > 1150) return;
    final parts = id.substring(_track.length).split(':');
    if (parts.length < 3) return;
    final target = int.tryParse(parts[0]);
    var occurrence = int.tryParse(parts[1]) ?? -1;
    if (target == null || target <= 0 || occurrence < 0) return;
    try {
      final tracks = await _queue(parts.skip(2).join(':'));
      for (var i = 0; i < tracks.length; i++) {
        if (tracks[i].id == target && occurrence-- == 0) {
          await play(tracks, i);
          return;
        }
      }
    } catch (e) {
      appLog('AndroidAuto', 'Playback unavailable', e);
    }
  }

  Future<List<MediaItem>> search(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    final text = query.trim();
    if (text.isEmpty || text.length > 256) return [];
    return getChildren('auto:search:${_encode(text)}', extras);
  }

  Future<void> playFromSearch(String query) async {
    final text = query.trim();
    if (text.isEmpty || text.length > 256) return;
    try {
      final matches = await library.tracks(text);
      if (matches.isNotEmpty) await play(matches, 0);
    } catch (e) {
      appLog('AndroidAuto', 'Search playback unavailable', e);
    }
  }
}
