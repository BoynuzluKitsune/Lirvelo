library;

import 'package:media_kit/media_kit.dart';

// A queued playlist notification can predate the most recent jump.
Future<int?> playingIndex(Player player) async {
  final native = player.platform;
  if (native is! NativePlayer) return player.state.playlist.index;
  return int.tryParse(await native.getProperty('playlist-playing-pos'));
}

Future<String> playingPath(Player player) async {
  final native = player.platform;
  if (native is! NativePlayer) {
    final list = player.state.playlist;
    return list.medias[list.index].uri;
  }
  return native.getProperty('path');
}

Future<void> setProperty(Player player, String key, dynamic value) async {
  if (player.platform is! NativePlayer) return;
  await (player.platform as NativePlayer).setProperty(key, value);
}
