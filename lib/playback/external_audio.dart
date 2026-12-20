import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/src/rust/api/library.dart';
import 'package:path/path.dart' as p;

const _audioExtensions = {
  '.mp3',
  '.wav',
  '.m4a',
  '.aac',
  '.ogg',
  '.opus',
  '.flac',
  '.aiff',
  '.wv',
};

bool isExternalContent(Track track) =>
    track.id < 0 && track.path.startsWith('content://');

/// Resolves a single user-selected source without importing or scanning it.
class ExternalAudio {
  ExternalAudio(this.loadLibrary, this.play);
  final Future<List<Track>> Function() loadLibrary;
  final Future<void> Function(List<Track>, int) play;
  static const _channel = MethodChannel('com.lirvelo.app/external_audio');
  static int _nextId = -1;
  int _request = 0;
  bool _disposed = false;

  void attach(List<String> args) {
    if (Platform.isAndroid) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'available') await _drain();
      });
      unawaited(_drain());
    } else if (Platform.isWindows && args.isNotEmpty) {
      unawaited(open(args.first));
    }
  }

  void dispose() {
    _disposed = true;
    if (Platform.isAndroid) _channel.setMethodCallHandler(null);
  }

  Future<void> _drain() async {
    try {
      final data = await _channel.invokeMapMethod<String, String>('take');
      final source = data?['source'];
      if (source != null && !_disposed) {
        await open(source, name: data?['name'], mediaPath: data?['mediaPath']);
      }
    } on MissingPluginException {
      // The headless playback engine can precede MainActivity.
    } catch (e) {
      appLog('ExternalAudio', 'Cannot receive audio request', e);
    }
  }

  Future<void> open(String source, {String? name, String? mediaPath}) async {
    final request = ++_request;
    try {
      if (_disposed || source.isEmpty || source.contains('\x00')) return;
      final content = source.startsWith('content://');
      String? lookup;
      if (content) {
        final uri = Uri.tryParse(source);
        if (uri == null ||
            uri.host.isEmpty ||
            uri.path.isEmpty ||
            const {
              '.m3u8',
              '.m3u',
              '.mpd',
            }.contains(p.url.extension(uri.path).toLowerCase()) ||
            name == null ||
            name.trim().isEmpty ||
            name.contains('/') ||
            name.contains('\\')) {
          return;
        }
        lookup = mediaPath;
      } else {
        if (source.contains('://') ||
            source.startsWith(r'\\') ||
            source.startsWith('//') ||
            !_audioExtensions.contains(p.extension(source).toLowerCase())) {
          return;
        }
        final file = File(source);
        if (!await file.exists()) return;
        source = p.normalize(file.absolute.path);
        name = p.basename(source);
        lookup = source;
      }
      final extension = p.extension(name).toLowerCase();
      if (extension.isNotEmpty && !_audioExtensions.contains(extension)) return;
      Track? indexed;
      if (lookup != null) {
        try {
          for (final track in await loadLibrary()) {
            if (p.equals(track.path, lookup)) {
              indexed = track;
              break;
            }
          }
        } catch (e) {
          appLog('ExternalAudio', 'Library lookup unavailable', e);
        }
      }
      if (_disposed || request != _request) return;
      final track =
          indexed ??
          Track(
            id: _nextId--,
            path: source,
            title: p.basenameWithoutExtension(name),
            fileModified: 0,
            addedAt: 0,
            playCount: 0,
          );
      await play([track], 0);
    } catch (e) {
      appLog('ExternalAudio', 'Cannot open audio source', e);
    }
  }
}
