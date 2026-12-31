import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/desktop_library.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/playback/playback_backend.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:lirvelo/src/rust/frb_generated.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/record_print.dart';
import 'package:lirvelo/ui/navigation/desktop_shell.dart';
import 'package:lirvelo/ui/navigation/main_navigation_shell.dart';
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

class _SpyDesktopPlayback extends PlaybackController {
  _SpyDesktopPlayback(this._initial);
  final PlaybackStateData _initial;

  int togglePlayPauseCalls = 0;
  int toggleMuteCalls = 0;
  final List<Duration> seekCalls = <Duration>[];

  @override
  Future<PlaybackStateData> build() async => _initial;

  @override
  Future<void> togglePlayPause() async {
    togglePlayPauseCalls++;
  }

  @override
  Future<void> toggleMute() async {
    toggleMuteCalls++;
  }

  @override
  Future<void> seek(Duration position) async {
    seekCalls.add(position);
  }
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

void main() {
  setUpAll(() {
    configureLirveloOfflineFonts();
    RustLib.initMock(api: _StubBridge());
  });

  group('Contract C — Navigation & motion gaps', () {
    testWidgets(
      'preserves playback position and isPlaying across mobile navigation steps',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'settings_onboarding_completed': true,
          'settings_auto_scan_startup': false,
        });
        final tracks = perfTracks(5);
        final playback = _MatrixPlayback(
          PlaybackStateData(
            currentTrack: tracks.first,
            queue: tracks,
            currentIndex: 0,
            isPlaying: true,
            position: const Duration(seconds: 47),
            duration: const Duration(minutes: 3),
          ),
        );

        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(() => _MatrixLibrary(tracks)),
            playbackControllerProvider.overrideWith(() => playback),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: LirveloThemePalette.wada255.dark.toThemeData(),
              home: const MainNavigationShell(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));

        void assertPos() {
          final s = container.read(playbackControllerProvider).requireValue;
          expect(s.position, const Duration(seconds: 47));
          expect(s.isPlaying, isTrue);
        }

        assertPos();
        // Open and close Now Playing.
        await tester.tap(find.byKey(const Key('floating_mini_player_bar')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 800));
        assertPos();
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 800));
        assertPos();

        // Switch tabs 0 -> 1 -> 2 -> 0.
        for (final tab in [1, 2, 0]) {
          await tester.tap(find.byKey(Key('nav_tab_$tab')));
          await tester.pump(const Duration(milliseconds: 300));
          assertPos();
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    for (final (label, speed, reduceMotion) in [
      ('normal', AnimationSpeed.normal, false),
      ('reduced', AnimationSpeed.normal, true),
      ('off', AnimationSpeed.off, true),
    ]) {
      testWidgets(
        'mobile mini-player handles 6 repeated open/close cycles cleanly ($label)',
        (tester) async {
          SharedPreferences.setMockInitialValues({
            'settings_onboarding_completed': true,
            'theme_animation_speed': speed.index,
            'theme_reduce_motion': reduceMotion,
          });
          final tracks = perfTracks(3);
          final container = ProviderContainer(
            overrides: [
              libraryProvider.overrideWith(() => _MatrixLibrary(tracks)),
              playbackControllerProvider.overrideWith(
                () => _MatrixPlayback(
                  PlaybackStateData(
                    currentTrack: tracks.first,
                    queue: tracks,
                    currentIndex: 0,
                    isPlaying: false,
                    duration: const Duration(minutes: 3),
                  ),
                ),
              ),
            ],
          );
          addTearDown(container.dispose);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: LirveloThemePalette.wada255.dark
                    .copyWith(animationSpeed: speed, reduceMotion: reduceMotion)
                    .toThemeData(),
                home: const MainNavigationShell(),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 450));

          for (var i = 0; i < 6; i++) {
            await tester.tap(find.byKey(const Key('floating_mini_player_bar')));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 800));
            expect(
              find.byKey(const Key('player_host_surface')),
              findsOneWidget,
            );

            await tester.binding.handlePopRoute();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 800));
            expect(
              find.byKey(const Key('floating_mini_player_bar')),
              findsOneWidget,
            );
          }
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.android),
      );
    }

    testWidgets(
      'pushing an opaque route mutes SpinningRecord ticks on the occluded route and resumes on pop',
      (tester) async {
        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navKey,
            theme: LirveloThemePalette.wada255.dark.toThemeData(),
            home: const Scaffold(
              body: Center(
                child: SpinningRecord(
                  size: 160,
                  label: Color(0xFF1F7A7A),
                  isPlaying: true,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final homeContext = tester.element(find.byType(SpinningRecord));
        expect(TickerMode.valuesOf(homeContext).enabled, isTrue);

        navKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Covering route')),
          ),
        );
        await tester.pumpAndSettle();
        expect(TickerMode.valuesOf(homeContext).enabled, isFalse);

        navKey.currentState!.pop();
        await tester.pump(const Duration(milliseconds: 350));
        expect(TickerMode.valuesOf(homeContext).enabled, isTrue);
      },
    );
  });

  group('Contract D — Layout, semantics & desktop shortcut isolation', () {
    testWidgets(
      'Android floating navigation dock exposes selected/button semantics and >=44dp touch targets in TR & EN across Light/Dark/AMOLED',
      (tester) async {
        final tracks = perfTracks(3);
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        for (final lang in AppLanguage.values) {
          for (final (modeLabel, tokens) in [
            ('light', LirveloThemePalette.wada255.light),
            ('dark', LirveloThemePalette.wada255.dark),
            (
              'amoled',
              LirveloThemePalette.wada255.dark
                  .copyWith(isPureBlack: true)
                  .applyPureBlackIfNeeded(),
            ),
          ]) {
            SharedPreferences.setMockInitialValues({
              'app_language_code': lang.name,
              'settings_onboarding_completed': true,
            });
            final container = ProviderContainer(
              overrides: [
                libraryProvider.overrideWith(() => _MatrixLibrary(tracks)),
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
                  theme: tokens.toThemeData(),
                  home: const MainNavigationShell(),
                ),
              ),
            );
            await tester.pump(const Duration(milliseconds: 300));

            final strings = AppStrings(lang);
            final expectedLabels = [
              strings.tabLibrary,
              strings.tabPlaylists,
              strings.tabSettings,
            ];

            // Android default startupTab is 1 (Playlists); assert exact single
            // selected tab matching navigation state rather than hardcoding 0.
            final selectedCount = List.generate(3, (i) {
              final finder = find.byKey(Key('nav_tab_$i'));
              expect(
                finder,
                findsOneWidget,
                reason: '${lang.name}/$modeLabel tab $i',
              );
              final size = tester.getSize(finder);
              expect(
                size.width,
                greaterThanOrEqualTo(44),
                reason: '${lang.name}/$modeLabel tab $i width',
              );
              expect(
                size.height,
                greaterThanOrEqualTo(44),
                reason: '${lang.name}/$modeLabel tab $i height',
              );

              final semWidget = tester.widget<Semantics>(
                find
                    .ancestor(
                      of: finder,
                      matching: find.byWidgetPredicate(
                        (w) => w is Semantics && w.properties.button == true,
                      ),
                    )
                    .first,
              );
              expect(
                semWidget.properties.button,
                isTrue,
                reason: '${lang.name}/$modeLabel tab $i button flag',
              );
              expect(
                semWidget.properties.label,
                expectedLabels[i],
                reason: '${lang.name}/$modeLabel tab $i label',
              );
              return semWidget.properties.selected == true ? 1 : 0;
            }).reduce((a, b) => a + b);
            expect(
              selectedCount,
              1,
              reason:
                  '${lang.name}/$modeLabel must have exactly 1 selected tab',
            );

            await tester.pumpWidget(const SizedBox.shrink());
            container.dispose();
          }
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets(
      'Mobile MainNavigationShell matrix (TR/EN x Light/Dark/AMOLED x 1.0/1.5/2.0x text scale)',
      (tester) async {
        final tracks = perfTracks(5);
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final overflows = <String>[];
        final prevOnError = FlutterError.onError;
        FlutterError.onError = (details) {
          final msg = details.exceptionAsString();
          if (msg.contains('overflowed') || msg.contains('RenderFlex')) {
            overflows.add(msg.split('\n').first);
          } else {
            prevOnError?.call(details);
          }
        };
        try {
          for (final lang in AppLanguage.values) {
            for (final scale in [1.0, 1.5, 2.0]) {
              for (final (modeLabel, tokens) in [
                ('light', LirveloThemePalette.wada255.light),
                ('dark', LirveloThemePalette.wada255.dark),
                (
                  'amoled',
                  LirveloThemePalette.wada255.dark
                      .copyWith(isPureBlack: true)
                      .applyPureBlackIfNeeded(),
                ),
              ]) {
                SharedPreferences.setMockInitialValues({
                  'app_language_code': lang.name,
                  'settings_onboarding_completed': true,
                });
                final container = ProviderContainer(
                  overrides: [
                    libraryProvider.overrideWith(() => _MatrixLibrary(tracks)),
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
                final before = overflows.length;
                await tester.pumpWidget(
                  UncontrolledProviderScope(
                    container: container,
                    child: MaterialApp(
                      theme: tokens.toThemeData(),
                      home: MediaQuery(
                        data: MediaQueryData(
                          size: const Size(390, 844),
                          textScaler: TextScaler.linear(scale),
                        ),
                        child: const MainNavigationShell(),
                      ),
                    ),
                  ),
                );
                await tester.pump(const Duration(milliseconds: 300));
                if (overflows.length > before) {
                  debugPrint(
                    'MOBILE_MATRIX_OVERFLOW: ${lang.name}/$modeLabel/${scale}x '
                    'count=${overflows.length - before} first=${overflows[before]}',
                  );
                }
                await tester.pumpWidget(const SizedBox.shrink());
                container.dispose();
              }
            }
          }
        } finally {
          FlutterError.onError = prevOnError;
        }
        debugPrint('MOBILE_MATRIX_TOTAL_OVERFLOWS=${overflows.length}');
        expect(overflows, isEmpty);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets(
      'DesktopShell inline search TextField does not trigger playback shortcuts (Space/M/Q/L/Shift+Right)',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'settings_onboarding_completed': true,
          'desktop_right_open': true,
        });
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tracks = perfTracks(5);
        final spy = _SpyDesktopPlayback(
          PlaybackStateData(
            currentTrack: tracks.first,
            queue: tracks,
            duration: const Duration(minutes: 3),
          ),
        );
        final container = ProviderContainer(
          overrides: [
            libraryProvider.overrideWith(() => _MatrixLibrary(tracks)),
            desktopRootsProvider.overrideWith(_MatrixRoots.new),
            playbackControllerProvider.overrideWith(() => spy),
          ],
        );
        addTearDown(container.dispose);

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

        final searchField = find.byType(TextField).first;
        await tester.tap(searchField);
        await tester.pump();
        await tester.enterText(searchField, 'mql test');
        await tester.pump();

        for (final key in [
          LogicalKeyboardKey.space,
          LogicalKeyboardKey.keyM,
          LogicalKeyboardKey.keyQ,
          LogicalKeyboardKey.keyL,
        ]) {
          await tester.sendKeyEvent(key);
          await tester.pump();
        }
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();

        expect(spy.togglePlayPauseCalls, 0);
        expect(spy.toggleMuteCalls, 0);
        expect(spy.seekCalls, isEmpty);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );

    testWidgets(
      'DesktopPlayerBar core playback controls remain reachable at 800x540 and 1280x720 in TR & EN',
      (tester) async {
        final tracks = perfTracks(5);
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        for (final size in [const Size(800, 540), const Size(1280, 720)]) {
          for (final lang in AppLanguage.values) {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            SharedPreferences.setMockInitialValues({
              'app_language_code': lang.name,
              'settings_onboarding_completed': true,
              'desktop_right_open': true,
            });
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

            final strings = AppStrings(lang);
            for (final label in [
              strings.desktopPreviousAction,
              strings.desktopNextAction,
            ]) {
              final btn = find.byTooltip(label);
              expect(
                btn,
                findsWidgets,
                reason:
                    '${size.width}x${size.height}/${lang.name} missing "$label"',
              );
              final rect = tester.getRect(btn.first);
              expect(rect.left, greaterThanOrEqualTo(0));
              expect(rect.right, lessThanOrEqualTo(size.width));
              expect(rect.bottom, lessThanOrEqualTo(size.height));
            }
            final playBtn = find.byType(FilledButton);
            expect(
              playBtn,
              findsWidgets,
              reason:
                  '${size.width}x${size.height}/${lang.name} missing play button',
            );
            final playRect = tester.getRect(playBtn.first);
            expect(playRect.left, greaterThanOrEqualTo(0));
            expect(playRect.right, lessThanOrEqualTo(size.width));
            expect(playRect.bottom, lessThanOrEqualTo(size.height));

            await tester.pumpWidget(const SizedBox.shrink());
            container.dispose();
          }
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );

    testWidgets(
      'DesktopShell matrix (TR/EN x Light/Dark/AMOLED x 1.0/1.5/2.0x text scale at 1280x720)',
      (tester) async {
        final tracks = perfTracks(5);
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final overflows = <String>[];
        final prevOnError = FlutterError.onError;
        FlutterError.onError = (details) {
          final msg = details.exceptionAsString();
          if (msg.contains('overflowed') || msg.contains('RenderFlex')) {
            overflows.add(msg.split('\n').first);
          } else {
            prevOnError?.call(details);
          }
        };
        try {
          for (final lang in AppLanguage.values) {
            for (final scale in [1.0, 1.5, 2.0]) {
              for (final (modeLabel, tokens) in [
                ('light', LirveloThemePalette.wada255.light),
                ('dark', LirveloThemePalette.wada255.dark),
                (
                  'amoled',
                  LirveloThemePalette.wada255.dark
                      .copyWith(isPureBlack: true)
                      .applyPureBlackIfNeeded(),
                ),
              ]) {
                SharedPreferences.setMockInitialValues({
                  'app_language_code': lang.name,
                  'settings_onboarding_completed': true,
                  'desktop_right_open': true,
                });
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
                final before = overflows.length;
                await tester.pumpWidget(
                  UncontrolledProviderScope(
                    container: container,
                    child: MaterialApp(
                      theme: tokens.toThemeData(),
                      home: MediaQuery(
                        data: MediaQueryData(
                          size: const Size(1280, 720),
                          textScaler: TextScaler.linear(scale),
                        ),
                        child: Scaffold(
                          body: DesktopShell(
                            index: 0,
                            select: (_) {},
                            pages: const [SizedBox(), SizedBox(), SizedBox()],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
                await tester.pump(const Duration(milliseconds: 300));
                if (overflows.length > before) {
                  final key = '${lang.name}/$modeLabel/${scale}x';
                  debugPrint(
                    'DESKTOP_MATRIX_OVERFLOW: $key '
                    'count=${overflows.length - before} first=${overflows[before]}',
                  );
                }
                await tester.pumpWidget(const SizedBox.shrink());
                container.dispose();
              }
            }
          }
        } finally {
          FlutterError.onError = prevOnError;
        }
        debugPrint('DESKTOP_MATRIX_TOTAL_OVERFLOWS=${overflows.length}');
        expect(overflows, isEmpty);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );
  });
}
