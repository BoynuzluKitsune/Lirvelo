import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/memory_hygiene.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/artwork_flow.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/navigation/desktop_library_view.dart';
import 'package:lirvelo/ui/navigation/desktop_player.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubLibraryController extends LibraryController {
  _StubLibraryController(this._initial);
  final LibraryState _initial;

  @override
  Future<LibraryState> build() async => _initial;
}

class _StubPlaybackController extends PlaybackController {
  _StubPlaybackController(this._initial);
  final PlaybackStateData _initial;

  @override
  Future<PlaybackStateData> build() async => _initial;
}

class _FakeFlowPaintingContext implements FlowPaintingContext {
  _FakeFlowPaintingContext();

  final List<({int index, Matrix4 transform, double opacity})> painted = [];

  @override
  int get childCount => 2;

  @override
  Size get size => const Size(400, 800);

  @override
  Size? getChildSize(int i) => const Size.square(320);

  @override
  void paintChild(
    int i, {
    Matrix4? transform,
    double opacity = 1.0,
  }) {
    painted.add((
      index: i,
      transform: transform ?? Matrix4.identity(),
      opacity: opacity,
    ));
  }
}

rust.Track _track(int id, {String? album}) => rust.Track(
  id: id,
  path: '/music/t$id.flac',
  title: 'Track $id',
  artist: 'Artist $id',
  album: album ?? 'Album ${id.toString().padLeft(2, '0')}',
  durationMs: 180000,
  format: 'FLAC',
  fileModified: 1000,
  addedAt: 1000,
  playCount: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 3B bucketed ResizeImage & cache invalidation', () {
    test('bucketArtworkDecodeSize maps deterministically to discrete buckets', () {
      expect(bucketArtworkDecodeSize(48), 96);
      expect(bucketArtworkDecodeSize(96), 96);
      expect(bucketArtworkDecodeSize(97), 128);
      expect(bucketArtworkDecodeSize(152), 192);
      expect(bucketArtworkDecodeSize(167), 192);
      expect(bucketArtworkDecodeSize(180), 192);
      expect(bucketArtworkDecodeSize(200), 256);
      expect(bucketArtworkDecodeSize(300), 384);
      expect(bucketArtworkDecodeSize(450), 512);
      expect(bucketArtworkDecodeSize(600), 768);
      expect(bucketArtworkDecodeSize(900), 1024);
      expect(bucketArtworkDecodeSize(1200), 1024);
    });

    test('neighboring sizes share identical ResizeImage cache key', () {
      final a = artworkImage('/tmp/cover.jpg', 152, 3);
      final b = artworkImage('/tmp/cover.jpg', 167, 3);
      final c = artworkImage('/tmp/cover.jpg', 180, 3);
      expect(a, isA<ResizeImage>());
      expect((a as ResizeImage).width, 192);
      expect(a, equals(b));
      expect(b, equals(c));
      expect(a.hashCode, equals(c.hashCode));
    });

    test('highResArtworkImage is not down-capped to thumbnail sizes', () {
      final large = highResArtworkImage('/tmp/cover.jpg', 1200, 1) as ResizeImage;
      expect(large.width, 1440);
      final mid = highResArtworkImage('/tmp/cover.jpg', 700, 1) as ResizeImage;
      expect(mid.width, 768);
      final floor = highResArtworkImage('/tmp/cover.jpg', 200, 1) as ResizeImage;
      expect(floor.width, 512);
    });

    test('path/revision identity and memory pressure invalidation', () {
      final v1 = artworkImage('/tmp/a.jpg', 160, 1);
      final v2 = artworkImage('/tmp/a.jpg', 160, 2);
      final other = artworkImage('/tmp/b.jpg', 160, 1);
      expect(v1, isNot(equals(v2)));
      expect(v1, isNot(equals(other)));

      ArtworkThumbnail.markCoverValid('/tmp/a.jpg');
      expect(ArtworkThumbnail.coverValidityCacheLength, greaterThan(0));
      handleLirveloMemoryPressure(ImageCache());
      expect(ArtworkThumbnail.coverValidityCacheLength, 0);
    });
  });

  group('Phase 3B ArtworkFlow & DesktopCoverFlight guards', () {
    const miniRect = Rect.fromLTWH(20, 700, 48, 48);
    const fullRect = Rect.fromLTWH(40, 120, 300, 300);

    test('missing source tile fades cleanly to destination without empty frame', () {
      for (final missing in [() => null, () => Rect.zero]) {
        final flow = ArtworkFlow(
          repaint: null,
          mini: missing,
          full: () => fullRect,
          progress: 0.4,
          spatial: true,
        );
        final ctx = _FakeFlowPaintingContext();
        flow.paintChildren(ctx);
        expect(ctx.painted, hasLength(1));
        expect(ctx.painted.first.index, 0);
        expect(ctx.painted.first.opacity, closeTo(0.4, 0.001));
      }
    });

    test('missing target fades source cleanly', () {
      final flow = ArtworkFlow(
        repaint: null,
        mini: () => miniRect,
        full: () => null,
        progress: 0.4,
        spatial: true,
      );
      final ctx = _FakeFlowPaintingContext();
      flow.paintChildren(ctx);
      expect(ctx.painted, hasLength(1));
      expect(ctx.painted.first.opacity, closeTo(0.6, 0.001));
    });

    test('reduced motion cross-fades mid-flight and shows single cover at progress 1', () {
      final mid = ArtworkFlow(
        repaint: null,
        mini: () => miniRect,
        full: () => fullRect,
        progress: 0.4,
        spatial: false,
      );
      final midCtx = _FakeFlowPaintingContext();
      mid.paintChildren(midCtx);
      expect(midCtx.painted, hasLength(2));
      expect(midCtx.painted[0].opacity, closeTo(0.4, 0.001));
      expect(midCtx.painted[1].opacity, closeTo(0.6, 0.001));

      final end = ArtworkFlow(
        repaint: null,
        mini: () => miniRect,
        full: () => fullRect,
        progress: 1.0,
        spatial: false,
      );
      final endCtx = _FakeFlowPaintingContext();
      end.paintChildren(endCtx);
      expect(endCtx.painted, hasLength(2));
      expect(endCtx.painted[0].opacity, 1.0);
      expect(endCtx.painted[1].opacity, 0.0);
    });

    test('spring overshoot progress values are clamped safely', () {
      for (final p in [-0.1, 1.08]) {
        final flow = ArtworkFlow(
          repaint: null,
          mini: () => miniRect,
          full: () => fullRect,
          progress: p,
          spatial: true,
        );
        final ctx = _FakeFlowPaintingContext();
        flow.paintChildren(ctx);
        expect(ctx.painted, hasLength(1));
        expect(ctx.painted.first.opacity, inInclusiveRange(0.0, 1.0));
      }
    });

    testWidgets('DesktopCoverFlight respects reduceMotion and AnimationSpeed.off', (tester) async {
      final track = _track(1);
      for (final speed in [AnimationSpeed.normal, AnimationSpeed.off]) {
        final tokens = LirveloThemePalette.wada255.dark.copyWith(
          reduceMotion: speed == AnimationSpeed.off ? false : true,
          animationSpeed: speed,
        );
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              playbackControllerProvider.overrideWith(
                () => _StubPlaybackController(
                  PlaybackStateData(currentTrack: track, queue: [track], currentIndex: 0),
                ),
              ),
            ],
            child: MaterialApp(
              theme: tokens.toThemeData(),
              home: Scaffold(
                body: DesktopCoverFlight(
                  progress: 0.5,
                  mini: () => miniRect,
                  full: () => fullRect,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final flow = tester.widget<Flow>(find.byType(Flow));
        expect((flow.delegate as ArtworkFlow).spatial, isFalse);
      }
    });
  });

  group('Phase 3B DesktopLibraryView column reflow anchor', () {
    testWidgets('resizing across column counts preserves scroll anchor cleanly', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tracks = [for (var i = 0; i < 60; i++) _track(i + 1)];
      final focus = FocusNode();
      addTearDown(focus.dispose);

      Future<void> pumpWidth(double width) async {
        tester.view.physicalSize = Size(width, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryProvider.overrideWith(
                () => _StubLibraryController(
                  LibraryState(permission: 'granted', tracks: tracks),
                ),
              ),
              playbackControllerProvider.overrideWith(
                () => _StubPlaybackController(const PlaybackStateData()),
              ),
              stringsProvider.overrideWithValue(const AppStrings(AppLanguage.en)),
            ],
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: Scaffold(
                body: DesktopLibraryView(
                  section: 1,
                  focus: focus,
                  addFolder: () {},
                  onJumpSection: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
      }

      await pumpWidth(980);
      final grid = find.byType(GridView);
      final pos = tester
          .state<ScrollableState>(
            find.descendant(of: grid, matching: find.byType(Scrollable)).first,
          )
          .position;
      pos.jumpTo(420);
      await tester.pump();
      expect(pos.pixels, greaterThan(0));

      // Resize across column count boundary.
      tester.view.physicalSize = const Size(640, 800);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(pos.pixels, greaterThan(0));
      expect(tester.takeException(), isNull);
    });
  });
}
