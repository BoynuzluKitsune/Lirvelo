import 'dart:developer' as developer;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/main.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart';
import 'package:lirvelo/src/rust/api/playlists.dart';
import 'package:lirvelo/src/rust/frb_generated.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/perf_tracks.dart';
import '../test/support/perf_operations.dart';

class _FixtureLibrary extends LibraryController {
  _FixtureLibrary(this.tracks);
  final List<Track> tracks;
  @override
  Future<LibraryState> build() async =>
      LibraryState(permission: 'granted', tracks: tracks);
  @override
  Future<void> scan() async {}
  @override
  Future<void> search(String query, {bool force = false}) async {
    final lower = query.toLowerCase();
    state = AsyncData(
      LibraryState(
        permission: 'granted',
        query: query,
        tracks: tracks
            .where((track) => track.title.toLowerCase().contains(lower))
            .toList(),
      ),
    );
  }
}

class _FixturePlayback extends PlaybackController {
  _FixturePlayback(this.track);
  final Track track;
  @override
  Future<PlaybackStateData> build() async => PlaybackStateData(
    currentTrack: track,
    queue: [track],
    duration: const Duration(minutes: 3),
  );
  void tick(int i) => state = AsyncData(
    state.requireValue.copyWith(position: Duration(milliseconds: 250 * i)),
  );
}

class _FixtureBridge implements RustLibApi {
  @override
  Future<List<PlaylistSummary>> crateApiPlaylistsListPlaylistSummaries({
    required String dbPath,
    required Int64List selectedTrackIds,
  }) async => List.generate(
    100,
    (i) => PlaylistSummary(
      playlist: Playlist(
        id: i + 1,
        name: 'Synthetic mix ${i + 1}',
        trackCount: 10,
        createdAt: 1,
        updatedAt: 1,
      ),
      coverPaths: const [],
      totalDurationMs: 1800000,
      matchingTrackIds: Int64List.fromList([]),
    ),
  );
  @override
  Future<List<Track>> crateApiLibraryListFavoriteTracks({
    required String dbPath,
  }) async => [];
  @override
  Future<bool> crateApiLibraryIsFavorite({
    required String dbPath,
    required PlatformInt64 trackId,
  }) async => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  testWidgets('synthetic profile baseline', (tester) async {
    if (!kProfileMode) throw StateError('This scenario requires --profile');
    configureLirveloOfflineFonts();
    SharedPreferences.setMockInitialValues({
      'settings_onboarding_completed': true,
      'settings_auto_scan_startup': false,
    });
    RustLib.initMock(api: _FixtureBridge());
    const count = int.fromEnvironment('PERF_TRACKS', defaultValue: 10000);
    final tracks = perfTracks(count);
    final playback = _FixturePlayback(tracks.first);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          libraryProvider.overrideWith(() => _FixtureLibrary(tracks)),
          playbackControllerProvider.overrideWith(() => playback),
        ],
        child: const LirveloApp(),
      ),
    );
    await tester.pumpAndSettle();

    final report = <String, Object>{'tracks': count, 'playlists': 100};
    Future<void> capture(String name, Future<void> Function() scenario) async {
      final frames = <FrameTiming>[];
      void onTimings(List<FrameTiming> batch) => frames.addAll(batch);
      binding.addTimingsCallback(onTimings);
      final start = developer.Timeline.now;
      try {
        await scenario();
        await tester.pumpAndSettle();
        final end = developer.Timeline.now;
        await Future<void>.delayed(const Duration(seconds: 2));
        final selected = frames.where((frame) {
          final time = frame.timestampInMicroseconds(FramePhase.vsyncStart);
          return time >= start && time <= end;
        }).toList();
        expect(selected, isNotEmpty, reason: 'No profile frame data for $name');
        report[name] = {
          'frame_count': selected.length,
          'build_us': selected
              .map((frame) => frame.buildDuration.inMicroseconds)
              .toList(),
          'raster_us': selected
              .map((frame) => frame.rasterDuration.inMicroseconds)
              .toList(),
          'total_us': selected
              .map((frame) => frame.totalSpan.inMicroseconds)
              .toList(),
        };
      } finally {
        binding.removeTimingsCallback(onTimings);
      }
    }

    await capture('library_scroll', () async {
      final list = find.byKey(const Key('library_tracks_listview'));
      for (var i = 0; i < 5; i++) {
        await tester.fling(list, const Offset(0, -400), 1200);
        await tester.pumpAndSettle();
      }
    });
    await capture('playlist_overview', () async {
      await tester.tap(find.byKey(const Key('nav_tab_1')));
      await tester.pumpAndSettle();
      expect(find.text('Synthetic mix 1'), findsOneWidget);
    });
    await capture('mini_player_expand_collapse', () async {
      await tester.tap(find.byKey(const Key('floating_mini_player_bar')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('player_host_surface')), findsOneWidget);
      await binding.handlePopRoute();
    });
    await capture('position_updates', () async {
      for (var i = 1; i <= 60; i++) {
        playback.tick(i);
        await tester.pump(const Duration(milliseconds: 16));
      }
    });
    await tester.tap(find.byKey(const Key('nav_tab_0')));
    await tester.pumpAndSettle();
    await capture('search', () async {
      await tester.tap(find.byIcon(Icons.search).first);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Çağrı 12');
      await tester.pump(const Duration(milliseconds: 600));
    });
    report['dart_operations'] = runPerfOperations();
    binding.reportData = report;
  });
}
