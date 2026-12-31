import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/backup_files.dart';
import 'package:lirvelo/core/backup_validator.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/components/waveform_seekbar.dart';
import 'package:lirvelo/ui/navigation/desktop_player.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _RecordingPlaybackNotifier extends PlaybackController {
  _RecordingPlaybackNotifier(this._initial);
  PlaybackStateData _initial;
  final seeks = <Duration>[];

  @override
  Future<PlaybackStateData> build() async => _initial;

  void setTestState(PlaybackStateData next) {
    _initial = next;
    state = AsyncData(next);
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
  }
}

rust_lib.Track _track({int id = 1, int durationMs = 200000}) => rust_lib.Track(
  id: id,
  path: '/music/$id.flac',
  title: 'Track $id',
  artist: 'Artist',
  album: 'Album',
  durationMs: durationMs,
  format: 'flac',
  fileModified: 100,
  playCount: 0,
  addedAt: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Phase 6C.2: Shared time & ruler tick math', () {
    test('clamps fractions, handles NaN/infinity/zero duration, and formats time', () {
      expect(canSeekDuration(0), isFalse);
      expect(canSeekDuration(-100), isFalse);
      expect(canSeekDuration(1000), isTrue);

      expect(clampProgressFraction(-0.5), 0.0);
      expect(clampProgressFraction(1.7), 1.0);
      expect(clampProgressFraction(double.nan), 0.0);
      expect(clampProgressFraction(double.infinity), 0.0);
      expect(clampProgressFraction(0.42), 0.42);

      expect(progressFractionForMs(positionMs: 50000, durationMs: 200000), 0.25);
      expect(progressFractionForMs(positionMs: 50000, durationMs: 0), 0.0);
      expect(progressFractionForMs(positionMs: -10, durationMs: 200000), 0.0);
      expect(progressFractionForMs(positionMs: 300000, durationMs: 200000), 1.0);

      expect(fractionForLocalDx(dx: 100, width: 400), 0.25);
      expect(fractionForLocalDx(dx: -20, width: 400), 0.0);
      expect(fractionForLocalDx(dx: 500, width: 400), 1.0);
      expect(fractionForLocalDx(dx: 100, width: 0), 0.0);

      expect(durationMsForFraction(fraction: 0.5, durationMs: 180000), 90000);
      expect(durationMsForFraction(fraction: 1.5, durationMs: 180000), 180000);
      expect(durationMsForFraction(fraction: 0.5, durationMs: 0), 0);

      expect(semanticSeekStepFraction(durationMs: 200000, stepMs: 10000), 0.05);
      expect(semanticSeekStepFraction(durationMs: 0, stepMs: 10000), 0.0);
      expect(semanticSeekStepFraction(durationMs: 200000, stepMs: 0), 0.0);

      expect(formatSeekbarDurationMs(-5000), '0:00');
      expect(formatSeekbarDurationMs(65000), '1:05');
      expect(formatSeekbarDurationMs(3723000), '1:02:03');

      final ticks = AnalogRulerTickGeometry.tickCountForWidth(350);
      expect(ticks, 50);
      expect(AnalogRulerTickGeometry.isMajorTick(0), isTrue);
      expect(AnalogRulerTickGeometry.isMajorTick(5), isTrue);
      expect(AnalogRulerTickGeometry.isMajorTick(4), isFalse);
      expect(
        AnalogRulerTickGeometry.majorTickIndexForFraction(
          fraction: 0.0,
          tickCount: ticks,
        ),
        0,
      );
      expect(
        AnalogRulerTickGeometry.majorTickIndexForFraction(
          fraction: 0.2,
          tickCount: ticks,
        ),
        2,
      );
    });
  });

  group('Phase 6C.2: ProgressBarStyle serialization & backup compatibility', () {
    test('preserves legacy enum order and safely decodes unknown values', () {
      expect(ProgressBarStyle.values, const [
        ProgressBarStyle.thinLine,
        ProgressBarStyle.waveform,
        ProgressBarStyle.squiggly,
        ProgressBarStyle.segmented,
        ProgressBarStyle.analogRuler,
      ]);
      expect(ProgressBarStyle.thinLine.index, 0);
      expect(ProgressBarStyle.waveform.index, 1);
      expect(ProgressBarStyle.squiggly.index, 2);
      expect(ProgressBarStyle.segmented.index, 3);
      expect(ProgressBarStyle.analogRuler.index, 4);

      expect(ProgressBarStyle.decode(0), ProgressBarStyle.thinLine);
      expect(ProgressBarStyle.decode(3), ProgressBarStyle.segmented);
      expect(ProgressBarStyle.decode(4), ProgressBarStyle.analogRuler);
      expect(ProgressBarStyle.decode('analogRuler'), ProgressBarStyle.analogRuler);
      expect(ProgressBarStyle.decode('ruler'), ProgressBarStyle.analogRuler);
      expect(ProgressBarStyle.decode(99), ProgressBarStyle.thinLine);
      expect(ProgressBarStyle.decode(-1), ProgressBarStyle.thinLine);
      expect(ProgressBarStyle.decode('future_style_v9'), ProgressBarStyle.thinLine);
      expect(ProgressBarStyle.decode(null), ProgressBarStyle.thinLine);
    });

    test('ThemeController persists analogRuler and falls back cleanly on corrupt prefs', () async {
      SharedPreferences.setMockInitialValues({});
      final c1 = ProviderContainer();
      await c1
          .read(themeControllerProvider.notifier)
          .setProgressBarStyle(ProgressBarStyle.analogRuler);
      expect(
        c1.read(themeControllerProvider).progressBarStyle,
        ProgressBarStyle.analogRuler,
      );
      c1.dispose();

      final c2 = ProviderContainer();
      c2.read(themeControllerProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(
        c2.read(themeControllerProvider).progressBarStyle,
        ProgressBarStyle.analogRuler,
      );
      c2.dispose();

      SharedPreferences.setMockInitialValues({
        'theme_progress_style': 'corrupt_unknown',
      });
      final c3 = ProviderContainer();
      addTearDown(c3.dispose);
      c3.read(themeControllerProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(
        c3.read(themeControllerProvider).progressBarStyle,
        ProgressBarStyle.thinLine,
      );
    });

    test('BackupValidator allows, normalizes, and safely falls back theme_progress_style', () async {
      expect(
        BackupValidator.allowedSettingsKeys,
        contains('theme_progress_style'),
      );
      expect(
        BackupValidator.normalizeProgressBarStyle('analogRuler'),
        'analogRuler',
      );
      expect(BackupValidator.normalizeProgressBarStyle('ruler'), 'analogRuler');
      expect(BackupValidator.normalizeProgressBarStyle(4), 'analogRuler');
      expect(BackupValidator.normalizeProgressBarStyle(2), 'squiggly');
      expect(
        BackupValidator.normalizeProgressBarStyle('unknown_future'),
        'thinLine',
      );
      expect(BackupValidator.normalizeProgressBarStyle(999), 'thinLine');

      final dir = Directory.systemTemp.createTempSync('lirvelo_6c2_backup_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File(p.join(dir.path, 'sonea_settings_42.json'));
      await writeSettingsBackupAtomically(file, {
        'theme_progress_style': 'analogRuler',
      });
      final sanitized = await BackupValidator.validateAndSanitizeSettingsFile(
        file,
      );
      expect(sanitized['theme_progress_style'], 'analogRuler');

      final expected = const AppSettings().toJson();
      final inspected = BackupValidator.inspectSettingsMap(
        {'theme_progress_style': 'future_v9'},
        expected,
      );
      expect(inspected.settings['theme_progress_style'], 'thinLine');

      final legacy = BackupValidator.validateAndSanitizeSettingsJsonString(
        jsonEncode({'skipSeconds': 15}),
      );
      expect(legacy.containsKey('theme_progress_style'), isFalse);
      expect(legacy['skipSeconds'], 15);
    });
  });

  group('Phase 6C.2: Analog Ruler widget interactions', () {
    testWidgets(
      'renders Analog Ruler with zero idle tickers, tap seek, drag time pill, haptics, and cancel',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final haptics = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'HapticFeedback.vibrate') {
                haptics.add('${call.arguments}');
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        final seeks = <double>[];
        final tokens = LirveloThemePalette.wada255.dark;

        await tester.pumpWidget(
          MaterialApp(
            theme: tokens.toThemeData(),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 350,
                  child: WaveformSeekbar(
                    progress: 0.2,
                    duration: const Duration(minutes: 4),
                    style: ProgressBarStyle.analogRuler,
                    isPlaying: true,
                    tokens: tokens,
                    onSeek: seeks.add,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const Key('seekbar_analog_ruler_paint')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('seekbar_scrub_time_pill')), findsNothing);
        expect(tester.hasRunningAnimations, isFalse);

        // Tap seeks cleanly.
        final box = find.byType(WaveformSeekbar);
        await tester.tapAt(tester.getCenter(box));
        await tester.pump();
        expect(seeks.length, 1);
        expect(seeks.last, closeTo(0.5, 0.02));
        expect(find.byKey(const Key('seekbar_scrub_time_pill')), findsNothing);

        // Drag shows matte time pill and triggers selectionClick across 5th ticks.
        seeks.clear();
        haptics.clear();
        final topLeft = tester.getTopLeft(box);
        final gesture = await tester.startGesture(topLeft + const Offset(20, 24));
        await gesture.moveBy(const Offset(30, 0));
        await tester.pump();
        expect(find.byKey(const Key('seekbar_scrub_time_pill')), findsOneWidget);
        await gesture.moveBy(const Offset(180, 0));
        await tester.pump();
        expect(haptics, contains('HapticFeedbackType.selectionClick'));
        expect(find.byKey(const Key('seekbar_scrub_time_pill')), findsOneWidget);
        await gesture.up();
        await tester.pump();
        expect(seeks.length, 1);
        expect(find.byKey(const Key('seekbar_scrub_time_pill')), findsNothing);

        // Cancel emits zero seeks and clears pill.
        seeks.clear();
        final cancelGesture = await tester.startGesture(
          topLeft + const Offset(40, 24),
        );
        await cancelGesture.moveBy(const Offset(60, 0));
        await tester.pump();
        expect(find.byKey(const Key('seekbar_scrub_time_pill')), findsOneWidget);
        await cancelGesture.cancel();
        await tester.pump();
        expect(seeks, isEmpty);
        expect(find.byKey(const Key('seekbar_scrub_time_pill')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'aborts active scrub on track change mid-drag for both Analog Ruler and Thin Line',
      (tester) async {
        final trackA = _track(id: 1, durationMs: 200000);
        final trackB = _track(id: 2, durationMs: 120000);

        for (final style in [
          ProgressBarStyle.analogRuler,
          ProgressBarStyle.thinLine,
        ]) {
          final playback = _RecordingPlaybackNotifier(
            PlaybackStateData(
              currentTrack: trackA,
              queue: [trackA, trackB],
              currentIndex: 0,
              duration: const Duration(milliseconds: 200000),
              position: const Duration(milliseconds: 40000),
            ),
          );
          final container = ProviderContainer(
            overrides: [
              playbackControllerProvider.overrideWith(() => playback),
              stringsProvider.overrideWithValue(
                const AppStrings(AppLanguage.en),
              ),
            ],
          );
          addTearDown(container.dispose);
          await tester.runAsync(
            () => container.read(playbackControllerProvider.future),
          );

          await tester.pumpWidget(
            UncontrolledProviderScope(
              key: ValueKey('abort_${style.name}'),
              container: container,
              child: MaterialApp(
                theme: LirveloThemePalette.wada255.dark
                    .copyWith(progressBarStyle: style)
                    .toThemeData(),
                home: const Scaffold(
                  body: Center(
                    child: SizedBox(width: 320, child: IsolatedSeekBar()),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final target = style == ProgressBarStyle.thinLine
              ? find.byType(Slider)
              : find.byType(WaveformSeekbar);
          final gesture = await tester.startGesture(tester.getCenter(target));
          await gesture.moveBy(const Offset(80, 0));
          await tester.pump();

          // Switch active track while finger is still down.
          playback.setTestState(
            PlaybackStateData(
              currentTrack: trackB,
              queue: [trackA, trackB],
              currentIndex: 1,
              duration: const Duration(milliseconds: 120000),
              position: Duration.zero,
            ),
          );
          await tester.pump();
          await gesture.up();
          await tester.pump();

          expect(
            playback.seeks,
            isEmpty,
            reason: 'Stale seek emitted after track change in $style',
          );
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets(
      'disables seeking for zero duration and exposes Semantics increase/decrease for valid duration',
      (tester) async {
        final seeks = <double>[];
        final tokens = LirveloThemePalette.wada255.dark;

        // Zero duration: disabled.
        await tester.pumpWidget(
          MaterialApp(
            theme: tokens.toThemeData(),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 320,
                  child: WaveformSeekbar(
                    progress: 0.4,
                    duration: Duration.zero,
                    style: ProgressBarStyle.analogRuler,
                    isPlaying: false,
                    tokens: tokens,
                    onSeek: seeks.add,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.tapAt(tester.getCenter(find.byType(WaveformSeekbar)));
        await tester.pump();
        expect(seeks, isEmpty);
        final zeroSem = tester.getSemantics(find.byType(WaveformSeekbar));
        expect(zeroSem.flagsCollection.isEnabled.toBoolOrNull(), isFalse);

        // Valid duration: Semantics increase/decrease emit stepped seeks.
        final semanticsHandle = tester.ensureSemantics();
        await tester.pumpWidget(
          MaterialApp(
            theme: tokens.toThemeData(),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 320,
                  child: WaveformSeekbar(
                    progress: 0.5,
                    duration: const Duration(seconds: 200),
                    seekStep: const Duration(seconds: 10),
                    style: ProgressBarStyle.analogRuler,
                    isPlaying: false,
                    tokens: tokens,
                    onSeek: seeks.add,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final slider = find.bySemanticsLabel(
          const AppStrings(AppLanguage.en).seekbarLabel,
        );
        final semNode = tester.getSemantics(slider);
        semNode.owner!.performAction(semNode.id, SemanticsAction.increase);
        semNode.owner!.performAction(semNode.id, SemanticsAction.decrease);
        expect(seeks.length, 2);
        expect(seeks[0], closeTo(0.55, 0.001));
        expect(seeks[1], closeTo(0.45, 0.001));
        semanticsHandle.dispose();
      },
    );

    testWidgets('DesktopProgressTrack renders cleanly with analogRuler style', (
      tester,
    ) async {
      final tokens = LirveloThemePalette.wada255.dark.copyWith(
        progressBarStyle: ProgressBarStyle.analogRuler,
      );
      double? committed;
      await tester.pumpWidget(
        MaterialApp(
          theme: tokens.toThemeData(),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: DesktopProgressTrack(
                  value: 0.4,
                  enabled: true,
                  showThumb: true,
                  ruler: true,
                  tokens: tokens,
                  onChangeEnd: (v) => committed = v,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tapAt(
        tester.getCenter(find.byType(DesktopProgressTrack)) +
            const Offset(90, 0),
      );
      expect(committed, closeTo(0.75, 0.01));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'DesktopProgressTrack renders all 5 ProgressBarStyle modes using shared painters',
      (tester) async {
        final expectedKeys = <ProgressBarStyle, Key>{
          ProgressBarStyle.thinLine: const Key(
            'desktop_progress_thin_line_paint',
          ),
          ProgressBarStyle.waveform: const Key(
            'desktop_progress_waveform_paint',
          ),
          ProgressBarStyle.squiggly: const Key(
            'desktop_progress_squiggly_view',
          ),
          ProgressBarStyle.segmented: const Key(
            'desktop_progress_segmented_paint',
          ),
          ProgressBarStyle.analogRuler: const Key(
            'desktop_progress_analog_ruler_paint',
          ),
        };

        for (final style in ProgressBarStyle.values) {
          final tokens = LirveloThemePalette.wada255.dark.copyWith(
            progressBarStyle: style,
          );
          double? committed;
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey('desktop_track_${style.name}'),
              theme: tokens.toThemeData(),
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 360,
                    child: DesktopProgressTrack(
                      value: 0.4,
                      enabled: true,
                      showThumb: false,
                      ruler: true,
                      isPlaying: false,
                      tokens: tokens,
                      onChangeEnd: (v) => committed = v,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(
            find.byKey(expectedKeys[style]!),
            findsOneWidget,
            reason: 'Expected shared painter for $style',
          );
          if (style == ProgressBarStyle.thinLine) {
            final paint = tester.widget<CustomPaint>(
              find.byKey(expectedKeys[style]!),
            );
            expect(paint.painter, isA<ThinLineProgressPainter>());
          } else if (style == ProgressBarStyle.waveform) {
            final paint = tester.widget<CustomPaint>(
              find.byKey(expectedKeys[style]!),
            );
            expect(paint.painter, isA<WaveformPainter>());
          } else if (style == ProgressBarStyle.squiggly) {
            expect(find.byType(SquigglySeekbarView), findsOneWidget);
          } else if (style == ProgressBarStyle.segmented) {
            final paint = tester.widget<CustomPaint>(
              find.byKey(expectedKeys[style]!),
            );
            expect(paint.painter, isA<SegmentedProgressPainter>());
          } else if (style == ProgressBarStyle.analogRuler) {
            final paint = tester.widget<CustomPaint>(
              find.byKey(expectedKeys[style]!),
            );
            expect(paint.painter, isA<AnalogRulerProgressPainter>());
          }
          expect(
            tester.hasRunningAnimations,
            isFalse,
            reason: 'Zero idle tickers when paused for $style',
          );
          await tester.tapAt(
            tester.getCenter(find.byType(DesktopProgressTrack)) +
                const Offset(90, 0),
          );
          expect(committed, closeTo(0.75, 0.01));
          expect(tester.takeException(), isNull);
        }
      },
    );
  });
}
