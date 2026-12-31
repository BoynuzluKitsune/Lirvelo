import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/desktop_library.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/lirvelo_audio_handler.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/playback_session.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/navigation/desktop_player.dart';
import 'package:lirvelo/ui/navigation/desktop_settings.dart';
import 'package:lirvelo/ui/navigation/desktop_shell.dart';
import 'package:lirvelo/ui/now_playing/ambient_mesh_backdrop.dart';
import 'package:lirvelo/ui/now_playing/now_playing_palette.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _SyncAudioPlayer extends AudioPlayer {
  final List<AudioSource> _sources = [];
  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(minutes: 3);
  int? _index;
  final _indices = StreamController<int?>.broadcast(sync: true);
  Completer<void>? seekGate;

  @override
  bool get playing => _playing;
  @override
  Duration get position => _position;
  @override
  Duration? get duration => _duration;
  @override
  int? get currentIndex => _index;
  @override
  List<AudioSource> get audioSources => _sources;
  @override
  ProcessingState get processingState => ProcessingState.ready;
  @override
  Stream<int?> get currentIndexStream => _indices.stream;

  @override
  Future<Duration?> setAudioSources(
    List<AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ShuffleOrder? shuffleOrder,
  }) async {
    _sources
      ..clear()
      ..addAll(audioSources);
    _index = initialIndex;
    _position = initialPosition ?? Duration.zero;
    return _duration;
  }

  @override
  Future<void> play() async => _playing = true;
  @override
  Future<void> pause() async => _playing = false;
  @override
  Future<void> stop() async => _playing = false;
  @override
  Future<void> setLoopMode(LoopMode mode) async {}
  @override
  Future<void> setShuffleModeEnabled(bool enabled) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Stream<Duration> get positionStream => Stream<Duration>.value(_position);
  @override
  Stream<Duration> createPositionStream({
    int steps = 800,
    Duration minPeriod = const Duration(milliseconds: 200),
    Duration maxPeriod = const Duration(milliseconds: 200),
  }) => Stream<Duration>.value(_position);

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    if (index != null) {
      if (seekGate != null && !seekGate!.isCompleted) {
        await seekGate!.future;
      }
      _index = index;
      _indices.add(index);
    }
    _position = position ?? Duration.zero;
  }

  @override
  Future<void> dispose() async {
    if (!_indices.isClosed) {
      await _indices.close();
    }
  }
}

class _HandlerBackend implements PlaybackBackend {
  _HandlerBackend(this.handler);
  final LirveloAudioHandler handler;

