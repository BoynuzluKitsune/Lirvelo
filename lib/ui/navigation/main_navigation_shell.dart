import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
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

class MainNavigationShell extends ConsumerStatefulWidget {
  const MainNavigationShell({super.key});

  @override
  ConsumerState<MainNavigationShell> createState() =>
      _MainNavigationShellState();
}

class _MainNavigationShellState extends ConsumerState<MainNavigationShell> {
  bool _initializedStartupTab = false;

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
    final tabDuration = motion.fadeDuration(motion.durationControl);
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
                shellBuilder: (mini) => Scaffold(
                  backgroundColor: tokens.backgroundColor,
                  body: Stack(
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
                    ],
                  ),

                  bottomNavigationBar: ColoredBox(
                    color: tokens.backgroundColor,
                    child: SafeArea(
                      top: false,
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          return Consumer(
                            builder: (_, ref, _) {
                              final horizontal =
                                  constraints.maxWidth >= 540 &&
                                  MediaQuery.sizeOf(context).height < 500 &&
                                  ref.watch(
                                    playbackControllerProvider.select(
                                      (state) =>
                                          state.value?.currentTrack != null ||
                                          (state.value?.queue.isNotEmpty ??
                                              false),
                                    ),
                                  );
                              final dock = Container(
                                key: const Key('floating_nav_dock'),
                                height: 52,
                                margin: horizontal
                                    ? const EdgeInsets.fromLTRB(0, 4, 12, 6)
                                    : const EdgeInsets.fromLTRB(12, 3, 12, 6),
                                decoration: BoxDecoration(
                                  color: tokens.surfaceColor,
                                  borderRadius: BorderRadius.circular(
                                    tokens.radiusLg,
                                  ),
                                  border: Border.all(
                                    color: tokens.borderColor.withValues(
                                      alpha: 0.7,
                                    ),
                                    width: 0.75,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withValues(
                                        alpha: tokens.isLight ? 0.06 : 0.22,
                                      ),
                                      blurRadius: 12,
                                      offset: const Offset(0, 4),
                                    ),
                                  ],
                                ),
                                child: Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    Positioned.fill(
                                      child: LayoutBuilder(
                                        builder: (context, constraints) {
                                          final cellWidth =
                                              constraints.maxWidth /
                                              _pages.length;
                                          final indicatorWidth =
                                              (cellWidth - 16).clamp(
                                                40.0,
                                                64.0,
                                              );
                                          return MotionTween<double>(
                                            tween: Tween(
                                              end: navState.currentTab
                                                  .toDouble(),
                                            ),
                                            duration:
                                                motion.spatialMotionEnabled
                                                ? tabDuration
                                                : Duration.zero,
                                            curve:
                                                LirveloMotionSpec.curveStandard,
                                            child: DecoratedBox(
                                              decoration: BoxDecoration(
                                                color: tokens.accentColor
                                                    .withValues(alpha: 0.16),
                                                borderRadius:
                                                    BorderRadius.circular(
                                                      tokens.radiusPill,
                                                    ),
                                              ),
                                            ),
                                            builder: (_, position, child) =>
                                                Stack(
                                                  children: [
                                                    Positioned(
                                                      left:
                                                          (position + .5) *
                                                              cellWidth -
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
                                          activeIcon:
                                              ActionIcons.libraryActive,
                                          label: strings.tabLibrary,
                                          tokens: tokens,
                                          onTap: () => navNotifier.selectTab(0),
                                        ),
                                        _buildNavItem(
                                          index: 1,
                                          currentIndex: navState.currentTab,
                                          icon: ActionIcons.playlistsInactive,
                                          activeIcon: ActionIcons.queue,
                                          label: strings.tabPlaylists,
                                          tokens: tokens,
                                          onTap: () => navNotifier.selectTab(1),
                                        ),
                                        _buildNavItem(
                                          index: 2,
                                          currentIndex: navState.currentTab,
                                          icon: ActionIcons.settingsInactive,
                                          activeIcon: ActionIcons.settingsActive,
                                          label: strings.tabSettings,
                                          tokens: tokens,
                                          onTap: () => navNotifier.selectTab(2),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              );
                              return Flex(
                                direction: horizontal
                                    ? Axis.horizontal
                                    : Axis.vertical,
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Flexible(
                                    flex: horizontal ? 1 : 0,
                                    child: mini,
                                  ),
                                  SizedBox(
                                    width: horizontal ? 216 : null,
                                    child: dock,
                                  ),
                                ],
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ),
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
