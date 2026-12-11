import 'package:lirvelo/ui/components/motion_tween.dart';
import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/l10n/app_strings.dart';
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
        child: PlayerHost(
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
              children: [
                Stack(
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

                // Mini player + Floating Pill Dock at bottom
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: SafeArea(
                    top: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        mini,

                        // Floating Minimalist Icon Dock
                        Container(
                          key: const Key('floating_nav_dock'),
                          margin: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Color.alphaBlend(
                              tokens.surfaceColor,
                              tokens.backgroundColor,
                            ),
                            borderRadius: BorderRadius.circular(
                              tokens.radiusLg,
                            ),
                            border: Border.all(
                              color: tokens.borderColor.withValues(alpha: 0.7),
                              width: 1,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(
                                  alpha: tokens.isLight ? 0.06 : 0.18,
                                ),
                                blurRadius: 6,
                                offset: const Offset(0, 2),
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
                                        constraints.maxWidth / _pages.length;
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
                                          color: tokens.accentColor.withValues(
                                            alpha: 0.16,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            tokens.radiusPill,
                                          ),
                                        ),
                                      ),
                                      builder: (_, position, child) => Stack(
                                        children: [
                                          Positioned(
                                            left:
                                                (position + .5) * cellWidth -
                                                32,
                                            top: 0,
                                            bottom: 0,
                                            width: 64,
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
                                    icon: Icons.library_music_outlined,
                                    activeIcon: Icons.library_music_rounded,
                                    label: strings.tabLibrary,
                                    tokens: tokens,
                                    onTap: () => navNotifier.selectTab(0),
                                  ),
                                  _buildNavItem(
                                    index: 1,
                                    currentIndex: navState.currentTab,
                                    icon: Icons.queue_music_outlined,
                                    activeIcon: Icons.queue_music_rounded,
                                    label: strings.tabPlaylists,
                                    tokens: tokens,
                                    onTap: () => navNotifier.selectTab(1),
                                  ),
                                  _buildNavItem(
                                    index: 2,
                                    currentIndex: navState.currentTab,
                                    icon: Icons.settings_outlined,
                                    activeIcon: Icons.settings_rounded,
                                    label: strings.tabSettings,
                                    tokens: tokens,
                                    onTap: () => navNotifier.selectTab(2),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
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
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 9),
                child: Icon(
                  isSelected ? activeIcon : icon,
                  size: 23,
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
