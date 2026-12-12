import 'package:lirvelo/ui/components/lirvelo_toast.dart';

import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/library/playlist_sort_mode.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/playback_session.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/add_to_playlist_sheet.dart';
import 'package:lirvelo/ui/navigation/main_navigation_shell.dart';
import 'package:lirvelo/ui/now_playing/now_playing_screen.dart';
import 'package:lirvelo/library/library_refresh.dart';

rust.Track _track(
  int id,
  String title, {
  String artist = 'Artist A',
  String album = 'Album A',
  int durationMs = 180000,
  int addedAt = 1000,
}) => rust.Track(
  id: id,
  path: '/music/track_$id.flac',
  title: title,
  artist: artist,
  album: album,
  durationMs: durationMs,
  format: 'FLAC',
  fileModified: 1000,
  addedAt: addedAt,
  playCount: 0,
);

class _FakeBackend extends PlaybackBackend {
  final _ctrl = StreamController<PlaybackStateData>.broadcast();
  PlaybackStateData _state = const PlaybackStateData();

  int? lastInitialIndex;
  Duration? lastInitialPosition;
  bool? lastPlayImmediately;
  bool? lastShuffle;
  bool? lastPreserveOrderWhenShuffled;
  bool? lastAutoContinue;
  RepeatMode? lastRepeatMode;

  @override
  PlaybackStateData get currentState => _state;

  @override
  Stream<PlaybackStateData> get playbackStateStream => _ctrl.stream;

  @override
  Future<void> setQueue(
    List<rust.Track> tracks, {
    int initialIndex = 0,
    Duration initialPosition = Duration.zero,
    bool playImmediately = true,
    bool? shuffle,
    bool pickRandomStart = false,
    bool preserveOrderWhenShuffled = false,
  }) async {
    lastInitialIndex = initialIndex;
    lastInitialPosition = initialPosition;
    lastPlayImmediately = playImmediately;
    lastShuffle = shuffle;
    lastPreserveOrderWhenShuffled = preserveOrderWhenShuffled;
    _state = _state.copyWith(
      queue: tracks,
      currentIndex: initialIndex,
      currentTrack: tracks.isNotEmpty ? tracks[initialIndex] : null,
      position: initialPosition,
      isPlaying: playImmediately,
      isShuffleEnabled: shuffle ?? _state.isShuffleEnabled,
    );
    _ctrl.add(_state);
  }

  @override
  Future<void> play() async {
    _state = _state.copyWith(isPlaying: true);
    _ctrl.add(_state);
  }

  @override
  Future<void> pause() async {
    _state = _state.copyWith(isPlaying: false);
    _ctrl.add(_state);
  }

  @override
  Future<void> seek(Duration position) async {
    _state = _state.copyWith(position: position);
    _ctrl.add(_state);
  }

  @override
  Future<void> next() async {}

  @override
  Future<void> previous() async {}

  @override
  Future<void> jumpToIndex(int index) async {}

  @override
  Future<void> playNext(rust.Track track) async {}

  @override
  Future<void> addToQueue(rust.Track track) async {}

  @override
  Future<void> addAllToQueue(List<rust.Track> tracks) async {}

  @override
  Future<void> reorderQueue(int oldIndex, int newIndex) async {}

  @override
  Future<void> removeFromQueue(int index) async {}

  @override
  Future<void> setShuffleMode(bool enabled) async {
    _state = _state.copyWith(isShuffleEnabled: enabled);
    _ctrl.add(_state);
  }

  @override
  Future<void> setRepeatMode(RepeatMode mode) async {
    lastRepeatMode = mode;
    _state = _state.copyWith(repeatMode: mode);
    _ctrl.add(_state);
  }

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setMuted(bool muted) async {}

  @override
  Future<void> setReplayGainMultiplier(double multiplier) async {}

  @override
  Future<void> setPlaybackSpeed(double speed) async {}

  @override
  void setAudioBehavior({
    bool? pauseOnNoisy,
    bool? duckOnInterruption,
    bool? autoContinue,
  }) {
    if (autoContinue != null) {
      lastAutoContinue = autoContinue;
    }
  }

  @override
  void setAutoContinueTrackFetcher(
    Future<List<rust.Track>> Function(Set<int> excludeIds)? fetcher,
  ) {}

  @override
  void clearError() {}

  @override
  Future<void> dispose() async {
    await _ctrl.close();
  }
}

class _SessionRestorePlaybackController extends PlaybackController {
  _SessionRestorePlaybackController({
    required this.backend,
    required this.savedState,
    required this.resolvedTracks,
  });

