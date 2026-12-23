import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_query_policy.dart';
import 'package:lirvelo/playback/audio_handler_android_auto.dart';
import 'package:lirvelo/src/rust/api/library.dart';

Track song(int id) => Track(
  id: id,
  path: '/songs/$id.wav',
  title: 'Song $id',
  artist: id == 3 ? 'Other' : 'A:B',
  album: id == 1 ? 'First' : 'İkinci / II',
  fileModified: 1,
  addedAt: 1,
  playCount: 0,
);

class _Library extends AutoLibrary {
  _Library() : super(() => null);
  List<Track> songs = [song(1), song(2), song(3)];
  LibraryQueryPolicy testPolicy = const LibraryQueryPolicy.unfiltered();
  int fullTracksCalls = 0;
  final List<(String kind, String filter, int limit, int offset)> pageCalls = [];

  @override
  Future<LibraryQueryPolicy> policy() async => testPolicy;

  @override
  Future<AppStrings> strings() async => const AppStrings(AppLanguage.en);
  @override
  Future<List<Track>> tracks(String query) async {
    fullTracksCalls++;
    return songs
        .where(
          (t) => [t.title, t.album!, t.artist!].any((v) => v.contains(query)),
        )
        .toList();
  }
  @override
  Future<List<String>> albums() async => ['İkinci / II'];
  @override
  Future<List<String>> artists() async => ['A:B'];
  @override
  Future<Map<int, String>> lists() async => {9: 'Mix'};
  @override
  Future<List<Track>> playlist(int id) async =>
      id == 9 ? [songs.last, songs.first, songs.last] : [];
  @override
  Future<List<Track>> favorites() async => [songs[1]];
  @override
  Future<List<Track>> recent() async => songs.reversed.toList();

  List<BrowseTrackRow> _toRows(List<Track> list) {
    final counts = <int, int>{};
    return list
        .map(
          (t) => BrowseTrackRow(
            id: t.id,
            title: t.title,
            artist: t.artist,
            album: t.album,
            occurrence: counts.update(t.id, (v) => v + 1, ifAbsent: () => 0),
          ),
        )
        .toList();
  }

  @override
  Future<List<BrowseTrackRow>> tracksPage(
    String kind,
    String filter, {
    required int limit,
    required int offset,
    LibraryQueryPolicy? filterPolicy,
  }) async {
    pageCalls.add((kind, filter, limit, offset));
    final raw = switch (kind) {
      'songs' => songs,
      'favorites' => await favorites(),
      'recent' => await recent(),
      'playlist' => await playlist(int.tryParse(filter) ?? -1),
      'album' => songs.where((t) => t.album?.trim() == filter).toList(),
      'artist' => songs.where((t) => t.artist?.trim() == filter).toList(),
      'search' => songs
          .where(
            (t) => [t.title, t.album!, t.artist!].any((v) => v.contains(filter)),
          )
          .toList(),
      _ => const <Track>[],
    };
    final list = (kind != 'playlist' && filterPolicy != null)
        ? filterPolicy.apply(raw)
        : raw;
    return _toRows(list).skip(offset).take(limit).toList();
  }

  @override
  Future<List<String>> albumsPage({
    required int limit,
    required int offset,
    LibraryQueryPolicy? filterPolicy,
  }) async {
    if (filterPolicy == null ||
        (!filterPolicy.hideDuplicates &&
            filterPolicy.minTrackDurationSec <= 0 &&
            filterPolicy.excludedFolders.isEmpty)) {
      return (await albums()).skip(offset).take(limit).toList();
    }
    final allowed = filterPolicy.apply(songs);
    final names = allowed
        .map((t) => t.album?.trim() ?? '')
        .where((a) => a.isNotEmpty)
        .toSet()
        .toList();
    return names.skip(offset).take(limit).toList();
  }

  @override
  Future<List<String>> artistsPage({
    required int limit,
    required int offset,
    LibraryQueryPolicy? filterPolicy,
  }) async {
    if (filterPolicy == null ||
        (!filterPolicy.hideDuplicates &&
            filterPolicy.minTrackDurationSec <= 0 &&
            filterPolicy.excludedFolders.isEmpty)) {
      return (await artists()).skip(offset).take(limit).toList();
    }
    final allowed = filterPolicy.apply(songs);
    final names = allowed
        .map((t) => t.artist?.trim() ?? '')
        .where((a) => a.isNotEmpty)
        .toSet()
        .toList();
    return names.skip(offset).take(limit).toList();
  }

  @override
  Future<List<BrowsePlaylistRow>> playlistsPage({
    required int limit,
    required int offset,
  }) async => (await lists()).entries
      .map((e) => BrowsePlaylistRow(id: e.key, name: e.value))
      .skip(offset)
      .take(limit)
      .toList();
}

