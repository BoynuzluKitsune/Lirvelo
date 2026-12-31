import 'dart:math' as math;

import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:lirvelo/ui/components/lirvelo_glass_surface.dart';
import 'package:lirvelo/ui/components/motion_tween.dart';
import 'package:lirvelo/ui/navigation/desktop_shell.dart';
import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/library/library_controller.dart' show libraryProvider;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/library/library_tab.dart';
import 'package:lirvelo/ui/navigation/player_host.dart';
import 'package:lirvelo/ui/navigation/navigation_back_controller.dart';
import 'package:lirvelo/ui/playlists/playlists_tab.dart';
import 'package:lirvelo/ui/settings/settings_tab.dart';

class AndroidBottomChromeMetrics extends InheritedWidget {
  const AndroidBottomChromeMetrics({
    super.key,
    required this.dockBottom,
    required this.dockHeight,
    required this.miniHeight,
    required this.gap,
    required this.keyboardOpen,
    required super.child,
  });

  final double dockBottom;
  final double dockHeight;
  final double miniHeight;
  final double gap;
  final bool keyboardOpen;

  double get clearance => keyboardOpen
      ? 16.0
      : dockBottom +
            dockHeight +
            (miniHeight > 0 ? gap + miniHeight : 0) +
            16.0;

  static double clearanceOf(BuildContext context, {double fallback = 16.0}) =>
      context
          .dependOnInheritedWidgetOfExactType<AndroidBottomChromeMetrics>()
          ?.clearance ??
      fallback;

  @override
  bool updateShouldNotify(AndroidBottomChromeMetrics oldWidget) =>
      oldWidget.dockBottom != dockBottom ||
      oldWidget.dockHeight != dockHeight ||
      oldWidget.miniHeight != miniHeight ||
      oldWidget.gap != gap ||
      oldWidget.keyboardOpen != keyboardOpen;
}

class MainNavigationShell extends ConsumerStatefulWidget {
  const MainNavigationShell({super.key});

  @override
  ConsumerState<MainNavigationShell> createState() =>
      _MainNavigationShellState();
}

class _MainNavigationShellState extends ConsumerState<MainNavigationShell> {
  bool _initializedStartupTab = false;
  double? _measuredMiniHeight;
  double? _measuredDockHeight;

  void _updateMiniHeight(double height) {
    if (!mounted) return;
    if (_measuredMiniHeight == null ||
        (height - _measuredMiniHeight!).abs() > 0.5) {
      setState(() => _measuredMiniHeight = height);
    }
  }

