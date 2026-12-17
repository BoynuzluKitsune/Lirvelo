library;

import 'package:media_kit/media_kit.dart';

Future<int?> playingIndex(Player player) async => player.state.playlist.index;

Future<String?> playingFilename(Player player) async => null;

Future<void> setProperty(Player player, String key, dynamic value) {
  // noop
  return Future.value();
}
