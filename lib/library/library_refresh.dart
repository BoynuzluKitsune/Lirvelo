import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';

typedef LibraryRefresh = ({int playlists, int backup});

final libraryRefreshProvider =
    NotifierProvider<LibraryRefreshNotifier, LibraryRefresh>(
      LibraryRefreshNotifier.new,
    );

class LibraryRefreshNotifier extends Notifier<LibraryRefresh> {
  @override
  LibraryRefresh build() => (playlists: 0, backup: 0);

  void playlistsChanged() =>
      state = (playlists: state.playlists + 1, backup: state.backup);

  void backupRestored() {
    ArtworkThumbnail.clearCoverValidityCache();
    if (ref.mounted) {
      state = (playlists: state.playlists + 1, backup: state.backup + 1);
    }
  }
}
