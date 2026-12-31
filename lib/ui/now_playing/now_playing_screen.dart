import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/core/app_lifecycle_provider.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/core/app_paths.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart'
    show libraryJumpTargetProvider;
import 'package:lirvelo/library/library_refresh.dart';
import 'package:lirvelo/library/playlist_sort_mode.dart'
    show FavoritesCustomOrderPrefs;
import 'package:lirvelo/playback/playback_controller.dart';
import 'package:lirvelo/playback/queue_manager.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/src/rust/api/library.dart' as rust_lib;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/waveform_seekbar.dart';
import 'package:lirvelo/ui/navigation/navigation_back_controller.dart';
import 'package:lirvelo/ui/now_playing/lyrics_search_sheet.dart';
import 'package:lirvelo/ui/now_playing/now_playing_controls.dart';
import 'package:lirvelo/ui/now_playing/now_playing_layouts_mobile.dart';
import 'package:lirvelo/ui/now_playing/now_playing_palette.dart';
import 'package:lirvelo/ui/now_playing/synced_lyrics_view.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;

export 'package:lirvelo/ui/now_playing/now_playing_controls.dart'
    show AlbumAmbientBackground, MarqueeTitleText;
export 'package:lirvelo/ui/now_playing/now_playing_palette.dart'
    show albumAmbientColor;

class NowPlayingScreen extends ConsumerStatefulWidget {
  const NowPlayingScreen({
    super.key,
    this.onClose,
    this.artworkAnchor,
    this.onArtworkLayoutChanged,
    this.onDragStart,
    this.onDragUpdate,
    this.onDragEnd,
    this.onDragCancel,
  });

  final VoidCallback? onClose;
  final VoidCallback? onArtworkLayoutChanged;
  final GlobalKey? artworkAnchor;
  final GestureDragStartCallback? onDragStart;
  final GestureDragUpdateCallback? onDragUpdate;
  final GestureDragEndCallback? onDragEnd;
  final GestureDragCancelCallback? onDragCancel;

