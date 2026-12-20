import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:lirvelo/playback/playback_debug.dart';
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

class PlaybackSessionPosition {
  const PlaybackSessionPosition({
    required this.revision,
    required this.trackId,
    required this.currentIndex,
    required this.positionMs,
  });

  final int revision;
  final int? trackId;
  final int currentIndex;
  final int positionMs;

  factory PlaybackSessionPosition.decode(String source) {
    if (jsonDecode(source)
        case {
          'revision': final int revision,
          'trackId': final int? trackId,
          'currentIndex': final int currentIndex,
          'positionMs': final int positionMs,
        }
        when revision > 0 && currentIndex >= 0 && positionMs >= 0) {
      return PlaybackSessionPosition(
        revision: revision,
        trackId: trackId,
        currentIndex: currentIndex,
        positionMs: positionMs,
      );
    }
    throw const FormatException('Invalid playback session position');
  }

  String encode() => jsonEncode({
    'revision': revision,
    'trackId': trackId,
    'currentIndex': currentIndex,
    'positionMs': positionMs,
  });
}

class PlaybackSessionStore {
  PlaybackSessionStore(String dbPath)
    : _file = File('$dbPath.session.json'),
      _positionFile = File('$dbPath.session.pos.json');

  final File _file;
  final File _positionFile;
  Future<void> _pending = Future.value();
  int _committedRevision = 0;
  bool _loadedRevisionFromDisk = false;
  bool _lastStructuralWriteOk = true;

  int get committedRevision => _committedRevision;

  Future<void> _atomicWriteFile(File target, String content) async {
    final temporary = File('${target.path}.tmp');
    await temporary.writeAsString(content, flush: true);
    await temporary.rename(target.path);
  }

  Future<void> _readDiskRevisionIfUnloaded() async {
    if (_loadedRevisionFromDisk) return;
    _loadedRevisionFromDisk = true;
    try {
      final raw = await _file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, Object?>) {
        final rev = decoded['revision'];
        if (rev is int && rev > _committedRevision) {
          _committedRevision = rev;
        }
      }
    } catch (_) {
      // Missing or legacy file starts at revision 0.
    }
  }

  Future<PlaybackSession?> read() async {
    await _pending;
    final String raw;
    try {
      raw = await _file.readAsString();
    } on PathNotFoundException {
      _loadedRevisionFromDisk = true;
      return null;
    }

    final decoded = jsonDecode(raw);
    final base = PlaybackSession.decode(raw);
    final queueRevision = decoded is Map<String, Object?>
        ? (decoded['revision'] is int ? decoded['revision'] as int : null)
        : null;
    _committedRevision = math.max(_committedRevision, queueRevision ?? 0);
    _loadedRevisionFromDisk = true;

    if (queueRevision == null ||
        queueRevision <= 0 ||
        base.queueTrackIds.isEmpty) {
      return base;
    }

    try {
      final posRaw = await _positionFile.readAsString();
      final pos = PlaybackSessionPosition.decode(posRaw);
      if (pos.revision != queueRevision) return base;
      if (pos.currentIndex < 0 ||
          pos.currentIndex >= base.queueTrackIds.length) {
        return base;
      }
      if (pos.trackId != null &&
          base.queueTrackIds[pos.currentIndex] != pos.trackId) {
        return base;
      }
      return PlaybackSession(
        queueTrackIds: base.queueTrackIds,
        trackId: pos.trackId,
        currentIndex: pos.currentIndex,
        positionMs: pos.positionMs,
        shuffle: base.shuffle,
        repeatMode: base.repeatMode,
      );
    } on PathNotFoundException {
      return base;
    } on FormatException {
      return base;
    }
  }

  Future<void> write(PlaybackSession session) {
    final write = _pending.then((_) async {
      await _readDiskRevisionIfUnloaded();
      final nextRev = _committedRevision + 1;
      final json = jsonEncode({
        'revision': nextRev,
        'queueTrackIds': session.queueTrackIds,
        'trackId': session.trackId,
        'currentIndex': session.currentIndex,
        'positionMs': session.positionMs,
        'shuffle': session.shuffle,
        'repeatMode': session.repeatMode.index,
      });
      try {
        await _atomicWriteFile(_file, json);
        _committedRevision = nextRev;
        _lastStructuralWriteOk = true;
      } catch (_) {
        _lastStructuralWriteOk = false;
        rethrow;
      }
    });
    _pending = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }

  Future<void> writePosition({
    required int? trackId,
    required int currentIndex,
    required int positionMs,
    int? expectedRevision,
  }) {
    final write = _pending.then((_) async {
      if (!_lastStructuralWriteOk || _committedRevision <= 0) return;
      if (expectedRevision != null &&
          expectedRevision > 0 &&
          expectedRevision != _committedRevision) {
        return;
      }
      final payload = PlaybackSessionPosition(
        revision: _committedRevision,
        trackId: trackId,
        currentIndex: currentIndex < 0 ? 0 : currentIndex,
        positionMs: positionMs < 0 ? 0 : positionMs,
      ).encode();
      await _atomicWriteFile(_positionFile, payload);
      if (kDebugMode) PlaybackDebug.positionWrites++;
    });
    _pending = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }
}