  final _FakeBackend backend;
  final rust.SavedPlaybackState? savedState;
  final List<rust.Track> resolvedTracks;

  @override
  Future<String> resolveDatabasePath() async => ':memory:';

  @override
  Future<PlaybackBackend> createBackend(String dbPath) async => backend;

  @override
  Future<rust.SavedPlaybackState?> loadSavedSessionFromStore(
    String dbPath,
  ) async => savedState;

  @override
  Future<List<rust.Track>> resolveSessionTracks(
    String dbPath,
    List<int> ids,
  ) async => resolvedTracks;

  @override
  Future<PlaybackSession?> readSessionSnapshot() async => null;

  @override
  Future<void> writeSessionSnapshot(PlaybackSession session) async {}
}

class _GestureSpyPlaybackController extends PlaybackController {
  _GestureSpyPlaybackController(this._initial);

  final PlaybackStateData _initial;
  int nextCount = 0;
  int prevCount = 0;

  @override
  Future<PlaybackStateData> build() async => _initial;

  @override
  Future<void> next() async {
    nextCount++;
  }

  @override
  Future<void> previous() async {
    prevCount++;
  }
}

class _StubLibraryController extends LibraryController {
  _StubLibraryController(this._initial);
  final LibraryState _initial;

  @override
  Future<LibraryState> build() async => _initial;

  @override
  Future<void> scan() async {}
}

