import 'dart:async';

import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:lirvelo/ui/components/motion_bottom_sheet.dart';
import 'package:lirvelo/ui/components/motion_routes.dart';
import 'package:lirvelo/core/online_consent.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/library_controller.dart' show libraryProvider;
import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/playback/lyrics_controller.dart';
import 'package:lirvelo/playback/replay_gain_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/navigation/main_navigation_shell.dart'
    show AndroidBottomChromeMetrics;
import 'package:lirvelo/ui/navigation/navigation_back_controller.dart';
import 'package:lirvelo/ui/settings/appearance_settings_screen.dart';
import 'package:lirvelo/ui/settings/audio_settings_screen.dart';
import 'package:lirvelo/ui/settings/backup_settings_screen.dart';
import 'package:lirvelo/ui/settings/library_settings_screen.dart';
import 'package:lirvelo/ui/settings/lyrics_settings_screen.dart';
import 'package:lirvelo/ui/settings/settings_widgets.dart';
import 'package:lirvelo/ui/settings/theme_gallery_screen.dart';

class _SearchableSettingEntry {
  const _SearchableSettingEntry({
    required this.title,
    required this.category,
    required this.keywords,
    required this.icon,
    required this.iconColor,
    required this.onTap,
  });

  final String title;
  final String category;
  final String keywords;
  final IconData icon;
  final Color iconColor;
  final VoidCallback onTap;

  bool matches(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return false;
    return title.toLowerCase().contains(q) ||
        category.toLowerCase().contains(q) ||
        keywords.toLowerCase().contains(q);
  }
}

class SettingsTab extends ConsumerStatefulWidget {
  const SettingsTab({super.key});

