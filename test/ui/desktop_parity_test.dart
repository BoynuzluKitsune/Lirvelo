import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/desktop_library.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/replay_gain_controller.dart';
import 'package:lirvelo/playback/sleep_timer_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/settings/library_sort_preferences.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/navigation/desktop_library_view.dart';
import 'package:lirvelo/ui/navigation/desktop_player.dart';
import 'package:lirvelo/ui/navigation/desktop_settings.dart';
import 'package:lirvelo/ui/playlists/playlists_tab.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubLibraryNotifier extends LibraryController {
  _StubLibraryNotifier(this._tracks);
  final List<rust_lib.Track> _tracks;

  @override
  Future<LibraryState> build() async =>
      LibraryState(permission: 'granted', tracks: _tracks);

  @override
  Future<void> scan() async {}
}

class _StubPlaybackNotifier extends PlaybackController {
  _StubPlaybackNotifier([this._initial = const PlaybackStateData()]);
  final PlaybackStateData _initial;

  @override
  Future<PlaybackStateData> build() async => _initial;
}

class _FixedRootsNotifier extends DesktopRootsNotifier {
  _FixedRootsNotifier(this._roots);
  final List<String> _roots;

  @override
  Future<List<String>> build() async => _roots;
}

rust_lib.Track _track(
  int id,
  String title, {
  String artist = 'Artist',
  String album = 'Album',
  String? path,
  int durationMs = 180000,
  double? rgTrackGain = -3.5,
}) => rust_lib.Track(
  id: id,
  path: path ?? 'C:\\Music\\FolderA\\$title.flac',
  title: title,
  artist: artist,
  album: album,
  durationMs: durationMs,
  format: 'flac',
  bitrate: 960,
  sampleRate: 44100,
  bitDepth: 16,
  channels: 2,
  fileSize: 24500000,
  replaygainTrackGain: rgTrackGain,
  fileModified: 1000,
  addedAt: id * 100,
  playCount: 0,
);

