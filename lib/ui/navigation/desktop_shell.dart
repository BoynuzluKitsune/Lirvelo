import 'package:lirvelo/playback/playback_backend.dart' show PlaybackStateData;
import 'package:lirvelo/ui/components/action_icons.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/desktop_folder_watch.dart';
import 'package:lirvelo/library/desktop_library.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/library/library_refresh.dart';
import 'package:lirvelo/library/playlist_cover_service.dart';
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/components/lirvelo_glass_surface.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';
import 'package:lirvelo/ui/components/playlist_artwork_collage.dart';
import 'package:lirvelo/ui/playlists/playlists_tab.dart';

import 'desktop_brand.dart';
import 'desktop_geometry.dart';
import 'desktop_motion.dart';
import 'desktop_library_view.dart';
import 'desktop_player.dart';
import 'desktop_settings.dart';

const _kRightWidthPref = 'desktop_right_width';
const _kPlaylistOrderPref = 'desktop_playlist_order';
const _kRightOpenPref = 'desktop_right_open';

class DesktopShell extends ConsumerStatefulWidget {
  const DesktopShell({
    super.key,
    required this.index,
    required this.select,
    required this.pages,
  });

  final int index;
  final ValueChanged<int> select;
  final List<Widget> pages;

  @override
  ConsumerState<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends ConsumerState<DesktopShell> {
  late final DesktopFolderWatch _folders = DesktopFolderWatch(() {
    if (!mounted) return;
    final library = ref.read(libraryProvider.notifier);
    if (library.isScanInFlight) {
      _folders.changed();
    } else {
      unawaited(library.scan());
    }
  });
  int _section = 0;
  final _searchFocus = FocusNode();
  bool? _panelOpenPreference;
  bool? _wasDocked;
  bool _fullscreen = false;
  bool _drawerOpen = false;
  DesktopRightTab _panelTab = DesktopRightTab.queue;
  double _rightWidth = 0;
  DesktopMode? _mode;
  final _search = TextEditingController();
  bool _searchOpen = false;
  FocusNode? _restoreFocus;
  final _panelFocus = FocusScopeNode();
  final _pageStorageBucket = PageStorageBucket();
  FocusNode? _nowPlayingRestoreFocus;
  FocusNode? _searchRestoreFocus;
  bool _nowPlayingOverlayOpen = false;
  bool _nowPlayingFullyOpaque = false;
  final _miniArt = GlobalKey();
  final _largeArt = GlobalKey();
  final _stage = GlobalKey();

  Rect? _coverRect(GlobalKey key) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    final root = _stage.currentContext?.findRenderObject() as RenderBox?;
    if (root == null || box == null || !box.attached || !box.hasSize) {
      return null;
    }
    return MatrixUtils.transformRect(
      box.getTransformTo(root),
      Offset.zero & box.size,
    );
  }

  List<rust_pl.Playlist> _sidebarPlaylists = const [];
  Map<int, List<String>> _playlistCovers = const {};

  String? _jumpGroup;
  int _jumpNonce = 0;

  bool get _isWindowsPlatform =>
      defaultTargetPlatform == TargetPlatform.windows && Platform.isWindows;

  // Keep panel-only updates out of the library's filtering and sorting path.
  // Its own provider, theme and layout dependencies still invalidate normally.
  DesktopLibraryView? _library;
  DesktopLibraryView _libraryView(DesktopMode mode) {
    final current = _library;
    if (current != null &&
        current.mode == mode &&
        current.section == _section &&
        current.jumpNonce == _jumpNonce &&
        current.jumpGroup == _jumpGroup) {
      return current;
    }
    return _library = DesktopLibraryView(
      section: _section,
      focus: _searchFocus,
      search: _search,
      mode: mode,
      addFolder: _addFolder,
      jumpGroup: _jumpGroup,
      jumpNonce: _jumpNonce,
      onJumpSection: (section) {
        setState(() {
          _section = section;
          _jumpGroup = null;
        });
        widget.select(0);
      },
    );
  }

  Future<void> _addFolder() async {
    await ref.read(libraryProvider.notifier).requestPermission();
    await ref.read(desktopRootsProvider.notifier).refresh();
  }

