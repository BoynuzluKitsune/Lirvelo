import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:shared_preferences/shared_preferences.dart';

class _FakeLibraryController extends LibraryController {
  _FakeLibraryController({
    this.permissionToReturn = 'granted',
    this.queryAudioHandler,
    this.scanPathsHandler,
    this.loadFromDatabaseHandler,
    this.availableCountToReturn = 1,
  });

  String permissionToReturn;
  Future<Map<Object?, Object?>> Function()? queryAudioHandler;
  Stream<String> Function(List<rust.MediaPath>, List<rust.ScanVolume>)?
  scanPathsHandler;
  Future<LibraryState> Function(LibraryState current)? loadFromDatabaseHandler;
  int availableCountToReturn;
  bool commitSuccess = true;
  final List<String> committedScanIds = [];
  final List<String> discardedScanIds = [];

  @override
  Future<void> ensureDatabase() async {}

  @override
  Future<int> countAvailableTracks() async => availableCountToReturn;

  @override
  Future<bool> invokeCommitScan(String scanId) async {
    committedScanIds.add(scanId);
    return commitSuccess;
  }

  @override
  Future<void> invokeDiscardScan(String scanId) async {
    discardedScanIds.add(scanId);
  }

  @override
  Future<String> fetchPermissionStatus() async => permissionToReturn;

  @override
  Future<String> invokeRequestAudioPermission() async => permissionToReturn;

  @override
  Future<Map<Object?, Object?>> invokeQueryAudio() async {
    if (queryAudioHandler != null) return queryAudioHandler!();
    return const {};
  }

  @override
  Stream<String> invokeScanPaths({
    required String dbPath,
    required String cacheDir,
    required List<rust.MediaPath> paths,
    required List<rust.ScanVolume> volumes,
  }) {
    if (scanPathsHandler != null) return scanPathsHandler!(paths, volumes);
    return const Stream.empty();
  }

