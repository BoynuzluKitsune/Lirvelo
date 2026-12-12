import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/playback_session.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/playback/lirvelo_audio_handler.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/lirvelo_logo_mark.dart';
import 'package:lirvelo/ui/library/metadata_editor_dialog.dart';
import 'package:lirvelo/ui/mini_player/floating_mini_player.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';

// 1x1 transparent PNG
final List<int> _kPng1x1 = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

rust.Track _makeTrack(
  int id, {
  String? title,
  String? path,
  String? coverPath,
}) => rust.Track(
  id: id,
  path: path ?? '/music/track_$id.flac',
  title: title ?? 'Track $id',
  artist: 'Artist $id',
  album: 'Album $id',
  durationMs: 180000,
  format: 'FLAC',
  coverPath: coverPath,
  fileModified: 1000,
  addedAt: 1000,
  playCount: 0,
);

class _GaplessSpyBackend extends PlaybackBackend {
  final _ctrl = StreamController<PlaybackStateData>.broadcast();
  PlaybackStateData _state = const PlaybackStateData();

  void emitAutoAdvance(int nextIndex) {
    final nextTrack = _state.queue[nextIndex];
    _state = _state.copyWith(
      currentTrack: nextTrack,
      currentIndex: nextIndex,
      position: Duration.zero,
      isPlaying: true,
    );
    _ctrl.add(_state);
  }

  void emitEmptyQueue() {
    _state = const PlaybackStateData(
      currentTrack: null,
      queue: [],
      currentIndex: 0,
      isPlaying: false,
    );
    _ctrl.add(_state);
  }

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
    _state = _state.copyWith(
      queue: tracks,
      currentIndex: initialIndex,
      currentTrack: tracks.isNotEmpty ? tracks[initialIndex] : null,
      clearCurrentTrack: tracks.isEmpty,
      position: initialPosition,
      isPlaying: playImmediately,
      isShuffleEnabled: shuffle ?? _state.isShuffleEnabled,
    );
    _ctrl.add(_state);
  }

  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> seek(Duration position) async {}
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
  Future<void> setShuffleMode(bool enabled) async {}
  @override
  Future<void> setRepeatMode(RepeatMode mode) async {}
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
  }) {}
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

class _TestPlaybackCtrl extends PlaybackController {
  _TestPlaybackCtrl(this.backend);

  final _GaplessSpyBackend backend;
  int saveCalls = 0;
  int clearCalls = 0;

  @override
  Future<String> resolveDatabasePath() async => ':memory:';

  @override
  Future<PlaybackBackend> createBackend(String dbPath) async => backend;

  @override
  Future<rust.SavedPlaybackState?> loadSavedSessionFromStore(
    String dbPath,
  ) async => null;

  @override
  Future<List<rust.Track>> resolveSessionTracks(
    String dbPath,
    List<int> ids,
  ) async => const [];

  @override
  Future<PlaybackSession?> readSessionSnapshot() async => null;

