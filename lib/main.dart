import 'dart:io';

import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:lirvelo/core/online_consent.dart';
import 'package:lirvelo/library/desktop_library.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/core/memory_hygiene.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/external_audio.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust;
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/frb_generated.dart';
import 'package:lirvelo/theme/dynamic_cover_theme_service.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/navigation/desktop_brand.dart';
import 'package:lirvelo/ui/navigation/main_navigation_shell.dart';
import 'package:lirvelo/ui/onboarding/onboarding_screen.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    JustAudioMediaKit.title = 'Lirvelo';
    JustAudioMediaKit.prefetchPlaylist = true;
    JustAudioMediaKit.ensureInitialized();
  }
  HttpOverrides.global = ConsentHttpOverrides();
  configureLirveloOfflineFonts();

  // Gracefully catch offline Google Fonts download failures so the app never
  // crashes without internet and seamlessly falls back to bundled local fonts.
  ui.PlatformDispatcher.instance.onError = (error, stack) {
    final msg = error.toString();
    if (msg.contains('google_fonts') ||
        msg.contains('fonts.gstatic.com') ||
        msg.contains('Failed to load font')) {
      appLog('Fonts', 'Offline font fallback active: $msg');
      return true;
    }
    appLog('Uncaught', 'Unhandled async error', error, stack);
    return false;
  };

  // Bound decoded image cache to keep RAM lean across large artwork libraries.
  configureLirveloImageCache(
    PaintingBinding.instance.imageCache,
    isAndroid: Platform.isAndroid,
  );

  await RustLib.init();
  await loadOnlineConsent();
  if (Platform.isWindows) {
    await applyDesktopSetupDefaults();
  }
  runApp(ProviderScope(child: LirveloApp(arguments: args)));
}

class LirveloApp extends ConsumerStatefulWidget {
  const LirveloApp({super.key, this.arguments = const []});
  final List<String> arguments;

  @override
  ConsumerState<LirveloApp> createState() => _LirveloAppState();
}

class _LirveloAppState extends ConsumerState<LirveloApp>
    with WidgetsBindingObserver {
  late final ExternalAudio _external;
  Timer? _dynamicCoverDebounce;
  int _dynamicCoverRequestId = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ref.listenManual(
      playbackControllerProvider.select((state) {
        final track = state.value?.currentTrack;
        return (track?.coverPath, track?.fileModified, track?.id);
      }),
      (_, cover) => _scheduleDynamicCoverSync(
        cover,
        enabled: ref.read(themeControllerProvider).dynamicCoverTheme,
      ),
      fireImmediately: true,
    );
    ref.listenManual(
      themeControllerProvider.select((t) => t.dynamicCoverTheme),
      (_, enabled) {
        final track = ref.read(playbackControllerProvider).value?.currentTrack;
        _scheduleDynamicCoverSync((
          track?.coverPath,
          track?.fileModified,
          track?.id,
        ), enabled: enabled);
      },
    );
    _external = ExternalAudio(
      (path) async => rust.findTrackByPath(
        dbPath: await AppPaths.databasePath(),
        path: path,
      ),
      (tracks, index) async {
        await ref.read(playbackControllerProvider.future);
        if (!mounted) return;
        await ref
            .read(playbackControllerProvider.notifier)
            .playTrackList(tracks, index);
      },
    )..attach(widget.arguments);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final current = WidgetsBinding.instance.lifecycleState;
      if (current != null) didChangeAppLifecycleState(current);
    });
  }

  @override
  void dispose() {
    _dynamicCoverDebounce?.cancel();
    _external.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _scheduleDynamicCoverSync(
    (String?, Object?, Object?) cover, {
    required bool enabled,
  }) {
    _dynamicCoverDebounce?.cancel();
    final reqId = ++_dynamicCoverRequestId;
    if (!enabled) return;

    _dynamicCoverDebounce = Timer(const Duration(milliseconds: 250), () async {
      final seed = await DynamicCoverThemeService.extractSeedFromFile(
        cover.$1,
        revision: cover.$2,
      );
      if (!mounted || reqId != _dynamicCoverRequestId) return;
      if (!ref.read(themeControllerProvider).dynamicCoverTheme) return;
      ref.read(themeControllerProvider.notifier).applyDynamicCoverSeed(seed);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      ref.read(playbackControllerProvider.notifier).checkpointPlayingPosition();
    }
    ref
        .read(appForegroundProvider.notifier)
        .setForeground(uiIsVisible(state, windows: Platform.isWindows));
  }

  @override
  void didHaveMemoryPressure() {
    handleLirveloMemoryPressure(PaintingBinding.instance.imageCache);
  }

  @override
  Widget build(BuildContext context) {
    // Eagerly initialize PlaybackController even during headless cold-start
    // (e.g. WidgetActionActivity waking AudioService before MainActivity runs).
    ref.read(playbackControllerProvider);
    final configuredTheme = ref.watch(themeControllerProvider);
    final themeTokens = MediaQuery.maybeDisableAnimationsOf(context) == true
        ? configuredTheme.copyWith(reduceMotion: true)
        : configuredTheme;
    final textScaleFactor = ref.watch(
      appSettingsProvider.select((s) => s.textScaleFactor),
    );
    final showOnboarding = ref.watch(
      appSettingsProvider.select(
        (s) => s.isLoaded && !s.hasCompletedOnboarding,
      ),
    );

    // Keep MaterialApp key stable across theme & brightness changes to avoid
    // InheritedWidget _dependents.isEmpty lifecycle assertions, while honoring
    // reduceMotion for dynamic cover transitions.
    return MaterialApp(
      title: 'Lirvelo',
      debugShowCheckedModeBanner: false,
      themeAnimationDuration: Duration.zero,
      theme: themeTokens.toThemeDataFor(Brightness.light),
      darkTheme: themeTokens.toThemeDataFor(Brightness.dark),
      themeMode: themeTokens.themeMode,
      builder: (context, child) => AppTextScaling(
        multiplier: textScaleFactor,
        child: LirveloToast(child: child ?? const SizedBox.shrink()),
      ),
      home: showOnboarding
          ? Platform.isWindows
                ? const DesktopWelcome()
                : const OnboardingScreen()
          : const MainNavigationShell(),
    );
  }
}

class AppTextScaling extends StatelessWidget {
  const AppTextScaling({
    super.key,
    required this.multiplier,
    required this.child,
  });

  final double multiplier;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final system = MediaQuery.textScalerOf(context);
    final combined = _CombinedTextScaler(system, multiplier);
    return MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: combined.clamp(maxScaleFactor: 2)),
      child: child,
    );
  }
}

class _CombinedTextScaler extends TextScaler {
  const _CombinedTextScaler(this.system, this.multiplier);

  final TextScaler system;
  final double multiplier;

  @override
  double scale(double fontSize) => system.scale(fontSize) * multiplier;

  @override
  double get textScaleFactor => scale(14) / 14;

  @override
  bool operator ==(Object other) =>
      other is _CombinedTextScaler &&
      other.system == system &&
      other.multiplier == multiplier;

  @override
  int get hashCode => Object.hash(system, multiplier);
}
