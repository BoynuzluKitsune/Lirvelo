import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart';
import 'package:lirvelo/src/rust/api/lyrics.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/now_playing/synced_lyrics_view.dart';
import 'package:lirvelo/ui/settings/backup_settings_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

class _FakeLyricsPlayback extends PlaybackController {
  _FakeLyricsPlayback(this._initial);
  final PlaybackStateData _initial;

  @override
  Future<PlaybackStateData> build() async => _initial;

  void emitPosition(Duration pos) {
    final current = state.value ?? _initial;
    state = AsyncData(current.copyWith(position: pos));
  }
}

class _FakeLyricsCtrl extends LyricsController {
  _FakeLyricsCtrl(this._initial);
  final LyricsState _initial;

  @override
  LyricsState build() => _initial;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ArtworkThumbnail caches cover validity with bounded LRU and supports invalidation', () async {
    final tempDir = await Directory.systemTemp.createTemp('lirvelo_art_lru_');
    addTearDown(() => tempDir.delete(recursive: true));

    final validCover = File(p.join(tempDir.path, 'valid.jpg'));
    await validCover.writeAsBytes(const [0xFF, 0xD8, 0xFF, 0xD9]);
    final missingCover = p.join(tempDir.path, 'missing.jpg');

    ArtworkThumbnail.clearCoverValidityCache();
    ArtworkThumbnail.coverValidityDiskChecksForTest = 0;

    // Non-blocking sync check does zero disk I/O and returns true optimistically on miss.
    expect(ArtworkThumbnail.isValidCoverFile(validCover.path), isTrue);
    expect(ArtworkThumbnail.isValidCoverFile(missingCover), isTrue);
    expect(ArtworkThumbnail.coverValidityDiskChecksForTest, 0);

    // Async validateCoverFile hits disk once; subsequent checks hit cache (0 extra disk checks).
    expect(await ArtworkThumbnail.validateCoverFile(validCover.path), isTrue);
    expect(await ArtworkThumbnail.validateCoverFile(missingCover), isFalse);
    expect(ArtworkThumbnail.coverValidityDiskChecksForTest, 2);

    for (var i = 0; i < 20; i++) {
      expect(ArtworkThumbnail.isValidCoverFile(validCover.path), isTrue);
      expect(ArtworkThumbnail.isValidCoverFile(missingCover), isFalse);
      expect(await ArtworkThumbnail.validateCoverFile(validCover.path), isTrue);
      expect(await ArtworkThumbnail.validateCoverFile(missingCover), isFalse);
    }
    expect(ArtworkThumbnail.coverValidityDiskChecksForTest, 2);

    // Explicit path invalidation forces a fresh async disk check.
    ArtworkThumbnail.invalidateCoverPath(missingCover);
    await File(missingCover).writeAsBytes(const [1, 2, 3]);
    expect(await ArtworkThumbnail.validateCoverFile(missingCover), isTrue);
    expect(ArtworkThumbnail.coverValidityDiskChecksForTest, 3);

    // markCoverInvalid updates cache without touching disk.
    ArtworkThumbnail.markCoverInvalid(missingCover);
    expect(ArtworkThumbnail.isValidCoverFile(missingCover), isFalse);
    expect(ArtworkThumbnail.coverValidityDiskChecksForTest, 3);

    // Bounded LRU eviction caps cache at maxCoverValidityCacheEntries.
    ArtworkThumbnail.clearCoverValidityCache();
    for (var i = 0; i < ArtworkThumbnail.maxCoverValidityCacheEntries + 25; i++) {
      await ArtworkThumbnail.validateCoverFile(p.join(tempDir.path, 'entry_$i.jpg'));
    }
    expect(
      ArtworkThumbnail.coverValidityCacheLength,
      ArtworkThumbnail.maxCoverValidityCacheEntries,
    );

    ArtworkThumbnail.clearCoverValidityCache();
    expect(ArtworkThumbnail.coverValidityCacheLength, 0);
  });

  testWidgets('SyncedLyricsView pre-strips enhanced LRC tags once per payload and preserves ShaderMask', (
    tester,
  ) async {
    final lines = List.generate(
      20,
      (i) => LyricLine(
        timeMs: (i + 1) * 2000,
        text: '<00:01.00>Line $i <00:01.50>karaoke',
      ),
      growable: false,
    );
    const track = Track(
      id: 99,
      path: '/music/karaoke.flac',
      title: 'Karaoke',
      fileModified: 1,
      addedAt: 1,
      playCount: 0,
    );
    final fakePlayback = _FakeLyricsPlayback(
      const PlaybackStateData(
        currentTrack: track,
        queue: [track],
        isPlaying: true,
        position: Duration.zero,
        duration: Duration(minutes: 2),
      ),
    );
    final fakeLyrics = _FakeLyricsCtrl(
      LyricsState(
        trackId: 99,
        lyrics: LyricsResult(
          trackId: 99,
          isSynced: true,
          isInstrumental: false,
          lines: lines,
          source: 'cache',
        ),
      ),
    );

    stripEnhancedLrcTagsCallsForTest = 0;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playbackControllerProvider.overrideWith(() => fakePlayback),
          lyricsControllerProvider.overrideWith(() => fakeLyrics),
        ],
        child: MaterialApp(
          theme: LirveloThemePalette.wada255.dark.toThemeData(),
          home: const Scaffold(
            body: SizedBox(
              height: 360,
              width: 360,
              child: SyncedLyricsView(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final maskFinder = find.byKey(const Key('lyrics_edge_fade_mask'));
    expect(maskFinder, findsOneWidget);
    expect(tester.widget<ShaderMask>(maskFinder).blendMode, BlendMode.dstIn);
    expect(find.byKey(const Key('lyrics_edge_fade_top')), findsNothing);
    expect(find.byKey(const Key('lyrics_edge_fade_bottom')), findsNothing);
    expect(find.text('Line 0 karaoke'), findsOneWidget);
    final callsAfterLoad = stripEnhancedLrcTagsCallsForTest;
    expect(callsAfterLoad, greaterThan(0));

    // Active-line transitions do NOT re-run stripEnhancedLrcTags.
    for (var step = 1; step <= 5; step++) {
      fakePlayback.emitPosition(Duration(milliseconds: step * 2000));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(stripEnhancedLrcTagsCallsForTest, callsAfterLoad);
  });

  test('computeBackupStorageStats sums DB, WAL, and nested cover files off UI thread', () async {
    final tempDir = await Directory.systemTemp.createTemp('lirvelo_bkp_stats_');
    addTearDown(() => tempDir.delete(recursive: true));

    final dbPath = p.join(tempDir.path, 'lirvelo.sqlite');
    await File(dbPath).writeAsBytes(List.filled(100, 1));
    await File('$dbPath-wal').writeAsBytes(List.filled(50, 2));

    final coversDir = Directory(p.join(tempDir.path, 'covers'));
    final nestedDir = Directory(p.join(coversDir.path, 'track_covers'));
    await nestedDir.create(recursive: true);
    await File(p.join(coversDir.path, 'a.jpg')).writeAsBytes(List.filled(30, 3));
    await File(p.join(nestedDir.path, 'b.jpg')).writeAsBytes(List.filled(70, 4));

    final stats = await computeBackupStorageStats(
      dbPath: dbPath,
      coversPath: coversDir.path,
    );
    expect(stats.dbBytes, 150);
    expect(stats.coverFiles, 2);
    expect(stats.coverBytes, 100);
  });
}