void main() {
  late _Library library;
  late AndroidAutoBrowser browser;
  late List<int> queue;
  late int selected;
  setUp(() {
    library = _Library();
    queue = [];
    selected = -1;
    browser = AndroidAutoBrowser(library, (tracks, index) async {
      queue = tracks.map((t) => t.id).toList();
      selected = index;
    });
  });
  test('six localized folders, no embedded artwork or extras', () async {
    final root = await browser.getChildren(AudioService.browsableRootId);
    expect(root.map((f) => f.title), [
      'Songs',
      'Albums',
      'Artists',
      'Playlists',
      'Favorites',
      'Recently Played',
    ]);
    expect(
      root.every(
        (e) => e.playable == false && e.extras == null && e.artUri == null,
      ),
      isTrue,
    );
    expect(const AppStrings(AppLanguage.tr).autoSongs, 'Şarkılar');
  });
  for (final entry in {
    'songs': [1, 2, 3],
    'albums': [2, 3],
    'artists': [1, 2],
    'playlists': [3, 1, 3],
    'favorites': [2],
    'recent': [3, 2, 1],
  }.entries) {
    test('${entry.key} restores context and duplicate occurrence', () async {
      var items = await browser.getChildren('auto:${entry.key}');
      if (items.first.playable == false) {
        items = await browser.getChildren(items.first.id);
      }
      expect(items.map((e) => e.id).toSet(), hasLength(entry.value.length));
      expect(
        items.every(
          (e) => e.playable == true && e.extras == null && e.artUri == null,
        ),
        isTrue,
      );
      await browser.playFromMediaId(items.last.id);
      expect(queue, entry.value);
      expect(selected, entry.value.length - 1);
    });
  }
  test('paged duplicate retains its playlist position', () async {
    final page = await browser.getChildren('auto:playlist:9', {
      'EXTRA_PAGE': 2,
      'EXTRA_PAGE_SIZE': 1,
    });
    await browser.playFromMediaId(page.single.id);
    expect(selected, 2);
  });
  test('page bounds and tapped index use the full queue', () async {
    library.songs = List.generate(151, (i) => song(i + 1));
    final first = await browser.getChildren('auto:songs');
    expect(first, hasLength(50));
    expect(first.last.playable, isFalse);
    expect((await browser.getChildren(first.last.id)).first.title, 'Song 50');
    final page = await browser.getChildren('auto:songs', {
      'android.media.browse.extra.PAGE': 2,
      'android.media.browse.extra.PAGE_SIZE': 5,
    });
    expect(page, hasLength(5));
    expect(page.first.title, 'Song 11');
    expect(library.fullTracksCalls, 0);
    await browser.playFromMediaId(page.first.id);
    expect(selected, 10);
    expect(queue, hasLength(151));
    expect(
      await browser.getChildren('auto:songs', {'EXTRA_PAGE_SIZE': 99999}),
      hasLength(50),
    );
    expect(
      await browser.getChildren('auto:songs', {'EXTRA_PAGE': -1}),
      isEmpty,
    );
    expect(
      library.pageCalls.any((c) => c.$1 == 'songs' && c.$3 == 5 && c.$4 == 10),
      isTrue,
    );
  });
  test(
    'offline track, album and artist voice queries preserve search order',
    () async {
      expect((await browser.search('Song 1')).single.title, 'Song 1');
      expect(await browser.search('A:B'), hasLength(2));
      await browser.playFromSearch('İkinci');
      expect(queue, [2, 3]);
      expect(selected, 0);
    },
  );
  test(
    'malformed, stale, empty and cold library requests do not replace playback',
    () async {
      final stale = (await browser.getChildren('auto:songs')).first;
      library.songs = [];
      for (final id in [
        'unknown',
        'auto:bogus',
        'auto:playlist:x',
        'auto:album:%%%',
        'auto:songs',
      ]) {
        expect(await browser.getChildren(id), isEmpty);
        await browser.playFromMediaId(id);
      }
      await browser.playFromMediaId(stale.id);
      await browser.playFromSearch('absent');
      final cold = AndroidAutoBrowser(AutoLibrary(() => null), browser.play);
      expect(await cold.getChildren('auto:songs'), isEmpty);
      expect(queue, isEmpty);
    },
  );

  test('P10: Android Auto browse and search respect LibraryQueryPolicy', () async {
    Track fullTrack(
      int id,
      String path,
      String title,
      String artist,
      String album,
      int durationMs,
      String format,
      int size,
    ) => Track(
      id: id,
      path: path,
      title: title,
      artist: artist,
      album: album,
      durationMs: durationMs,
      format: format,
      fileSize: size,
      fileModified: 1,
      addedAt: 1,
      playCount: 0,
    );

    library.songs = [
      fullTrack(1, '/music/ok.flac', 'Echo', 'BandA', 'KeepAlbum', 180000, 'FLAC', 50000),
      fullTrack(2, '/music/dup.mp3', 'Echo', 'BandA', 'DupAlbum', 180000, 'MP3', 10000),
      fullTrack(3, '/music/short.mp3', 'EchoShort', 'ShortA', 'ShortAlbum', 10000, 'MP3', 5000),
      fullTrack(4, '/excluded/echo.mp3', 'EchoExcl', 'ExclA', 'ExclAlbum', 90000, 'MP3', 8000),
    ];
    library.testPolicy = const LibraryQueryPolicy(
      minTrackDurationSec: 30,
      excludedFolders: ['/excluded'],
      hideDuplicates: true,
    );

    final songs = await browser.getChildren('auto:songs');
    expect(songs.map((e) => e.title), ['Echo']);

    final search = await browser.search('Echo');
    expect(search.map((e) => e.title), ['Echo']);

    final albums = await browser.getChildren('auto:albums');
    expect(albums.map((e) => e.title), ['KeepAlbum']);

    final artists = await browser.getChildren('auto:artists');
    expect(artists.map((e) => e.title), ['BandA']);

    await browser.playFromSearch('Echo');
    expect(queue, [1]);
    expect(selected, 0);
  });
}