  @override
  Stream<PlaybackStateData> get playbackStateStream => handler.stateStream;
  @override
  PlaybackStateData get currentState => handler.currentState;
  @override
  Future<void> setQueue(
    List<rust.Track> tracks, {
    int initialIndex = 0,
    Duration initialPosition = Duration.zero,
    bool playImmediately = true,
    bool? shuffle,
    bool pickRandomStart = false,
    bool preserveOrderWhenShuffled = false,
  }) => handler.setQueue(
    tracks,
    initialIndex: initialIndex,
    initialPosition: initialPosition,
    playImmediately: playImmediately,
    shuffle: shuffle,
    pickRandomStart: pickRandomStart,
    preserveOrderWhenShuffled: preserveOrderWhenShuffled,
  );
  @override
  Future<void> play() => handler.play();
  @override
  Future<void> pause() => handler.pause();
  @override
  Future<void> seek(Duration position) => handler.seek(position);
  @override
  Future<void> next() => handler.next();
  @override
  Future<void> previous() => handler.previous();
  @override
  Future<void> jumpToIndex(int index) => handler.jumpToIndex(index);
  @override
  Future<void> playNext(rust.Track track) => handler.playNextTrack(track);
  @override
  Future<void> addToQueue(rust.Track track) => handler.addToQueueTrack(track);
  @override
  Future<void> addAllToQueue(List<rust.Track> tracks) =>
      handler.addAllToQueue(tracks);
  @override
  Future<void> reorderQueue(int oldIndex, int newIndex) =>
      handler.reorderQueue(oldIndex, newIndex);
  @override
  Future<void> removeFromQueue(int index) => handler.removeFromQueue(index);
  @override
  Future<void> clearQueueKeepingCurrent() => handler.clearQueueKeepingCurrent();
  @override
  Future<void> setShuffleMode(bool enabled) =>
      handler.setQueueShuffleMode(enabled);
  @override
  Future<void> setRepeatMode(RepeatMode mode) =>
      handler.setQueueRepeatMode(mode);
  @override
  Future<void> setVolume(double volume) => handler.setVolume(volume);
  @override
  Future<void> setMuted(bool muted) => handler.setMuted(muted);
  @override
  Future<void> setReplayGainMultiplier(double multiplier) =>
      handler.setReplayGainMultiplier(multiplier);
  @override
  Future<void> setPlaybackSpeed(double speed) =>
      handler.setPlaybackSpeed(speed);
  @override
  void setAudioBehavior({
    bool? pauseOnNoisy,
    bool? duckOnInterruption,
    bool? autoContinue,
  }) => handler.setAudioBehavior(
    pauseOnNoisy: pauseOnNoisy,
    duckOnInterruption: duckOnInterruption,
    autoContinue: autoContinue,
  );
  @override
  void setWidgetProgressPolicy({
    required bool active,
    bool refreshNow = false,
  }) => handler.setWidgetProgressPolicy(active: active, refreshNow: refreshNow);
  @override
  void setAutoContinueTrackFetcher(
    Future<List<rust.Track>> Function(Set<int> excludeIds)? fetcher,
  ) => handler.setAutoContinueTrackFetcher(fetcher);
  @override
  Future<EqualizerDeviceInfo?> getEqualizerInfo() => handler.getEqualizerInfo();
  @override
  Future<void> applyEqualizer({
    required bool enabled,
    required List<double> bandGainsDb,
  }) => handler.applyEqualizer(enabled: enabled, bandGainsDb: bandGainsDb);
  @override
  void clearError() => handler.clearError();
  @override
  Future<void> setDspBypassed(bool bypassed) =>
      handler.setDspBypassed(bypassed);
  @override
  Future<void> setAndroidAudioOffloadActive(bool enabled) =>
      handler.setAndroidAudioOffloadActive(enabled);
  @override
  Future<void> dispose() => handler.dispose();
}

class _TestPlaybackController extends PlaybackController {
  _TestPlaybackController(this.backend, this.dbPath);
  final PlaybackBackend backend;
  final String dbPath;

  @override
  bool get supportsWidgetSync => false;
  @override
  bool get supportsNotificationPermission => false;
  @override
  Future<String> resolveDatabasePath() async => dbPath;
  @override
  Future<PlaybackBackend> createBackend(String dbPath) async => backend;
  @override
  Future<PlaybackSession?> readSessionSnapshot() async => null;
  @override
  Future<rust.SavedPlaybackState?> loadSavedSessionFromStore(
    String dbPath,
  ) async => null;
  @override
  Future<void> writeSessionSnapshot(PlaybackSession session) async {}
  @override
  Future<void> writeSessionPosition({
    required int? trackId,
    required int currentIndex,
    required int positionMs,
  }) async {}
  @override
  Future<List<rust.Track>> loadWidgetLibraryTracks(String dbPath) async =>
      const [];
  @override
  Future<List<rust_pl.Playlist>> loadWidgetPlaylists(String dbPath) async =>
      const [];
}

class _StubLibrary extends LibraryController {
  @override
  Future<LibraryState> build() async =>
      const LibraryState(permission: 'granted', tracks: []);
}

class _StubLyrics extends LyricsController {
  @override
  LyricsState build() => const LyricsState();
}

class _EmptyRoots extends DesktopRootsNotifier {
  @override
  Future<List<String>> build() async => const [];
}