class _NoopLyricsController extends LyricsController {
  @override
  LyricsState build() => const LyricsState();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PlaylistSortMode & PlaylistSortPrefs', () {
    test(
      'sorts accurately across all modes and persists per playlist',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();

        final custom = [
          _track(1, 'Zebra', artist: 'Bora', durationMs: 240000, addedAt: 200),
          _track(2, 'Alpha', artist: 'Deniz', durationMs: 120000, addedAt: 500),
          _track(3, 'Mid', artist: 'Ada', durationMs: 180000, addedAt: 100),
        ];

        expect(
          sortPlaylistTracks(
            custom,
            PlaylistSortMode.custom,
          ).map((t) => t.id.toInt()).toList(),
          [1, 2, 3],
        );
        expect(
          sortPlaylistTracks(
            custom,
            PlaylistSortMode.titleAsc,
          ).map((t) => t.id.toInt()).toList(),
          [2, 3, 1],
        );
        expect(
          sortPlaylistTracks(
            custom,
            PlaylistSortMode.titleDesc,
          ).map((t) => t.id.toInt()).toList(),
          [1, 3, 2],
        );
        expect(
          sortPlaylistTracks(
            custom,
            PlaylistSortMode.artistAsc,
          ).map((t) => t.id.toInt()).toList(),
          [3, 1, 2],
        );
        expect(
          sortPlaylistTracks(
            custom,
            PlaylistSortMode.dateNewest,
          ).map((t) => t.id.toInt()).toList(),
          [2, 1, 3],
        );
        expect(
          sortPlaylistTracks(
            custom,
            PlaylistSortMode.dateOldest,
          ).map((t) => t.id.toInt()).toList(),
          [3, 1, 2],
        );
        expect(
          sortPlaylistTracks(
            custom,
            PlaylistSortMode.durationShortest,
          ).map((t) => t.id.toInt()).toList(),
          [2, 3, 1],
        );
        expect(
          sortPlaylistTracks(
            custom,
            PlaylistSortMode.durationLongest,
          ).map((t) => t.id.toInt()).toList(),
          [1, 3, 2],
        );

        expect(PlaylistSortPrefs.read(prefs, 42), PlaylistSortMode.custom);
        await PlaylistSortPrefs.write(
          prefs,
          42,
          PlaylistSortMode.durationShortest,
        );
        expect(
          PlaylistSortPrefs.read(prefs, 42),
          PlaylistSortMode.durationShortest,
        );
        expect(PlaylistSortPrefs.read(prefs, 99), PlaylistSortMode.custom);

        await PlaylistSortPrefs.write(prefs, 42, PlaylistSortMode.custom);
        expect(PlaylistSortPrefs.read(prefs, 42), PlaylistSortMode.custom);
      },
    );
  });

  group('Queue-End Auto-Continue & Session Restore', () {
    test(
      'selectAutoContinueTracks avoids recent tracks and handles fallbacks',
      () {
        final lib = [
          _track(1, 'T1'),
          _track(2, 'T2'),
          _track(3, 'T3'),
          _track(4, 'T4'),
          _track(5, 'T5'),
        ];

        final picked = selectAutoContinueTracks(
          libraryTracks: lib,
          excludeTrackIds: {1, 2, 3},
          lastPlayedTrackId: 3,
          maxCount: 10,
          random: Random(11),
        );
        expect(picked.map((t) => t.id.toInt()).toSet(), {4, 5});

        // Fallback when every track is in excludeTrackIds: still avoids immediate repeat of lastPlayedTrackId.
        final fallback = selectAutoContinueTracks(
          libraryTracks: lib,
          excludeTrackIds: {1, 2, 3, 4, 5},
          lastPlayedTrackId: 5,
          maxCount: 10,
          random: Random(11),
        );
        expect(fallback.map((t) => t.id.toInt()).contains(5), isFalse);
        expect(fallback.length, 4);

        expect(
          selectAutoContinueTracks(
            libraryTracks: const [],
            excludeTrackIds: const {},
          ),
          isEmpty,
        );
      },
    );

    test('PlaybackController restores saved queue, index, position, shuffle, and repeat mode paused on launch', () async {
      SharedPreferences.setMockInitialValues({
        'session_last_shuffle_enabled': true,
        'settings_repeat_mode': RepeatMode.all.index,
        'settings_auto_continue': true,
      });

      final tracks = [
        _track(10, 'One'),
        _track(20, 'Two'),
        _track(30, 'Three'),
      ];
      final backend = _FakeBackend();
      final saved = rust.SavedPlaybackState(
        queueTrackIds: Int64List.fromList([10, 20, 30]),
        currentIndex: 1,
        positionMs: 45200,
      );

      final container = ProviderContainer(
        overrides: [
          playbackControllerProvider.overrideWith(
            () => _SessionRestorePlaybackController(
              backend: backend,
              savedState: saved,
              resolvedTracks: tracks,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final restored = await container.read(playbackControllerProvider.future);
      expect(backend.lastPlayImmediately, isFalse);
      expect(backend.lastInitialIndex, 1);
      expect(backend.lastInitialPosition, const Duration(milliseconds: 45200));
      expect(backend.lastShuffle, isTrue);
      expect(backend.lastPreserveOrderWhenShuffled, isTrue);
      expect(backend.lastRepeatMode, RepeatMode.all);
      expect(backend.lastAutoContinue, isTrue);
      expect(restored.currentTrack?.id.toInt(), 20);
      expect(restored.isPlaying, isFalse);
    });
  });

  group('Universal AddToPlaylistSheet', () {
    testWidgets(
      'creates inline playlist + adds tracks, and blocks duplicate additions with badge',
      (tester) async {
        SharedPreferences.setMockInitialValues({'app_language_code': 'tr'});
        final t1 = _track(1, 'Gece Sürüşü');
        final t2 = _track(2, 'Sabah Kahvesi');

        String? createdPlaylistName;
        List<int>? createdTrackIds;
        int? existingTargetId;

        final existing = [
          AddToPlaylistEntry(
            playlist: const rust_pl.Playlist(
              id: 5,
              name: 'Favori Mix',
              createdAt: 100,
              updatedAt: 100,
              trackCount: 3,
            ),
            coverPaths: const [],
            existingTrackIds: const {1},
          ),
          AddToPlaylistEntry(
            playlist: const rust_pl.Playlist(
              id: 6,
              name: 'Yol Şarkıları',
              createdAt: 200,
              updatedAt: 200,
              trackCount: 8,
            ),
            coverPaths: const [],
            existingTrackIds: const {},
          ),
        ];

        final container = ProviderContainer();
        addTearDown(container.dispose);
        await container
            .read(appLanguageProvider.notifier)
            .setLanguage(AppLanguage.tr);
        final initialRefresh = container.read(libraryRefreshProvider).playlists;

        // 1. Duplicate check on single track already in playlist #5
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              builder: (_, child) => LirveloToast(child: child!),
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => ElevatedButton(
                    key: const Key('open_sheet_btn'),
                    onPressed: () {
                      showModalBottomSheet<bool>(
                        context: ctx,
                        isScrollControlled: true,
                        builder: (_) => AddToPlaylistSheet(
                          tracks: [t1],
                          initialEntriesOverride: existing,
                          onAddToExistingOverride: (plId, trks) async {
                            existingTargetId = plId;
                            return trks.length;
                          },
                        ),
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('open_sheet_btn')));
        await tester.pumpAndSettle();

        // Playlist #5 already contains track 1 -> shows "Listede" badge and prevents silent duplicate.
        expect(find.text('Listede'), findsOneWidget);
        await tester.tap(find.byKey(const Key('add_to_playlist_item_5')));
        await tester.pumpAndSettle();
        expect(existingTargetId, isNull);
        expect(find.textContaining('zaten var'), findsOneWidget);

        // 2. Inline "+ Yeni Çalma Listesi" creates playlist and adds multi-select tracks [t1, t2]
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => ElevatedButton(
                    key: const Key('open_multi_btn'),
                    onPressed: () {
                      showModalBottomSheet<bool>(
                        context: ctx,
                        isScrollControlled: true,
                        builder: (_) => AddToPlaylistSheet(
                          tracks: [t1, t2],
                          initialEntriesOverride: existing,
                          onCreateAndAddOverride: (name, trks) async {
                            createdPlaylistName = name;
                            createdTrackIds = trks
                                .map((t) => t.id.toInt())
                                .toList();
                            return name;
                          },
                        ),
                      );
                    },
                    child: const Text('Open Multi'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('open_multi_btn')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('add_to_playlist_new_row')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('add_to_playlist_name_input')),
          'Gece Akustik',
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const Key('add_to_playlist_create_submit')),
        );
        await tester.pumpAndSettle();

        expect(createdPlaylistName, 'Gece Akustik');
        expect(createdTrackIds, [1, 2]);
        expect(
          container.read(libraryRefreshProvider).playlists,
          greaterThan(initialRefresh),
        );
      },
    );
  });

  group('Swipe-to-Skip & Quick Jump to Album/Artist', () {
    testWidgets(
      'FloatingMiniPlayer and NowPlayingScreen cover swipe skip tracks and jump to Album Detail',
      (tester) async {
        SharedPreferences.setMockInitialValues({'app_language_code': 'tr'});
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final t1 = _track(
          1,
          'Parça Bir',
          artist: 'Barış Manço',
          album: 'Sözüm Meclisten Dışarı',
        );
        final t2 = _track(
          2,
          'Parça İki',
          artist: 'Barış Manço',
          album: 'Sözüm Meclisten Dışarı',
        );

        final spy = _GestureSpyPlaybackController(
          PlaybackStateData(
            currentTrack: t1,
            queue: [t1, t2],
            currentIndex: 0,
            isPlaying: true,
          ),
        );

        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(() => spy),
            libraryProvider.overrideWith(
              () => _StubLibraryController(
                LibraryState(permission: 'granted', tracks: [t1, t2]),
              ),
            ),
            lyricsControllerProvider.overrideWith(_NoopLyricsController.new),
          ],
        );
        addTearDown(container.dispose);
        await container
            .read(appLanguageProvider.notifier)
            .setLanguage(AppLanguage.tr);
        await container.read(playbackControllerProvider.future);
        await container.read(libraryProvider.future);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              themeAnimationDuration: Duration.zero,
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // 1. Horizontal swipe left/right on FloatingMiniPlayer skips Next / Previous.
        final miniBar = find.byKey(const Key('floating_mini_player_bar'));
        expect(miniBar, findsOneWidget);
        await tester.drag(miniBar, const Offset(-120, 0));
        await tester.pump(const Duration(milliseconds: 200));
        expect(spy.nextCount, 1);

        await tester.drag(miniBar, const Offset(120, 0));
        await tester.pump(const Duration(milliseconds: 200));
        expect(spy.prevCount, 1);

        // 2. Open NowPlayingScreen, swipe cover artwork left/right, then tap "Albüme Git".
        await tester.tap(find.text('Parça Bir'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(NowPlayingScreen), findsOneWidget);

        final coverSwipe = find.byKey(
          const Key('now_playing_cover_swipe_area'),
        );
        expect(coverSwipe, findsOneWidget);
        await tester.drag(coverSwipe, const Offset(-140, 0));
        await tester.pump(const Duration(milliseconds: 200));
        expect(spy.nextCount, 2);

        await tester.drag(coverSwipe, const Offset(140, 0));
        await tester.pump(const Duration(milliseconds: 200));
        expect(spy.prevCount, 2);

        // Open NowPlaying "⋮" menu and tap "Albüme Git".
        await tester.tap(find.byIcon(Icons.more_vert_rounded));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          find.byKey(const Key('now_playing_menu_add_playlist')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('now_playing_menu_go_album')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('now_playing_menu_go_artist')),
          findsOneWidget,
        );

        await tester.ensureVisible(
          find.byKey(const Key('now_playing_menu_go_album')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('now_playing_menu_go_album')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 300));

        // NowPlayingScreen popped and LibraryTab opened directly on Album Detail!
        expect(find.byType(NowPlayingScreen), findsNothing);
        expect(
          find.byKey(const Key('library_album_detail_view')),
          findsOneWidget,
        );
        expect(find.text('Sözüm Meclisten Dışarı'), findsWidgets);
      },
    );
  });
}