  @override
  Future<void> writeSessionSnapshot(PlaybackSession session) async {
    if (session.queueTrackIds.isEmpty) {
      clearCalls++;
    } else {
      saveCalls++;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('v1.2.1 Reliability, Privacy & Sync Fixes', () {
    testWidgets(
      'gapless auto-advance updates FloatingMiniPlayer title and clears cover on artwork-less next track',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final tempDir = Directory.systemTemp.createTempSync('lirvelo_cover_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final coverFile = File('${tempDir.path}/cover.png');
        coverFile.writeAsBytesSync(_kPng1x1);

        final trackWithArt = _makeTrack(
          1,
          title: 'First With Art',
          coverPath: coverFile.path,
        );
        final trackWithoutArt = _makeTrack(
          2,
          title: 'Second No Art',
          coverPath: null,
        );

        final backend = _GaplessSpyBackend();
        late _TestPlaybackCtrl ctrl;
        final container = ProviderContainer(
          overrides: [
            playbackControllerProvider.overrideWith(() {
              ctrl = _TestPlaybackCtrl(backend);
              return ctrl;
            }),
          ],
        );
        addTearDown(container.dispose);

        await container.read(playbackControllerProvider.future);
        await ctrl.playTrackList([trackWithArt, trackWithoutArt], 0);

        final tokens = LirveloThemePalette.wada255.dark;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: tokens.toThemeData(),
              home: const Scaffold(
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: FloatingMiniPlayer(),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('First With Art'), findsOneWidget);
        expect(find.byType(Image), findsOneWidget);
        expect(find.byType(LirveloLogoMark), findsNothing);

        // Simulate gapless auto-advance from Track 1 (with cover) -> Track 2 (no cover).
        backend.emitAutoAdvance(1);
        await tester.pump();
        await tester.pump();

        expect(
          container
              .read(playbackControllerProvider)
              .value
              ?.currentTrack
              ?.id
              .toInt(),
          2,
        );
        expect(find.text('Second No Art'), findsOneWidget);
        expect(find.byType(Image), findsNothing);
        expect(find.byType(LirveloLogoMark), findsOneWidget);
      },
    );

    test('PlaybackController clears persisted playback state when queue becomes empty', () async {
      SharedPreferences.setMockInitialValues({});
      final backend = _GaplessSpyBackend();
      late _TestPlaybackCtrl ctrl;
      final container = ProviderContainer(
        overrides: [
          playbackControllerProvider.overrideWith(() {
            ctrl = _TestPlaybackCtrl(backend);
            return ctrl;
          }),
        ],
      );
      addTearDown(container.dispose);

      await container.read(playbackControllerProvider.future);
      await ctrl.playTrackList([_makeTrack(1)], 0);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ctrl.saveCalls, greaterThanOrEqualTo(1));

      backend.emitEmptyQueue();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ctrl.clearCalls, greaterThanOrEqualTo(1));
    });

    test('autoFetchLyrics defaults to false on fresh install and preserves saved true', () async {
      SharedPreferences.setMockInitialValues({});
      final fresh = ProviderContainer();
      addTearDown(fresh.dispose);
      fresh.read(appSettingsProvider);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(fresh.read(appSettingsProvider).autoFetchLyrics, isFalse);

      SharedPreferences.setMockInitialValues({
        'settings_auto_fetch_lyrics': true,
      });
      final existing = ProviderContainer();
      addTearDown(existing.dispose);
      existing.read(appSettingsProvider);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(existing.read(appSettingsProvider).autoFetchLyrics, isTrue);
    });

    test(
      'filterExistingAutoContinueTracks never queues missing files',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'lirvelo_autocont_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        final existingFile = File('${tempDir.path}/real.flac');
        await existingFile.writeAsBytes(const [1, 2, 3, 4]);

        final missing1 = _makeTrack(1, path: '${tempDir.path}/missing_1.flac');
        final missing2 = _makeTrack(2, path: '${tempDir.path}/missing_2.flac');
        final real = _makeTrack(3, path: existingFile.path);

        expect(
          await filterExistingAutoContinueTracks([missing1, missing2]),
          isEmpty,
        );
        final mixed = await filterExistingAutoContinueTracks([
          missing1,
          real,
          missing2,
        ]);
        expect(mixed.map((t) => t.id.toInt()).toList(), [3]);
      },
    );

    testWidgets(
      'MetadataEditorDialog displays localized local-only notice in TR and EN',
      (tester) async {
        for (final lang in [AppLanguage.tr, AppLanguage.en]) {
          SharedPreferences.setMockInitialValues({
            'app_language_code': lang == AppLanguage.tr ? 'tr' : 'en',
          });
          final container = ProviderContainer();
          addTearDown(container.dispose);
          await container.read(appLanguageProvider.notifier).setLanguage(lang);

          final tokens = LirveloThemePalette.wada255.dark;
          final expected = AppStrings(lang).metadataLocalOnlyNotice;

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: tokens.toThemeData(),
                home: Scaffold(
                  body: MetadataEditorDialog(track: _makeTrack(1)),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(
            find.byKey(const Key('metadata_local_only_notice')),
            findsOneWidget,
          );
          expect(find.text(expected), findsOneWidget);
        }
      },
    );

    test('buildPreFilledBugReportUrl and AppLogger sanitize paths and include diagnostics', () {
      AppLogger.clearDiagnostics();
      appLog(
        'Scanner',
        'Failed reading /storage/emulated/0/Music/SecretSong.flac',
        StateError('boom at C:\\Users\\Alice\\song.mp3'),
      );

      final scrubbed = AppLogger.recentDiagnosticErrors();
      expect(scrubbed.length, 1);
      expect(scrubbed.first, isNot(contains('/storage/emulated/0')));
      expect(scrubbed.first, isNot(contains('SecretSong.flac')));
      expect(scrubbed.first, contains('<path>'));

      final url = buildPreFilledBugReportUrl(
        tokens: LirveloThemePalette.wada255.dark,
        androidVersion: 'Android 15 (API 35)',
        deviceModel: 'Pixel 8',
      );
      final uri = Uri.parse(url);
      expect(uri.host, 'github.com');
      expect(uri.path, '/BoynuzluKitsune/Lirvelo/issues/new');
      expect(uri.queryParameters['template'], 'bug_report.md');
      final body = uri.queryParameters['body']!;
      expect(body, contains(kLirveloVersionFull));
      expect(body, contains('Android 15 (API 35)'));
      expect(body, contains('Pixel 8'));
      expect(body, contains('wada_255 (system)'));
      expect(body, isNot(contains('/storage/emulated/0')));
    });

    test(
      'configureLirveloOfflineFonts disables runtime Google Fonts fetching',
      () {
        configureLirveloOfflineFonts();
        expect(GoogleFonts.config.allowRuntimeFetching, isFalse);
      },
    );
  });
}
