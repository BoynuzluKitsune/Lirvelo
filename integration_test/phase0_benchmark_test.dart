import 'dart:developer' as developer;
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/desktop_library.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/main.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart';
import 'package:lirvelo/src/rust/api/lyrics.dart';
import 'package:lirvelo/src/rust/api/playlists.dart';
import 'package:lirvelo/src/rust/frb_generated.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/navigation/desktop_library_view.dart';
import 'package:lirvelo/ui/navigation/desktop_player.dart';
import 'package:lirvelo/ui/now_playing/now_playing_palette.dart';
import 'package:lirvelo/ui/now_playing/synced_lyrics_view.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/perf_operations.dart';
import '../test/support/phase0_benchmark_metrics.dart';

int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final b in data) {
    crc ^= b;
    for (var i = 0; i < 8; i++) {
      final mask = -(crc & 1);
      crc = (crc >> 1) ^ (0xEDB88320 & mask);
    }
  }
  return crc ^ 0xFFFFFFFF;
}

Uint8List _pngChunk(String type, List<int> data) {
  final bytes = BytesBuilder();
  final len = ByteData(4)..setUint32(0, data.length);
  bytes.add(len.buffer.asUint8List());
  final typeAndData = <int>[...type.codeUnits, ...data];
  bytes.add(typeAndData);
  final crc = ByteData(4)..setUint32(0, _crc32(typeAndData));
  bytes.add(crc.buffer.asUint8List());
  return bytes.toBytes();
}

/// Generates a valid 1x1 RGB PNG using only Dart stdlib (`ZLibEncoder`).
Uint8List _encode1x1Png(int r, int g, int b) {
  final out = BytesBuilder();
  out.add(const [137, 80, 78, 71, 13, 10, 26, 10]); // PNG signature
  final ihdr = BytesBuilder()
    ..add(const [0, 0, 0, 1]) // width = 1
    ..add(const [0, 0, 0, 1]) // height = 1
    ..add(const [8, 2, 0, 0, 0]); // 8-bit RGB, no interlace
  out.add(_pngChunk('IHDR', ihdr.toBytes()));
  final compressed = ZLibEncoder().convert([0, r, g, b]); // filter=0 + RGB
  out.add(_pngChunk('IDAT', compressed));
  out.add(_pngChunk('IEND', const []));
  return out.toBytes();
}

List<String> _createTempCoverFiles(Directory dir) {
  const palette = <(int, int, int)>[
    (217, 30, 54), // crimson
    (27, 79, 216), // cobalt
    (0, 158, 115), // emerald
    (230, 159, 0), // amber
    (138, 43, 226), // purple
    (31, 122, 122), // teal
    (232, 69, 30), // coral
    (46, 58, 135), // indigo
  ];
  final paths = <String>[];
  for (var i = 0; i < palette.length; i++) {
    final (r, g, b) = palette[i];
    final file = File('${dir.path}/cover_$i.png');
    file.writeAsBytesSync(_encode1x1Png(r, g, b));
    paths.add(file.path);
  }
  return paths;
}

List<Track> _syntheticTracks(int count, List<String> coverPaths) =>
    List.generate(
      count,
      (id) => Track(
        id: id + 1,
        path: '/Music/Folder ${id % 100}/track_$id.flac',
        title: 'İstanbul Işık Şarkısı – Çağrı ${id ~/ 2}',
        artist: 'Yağmur Şahin ${id % 37}',
        album: 'Güneş ${id % 250}',
        durationMs: 180000,
        format: 'FLAC',
        coverPath: coverPaths[id % coverPaths.length],
        fileModified: 1,
        addedAt: 1,
        fileSize: 1024,
        playCount: 0,
      ),
    );

LyricsResult _syntheticLyrics(int trackId) => LyricsResult(
  trackId: trackId,
  lines: List.generate(
    150,
    (i) => LyricLine(
      timeMs: i * 1200,
      text: 'Satır ${i + 1} — Şarkı sözleri örneği',
    ),
  ),
  plainText: null,
  isSynced: true,
  isInstrumental: false,
  source: 'synthetic_fixture',
);

