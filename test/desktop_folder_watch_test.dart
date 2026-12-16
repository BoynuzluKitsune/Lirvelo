import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/library/desktop_folder_watch.dart';

void main() {
  testWidgets('roots change without duplicate subscriptions or stale scans', (
    tester,
  ) async {
    final a = StreamController<FileSystemEvent>();
    final b = StreamController<FileSystemEvent>();
    var scans = 0;
    final watch = DesktopFolderWatch(
      () => scans++,
      watch: (root) => root == 'a' ? a.stream : b.stream,
    );
    watch.update(['a']);
    watch.update(['a', 'b', 'a']);
    expect(a.hasListener && b.hasListener, isTrue);
    b.add(FileSystemCreateEvent('b/x.txt', false));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(scans, 0);
    watch.update(['b']);
    expect(a.hasListener, isFalse);
    b.add(FileSystemCreateEvent('b/x.FLAC', false));
    b.add(FileSystemCreateEvent('b/y.mp3', false));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(scans, 1);
    b.add(FileSystemCreateEvent('b/z.mp3', false));
    await tester.pump();
    watch.dispose();
    await tester.pump(const Duration(seconds: 3));
    expect(scans, 1);
    expect(b.hasListener, isFalse);
  });

  testWidgets('reconnects after errors and stops retrying removed drives', (
    tester,
  ) async {
    var attempts = 0;
    var scans = 0;
    final first = StreamController<FileSystemEvent>();
    final next = StreamController<FileSystemEvent>();
    final watcher = DesktopFolderWatch(
      () => scans++,
      watch: (_) {
        attempts++;
        if (attempts == 1) return first.stream;
        if (attempts == 2) throw const FileSystemException();
        return next.stream;
      },
    );
    watcher.update(['drive']);
    first.addError(const FileSystemException());
    await tester.pump();
    await tester.pump(const Duration(seconds: 20));
    expect(next.hasListener, isTrue);
    await tester.pump(const Duration(seconds: 3));
    expect(scans, 1);
    unawaited(next.close());
    await tester.pump();
    watcher.update([]);
    await tester.pump(const Duration(seconds: 11));
    expect(attempts, 3);
    watcher.dispose();
  });
}
