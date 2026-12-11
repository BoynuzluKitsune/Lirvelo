import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/multi_select_action_bar.dart';
import 'package:lirvelo/ui/library/library_tab.dart';
import 'package:lirvelo/ui/navigation/navigation_back_controller.dart';
import 'package:lirvelo/ui/playlists/playlists_tab.dart';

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

class _SpyPlaybackController extends PlaybackController {
  final List<List<rust.Track>> addedQueues = [];

  @override
  Future<PlaybackStateData> build() async => const PlaybackStateData();

  @override
  Future<void> addAllToQueue(List<rust.Track> tracks) async {
    addedQueues.add(tracks);
  }
}

rust.Track _track(
  int id,
  String title, {
  String artist = 'Artist A',
  String album = 'Album A',
}) => rust.Track(
  id: id,
  path: '/music/FolderA/$title.flac',
  title: title,
  artist: artist,
  album: album,
  durationMs: 180000,
  format: 'FLAC',
  fileModified: 1000,
  addedAt: 1000,
  playCount: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Sprint 1D Universal Multi-Select & Batch Actions', () {
    testWidgets(
      'MultiSelectActionBar renders conditional actions and fires callbacks',
      (tester) async {
        var cleared = false;
        var toggledAll = false;
        var favCalled = false;
        var queueCalled = false;
        var playlistCalled = false;
        var removedCalled = false;

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: Scaffold(
                body: MultiSelectActionBar(
                  selectedCount: 2,
                  totalCount: 5,
                  onClear: () => cleared = true,
                  onToggleSelectAll: () => toggledAll = true,
                  onAddToFavorites: () => favCalled = true,
                  onAddToQueue: () => queueCalled = true,
                  onAddToPlaylist: () => playlistCalled = true,
                  onRemoveFromPlaylist: () => removedCalled = true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('multiselect_clear_btn')));
        await tester.tap(find.byKey(const Key('multiselect_select_all_btn')));
        await tester.tap(find.byKey(const Key('multiselect_fav_btn')));
        await tester.tap(find.byKey(const Key('multiselect_queue_btn')));
        await tester.tap(
          find.byKey(const Key('library_multiselect_add_playlist_btn')),
        );
        await tester.tap(
          find.byKey(const Key('multiselect_remove_playlist_btn')),
        );

        expect(cleared, isTrue);
        expect(toggledAll, isTrue);
        expect(favCalled, isTrue);
        expect(queueCalled, isTrue);
        expect(playlistCalled, isTrue);
        expect(removedCalled, isTrue);

        // Without onRemoveFromPlaylist, remove button is hidden
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: Scaffold(
                body: MultiSelectActionBar(
                  selectedCount: 1,
                  totalCount: 1,
                  onClear: () {},
                  onToggleSelectAll: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('multiselect_remove_playlist_btn')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'LibraryTab long-press multi-select works in Album Detail and batch adds to queue',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final tracks = [
          _track(1, 'Song One', artist: 'Miles', album: 'Kind of Blue'),
          _track(2, 'Song Two', artist: 'Miles', album: 'Kind of Blue'),
        ];
        final spyPlayback = _SpyPlaybackController();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(
                () => _StubLibraryController(
                  LibraryState(permission: 'granted', tracks: tracks),
                ),
              ),
              playbackControllerProvider.overrideWith(() => spyPlayback),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: const Scaffold(body: LibraryTab()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Switch to Albums tab and open Kind of Blue
        await tester.tap(find.byType(Tab).at(1));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Kind of Blue'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('library_album_detail_view')),
          findsOneWidget,
        );

        // Long-press Song One to enter multi-select inside Album Detail
        await tester.longPress(find.text('Song One'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('multi_select_action_bar')),
          findsOneWidget,
        );

        // Tap Song Two to select both
        await tester.tap(find.text('Song Two'));
        await tester.pumpAndSettle();

        // Batch Add to Queue
        await tester.tap(find.byKey(const Key('multiselect_queue_btn')));
        await tester.pumpAndSettle();
        expect(spyPlayback.addedQueues.length, 1);
        expect(spyPlayback.addedQueues.first.length, 2);
        expect(find.byKey(const Key('multi_select_action_bar')), findsNothing);
      },
    );

    test('NavigationBackController clears playlistMultiSelectActive before closing playlist detail', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final ctrl = container.read(navigationBackProvider.notifier);
      ctrl.selectTab(1);
      ctrl.setPlaylistDetailOpen(true);
      ctrl.setPlaylistMultiSelectActive(true);

      expect(container.read(navigationBackProvider).canPopApp, isFalse);

      ctrl.handleBackPress();
      var state = container.read(navigationBackProvider);
      expect(state.playlistMultiSelectActive, isFalse);
      expect(state.playlistDetailOpen, isTrue);
      expect(state.lastBackAction, 'close_playlist_multiselect');

      ctrl.handleBackPress();
      state = container.read(navigationBackProvider);
      expect(state.playlistDetailOpen, isFalse);
      expect(state.lastBackAction, 'close_playlist_detail');
    });

    testWidgets(
      'PlaylistsTab detail view supports long-press multi-select with Remove from Playlist action',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final tracks = [_track(10, 'Track Alpha'), _track(11, 'Track Beta')];
        final spyPlayback = _SpyPlaybackController();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              playbackControllerProvider.overrideWith(() => spyPlayback),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: Scaffold(
                body: PlaylistsTab(
                  initialDetailTitle: 'Roadtrip',
                  initialActiveUserPlaylistId: 42,
                  initialDetailTracks: tracks,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.longPress(find.text('Track Alpha'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('multi_select_action_bar')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('multiselect_remove_playlist_btn')),
          findsOneWidget,
        );

        // Tap Track Beta to select both and add to queue
        await tester.tap(find.text('Track Beta'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('multiselect_queue_btn')));
        await tester.pumpAndSettle();

        expect(spyPlayback.addedQueues.length, 1);
        expect(spyPlayback.addedQueues.first.length, 2);
        expect(find.byKey(const Key('multi_select_action_bar')), findsNothing);
      },
    );
  });
}
