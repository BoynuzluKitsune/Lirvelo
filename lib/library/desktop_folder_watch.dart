import 'dart:async';
import 'dart:io';

import 'desktop_library.dart';

/// Keeps one subscription per configured root, including removable drives.
class DesktopFolderWatch {
  DesktopFolderWatch(
    this.scan, {
    Stream<FileSystemEvent> Function(String)? watch,
  }) : _watch = watch ?? ((root) => Directory(root).watch(recursive: true));

  final void Function() scan;
  final Stream<FileSystemEvent> Function(String) _watch;
  final _roots = <String, StreamSubscription<FileSystemEvent>?>{};
  Timer? _debounce;
  Timer? _retry;
  final _recovering = <String, Timer>{};

  void update(Iterable<String> paths) {
    final desired = paths.toSet();
    for (final path in _roots.keys.toSet().difference(desired)) {
      _recovering.remove(path)?.cancel();
      unawaited(_roots.remove(path)?.cancel());
    }
    for (final path in desired.difference(_roots.keys.toSet())) {
      _roots[path] = null;
      _connect(path);
    }
    if (_roots.isEmpty) _debounce?.cancel();
    if (!_roots.containsValue(null)) _retry?.cancel();
  }

  void changed() {
    if (_roots.isEmpty) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 2), scan);
  }

  void _connect(String path, {bool reconnect = false}) {
    StreamSubscription<FileSystemEvent>? subscription;
    void disconnected() {
      if (!_roots.containsKey(path) || _roots[path] != subscription) return;
      _recovering.remove(path)?.cancel();
      _roots[path] = null;
      if (_retry?.isActive ?? false) return;
      _retry = Timer(const Duration(seconds: 10), () {
        for (final root in _roots.keys.toList()) {
          if (_roots[root] == null) _connect(root, reconnect: true);
        }
      });
    }

    try {
      subscription = _watch(path).listen(
        (event) {
          if (event.isDirectory ||
              event is FileSystemMoveEvent ||
              audioExtensions.any(event.path.toLowerCase().endsWith)) {
            changed();
          }
        },
        cancelOnError: true,
        onError: (Object _) => disconnected(),
        onDone: disconnected,
      );
      _roots[path] = subscription;
      if (reconnect) {
        // A missing drive can fail asynchronously just after listen().
        // Only rescan if the replacement stream is still live.
        _recovering[path] = Timer(const Duration(milliseconds: 500), () {
          _recovering.remove(path);
          changed();
        });
      }
    } on FileSystemException {
      disconnected();
    }
  }

  void dispose() => update(const []);
}
