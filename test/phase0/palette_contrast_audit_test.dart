import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/navigation/desktop_player.dart';
import 'package:lirvelo/ui/now_playing/now_playing_scrim.dart';
import 'package:material_ui/material_ui.dart';

double _contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final lighter = math.max(la, lb);
  final darker = math.min(la, lb);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  test('audits all 30 static Sanzo Wada variants (Light / Dark / AMOLED) and documents baseline failures', () {
    const representativeArtwork = <Color>[
      Color(0xFF000000), // Pure black
      Color(0xFFFFFFFF), // Pure white
      Color(0xFFD91E36), // Saturated crimson
      Color(0xFF1B4FD8), // Saturated cobalt
      Color(0xFFE69F00), // Saturated amber
      Color(0xFF009E73), // Saturated emerald
      Color(0xFFC71585), // Saturated magenta
    ];

    final accentTextFailures = <String>[];
    final accentLargeFailures = <String>[];
    final borderUiFailures = <String>[];

    for (final palette in LirveloThemePalette.all) {
      final variants = <(String, LirveloThemeTokens)>[
        ('light', palette.light),
        ('dark', palette.dark),
        (
          'amoled',
          palette.dark.copyWith(isPureBlack: true).applyPureBlackIfNeeded(),
        ),
      ];

      for (final (modeName, tokens) in variants) {
        final id = '${palette.id}/$modeName';

        // Core normal text MUST always pass WCAG AA >= 4.5:1 across all 30 variants.
        expect(
          _contrastRatio(tokens.textColor, tokens.backgroundColor),
          greaterThanOrEqualTo(4.5),
          reason: '$id text/background',
        );
        expect(
          _contrastRatio(tokens.textColor, tokens.surfaceColor),
          greaterThanOrEqualTo(4.5),
          reason: '$id text/surface',
        );
        expect(
          _contrastRatio(tokens.textColor, tokens.elevatedSurfaceColor),
          greaterThanOrEqualTo(4.5),
          reason: '$id text/elevatedSurface',
        );
        expect(
          _contrastRatio(tokens.subtextColor, tokens.backgroundColor),
          greaterThanOrEqualTo(4.5),
          reason: '$id subtext/background',
        );
        expect(
          _contrastRatio(tokens.subtextColor, tokens.surfaceColor),
          greaterThanOrEqualTo(4.5),
          reason: '$id subtext/surface',
        );
        expect(
          _contrastRatio(tokens.subtextColor, tokens.elevatedSurfaceColor),
          greaterThanOrEqualTo(4.5),
          reason: '$id subtext/elevatedSurface',
        );
        expect(
          _contrastRatio(tokens.onAccentColor, tokens.accentColor),
          greaterThanOrEqualTo(4.5),
          reason: '$id onAccent/accent',
        );

        // Alpha-composited selected pill surfaces (0.16 & 0.22 over surfaceColor).
        final pill16 = Color.alphaBlend(
          tokens.accentColor.withValues(alpha: 0.16),
          tokens.surfaceColor,
        );
        final pill22 = Color.alphaBlend(
          tokens.accentColor.withValues(alpha: 0.22),
          tokens.surfaceColor,
        );

        final accentChecks = <String, double>{
          'bg': _contrastRatio(tokens.accentColor, tokens.backgroundColor),
          'surface': _contrastRatio(tokens.accentColor, tokens.surfaceColor),
          'elevated': _contrastRatio(
            tokens.accentColor,
            tokens.elevatedSurfaceColor,
          ),
          'pill16': _contrastRatio(tokens.accentColor, pill16),
          'pill22': _contrastRatio(tokens.accentColor, pill22),
        };

        for (final entry in accentChecks.entries) {
          if (entry.value < 4.5) {
            accentTextFailures.add(
              '$id accent/${entry.key}=${entry.value.toStringAsFixed(2)}',
            );
          }
          if (entry.value < 3.0) {
            accentLargeFailures.add(
              '$id accent/${entry.key}=${entry.value.toStringAsFixed(2)}',
            );
          }
        }

        final borderBg = _contrastRatio(
          tokens.borderColor,
          tokens.backgroundColor,
        );
        if (borderBg < 3.0) {
          borderUiFailures.add('$id border/bg=${borderBg.toStringAsFixed(2)}');
        }

        // Scrims & desktop sidebar atmosphere over representative covers.
        if (modeName != 'amoled') {
          for (final cover in representativeArtwork) {
            final fullBleed = FullBleedScrimSpec.resolve(tokens, null);
            final worstFullBleedBg = compositeScrimOver(cover, [
              fullBleed.tintWash,
              fullBleed.deckScrimStart,
            ]);
            expect(
              _contrastRatio(fullBleed.primaryFg, worstFullBleedBg),
              greaterThanOrEqualTo(4.5),
              reason: '$id fullBleed primaryFg over $cover',
            );

            final mesh = AmbientMeshColorSpec.fromPalette(
              tokens: tokens,
              palette: null,
              fallbackSpotColor: cover,
            );
            final meshBg = compositeScrimOver(cover, [
              mesh.tintWash,
              mesh.veil,
            ]);
            expect(
              _contrastRatio(mesh.primaryFg, meshBg),
              greaterThanOrEqualTo(4.5),
              reason: '$id ambientMesh primaryFg over $cover',
            );
          }

          final sidebar = resolveDesktopSidebarAtmosphere(
            tokens: tokens,
            style: NowPlayingStyle.ambientMesh,
            palette: null,
            highContrast: false,
          );
          expect(
            _contrastRatio(tokens.textColor, sidebar.worstCompositedBg),
            greaterThanOrEqualTo(4.5),
            reason: '$id desktopSidebar textColor/worstCompositedBg',
          );
        }
      }
    }

    debugPrint(
      'CONTRAST_AUDIT_SUMMARY: '
      'accent<4.5=${accentTextFailures.length} '
      'accent<3.0=${accentLargeFailures.length} '
      'border<3.0=${borderUiFailures.length}',
    );
    for (final f in accentLargeFailures) {
      debugPrint('  LARGE_FAIL: $f');
    }
    for (final f in accentTextFailures) {
      debugPrint('  ACCENT_FAIL: $f');
    }

    // Guard against NEW regressions beyond documented Phase 0 baseline.
    expect(
      accentTextFailures.length,
      lessThanOrEqualTo(39),
      reason:
          'Unexpected <4.5:1 accent contrast failure beyond Phase 0 baseline: '
          '$accentTextFailures',
    );
    expect(
      accentLargeFailures.every(
        (f) => f.startsWith('wada_331/dark') || f.startsWith('wada_288/light'),
      ),
      isTrue,
      reason: 'Unexpected <3.0:1 accent contrast failure: $accentLargeFailures',
    );
    expect(borderUiFailures.length, 30);
  });
}
