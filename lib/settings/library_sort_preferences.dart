enum LibrarySortMode {
  nameAsc,
  nameDesc,
  artist,
  added,
  duration,
  year,
  trackCount,
  albumCount,
}

enum LibrarySortTab {
  tracks('library_sort_tracks', [
    LibrarySortMode.nameAsc,
    LibrarySortMode.nameDesc,
    LibrarySortMode.artist,
    LibrarySortMode.added,
    LibrarySortMode.duration,
  ]),
  albums('library_sort_albums', [
    LibrarySortMode.nameAsc,
    LibrarySortMode.nameDesc,
    LibrarySortMode.artist,
    LibrarySortMode.year,
    LibrarySortMode.trackCount,
  ]),
  artists('library_sort_artists', [
    LibrarySortMode.nameAsc,
    LibrarySortMode.nameDesc,
    LibrarySortMode.trackCount,
    LibrarySortMode.albumCount,
  ]);

  const LibrarySortTab(this.preferenceKey, this.options);
  final String preferenceKey;
  final List<LibrarySortMode> options;

  LibrarySortMode decode(Object? value) => options.firstWhere(
    (mode) => mode.name == value,
    orElse: () => LibrarySortMode.nameAsc,
  );
}

typedef LibrarySortPreferences = ({
  LibrarySortMode tracks,
  LibrarySortMode albums,
  LibrarySortMode artists,
});

const defaultLibrarySort = (
  tracks: LibrarySortMode.nameAsc,
  albums: LibrarySortMode.nameAsc,
  artists: LibrarySortMode.nameAsc,
);

extension LibrarySortSelection on LibrarySortPreferences {
  LibrarySortMode forTab(LibrarySortTab tab) => switch (tab) {
    LibrarySortTab.tracks => tracks,
    LibrarySortTab.albums => albums,
    LibrarySortTab.artists => artists,
  };
}