  void _updateDockHeight(double height) {
    if (!mounted) return;
    if (_measuredDockHeight == null ||
        (height - _measuredDockHeight!).abs() > 0.5) {
      setState(() => _measuredDockHeight = height);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_initializedStartupTab && mounted) {
        _initializedStartupTab = true;
        final tokens = ref.read(themeControllerProvider);
        final nav = ref.read(navigationBackProvider.notifier);
        if (tokens.startupTab == 0) {
          nav.initializeRootTab(0);
        } else if (tokens.startupTab == 1) {
          nav.initializeRootTab(1);
        } else if (tokens.startupTab == 2) {
          nav.initializeRootTab(0);
          ref.read(libraryProvider.notifier).setTab(3);
        }
      }
    });
  }

  static const _pages = [LibraryTab(), PlaylistsTab(), SettingsTab()];

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);
    final motion = LirveloMotionSpec.of(context);
    final tabDuration = motion.tabSelection;
    final foreground = ref.watch(appForegroundProvider);
    final navState = ref.watch(navigationBackProvider);
    final navNotifier = ref.read(navigationBackProvider.notifier);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: tokens.isLight
            ? Brightness.dark
            : Brightness.light,
        systemNavigationBarColor: tokens.backgroundColor,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarIconBrightness: tokens.isLight
            ? Brightness.dark
            : Brightness.light,
      ),
      child: TickerMode(
        enabled: foreground,
        child: defaultTargetPlatform == TargetPlatform.windows
            ? Scaffold(
                backgroundColor: tokens.backgroundColor,
                body: DesktopShell(
                  index: navState.currentTab,
                  select: navNotifier.selectTab,
                  pages: _pages,
                ),
              )
            : PlayerHost(
                shellCanPop: navState.canPopApp,
                onShellBack: () {
                  final poppedSubTab = navNotifier.handleBackPress();
                  if (poppedSubTab != null) {
                    ref.read(libraryProvider.notifier).setTab(poppedSubTab);
                  }
                },
                shellBuilder: (mini) => Builder(
                  builder: (shellContext) {
                    final media = MediaQuery.of(shellContext);
                    final hasMini = ref.watch(
                      playbackControllerProvider.select(
                        (state) =>
                            state.value?.currentTrack != null ||
                            (state.value?.queue.isNotEmpty ?? false),
                      ),
                    );
                    final horizontal =
                        media.size.width >= 540 &&
                        media.size.height < 500 &&
                        hasMini;
                    final keyboardOpen = media.viewInsets.bottom > 0;
                    const dockHeight = 52.0;
                    const dockBottomGap = 8.0;
                    const chromeGap = 8.0;
                    final bottomSafeInset = media.padding.bottom;
                    final dockBottom = bottomSafeInset;
                    final textExtra = (media.textScaler.scale(14.0) - 14.0)
                        .clamp(0.0, 56.0);
                    final rawMiniHeight = hasMini ? (59.5 + textExtra) : 0.0;
                    final measuredMini = hasMini
                        ? (_measuredMiniHeight ?? rawMiniHeight)
                        : 0.0;
                    final miniHeight = horizontal ? 0.0 : measuredMini;
                    final measuredDockOuter =
                        _measuredDockHeight ?? (dockHeight + dockBottomGap);
                    final effectiveDockHeight = horizontal
                        ? math.max(
                            measuredDockOuter,
                            measuredMini + dockBottomGap,
                          )
                        : measuredDockOuter;
                    final hostProgress = PlayerHostProgress.maybeOf(
                      shellContext,
                    );

                    final dockSurface = LirveloGlassSurface(
                      key: const Key('floating_nav_dock'),
                      enabled: tokens.useLiquidGlass,
                      grouped: true,
                      tokens: tokens,
                      height: dockHeight,
                      margin: horizontal
                          ? const EdgeInsets.fromLTRB(0, 0, 12, dockBottomGap)
                          : const EdgeInsets.fromLTRB(
                              12,
                              0,
                              12,
                              dockBottomGap,
                            ),
                      borderRadius: BorderRadius.circular(tokens.cardRadius),
                      matteColor: tokens.surfaceColor,
                      matteBorder: Border.all(
                        color: tokens.borderColor.withValues(alpha: 0.7),
                        width: 0.75,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: tokens.isLight ? 0.08 : 0.28,
                          ),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
                      child: Builder(
                        builder: (dockContext) {
                          final dockTokens = LirveloThemeTokens.of(dockContext);
                          return Stack(
                            alignment: Alignment.center,
                            children: [
                              Positioned.fill(
                                child: LayoutBuilder(
                                  builder: (context, constraints) {
                                    final cellWidth =
                                        constraints.maxWidth / _pages.length;
                                    final indicatorWidth = (cellWidth - 16)
                                        .clamp(40.0, 64.0);
                                    return MotionTween<double>(
                                      tween: Tween(
                                        end: navState.currentTab.toDouble(),
                                      ),
                                      duration: motion.spatialMotionEnabled
                                          ? tabDuration
                                          : Duration.zero,
                                      curve: LirveloMotionSpec.curveStandard,
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: dockTokens.accentColor
                                              .withValues(alpha: 0.16),
                                          borderRadius: BorderRadius.circular(
                                            (dockTokens.cardRadius - 4.0).clamp(
                                              2.0,
                                              24.0,
                                            ),
                                          ),
                                        ),
                                      ),
                                      builder: (_, position, child) => Stack(
                                        children: [
                                          Positioned(
                                            left:
                                                (position + .5) * cellWidth -
                                                indicatorWidth / 2,
                                            top: 6,
                                            bottom: 6,
                                            width: indicatorWidth,
                                            child: child!,
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                              ),
                              Row(
                                children: [
                                  _buildNavItem(
                                    index: 0,
                                    currentIndex: navState.currentTab,
                                    icon: ActionIcons.libraryInactive,
                                    activeIcon: ActionIcons.libraryActive,
                                    label: strings.tabLibrary,
                                    tokens: dockTokens,
                                    onTap: () {
                                      if (navState.currentTab == 0) {
                                        navNotifier.triggerTabScrollToTop(0);
                                      } else {
                                        navNotifier.selectTab(0);
                                      }
                                    },
                                  ),
                                  _buildNavItem(
                                    index: 1,
                                    currentIndex: navState.currentTab,
                                    icon: ActionIcons.playlistsInactive,
                                    activeIcon: ActionIcons.queue,
                                    label: strings.tabPlaylists,
                                    tokens: dockTokens,
                                    onTap: () {
                                      if (navState.currentTab == 1) {
                                        navNotifier.triggerTabScrollToTop(1);
                                      } else {
                                        navNotifier.selectTab(1);
                                      }
                                    },
                                  ),
                                  _buildNavItem(
                                    index: 2,
                                    currentIndex: navState.currentTab,
                                    icon: ActionIcons.settingsInactive,
                                    activeIcon: ActionIcons.settingsActive,
                                    label: strings.tabSettings,
                                    tokens: dockTokens,
                                    onTap: () {
                                      if (navState.currentTab == 2) {
                                        navNotifier.triggerTabScrollToTop(2);
                                      } else {
                                        navNotifier.selectTab(2);
                                      }
                                    },
                                  ),
                                ],
                              ),
                            ],
                          );
                        },
                      ),
                    );

                    final dock = hostProgress == null
                        ? dockSurface
                        : AnimatedBuilder(
                            animation: hostProgress,
                            child: dockSurface,
                            builder: (_, child) => Opacity(
                              opacity: (1 - hostProgress.value * 2.5).clamp(
                                0.0,
                                1.0,
                              ),
                              child: child,
                            ),
                          );

                    return Scaffold(
                      backgroundColor: tokens.backgroundColor,
                      resizeToAvoidBottomInset: true,
                      body: AndroidBottomChromeMetrics(
                        dockBottom: dockBottom,
                        dockHeight: effectiveDockHeight,
                        miniHeight: miniHeight,
                        gap: hasMini && !horizontal ? chromeGap : 0.0,
                        keyboardOpen: keyboardOpen,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            for (var index = 0; index < _pages.length; index++)
                              _TabPage(
                                key: ValueKey(index),
                                selected: index == navState.currentTab,
                                foreground: foreground,
                                duration: tabDuration,
                                slide: motion.spatialMotionEnabled,
                                direction: index == 0 ? -1 : 1,
                                child: _pages[index],
                              ),
                            if (!keyboardOpen && bottomSafeInset > 0)
                              Positioned(
                                key: const Key('android_bottom_inset_scrim'),
                                left: 0,
                                right: 0,
                                bottom: 0,
                                height: bottomSafeInset,
                                child: IgnorePointer(
                                  child: ColoredBox(
                                    color: tokens.backgroundColor,
                                  ),
                                ),
                              ),
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: 0,
                              child: Offstage(
                                offstage: keyboardOpen,
                                child: TickerMode(
                                  enabled: !keyboardOpen,
                                  child: SafeArea(
                                    top: false,
                                    child: Center(
                                      heightFactor: 1.0,
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          maxWidth: 600,
                                        ),
                                        child: Builder(
                                          builder: (_) {
                                            final chrome = horizontal
                                                ? Row(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment.end,
                                                    children: [
                                                      Expanded(
                                                        child: Padding(
                                                          padding:
                                                              const EdgeInsets.only(
                                                                bottom:
                                                                    dockBottomGap,
                                                              ),
                                                          child:
                                                              _ChromeHeightObserver(
                                                                onHeightChanged:
                                                                    _updateMiniHeight,
                                                                child: mini,
                                                              ),
                                                        ),
                                                      ),
                                                      SizedBox(
                                                        width: 216,
                                                        child: dock,
                                                      ),
                                                    ],
                                                  )
                                                : Column(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      if (hasMini)
                                                        _ChromeHeightObserver(
                                                          onHeightChanged:
                                                              _updateMiniHeight,
                                                          child: mini,
                                                        ),
                                                      if (hasMini)
                                                        const SizedBox(
                                                          height: chromeGap,
                                                        ),
                                                      _ChromeHeightObserver(
                                                        onHeightChanged:
                                                            _updateDockHeight,
                                                        child: dock,
                                                      ),
                                                    ],
                                                  );
                                            if (tokens.useLiquidGlass &&
                                                !media.highContrast) {
                                              return BackdropGroup(
                                                key: const Key(
                                                  'android_floating_chrome_backdrop_group',
                                                ),
                                                child: chrome,
                                              );
                                            }
                                            return chrome;
                                          },
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
      ),
    );
  }

  Widget _buildNavItem({
    required int index,
    required int currentIndex,
    required IconData icon,
    required IconData activeIcon,
    required String label,
    required LirveloThemeTokens tokens,
    required VoidCallback onTap,
  }) {
    final isSelected = currentIndex == index;

    return Expanded(
      child: Semantics(
        selected: isSelected,
        button: true,
        label: label,
        child: Tooltip(
          message: label,
          child: GestureDetector(
            key: Key('nav_tab_$index'),
            onTap: onTap,
            behavior: HitTestBehavior.opaque,
            child: SizedBox.expand(
              child: Center(
                child: Icon(
                  isSelected ? activeIcon : icon,
                  size: 22,
                  color: isSelected ? tokens.accentColor : tokens.subtextColor,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TabPage extends StatelessWidget {
  const _TabPage({
    super.key,
    required this.selected,
    required this.foreground,
    required this.duration,
    required this.slide,
    required this.direction,
    required this.child,
  });

  final bool selected, foreground, slide;
  final Duration duration;
  final double direction;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return MotionTween<double>(
      tween: Tween(end: selected ? 1.0 : 0.0),
      duration: duration,
      curve: LirveloMotionSpec.curveStandard,
      child: TickerMode(
        enabled: selected && foreground,
        child: RepaintBoundary(child: child),
      ),
      builder: (_, opacity, child) => Offstage(
        offstage: opacity == 0 && !selected,
        child: IgnorePointer(
          ignoring: !selected,
          child: ExcludeSemantics(
            excluding: !selected,
            child: Transform.translate(
              offset: Offset(slide ? direction * 8 * (1 - opacity) : 0, 0),
              child: Opacity(key: key, opacity: opacity, child: child),
            ),
          ),
        ),
      ),
    );
  }
}

class _ChromeHeightObserver extends SingleChildRenderObjectWidget {
  const _ChromeHeightObserver({
    required this.onHeightChanged,
    required super.child,
  });

  final ValueChanged<double> onHeightChanged;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderChromeHeightObserver(onHeightChanged);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderChromeHeightObserver renderObject,
  ) {
    renderObject.onHeightChanged = onHeightChanged;
  }
}

class _RenderChromeHeightObserver extends RenderProxyBox {
  _RenderChromeHeightObserver(this.onHeightChanged);

  ValueChanged<double> onHeightChanged;
  double? _lastHeight;

  @override
  void performLayout() {
    super.performLayout();
    final h = size.height;
    if (_lastHeight == null || (h - _lastHeight!).abs() > 0.5) {
      _lastHeight = h;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        onHeightChanged(h);
      });
    }
  }
}