  @override
  ConsumerState<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends ConsumerState<NowPlayingScreen> {
  int _topTab = 0; // 0 = Cover, 1 = Lyrics
  bool _isFavorite = false;
  int _favoriteChanges = 0;
  Future<void> _favoriteWrites = Future.value();
  int? _lastCheckedTrackId;
  (NowPlayingCoverKey?, Object?)? _lastCoverRevision;
  int _coverGeneration = 0;
  NowPlayingMeshPalette? _palette;
  NowPlayingStyle? _lastNotifiedStyle;
  double _verticalDelta = 0;

  void _close() {
    if (widget.onClose != null) {
      widget.onClose!();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  void _triggerSwipeUpAction(AppStrings strings) {
    HapticFeedback.lightImpact();
    final action = ref.read(appSettingsProvider).nowPlayingSwipeUpAction;
    if (action == NowPlayingSwipeUpAction.lyrics) {
      if (mounted) {
        _selectTopTab(_topTab == 1 ? 0 : 1);
      }
    } else {
      if (mounted) {
        showNowPlayingQueueSheet(context, strings);
      }
    }
  }

  void _selectTopTab(int tab) {
    setState(() => _topTab = tab);
    widget.onArtworkLayoutChanged?.call();
  }

  void _startDrag(DragStartDetails details) {
    _verticalDelta = 0;
    widget.onDragStart?.call(details);
  }

  void _updateDrag(DragUpdateDetails details) {
    _verticalDelta += details.delta.dy;
    widget.onDragUpdate?.call(details);
  }

  void _endDrag(DragEndDetails details) {
    final dy = _verticalDelta;
    _verticalDelta = 0;
    widget.onDragEnd?.call(details);
    if (dy < -52) _triggerSwipeUpAction(ref.read(stringsProvider));
  }

  void _cancelDrag() {
    _verticalDelta = 0;
    widget.onDragCancel?.call();
  }

  Future<void> _checkFavorite(int trackId, {bool refresh = false}) async {
    if (_lastCheckedTrackId == trackId && !refresh) return;
    if (_lastCheckedTrackId != trackId) _isFavorite = false;
    _lastCheckedTrackId = trackId;
    final changes = _favoriteChanges;
    await _favoriteWrites;
    try {
      final dbPath = await AppPaths.databasePath();
      final isFav = await rust_lib.isFavorite(dbPath: dbPath, trackId: trackId);
      if (mounted &&
          _lastCheckedTrackId == trackId &&
          changes == _favoriteChanges) {
        setState(() => _isFavorite = isFav);
      }
    } catch (e) {
      appLog('NowPlaying', '_checkFavorite failed', e);
    }
  }

  Future<void> _toggleFavorite(int trackId) {
    _favoriteChanges++;
    return _favoriteWrites = _favoriteWrites.then(
      (_) => _writeFavorite(trackId),
    );
  }

  Future<void> _writeFavorite(int trackId) async {
    try {
      final dbPath = await AppPaths.databasePath();
      final isFav = await rust_lib.toggleFavorite(
        dbPath: dbPath,
        trackId: trackId,
      );
      if (isFav) {
        unawaited(FavoritesCustomOrderPrefs.prependIds([trackId]));
      } else {
        unawaited(FavoritesCustomOrderPrefs.removeIds([trackId]));
      }
      if (!mounted) return;
      ref.read(libraryRefreshProvider.notifier).playlistsChanged();
      if (_lastCheckedTrackId == trackId && _isFavorite != isFav) {
        setState(() => _isFavorite = isFav);
        unawaited(HapticFeedback.lightImpact());
      }
    } catch (e) {
      appLog('NowPlaying', '_toggleFavorite failed', e);
    }
  }

  void _navigateToAlbum(rust_lib.Track track, AppStrings strings) {
    final albumName = (track.album != null && track.album!.trim().isNotEmpty)
        ? track.album!.trim()
        : strings.unknownAlbum;
    if (!mounted) return;
    HapticFeedback.selectionClick();
    ref.read(navigationBackProvider.notifier).selectTab(0);
    ref.read(libraryJumpTargetProvider.notifier).jumpToAlbum(albumName);
    _close();
  }

  void _navigateToArtist(rust_lib.Track track, AppStrings strings) {
    final artistName = (track.artist != null && track.artist!.trim().isNotEmpty)
        ? track.artist!.trim()
        : strings.unknownArtist;
    if (!mounted) return;
    HapticFeedback.selectionClick();
    ref.read(navigationBackProvider.notifier).selectTab(0);
    ref.read(libraryJumpTargetProvider.notifier).jumpToArtist(artistName);
    _close();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(libraryRefreshProvider.select((event) => event.backup), (_, _) {
      final id = ref.read(playbackControllerProvider).value?.currentTrack?.id;
      if (id != null) {
        _favoriteChanges++;
        unawaited(_checkFavorite(id.toInt(), refresh: true));
      }
    });

    final track = ref.watch(
      playbackControllerProvider.select((s) => s.value?.currentTrack),
    );
    final isPlaying = ref.watch(
      playbackControllerProvider.select((s) => s.value?.isPlaying ?? false),
    );
    final isLoading = ref.watch(
      playbackControllerProvider.select((s) => s.value?.isLoading ?? false),
    );
    final isShuffleEnabled = ref.watch(
      playbackControllerProvider.select(
        (s) => s.value?.isShuffleEnabled ?? false,
      ),
    );
    final repeatMode = ref.watch(
      playbackControllerProvider.select(
        (s) => s.value?.repeatMode ?? RepeatMode.off,
      ),
    );
    final volume = ref.watch(
      playbackControllerProvider.select((s) => s.value?.volume ?? 1.0),
    );
    final isMuted = ref.watch(
      playbackControllerProvider.select((s) => s.value?.isMuted ?? false),
    );
    final errorMessage = ref.watch(
      playbackControllerProvider.select((s) => s.value?.errorMessage),
    );
    final effect = ref.watch(
      appSettingsProvider.select((s) => s.nowPlayingBgEffect),
    );
    final style = ref.watch(
      appSettingsProvider.select((s) => s.nowPlayingStyle),
    );

    final controller = ref.read(playbackControllerProvider.notifier);
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);
    final isForeground = ref.watch(appForegroundProvider);

    final title = track?.title ?? strings.noTrackSelected;
    final artist = (track?.artist != null && track!.artist!.isNotEmpty)
        ? track.artist!
        : strings.unknownArtist;
    final album = (track?.album != null && track!.album!.isNotEmpty)
        ? track.album!
        : strings.unknownAlbum;
    final coverPath = track?.coverPath;

    if (track != null) {
      unawaited(_checkFavorite(track.id.toInt()));
    }

    final showGlow =
        tokens.dynamicCoverTheme &&
        tokens.useDynamicCoverGlow &&
        effect != NowPlayingBgEffect.off;
    final needsPalette =
        showGlow ||
        style == NowPlayingStyle.ambientMesh ||
        style == NowPlayingStyle.fullBleed;
    final revision =
        tokens.dynamicCoverTheme &&
            needsPalette &&
            coverPath != null &&
            coverPath.isNotEmpty
        ? (coverPath, track?.fileModified)
        : null;

    final request = (revision, track?.id);
    if (request != _lastCoverRevision && (isForeground || revision == null)) {
      _lastCoverRevision = request;
      final generation = ++_coverGeneration;
      if (revision == null) {
        _palette = null;
      } else {
        _palette = NowPlayingPaletteService.peekCached(revision);
        NowPlayingPaletteService.extract(revision).then((extracted) {
          if (mounted &&
              generation == _coverGeneration &&
              extracted != _palette) {
            setState(() => _palette = extracted);
          }
        });
      }
    }

    final dominantGlow = _palette?.dominantGlow;
    final hasGlow =
        showGlow && dominantGlow != null && dominantGlow != Colors.transparent;
    final glowColor = hasGlow ? dominantGlow : tokens.accentColor;
    final formatInfo = formatTrackAudioSpecs(track);

    if (_lastNotifiedStyle != style) {
      final previousStyle = _lastNotifiedStyle;
      _lastNotifiedStyle = style;
      if (previousStyle != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onArtworkLayoutChanged?.call();
        });
      }
    }

    final actions = NowPlayingViewActions(
      onClose: _close,
      onSelectTopTab: _selectTopTab,
      onToggleFavorite: _toggleFavorite,
      onNavigateToAlbum: (t) => _navigateToAlbum(t, strings),
      onNavigateToArtist: (t) => _navigateToArtist(t, strings),
      onShowSleepTimerSheet: () =>
          showNowPlayingSleepTimerSheet(context, ref, strings),
      onShowQueueSheet: () => showNowPlayingQueueSheet(context, strings),
      onShowMoreMenu: () => showNowPlayingMoreMenu(
        parentContext: context,
        ref: ref,
        strings: strings,
        tokens: tokens,
        onNavigateAlbum: () {
          if (track != null) _navigateToAlbum(track, strings);
        },
        onNavigateArtist: () {
          if (track != null) _navigateToArtist(track, strings);
        },
        onShowQueue: () => showNowPlayingQueueSheet(context, strings),
        onShowSleepTimer: () =>
            showNowPlayingSleepTimerSheet(context, ref, strings),
        includeLyricsToggle: style == NowPlayingStyle.minimalFocus,
        activeTopTab: _topTab,
        onSelectTopTab: _selectTopTab,
      ),
      onShowLyricsSearch: () {
        if (track != null) {
          unawaited(showLyricsSearchSheet(context, track: track));
        }
      },
      onTriggerSwipeUpAction: () => _triggerSwipeUpAction(strings),
      onDragStart: _startDrag,
      onDragUpdate: _updateDrag,
      onDragEnd: _endDrag,
      onDragCancel: _cancelDrag,
      onArtworkLayoutChanged: widget.onArtworkLayoutChanged,
      artworkAnchor: widget.artworkAnchor,
    );

    if (style == NowPlayingStyle.fullBleed) {
      return RepaintBoundary(
        child: FullBleedNowPlayingMobile(
          topTab: _topTab,
          coverPath: coverPath,
          title: title,
          artist: artist,
          album: album,
          formatInfo: formatInfo,
          track: track,
          isPlaying: isPlaying,
          isLoading: isLoading,
          isShuffleEnabled: isShuffleEnabled,
          repeatMode: repeatMode,
          isFavorite: _isFavorite,
          isForeground: isForeground,
          errorMessage: errorMessage,
          palette: _palette,
          controller: controller,
          strings: strings,
          tokens: tokens,
          actions: actions,
        ),
      );
    }

    if (style == NowPlayingStyle.minimalFocus) {
      return MinimalFocusNowPlayingMobile(
        topTab: _topTab,
        coverPath: coverPath,
        title: title,
        artist: artist,
        album: album,
        track: track,
        isPlaying: isPlaying,
        isLoading: isLoading,
        isShuffleEnabled: isShuffleEnabled,
        repeatMode: repeatMode,
        isFavorite: _isFavorite,
        isForeground: isForeground,
        errorMessage: errorMessage,
        controller: controller,
        strings: strings,
        tokens: tokens,
        actions: actions,
      );
    }

    if (style == NowPlayingStyle.lyricsFirst) {
      return LyricsFirstNowPlayingMobile(
        coverPath: coverPath,
        title: title,
        artist: artist,
        album: album,
        track: track,
        isPlaying: isPlaying,
        isLoading: isLoading,
        isShuffleEnabled: isShuffleEnabled,
        repeatMode: repeatMode,
        isFavorite: _isFavorite,
        errorMessage: errorMessage,
        showGlow: showGlow,
        richGlow: effect == NowPlayingBgEffect.rich,
        glowColor: glowColor,
        hasGlow: hasGlow,
        controller: controller,
        strings: strings,
        tokens: tokens,
        actions: actions,
      );
    }

    if (style == NowPlayingStyle.ambientMesh) {
      return AmbientMeshNowPlayingMobile(
        topTab: _topTab,
        coverPath: coverPath,
        title: title,
        artist: artist,
        album: album,
        formatInfo: formatInfo,
        track: track,
        isPlaying: isPlaying,
        isLoading: isLoading,
        isShuffleEnabled: isShuffleEnabled,
        repeatMode: repeatMode,
        isFavorite: _isFavorite,
        isForeground: isForeground,
        errorMessage: errorMessage,
        palette: _palette,
        controller: controller,
        strings: strings,
        tokens: tokens,
        actions: actions,
      );
    }

    return RepaintBoundary(
      child: Container(
        color: tokens.backgroundColor,
        child: Stack(
          children: [
            if (showGlow)
              Positioned.fill(
                child: RepaintBoundary(
                  child: AlbumAmbientBackground(
                    rich: effect == NowPlayingBgEffect.rich,
                    color: glowColor,
                    hasGlow: hasGlow,
                  ),
                ),
              ),
            Scaffold(
              backgroundColor: Colors.transparent,
              body: SafeArea(
                child: Column(
                  children: [
                    NowPlayingTopBar(
                      topTab: _topTab,
                      strings: strings,
                      tokens: tokens,
                      actions: actions,
                    ),
                    if (errorMessage != null)
                      NowPlayingErrorBanner(
                        message: errorMessage,
                        controller: controller,
                        tokens: tokens,
                      ),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final isLandscape =
                              constraints.maxWidth > constraints.maxHeight &&
                              constraints.maxWidth >= 560;
                          if (isLandscape) {
                            return _buildClassicLandscape(
                              constraints: constraints,
                              coverPath: coverPath,
                              title: title,
                              artist: artist,
                              album: album,
                              formatInfo: formatInfo,
                              track: track,
                              isPlaying: isPlaying,
                              isLoading: isLoading,
                              isShuffleEnabled: isShuffleEnabled,
                              repeatMode: repeatMode,
                              volume: volume,
                              isMuted: isMuted,
                              isForeground: isForeground,
                              showGlow: showGlow,
                              hasGlow: hasGlow,
                              glowColor: glowColor,
                              controller: controller,
                              strings: strings,
                              tokens: tokens,
                              actions: actions,
                            );
                          }
                          return _buildClassicPortrait(
                            constraints: constraints,
                            coverPath: coverPath,
                            title: title,
                            artist: artist,
                            album: album,
                            formatInfo: formatInfo,
                            track: track,
                            isPlaying: isPlaying,
                            isLoading: isLoading,
                            isShuffleEnabled: isShuffleEnabled,
                            repeatMode: repeatMode,
                            volume: volume,
                            isMuted: isMuted,
                            isForeground: isForeground,
                            showGlow: showGlow,
                            hasGlow: hasGlow,
                            glowColor: glowColor,
                            controller: controller,
                            strings: strings,
                            tokens: tokens,
                            actions: actions,
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<BoxShadow> _classicArtworkShadows({
    required LirveloThemeTokens tokens,
    required bool showGlow,
    required bool hasGlow,
    required Color glowColor,
  }) => [
    if (showGlow && hasGlow)
      BoxShadow(
        color: glowColor.withValues(alpha: tokens.isLight ? 0.22 : 0.30),
        blurRadius: 32,
        offset: const Offset(0, 12),
      ),
    BoxShadow(
      color: Colors.black.withValues(alpha: tokens.isLight ? 0.14 : 0.34),
      blurRadius: 20,
      offset: const Offset(0, 8),
    ),
  ];

  Widget _buildClassicPortrait({
    required BoxConstraints constraints,
    required String? coverPath,
    required String title,
    required String artist,
    required String album,
    required String formatInfo,
    required rust_lib.Track? track,
    required bool isPlaying,
    required bool isLoading,
    required bool isShuffleEnabled,
    required RepeatMode repeatMode,
    required double volume,
    required bool isMuted,
    required bool isForeground,
    required bool showGlow,
    required bool hasGlow,
    required Color glowColor,
    required PlaybackController controller,
    required AppStrings strings,
    required LirveloThemeTokens tokens,
    required NowPlayingViewActions actions,
  }) {
    final safeHeight =
        MediaQuery.sizeOf(context).height - MediaQuery.paddingOf(context).vertical;
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final vinylCoverSide = nowPlayingVinylCoverSide(
      width: constraints.maxWidth,
      safeHeight: safeHeight,
    );
    final isShort =
        isShortNowPlayingViewport(safeHeight, textScale) ||
        constraints.maxHeight < 520;
    final artworkShadows = _classicArtworkShadows(
      tokens: tokens,
      showGlow: showGlow,
      hasGlow: hasGlow,
      glowColor: glowColor,
    );

    if (_topTab == 1) {
      return Column(
        children: [
          const Expanded(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 24),
              child: SyncedLyricsView(),
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 20, vertical: 2),
            child: RepaintBoundary(child: IsolatedSeekBar()),
          ),
          NowPlayingTransportRow(
            isPlaying: isPlaying,
            isLoading: isLoading,
            isShuffleEnabled: isShuffleEnabled,
            repeatMode: repeatMode,
            controller: controller,
            strings: strings,
            tokens: tokens,
            ringedPlayButton: false,
          ),
          if (!isShort)
            NowPlayingSwipeUpHint(
              strings: strings,
              tokens: tokens,
              onTapQueue: actions.onShowQueueSheet,
              onTriggerSwipeUp: actions.onTriggerSwipeUpAction,
            ),
          const SizedBox(height: 6),
        ],
      );
    }

    if (isShort) {
      final shortCoverSide = math.min(
        vinylCoverSide,
        math.max(108.0, constraints.maxHeight * 0.34),
      );
      return Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: NowPlayingCoverGestureStage(
                      artworkSize: shortCoverSide,
                      coverPath: coverPath,
                      cacheRevision: track?.fileModified.toInt() ?? 0,
                      isPlaying: isPlaying,
                      controller: controller,
                      tokens: tokens,
                      actions: actions,
                      artworkShadows: artworkShadows,
                    ),
                  ),
                  const SizedBox(height: 8),
                  NowPlayingTrackMetaRow(
                    title: title,
                    artist: artist,
                    album: album,
                    track: track,
                    isFavorite: _isFavorite,
                    isForeground: isForeground,
                    isPlaying: isPlaying,
                    strings: strings,
                    tokens: tokens,
                    actions: actions,
                  ),
                  NowPlayingVolumeRow(
                    volume: volume,
                    isMuted: isMuted,
                    controller: controller,
                    strings: strings,
                    tokens: tokens,
                  ),
                  if (formatInfo.isNotEmpty && tokens.showFormatBadges)
                    NowPlayingFormatBadge(
                      formatInfo: formatInfo,
                      tokens: tokens,
                    ),
                  const SizedBox(height: 2),
                  NowPlayingSwipeUpHint(
                    strings: strings,
                    tokens: tokens,
                    onTapQueue: actions.onShowQueueSheet,
                    onTriggerSwipeUp: actions.onTriggerSwipeUpAction,
                  ),
                ],
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 20, vertical: 2),
            child: RepaintBoundary(child: IsolatedSeekBar()),
          ),
          NowPlayingTransportRow(
            isPlaying: isPlaying,
            isLoading: isLoading,
            isShuffleEnabled: isShuffleEnabled,
            repeatMode: repeatMode,
            controller: controller,
            strings: strings,
            tokens: tokens,
            ringedPlayButton: false,
          ),
          const SizedBox(height: 6),
        ],
      );
    }

    return Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: NowPlayingCoverGestureStage(
              artworkSize: vinylCoverSide,
              coverPath: coverPath,
              cacheRevision: track?.fileModified.toInt() ?? 0,
              isPlaying: isPlaying,
              controller: controller,
              tokens: tokens,
              actions: actions,
              artworkShadows: artworkShadows,
            ),
          ),
        ),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: math.max(
              0.0,
              constraints.maxHeight -
                  math.min(140.0, constraints.maxHeight * .34),
            ),
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                NowPlayingTrackMetaRow(
                  title: title,
                  artist: artist,
                  album: album,
                  track: track,
                  isFavorite: _isFavorite,
                  isForeground: isForeground,
                  isPlaying: isPlaying,
                  strings: strings,
                  tokens: tokens,
                  actions: actions,
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                  child: RepaintBoundary(child: IsolatedSeekBar()),
                ),
                NowPlayingTransportRow(
                  isPlaying: isPlaying,
                  isLoading: isLoading,
                  isShuffleEnabled: isShuffleEnabled,
                  repeatMode: repeatMode,
                  controller: controller,
                  strings: strings,
                  tokens: tokens,
                  ringedPlayButton: false,
                ),
                if (formatInfo.isNotEmpty && tokens.showFormatBadges)
                  NowPlayingFormatBadge(formatInfo: formatInfo, tokens: tokens),
                const SizedBox(height: 2),
                NowPlayingSwipeUpHint(
                  strings: strings,
                  tokens: tokens,
                  plain: true,
                  onTapQueue: actions.onShowQueueSheet,
                  onTriggerSwipeUp: actions.onTriggerSwipeUpAction,
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildClassicLandscape({
    required BoxConstraints constraints,
    required String? coverPath,
    required String title,
    required String artist,
    required String album,
    required String formatInfo,
    required rust_lib.Track? track,
    required bool isPlaying,
    required bool isLoading,
    required bool isShuffleEnabled,
    required RepeatMode repeatMode,
    required double volume,
    required bool isMuted,
    required bool isForeground,
    required bool showGlow,
    required bool hasGlow,
    required Color glowColor,
    required PlaybackController controller,
    required AppStrings strings,
    required LirveloThemeTokens tokens,
    required NowPlayingViewActions actions,
  }) {
    final artworkSize = math
        .min(constraints.maxWidth * 0.34, constraints.maxHeight - 24)
        .clamp(96.0, 260.0);
    final artworkShadows = _classicArtworkShadows(
      tokens: tokens,
      showGlow: showGlow,
      hasGlow: hasGlow,
      glowColor: glowColor,
    );

    return Row(
      children: [
        Expanded(
          flex: 5,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: _topTab == 1
                ? const SyncedLyricsView()
                : NowPlayingCoverGestureStage(
                    artworkSize: artworkSize,
                    coverPath: coverPath,
                    cacheRevision: track?.fileModified.toInt() ?? 0,
                    isPlaying: isPlaying,
                    controller: controller,
                    tokens: tokens,
                    actions: actions,
                    artworkShadows: artworkShadows,
                  ),
          ),
        ),
        Expanded(
          flex: 6,
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                NowPlayingTrackMetaRow(
                  title: title,
                  artist: artist,
                  album: album,
                  track: track,
                  isFavorite: _isFavorite,
                  isForeground: isForeground,
                  isPlaying: isPlaying,
                  strings: strings,
                  tokens: tokens,
                  actions: actions,
                ),
                const SizedBox(height: 4),
                const RepaintBoundary(child: IsolatedSeekBar()),
                NowPlayingTransportRow(
                  isPlaying: isPlaying,
                  isLoading: isLoading,
                  isShuffleEnabled: isShuffleEnabled,
                  repeatMode: repeatMode,
                  controller: controller,
                  strings: strings,
                  tokens: tokens,
                  ringedPlayButton: true,
                ),
                NowPlayingVolumeRow(
                  volume: volume,
                  isMuted: isMuted,
                  controller: controller,
                  strings: strings,
                  tokens: tokens,
                ),
                if (formatInfo.isNotEmpty && tokens.showFormatBadges)
                  NowPlayingFormatBadge(formatInfo: formatInfo, tokens: tokens),
                const SizedBox(height: 4),
                NowPlayingSwipeUpHint(
                  strings: strings,
                  tokens: tokens,
                  onTapQueue: actions.onShowQueueSheet,
                  onTriggerSwipeUp: actions.onTriggerSwipeUpAction,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
