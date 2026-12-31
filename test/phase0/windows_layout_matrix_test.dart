import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/library/desktop_library.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:lirvelo/src/rust/frb_generated.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/navigation/desktop_shell.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/perf_tracks.dart';

class _MatrixLibrary extends LibraryController {
  _MatrixLibrary(this.tracks);
  final List<rust.Track> tracks;

  @override
  Future<LibraryState> build() async =>
      LibraryState(permission: 'granted', tracks: tracks);

  @override
  Future<void> scan() async {}
}

class _MatrixRoots extends DesktopRootsNotifier {
  @override
  Future<List<String>> build() async => const ['/Music'];
}

class _MatrixPlayback extends PlaybackController {
  _MatrixPlayback(this._initial);
  final PlaybackStateData _initial;

  @override
  Future<PlaybackStateData> build() async => _initial;
}

class _StubBridge implements RustLibApi {
  @override
  Future<List<rust_pl.PlaylistSummary>> crateApiPlaylistsListPlaylistSummaries({
    required String dbPath,
    required Int64List selectedTrackIds,
  }) async => const [];

  @override
  Future<List<rust.Track>> crateApiLibraryListFavoriteTracks({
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

class _MatrixEntry {
  const _MatrixEntry({
    required this.label,
    required this.physicalWidth,
    required this.physicalHeight,
    required this.dpiScale,
    required this.isTargetedLogical,
  });

  final String label;
  final double physicalWidth;
  final double physicalHeight;
  final double dpiScale;
  final bool isTargetedLogical;

  double get outerLogicalWidth => physicalWidth / dpiScale;
  double get outerLogicalHeight => physicalHeight / dpiScale;

  // Approximate standard WS_OVERLAPPEDWINDOW frame overhead (16x39 logical px).
  double get clientLogicalWidth => (outerLogicalWidth - 16).clamp(1.0, 99999.0);
  double get clientLogicalHeight =>
      (outerLogicalHeight - 39).clamp(1.0, 99999.0);

  bool get meetsCurrentWin32MinTrack =>
      outerLogicalWidth >= 800 && outerLogicalHeight >= 540;
}

void main() {
  const physicalResolutions = <(int, int)>[
    (800, 540),
    (1024, 600),
    (1280, 720),
    (1366, 768),
    (1920, 1080),
    (2560, 1440),
    (3440, 1440),
    (3840, 2160),
  ];
  const dpiScales = <double>[1.0, 1.25, 1.5, 2.0];
  const targetedLogicals = <(int, int)>[
    (400, 270),
    (640, 360),
    (683, 384),
    (800, 540),
    (1024, 576),
    (1280, 720),
    (1536, 864),
    (1920, 1080),
  ];

  setUpAll(() {
    configureLirveloOfflineFonts();
    RustLib.initMock(api: _StubBridge());
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'evaluates 32 resolution x DPI combinations and 8 targeted logical viewports on DesktopShell',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'settings_onboarding_completed': true,
        'desktop_right_open': true,
      });

      final entries = <_MatrixEntry>[
        for (final (w, h) in physicalResolutions)
          for (final dpi in dpiScales)
            _MatrixEntry(
              label: '${w}x$h@${(dpi * 100).round()}%',
              physicalWidth: w.toDouble(),
              physicalHeight: h.toDouble(),
              dpiScale: dpi,
              isTargetedLogical: false,
            ),
        for (final (w, h) in targetedLogicals)
          _MatrixEntry(
            label: 'logical_${w}x$h',
            physicalWidth: w.toDouble(),
            physicalHeight: h.toDouble(),
            dpiScale: 1.0,
            isTargetedLogical: true,
          ),
      ];

      expect(entries.where((e) => !e.isTargetedLogical).length, 32);
      expect(entries.where((e) => e.isTargetedLogical).length, 8);

      final tracks = perfTracks(20);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final supportedOverflowRows = <String>[];
      final unsupportedOverflowRows = <String>[];
      var currentEntryOverflows = <String>[];

      final prevOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        final msg = details.exceptionAsString();
        if (msg.contains('overflowed') || msg.contains('RenderFlex')) {
          currentEntryOverflows.add(msg.split('\n').first);
        } else {
          prevOnError?.call(details);
        }
      };

      try {
        for (final entry in entries) {
          currentEntryOverflows = <String>[];
          tester.view.physicalSize = Size(
            entry.physicalWidth,
            entry.physicalHeight,
          );
          tester.view.devicePixelRatio = entry.dpiScale;

          final container = ProviderContainer(
            overrides: [
              libraryProvider.overrideWith(() => _MatrixLibrary(tracks)),
              desktopRootsProvider.overrideWith(_MatrixRoots.new),
              playbackControllerProvider.overrideWith(
                () => _MatrixPlayback(
                  PlaybackStateData(
                    currentTrack: tracks.first,
                    queue: tracks,
                    duration: const Duration(minutes: 3),
                  ),
                ),
              ),
            ],
          );

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: LirveloThemePalette.wada255.dark.toThemeData(),
                home: Scaffold(
                  body: DesktopShell(
                    index: 0,
                    select: (_) {},
                    pages: const [SizedBox(), SizedBox(), SizedBox()],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final status = entry.meetsCurrentWin32MinTrack
              ? 'SUPPORTED'
              : 'UNSUPPORTED(<800x540)';
          final row =
              'WIN_MATRIX | ${entry.label} | '
              'outer=${entry.outerLogicalWidth.round()}x${entry.outerLogicalHeight.round()} | '
              'client~=${entry.clientLogicalWidth.round()}x${entry.clientLogicalHeight.round()} | '
              '$status | overflows=${currentEntryOverflows.length}'
              '${currentEntryOverflows.isNotEmpty ? " | ${currentEntryOverflows.first}" : ""}';
          debugPrint(row);

          if (currentEntryOverflows.isNotEmpty) {
            if (entry.meetsCurrentWin32MinTrack) {
              supportedOverflowRows.add(row);
            } else {
              unsupportedOverflowRows.add(row);
            }
          }

          await tester.pumpWidget(const SizedBox.shrink());
          container.dispose();
        }
      } finally {
        FlutterError.onError = prevOnError;
      }

      debugPrint(
        'WIN_MATRIX_TOTAL: supported_with_overflow=${supportedOverflowRows.length} '
        'unsupported_with_overflow=${unsupportedOverflowRows.length}',
      );
      expect(supportedOverflowRows, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