Finder _findDesktopNav(String label) {
  final byTip = find.byTooltip(label);
  if (byTip.evaluate().isNotEmpty) return byTip;
  return find.text(label);
}

Future<void> _tapDesktopNav(
  WidgetTester tester,
  AppStrings strings,
  String label,
) async {
  final direct = _findDesktopNav(label);
  if (direct.evaluate().isNotEmpty) {
    await tester.tap(direct.first);
    await tester.pump(const Duration(milliseconds: 250));
    return;
  }
  final menu = find.byTooltip(strings.libraryTitle);
  if (menu.evaluate().isNotEmpty) {
    await tester.tap(menu.first);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text(label).last);
    await tester.pump(const Duration(milliseconds: 250));
  }
}

class _BenchmarkLibrary extends LibraryController {
  _BenchmarkLibrary(this.tracks);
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
            .where((t) => t.title.toLowerCase().contains(lower))
            .toList(),
      ),
    );
  }
}

class _BenchmarkRoots extends DesktopRootsNotifier {
  @override
  Future<List<String>> build() async => const ['/Music'];
}

class _BenchmarkPlayback extends PlaybackController {
  _BenchmarkPlayback(this._tracks);
  final List<Track> _tracks;

  @override
  Future<PlaybackStateData> build() async => PlaybackStateData(
    currentTrack: _tracks.first,
    queue: _tracks,
    currentIndex: 0,
    isPlaying: true,
    duration: const Duration(minutes: 3),
  );

  @override
  Future<void> next() async => _step(1);

  @override
  Future<void> previous() async => _step(-1);

  void _step(int delta) {
    final cur = state.requireValue;
    final nextIdx = (cur.currentIndex + delta).clamp(0, cur.queue.length - 1);
    state = AsyncData(
      cur.copyWith(
        currentIndex: nextIdx,
        currentTrack: cur.queue[nextIdx],
        position: Duration.zero,
      ),
    );
  }

  void setPlaying(bool playing) {
    final cur = state.requireValue;
    state = AsyncData(cur.copyWith(isPlaying: playing));
  }

  void tickMs(int ms) {
    final cur = state.requireValue;
    state = AsyncData(cur.copyWith(position: Duration(milliseconds: ms)));
  }
}

class _BenchmarkLyrics extends LyricsController {
  _BenchmarkLyrics(this.trackId);
  final int trackId;

  @override
  LyricsState build() => LyricsState(
    trackId: trackId,
    isLoading: false,
    lyrics: _syntheticLyrics(trackId),
  );
}

class _BenchmarkBridge implements RustLibApi {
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
      matchingTrackIds: Int64List.fromList(const []),
    ),
  );

  @override
  Future<List<Track>> crateApiLibraryListFavoriteTracks({
    required String dbPath,
  }) async => const [];

  @override
  Future<bool> crateApiLibraryIsFavorite({
    required String dbPath,
    required PlatformInt64 trackId,
  }) async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