  @override
  Future<LibraryState> loadFromDatabase(LibraryState current) async {
    if (loadFromDatabaseHandler != null) {
      return loadFromDatabaseHandler!(current);
    }
    return current;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('LibraryController scan error visibility & lock reset', () {
    test('resets _scanInFlight and exposes error on PlatformException(permission_denied)', () async {
      final fake = _FakeLibraryController(
        permissionToReturn: 'granted',
        queryAudioHandler: () async => throw PlatformException(
          code: 'permission_denied',
          message: 'READ_MEDIA_AUDIO is not granted',
        ),
      );
      final container = ProviderContainer(
        overrides: [libraryProvider.overrideWith(() => fake)],
      );
      addTearDown(container.dispose);

      await container.read(libraryProvider.future);
      await container.read(libraryProvider.notifier).scan();

      final state = container.read(libraryProvider).value!;
      expect(fake.isScanInFlight, isFalse);
      expect(state.scanning, isFalse);
      expect(state.permission, 'denied');
      expect(state.error, contains('READ_MEDIA_AUDIO'));

      container.read(libraryProvider.notifier).clearError();
      expect(container.read(libraryProvider).value!.error, isNull);
    });

    test('failed snapshot persistence reaches the scan state', () async {
      final fake = _FakeLibraryController(
        queryAudioHandler: () async => {
          'files': [{'path': '/music/a.flac', 'fileModified': 1}],
          'volumes': [{'scope': '/music', 'completed': true}],
          'permissionGranted': true,
          'scanId': 'failed-write',
        },
        scanPathsHandler: (_, _) => Stream.value(jsonEncode({
          'processed': 1, 'total': 1, 'indexed': 1, 'finished': true,
        })),
      )..commitSuccess = false;
      final container = ProviderContainer(
        overrides: [libraryProvider.overrideWith(() => fake)],
      );
      addTearDown(container.dispose);
      await container.read(libraryProvider.future);
      await fake.scan();
      expect(fake.committedScanIds, ['failed-write']);
      expect(container.read(libraryProvider).value!.error, isNotNull);
    });

    test(
      'resets _scanInFlight and surfaces Rust stream errors cleanly',
      () async {
        final fake = _FakeLibraryController(
          permissionToReturn: 'granted',
          queryAudioHandler: () async => {
            'files': [
              {'path': '/storage/emulated/0/Music/a.flac', 'fileModified': 100},
            ],
            'permissionGranted': true,
            'volumes': [{'scope':'/storage/emulated/0','completed':true}],
          },
          scanPathsHandler: (_, _) =>
              Stream.error(StateError('SQLite disk I/O error')),
        );
        final container = ProviderContainer(
          overrides: [libraryProvider.overrideWith(() => fake)],
        );
        addTearDown(container.dispose);

        await container.read(libraryProvider.future);
        await container.read(libraryProvider.notifier).scan();

        final state = container.read(libraryProvider).value!;
        expect(fake.isScanInFlight, isFalse);
        expect(state.scanning, isFalse);
        expect(state.error, contains('SQLite disk I/O error'));
      },
    );

    test(
      'surfaces helpful message when device returns zero audio files',
      () async {
        final fake = _FakeLibraryController(
          permissionToReturn: 'granted',
          queryAudioHandler: () async => const {'files': [], 'volumes': [], 'permissionGranted':true},
          scanPathsHandler: (_, _) => fail('Invalid snapshot reached Rust'),
        );
        final container = ProviderContainer(
          overrides: [libraryProvider.overrideWith(() => fake)],
        );
        addTearDown(container.dispose);

        await container.read(libraryProvider.future);
        await container.read(libraryProvider.notifier).scan();

        final state = container.read(libraryProvider).value!;
        expect(fake.isScanInFlight, isFalse);
        expect(state.scanning, isFalse);
        expect(state.error, isNotNull);
      },
    );

    test('streams live scanned_count / total_count / found_count progress before finish', () async {
      final progressStream = StreamController<String>();
      final fake = _FakeLibraryController(
        permissionToReturn: 'granted',
        queryAudioHandler: () async => {
          'files': List.generate(
            420,
            (i) => {
              'path': '/storage/emulated/0/Music/track_$i.flac',
              'fileModified': 1000 + i,
            },
          ),
          'volumes': [
            {'scope': '/storage/emulated/0', 'completed': true},
            {'scope': '/storage/ABCD-1234', 'completed': false},
          ],
          'permissionGranted': true,
        },
        scanPathsHandler: (_, volumes) {
          expect(volumes.map((v) => (v.scope, v.completed)), [
            ('/storage/emulated/0', true),
            ('/storage/ABCD-1234', false),
          ]);
          return progressStream.stream;
        },
      );

      final container = ProviderContainer(
        overrides: [libraryProvider.overrideWith(() => fake)],
      );
      addTearDown(container.dispose);

      await container.read(libraryProvider.future);
      final observed = <(bool, int, int, int)>[];
      container.listen(libraryProvider, (_, next) {
        final v = next.value;
        if (v != null) {
          observed.add((v.scanning, v.processed, v.total, v.found));
        }
      });

      final scanFuture = container.read(libraryProvider.notifier).scan();
      await Future<void>.delayed(Duration.zero);

      // Immediately after queryAudio resolves, total must already be 420 (not stuck at 0).
      expect(container.read(libraryProvider).value!.scanning, isTrue);
      expect(container.read(libraryProvider).value!.total, 420);

      progressStream.add(
        jsonEncode({
          'processed': 148,
          'total': 420,
          'scanned_count': 148,
          'total_count': 420,
          'found_count': 145,
          'indexed': 148,
          'skipped': 0,
          'unreadable': 3,
          'finished': false,
        }),
      );
      await Future<void>.delayed(Duration.zero);

      final mid = container.read(libraryProvider).value!;
      expect(mid.scanning, isTrue);
      expect(mid.processed, 148);
      expect(mid.total, 420);
      expect(mid.found, 145);

      progressStream.add(
        jsonEncode({
          'processed': 420,
          'total': 420,
          'scanned_count': 420,
          'total_count': 420,
          'found_count': 417,
          'indexed': 420,
          'skipped': 0,
          'unreadable': 3,
          'finished': true,
        }),
      );
      await progressStream.close();
      await scanFuture;

      final done = container.read(libraryProvider).value!;
      expect(done.scanning, isFalse);
      expect(done.processed, 420);
      expect(done.total, 420);
      expect(done.found, 417);
      expect(observed.any((e) => e.$1 && e.$2 == 148 && e.$3 == 420), isTrue);
    });
  });

  group('Phase A v1.6.0 scan integrity & race fixes', () {
    rust.Track fakeTrack(int id, String title) => rust.Track(
      id: id,
      path: '/storage/emulated/0/Music/$title.flac',
      title: title,
      fileModified: 100,
      addedAt: 100,
      playCount: 0,
    );

    test(
      'empty search + incrementalNoop preserves available tracks and never calls scanPaths',
      () async {
        var scanPathsCalled = false;
        final fake = _FakeLibraryController(
          availableCountToReturn: 5,
          queryAudioHandler: () async => {
            'files': const [],
            'volumes': const [
              {'scope': '/storage/emulated/0', 'completed': true},
            ],
            'permissionGranted': true,
            'incrementalNoop': true,
            'scanId': 'noop-scan-1',
          },
          scanPathsHandler: (_, _) {
            scanPathsCalled = true;
            return const Stream.empty();
          },
        );
        final container = ProviderContainer(
          overrides: [libraryProvider.overrideWith(() => fake)],
        );
        addTearDown(container.dispose);

        await container.read(libraryProvider.future);
        // Empty search leaves state.tracks empty even though DB has 5 available tracks.
        await container.read(libraryProvider.notifier).search('zzzz_no_match');
        expect(container.read(libraryProvider).value!.tracks, isEmpty);

        await container.read(libraryProvider.notifier).scan();

        final done = container.read(libraryProvider).value!;
        expect(done.scanning, isFalse);
        expect(done.error, isNull);
        expect(scanPathsCalled, isFalse);
        expect(fake.committedScanIds, ['noop-scan-1']);
        expect(fake.discardedScanIds, isEmpty);
      },
    );

    test(
      'DB with 0 available tracks forces full scan instead of incrementalNoop empty list',
      () async {
        var queryCalls = 0;
        List<rust.MediaPath> scannedPaths = const [];
        final fake = _FakeLibraryController(
          availableCountToReturn: 0,
          queryAudioHandler: () async {
            queryCalls++;
            if (queryCalls == 1) {
              return {
                'files': const [],
                'volumes': const [],
                'permissionGranted': true,
                'incrementalNoop': true,
                'scanId': 'noop-stale-1',
              };
            }
            return {
              'files': [
                {
                  'path': '/storage/emulated/0/Music/recovered.flac',
                  'fileModified': 200,
                },
              ],
              'volumes': const [
                {'scope': '/storage/emulated/0', 'completed': true},
              ],
              'permissionGranted': true,
              'incrementalNoop': false,
              'scanId': 'full-scan-2',
            };
          },
          scanPathsHandler: (paths, _) {
            scannedPaths = paths;
            return Stream.value(
              jsonEncode({
                'processed': 1,
                'total': 1,
                'indexed': 1,
                'skipped': 0,
                'unreadable': 0,
                'finished': true,
              }),
            );
          },
        );
        final container = ProviderContainer(
          overrides: [libraryProvider.overrideWith(() => fake)],
        );
        addTearDown(container.dispose);

        await container.read(libraryProvider.future);
        await container.read(libraryProvider.notifier).scan();

        expect(queryCalls, 2);
        expect(scannedPaths.map((e) => e.path).toList(), [
          '/storage/emulated/0/Music/recovered.flac',
        ]);
        expect(fake.discardedScanIds, ['noop-stale-1']);
        expect(fake.committedScanIds, ['full-scan-2']);
      },
    );

    test(
      'errored, unfinished, or disposed scan calls discardScan and never commitScan',
      () async {
        // 1. Stream error -> discardScan
        final errFake = _FakeLibraryController(
          queryAudioHandler: () async => {
            'files': [
              {'path': '/storage/emulated/0/Music/a.flac', 'fileModified': 100},
            ],
            'volumes': const [{'scope':'/storage/emulated/0','completed':true}],
            'permissionGranted': true,
            'scanId': 'err-scan',
          },
          scanPathsHandler: (_, _) => Stream.error(StateError('boom')),
        );
        final c1 = ProviderContainer(
          overrides: [libraryProvider.overrideWith(() => errFake)],
        );
        addTearDown(c1.dispose);
        await c1.read(libraryProvider.future);
        await c1.read(libraryProvider.notifier).scan();
        expect(errFake.committedScanIds, isEmpty);
        expect(errFake.discardedScanIds, ['err-scan']);

        // 2. Stream ends without finished == true -> discardScan
        final unfinishedFake = _FakeLibraryController(
          queryAudioHandler: () async => {
            'files': [
              {'path': '/storage/emulated/0/Music/a.flac', 'fileModified': 100},
            ],
            'volumes': const [{'scope':'/storage/emulated/0','completed':true}],
            'permissionGranted': true,
            'scanId': 'unfinished-scan',
          },
          scanPathsHandler: (_, _) => Stream.value(
            jsonEncode({
              'processed': 1,
              'total': 1,
              'indexed': 1,
              'finished': false,
            }),
          ),
        );
        final c2 = ProviderContainer(
          overrides: [libraryProvider.overrideWith(() => unfinishedFake)],
        );
        addTearDown(c2.dispose);
        await c2.read(libraryProvider.future);
        await c2.read(libraryProvider.notifier).scan();
        expect(unfinishedFake.committedScanIds, isEmpty);
        expect(unfinishedFake.discardedScanIds, ['unfinished-scan']);

        // 3. Disposed mid-scan -> discardScan
        final gate = StreamController<String>();
        final disposeFake = _FakeLibraryController(
          queryAudioHandler: () async => {
            'files': [
              {'path': '/storage/emulated/0/Music/a.flac', 'fileModified': 100},
            ],
            'volumes': const [{'scope':'/storage/emulated/0','completed':true}],
            'permissionGranted': true,
            'scanId': 'dispose-scan',
          },
          scanPathsHandler: (_, _) => gate.stream,
        );
        final c3 = ProviderContainer(
          overrides: [libraryProvider.overrideWith(() => disposeFake)],
        );
        await c3.read(libraryProvider.future);
        final scanFuture = c3.read(libraryProvider.notifier).scan();
        await Future<void>.delayed(Duration.zero);
        c3.dispose();
        await gate.close();
        await scanFuture;
        expect(disposeFake.committedScanIds, isEmpty);
        expect(disposeFake.discardedScanIds, contains('dispose-scan'));
      },
    );

    test(
      'search completing during post-scan DB reload preserves newer search results',
      () async {
        final reloadGate = Completer<void>();
        var scanReloadStarted = false;
        final fake = _FakeLibraryController(
          queryAudioHandler: () async => {
            'files': [
              {'path': '/storage/emulated/0/Music/a.flac', 'fileModified': 100},
            ],
            'volumes': const [
              {'scope': '/storage/emulated/0', 'completed': true},
            ],
            'permissionGranted': true,
            'scanId': 'race-scan',
          },
          scanPathsHandler: (_, _) => Stream.value(
            jsonEncode({
              'processed': 1,
              'total': 1,
              'indexed': 1,
              'finished': true,
            }),
          ),
          loadFromDatabaseHandler: (current) async {
            if (current.query == 'jazz') {
              return current.copyWith(tracks: [fakeTrack(99, 'Jazz Track')]);
            }
            if (current.scanDurationMs > 0 || scanReloadStarted) {
              scanReloadStarted = true;
              await reloadGate.future;
              return current.copyWith(tracks: [fakeTrack(1, 'Stale Full List')]);
            }
            return current;
          },
        );
        final container = ProviderContainer(
          overrides: [libraryProvider.overrideWith(() => fake)],
        );
        addTearDown(container.dispose);

        await container.read(libraryProvider.future);
        final scanFuture = container.read(libraryProvider.notifier).scan();
        await Future<void>.delayed(const Duration(milliseconds: 10));

        // User searches while post-scan DB reload is in flight.
        await container.read(libraryProvider.notifier).search('jazz');
        expect(
          container.read(libraryProvider).value!.tracks.map((t) => t.title),
          ['Jazz Track'],
        );

        reloadGate.complete();
        await scanFuture;

        final finalState = container.read(libraryProvider).value!;
        expect(finalState.scanning, isFalse);
        expect(finalState.query, 'jazz');
        expect(finalState.tracks.map((t) => t.title).toList(), ['Jazz Track']);
      },
    );
  });
}
