import 'dart:async';
import 'dart:io';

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
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/src/rust/api/playlists.dart' as rust_pl;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';
import 'package:lirvelo/ui/components/playlist_artwork_collage.dart';
import 'package:lirvelo/ui/playlists/playlists_tab.dart';

import 'desktop_brand.dart';
import 'desktop_motion.dart';
import 'desktop_library_view.dart';
import 'desktop_player.dart';
import 'desktop_settings.dart';

const _kSidebarWidthPref = 'desktop_sidebar_width';
const _kRightWidthPref = 'desktop_right_width';
const _kPlaylistOrderPref = 'desktop_playlist_order';
const _kDefaultSidebarWidth = 224.0;
const _kDefaultRightWidth = 336.0;
const _kSidebarCollapsedWidth = 58.0;
const _kRightCollapsedWidth = 56.0;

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
  DesktopRightTab _panelTab = DesktopRightTab.nowPlaying;
  double _sidebarWidth = _kDefaultSidebarWidth;
  double _rightWidth = _kDefaultRightWidth;
  bool _nowPlayingOverlayOpen = false;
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
  int _favoritesCount = 0;
  String? _jumpGroup;
  int _jumpNonce = 0;

  bool get _isWindowsPlatform =>
      defaultTargetPlatform == TargetPlatform.windows && Platform.isWindows;

  Future<void> _addFolder() async {
    await ref.read(libraryProvider.notifier).requestPermission();
    await ref.read(desktopRootsProvider.notifier).refresh();
  }

  Future<void> _loadPaneWidths() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      final sw = prefs.getDouble(_kSidebarWidthPref);
      final rw = prefs.getDouble(_kRightWidthPref);
      setState(() {
        if (sw != null) {
          _sidebarWidth = sw < 136.0
              ? _kSidebarCollapsedWidth
              : sw.clamp(168.0, 300.0);
        }
        if (rw != null) {
          _rightWidth = rw < 175.0
              ? _kRightCollapsedWidth
              : rw.clamp(260.0, 500.0);
        }
      });
    } catch (_) {}
  }

  Future<void> _loadSidebarPlaylists() async {
    try {
      final dbPath = await AppPaths.databasePath();
      final prefs = await SharedPreferences.getInstance();
      final savedOrder = prefs.getStringList(_kPlaylistOrderPref) ?? const [];
      final results = await Future.wait([
        rust_pl.listPlaylistSummaries(
          dbPath: dbPath,
          selectedTrackIds: Int64List.fromList(const []),
        ),
        rust_lib.listFavoriteTracks(dbPath: dbPath),
      ]);
      if (!mounted) return;
      final summaries = results[0] as List<rust_pl.PlaylistSummary>;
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
        _favoritesCount = (results[1] as List<rust_lib.Track>).length;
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
        setState(() => _nowPlayingOverlayOpen = true);
      }
    });
    ref.listenManual(desktopLibraryJumpProvider, (prev, next) {
      if (!mounted || next.nonce == 0 || next.nonce == prev?.nonce) return;
      setState(() {
        _nowPlayingOverlayOpen = false;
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
    super.dispose();
  }

  void _togglePanelTab(DesktopRightTab target, bool currentlyOpen) {
    setState(() {
      if (currentlyOpen && _panelTab == target) {
        _panelOpenPreference = false;
      } else {
        _panelTab = target;
        _panelOpenPreference = true;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);
    final brightness = Theme.of(context).brightness;
    syncDesktopWindowTheme(tokens, brightness);

    ref.watch(themeControllerProvider);

    final width = MediaQuery.sizeOf(context).width;
    final wideSidebar = width >= 920;
    final dockRightPanel = width >= 1160;
    final hasTrack = ref.watch(
      playbackControllerProvider.select((a) => a.value?.currentTrack != null),
    );
    final panelOpen =
        _panelOpenPreference ??
        (dockRightPanel && hasTrack && widget.index == 0);
    final player = ref.read(playbackControllerProvider.notifier);

    final showingCover =
        panelOpen &&
        _panelTab == DesktopRightTab.nowPlaying &&
        (!dockRightPanel || _rightWidth >= 175);
    void toggleCover() {
      setState(() {
        _panelTab = DesktopRightTab.nowPlaying;
        _panelOpenPreference = !showingCover;
        if (!showingCover && _rightWidth < 175) {
          _rightWidth = _kDefaultRightWidth;
          unawaited(_savePaneWidth(_kRightWidthPref, _rightWidth));
        }
      });
    }

    bool isTyping() =>
        _searchFocus.hasFocus ||
        FocusManager.instance.primaryFocus?.context?.widget is EditableText;

    final showExpandedSidebar = wideSidebar && _sidebarWidth >= 136.0;
    final effectiveSidebarWidth = wideSidebar
        ? (_sidebarWidth < 136.0 ? _kSidebarCollapsedWidth : _sidebarWidth)
        : _kSidebarCollapsedWidth;
    final effectiveRightWidth = _rightWidth < 175.0
        ? _kRightCollapsedWidth
        : _rightWidth;

    BoxDecoration paneDecoration() => BoxDecoration(
      color: tokens.surfaceColor,
      borderRadius: BorderRadius.circular(tokens.radiusSm),
    );

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
          widget.select(0);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _searchFocus.requestFocus();
          });
        },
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
        ): toggleCover,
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
          if (!isTyping()) _togglePanelTab(DesktopRightTab.queue, panelOpen);
        },
        const SingleActivator(
          LogicalKeyboardKey.keyL,
          includeRepeats: false,
        ): () {
          if (!isTyping()) _togglePanelTab(DesktopRightTab.lyrics, panelOpen);
        },
        const SingleActivator(
          LogicalKeyboardKey.f11,
          includeRepeats: false,
        ): () {
          if (_isWindowsPlatform) {
            desktopNativeChannel.invokeMethod<void>('fullscreen');
          }
        },
        const SingleActivator(
          LogicalKeyboardKey.escape,
          includeRepeats: false,
        ): () {
          if (_nowPlayingOverlayOpen) {
            setState(() => _nowPlayingOverlayOpen = false);
          } else if (panelOpen && !dockRightPanel) {
            setState(() => _panelOpenPreference = false);
          }
        },
        const SingleActivator(LogicalKeyboardKey.mediaPlayPause):
            player.togglePlayPause,
        const SingleActivator(LogicalKeyboardKey.mediaTrackNext): player.next,
        const SingleActivator(LogicalKeyboardKey.mediaTrackPrevious):
            player.previous,
        const SingleActivator(LogicalKeyboardKey.arrowRight, control: true):
            player.next,
        const SingleActivator(LogicalKeyboardKey.arrowLeft, control: true):
            player.previous,
        const SingleActivator(LogicalKeyboardKey.arrowRight, shift: true): () {
          if (!isTyping()) {
            final current =
                ref.read(playbackControllerProvider).value?.position ??
                Duration.zero;
            final skip = ref.read(appSettingsProvider).skipSeconds;
            player.seek(current + Duration(seconds: skip));
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true): () {
          if (!isTyping()) {
            final current =
                ref.read(playbackControllerProvider).value?.position ??
                Duration.zero;
            final skip = ref.read(appSettingsProvider).skipSeconds;
            final target = current - Duration(seconds: skip);
            player.seek(target.isNegative ? Duration.zero : target);
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowUp, control: true): () {
          final vol = ref.read(playbackControllerProvider).value?.volume ?? 1.0;
          player.setVolume((vol + 0.05).clamp(0.0, 1.0));
        },
        const SingleActivator(LogicalKeyboardKey.arrowDown, control: true): () {
          final vol = ref.read(playbackControllerProvider).value?.volume ?? 1.0;
          player.setVolume((vol - 0.05).clamp(0.0, 1.0));
        },
      },
      child: Focus(
        autofocus: true,
        child: Stack(
          children: [
            ColoredBox(
              color: tokens.backgroundColor,
              child: Padding(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          // Left Sidebar (Floating Pane)
                          Container(
                            width: effectiveSidebarWidth,
                            color: tokens.backgroundColor,
                            padding: EdgeInsets.symmetric(
                              horizontal: showExpandedSidebar ? 10 : 6,
                            ),
                            child: Column(
                              children: [
                                SizedBox(
                                  height: 58,
                                  child: Row(
                                    mainAxisAlignment: showExpandedSidebar
                                        ? MainAxisAlignment.spaceBetween
                                        : MainAxisAlignment.center,
                                    children: [
                                      if (showExpandedSidebar)
                                        Expanded(
                                          child: Padding(
                                            padding: const EdgeInsets.only(
                                              left: 8,
                                            ),
                                            child: Align(
                                              alignment: Alignment.centerLeft,
                                              child: FittedBox(
                                                fit: BoxFit.scaleDown,
                                                child: DesktopBrand(
                                                  compact: false,
                                                ),
                                              ),
                                            ),
                                          ),
                                        )
                                      else
                                        InkWell(
                                          onTap: wideSidebar
                                              ? () {
                                                  setState(
                                                    () => _sidebarWidth =
                                                        _kDefaultSidebarWidth,
                                                  );
                                                  unawaited(
                                                    _savePaneWidth(
                                                      _kSidebarWidthPref,
                                                      _kDefaultSidebarWidth,
                                                    ),
                                                  );
                                                }
                                              : null,
                                          borderRadius: BorderRadius.circular(
                                            8,
                                          ),
                                          child: const Padding(
                                            padding: EdgeInsets.all(4),
                                            child: DesktopBrand(compact: true),
                                          ),
                                        ),
                                      if (wideSidebar && showExpandedSidebar)
                                        IconButton(
                                          tooltip: strings.desktopCollapsePanel,
                                          icon: Icon(
                                            Icons.chevron_left_rounded,
                                            size: 18,
                                            color: tokens.subtextColor,
                                          ),
                                          constraints:
                                              const BoxConstraints.tightFor(
                                                width: 28,
                                                height: 28,
                                              ),
                                          padding: EdgeInsets.zero,
                                          onPressed: () {
                                            setState(
                                              () => _sidebarWidth =
                                                  _kSidebarCollapsedWidth,
                                            );
                                            unawaited(
                                              _savePaneWidth(
                                                _kSidebarWidthPref,
                                                _kSidebarCollapsedWidth,
                                              ),
                                            );
                                          },
                                        ),
                                    ],
                                  ),
                                ),
                                Expanded(
                                  child: ListView(
                                    primary: false,
                                    padding: EdgeInsets.zero,
                                    children: [
                                      if (showExpandedSidebar)
                                        Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                            10,
                                            6,
                                            0,
                                            6,
                                          ),
                                          child: Text(
                                            strings.desktopNavCollection,
                                            style: tokens.bodyStyle(
                                              fontSize: 10,
                                              letterSpacing: 1.4,
                                              fontWeight: FontWeight.w700,
                                              color: tokens.subtextColor,
                                            ),
                                          ),
                                        ),
                                      for (final (i, icon, title) in [
                                        (
                                          0,
                                          Icons.music_note_rounded,
                                          strings.desktopNavTracks,
                                        ),
                                        (
                                          1,
                                          Icons.album_outlined,
                                          strings.desktopNavAlbums,
                                        ),
                                        (
                                          2,
                                          Icons.people_outline_rounded,
                                          strings.desktopNavArtists,
                                        ),
                                        (
                                          3,
                                          Icons.folder_outlined,
                                          strings.desktopNavFolders,
                                        ),
                                      ])
                                        _SidebarLink(
                                          icon: icon,
                                          title: title,
                                          active:
                                              widget.index == 0 &&
                                              _section == i,
                                          wide: showExpandedSidebar,
                                          tokens: tokens,
                                          onTap: () {
                                            setState(() => _section = i);
                                            widget.select(0);
                                          },
                                        ),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 8,
                                        ),
                                        child: Divider(
                                          color: tokens.borderColor.withValues(
                                            alpha: 0.6,
                                          ),
                                          height: 1,
                                        ),
                                      ),
                                      _SidebarLink(
                                        icon: Icons.queue_music_rounded,
                                        title: strings.tabPlaylists,
                                        active:
                                            widget.index == 1 &&
                                            ref
                                                    .watch(
                                                      desktopPlaylistNavProvider,
                                                    )
                                                    .type ==
                                                DesktopPlaylistTargetType
                                                    .overview,
                                        wide: showExpandedSidebar,
                                        tokens: tokens,
                                        onTap: () {
                                          ref
                                              .read(
                                                desktopPlaylistNavProvider
                                                    .notifier,
                                              )
                                              .openOverview();
                                          widget.select(1);
                                        },
                                      ),
                                      if (showExpandedSidebar) ...[
                                        Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                            10,
                                            12,
                                            2,
                                            4,
                                          ),
                                          child: Row(
                                            children: [
                                              Expanded(
                                                child: Text(
                                                  strings
                                                      .desktopSidebarPlaylists,
                                                  style: tokens.bodyStyle(
                                                    fontSize: 10,
                                                    letterSpacing: 1.4,
                                                    fontWeight: FontWeight.w700,
                                                    color: tokens.subtextColor,
                                                  ),
                                                ),
                                              ),
                                              IconButton(
                                                tooltip: strings
                                                    .desktopCreatePlaylistTooltip,
                                                onPressed: () => unawaited(
                                                  _createSidebarPlaylist(
                                                    strings,
                                                  ),
                                                ),
                                                icon: Icon(
                                                  Icons.add_rounded,
                                                  size: 16,
                                                  color: tokens.subtextColor,
                                                ),
                                                constraints:
                                                    const BoxConstraints.tightFor(
                                                      width: 24,
                                                      height: 24,
                                                    ),
                                                padding: EdgeInsets.zero,
                                              ),
                                            ],
                                          ),
                                        ),
                                        _SidebarLink(
                                          icon: Icons.favorite_rounded,
                                          iconColor:
                                              tokens.secondaryAccentColor,
                                          title: _favoritesCount > 0
                                              ? '${strings.smartFavorites} ($_favoritesCount)'
                                              : strings.smartFavorites,
                                          active:
                                              widget.index == 1 &&
                                              ref
                                                      .watch(
                                                        desktopPlaylistNavProvider,
                                                      )
                                                      .type ==
                                                  DesktopPlaylistTargetType
                                                      .favorites,
                                          wide: true,
                                          tokens: tokens,
                                          onTap: () {
                                            ref
                                                .read(
                                                  desktopPlaylistNavProvider
                                                      .notifier,
                                                )
                                                .openFavorites();
                                            widget.select(1);
                                          },
                                        ),
                                        ReorderableListView.builder(
                                          shrinkWrap: true,
                                          physics:
                                              const NeverScrollableScrollPhysics(),
                                          buildDefaultDragHandles: false,
                                          itemCount: _sidebarPlaylists.length,
                                          onReorderItem:
                                              _reorderSidebarPlaylists,
                                          itemBuilder: (context, index) {
                                            final pl = _sidebarPlaylists[index];
                                            final plId = pl.id.toInt();
                                            final navState = ref.watch(
                                              desktopPlaylistNavProvider,
                                            );
                                            final isActive =
                                                widget.index == 1 &&
                                                navState.type ==
                                                    DesktopPlaylistTargetType
                                                        .userPlaylist &&
                                                navState.playlistId == plId;
                                            final customCover = ref
                                                .watch(playlistCoversProvider)
                                                .coverPathFor(plId);
                                            final coverRev = ref
                                                .watch(playlistCoversProvider)
                                                .revisionFor(plId);

                                            return _SidebarPlaylistTile(
                                              key: ValueKey('sb_pl_$plId'),
                                              index: index,
                                              playlist: pl,
                                              coverPaths:
                                                  _playlistCovers[plId] ??
                                                  const [],
                                              customCoverPath: customCover,
                                              coverRevision: coverRev,
                                              active: isActive,
                                              tokens: tokens,
                                              dragTooltip:
                                                  strings.desktopDragToReorder,
                                              onTap: () {
                                                ref
                                                    .read(
                                                      desktopPlaylistNavProvider
                                                          .notifier,
                                                    )
                                                    .openUserPlaylist(
                                                      plId,
                                                      pl.name,
                                                    );
                                                widget.select(1);
                                              },
                                            );
                                          },
                                        ),
                                      ] else ...[
                                        _SidebarLink(
                                          icon: Icons.favorite_rounded,
                                          iconColor:
                                              tokens.secondaryAccentColor,
                                          title: strings.smartFavorites,
                                          active:
                                              widget.index == 1 &&
                                              ref
                                                      .watch(
                                                        desktopPlaylistNavProvider,
                                                      )
                                                      .type ==
                                                  DesktopPlaylistTargetType
                                                      .favorites,
                                          wide: false,
                                          tokens: tokens,
                                          onTap: () {
                                            ref
                                                .read(
                                                  desktopPlaylistNavProvider
                                                      .notifier,
                                                )
                                                .openFavorites();
                                            widget.select(1);
                                          },
                                        ),
                                        for (final pl in _sidebarPlaylists)
                                          _CompactSidebarPlaylistButton(
                                            playlist: pl,
                                            coverPaths:
                                                _playlistCovers[pl.id
                                                    .toInt()] ??
                                                const [],
                                            customCoverPath: ref
                                                .watch(playlistCoversProvider)
                                                .coverPathFor(pl.id.toInt()),
                                            coverRevision: ref
                                                .watch(playlistCoversProvider)
                                                .revisionFor(pl.id.toInt()),
                                            active:
                                                widget.index == 1 &&
                                                ref
                                                        .watch(
                                                          desktopPlaylistNavProvider,
                                                        )
                                                        .type ==
                                                    DesktopPlaylistTargetType
                                                        .userPlaylist &&
                                                ref
                                                        .watch(
                                                          desktopPlaylistNavProvider,
                                                        )
                                                        .playlistId ==
                                                    pl.id.toInt(),
                                            tokens: tokens,
                                            onTap: () {
                                              ref
                                                  .read(
                                                    desktopPlaylistNavProvider
                                                        .notifier,
                                                  )
                                                  .openUserPlaylist(
                                                    pl.id.toInt(),
                                                    pl.name,
                                                  );
                                              widget.select(1);
                                            },
                                          ),
                                      ],
                                    ],
                                  ),
                                ),
                                _SidebarLink(
                                  icon: Icons.view_sidebar_outlined,
                                  title: strings.desktopPlayingPanel,
                                  active: showingCover,
                                  wide: showExpandedSidebar,
                                  tokens: tokens,
                                  onTap: toggleCover,
                                ),
                                _SidebarLink(
                                  icon: Icons.create_new_folder_outlined,
                                  title: strings.desktopAddFolder,
                                  active: false,
                                  wide: showExpandedSidebar,
                                  tokens: tokens,
                                  onTap: _addFolder,
                                ),
                                _SidebarLink(
                                  icon: Icons.settings_outlined,
                                  title: strings.tabSettings,
                                  active: widget.index == 2,
                                  wide: showExpandedSidebar,
                                  tokens: tokens,
                                  onTap: () => widget.select(2),
                                ),
                                const SizedBox(height: 8),
                              ],
                            ),
                          ),

                          if (wideSidebar)
                            _DesktopResizeDivider(
                              tooltip: strings.desktopResizeResetTooltip,
                              onDragDelta: (dx) {
                                setState(() {
                                  _sidebarWidth = (_sidebarWidth + dx).clamp(
                                    _kSidebarCollapsedWidth,
                                    300.0,
                                  );
                                });
                              },
                              onDragEnd: () {
                                final snapped = _sidebarWidth < 136.0
                                    ? _kSidebarCollapsedWidth
                                    : _sidebarWidth.clamp(168.0, 300.0);
                                setState(() => _sidebarWidth = snapped);
                                unawaited(
                                  _savePaneWidth(_kSidebarWidthPref, snapped),
                                );
                              },
                              onReset: () {
                                setState(
                                  () => _sidebarWidth = _kDefaultSidebarWidth,
                                );
                                unawaited(
                                  _savePaneWidth(
                                    _kSidebarWidthPref,
                                    _kDefaultSidebarWidth,
                                  ),
                                );
                              },
                            )
                          else
                            const SizedBox(width: 8),

                          // Center Content + Resizable Right Panel
                          Expanded(
                            child: Stack(
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Container(
                                        clipBehavior: Clip.antiAlias,
                                        decoration: paneDecoration(),
                                        child: DesktopEntrance(
                                          offset: 6,
                                          key: ValueKey('pane_${widget.index}'),
                                          child: switch (widget.index) {
                                            0 => DesktopLibraryView(
                                              section: _section,
                                              focus: _searchFocus,
                                              addFolder: _addFolder,
                                              jumpGroup: _jumpGroup,
                                              jumpNonce: _jumpNonce,
                                              onJumpSection: (s) {
                                                setState(() {
                                                  _section = s;
                                                  _jumpGroup = null;
                                                });
                                                widget.select(0);
                                              },
                                            ),
                                            1 => widget.pages[1],
                                            _ => const DesktopSettings(),
                                          },
                                        ),
                                      ),
                                    ),
                                    if (dockRightPanel)
                                      DesktopReveal(
                                        visible: panelOpen,
                                        docked: true,
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            _DesktopResizeDivider(
                                              tooltip: strings
                                                  .desktopResizeResetTooltip,
                                              onDragDelta: (dx) {
                                                setState(() {
                                                  _rightWidth =
                                                      (_rightWidth - dx).clamp(
                                                        _kRightCollapsedWidth,
                                                        500.0,
                                                      );
                                                });
                                              },
                                              onDragEnd: () {
                                                final snapped =
                                                    _rightWidth < 175.0
                                                    ? _kRightCollapsedWidth
                                                    : _rightWidth.clamp(
                                                        260.0,
                                                        500.0,
                                                      );
                                                setState(
                                                  () => _rightWidth = snapped,
                                                );
                                                unawaited(
                                                  _savePaneWidth(
                                                    _kRightWidthPref,
                                                    snapped,
                                                  ),
                                                );
                                              },
                                              onReset: () {
                                                setState(
                                                  () => _rightWidth =
                                                      _kDefaultRightWidth,
                                                );
                                                unawaited(
                                                  _savePaneWidth(
                                                    _kRightWidthPref,
                                                    _kDefaultRightWidth,
                                                  ),
                                                );
                                              },
                                            ),
                                            Container(
                                              width: effectiveRightWidth,
                                              clipBehavior: Clip.antiAlias,
                                              decoration: paneDecoration(),
                                              child: DesktopRightPanel(
                                                width: effectiveRightWidth,
                                                activeTab: _panelTab,
                                                onSelectTab: (tab) => setState(
                                                  () => _panelTab = tab,
                                                ),
                                                onToggleCollapse: () {
                                                  final next =
                                                      effectiveRightWidth <=
                                                          96.0
                                                      ? _kDefaultRightWidth
                                                      : _kRightCollapsedWidth;
                                                  setState(
                                                    () => _rightWidth = next,
                                                  );
                                                  unawaited(
                                                    _savePaneWidth(
                                                      _kRightWidthPref,
                                                      next,
                                                    ),
                                                  );
                                                },
                                                onClose: () => setState(
                                                  () => _panelOpenPreference =
                                                      false,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                  ],
                                ),
                                if (!dockRightPanel)
                                  Positioned.fill(
                                    child: DesktopReveal(
                                      visible: panelOpen,
                                      child: Stack(
                                        children: [
                                          Positioned.fill(
                                            child: GestureDetector(
                                              onTap: () => setState(
                                                () => _panelOpenPreference =
                                                    false,
                                              ),
                                              child: ColoredBox(
                                                color: Colors.black.withValues(
                                                  alpha: 0.45,
                                                ),
                                              ),
                                            ),
                                          ),
                                          Align(
                                            alignment: Alignment.centerRight,
                                            child: Container(
                                              width: effectiveRightWidth.clamp(
                                                280.0,
                                                380.0,
                                              ),
                                              clipBehavior: Clip.antiAlias,
                                              decoration: paneDecoration(),
                                              child: DesktopRightPanel(
                                                width: effectiveRightWidth
                                                    .clamp(280.0, 380.0),
                                                activeTab: _panelTab,
                                                onSelectTab: (tab) => setState(
                                                  () => _panelTab = tab,
                                                ),
                                                onClose: () => setState(
                                                  () => _panelOpenPreference =
                                                      false,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        color: tokens.surfaceColor,
                        border: Border(
                          top: BorderSide(color: tokens.borderColor),
                        ),
                      ),
                      child: DesktopPlayerBar(
                        artworkKey: _miniArt,
                        showingCover: showingCover,
                        onToggleCover: toggleCover,
                        panelOpen: panelOpen,
                        activePanelTab: _panelTab,
                        onToggleQueue: () =>
                            _togglePanelTab(DesktopRightTab.queue, panelOpen),
                        onToggleLyrics: () =>
                            _togglePanelTab(DesktopRightTab.lyrics, panelOpen),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            Positioned.fill(
              child: DesktopReveal(
                vertical: true,
                visible: _nowPlayingOverlayOpen,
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
                child: DesktopNowPlayingOverlay(
                  artworkKey: _largeArt,
                  onClose: () => setState(() => _nowPlayingOverlayOpen = false),
                ),
              ),
            ),
          ],
        ),
      ),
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
                      : tokens.borderColor.withValues(alpha: 0.35),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarLink extends StatelessWidget {
  const _SidebarLink({
    required this.icon,
    required this.title,
    required this.active,
    required this.wide,
    required this.tokens,
    required this.onTap,
    this.iconColor,
  });

  final IconData icon;
  final String title;
  final bool active;
  final bool wide;
  final LirveloThemeTokens tokens;
  final VoidCallback onTap;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Tooltip(
        message: wide ? '' : title,
        child: Material(
          animationDuration: LirveloMotionSpec.of(context).fastFade,
          color: active
              ? tokens.accentColor.withValues(alpha: .13)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(tokens.controlRadius),
          child: InkWell(
            borderRadius: BorderRadius.circular(tokens.controlRadius),
            hoverColor: tokens.elevatedSurfaceColor.withValues(alpha: 0.6),
            onTap: onTap,
            child: SizedBox(
              height: 39,
              child: Row(
                mainAxisAlignment: wide
                    ? MainAxisAlignment.start
                    : MainAxisAlignment.center,
                children: [
                  if (wide) const SizedBox(width: 12),
                  Icon(
                    icon,
                    size: 19,
                    color: active
                        ? tokens.accentColor
                        : (iconColor ?? tokens.subtextColor),
                  ),
                  if (wide) ...[
                    const SizedBox(width: 11),
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tokens.bodyStyle(
                          color: active
                              ? tokens.textColor
                              : tokens.subtextColor,
                          fontSize: 14,
                          fontWeight: active
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ],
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
              height: 36,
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

class _CompactSidebarPlaylistButton extends StatelessWidget {
  const _CompactSidebarPlaylistButton({
    required this.playlist,
    required this.coverPaths,
    required this.customCoverPath,
    required this.coverRevision,
    required this.active,
    required this.tokens,
    required this.onTap,
  });

  final rust_pl.Playlist playlist;
  final List<String> coverPaths;
  final String? customCoverPath;
  final int coverRevision;
  final bool active;
  final LirveloThemeTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Tooltip(
        message: playlist.name,
        child: InkWell(
          borderRadius: BorderRadius.circular(tokens.controlRadius),
          onTap: onTap,
          child: Container(
            width: 38,
            height: 38,
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(tokens.controlRadius),
              border: Border.all(
                color: active ? tokens.accentColor : Colors.transparent,
                width: 1.5,
              ),
            ),
            child: Center(
              child: PlaylistArtworkCollage(
                coverPaths: coverPaths,
                customCoverPath: customCoverPath,
                cacheRevision: coverRevision,
                size: 32,
                tokens: tokens,
                radius: tokens.controlRadius * 0.7,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