MemoryCheckpoint _captureMemory(String label) {
  final imageCache = PaintingBinding.instance.imageCache;
  return MemoryCheckpoint(
    label: label,
    rssBytes: ProcessInfo.currentRss,
    maxRssBytes: ProcessInfo.maxRss,
    imageCacheCount: imageCache.currentSize,
    imageCacheBytes: imageCache.currentSizeBytes,
  );
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('phase 0 8-scenario baseline benchmark', (tester) async {
    configureLirveloOfflineFonts();
    SharedPreferences.setMockInitialValues({
      'app_language_code': 'en',
      'settings_onboarding_completed': true,
      'settings_auto_scan_startup': false,
      'desktop_right_open': false,
      'theme_dynamic_cover': false,
    });
    RustLib.initMock(api: _BenchmarkBridge());

    const trackCount = int.fromEnvironment('PERF_TRACKS', defaultValue: 10000);
    const runs = int.fromEnvironment('PERF_RUNS', defaultValue: 2);
    const strings = AppStrings(AppLanguage.en);

    final coverDir = Directory.systemTemp.createTempSync(
      'lirvelo_phase0_covers_',
    );
    final coverPaths = _createTempCoverFiles(coverDir);
    final tracks = _syntheticTracks(trackCount, coverPaths);
    final playback = _BenchmarkPlayback(tracks);

    var extractorCalls = 0;
    NowPlayingPaletteService.resetForTest();
    NowPlayingPaletteService.debugExtractorOverride = (key) async {
      extractorCalls++;
      return NowPlayingPaletteService.fromColor(const Color(0xFF1F7A7A));
    };

    final memoryCheckpoints = <MemoryCheckpoint>[];
    final scenarios = <ScenarioRunReport>[];
    final collector = BenchmarkTimingCollector();
    final isWindows = defaultTargetPlatform == TargetPlatform.windows;

    try {
      memoryCheckpoints.add(_captureMemory('cold_start'));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            libraryProvider.overrideWith(() => _BenchmarkLibrary(tracks)),
            desktopRootsProvider.overrideWith(_BenchmarkRoots.new),
            playbackControllerProvider.overrideWith(() => playback),
            lyricsControllerProvider.overrideWith(
              () => _BenchmarkLyrics(tracks.first.id),
            ),
          ],
          child: const LirveloApp(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      memoryCheckpoints.add(_captureMemory('warm_library'));

      Future<void> runScenario(
        String name,
        int runIndex,
        Future<void> Function() body, {
        Map<String, Object> notes = const {},
      }) async {
        collector.attach();
        final startUs = developer.Timeline.now;
        final sw = Stopwatch()..start();
        try {
          await body();
          sw.stop();
          final endUs = developer.Timeline.now;
          // Allow in-flight FrameTiming callbacks to flush before summarizing.
          await Future<void>.delayed(const Duration(milliseconds: 150));
          final summary = collector.summarize(
            elapsedUs: sw.elapsedMicroseconds,
            startUs: startUs,
            endUs: endUs,
          );
          scenarios.add(
            ScenarioRunReport(
              name: name,
              runIndex: runIndex,
              metrics: summary,
              notes: notes,
            ),
          );
        } finally {
          collector.detach();
        }
      }

      // Warm-up pass (not recorded).
      if (isWindows) {
        final warmList = find.descendant(
          of: find.byType(DesktopLibraryView),
          matching: find.byType(ListView),
        );
        if (warmList.evaluate().isNotEmpty) {
          await tester.fling(warmList.first, const Offset(0, -300), 900);
          await tester.pump(const Duration(milliseconds: 350));
        }
      } else {
        final warmList = find.byKey(const Key('library_tracks_listview'));
        if (warmList.evaluate().isNotEmpty) {
          await tester.fling(warmList.first, const Offset(0, -300), 900);
          await tester.pump(const Duration(milliseconds: 350));
        }
      }

      for (var r = 1; r <= runs; r++) {
        // S1: Long track-list scrolling
        await runScenario('s1_long_track_list_scroll', r, () async {
          if (isWindows) {
            await _tapDesktopNav(tester, strings, strings.desktopNavTracks);
            final libraryScroll = find.descendant(
              of: find.byType(DesktopLibraryView),
              matching: find.byType(ListView),
            );
            expect(libraryScroll, findsWidgets);
            for (var i = 0; i < 4; i++) {
              await tester.fling(
                libraryScroll.first,
                const Offset(0, -420),
                1400,
              );
              await tester.pump(const Duration(milliseconds: 350));
            }
          } else {
            final list = find.byKey(const Key('library_tracks_listview'));
            expect(list, findsOneWidget);
            for (var i = 0; i < 4; i++) {
              await tester.fling(list.first, const Offset(0, -420), 1400);
              await tester.pump(const Duration(milliseconds: 350));
            }
          }
        });

        // S2: Album grid scrolling
        await runScenario('s2_album_grid_scroll', r, () async {
          if (isWindows) {
            await _tapDesktopNav(tester, strings, strings.desktopNavAlbums);

            final gridScroll = find.descendant(
              of: find.byType(DesktopLibraryView),
              matching: find.byType(GridView),
            );
            expect(gridScroll, findsWidgets);
            for (var i = 0; i < 2; i++) {
              await tester.fling(gridScroll.first, const Offset(0, -420), 1200);
              await tester.pump(const Duration(milliseconds: 350));
            }
          } else {
            final albumsTab = find.text(strings.desktopNavAlbums);
            if (albumsTab.evaluate().isNotEmpty) {
              await tester.tap(albumsTab.first);
              await tester.pump(const Duration(milliseconds: 350));
            }
            final gridScroll = find.byType(Scrollable);
            expect(gridScroll, findsWidgets);
            await tester.fling(gridScroll.first, const Offset(0, -420), 1200);
            await tester.pump(const Duration(milliseconds: 350));
          }
        });

        // Return to Tracks outside S2 measurement for next run consistency.
        if (isWindows) {
          await _tapDesktopNav(tester, strings, strings.desktopNavTracks);
        }

        // S3: Mini-player / Desktop Now Playing overlay expand and collapse
        await runScenario('s3_mini_player_expand_collapse', r, () async {
          if (isWindows) {
            for (var i = 0; i < 2; i++) {
              final openPlayer = find.byTooltip(
                strings.desktopNowPlayingTooltip,
              );
              expect(openPlayer.hitTestable(), findsOneWidget);
              await tester.tap(openPlayer);
              await tester.pump(const Duration(milliseconds: 500));
              expect(find.byType(DesktopNowPlayingOverlay), findsOneWidget);

              final closeBtn = find.byIcon(Icons.keyboard_arrow_down_rounded);
              expect(closeBtn, findsWidgets);
              await tester.tap(closeBtn.first);
              await tester.pump(const Duration(milliseconds: 500));
              expect(find.byType(DesktopNowPlayingOverlay), findsNothing);
            }
          } else {
            final mini = find.byKey(const Key('floating_mini_player_bar'));
            expect(mini, findsOneWidget);
            for (var i = 0; i < 2; i++) {
              await tester.tap(mini.first);
              await tester.pump(const Duration(milliseconds: 500));
              expect(
                find.byKey(const Key('player_host_surface')),
                findsOneWidget,
              );
              await binding.handlePopRoute();
              await tester.pump(const Duration(milliseconds: 500));
            }
          }
        });
        if (r == 1) {
          memoryCheckpoints.add(_captureMemory('peak_transition'));
        }

        // S4: Rapid next/previous bursts with real cover changes
        await runScenario('s4_rapid_skip_burst_artwork', r, () async {
          for (var i = 0; i < 12; i++) {
            if (i < 8) {
              await playback.next();
            } else {
              await playback.previous();
            }
            await tester.pump(const Duration(milliseconds: 16));
          }
          await tester.pump(const Duration(milliseconds: 250));
        });

        // S5: Panel / tab transitions
        await runScenario('s5_resize_and_panel_transitions', r, () async {
          if (isWindows) {
            final queueBtn = find.byTooltip(strings.desktopQueueTitle);
            final lyricsBtn = find.byTooltip(strings.desktopLyricsTab);
            expect(queueBtn, findsWidgets);
            expect(lyricsBtn, findsWidgets);

            await tester.tap(queueBtn.first);
            await tester.pump(const Duration(milliseconds: 350));
            expect(find.byType(DesktopRightPanel), findsOneWidget);

            await tester.tap(lyricsBtn.first);
            await tester.pump(const Duration(milliseconds: 350));
            expect(find.byType(SyncedLyricsView), findsOneWidget);

            // Close overlay/panel cleanly via toggle button (avoids KeyEventSimulator on live Windows).
            await tester.tap(lyricsBtn.first);
            await tester.pump(const Duration(milliseconds: 350));
          } else {
            await tester.tap(find.byKey(const Key('nav_tab_1')));
            await tester.pump(const Duration(milliseconds: 350));
            await tester.tap(find.byKey(const Key('nav_tab_0')));
            await tester.pump(const Duration(milliseconds: 350));
          }
        });

        // S6: Synced lyrics scrolling (30 active-line ticks on mounted SyncedLyricsView)
        await runScenario('s6_synced_lyrics_scroll', r, () async {
          if (isWindows) {
            if (find.byType(SyncedLyricsView).evaluate().isEmpty) {
              final lyricsBtn = find.byTooltip(strings.desktopLyricsTab);
              expect(lyricsBtn, findsWidgets);
              await tester.tap(lyricsBtn.first);
              await tester.pump(const Duration(milliseconds: 350));
            }
            expect(find.byType(SyncedLyricsView), findsOneWidget);
          }
          for (var i = 1; i <= 30; i++) {
            playback.tickMs(i * 1200);
            await tester.pump(const Duration(milliseconds: 24));
          }
          await tester.pump(const Duration(milliseconds: 250));
        });

        // Close lyrics panel outside measurement so S7 measures idle Library cleanly.
        if (isWindows && find.byType(SyncedLyricsView).evaluate().isNotEmpty) {
          final lyricsBtn = find.byTooltip(strings.desktopLyricsTab);
          if (lyricsBtn.evaluate().isNotEmpty) {
            await tester.tap(lyricsBtn.first);
            await tester.pump(const Duration(milliseconds: 350));
          }
        }

        if (r == 1) {
          memoryCheckpoints.add(_captureMemory('settled_post_transition'));
        }
      }

      // S7: Idle foreground behavior at rest (paused, 3 seconds, multiple samples)
      playback.setPlaying(false);
      await tester.pump(const Duration(milliseconds: 350));
      for (var r = 1; r <= runs; r++) {
        await runScenario('s7_idle_foreground', r, () async {
          await Future<void>.delayed(const Duration(seconds: 3));
        }, notes: const {'window_ms': 3000, 'is_playing': false});
      }

      // S7b: Longer settled idle foreground interval (paused, 6 seconds)
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await tester.pump();
      await runScenario(
        's7b_idle_foreground_settled',
        1,
        () async {
          await Future<void>.delayed(const Duration(seconds: 6));
        },
        notes: const {'window_ms': 6000, 'is_playing': false, 'settled': true},
      );

      // S8: Paused / background behavior (2 seconds)
      await runScenario('s8_paused_background', 1, () async {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await Future<void>.delayed(const Duration(seconds: 2));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
      }, notes: const {'window_ms': 2000, 'is_playing': false});

      memoryCheckpoints.add(_captureMemory('post_repeated_nav_scroll'));

      final view = PlatformDispatcher.instance.views.first;
      final dpr = view.devicePixelRatio;
      final logical = view.physicalSize / dpr;

      final buildMode = kProfileMode
          ? 'profile'
          : kReleaseMode
          ? 'release'
          : 'debug';

      final report = BenchmarkReport(
        environment: {
          'platform': defaultTargetPlatform.name,
          'build_mode': buildMode,
          'tracks': trackCount,
          'runs': runs,
          'device_pixel_ratio': dpr,
          'logical_viewport':
              '${logical.width.round()}x${logical.height.round()}',
          'refresh_rate_hz': view.display.refreshRate,
          'expected_renderer': isWindows
              ? 'Impeller (ANGLE/D3D11)'
              : 'Impeller (Vulkan/GLES)',
        },
        memoryCheckpoints: memoryCheckpoints,
        scenarios: scenarios,
        artworkExtractionCount: extractorCalls,
        dartOperations: runPerfOperations(),
      );
      binding.reportData = report.toJson();
    } finally {
      collector.detach();
      NowPlayingPaletteService.resetForTest();
      if (coverDir.existsSync()) {
        coverDir.deleteSync(recursive: true);
      }
    }
  });
}
