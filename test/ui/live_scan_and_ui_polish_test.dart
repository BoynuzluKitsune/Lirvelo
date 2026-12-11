import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/library/library_tab.dart';
import 'package:lirvelo/ui/onboarding/onboarding_screen.dart';
import 'package:lirvelo/ui/playlists/playlists_tab.dart';

class _StubLibraryController extends LibraryController {
  _StubLibraryController(this._state);
  final LibraryState _state;

  @override
  Future<LibraryState> build() async => _state;

  @override
  Future<void> scan() async {}

  @override
  Future<void> requestPermission() async {}
}

class _StubPlaybackController extends PlaybackController {
  @override
  Future<PlaybackStateData> build() async => const PlaybackStateData();
}

class _PreviewCanvas extends Fake implements Canvas {
  final ink = <Rect>[];
  Rect? waveBounds;

  @override
  void drawPath(Path path, Paint paint) {
    waveBounds = path.getBounds();
    ink.add(waveBounds!.inflate(paint.strokeWidth / 2));
  }

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) =>
      ink.add(Rect.fromPoints(p1, p2).inflate(paint.strokeWidth / 2));

  @override
  void drawRRect(RRect rect, Paint paint) => ink.add(rect.outerRect);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'library format and duration align across incomplete rows at large text size',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(320, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final container = ProviderContainer(
        overrides: [
          libraryProvider.overrideWith(
            () => _StubLibraryController(
              const LibraryState(
                permission: 'granted',
                tracks: [
                  rust.Track(
                    id: 1,
                    path: '/music/a',
                    title: 'A',
                    artist: 'A long artist name with an album',
                    album: 'First album',
                    format: 'FLAC',
                    durationMs: 210000,
                    fileSize: 100,
                    fileModified: 0,
                    addedAt: 0,
                    playCount: 0,
                  ),
                  rust.Track(
                    id: 2,
                    path: '/music/b',
                    title: 'B',
                    fileSize: 100,
                    fileModified: 0,
                    addedAt: 0,
                    playCount: 0,
                  ),
                  rust.Track(
                    id: 3,
                    path: '/music/c',
                    title: 'C',
                    format: 'OPUS',
                    durationMs: 135000,
                    fileSize: 100,
                    fileModified: 0,
                    addedAt: 0,
                    playCount: 0,
                  ),
                ],
              ),
            ),
          ),
          playbackControllerProvider.overrideWith(_StubPlaybackController.new),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.light
                .copyWith(showFormatBadges: true, showTrackDuration: true)
                .toThemeData(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.8)),
              child: child!,
            ),
            home: const Scaffold(body: LibraryTab()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('FLAC')).dx,
        tester.getTopLeft(find.text('OPUS')).dx,
      );
      expect(
        tester.getTopRight(find.text('03:30')).dx,
        tester.getTopRight(find.text('02:15')).dx,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'onboarding squiggly preview keeps its full stroke and thumb in bounds',
    (tester) async {
      SharedPreferences.setMockInitialValues({'app_language_code': 'en'});
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: LirveloThemePalette.wada255.dark
                .copyWith(progressBarStyle: ProgressBarStyle.squiggly)
                .toThemeData(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.2)),
              child: child!,
            ),
            home: const OnboardingScreen(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 350));
      final preview = find.byKey(const Key('onboarding_squiggly_preview'));
      final size = tester.getSize(preview);
      final canvas = _PreviewCanvas();
      tester.widget<CustomPaint>(preview).painter!.paint(canvas, size);
      expect(canvas.waveBounds!.height, greaterThan(6));
      for (final bounds in canvas.ink) {
        expect(bounds.top, greaterThanOrEqualTo(2));
        expect(bounds.bottom, lessThanOrEqualTo(size.height - 2));
        expect(bounds.left, greaterThanOrEqualTo(0));
        expect(bounds.right, lessThanOrEqualTo(size.width));
      }
    },
  );

  group('Live Scan Counter UI (LibraryTab & OnboardingScreen)', () {
    testWidgets(
      'LibraryTab shows live scanning counter instead of 0 şarkı while scanning',
      (tester) async {
        SharedPreferences.setMockInitialValues({'app_language_code': 'tr'});
        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(
              () => _StubLibraryController(
                const LibraryState(
                  permission: 'granted',
                  scanning: true,
                  processed: 148,
                  total: 420,
                  found: 145,
                ),
              ),
            ),
            playbackControllerProvider.overrideWith(
              _StubPlaybackController.new,
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              themeAnimationDuration: Duration.zero,
              theme: LirveloThemePalette.wada255.tokens.toThemeData(),
              home: const Scaffold(body: LibraryTab()),
            ),
          ),
        );
        await tester.pump();

        expect(
          find.byKey(const Key('library_live_scan_banner')),
          findsOneWidget,
        );
        expect(
          find.text('Taranıyor: 148 / 420 şarkı'),
          findsAtLeastNWidgets(2),
        );
        expect(find.text('0 şarkı'), findsNothing);
        expect(find.text('35%'), findsOneWidget);
      },
    );

    testWidgets(
      'OnboardingScreen shows interactive preview in Step 1 and live scan progress in Step 2',
      (tester) async {
        SharedPreferences.setMockInitialValues({'app_language_code': 'tr'});
        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(
              () => _StubLibraryController(
                const LibraryState(
                  permission: 'granted',
                  scanning: true,
                  processed: 148,
                  total: 420,
                  found: 148,
                ),
              ),
            ),
            playbackControllerProvider.overrideWith(
              _StubPlaybackController.new,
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
                  themeAnimationDuration: Duration.zero,
                  theme: tokens.toThemeDataFor(Brightness.light),
                  darkTheme: tokens.toThemeDataFor(Brightness.dark),
                  themeMode: tokens.themeMode,
                  home: const OnboardingScreen(),
                );
              },
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        // Step 1 shows live interactive preview immediately
        expect(
          find.byKey(const Key('onboarding_preview_card')),
          findsOneWidget,
        );

        // Step 1 -> Step 2 shows live scan progress
        await tester.tap(find.byKey(const Key('onboarding_next_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.byKey(const Key('onboarding_live_scan_card')),
          findsOneWidget,
        );
        expect(find.text('Taranıyor: 148 / 420 şarkı'), findsOneWidget);
        expect(find.text('35%'), findsOneWidget);
      },
    );
  });

  group('PlaylistsTab Modern UI', () {
    testWidgets('renders smart cards and opens validated New Playlist dialog', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer(
        overrides: [
          playbackControllerProvider.overrideWith(_StubPlaybackController.new),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            themeAnimationDuration: Duration.zero,
            theme: LirveloThemePalette.wada255.tokens.toThemeData(),
            home: const PlaylistsTab(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 150));

      expect(find.byKey(const Key('playlists_new_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('playlists_new_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
    });
  });
}
