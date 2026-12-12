import 'dart:async';
import 'dart:convert';

import 'package:lirvelo/ui/components/lirvelo_toast.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/lyrics.dart' as rust_lyrics;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/library/library_tab.dart';
import 'package:lirvelo/ui/now_playing/synced_lyrics_view.dart';
import 'package:lirvelo/ui/settings/settings_tab.dart';

class _FetchCall {
  const _FetchCall({
    required this.trackId,
    required this.allowNetwork,
    required this.forceRefresh,
  });

  final int trackId;
  final bool allowNetwork;
  final bool forceRefresh;
}

class _TestableLyricsController extends LyricsController {
  _TestableLyricsController({
    this.localByTrack = const {},
    this.networkByTrack = const {},
    this.initialState,
    this.saveCompleter,
  });

  final Map<int, rust_lyrics.LyricsResult?> localByTrack;
  final Map<int, rust_lyrics.LyricsResult?> networkByTrack;
  final LyricsState? initialState;
  final Completer<void>? saveCompleter;
  final savedTrackIds = <int>[];

  final List<_FetchCall> calls = [];
  final List<int> markedInstrumentalIds = [];
  bool bulkCancelInvoked = false;

  @override
  Future<String?> resolveDbPath() async => '/tmp/test_lirvelo.sqlite3';

  @override
  Future<rust_lyrics.LyricsCoverageStats?> getCoverageStats() async => null;

  @override
  Future<void> persistCustomLyrics({
    required String dbPath,
    required int trackId,
    String? syncedLrc,
    String? plainLyrics,
    required String source,
  }) async {
    savedTrackIds.add(trackId);
    await saveCompleter?.future;
  }

  @override
  Future<rust_lyrics.LyricsResult?> fetchLyricsFromBackend({
    required String dbPath,
    required int trackId,
    required bool allowNetwork,
    required bool forceRefresh,
  }) async {
    calls.add(
      _FetchCall(
        trackId: trackId,
        allowNetwork: allowNetwork,
        forceRefresh: forceRefresh,
      ),
    );
    return allowNetwork ? networkByTrack[trackId] : localByTrack[trackId];
  }

  @override
  Future<void> markTrackInstrumentalInBackend({
    required String dbPath,
    required int trackId,
  }) async {
    markedInstrumentalIds.add(trackId);
  }

  @override
  Future<void> cancelBulkDownloadInBackend() async {
    bulkCancelInvoked = true;
  }

  @override
  LyricsState build() {
    final base = super.build();
    return initialState ?? base;
  }
}

class _BulkLyricsController extends _TestableLyricsController {
  bool consent = false;
  final streams = <StreamController<String>>[];

  @override
  bool get hasBulkOnlineConsent => consent;

  @override
  Stream<String> bulkDownloadFromBackend(String dbPath) {
    final controller = StreamController<String>.broadcast(sync: true);
    streams.add(controller);
    return controller.stream;
  }
}

class _StubLibraryController extends LibraryController {
  _StubLibraryController(this._initial);
  final LibraryState _initial;

  @override
  Future<LibraryState> build() async => _initial;

  @override
  Future<void> scan() async {}

  @override
  Future<void> requestPermission() async {}
}

class _StubPlaybackController extends PlaybackController {
  _StubPlaybackController([this._initial = const PlaybackStateData()]);
  final PlaybackStateData _initial;

  @override
  Future<PlaybackStateData> build() async => _initial;

  void selectTrack(rust.Track track) =>
      state = AsyncData(PlaybackStateData(currentTrack: track));
}

rust.Track _track({
  required int id,
  required String path,
  required String title,
  String? artist,
  String? album = 'Album A',
  int durationMs = 200000,
  String? format = 'MP3',
  int? bitrate = 320,
  int? fileSize = 5000000,
  String? coverPath,
}) => rust.Track(
  id: id,
  path: path,
  title: title,
  artist: artist,
  album: album,
  durationMs: durationMs,
  format: format,
  bitrate: bitrate,
  coverPath: coverPath,
  fileModified: 1000,
  addedAt: 1000,
  playCount: 0,
  fileSize: fileSize,
);

