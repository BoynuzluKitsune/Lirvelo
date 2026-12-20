import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/backup_validator.dart';
import 'package:lirvelo/core/online_consent.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/desktop_library.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/src/rust/api/lyrics.dart' as rust_lyrics;
import 'package:lirvelo/theme/dynamic_cover_theme_service.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/navigation/desktop_player.dart';
import 'package:lirvelo/ui/navigation/desktop_settings.dart';
import 'package:lirvelo/ui/navigation/desktop_shell.dart';
import 'package:lirvelo/ui/now_playing/now_playing_palette.dart';
import 'package:lirvelo/ui/now_playing/synced_lyrics_view.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _StubLibraryController extends LibraryController {
  @override
  Future<LibraryState> build() async =>
      const LibraryState(permission: 'granted', tracks: []);

  @override
  Future<void> scan() async {}
}

class _FixedRootsNotifier extends DesktopRootsNotifier {
  _FixedRootsNotifier(this._roots);
  final List<String> _roots;

  @override
  Future<List<String>> build() async => _roots;
}

class _SpyPlaybackController extends PlaybackController {
  _SpyPlaybackController(this._initial);
  final PlaybackStateData _initial;

  int nextCalls = 0;
  int previousCalls = 0;
  int togglePlayPauseCalls = 0;
  int toggleMuteCalls = 0;
  final List<double> volumeCalls = <double>[];
  final List<Duration> seekCalls = <Duration>[];

  @override
  Future<PlaybackStateData> build() async => _initial;

  @override
  Future<void> next() async {
    nextCalls++;
    _step(1);
  }

  @override
  Future<void> previous() async {
    previousCalls++;
    _step(-1);
  }

  void _step(int delta) {
    final cur = state.requireValue;
    final index = cur.currentIndex + delta;
    if (index >= 0 && index < cur.queue.length) {
      state = AsyncData(
        cur.copyWith(currentIndex: index, currentTrack: cur.queue[index]),
      );
    }
  }

  @override
  Future<void> togglePlayPause() async {
    togglePlayPauseCalls++;
    final cur = state.value ?? _initial;
    state = AsyncData(cur.copyWith(isPlaying: !cur.isPlaying));
  }

  @override
  Future<void> setVolume(double volume) async {
    final clamped = volume.clamp(0.0, 1.0);
    volumeCalls.add(clamped);
    final cur = state.value ?? _initial;
    state = AsyncData(
      cur.copyWith(
        volume: clamped,
        isMuted: clamped > 0 ? false : cur.isMuted,
      ),
    );
  }

  @override
  Future<void> toggleMute() async {
    toggleMuteCalls++;
    final cur = state.value ?? _initial;
    state = AsyncData(cur.copyWith(isMuted: !cur.isMuted));
  }

  @override
  Future<void> seek(Duration position) async {
    seekCalls.add(position);
    final cur = state.value ?? _initial;
    state = AsyncData(cur.copyWith(position: position));
  }
}

class _SpyLyricsController extends LyricsController {
  _SpyLyricsController(this._initial);
  final LyricsState _initial;

  int refreshCalls = 0;
  final List<int> markedInstrumental = <int>[];

  @override
  LyricsState build() => _initial;

  @override
  Future<void> refreshLyrics() async {
    refreshCalls++;
  }

  @override
  Future<void> markTrackInstrumental(int trackId) async {
    markedInstrumental.add(trackId);
    state = state.copyWith(
      trackId: trackId,
      isLoading: false,
      clearError: true,
      lyrics: rust_lyrics.LyricsResult(
        trackId: trackId,
        lines: const [],
        plainText: null,
        isSynced: false,
        isInstrumental: true,
        source: 'manual_instrumental',
      ),
    );
  }
}

rust_lib.Track _track({
  int id = 1,
  String title = 'Midnight Signal',
  String? artist = 'Taeko Onuki',
  String? album = 'Sunshower',
  String? coverPath,
}) {
  return rust_lib.Track(
    id: id,
    path: 'C:/Music/track_$id.flac',
    title: title,
    artist: artist,
    album: album,
    durationMs: 240000,
    bitrate: 960,
    format: 'flac',
    coverPath: coverPath,
    fileModified: 1,
    addedAt: 1,
    playCount: 0,
  );
}

