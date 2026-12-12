import 'dart:convert';
import 'dart:io';

import 'package:lirvelo/playback/queue_manager.dart';

class PlaybackSession {
  const PlaybackSession({
    required this.queueTrackIds,
    required this.trackId,
    required this.currentIndex,
    required this.positionMs,
    required this.shuffle,
    required this.repeatMode,
  });

  final List<int> queueTrackIds;
  final int? trackId;
  final int currentIndex;
  final int positionMs;
  final bool shuffle;
  final RepeatMode repeatMode;

  factory PlaybackSession.decode(String source) {
    if (jsonDecode(source)
        case {
          'queueTrackIds': final List<Object?> ids,
          'trackId': final int? trackId,
          'currentIndex': final int currentIndex,
          'positionMs': final int position,
          'shuffle': final bool shuffle,
          'repeatMode': final int repeat,
        }
        when ids.every((id) => id is int) &&
            repeat >= 0 &&
            repeat < RepeatMode.values.length) {
      return PlaybackSession(
        queueTrackIds: ids.cast<int>(),
        trackId: trackId,
        currentIndex: currentIndex,
        positionMs: position,
        shuffle: shuffle,
        repeatMode: RepeatMode.values[repeat],
      );
    }
    throw const FormatException('Invalid playback session');
  }

  String encode() => jsonEncode({
    'queueTrackIds': queueTrackIds,
    'trackId': trackId,
    'currentIndex': currentIndex,
    'positionMs': positionMs,
    'shuffle': shuffle,
    'repeatMode': repeatMode.index,
  });
}

class PlaybackSessionStore {
  PlaybackSessionStore(String dbPath) : _file = File('$dbPath.session.json');

  final File _file;
  Future<void> _pending = Future.value();

  Future<PlaybackSession?> read() async {
    await _pending;
    try {
      return PlaybackSession.decode(await _file.readAsString());
    } on PathNotFoundException {
      return null;
    }
  }

  Future<void> write(PlaybackSession session) {
    final json = session.encode();
    final write = _pending.then((_) async {
      final temporary = File('${_file.path}.tmp');
      await temporary.writeAsString(json, flush: true);
      await temporary.rename(_file.path);
    });
    _pending = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }
}