  @override
  ConsumerState<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends ConsumerState<SettingsTab> {
  final _searchController = TextEditingController();
  final _scrollController = ScrollController();
  String _filter = '';

  @override
  void dispose() {
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _pushSubScreen(Widget screen) {
    Navigator.of(context)
        .push(MotionMaterialPageRoute<void>(builder: (_) => screen));
  }

  void _showLanguageSheet(AppStrings strings, LirveloThemeTokens tokens) {
    showMotionBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: tokens.surfaceColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(tokens.radiusLg),
        ),
      ),
      builder: (sheetContext) => Consumer(
        builder: (_, sheetRef, _) {
          final current = sheetRef.watch(appLanguageProvider);
          final sheetStrings = sheetRef.watch(stringsProvider);
          return SafeArea(
            top: false,
            child: Padding(
              key: const Key('settings_language_sheet'),
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    sheetStrings.languageLabel,
                    style: tokens.displayStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: tokens.textColor,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ListTile(
                    key: const Key('settings_language_option_en'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      sheetStrings.languageEN,
                      style: TextStyle(
                        color: current == AppLanguage.en
                            ? tokens.accentColor
                            : tokens.textColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    trailing: current == AppLanguage.en
                        ? Icon(
                            Icons.check_circle_rounded,
                            color: tokens.accentColor,
                          )
                        : null,
                    onTap: () {
                      sheetRef
                          .read(appLanguageProvider.notifier)
                          .setLanguage(AppLanguage.en);
                      Navigator.of(sheetContext).pop();
                    },
                  ),
                  const SettingsHairlineDivider(),
                  ListTile(
                    key: const Key('settings_language_option_tr'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      sheetStrings.languageTR,
                      style: TextStyle(
                        color: current == AppLanguage.tr
                            ? tokens.accentColor
                            : tokens.textColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    trailing: current == AppLanguage.tr
                        ? Icon(
                            Icons.check_circle_rounded,
                            color: tokens.accentColor,
                          )
                        : null,
                    onTap: () {
                      sheetRef
                          .read(appLanguageProvider.notifier)
                          .setLanguage(AppLanguage.tr);
                      Navigator.of(sheetContext).pop();
                    },
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  String _appearanceSummary(AppStrings strings, LirveloThemeTokens tokens) {
    final themeLabel = strings.themeName(tokens.packId);
    final modeLabel = strings.themeModeLabel(tokens.themeMode.name);
    return '$themeLabel · $modeLabel';
  }

  String _audioSummary(
    AppStrings strings,
    AppSettings appSettings,
    ReplayGainState rgState,
  ) {
    final rgLabel = switch (rgState.mode) {
      ReplayGainMode.off => strings.replayGainOff,
      ReplayGainMode.track => strings.replayGainTrack,
      ReplayGainMode.album => strings.replayGainAlbum,
    };
    return 'ReplayGain: $rgLabel · ${appSettings.playbackSpeed.toStringAsFixed(2)}x';
  }

  String _lyricsSummary(
    AppStrings strings,
    AppSettings appSettings,
    LyricsState lyricsState,
  ) {
    final cov = lyricsState.coverage;
    if (cov != null && cov.totalTracks > 0) {
      return strings.lyricsCoverageBadge(
        cov.syncedCount + cov.plainCount,
        cov.instrumentalCount,
        cov.totalTracks,
      );
    }
    return appSettings.autoFetchLyrics
        ? '${strings.autoFetchLyricsTitle}: ${strings.statusEnabled}'
        : '${strings.autoFetchLyricsTitle}: ${strings.statusDisabled}';
  }

  String _librarySummary(
    AppStrings strings,
    LibraryFilterState filterState,
    int trackCount,
    int hiddenDuplicates,
  ) {
    if (filterState.hideDuplicates && hiddenDuplicates > 0) {
      return '${strings.trackCountLabel(trackCount)} · ${strings.hiddenDuplicatesShort(hiddenDuplicates)}';
    }
    if (filterState.minTrackDurationSec > 0) {
      return '${strings.trackCountLabel(trackCount)} · ≥${strings.secShort(filterState.minTrackDurationSec)}';
    }
    return strings.trackCountLabel(trackCount);
  }

  List<_SearchableSettingEntry> _buildSearchEntries(
    AppStrings strings,
    LirveloThemeTokens tokens,
  ) {
    void openAppearance() => _pushSubScreen(const AppearanceSettingsScreen());
    void openAudio() => _pushSubScreen(const AudioSettingsScreen());
    void openLyrics() => _pushSubScreen(const LyricsSettingsScreen());
    void openLibrary() => _pushSubScreen(const LibrarySettingsScreen());
    void openBackup() => _pushSubScreen(const BackupSettingsScreen());

    return [
      _SearchableSettingEntry(
        title: strings.themeGalleryTitle,
        category: strings.settingsCategoryAppearance,
        keywords: 'sanzo wada haishoku palette color renk tema theme gallery',
        icon: Icons.palette_outlined,
        iconColor: tokens.accentColor,
        onTap: () => _pushSubScreen(const ThemeGalleryScreen()),
      ),
      _SearchableSettingEntry(
        title: strings.appearanceModeTitle,
        category: strings.settingsCategoryAppearance,
        keywords: 'dark light system karanlık aydınlık sistem brightness mode',
        icon: Icons.brightness_6_outlined,
        iconColor: tokens.accentColor,
        onTap: openAppearance,
      ),
      _SearchableSettingEntry(
        title: strings.seekbarTitle,
        category: strings.settingsCategoryAppearance,
        keywords: 'waveform line progress seekbar dalga ince çizgi ilerleme',
        icon: ActionIcons.waveform,
        iconColor: tokens.accentColor,
        onTap: openAppearance,
      ),
      _SearchableSettingEntry(
        title: strings.nowPlayingStyleTitle,
        category: strings.settingsCategoryAppearance,
        keywords:
            'now playing style layout classic full bleed minimal focus lyrics first ambient mesh düzen stil şimdi çalıyor',
        icon: ActionIcons.style,
        iconColor: tokens.accentColor,
        onTap: openAppearance,
      ),
      _SearchableSettingEntry(
        title: strings.surfaceFinishTitle,
        category: strings.settingsCategoryAppearance,
        keywords:
            'matte liquid glass surface finish blur translucent mat sıvı cam yüzey dokusu',
        icon: Icons.layers_outlined,
        iconColor: tokens.accentColor,
        onTap: () => _pushSubScreen(const SurfaceAndGlowSettingsScreen()),
      ),
      _SearchableSettingEntry(
        title: strings.dynamicCoverThemeTitle,
        category: strings.settingsCategoryAppearance,
        keywords:
            'dynamic cover theme color extraction palette dinamik kapak tema renk',
        icon: Icons.colorize_rounded,
        iconColor: tokens.accentColor,
        onTap: openAppearance,
      ),
      _SearchableSettingEntry(
        title: strings.nowPlayingBgTitle,
        category: strings.settingsCategoryAppearance,
        keywords: 'glow backdrop ışık arka plan cover artwork',
        icon: Icons.blur_on_rounded,
        iconColor: tokens.accentColor,
        onTap: () => _pushSubScreen(const SurfaceAndGlowSettingsScreen()),
      ),
      _SearchableSettingEntry(
        title: strings.alphabetScrollerFastTitle,
        category: strings.settingsCategoryAppearance,
        keywords: 'a-z alphabet scroller index harf çubuğu',
        icon: Icons.sort_by_alpha_rounded,
        iconColor: tokens.accentColor,
        onTap: () => _pushSubScreen(const InterfaceMotionSettingsScreen()),
      ),
      _SearchableSettingEntry(
        title: strings.reduceMotionTitle,
        category: strings.settingsCategoryAppearance,
        keywords: 'reduce motion low power battery animation glow marquee düşük güç pil animasyon',
        icon: Icons.battery_saver_rounded,
        iconColor: tokens.accentColor,
        onTap: () => _pushSubScreen(const InterfaceMotionSettingsScreen()),
      ),
      _SearchableSettingEntry(
        title: strings.densityTitle,
        category: strings.settingsCategoryAppearance,
        keywords: 'density compact comfortable yoğunluk text scale corner language dil türkçe english',
        icon: ActionIcons.tune,
        iconColor: tokens.accentColor,
        onTap: () => _pushSubScreen(const InterfaceMotionSettingsScreen()),
      ),
      _SearchableSettingEntry(
        title: strings.languageLabel,
        category: strings.settingsCategoryAppearance,
        keywords: 'language dil türkçe english tr en locale',
        icon: Icons.translate_rounded,
        iconColor: tokens.accentColor,
        onTap: () => _showLanguageSheet(strings, tokens),
      ),
      _SearchableSettingEntry(
        title: strings.equalizerTitle,
        category: strings.settingsCategoryAudio,
        keywords: 'eq equalizer ekolayzer ekolayzır bass preset frekans',
        icon: ActionIcons.equalizer,
        iconColor: tokens.accentColor,
        onTap: openAudio,
      ),
      _SearchableSettingEntry(
        title: strings.disableBuiltInDspTitle,
        category: strings.settingsCategoryAudio,
        keywords: 'dsp wavelet poweramp external eq harici ekolayzer',
        icon: ActionIcons.tune,
        iconColor: tokens.accentColor,
        onTap: openAudio,
      ),
      _SearchableSettingEntry(
        title: strings.replayGainTitle,
        category: strings.settingsCategoryAudio,
        keywords: 'replaygain normalization preamp clipping ses dengeleme',
        icon: ActionIcons.volume,
        iconColor: tokens.accentColor,
        onTap: openAudio,
      ),
      _SearchableSettingEntry(
        title: strings.autoContinueTitle,
        category: strings.settingsCategoryAudio,
        keywords: 'auto continue queue end sıra bitince devam et',
        icon: ActionIcons.queue,
        iconColor: tokens.accentColor,
        onTap: openAudio,
      ),
      _SearchableSettingEntry(
        title: strings.pauseOnDisconnectTitle,
        category: strings.settingsCategoryAudio,
        keywords: 'bluetooth headphone kulaklık interruption skip speed sleep timer uyku',
        icon: ActionIcons.sleepTimer,
        iconColor: tokens.accentColor,
        onTap: openAudio,
      ),
      _SearchableSettingEntry(
        title: strings.autoFetchLyricsTitle,
        category: strings.settingsCategoryLyrics,
        keywords:
            'lyrics şarkı sözü romaji transliteration scroll font alignment',
        icon: ActionIcons.lyrics,
        iconColor: tokens.accentColor,
        onTap: openLyrics,
      ),
      _SearchableSettingEntry(
        title: strings.downloadAllLyricsTitle,
        category: strings.settingsCategoryLyrics,
        keywords:
            'bulk download offline cache clear toplu indir önbellek temizle',
        icon: Icons.cloud_download_outlined,
        iconColor: tokens.accentColor,
        onTap: openLyrics,
      ),
      _SearchableSettingEntry(
        title: strings.scanLibraryTitle,
        category: strings.settingsCategoryLibrary,
        keywords: 'scan tarama library kütüphane rescan startup',
        icon: Icons.sync_rounded,
        iconColor: tokens.accentColor,
        onTap: openLibrary,
      ),
      _SearchableSettingEntry(
        title: strings.hideDuplicatesTitle,
        category: strings.settingsCategoryLibrary,
        keywords: 'duplicate yinelenen aynı parça kopya short audio excluded folders klasör gizle',
        icon: Icons.filter_none_rounded,
        iconColor: tokens.accentColor,
        onTap: openLibrary,
      ),
      _SearchableSettingEntry(
        title: strings.exportBackup,
        category: strings.settingsCategoryBackup,
        keywords:
            'backup import export json cover cache kapak önbellek veritabanı',
        icon: Icons.storage_rounded,
        iconColor: tokens.accentColor,
        onTap: openBackup,
      ),
      _SearchableSettingEntry(
        title: strings.resetDefaultsTitle,
        category: strings.settingsCategoryBackup,
        keywords:
            'wizard setup reset defaults kurulum sihirbazı varsayılan sıfırla',
        icon: Icons.restart_alt_rounded,
        iconColor: tokens.accentColor,
        onTap: openBackup,
      ),
      _SearchableSettingEntry(
        title: strings.settingsCategoryAbout,
        category: strings.settingsCategoryAbout,
        keywords: 'about hakkında lirvelo version sürüm gpl license open source bug issue feedback github sorun geri bildirim depo sponsor support destek bağış coffee',
        icon: ActionIcons.info,
        iconColor: tokens.accentColor,
        onTap: () => showAboutLirveloDialog(context, strings, tokens),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(navigationBackProvider.select((s) => s.scrollToTopNonce), (_, _) {
      if (ref.read(navigationBackProvider).scrollToTopTab == 2 &&
          mounted &&
          _scrollController.hasClients &&
          _scrollController.offset > 0.0) {
        final instant =
            !LirveloMotionSpec.of(context).spatialMotionEnabled ||
            MediaQuery.disableAnimationsOf(context);
        if (instant) {
          _scrollController.jumpTo(0.0);
        } else {
          unawaited(
            _scrollController.animateTo(
              0.0,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
            ),
          );
        }
      }
    });
    ref.listen(navigationBackProvider.select((s) => s.backActionNonce), (_, _) {
      final action = ref.read(navigationBackProvider).lastBackAction;
      if (action == 'close_settings_search' && mounted) {
        setState(() {
          _filter = '';
          _searchController.clear();
        });
      }
    });

    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);
    final appSettings = ref.watch(appSettingsProvider);
    final rgState = ref.watch(replayGainControllerProvider);
    final filterState = ref.watch(libraryFilterProvider);
    final lyricsState = ref.watch(lyricsControllerProvider);
    final libraryState = ref.watch(libraryProvider).value;

    final allTracks = libraryState?.tracks ?? const [];
    final hiddenDuplicates = filterState.countHiddenDuplicates(allTracks);
    final trimmedQuery = _filter.trim();
    final isSearching = trimmedQuery.isNotEmpty;

    final searchMatches = isSearching
        ? _buildSearchEntries(strings, tokens)
              .where((entry) => entry.matches(trimmedQuery))
              .toList(growable: false)
        : const <_SearchableSettingEntry>[];

    return Scaffold(
      backgroundColor: tokens.backgroundColor,
      body: SafeArea(
        bottom: false,
        child: ListView(
          key: const Key('settings_root_listview'),
          controller: _scrollController,
          padding: EdgeInsets.fromLTRB(
            16,
            12,
            16,
            AndroidBottomChromeMetrics.clearanceOf(context, fallback: 16),
          ),
          children: [
            Text(
              strings.settingsTitle,
              style: tokens.displayStyle(
                fontSize: 31,
                fontWeight: FontWeight.w700,
                letterSpacing: -1,
                color: tokens.textColor,
              ),
            ),
            const SizedBox(height: 14),

            // Clean borderless surface search pill
            SizedBox(
              height: 48,
              child: TextField(
                key: const Key('settings_search_field'),
                controller: _searchController,
                style: TextStyle(color: tokens.textColor, fontSize: 14),
                decoration: InputDecoration(
                  hintText: strings.searchSettings,
                  hintStyle: TextStyle(
                    color: tokens.subtextColor,
                    fontSize: 14,
                  ),
                  prefixIcon: Icon(
                    ActionIcons.search,
                    color: tokens.subtextColor,
                    size: 20,
                  ),
                  suffixIcon: _filter.isNotEmpty
                      ? IconButton(
                          constraints: const BoxConstraints(
                            minWidth: 48,
                            minHeight: 48,
                          ),
                          tooltip: strings.clearSearchTooltip,
                          icon: Icon(
                            Icons.close_rounded,
                            size: 18,
                            color: tokens.subtextColor,
                          ),
                          onPressed: () {
                            setState(() {
                              _filter = '';
                              _searchController.clear();
                            });
                            ref
                                .read(navigationBackProvider.notifier)
                                .setSettingsSearchActive(false);
                          },
                        )
                      : null,
                  filled: true,
                  fillColor: tokens.surfaceColor,
                  contentPadding: EdgeInsets.zero,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(tokens.radiusMd),
                    borderSide: BorderSide.none,
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(tokens.radiusMd),
                    borderSide: BorderSide.none,
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(tokens.radiusMd),
                    borderSide: BorderSide(
                      color: tokens.accentColor.withValues(alpha: 0.45),
                      width: 1.0,
                    ),
                  ),
                ),
                onChanged: (v) {
                  setState(() => _filter = v);
                  ref
                      .read(navigationBackProvider.notifier)
                      .setSettingsSearchActive(v.trim().isNotEmpty);
                },
              ),
            ),
            const SizedBox(height: 16),

            if (isSearching) ...[
              SettingsSectionHeader(
                title: strings.settingsSearchResultsHeader.toUpperCase(),
              ),
              if (searchMatches.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Center(
                    child: Text(
                      strings.settingsNoMatches,
                      style: TextStyle(
                        color: tokens.subtextColor,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
                )
              else
                for (final match in searchMatches)
                  SettingsFramelessRow(
                    icon: match.icon,
                    iconColor: match.iconColor,
                    title: match.title,
                    subtitle: match.category,
                    onTap: match.onTap,
                  ),
            ] else ...[
              // Signature Appearance Hero Card (4-swatch strip + static vinyl)
              SettingsAppearanceHeroCard(
                key: const Key('settings_hub_appearance'),
                title: strings.settingsCategoryAppearance,
                subtitle: _appearanceSummary(strings, tokens),
                tokens: tokens,
                onTap: () => _pushSubScreen(const AppearanceSettingsScreen()),
              ),

              // MUSIC Section (frameless rows directly on canvas)
              SettingsSectionHeader(title: strings.settingsSectionMusic),
              SettingsFramelessRow(
                key: const Key('settings_hub_audio'),
                icon: Icons.headphones_outlined,
                title: strings.settingsCategoryAudio,
                subtitle: _audioSummary(strings, appSettings, rgState),
                onTap: () => _pushSubScreen(const AudioSettingsScreen()),
              ),
              SettingsFramelessRow(
                key: const Key('settings_hub_lyrics'),
                icon: ActionIcons.lyrics,
                title: strings.settingsCategoryLyrics,
                subtitle: _lyricsSummary(strings, appSettings, lyricsState),
                onTap: () => _pushSubScreen(const LyricsSettingsScreen()),
              ),
              SettingsFramelessRow(
                key: const Key('settings_hub_library'),
                icon: ActionIcons.libraryInactive,
                title: strings.settingsCategoryLibrary,
                subtitle: _librarySummary(
                  strings,
                  filterState,
                  allTracks.length,
                  hiddenDuplicates,
                ),
                onTap: () => _pushSubScreen(const LibrarySettingsScreen()),
              ),

              // APP Section (frameless rows directly on canvas)
              SettingsSectionHeader(title: strings.settingsSectionApp),
              ValueListenableBuilder(
                valueListenable: onlineConsent,
                builder: (context, granted, _) => SettingsFramelessRow(
                  key: const Key('settings_hub_online_access'),
                  icon: Icons.language_outlined,
                  title: strings.onlineConsentTitle,
                  subtitle: strings.settingsOnlineAccessSummary,
                  onTap: () => updateOnlineConsent(!granted),
                  trailingWidget: Switch(
                    value: granted,
                    onChanged: updateOnlineConsent,
                  ),
                ),
              ),
              SettingsFramelessRow(
                key: const Key('settings_hub_backup'),
                icon: Icons.inventory_2_outlined,
                title: strings.settingsCategoryBackup,
                subtitle: strings.settingsBackupShortSummary,
                onTap: () => _pushSubScreen(const BackupSettingsScreen()),
              ),
              SettingsFramelessRow(
                key: const Key('settings_hub_language'),
                icon: Icons.translate_rounded,
                title: strings.languageLabel,
                trailingValue: strings.isTurkish
                    ? strings.languageTR
                    : strings.languageEN,
                onTap: () => _showLanguageSheet(strings, tokens),
              ),
              SettingsFramelessRow(
                key: const Key('settings_hub_about'),
                icon: ActionIcons.info,
                title: strings.settingsCategoryAbout,
                trailingValue: strings.settingsAboutTrailing,
                onTap: () => showAboutLirveloDialog(context, strings, tokens),
              ),
              const SizedBox(height: 16),
            ],
          ],
        ),
      ),
    );
  }
}
