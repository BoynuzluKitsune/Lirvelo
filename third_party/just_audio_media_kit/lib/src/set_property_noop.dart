library;

import 'package:media_kit/media_kit.dart';

Future<int?> playingIndex(Player player) async => player.state.playlist.index;

Future<String> playingPath(Player player) async =>
    player.state.playlist.medias[player.state.playlist.index].uri;

Future<void> setProperty(Player player, String key, dynamic value) {
  // noop
  return Future.value();
}