void _setDesktopViewport(WidgetTester tester) {
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  tester.view.physicalSize = const Size(1360, 860);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    debugDefaultTargetPlatformOverride = null;
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Desktop Library Sorting & Track Info', () {
    testWidgets(
      'Folders hides albumCount, sorts by basename/trackCount, and group detail exposes Sort + Columns + Track Info',
      (tester) async {
        _setDesktopViewport(tester);
        final tracks = [
          _track(1, 'Alpha', album: 'Album 1', path: r'C:\Music\Zeta\Alpha.flac'),
          _track(2, 'Beta', album: 'Album 1', path: r'C:\Music\AlphaDir\Beta.flac'),
          _track(3, 'Gamma', album: 'Album 2', path: r'C:\Music\AlphaDir\Gamma.flac'),
        ];

        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(() => _StubLibraryNotifier(tracks)),
            playbackControllerProvider.overrideWith(_StubPlaybackNotifier.new),
            desktopRootsProvider.overrideWith(
              () => _FixedRootsNotifier([r'C:\Music']),
            ),
          ],
        );
        addTearDown(container.dispose);

        var section = 3; // Folders
        late StateSetter setHostState;

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                final tokens = LirveloThemePalette.wada255.dark;
                return MaterialApp(
                  theme: tokens.toThemeDataFor(Brightness.dark),
                  home: Scaffold(
                    body: DesktopLibraryView(
                      section: section,
                      focus: FocusNode(),
                      addFolder: () {},
                      onJumpSection: (s) => setHostState(() => section = s),
                    ),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open Sort menu in Folders: albumCount must NOT be shown.
        await tester.tap(find.byKey(const Key('desktop_library_sort_btn')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(Key('desktop_library_sort_${LibrarySortMode.albumCount.name}')),
          findsNothing,
        );
        await tester.tap(
          find.byKey(Key('desktop_library_sort_${LibrarySortMode.trackCount.name}')),
        );
        await tester.pumpAndSettle();

        // AlphaDir (2 tracks) appears before Zeta (1 track).
        final alphaTop = tester.getTopLeft(find.text('AlphaDir')).dy;
        final zetaTop = tester.getTopLeft(find.text('Zeta')).dy;
        expect(alphaTop, lessThan(zetaTop));

        // Drill into AlphaDir -> Sort & Columns toolbar must be visible.
        await tester.tap(find.text('AlphaDir'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('desktop_library_sort_btn')), findsOneWidget);
        expect(find.byKey(const Key('desktop_library_columns_btn')), findsOneWidget);

        // Open Track Info from row popup menu.
        final strings = AppStrings(AppLanguage.en);
        await tester.tap(find.byIcon(Icons.more_horiz_rounded).last);
        await tester.pumpAndSettle();
        await tester.tap(find.text(strings.menuTrackInfo));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('desktop_track_info_copy_path_btn')),
          findsOneWidget,
        );
        expect(find.text('960 kbps'), findsWidgets);
        expect(tester.takeException(), isNull);
      },
    );

    test('AppPaths handles Windows and POSIX paths identically on any host', () {
      expect(
        AppPaths.dirname(r'C:\Music\AlphaDir\Beta.flac'),
        r'C:\Music\AlphaDir',
      );
      expect(AppPaths.basename(r'C:\Music\AlphaDir'), 'AlphaDir');

      expect(
        AppPaths.dirname(r'\\nas\share\AlphaDir\Beta.flac'),
        r'\\nas\share\AlphaDir',
      );
      expect(AppPaths.basename(r'\\nas\share\AlphaDir'), 'AlphaDir');

      expect(
        AppPaths.dirname('C:/Music/AlphaDir/Beta.flac'),
        'C:/Music/AlphaDir',
      );
      expect(AppPaths.basename('C:/Music/AlphaDir'), 'AlphaDir');

      expect(
        AppPaths.dirname('/music/AlphaDir/Beta.flac'),
        '/music/AlphaDir',
      );
      expect(AppPaths.basename('/music/AlphaDir'), 'AlphaDir');

      expect(AppPaths.dirname(r'/music/AC\DC/Song.flac'), r'/music/AC\DC');
      expect(AppPaths.basename(r'/music/AC\DC'), r'AC\DC');

      expect(
        AppPaths.pathsEqual(r'C:\Music\AlphaDir', r'c:\music\alphadir\'),
        isTrue,
      );
      expect(
        AppPaths.pathsEqual('/music/AlphaDir', '/music/alphadir'),
        isFalse,
      );
    });
  });

  group('Windows Playlists Sorting & Reordering', () {
    testWidgets(
      'Overview sorting, Favorites quick play/shuffle, detail Sort button, and Move Up/Down work on Windows',
      (tester) async {
        _setDesktopViewport(tester);
        final playlists = [
          rust_pl.Playlist(
            id: 1,
            name: 'Zebra Mix',
            createdAt: 1,
            updatedAt: 1,
            trackCount: 2,
          ),
          rust_pl.Playlist(
            id: 2,
            name: 'Alpha Mix',
            createdAt: 2,
            updatedAt: 2,
            trackCount: 5,
          ),
        ];

        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(_StubPlaybackNotifier.new),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeDataFor(Brightness.dark),
              home: Scaffold(
                body: PlaylistsTab(
                  initialPlaylists: playlists,
                  initialSummaries: const {},
                  initialFavoritesCount: 3,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Favorites quick play/shuffle buttons appear when favorites > 0.
        expect(
          find.byKey(const Key('playlists_favorites_play_btn')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('playlists_favorites_shuffle_btn')),
          findsOneWidget,
        );

        // Overview sort button sorts Zebra Mix vs Alpha Mix.
        expect(
          find.byKey(const Key('playlists_overview_sort_btn')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('playlists_overview_sort_btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('playlists_overview_sort_nameAsc')));
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(find.text('Alpha Mix')).dx,
          lessThan(tester.getTopLeft(find.text('Zebra Mix')).dx),
        );

        // Now test detail view on Windows: Sort button + Drag Handle + Move Up/Down.
        final t1 = _track(10, 'Zeta Track');
        final t2 = _track(11, 'Alpha Track');
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeDataFor(Brightness.dark),
              home: Scaffold(
                body: PlaylistsTab(
                  key: const ValueKey('detail_host'),
                  initialPlaylists: playlists,
                  initialDetailTitle: 'My Mix',
                  initialActiveUserPlaylistId: 1,
                  initialDetailTracks: [t1, t2],
                  initialDetailEntries: [
                    rust_pl.PlaylistEntry(entryId: 101, track: t1),
                    rust_pl.PlaylistEntry(entryId: 102, track: t2),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Custom mode: Sort button + drag handles visible.
        expect(find.byKey(const Key('playlist_sort_btn')), findsOneWidget);
        expect(find.byKey(const Key('playlist_drag_handle_101')), findsOneWidget);
        expect(find.byKey(const Key('playlist_drag_handle_102')), findsOneWidget);

        // Move Down is present in track 101 menu.
        final strings = AppStrings(AppLanguage.en);
        await tester.tap(
          find.descendant(
            of: find.byKey(const ValueKey('pl_entry_101')),
            matching: find.byIcon(Icons.more_vert_rounded),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('playlist_move_down_101')), findsOneWidget);
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();

        // Switch sort to Title A-Z: Alpha Track moves above Zeta Track & drag handles hide.
        await tester.tap(find.byKey(const Key('playlist_sort_btn')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('playlist_sort_option_titleAsc')),
        );
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(find.text('Alpha Track')).dy,
          lessThan(tester.getTopLeft(find.text('Zeta Track')).dy),
        );
        expect(find.byKey(const Key('playlist_drag_handle_101')), findsNothing);
        expect(find.text(strings.sortTitleAsc), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Desktop Now Playing Overlay Parity', () {
    testWidgets(
      'Now Playing overlay exposes Favorite, Add to Playlist, Edit Metadata, Track Info, Speed, Sleep Timer + Badge, and EQ',
      (tester) async {
        _setDesktopViewport(tester);
        final track = _track(7, 'Midnight Tape');
        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(
              () => _StubPlaybackNotifier(
                PlaybackStateData(
                  currentTrack: track,
                  queue: [track],
                  isPlaying: false,
                ),
              ),
            ),
            libraryProvider.overrideWith(() => _StubLibraryNotifier([track])),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeDataFor(Brightness.dark),
              home: DesktopNowPlayingOverlay(
                artworkKey: GlobalKey(),
                onClose: () {},
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.byKey(const Key('desktop_np_favorite_btn')), findsOneWidget);
        expect(find.byKey(const Key('desktop_np_add_playlist_btn')), findsOneWidget);
        expect(find.byKey(const Key('desktop_np_edit_metadata_btn')), findsOneWidget);
        expect(find.byKey(const Key('desktop_np_track_info_btn')), findsOneWidget);
        expect(find.byKey(const Key('desktop_np_speed_btn')), findsOneWidget);
        expect(find.byKey(const Key('desktop_np_sleep_btn')), findsOneWidget);
        expect(find.byKey(const Key('desktop_np_eq_btn')), findsOneWidget);

        // Change playback speed to 1.5x
        await tester.tap(find.byKey(const Key('desktop_np_speed_btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('desktop_np_speed_150')));
        await tester.pumpAndSettle();
        expect(container.read(appSettingsProvider).playbackSpeed, 1.5);

        // Activate sleep timer -> countdown badge appears
        container.read(sleepTimerControllerProvider.notifier).startTimer(15);
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.byKey(const Key('desktop_sleep_timer_countdown')),
          findsOneWidget,
        );
        container.read(sleepTimerControllerProvider.notifier).cancelTimer();
        await tester.pump(const Duration(milliseconds: 100));

        // Open Track Info dialog
        await tester.tap(find.byKey(const Key('desktop_np_track_info_btn')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('desktop_track_info_copy_path_btn')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Desktop Settings Parity Controls', () {
    testWidgets(
      'Appearance, Audio, and Library desktop settings expose Text Scale, Startup Tab, Speed, ReplayGain readout, Sleep Timer, Auto-Scan, and Excluded Folders',
      (tester) async {
        _setDesktopViewport(tester);
        final track = _track(1, 'Gain Track', rgTrackGain: -4.2);
        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(() => _StubLibraryNotifier([track])),
            playbackControllerProvider.overrideWith(
              () => _StubPlaybackNotifier(
                PlaybackStateData(currentTrack: track, queue: [track]),
              ),
            ),
            desktopRootsProvider.overrideWith(
              () => _FixedRootsNotifier([r'C:\Music']),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: Consumer(
              builder: (_, ref, _) {
                final tokens = ref.watch(themeControllerProvider);
                return MaterialApp(
                  theme: tokens.toThemeDataFor(Brightness.dark),
                  home: const Scaffold(body: DesktopSettings()),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Appearance: Text Scale + Startup Tab
        expect(find.byKey(const Key('desktop_text_scale_tabs')), findsOneWidget);
        expect(find.byKey(const Key('desktop_startup_tab_tabs')), findsOneWidget);

        final strings = AppStrings(AppLanguage.en);

        // Audio category: Playback speed slider, Sleep timer, ReplayGain readout
        await container
            .read(replayGainControllerProvider.notifier)
            .setMode(ReplayGainMode.track);
        await tester.tap(find.text(strings.desktopSettingsCategoryAudioShort));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('desktop_replaygain_live_readout')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('desktop_playback_speed_slider')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('desktop_settings_sleep_15m')));
        await tester.pumpAndSettle();
        expect(container.read(sleepTimerControllerProvider).isActive, isTrue);
        container.read(sleepTimerControllerProvider.notifier).cancelTimer();

        // Library category: Auto-scan switch, Rescan row, Excluded Folders
        await tester.tap(find.text(strings.desktopSettingsCategoryLibraryShort));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('desktop_rescan_library_btn_row')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('desktop_auto_scan_switch')), findsOneWidget);
        expect(
          find.byKey(const Key('desktop_excluded_folders_section')),
          findsOneWidget,
        );
        await container
            .read(libraryFilterProvider.notifier)
            .addExcludedFolder(r'C:\Music\Voice');
        await tester.pumpAndSettle();
        expect(find.text(r'C:\Music\Voice'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