void main() {
  test(
    'finishing a custom lyrics save does not reload the previous track',
    () async {
      SharedPreferences.setMockInitialValues({});
      final first = _track(id: 1, path: '/song1.flac', title: 'One');
      final second = _track(id: 2, path: '/song2.flac', title: 'Two');
      final playback = _StubPlaybackController(
        PlaybackStateData(currentTrack: first),
      );
      final save = Completer<void>();
      final lyrics = _TestableLyricsController(
        saveCompleter: save,
        localByTrack: const {
          2: rust_lyrics.LyricsResult(
            trackId: 2,
            lines: [],
            plainText: 'Lyrics for Two',
            isSynced: false,
            isInstrumental: false,
            source: 'manual',
          ),
        },
      );
      final container = ProviderContainer(
        overrides: [
          playbackControllerProvider.overrideWith(() => playback),
          lyricsControllerProvider.overrideWith(() => lyrics),
        ],
      );
      addTearDown(container.dispose);
      await container.read(playbackControllerProvider.future);
      container.read(lyricsControllerProvider);
      await Future<void>.delayed(Duration.zero);

      final pending = lyrics.applyCustomLyrics(
        trackId: 1,
        plainLyrics: 'Edited',
        source: 'manual',
      );
      await Future<void>.delayed(Duration.zero);
      expect(lyrics.savedTrackIds, [1]);
      playback.selectTrack(second);
      await Future<void>.delayed(Duration.zero);
      final fetches = lyrics.calls.length;
      save.complete();
      await pending;
      expect(lyrics.calls.length, fetches);
      final current = container.read(lyricsControllerProvider);
      expect(current.trackId, 2);
      expect(current.lyrics?.plainText, 'Lyrics for Two');
    },
  );

  test(
    'bulk consent, duplicate start, and cancel/restart generations',
    () async {
      SharedPreferences.setMockInitialValues({});
      final controller = _BulkLyricsController();
      final container = ProviderContainer(
        overrides: [
          playbackControllerProvider.overrideWith(_StubPlaybackController.new),
          lyricsControllerProvider.overrideWith(() => controller),
        ],
      );
      addTearDown(() {
        container.dispose();
        for (final stream in controller.streams) {
          unawaited(stream.close());
        }
      });
      container.read(lyricsControllerProvider);
      LyricsState state() => container.read(lyricsControllerProvider);
      String event(
        int count, {
        bool finished = false,
        bool cancelled = false,
      }) => jsonEncode({
        'total': 10,
        'processed': count,
        'success_synced': count,
        'finished': finished,
        'cancelled': cancelled,
      });

      await controller.startBulkDownload();
      expect(controller.streams, isEmpty);
      controller.consent = true;
      final start = controller.startBulkDownload();
      await controller.startBulkDownload();
      await start;
      expect(controller.streams, hasLength(1));
      final old = controller.streams.single;
      await controller.cancelBulkDownload();
      expect(controller.bulkCancelInvoked, isFalse);
      old.add(event(0));
      await Future<void>.delayed(Duration.zero);
      expect(controller.bulkCancelInvoked, isTrue);
      expect(state().isBulkDownloading, isTrue);
      old.add(event(3, finished: true, cancelled: true));
      expect(state().bulkSynced, 3);
      expect(state().bulkWasCancelled, isTrue);

      await controller.startBulkDownload();
      expect(controller.streams, hasLength(2));
      final current = controller.streams.last;
      current.add(event(1));
      old.add(event(9, finished: true));
      expect(state().isBulkDownloading, isTrue);
      expect(state().bulkProcessed, 1);
      current.add(event(10, finished: true));
      expect(state().isBulkDownloading, isFalse);
      expect(state().bulkProcessed, 10);
    },
  );

  TestWidgetsFlutterBinding.ensureInitialized();

  group('LyricsController 1.5s debounce & bulk cancel', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets(
      'rapid track skips load local at 0ms and only fire online after 1.5s on final track',
      (tester) async {
        final remoteTrack3 = rust_lyrics.LyricsResult(
          trackId: 3,
          lines: const [
            rust_lyrics.LyricLine(timeMs: 1000, text: 'Line 1'),
            rust_lyrics.LyricLine(timeMs: 5000, text: 'Line 2'),
            rust_lyrics.LyricLine(timeMs: 9000, text: 'Line 3'),
          ],
          plainText: null,
          isSynced: true,
          isInstrumental: false,
          source: 'qq_music',
        );

        final fakeCtrl = _TestableLyricsController(
          networkByTrack: {3: remoteTrack3},
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              playbackControllerProvider.overrideWith(
                () => _StubPlaybackController(),
              ),
              lyricsControllerProvider.overrideWith(() => fakeCtrl),
            ],
            child: const MaterialApp(home: SizedBox.shrink()),
          ),
        );

        final container = ProviderScope.containerOf(
          tester.element(find.byType(SizedBox)),
        );
        await container
            .read(appSettingsProvider.notifier)
            .setAutoFetchLyrics(true);
        final notifier = container.read(lyricsControllerProvider.notifier);

        // Rapidly skip tracks 1 -> 2 -> 3 within 800ms total
        await notifier.loadLyrics(1);
        await tester.pump(const Duration(milliseconds: 400));
        await notifier.loadLyrics(2);
        await tester.pump(const Duration(milliseconds: 400));
        await notifier.loadLyrics(3);

        // At 0ms on track 3: 3 local calls fired, 0 network calls fired!
        final networkCallsBefore = fakeCtrl.calls
            .where((c) => c.allowNetwork)
            .toList();
        expect(networkCallsBefore, isEmpty);
        expect(
          fakeCtrl.calls
              .where((c) => !c.allowNetwork)
              .map((c) => c.trackId)
              .toList(),
          [1, 2, 3],
        );

        // Still before 1.5s (1.4s elapsed): still 0 network calls
        await tester.pump(const Duration(milliseconds: 1400));
        expect(fakeCtrl.calls.where((c) => c.allowNetwork), isEmpty);

        // Cross 1.5s boundary: ONLY track 3 triggers online fetch
        await tester.pump(const Duration(milliseconds: 200));
        final networkCallsAfter = fakeCtrl.calls
            .where((c) => c.allowNetwork)
            .toList();
        expect(networkCallsAfter.length, 1);
        expect(networkCallsAfter.single.trackId, 3);
        expect(
          container.read(lyricsControllerProvider).lyrics?.source,
          'qq_music',
        );
      },
    );

    testWidgets(
      'local cache hit resolves immediately at 0ms with zero network requests',
      (tester) async {
        final localHit = rust_lyrics.LyricsResult(
          trackId: 10,
          lines: const [rust_lyrics.LyricLine(timeMs: 1000, text: 'Cached')],
          plainText: null,
          isSynced: true,
          isInstrumental: false,
          source: 'sidecar',
        );
        final fakeCtrl = _TestableLyricsController(
          localByTrack: {10: localHit},
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              playbackControllerProvider.overrideWith(
                () => _StubPlaybackController(),
              ),
              lyricsControllerProvider.overrideWith(() => fakeCtrl),
            ],
            child: const MaterialApp(home: SizedBox.shrink()),
          ),
        );

        final container = ProviderScope.containerOf(
          tester.element(find.byType(SizedBox)),
        );
        await container.read(lyricsControllerProvider.notifier).loadLyrics(10);
        await tester.pump(const Duration(seconds: 2));

        expect(fakeCtrl.calls.length, 1);
        expect(fakeCtrl.calls.single.allowNetwork, isFalse);
        expect(
          container.read(lyricsControllerProvider).lyrics?.source,
          'sidecar',
        );
      },
    );

    testWidgets(
      'cancelBulkDownload invokes Rust cancel flag and stops downloading state',
      (tester) async {
        final fakeCtrl = _TestableLyricsController(
          initialState: const LyricsState(
            isBulkDownloading: true,
            bulkTotal: 100,
            bulkProcessed: 12,
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              playbackControllerProvider.overrideWith(
                () => _StubPlaybackController(),
              ),
              lyricsControllerProvider.overrideWith(() => fakeCtrl),
            ],
            child: const MaterialApp(home: SizedBox.shrink()),
          ),
        );

        final container = ProviderScope.containerOf(
          tester.element(find.byType(SizedBox)),
        );
        expect(
          container.read(lyricsControllerProvider).isBulkDownloading,
          isTrue,
        );

        await container
            .read(lyricsControllerProvider.notifier)
            .cancelBulkDownload();

        expect(fakeCtrl.bulkCancelInvoked, isTrue);
        expect(
          container.read(lyricsControllerProvider).isBulkDownloading,
          isFalse,
        );
      },
    );
  });

  group('SyncedLyricsView 1-tap Mark as Instrumental', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({'app_language_code': 'en'});
    });

    testWidgets(
      'tapping Mark as Instrumental in empty state marks track and switches to instrumental view',
      (tester) async {
        final track = _track(
          id: 42,
          path: '/music/ambient.flac',
          title: 'Ambient Drift',
          artist: 'Brian Eno',
          format: 'FLAC',
        );
        final fakeLyrics = _TestableLyricsController(
          initialState: const LyricsState(trackId: 42),
        );
        final theme = LirveloThemePalette.wada255.tokens.toThemeDataFor(
          Brightness.dark,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              playbackControllerProvider.overrideWith(
                () => _StubPlaybackController(
                  PlaybackStateData(
                    currentTrack: track,
                    queue: [track],
                    currentIndex: 0,
                  ),
                ),
              ),
              lyricsControllerProvider.overrideWith(() => fakeLyrics),
            ],
            child: MaterialApp(
              builder: (_, child) => LirveloToast(child: child!),
              theme: theme,
              home: const Scaffold(body: SyncedLyricsView()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final markBtn = find.byKey(const Key('lyrics_mark_instrumental_btn'));
        expect(markBtn, findsOneWidget);

        await tester.tap(markBtn);
        await tester.pumpAndSettle();

        expect(fakeLyrics.markedInstrumentalIds, [42]);
        expect(
          find.byKey(const Key('lyrics_instrumental_view')),
          findsOneWidget,
        );
        expect(find.text('Track marked as instrumental'), findsOneWidget);
      },
    );
  });

  group('2-tier non-destructive duplicate track deduplication', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({'app_language_code': 'en'});
    });

    test('Tier 1 tagged & Tier 2 untagged deterministically keep highest quality copy', () {
      final mp3 = _track(
        id: 1,
        path: '/music/song.mp3',
        title: 'Çağrı',
        artist: 'Duman',
        durationMs: 200000,
        format: 'MP3',
        bitrate: 320,
        fileSize: 8000000,
        coverPath: '/covers/1.jpg',
      );
      final flac = _track(
        id: 2,
        path: '/music/lossless/song.flac',
        title: 'cagri',
        artist: 'DUMAN',
        durationMs: 201800, // within +/- 2s
        format: 'FLAC',
        bitrate: 950,
        fileSize: 28000000,
      );
      final untaggedDirty = _track(
        id: 3,
        path: '/downloads/jam (1).wav',
        title: 'jam (1)',
        artist: null,
        durationMs: 145200,
        format: 'WAV',
        fileSize: 15000000,
      );
      final untaggedClean = _track(
        id: 4,
        path: '/music/jam.wav',
        title: 'jam',
        artist: 'Unknown Artist',
        durationMs: 145900, // same 145s bucket
        format: 'WAV',
        fileSize: 15000000,
      );

      final deduped = deduplicateTracks([
        mp3,
        flac,
        untaggedDirty,
        untaggedClean,
      ]);
      expect(deduped.map((t) => t.id).toList(), [2, 4]);
    });

    testWidgets(
      'LibraryTab hides duplicates in Tracks while Files tab keeps all real files untouched',
      (tester) async {
        final mp3Dup = _track(
          id: 1,
          path: '/music/FolderA/Echoes.mp3',
          title: 'Echoes',
          artist: 'Studio Band',
          album: 'MP3 Edition',
          durationMs: 210000,
          format: 'MP3',
          bitrate: 320,
          fileSize: 7000000,
        );
        final flacBest = _track(
          id: 2,
          path: '/music/FolderA/Echoes.flac',
          title: 'Echoes',
          artist: 'Studio Band',
          album: 'FLAC Master',
          durationMs: 210500,
          format: 'FLAC',
          bitrate: 1000,
          fileSize: 29000000,
        );

        final theme = LirveloThemePalette.wada255.tokens.toThemeDataFor(
          Brightness.dark,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(
                () => _StubLibraryController(
                  LibraryState(
                    tracks: [mp3Dup, flacBest],
                    albums: const ['MP3 Edition', 'FLAC Master'],
                    artists: const ['Studio Band'],
                    permission: 'granted',
                  ),
                ),
              ),
              playbackControllerProvider.overrideWith(
                () => _StubPlaybackController(),
              ),
              lyricsControllerProvider.overrideWith(
                () => _TestableLyricsController(),
              ),
            ],
            child: MaterialApp(
              theme: theme,
              home: const Scaffold(body: LibraryTab()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Default hideDuplicates == true: header & Tracks tab show 1 deduplicated track
        expect(find.text('1 track'), findsOneWidget);
        expect(find.text('Echoes'), findsOneWidget);

        // Albums tab keeps only the winning FLAC copy's album ('FLAC Master'), hiding 'MP3 Edition'
        await tester.tap(find.text('Albums'));
        await tester.pumpAndSettle();
        expect(find.text('FLAC Master'), findsOneWidget);
        expect(find.text('MP3 Edition'), findsNothing);

        // Files tab keeps BOTH real files in FolderA untouched!
        await tester.tap(find.text('Files'));
        await tester.pumpAndSettle();

        expect(find.text('FolderA'), findsOneWidget);
        expect(find.textContaining('2 tracks'), findsOneWidget);
      },
    );

    testWidgets(
      'SettingsTab displays Hide Duplicate Tracks switch and hidden duplicate count badge',
      (tester) async {
        final dup1 = _track(
          id: 1,
          path: '/music/a.mp3',
          title: 'Midnight',
          artist: 'Lirvelo',
          format: 'MP3',
          fileSize: 5000000,
        );
        final dup2 = _track(
          id: 2,
          path: '/music/a.flac',
          title: 'Midnight',
          artist: 'Lirvelo',
          format: 'FLAC',
          fileSize: 25000000,
        );

        final theme = LirveloThemePalette.wada255.tokens.toThemeDataFor(
          Brightness.dark,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(
                () => _StubLibraryController(
                  LibraryState(tracks: [dup1, dup2], permission: 'granted'),
                ),
              ),
              playbackControllerProvider.overrideWith(
                () => _StubPlaybackController(),
              ),
              lyricsControllerProvider.overrideWith(
                () => _TestableLyricsController(),
              ),
            ],
            child: MaterialApp(
              theme: theme,
              home: const Scaffold(body: SettingsTab()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Navigate to Library & Scanning sub-screen
        await tester.tap(find.byKey(const Key('settings_hub_library')));
        await tester.pumpAndSettle();

        final hideDupSwitch = find.byKey(
          const Key('settings_hide_duplicates_switch'),
        );
        await tester.scrollUntilVisible(
          hideDupSwitch,
          300,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();

        expect(hideDupSwitch, findsOneWidget);
        expect(
          find.byKey(const Key('settings_hidden_duplicates_badge')),
          findsOneWidget,
        );
        expect(find.text('1 duplicate copy hidden'), findsOneWidget);
      },
    );

    test('AppStrings localizes QQ Music and manual_instrumental labels', () {
      const en = AppStrings(AppLanguage.en);
      const tr = AppStrings(AppLanguage.tr);
      expect(en.lyricsSourceLabel('qq_music'), 'QQ Music');
      expect(tr.lyricsSourceLabel('qq_music'), 'QQ Music');
      expect(en.lyricsSourceLabel('manual_instrumental'), 'Manual');
      expect(tr.lyricsSourceLabel('manual_instrumental'), 'Manuel');
    });
  });
}