Uint8List _solidPng(int width, int height, List<int> rgba) {
  int adler32(List<int> data) {
    var a = 1;
    var b = 0;
    for (final byte in data) {
      a = (a + byte) % 65521;
      b = (b + a) % 65521;
    }
    return (b << 16) | a;
  }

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
  for (var y = 0; y < height; y++) {
    rawRows.add(0);
    for (var x = 0; x < width; x++) {
      rawRows.addAll(rgba);
    }
  }
  final compressed = ZLibCodec().encode(rawRows);
  final ihdr = [
    ...u32be(width),
    ...u32be(height),
    8, // bit depth
    6, // RGBA
    0,
    0,
    0,
  ];
  final adler = adler32(rawRows);
  final zlibData = compressed.length >= 2
      ? compressed
      : [0x78, 0x01, ...u32be(adler)];

  return Uint8List.fromList([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    ...chunk('IHDR', ihdr),
    ...chunk('IDAT', zlibData),
    ...chunk('IEND', const []),
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    NowPlayingPaletteService.resetForTest();
    debugDefaultTargetPlatformOverride = null;
  });

  group('1. NowPlayingStyle default & backward compatibility', () {
    test(
      'defaults fresh install and reset to ambientMesh, preserves existing prefs, and decodes legacy ints/unknowns',
      () async {
        // Fresh install: missing key -> ambientMesh
        SharedPreferences.setMockInitialValues({});
        final fresh = ProviderContainer();
        addTearDown(fresh.dispose);
        fresh.read(appSettingsProvider);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(
          fresh.read(appSettingsProvider).nowPlayingStyle,
          NowPlayingStyle.ambientMesh,
        );

        // Existing saved preference (classic by name or legacy int 0) -> preserved
        SharedPreferences.setMockInitialValues({
          'settings_now_playing_style': 'classic',
        });
        final existingName = ProviderContainer();
        addTearDown(existingName.dispose);
        existingName.read(appSettingsProvider);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(
          existingName.read(appSettingsProvider).nowPlayingStyle,
          NowPlayingStyle.classic,
        );

        SharedPreferences.setMockInitialValues({
          'settings_now_playing_style': 0,
        });
        final existingInt0 = ProviderContainer();
        addTearDown(existingInt0.dispose);
        existingInt0.read(appSettingsProvider);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(
          existingInt0.read(appSettingsProvider).nowPlayingStyle,
          NowPlayingStyle.classic,
        );

        SharedPreferences.setMockInitialValues({
          'settings_now_playing_style': 4,
        });
        final existingInt4 = ProviderContainer();
        addTearDown(existingInt4.dispose);
        existingInt4.read(appSettingsProvider);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(
          existingInt4.read(appSettingsProvider).nowPlayingStyle,
          NowPlayingStyle.ambientMesh,
        );

        // Invalid saved value -> fallback to classic (distinct from missing key)
        SharedPreferences.setMockInitialValues({
          'settings_now_playing_style': 'unknown_legacy_style',
        });
        final invalid = ProviderContainer();
        addTearDown(invalid.dispose);
        invalid.read(appSettingsProvider);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(
          invalid.read(appSettingsProvider).nowPlayingStyle,
          NowPlayingStyle.classic,
        );

        // Factory reset -> ambientMesh
        await invalid.read(appSettingsProvider.notifier).resetToDefaults();
        expect(
          invalid.read(appSettingsProvider).nowPlayingStyle,
          NowPlayingStyle.ambientMesh,
        );

        // BackupValidator integer & string mappings
        expect(BackupValidator.normalizeNowPlayingStyle(0), 'classic');
        expect(BackupValidator.normalizeNowPlayingStyle(4), 'ambientMesh');
        expect(
          BackupValidator.normalizeNowPlayingStyle('minimalFocus'),
          'minimalFocus',
        );
        expect(
          BackupValidator.normalizeNowPlayingStyle('bogus_style'),
          'classic',
        );
      },
    );
  });

  group('2. External URL allowlist, Windows/Android dispatch & copy fallback', () {
    test('enforces strict HTTPS allowlist for Lirvelo & support links', () {
      expect(isAllowedLirveloExternalUrl(kLirveloGithubRepoUrl), isTrue);
      expect(isAllowedLirveloExternalUrl(kLirveloGithubIssuesUrl), isTrue);
      expect(isAllowedLirveloExternalUrl(kLirveloGithubSponsorsUrl), isTrue);
      expect(isAllowedLirveloExternalUrl(kLirveloBuyMeACoffeeUrl), isTrue);
      expect(
        isAllowedLirveloExternalUrl(
          '$kLirveloGithubNewBugBaseUrl?template=bug_report.md&body=test',
        ),
        isTrue,
      );

      expect(
        isAllowedLirveloExternalUrl('http://buymeacoffee.com/kitsunerei'),
        isFalse,
      );
      expect(isAllowedLirveloExternalUrl('file:///C:/Windows/calc.exe'), isFalse);
      expect(isAllowedLirveloExternalUrl('javascript:alert(1)'), isFalse);
      expect(
        isAllowedLirveloExternalUrl(
          'https://user@buymeacoffee.com/kitsunerei',
        ),
        isFalse,
      );
      expect(
        isAllowedLirveloExternalUrl('https://buymeacoffee.com:443/kitsunerei'),
        isFalse,
      );
      expect(
        isAllowedLirveloExternalUrl('https://buymeacoffee.com/otheruser'),
        isFalse,
      );
      expect(
        isAllowedLirveloExternalUrl('https://buymeacoffee.com.evil.example/kitsunerei'),
        isFalse,
      );
      expect(
        isAllowedLirveloExternalUrl('https://github.com/BoynuzluKitsune/Lirvelo/../Other'),
        isFalse,
      );
      expect(
        isAllowedLirveloExternalUrl('https://github.com/BoynuzluKitsune/Lirvelo\n'),
        isFalse,
      );
    });

    testWidgets(
      'Windows About section dispatches all 4 links on com.lirvelo.app/desktop and shows copy-link fallback on failure',
      (tester) async {
        SharedPreferences.setMockInitialValues({'app_language_code': 'en'});
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final desktopCalls = <MethodCall>[];
        var shouldFailLaunch = false;
        String? clipboardText;

        const desktopChannel = MethodChannel('com.lirvelo.app/desktop');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          desktopChannel,
          (call) async {
            desktopCalls.add(call);
            if (call.method == 'openExternalUrl') {
              if (shouldFailLaunch) {
                throw PlatformException(code: 'launch_failed');
              }
              return true;
            }
            return null;
          },
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              clipboardText = (call.arguments as Map?)?['text'] as String?;
            }
            return null;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            desktopChannel,
            null,
          );
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          );
        });

        final strings = AppStrings(AppLanguage.en);
        final tokens = LirveloThemePalette.wada255.dark;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(_StubLibraryController.new),
              playbackControllerProvider.overrideWith(
                () => _SpyPlaybackController(const PlaybackStateData()),
              ),
              desktopRootsProvider.overrideWith(() => _FixedRootsNotifier([])),
            ],
            child: MaterialApp(
              theme: tokens.toThemeData(),
              builder: (_, child) => LirveloToast(child: child!),
              home: const Scaffold(body: DesktopSettings()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text(strings.desktopSettingsCategoryAboutShort));
        await tester.pumpAndSettle();
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        for (final label in [
          strings.aboutGithubRepo,
          strings.aboutReportIssue,
          strings.aboutGithubSponsors,
          strings.aboutBuyMeACoffee,
        ]) {
          final btn = find.widgetWithText(OutlinedButton, label);
          await tester.ensureVisible(btn);
          await tester.pumpAndSettle();
          await tester.tap(btn);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 20));
          await tester.pumpAndSettle();
        }

        final launchedUrls = desktopCalls
            .where((c) => c.method == 'openExternalUrl')
            .map((c) => (c.arguments as Map)['url'] as String)
            .toList();
        expect(launchedUrls, [
          kLirveloGithubRepoUrl,
          startsWith('$kLirveloGithubNewBugBaseUrl?'),
          kLirveloGithubSponsorsUrl,
          kLirveloBuyMeACoffeeUrl,
        ]);
        expect(launchedUrls[1], contains('Platform%3A+Windows'));

        // Failure path shows toast with Copy Link action that copies URL to clipboard
        shouldFailLaunch = true;
        final bmcBtn = find.widgetWithText(
          OutlinedButton,
          strings.aboutBuyMeACoffee,
        );
        await tester.ensureVisible(bmcBtn);
        await tester.tap(bmcBtn);
        await tester.pumpAndSettle();

        expect(find.text(strings.openLinkFailed), findsOneWidget);
        expect(find.text(strings.copyLinkAction), findsOneWidget);

        await tester.tap(find.text(strings.copyLinkAction));
        await tester.pumpAndSettle();
        expect(clipboardText, kLirveloBuyMeACoffeeUrl);
        expect(find.text(strings.linkCopied), findsOneWidget);
      },
    );

    test('Android dispatch routes through com.lirvelo.app/library', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final androidCalls = <MethodCall>[];
      const libraryChannel = MethodChannel('com.lirvelo.app/library');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(libraryChannel, (call) async {
            androidCalls.add(call);
            return true;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding
            .instance
            .defaultBinaryMessenger
            .setMockMethodCallHandler(libraryChannel, null),
      );

      final ok = await openLirveloExternalUrl(kLirveloBuyMeACoffeeUrl);
      expect(ok, isTrue);
      expect(androidCalls.single.method, 'openExternalUrl');
      expect(androidCalls.single.arguments, {'url': kLirveloBuyMeACoffeeUrl});
    });
  });

  group('3. Desktop 5 styles matrix & right-sidebar atmosphere', () {
    test('resolveDesktopSidebarAtmosphere preserves WCAG contrast and respects highContrast', () {
      const whitePalette = NowPlayingMeshPalette(
        seedArgb: 0xFFFFFFFF,
        deepBase: Color(0xFFFFFFFF),
        orbPrimary: Color(0xFFFFFFFF),
        orbSecondary: Color(0xFF00FFAA),
        orbTertiary: Color(0xFF000000),
        accentCandidate: Color(0xFFFF00AA),
        dominantGlow: Color(0xFFFFFFFF),
      );

      for (final brightness in [Brightness.dark, Brightness.light]) {
        final tokens = LirveloThemePalette.wada255.forBrightness(brightness);
        for (final style in NowPlayingStyle.values) {
          final spec = resolveDesktopSidebarAtmosphere(
            tokens: tokens,
            style: style,
            palette: whitePalette,
            fallbackSpotColor: const Color(0xFF3366FF),
            highContrast: false,
          );
          expect(
            wcagContrastRatio(tokens.textColor, spec.worstCompositedBg),
            greaterThanOrEqualTo(4.5),
            reason: 'Primary text contrast failed for $style ($brightness)',
          );
          expect(
            wcagContrastRatio(tokens.subtextColor, spec.worstCompositedBg),
            greaterThanOrEqualTo(4.0),
            reason: 'Subtext contrast failed for $style ($brightness)',
          );

          final hc = resolveDesktopSidebarAtmosphere(
            tokens: tokens,
            style: style,
            palette: whitePalette,
            fallbackSpotColor: const Color(0xFF3366FF),
            highContrast: true,
          );
          expect(hc.baseColor, tokens.surfaceColor);
          expect(hc.gradient, isNull);
        }
      }
    });

    testWidgets(
      'DesktopRightPanel transitions across all 5 styles with zero idle tickers and respects reduceMotion',
      (tester) async {
        SharedPreferences.setMockInitialValues({'app_language_code': 'en'});
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final track = _track(title: 'Şarkı Örneği テスト 🎵');
        for (final reduceMotion in [false, true]) {
          final tokens = LirveloThemePalette.wada255.dark.copyWith(
            reduceMotion: reduceMotion,
          );
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                playbackControllerProvider.overrideWith(
                  () => _SpyPlaybackController(
                    PlaybackStateData(
                      currentTrack: track,
                      queue: [track],
                      currentIndex: 0,
                    ),
                  ),
                ),
              ],
              child: MaterialApp(
                theme: tokens.toThemeData(),
                home: Scaffold(
                  body: DesktopRightPanel(
                    width: 336,
                    activeTab: DesktopRightTab.nowPlaying,
                    onSelectTab: (_) {},
                    onClose: () {},
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final container = ProviderScope.containerOf(
            tester.element(find.byType(DesktopRightPanel)),
          );
          for (final style in NowPlayingStyle.values) {
            await container
                .read(appSettingsProvider.notifier)
                .setNowPlayingStyle(style);
            await tester.pump();
            final animated = tester.widget<AnimatedContainer>(
              find.byKey(const Key('desktop_right_panel_atmosphere')),
            );
            expect(
              animated.duration,
              reduceMotion ? Duration.zero : const Duration(milliseconds: 240),
            );
            await tester.pumpAndSettle();
            expect(tester.binding.hasScheduledFrame, isFalse);
            expect(tester.takeException(), isNull);
          }
        }
      },
    );

    testWidgets(
      'All 5 desktop Now Playing styles render cleanly across 800x540, 1280x800, 1920x1080, 1.0/1.5 textScale, dark/light, missing & extreme aspect covers',
      (tester) async {
        SharedPreferences.setMockInitialValues({'app_language_code': 'en'});
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final tmpDir = Directory.systemTemp.createTempSync('lirvelo_cover_asp_');
        addTearDown(() => tmpDir.deleteSync(recursive: true));
        final wideCover = File(p.join(tmpDir.path, 'wide.png'))
          ..writeAsBytesSync(_solidPng(200, 40, [40, 140, 220, 255]));
        final tallCover = File(p.join(tmpDir.path, 'tall.png'))
          ..writeAsBytesSync(_solidPng(40, 200, [220, 90, 50, 255]));

        final unicodeTitle =
            'Çok Uzun Başlık — 日本語タイトル — Extended Symphony No. 9 in D Minor 🎶';
        final tracks = [
          _track(id: 1, title: unicodeTitle, coverPath: null),
          _track(id: 2, title: unicodeTitle, coverPath: wideCover.path),
          _track(id: 3, title: unicodeTitle, coverPath: tallCover.path),
        ];

        final matrix = [
          (size: const Size(800, 540), scale: 1.5, brightness: Brightness.dark),
          (size: const Size(1280, 800), scale: 1.0, brightness: Brightness.light),
          (size: const Size(1920, 1080), scale: 1.5, brightness: Brightness.dark),
        ];

        for (final m in matrix) {
          tester.view.physicalSize = m.size;
          final tokens = LirveloThemePalette.wada255.forBrightness(m.brightness);
          final t = tracks[matrix.indexOf(m)];
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                libraryProvider.overrideWith(_StubLibraryController.new),
                playbackControllerProvider.overrideWith(
                  () => _SpyPlaybackController(
                    PlaybackStateData(
                      currentTrack: t,
                      queue: tracks,
                      currentIndex: matrix.indexOf(m),
                    ),
                  ),
                ),
                lyricsControllerProvider.overrideWith(
                  () => _SpyLyricsController(LyricsState(trackId: t.id)),
                ),
              ],
              child: MaterialApp(
                theme: tokens.toThemeDataFor(m.brightness),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: TextScaler.linear(m.scale)),
                  child: child!,
                ),
                home: Scaffold(
                  body: DesktopNowPlayingOverlay(
                    artworkKey: GlobalKey(),
                    onClose: () {},
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final container = ProviderScope.containerOf(
            tester.element(find.byType(DesktopNowPlayingOverlay)),
          );
          for (final style in NowPlayingStyle.values) {
            await container
                .read(appSettingsProvider.notifier)
                .setNowPlayingStyle(style);
            await tester.pumpAndSettle();
            expect(
              find.byKey(const Key('desktop_np_volume_control')),
              findsOneWidget,
              reason: 'Missing shared volume control in $style at ${m.size}',
            );
            expect(tester.takeException(), isNull);
          }
        }
      },
    );
  });

  group('4. Minimalist centered desktop lyrics 5-state distinction', () {
    Future<void> pumpLyricsState(
      WidgetTester tester, {
      required LyricsState lyricsState,
      required bool consent,
      required _SpyLyricsController controller,
      AppLanguage lang = AppLanguage.en,
    }) async {
      SharedPreferences.setMockInitialValues({'app_language_code': lang.name});
      setOnlineConsentForTest(consent);
      final track = _track(id: 77, title: 'Nights');
      final tokens = LirveloThemePalette.wada255.dark;

      await tester.pumpWidget(
        ProviderScope(
          key: ObjectKey(controller),
          overrides: [
            playbackControllerProvider.overrideWith(
              () => _SpyPlaybackController(
                PlaybackStateData(
                  currentTrack: track,
                  queue: [track],
                  currentIndex: 0,
                ),
              ),
            ),
            lyricsControllerProvider.overrideWith(() => controller),
          ],
          child: MaterialApp(
            theme: tokens.toThemeData(),
            builder: (_, child) => LirveloToast(child: child!),
            home: const Scaffold(body: SyncedLyricsView(desktopExpanded: true)),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets(
      'strictly distinguishes loading, instrumental, error (+retry), consent-off, not-found, and top-right menu',
      (tester) async {
        final stringsEn = AppStrings(AppLanguage.en);

        // 1. Loading
        final loadingCtrl = _SpyLyricsController(
          const LyricsState(trackId: 77, isLoading: true),
        );
        await pumpLyricsState(
          tester,
          lyricsState: loadingCtrl.build(),
          consent: true,
          controller: loadingCtrl,
        );
        expect(find.byKey(const Key('lyrics_loading_view')), findsOneWidget);
        expect(find.text(stringsEn.lyricsLoadingLabel), findsOneWidget);

        // 2. Known instrumental
        final instCtrl = _SpyLyricsController(
          const LyricsState(
            trackId: 77,
            lyrics: rust_lyrics.LyricsResult(
              trackId: 77,
              lines: [],
              plainText: null,
              isSynced: false,
              isInstrumental: true,
              source: 'manual_instrumental',
            ),
          ),
        );
        await pumpLyricsState(
          tester,
          lyricsState: instCtrl.build(),
          consent: true,
          controller: instCtrl,
        );
        expect(
          find.byKey(const Key('lyrics_instrumental_view')),
          findsOneWidget,
        );
        expect(find.text(stringsEn.instrumentalTrackTitle), findsOneWidget);

        // 3. Error + Retry
        final errCtrl = _SpyLyricsController(
          const LyricsState(trackId: 77, error: 'network timeout'),
        );
        await pumpLyricsState(
          tester,
          lyricsState: errCtrl.build(),
          consent: true,
          controller: errCtrl,
        );
        expect(find.byKey(const Key('lyrics_error_view')), findsOneWidget);
        await tester.tap(find.byKey(const Key('lyrics_error_retry_btn')));
        await tester.pumpAndSettle();
        expect(errCtrl.refreshCalls, 1);

        // 4. Online consent disabled
        final consentCtrl = _SpyLyricsController(
          const LyricsState(trackId: 77),
        );
        await pumpLyricsState(
          tester,
          lyricsState: consentCtrl.build(),
          consent: false,
          controller: consentCtrl,
        );
        expect(
          find.byKey(const Key('lyrics_consent_required_view')),
          findsOneWidget,
        );
        expect(find.text(stringsEn.instrumentalTrackTitle), findsNothing);

        // 5. Not found (consent granted, no error, no lyrics) + top-right menu
        final notFoundCtrl = _SpyLyricsController(
          const LyricsState(trackId: 77),
        );
        await pumpLyricsState(
          tester,
          lyricsState: notFoundCtrl.build(),
          consent: true,
          controller: notFoundCtrl,
        );
        expect(find.byKey(const Key('lyrics_not_found_view')), findsOneWidget);
        expect(find.text(stringsEn.lyricsNotFoundTitle), findsOneWidget);
        expect(find.text(stringsEn.instrumentalTrackTitle), findsNothing);

        await tester.tap(find.byKey(const Key('lyrics_desktop_actions_menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(stringsEn.markAsInstrumental));
        await tester.pumpAndSettle();
        expect(notFoundCtrl.markedInstrumental, [77]);
        expect(
          find.byKey(const Key('lyrics_instrumental_view')),
          findsOneWidget,
        );
      },
    );
  });

  group('5. Desktop Now Playing keyboard shortcuts & shared volume', () {
    testWidgets(
      'handles arrow navigation (no repeat), arrow volume +/-5% (repeat allowed), M, Space, Esc, focus guards, and preserves Ctrl/Shift shell shortcuts',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'app_language_code': 'en',
          'desktop_right_open': false,
        });
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final track = _track(id: 1, title: 'Track A', coverPath: 'a.jpg');
        final track2 = _track(id: 2, title: 'Track B', coverPath: 'b.jpg');
        final spyPlayback = _SpyPlaybackController(
          PlaybackStateData(
            currentTrack: track,
            queue: [
              track,
              track2,
              _track(id: 3, title: 'Track C', coverPath: 'c.jpg'),
            ],
            currentIndex: 0,
            volume: 0.5,
          ),
        );
        final tokens = LirveloThemePalette.wada255.dark;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(_StubLibraryController.new),
              playbackControllerProvider.overrideWith(() => spyPlayback),
              desktopRootsProvider.overrideWith(() => _FixedRootsNotifier([])),
              lyricsControllerProvider.overrideWith(
                () => _SpyLyricsController(const LyricsState(trackId: 1)),
              ),
            ],
            child: MaterialApp(
              theme: tokens.toThemeData(),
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
        await tester.pumpAndSettle();

        // Shell Ctrl+Right / Shift+Right work before opening overlay
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        expect(spyPlayback.nextCalls, 1);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        expect(spyPlayback.seekCalls.length, 1);

        // Open expanded Now Playing overlay
        final strings = AppStrings(AppLanguage.en);
        await tester.tap(find.byTooltip(strings.desktopNowPlayingTooltip));
        await tester.pumpAndSettle();
        expect(find.byType(DesktopNowPlayingOverlay), findsOneWidget);

        Future<void> rendered(String letter) async {
          await tester.pumpAndSettle();
          final overlay = find.byType(DesktopNowPlayingOverlay);
          expect(
            find.descendant(of: overlay, matching: find.text('Track $letter')),
            findsWidgets,
          );
          expect(
            find.descendant(
              of: overlay,
              matching: find.byWidgetPredicate(
                (w) =>
                    w is ArtworkThumbnail &&
                    w.coverPath == '${letter.toLowerCase()}.jpg',
              ),
            ),
            findsWidgets,
          );
        }

        await rendered('B');
        // Left / Right arrow: Down triggers once, Repeat is ignored
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(spyPlayback.nextCalls, 2);
        await rendered('C');

        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(spyPlayback.previousCalls, 1);
        await rendered('B');

        // Up / Down arrow: both Down and Repeat adjust in-app volume by +/- 5%
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowUp);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(spyPlayback.volumeCalls.take(2), [0.55, 0.60]);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(spyPlayback.volumeCalls.last, 0.55);

        // M toggles mute, Space toggles play/pause
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyM);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyM);
        await tester.pump();
        expect(spyPlayback.toggleMuteCalls, 1);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(spyPlayback.togglePlayPauseCalls, 1);

        final nextIcon = find.descendant(
          of: find.byType(DesktopNowPlayingOverlay),
          matching: find.byIcon(Icons.skip_next_rounded),
        );
        final nextNode = Focus.of(tester.element(nextIcon));
        nextNode.requestFocus();
        await tester.pump();
        expect(nextNode.hasPrimaryFocus, isTrue);
        for (final key in [
          LogicalKeyboardKey.enter,
          LogicalKeyboardKey.space,
          LogicalKeyboardKey.arrowRight,
        ]) {
          final count = spyPlayback.nextCalls;
          await tester.sendKeyEvent(key);
          await rendered('C');
          expect(spyPlayback.nextCalls, count + 1);
          expect(spyPlayback.togglePlayPauseCalls, 1);
          final prev = spyPlayback.previousCalls;
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          await rendered('B');
          expect(spyPlayback.previousCalls, prev + 1);
        }
        // Slider focus guard: arrow keys must not trigger overlay shortcut when Slider owns focus
        final sliderNode = FocusManager.instance.rootScope.descendants
            .firstWhere(
              (node) =>
                  node.context?.findAncestorWidgetOfExactType<Slider>() != null,
            );
        sliderNode.requestFocus();
        await tester.pump();
        expect(FocusManager.instance.primaryFocus, sliderNode);
        final nextBeforeSlider = spyPlayback.nextCalls;
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(spyPlayback.nextCalls, nextBeforeSlider);

        // Dialog focus guard: open MetadataEditorDialog (which also has TextFields)
        await tester.tap(find.byKey(const Key('desktop_np_edit_metadata_btn')));
        await tester.pumpAndSettle();
        final nextBeforeDialog = spyPlayback.nextCalls;
        final muteBeforeDialog = spyPlayback.toggleMuteCalls;
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyM);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyM);
        await tester.pump();
        expect(spyPlayback.nextCalls, nextBeforeDialog);
        expect(spyPlayback.toggleMuteCalls, muteBeforeDialog);
        expect(find.byType(DesktopNowPlayingOverlay), findsOneWidget);

        // Dismiss dialog, then Esc closes expanded Now Playing
        Navigator.of(tester.element(find.byType(Dialog))).pop();
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(DesktopNowPlayingOverlay), findsNothing);
      },
    );
  });
}