  Future<void> _loadPaneWidths() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      final rw = prefs.getDouble(_kRightWidthPref);
      setState(() {
        _panelOpenPreference ??= prefs.getBool(_kRightOpenPref) ?? true;
        if (rw != null && rw >= 175) _rightWidth = rw;
      });
    } catch (_) {}
  }

  Future<void> _loadSidebarPlaylists() async {
    try {
      final dbPath = await AppPaths.databasePath();
      final prefs = await SharedPreferences.getInstance();
      final savedOrder = prefs.getStringList(_kPlaylistOrderPref) ?? const [];
      final summaries = await rust_pl.listPlaylistSummaries(
        dbPath: dbPath,
        selectedTrackIds: Int64List.fromList(const []),
      );
      if (!mounted) return;
      final orderMap = <int, int>{
        for (var i = 0; i < savedOrder.length; i++)
          if (int.tryParse(savedOrder[i]) != null) int.parse(savedOrder[i]): i,
      };
      final sorted = summaries.toList()
        ..sort((a, b) {
          final ia = orderMap[a.playlist.id.toInt()];
          final ib = orderMap[b.playlist.id.toInt()];
          if (ia != null && ib != null) return ia.compareTo(ib);
          if (ia != null) return -1;
          if (ib != null) return 1;
          return 0;
        });
      setState(() {
        _sidebarPlaylists = sorted.map((s) => s.playlist).toList();
        _playlistCovers = {
          for (final s in sorted) s.playlist.id.toInt(): s.coverPaths,
        };
      });
    } catch (_) {}
  }

  Future<void> _reorderSidebarPlaylists(int oldIndex, int newIndex) async {
    if (oldIndex == newIndex ||
        oldIndex < 0 ||
        newIndex < 0 ||
        oldIndex >= _sidebarPlaylists.length ||
        newIndex >= _sidebarPlaylists.length) {
      return;
    }
    final updated = List<rust_pl.Playlist>.of(_sidebarPlaylists);
    final moved = updated.removeAt(oldIndex);
    updated.insert(newIndex, moved);
    setState(() => _sidebarPlaylists = updated);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _kPlaylistOrderPref,
        updated.map((p) => p.id.toString()).toList(),
      );
    } catch (_) {}
  }

  Future<void> _createSidebarPlaylist(AppStrings strings) async {
    final controller = TextEditingController();
    final tokens = LirveloThemeTokens.of(context);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: tokens.surfaceColor,
        title: Text(strings.newPlaylist),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(hintText: strings.playlistName),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: Text(strings.create),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty) return;
    try {
      final dbPath = await AppPaths.databasePath();
      final created = await rust_pl.createPlaylist(dbPath: dbPath, name: name);
      ref.read(libraryRefreshProvider.notifier).playlistsChanged();
      ref
          .read(desktopPlaylistNavProvider.notifier)
          .openUserPlaylist(created.id.toInt(), created.name);
      widget.select(1);
    } catch (_) {}
  }

  Future<void> _savePaneWidth(String key, double value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(key, value);
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadPaneWidths());
    unawaited(_loadSidebarPlaylists());
    ref.listenManual(libraryRefreshProvider.select((e) => e.playlists), (_, _) {
      unawaited(_loadSidebarPlaylists());
    });
    ref.listenManual(widgetOpenNowPlayingProvider, (prev, next) {
      if (mounted && next > (prev ?? 0)) {
        if (!_nowPlayingOverlayOpen) {
          _nowPlayingRestoreFocus = FocusManager.instance.primaryFocus;
        }
        setState(() => _nowPlayingOverlayOpen = true);
      }
    });
    ref.listenManual(desktopLibraryJumpProvider, (prev, next) {
      if (!mounted || next.nonce == 0 || next.nonce == prev?.nonce) return;
      setState(() {
        _nowPlayingOverlayOpen = false;
        _nowPlayingFullyOpaque = false;
        _search.clear();
        _section = next.section;
        _jumpGroup = next.groupName;
        _jumpNonce = next.nonce;
      });
      widget.select(0);
    });
    if (_isWindowsPlatform) {
      desktopNativeChannel.setMethodCallHandler((call) async {
        if (!mounted) return;
        final player = ref.read(playbackControllerProvider.notifier);
        switch (call.method) {
          case 'play':
            await player.play();
          case 'pause':
            await player.pause();
          case 'previous':
            await player.previous();
          case 'next':
            await player.next();
          case 'toggle':
            await player.togglePlayPause();
          case 'folders':
            var added = false;
            for (final path in (call.arguments as List).cast<String>()) {
              if (!await Directory(path).exists()) continue;
              try {
                await ref.read(desktopRootsProvider.notifier).add(path);
                added = true;
              } on PlatformException catch (e) {
                debugPrint('Folder unavailable: ${e.code}');
              }
            }
            if (!mounted) return;
            if (added) {
              final strings = ref.read(stringsProvider);
              LirveloToast.show(
                ToastMessage(content: Text(strings.desktopFolderAddedToast)),
              );
              if (mounted) await ref.read(libraryProvider.notifier).scan();
            }
        }
      });

      ref.listenManual(
        playbackControllerProvider.select((asyncState) {
          final state = asyncState.value;
          return (
            state?.currentTrack?.title ?? '',
            state?.currentTrack?.artist ?? '',
            state?.isPlaying ?? false,
          );
        }),
        (_, current) {
          unawaited(
            desktopNativeChannel
                .invokeMethod<void>('update', [
                  current.$1,
                  current.$2,
                  current.$3,
                ])
                .catchError((Object _) {}),
          );
        },
        fireImmediately: true,
      );

      ref.listenManual(
        appSettingsProvider.select((s) => s.minimizeToTrayOnClose),
        (_, minimizeToTray) {
          unawaited(
            desktopNativeChannel
                .invokeMethod<void>('setCloseToTray', minimizeToTray)
                .catchError((Object _) {}),
          );
        },
        fireImmediately: true,
      );

      ref.listenManual(appLanguageProvider, (_, lang) {
        unawaited(
          desktopNativeChannel
              .invokeMethod<void>('setLanguage', lang == AppLanguage.tr)
              .catchError((Object _) {}),
        );
      }, fireImmediately: true);
    }

    if (_isWindowsPlatform) {
      ref.listenManual(desktopRootsProvider, (_, next) {
        if (next.hasValue) _folders.update(next.requireValue);
      }, fireImmediately: true);
    }
  }

  @override
  void dispose() {
    _folders.dispose();
    if (_isWindowsPlatform) {
      desktopNativeChannel.setMethodCallHandler(null);
    }
    _searchFocus.dispose();
    _search.dispose();
    _panelFocus.dispose();
    super.dispose();
  }

  Future<void> _playlistMenu(AppStrings strings) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) {
          final covers = ref.read(playlistCoversProvider);
          return AlertDialog(
            title: Text(strings.desktopMyPlaylists),
            content: SizedBox(
              width: 340,
              height: 360,
              child: Column(
                children: [
                  ListTile(
                    leading: const Icon(Icons.add_rounded),
                    title: Text(strings.desktopCreatePlaylistTooltip),
                    onTap: () {
                      Navigator.pop(ctx);
                      unawaited(_createSidebarPlaylist(strings));
                    },
                  ),
                  Expanded(
                    child: ReorderableListView.builder(
                      buildDefaultDragHandles: false,
                      itemCount: _sidebarPlaylists.length,
                      onReorderItem: (from, to) {
                        unawaited(_reorderSidebarPlaylists(from, to));
                        refresh(() {});
                      },
                      itemBuilder: (_, index) {
                        final pl = _sidebarPlaylists[index];
                        final id = pl.id.toInt();
                        return _SidebarPlaylistTile(
                          key: ValueKey(id),
                          index: index,
                          playlist: pl,
                          coverPaths: _playlistCovers[id] ?? const [],
                          customCoverPath: covers.coverPathFor(id),
                          coverRevision: covers.revisionFor(id),
                          active:
                              ref.read(desktopPlaylistNavProvider).playlistId ==
                              id,
                          tokens: LirveloThemeTokens.of(ctx),
                          dragTooltip: strings.desktopDragToReorder,
                          onTap: () {
                            Navigator.pop(ctx);
                            ref
                                .read(desktopPlaylistNavProvider.notifier)
                                .openUserPlaylist(id, pl.name);
                            widget.select(1);
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _savePanelOpen(bool open) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kRightOpenPref, open);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(stringsProvider);
    ref.listen(
      playbackControllerProvider.select((s) => s.value?.errorMessage),
      (_, error) {
        if (error == PlaybackStateData.identityFailure) {
          LirveloToast.show(
            ToastMessage(content: Text(strings.playbackSyncFailed)),
          );
        }
      },
    );
    final tokens = LirveloThemeTokens.of(context);
    final brightness = Theme.of(context).brightness;
    syncDesktopWindowTheme(tokens, brightness);

    ref.watch(themeControllerProvider);

    return LayoutBuilder(
      builder: (context, bounds) {
        final size = bounds.biggest;
        final width = size.width;
        final bodyWidth = _fullscreen ? math.min(width, 2080.0) : width;
        final previous = _mode;
        final resolvedMode = DesktopMode.resolve(size, previous);
        final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
        final mode = _mode =
            (resolvedMode != DesktopMode.narrow &&
                resolvedMode.coverSide(
                      bodyWidth,
                      size.height,
                      textScale: textScale,
                    ) <
                    128)
            ? DesktopMode.narrow
            : resolvedMode;
        final dockWidth = mode.panel(
          bodyWidth,
          _rightWidth,
          restoring: _wasDocked == false,
        );
        final dockRightPanel = dockWidth > 0;
        _wasDocked = dockRightPanel;
        if (dockRightPanel) _drawerOpen = false;
        final panelOpen = dockRightPanel
            ? (_panelOpenPreference ?? true)
            : _drawerOpen;
        final panelWidth = dockRightPanel
            ? dockWidth
            : (bodyWidth - 24).clamp(0.0, 360.0);
        final player = ref.read(playbackControllerProvider.notifier);
        void setPanelOpen(bool open, [DesktopRightTab? tab]) {
          if (open && !panelOpen && !dockRightPanel) {
            _restoreFocus = FocusManager.instance.primaryFocus;
          }
          setState(() {
            if (dockRightPanel) _panelOpenPreference = open;
            _drawerOpen = !dockRightPanel && open;
            if (tab != null) _panelTab = tab;
          });
          if (dockRightPanel) unawaited(_savePanelOpen(open));
          if (!dockRightPanel) {
            if (open) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && _drawerOpen) _panelFocus.requestFocus();
              });
            } else {
              final restore = _restoreFocus;
              _restoreFocus = null;
              if (restore != null) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted &&
                      restore.context != null &&
                      restore.canRequestFocus) {
                    restore.requestFocus();
                  }
                });
              }
            }
          }
        }

        void togglePanelTab(DesktopRightTab tab) =>
            setPanelOpen(!(panelOpen && _panelTab == tab), tab);
        void expand() =>
            ref.read(widgetOpenNowPlayingProvider.notifier).requestOpen();
        void closeNowPlaying() {
          if (!_nowPlayingOverlayOpen) return;
          final restore = _nowPlayingRestoreFocus;
          _nowPlayingRestoreFocus = null;
          setState(() {
            _nowPlayingOverlayOpen = false;
            _nowPlayingFullyOpaque = false;
          });
          if (restore != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted &&
                  restore.context != null &&
                  restore.canRequestFocus) {
                restore.requestFocus();
              }
            });
          }
        }

        void closeNarrowSearch({bool clear = false}) {
          if (clear) _search.clear();
          final restore = _searchRestoreFocus;
          _searchRestoreFocus = null;
          setState(() => _searchOpen = false);
          if (restore != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted &&
                  restore.context != null &&
                  restore.canRequestFocus) {
                restore.requestFocus();
              }
            });
          }
        }

        void search() {
          if (_drawerOpen) setPanelOpen(false);
          if (!_searchOpen) {
            _searchRestoreFocus = FocusManager.instance.primaryFocus;
          }
          setState(() {
            _searchOpen = true;
            _nowPlayingOverlayOpen = false;
            _nowPlayingFullyOpaque = false;
          });
          widget.select(0);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _searchFocus.requestFocus();
          });
        }

        final items = [
          strings.desktopNavTracks,
          strings.desktopNavAlbums,
          strings.desktopNavArtists,
          strings.tabPlaylists,
          strings.desktopNavFolders,
        ];
        final active = widget.index == 0
            ? (_section == 3 ? 4 : _section)
            : widget.index == 1
            ? 3
            : -1;
        void navigate(int i) {
          _searchFocus.unfocus();
          if (_drawerOpen) setPanelOpen(false);
          _searchRestoreFocus = null;
          setState(() {
            _searchOpen = false;
            _jumpGroup = null;
            if (i != 3) _section = i == 4 ? 3 : i;
          });
          if (i == 3) {
            ref.read(desktopPlaylistNavProvider.notifier).openOverview();
          }
          widget.select(i == 3 ? 1 : 0);
        }

        final scale = MediaQuery.textScalerOf(context).scale(15) / 15;
        final tightChrome = width < 460;
        final iconSize = tightChrome ? 32.0 : 36.0;
        final tabPad = width >= 1280 ? 15.0 : 8.0;
        final tabStyle = tokens.bodyStyle(
          fontSize: 15,
          fontWeight: FontWeight.w500,
        );
        final textScaler = MediaQuery.textScalerOf(context);
        final textDirection = Directionality.of(context);
        final tabWidths = <double>[
          for (final item in items)
            (() {
              final p = TextPainter(
                text: TextSpan(text: item, style: tabStyle),
                textScaler: textScaler,
                textDirection: textDirection,
              )..layout();
              final w = p.width + 2 * tabPad;
              p.dispose();
              return w;
            })(),
        ];
        final totalTabsWidth = tabWidths.fold<double>(0, (s, w) => s + w);
        final compactBrand = width < 960 * scale;
        final brandWidth = compactBrand
            ? 30.0
            : (() {
                final bp = TextPainter(
                  text: TextSpan(
                    text: 'Lirvelo',
                    style: tokens.displayStyle(
                      fontSize: 21,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.6,
                    ),
                  ),
                  textScaler: textScaler,
                  textDirection: textDirection,
                )..layout();
                final w = 30.0 + 10.0 + bp.width;
                bp.dispose();
                return w;
              })();
        final innerWidth = width - 24.0;
        final leftChrome = brandWidth + 21.0;
        final rightChromeInline = 21.0 + iconSize * 3;
        final rightChromeIcon = iconSize * 4;
        final remainingForInlineSearch =
            innerWidth -
            leftChrome -
            totalTabsWidth -
            12.0 -
            rightChromeInline -
            4.0;
        final inlineSearch = remainingForInlineSearch >= 200.0;

        int visibleTabCount = items.length;
        if (!inlineSearch) {
          final tabsBudget =
              innerWidth - leftChrome - 12.0 - rightChromeIcon - 12.0;
          if (totalTabsWidth <= tabsBudget) {
            visibleTabCount = items.length;
          } else {
            final overflowBudget = tabsBudget - 40.0;
            var used = 0.0;
            var count = 0;
            for (final tw in tabWidths) {
              if (used + tw <= overflowBudget) {
                used += tw;
                count++;
              } else {
                break;
              }
            }
            visibleTabCount = count;
          }
        }
        final compact = visibleTabCount == 0;
        final hasOverflowTabs =
            !inlineSearch &&
            visibleTabCount > 0 &&
            visibleTabCount < items.length;
        final headerHeight = math.max(mode.header, textScaler.scale(15) + 14.0);
        final barHeight = (mode == DesktopMode.narrow || width < 720)
            ? math.max(
                mode.bar,
                34.0 + MediaQuery.textScalerOf(context).scale(14) + 12.0,
              )
            : mode.bar;
        final motion = LirveloMotionSpec.of(context);
        Widget action(
          String label,
          IconData icon,
          VoidCallback tap, {
          Color? color,
        }) => IconButton(
          tooltip: label,
          onPressed: tap,
          icon: Icon(icon, size: tightChrome ? 18 : 20, color: color),
          padding: EdgeInsets.zero,
          style: IconButton.styleFrom(
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          constraints: BoxConstraints.tightFor(
            width: iconSize,
            height: iconSize,
          ),
        );
        Widget hairlineDivider() => Container(
          width: 1,
          height: 20,
          margin: const EdgeInsets.symmetric(horizontal: 10),
          color: tokens.borderColor,
        );
        Widget searchField() => TextField(
          key: const Key('desktop_search'),
          controller: _search,
          focusNode: _searchFocus,
          onTap: () {
            if (widget.index != 0) widget.select(0);
          },
          style: tokens.bodyStyle(fontSize: 14),
          decoration: InputDecoration(
            isDense: true,
            hintText: strings.desktopSearchHint,
            hintMaxLines: 1,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 6,
            ),
            prefixIcon: const Icon(ActionIcons.search, size: 18),
            prefixIconConstraints: const BoxConstraints.tightFor(
              width: 34,
              height: 32,
            ),
            suffixIconConstraints: const BoxConstraints.tightFor(
              width: 34,
              height: 32,
            ),
            suffixIcon: ValueListenableBuilder(
              valueListenable: _search,
              builder: (_, v, _) => v.text.isEmpty
                  ? const SizedBox.shrink()
                  : action(strings.close, Icons.close, _search.clear),
            ),
            filled: true,
            fillColor: tokens.elevatedSurfaceColor,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(tokens.radiusPill),
              borderSide: BorderSide(color: tokens.borderColor),
            ),
          ),
        );
        final highContrast = MediaQuery.highContrastOf(context);
        final glassActive = tokens.useLiquidGlass && !highContrast;
        final topBarBorder = Border(
          bottom: BorderSide(color: tokens.borderColor),
        );
        final topBarGlassBorder = Border(
          bottom: BorderSide(
            color: LirveloGlassSpec.resolve(
              tokens,
              matteSurface: tokens.surfaceColor,
            ).specularBorderColor,
            width: 1.0,
          ),
        );
        Widget topBar() => LirveloGlassSurface(
          key: const Key('desktop_top_bar_glass'),
          enabled: tokens.useLiquidGlass,
          grouped: false,
          tokens: tokens,
          matteColor: tokens.surfaceColor,
          matteBorder: topBarBorder,
          glassBorder: topBarGlassBorder,
          child: Builder(
            builder: (barContext) {
              final barTokens = LirveloThemeTokens.of(barContext);
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    DesktopBrand(compact: compact || compactBrand),
                    if (compact || (!inlineSearch && _searchOpen))
                      SizedBox(width: tightChrome ? 8 : 12)
                    else
                      hairlineDivider(),
                    if (!inlineSearch && _searchOpen) ...[
                      Expanded(child: searchField()),
                      action(
                        strings.close,
                        Icons.close,
                        () => closeNarrowSearch(clear: true),
                      ),
                    ] else ...[
                      if (compact)
                        Expanded(
                          child: PopupMenuButton<int>(
                            tooltip: strings.libraryTitle,
                            onSelected: navigate,
                            itemBuilder: (_) => [
                              for (var i = 0; i < items.length; i++)
                                CheckedPopupMenuItem(
                                  value: i,
                                  checked: active == i,
                                  child: Text(items[i]),
                                ),
                            ],
                            child: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    active < 0
                                        ? strings.tabSettings
                                        : items[active],
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const Icon(Icons.expand_more),
                              ],
                            ),
                          ),
                        )
                      else ...[
                        for (var i = 0; i < visibleTabCount; i++)
                          Semantics(
                            selected: i == active,
                            button: true,
                            child: InkWell(
                              key: ValueKey('desktop_nav_$i'),
                              borderRadius: BorderRadius.circular(
                                barTokens.radiusSm,
                              ),
                              onTap: () => navigate(i),
                              child: Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: tabPad,
                                ),
                                child: AnimatedContainer(
                                  duration: motion.tabSelection,
                                  curve: LirveloMotionSpec.curveStandard,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    border: Border(
                                      bottom: BorderSide(
                                        width: 2,
                                        color: active == i
                                            ? (glassActive
                                                  ? barTokens.accentColor
                                                  : barTokens.focusOn(
                                                      barTokens.surfaceColor,
                                                    ))
                                            : Colors.transparent,
                                      ),
                                    ),
                                  ),
                                  child: Text(
                                    items[i],
                                    style: barTokens.bodyStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w500,
                                      color: i == active
                                          ? (glassActive
                                                ? barTokens.accentColor
                                                : barTokens.foregroundOn(
                                                    barTokens.surfaceColor,
                                                  ))
                                          : barTokens.textColor,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (hasOverflowTabs)
                          PopupMenuButton<int>(
                            key: const Key('desktop_nav_overflow'),
                            tooltip: strings.libraryTitle,
                            onSelected: navigate,
                            icon: Icon(
                              ActionIcons.horizontalMenu,
                              size: 20,
                              color: active >= visibleTabCount
                                  ? barTokens.accentColor
                                  : barTokens.textColor,
                            ),
                            padding: EdgeInsets.zero,
                            style: IconButton.styleFrom(
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            constraints: const BoxConstraints.tightFor(
                              width: 36,
                              height: 36,
                            ),
                            itemBuilder: (_) => [
                              for (
                                var i = visibleTabCount;
                                i < items.length;
                                i++
                              )
                                CheckedPopupMenuItem(
                                  value: i,
                                  checked: active == i,
                                  child: Text(items[i]),
                                ),
                            ],
                          ),
                        const SizedBox(width: 12),
                        if (!inlineSearch) const Spacer(),
                      ],
                      if (inlineSearch) ...[
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 480),
                              child: searchField(),
                            ),
                          ),
                        ),
                        hairlineDivider(),
                      ] else
                        action(
                          strings.desktopSearchHint,
                          ActionIcons.search,
                          search,
                        ),
                      action(strings.smartFavorites, ActionIcons.favoriteOff, () {
                        ref
                            .read(desktopPlaylistNavProvider.notifier)
                            .openFavorites();
                        widget.select(1);
                      }),
                      action(
                        strings.desktopMyPlaylists,
                        ActionIcons.playlistsInactive,
                        () => _playlistMenu(strings),
                      ),
                      action(
                        strings.tabSettings,
                        widget.index == 2
                            ? ActionIcons.settingsActive
                            : ActionIcons.settingsInactive,
                        () => widget.select(2),
                        color: widget.index == 2
                            ? (glassActive
                                  ? barTokens.accentColor
                                  : barTokens.foregroundOn(
                                      barTokens.surfaceColor,
                                    ))
                            : null,
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        );
        bool isTyping() =>
            isDesktopTextInputFocused(context, searchFocus: _searchFocus);

        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                search,
            const SingleActivator(
              LogicalKeyboardKey.space,
              includeRepeats: false,
            ): () {
              if (!isTyping()) player.togglePlayPause();
            },
            const SingleActivator(
              LogicalKeyboardKey.keyN,
              control: true,
              includeRepeats: false,
            ): expand,
            const SingleActivator(
              LogicalKeyboardKey.keyM,
              includeRepeats: false,
            ): () {
              if (!isTyping()) player.toggleMute();
            },
            const SingleActivator(
              LogicalKeyboardKey.keyQ,
              includeRepeats: false,
            ): () {
              if (!isTyping()) togglePanelTab(DesktopRightTab.queue);
            },
            const SingleActivator(
              LogicalKeyboardKey.keyL,
              includeRepeats: false,
            ): () {
              if (!isTyping()) togglePanelTab(DesktopRightTab.lyrics);
            },
            const SingleActivator(
              LogicalKeyboardKey.f11,
              includeRepeats: false,
            ): () {
              setState(() => _fullscreen = !_fullscreen);
              if (_isWindowsPlatform) {
                desktopNativeChannel.invokeMethod<void>('fullscreen');
              }
            },
            const SingleActivator(
              LogicalKeyboardKey.escape,
              includeRepeats: false,
            ): () {
              if (_nowPlayingOverlayOpen) {
                closeNowPlaying();
              } else if (_searchOpen && !inlineSearch) {
                closeNarrowSearch();
              } else if (panelOpen && !dockRightPanel) {
                setPanelOpen(false);
              }
            },
            const SingleActivator(LogicalKeyboardKey.mediaPlayPause):
                player.togglePlayPause,
            const SingleActivator(LogicalKeyboardKey.mediaTrackNext):
                player.next,
            const SingleActivator(LogicalKeyboardKey.mediaTrackPrevious):
                player.previous,
            const SingleActivator(LogicalKeyboardKey.arrowRight, control: true):
                player.next,
            const SingleActivator(LogicalKeyboardKey.arrowLeft, control: true):
                player.previous,
            const SingleActivator(
              LogicalKeyboardKey.arrowRight,
              shift: true,
            ): () {
              if (!isTyping()) {
                final current =
                    ref.read(playbackControllerProvider).value?.position ??
                    Duration.zero;
                final skip = ref.read(appSettingsProvider).skipSeconds;
                player.seek(current + Duration(seconds: skip));
              }
            },
            const SingleActivator(
              LogicalKeyboardKey.arrowLeft,
              shift: true,
            ): () {
              if (!isTyping()) {
                final current =
                    ref.read(playbackControllerProvider).value?.position ??
                    Duration.zero;
                final skip = ref.read(appSettingsProvider).skipSeconds;
                final target = current - Duration(seconds: skip);
                player.seek(target.isNegative ? Duration.zero : target);
              }
            },
            const SingleActivator(
              LogicalKeyboardKey.arrowUp,
              control: true,
            ): () {
              final vol =
                  ref.read(playbackControllerProvider).value?.volume ?? 1.0;
              player.setVolume((vol + 0.05).clamp(0.0, 1.0));
            },
            const SingleActivator(
              LogicalKeyboardKey.arrowDown,
              control: true,
            ): () {
              final vol =
                  ref.read(playbackControllerProvider).value?.volume ?? 1.0;
              player.setVolume((vol - 0.05).clamp(0.0, 1.0));
            },
          },
          child: Focus(
            autofocus: true,
            child: Stack(
              children: [
                TickerMode(
                  enabled: !_nowPlayingFullyOpaque,
                  child: ExcludeSemantics(
                    excluding: _nowPlayingFullyOpaque,
                    child: IgnorePointer(
                      ignoring: _nowPlayingFullyOpaque,
                      child: DecoratedBox(
                        decoration: glassActive
                            ? BoxDecoration(
                                color: tokens.backgroundColor,
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  stops: const [0.0, 0.48, 1.0],
                                  colors: [
                                    Color.alphaBlend(
                                      (tokens.dynamicCoverTheme &&
                                                  tokens.dynamicSeedArgb != null
                                              ? Color(tokens.dynamicSeedArgb!)
                                              : tokens.accentColor)
                                          .withValues(
                                            alpha: tokens.isLight ? 0.16 : 0.20,
                                          ),
                                      tokens.backgroundColor,
                                    ),
                                    tokens.backgroundColor,
                                    Color.alphaBlend(
                                      tokens.secondaryAccentColor.withValues(
                                        alpha: tokens.isLight ? 0.14 : 0.18,
                                      ),
                                      tokens.backgroundColor,
                                    ),
                                  ],
                                ),
                              )
                            : BoxDecoration(color: tokens.backgroundColor),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (glassActive) ...[
                              Positioned.fill(
                                child: IgnorePointer(
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient: RadialGradient(
                                        center: const Alignment(-0.78, 0.92),
                                        radius: 1.05,
                                        colors: [
                                          (tokens.dynamicCoverTheme &&
                                                      tokens.dynamicSeedArgb !=
                                                          null
                                                  ? Color(
                                                      tokens.dynamicSeedArgb!,
                                                    )
                                                  : tokens.accentColor)
                                              .withValues(
                                                alpha: tokens.isLight
                                                    ? 0.18
                                                    : 0.22,
                                              ),
                                          Colors.transparent,
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              Positioned.fill(
                                child: IgnorePointer(
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient: RadialGradient(
                                        center: const Alignment(0.84, -0.78),
                                        radius: 0.95,
                                        colors: [
                                          tokens.secondaryAccentColor
                                              .withValues(
                                                alpha: tokens.isLight
                                                    ? 0.14
                                                    : 0.18,
                                              ),
                                          Colors.transparent,
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            Column(
                              children: [
                                SizedBox(height: headerHeight, child: topBar()),
                            Expanded(
                              child: Center(
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: _fullscreen
                                        ? 2080
                                        : double.infinity,
                                  ),
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      Row(
                                        children: [
                                          if (mode != DesktopMode.narrow)
                                            SizedBox(
                                              width: mode.left(bodyWidth),
                                              child: RepaintBoundary(
                                                child: DesktopListeningArea(
                                                  artworkKey: _miniArt,
                                                  mode: mode,
                                                ),
                                              ),
                                            ),
                                          Expanded(
                                            child: RepaintBoundary(
                                              child: AnimatedContainer(
                                                duration: tokens
                                                    .atmosphereDuration(
                                                      context,
                                                    ),
                                                decoration: BoxDecoration(
                                                  gradient: widget.index == 0
                                                      ? tokens.artworkLight(
                                                          context,
                                                          base: tokens
                                                              .backgroundColor,
                                                          strength: .055,
                                                          center:
                                                              const Alignment(
                                                                -.7,
                                                                -.75,
                                                              ),
                                                        )
                                                      : null,
                                                ),
                                                child: PageStorage(
                                                  bucket: _pageStorageBucket,
                                                  child: switch (widget.index) {
                                                    0 => _libraryView(mode),
                                                    1 => widget.pages[1],
                                                    _ =>
                                                      const DesktopSettings(),
                                                  },
                                                ),
                                              ),
                                            ),
                                          ),
                                          SizedBox(
                                            width: dockRightPanel && panelOpen
                                                ? panelWidth
                                                : 0,
                                          ),
                                        ],
                                      ),
                                      if (!dockRightPanel && panelOpen)
                                        ModalBarrier(
                                          dismissible: true,
                                          onDismiss: () => setPanelOpen(false),
                                          color: Colors.black38,
                                        ),
                                      Positioned(
                                        right: 0,
                                        top: 0,
                                        bottom: 0,
                                        width: panelWidth,
                                        child: DesktopReveal(
                                          visible: panelOpen,
                                          child: FocusScope(
                                            node: _panelFocus,
                                            child: TickerMode(
                                              enabled: panelOpen,
                                              child: RepaintBoundary(
                                                child: Stack(
                                                  fit: StackFit.expand,
                                                  children: [
                                                    DesktopRightPanel(
                                                      width: panelWidth,
                                                      activeTab: _panelTab,
                                                      isOverlay:
                                                          !dockRightPanel,
                                                      onClose: () =>
                                                          setPanelOpen(false),
                                                      onSelectTab: (tab) =>
                                                          setState(
                                                            () =>
                                                                _panelTab = tab,
                                                          ),
                                                    ),
                                                    if (dockRightPanel)
                                                      Positioned(
                                                        left: 0,
                                                        top: 0,
                                                        bottom: 0,
                                                        child: _DesktopResizeDivider(
                                                          tooltip: strings
                                                              .desktopResizeResetTooltip,
                                                          onDragDelta: (dx) =>
                                                              setState(
                                                                () => _rightWidth =
                                                                    mode.panel(
                                                                      bodyWidth,
                                                                      panelWidth -
                                                                          dx,
                                                                    ),
                                                              ),
                                                          onDragEnd: () =>
                                                              _savePaneWidth(
                                                                _kRightWidthPref,
                                                                _rightWidth,
                                                              ),
                                                          onReset: () {
                                                            setState(
                                                              () =>
                                                                  _rightWidth =
                                                                      0,
                                                            );
                                                            _savePaneWidth(
                                                              _kRightWidthPref,
                                                              0,
                                                            );
                                                          },
                                                        ),
                                                      ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            LirveloGlassSurface(
                              key: const Key('desktop_bottom_bar_glass'),
                              enabled: tokens.useLiquidGlass,
                              grouped: false,
                              tokens: tokens,
                              height: barHeight,
                              animationDuration: tokens.atmosphereDuration(
                                context,
                              ),
                              matteColor: tokens.backgroundColor,
                              matteGradient: tokens.artworkLight(
                                context,
                                base: tokens.backgroundColor,
                                strength: .08,
                                center: const Alignment(-.78, 0),
                                radius: 4.5,
                              ),
                              matteBorder: Border(
                                top: BorderSide(color: tokens.borderColor),
                              ),
                              glassBorder: Border(
                                top: BorderSide(
                                  color: LirveloGlassSpec.resolve(
                                    tokens,
                                    matteSurface: tokens.backgroundColor,
                                  ).specularBorderColor,
                                  width: 1.0,
                                ),
                              ),
                              child: DesktopPlayerBar(
                                artworkKey: _miniArt,
                                compact: mode == DesktopMode.narrow,
                                panelOpen: panelOpen,
                                activePanelTab: _panelTab,
                                onToggleQueue: () =>
                                    togglePanelTab(DesktopRightTab.queue),
                                onToggleLyrics: () =>
                                    togglePanelTab(DesktopRightTab.lyrics),
                              ),
                            ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned.fill(
                  child: DesktopReveal(
                    vertical: true,
                    visible: _nowPlayingOverlayOpen,
                    onFullyVisibleChanged: (opaque) {
                      if (mounted && _nowPlayingFullyOpaque != opaque) {
                        setState(() => _nowPlayingFullyOpaque = opaque);
                      }
                    },
                    flight: (progress, body) => Stack(
                      key: _stage,
                      fit: StackFit.expand,
                      children: [
                        if (progress < 1)
                          IgnorePointer(
                            child: ColoredBox(
                              color: tokens.backgroundColor.withValues(
                                alpha: (progress * 2.8).clamp(0.0, 1.0),
                              ),
                            ),
                          ),
                        DesktopFlightScope(
                          key: const ValueKey('full-player'),
                          flying: progress < 1,
                          child: body,
                        ),
                        if (progress < 1)
                          IgnorePointer(
                            child: DesktopCoverFlight(
                              progress: progress,
                              mini: () => _coverRect(_miniArt),
                              full: () => _coverRect(_largeArt),
                            ),
                          ),
                      ],
                    ),
                    child: TickerMode(
                      enabled: _nowPlayingOverlayOpen,
                      child: DesktopNowPlayingOverlay(
                        artworkKey: _largeArt,
                        fullscreen: _fullscreen,
                        onClose: closeNowPlaying,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _DesktopResizeDivider extends StatefulWidget {
  const _DesktopResizeDivider({
    required this.tooltip,
    required this.onDragDelta,
    required this.onDragEnd,
    required this.onReset,
  });

  final String tooltip;
  final ValueChanged<double> onDragDelta;
  final VoidCallback onDragEnd;
  final VoidCallback onReset;

  @override
  State<_DesktopResizeDivider> createState() => _DesktopResizeDividerState();
}

class _DesktopResizeDividerState extends State<_DesktopResizeDivider> {
  bool _hovered = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    final active = _hovered || _dragging;

    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 650),
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeColumn,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onDoubleTap: widget.onReset,
          onHorizontalDragStart: (_) => setState(() => _dragging = true),
          onHorizontalDragUpdate: (d) => widget.onDragDelta(d.delta.dx),
          onHorizontalDragEnd: (_) {
            setState(() => _dragging = false);
            widget.onDragEnd();
          },
          onHorizontalDragCancel: () {
            setState(() => _dragging = false);
            widget.onDragEnd();
          },
          child: SizedBox(
            width: 8,
            child: Center(
              child: AnimatedContainer(
                duration: LirveloMotionSpec.of(context).fastFade,
                width: active ? 3 : 1.5,
                height: active ? 48 : 20,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(2),
                  color: active
                      ? tokens.accentColor.withValues(alpha: 0.85)
                      : MediaQuery.highContrastOf(context)
                      ? tokens.textColor
                      : tokens.borderColor.withValues(alpha: 0.7),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarPlaylistTile extends StatefulWidget {
  const _SidebarPlaylistTile({
    super.key,
    required this.index,
    required this.playlist,
    required this.coverPaths,
    required this.customCoverPath,
    required this.coverRevision,
    required this.active,
    required this.tokens,
    required this.dragTooltip,
    required this.onTap,
  });

  final int index;
  final rust_pl.Playlist playlist;
  final List<String> coverPaths;
  final String? customCoverPath;
  final int coverRevision;
  final bool active;
  final LirveloThemeTokens tokens;
  final String dragTooltip;
  final VoidCallback onTap;

  @override
  State<_SidebarPlaylistTile> createState() => _SidebarPlaylistTileState();
}

class _SidebarPlaylistTileState extends State<_SidebarPlaylistTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = widget.tokens;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Material(
          color: widget.active
              ? tokens.elevatedSurfaceColor
              : Colors.transparent,
          borderRadius: BorderRadius.circular(tokens.controlRadius),
          child: InkWell(
            borderRadius: BorderRadius.circular(tokens.controlRadius),
            hoverColor: tokens.elevatedSurfaceColor.withValues(alpha: 0.6),
            onTap: widget.onTap,
            child: SizedBox(
              height: 32,
              child: Row(
                children: [
                  const SizedBox(width: 8),
                  PlaylistArtworkCollage(
                    coverPaths: widget.coverPaths,
                    customCoverPath: widget.customCoverPath,
                    cacheRevision: widget.coverRevision,
                    size: 24,
                    tokens: tokens,
                    radius: tokens.controlRadius * 0.6,
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      widget.playlist.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tokens.bodyStyle(
                        color: widget.active
                            ? tokens.accentColor
                            : tokens.subtextColor,
                        fontSize: 13,
                        fontWeight: widget.active
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                  if (_hovered)
                    ReorderableDragStartListener(
                      index: widget.index,
                      child: Tooltip(
                        message: widget.dragTooltip,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: Icon(
                            Icons.drag_indicator_rounded,
                            size: 15,
                            color: tokens.subtextColor,
                          ),
                        ),
                      ),
                    )
                  else
                    const SizedBox(width: 6),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
