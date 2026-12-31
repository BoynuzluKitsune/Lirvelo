import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/playlist_artwork_collage.dart';
import 'package:lirvelo/ui/playlists/playlists_tab.dart'
    show formatPlaylistTotalDuration;

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: LirveloThemePalette.wada255.tokens.toThemeData(),
    home: Scaffold(body: Center(child: child)),
  );
}

void main() {
  group('extractUniqueCovers', () {
    test('deduplicates, strips blanks, and caps at maxCount', () {
      final result = extractUniqueCovers([
        null,
        '',
        '   ',
        '/covers/a.jpg',
        '/covers/a.jpg',
        '/covers/b.jpg',
        '/covers/c.jpg',
        '/covers/d.jpg',
        '/covers/e.jpg',
      ]);

      expect(result, [
        '/covers/a.jpg',
        '/covers/b.jpg',
        '/covers/c.jpg',
        '/covers/d.jpg',
      ]);
    });
  });

  group('PlaylistArtworkCollage widget fallbacks', () {
    final tokens = LirveloThemePalette.wada255.tokens;

    testWidgets('0 covers renders fallback icon and 0 Image widgets', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          PlaylistArtworkCollage(
            coverPaths: const [],
            size: 64,
            tokens: tokens,
          ),
        ),
      );

      expect(find.byIcon(Icons.queue_music_rounded), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('1 cover renders single full-bleed Image', (tester) async {
      await tester.pumpWidget(
        _wrap(
          PlaylistArtworkCollage(
            coverPaths: const ['/tmp/cover1.jpg', '/tmp/cover1.jpg'],
            size: 64,
            tokens: tokens,
          ),
        ),
      );

      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets('2 covers renders 2-column vertical split layout', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          PlaylistArtworkCollage(
            coverPaths: const ['/tmp/c1.jpg', '/tmp/c2.jpg'],
            size: 64,
            tokens: tokens,
          ),
        ),
      );

      final images = find.byType(Image);
      expect(images, findsNWidgets(2));

      final leftRect = tester.getRect(images.at(0));
      final rightRect = tester.getRect(images.at(1));
      expect(leftRect.top, closeTo(rightRect.top, 0.5));
      expect(leftRect.height, closeTo(rightRect.height, 0.5));
      expect(leftRect.left, lessThan(rightRect.left));
      expect(leftRect.width, closeTo(rightRect.width, 0.5));
    });

    testWidgets('3 covers renders 3 balanced Image tiles', (tester) async {
      await tester.pumpWidget(
        _wrap(
          PlaylistArtworkCollage(
            coverPaths: const ['/tmp/c1.jpg', '/tmp/c2.jpg', '/tmp/c3.jpg'],
            size: 64,
            tokens: tokens,
          ),
        ),
      );

      expect(find.byType(Image), findsNWidgets(3));
    });

    testWidgets('4+ covers renders 2x2 grid capped at 4 Image tiles', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          PlaylistArtworkCollage(
            coverPaths: const [
              '/tmp/c1.jpg',
              '/tmp/c2.jpg',
              '/tmp/c3.jpg',
              '/tmp/c4.jpg',
              '/tmp/c5.jpg',
            ],
            size: 64,
            tokens: tokens,
          ),
        ),
      );

      expect(find.byType(Image), findsNWidgets(4));
    });

    testWidgets(
      'uses revisioned ResizeImage wrapper instead of raw FileImage',
      (tester) async {
        await tester.pumpWidget(
          _wrap(
            PlaylistArtworkCollage(
              coverPaths: const ['/tmp/rev_cover.jpg'],
              cacheRevision: 7,
              size: 64,
              tokens: tokens,
            ),
          ),
        );
        final img1 = tester.widget<Image>(find.byType(Image));
        expect(img1.image, isA<ResizeImage>());
        expect(img1.key, const ValueKey('collage_/tmp/rev_cover.jpg_7'));

        await tester.pumpWidget(
          _wrap(
            PlaylistArtworkCollage(
              coverPaths: const ['/tmp/rev_cover.jpg'],
              cacheRevision: 8,
              size: 64,
              tokens: tokens,
            ),
          ),
        );
        final img2 = tester.widget<Image>(find.byType(Image));
        expect(img2.image, isA<ResizeImage>());
        expect(img2.image, isNot(equals(img1.image)));
        expect(img2.key, const ValueKey('collage_/tmp/rev_cover.jpg_8'));
      },
    );
  });

  group('formatPlaylistTotalDuration', () {
    test('formats seconds, minutes, and hours cleanly in TR and EN', () {
      expect(formatPlaylistTotalDuration(0, isTurkish: true), '');
      expect(formatPlaylistTotalDuration(45000, isTurkish: true), '45 sn');
      expect(formatPlaylistTotalDuration(45000, isTurkish: false), '45s');
      expect(formatPlaylistTotalDuration(15 * 60000, isTurkish: true), '15 dk');
      expect(
        formatPlaylistTotalDuration(15 * 60000, isTurkish: false),
        '15 min',
      );
      expect(
        formatPlaylistTotalDuration(95 * 60000, isTurkish: true),
        '1sa 35dk',
      );
      expect(
        formatPlaylistTotalDuration(95 * 60000, isTurkish: false),
        '1h 35m',
      );
    });
  });
}