Uint8List _solidPng(int r, int g, int b) {
  int crc32(List<int> data) {
    var crc = 0xffffffff;
    for (final byte in data) {
      crc ^= byte;
      for (var i = 0; i < 8; i++) {
        crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xedb88320 : (crc >>> 1);
      }
    }
    return crc ^ 0xffffffff;
  }

  List<int> u32be(int v) => [
    (v >> 24) & 0xff,
    (v >> 16) & 0xff,
    (v >> 8) & 0xff,
    v & 0xff,
  ];

  List<int> chunk(String type, List<int> data) {
    final typeBytes = utf8.encode(type);
    final crc = crc32([...typeBytes, ...data]);
    return [...u32be(data.length), ...typeBytes, ...data, ...u32be(crc)];
  }

  final rawRows = <int>[];
  for (var y = 0; y < 8; y++) {
    rawRows.add(0);
    for (var x = 0; x < 8; x++) {
      rawRows.addAll([r, g, b, 255]);
    }
  }
  final compressed = ZLibCodec().encode(rawRows);
  return Uint8List.fromList([
    0x89,
    0x50,
    0x4E,
    0x47,
    0x0D,
    0x0A,
    0x1A,
    0x0A,
    ...chunk('IHDR', [...u32be(8), ...u32be(8), 8, 6, 0, 0, 0]),
    ...chunk('IDAT', compressed),
    ...chunk('IEND', const []),
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    NowPlayingPaletteService.resetForTest();
  });

  testWidgets(
    'Real rendered DesktopShell, RightPanel, PlayerBar, and all 5 NowPlaying styles stay in sync with audio & reject delayed stale palettes',
    (tester) async {
      SharedPreferences.setMockInitialValues({'app_language_code': 'en'});
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final tmp = Directory.systemTemp.createTempSync('lirvelo_ui_sync_');
      addTearDown(() {
        try {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        } catch (_) {}
      });

      final audioFile = File(p.join(tmp.path, 'track.flac'))
        ..writeAsBytesSync(const [1, 2, 3, 4]);
      final tracks = List.generate(12, (i) {
        String? cover;
        if (i < 10) {
          final f = File(p.join(tmp.path, 'cover_$i.png'))
            ..writeAsBytesSync(_solidPng(20 + i * 20, 80, 220 - i * 15));
          cover = f.path;
        } else if (i == 10) {
          cover = null; // missing artwork
        } else {
          final corrupt = File(p.join(tmp.path, 'corrupt.png'))
            ..writeAsBytesSync(const [0, 1, 2, 3]);
          cover = corrupt.path;
        }
        return rust.Track(
          id: i + 1,
          path: audioFile.path,
          title: 'Rendered Title $i',
          artist: 'Rendered Artist $i',
          album: 'Album $i',
          durationMs: 180000,
          format: 'flac',
          coverPath: cover,
          fileModified: i + 1,
          addedAt: 1,
          playCount: 0,
        );
      });

      final pendingPalettes = <String, Completer<NowPlayingMeshPalette?>>{};
      NowPlayingPaletteService.debugExtractorOverride = (key) {
        final completer = pendingPalettes.putIfAbsent(
          key.$1,
          Completer<NowPlayingMeshPalette?>.new,
        );
        return completer.future;
      };

      final player = _SyncAudioPlayer();
      final handler = LirveloAudioHandler.withPlayer(
        player,
        activateAudioSession: () async => true,
        initAudioSessionOverride: () async {},
      );
      addTearDown(handler.dispose);
      final backend = _HandlerBackend(handler);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            libraryProvider.overrideWith(_StubLibrary.new),
            lyricsControllerProvider.overrideWith(_StubLyrics.new),
            desktopRootsProvider.overrideWith(_EmptyRoots.new),
            playbackControllerProvider.overrideWith(
              () => _TestPlaybackController(
                backend,
                p.join(tmp.path, 'db.sqlite'),
              ),
            ),
          ],
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark
                .copyWith(dynamicCoverTheme: true)
                .toThemeData(),
            home: Scaffold(
              body: DesktopShell(
                index: 0,
                select: (_) {},
                pages: const [
                  SizedBox.shrink(),
                  SizedBox.shrink(),
                  DesktopSettings(),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      Future<void> pumpFuture(String label, Future<void> future) async {
        var done = false;
        Object? err;
        StackTrace? st;
        unawaited(
          future.then(
            (_) => done = true,
            onError: (Object e, StackTrace s) {
              err = e;
              st = s;
              done = true;
            },
          ),
        );
        for (var i = 0; i < 20 && !done; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        if (!done) {
          fail('Timed out waiting for $label in testWidgets');
        }
        if (err != null) {
          Error.throwWithStackTrace(err!, st!);
        }
      }

      final container = ProviderScope.containerOf(
        tester.element(find.byType(DesktopShell)),
      );
      await pumpFuture(
        'playbackControllerProvider.future',
        container.read(playbackControllerProvider.future),
      );
      final ctrl = container.read(playbackControllerProvider.notifier);
      await pumpFuture('playTrackList', ctrl.playTrackList(tracks, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Open Expanded Desktop Now Playing overlay (default Ambient Mesh)
      await tester.tap(
        find.byTooltip(AppStrings(AppLanguage.en).desktopNowPlayingTooltip),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Burst 8 rapid Next clicks (0 -> 8) while first seek is gated
      player.seekGate = Completer<void>();
      final burstFuture = Future.wait([
        for (var i = 0; i < 8; i++) ctrl.next(),
      ]);
      await tester.pump();
      player.seekGate!.complete();
      await pumpFuture('burst8Next', burstFuture);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Complete palette for target 8 first, then complete stale palette for track 2 later!
      final targetCover = tracks[8].coverPath!;
      final targetPalette = NowPlayingMeshPalette(
        seedArgb: 0xFF11AA44,
        dominantGlow: const Color(0xFF11AA44),
        deepBase: const Color(0xFF061A0C),
        orbPrimary: const Color(0xFF11AA44),
        orbSecondary: const Color(0xFF22CC66),
        orbTertiary: const Color(0xFF0A4422),
        accentCandidate: const Color(0xFF44FF88),
      );
      pendingPalettes[targetCover]?.complete(targetPalette);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      for (final entry in pendingPalettes.entries) {
        if (entry.key != targetCover && !entry.value.isCompleted) {
          entry.value.complete(
            const NowPlayingMeshPalette(
              seedArgb: 0xFFFF0000,
              dominantGlow: Color(0xFFFF0000),
              deepBase: Color(0xFF330000),
              orbPrimary: Color(0xFFFF0000),
              orbSecondary: Color(0xFFFF0000),
              orbTertiary: Color(0xFFFF0000),
              accentCandidate: Color(0xFFFF0000),
            ),
          );
        }
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      void expectRenderedArtworkMatches(Finder scope, String expectedPath) {
        final images = tester.widgetList<Image>(
          find.descendant(of: scope, matching: find.byType(Image)),
        );
        expect(images, isNotEmpty);
        for (final img in images) {
          final provider = img.image;
          final fileProvider = provider is ResizeImage
              ? provider.imageProvider
              : provider;
          expect(fileProvider, isA<FileImage>());
          expect((fileProvider as FileImage).file.path, expectedPath);
        }
      }

      // Assert audio + metadata + actual rendered Image + palette across all 5 styles
      expect(player.currentIndex, 8);
      for (final style in NowPlayingStyle.values) {
        await container
            .read(appSettingsProvider.notifier)
            .setNowPlayingStyle(style);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        final overlay = find.byType(DesktopNowPlayingOverlay);
        expect(
          find.descendant(of: overlay, matching: find.text('Rendered Title 8')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: overlay,
            matching: find.text('Rendered Artist 8'),
          ),
          findsOneWidget,
        );
        expectRenderedArtworkMatches(overlay, targetCover);
        if (style == NowPlayingStyle.ambientMesh) {
          final backdrop = tester.widget<AmbientMeshBackdrop>(
            find.byType(AmbientMeshBackdrop),
          );
          expect(backdrop.spec.ambientGlowColor, targetPalette.dominantGlow);
        }
      }

      // Close overlay and verify DesktopRightPanel & DesktopPlayerBar match track 8
      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expectRenderedArtworkMatches(find.byType(DesktopListeningArea), targetCover);
      expect(
        find.descendant(
          of: find.byType(DesktopRightPanel),
          matching: find.text('Rendered Title 8'),
        ),
        findsOneWidget,
      );

      // Verify missing artwork (index 10) renders cleanly without stale cover 8
      await pumpFuture(
        'missingArtworkBurst',
        Future.wait([ctrl.next(), ctrl.next()]),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(player.currentIndex, 10);
      expect(
        find.descendant(
          of: find.byType(DesktopRightPanel),
          matching: find.text('Rendered Title 10'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(DesktopListeningArea),
          matching: find.byType(Image),
        ),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await pumpFuture('handler.dispose', handler.dispose());
    },
  );
}
