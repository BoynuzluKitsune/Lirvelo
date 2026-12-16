import 'package:lirvelo/ui/components/record_print.dart';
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
import 'package:lirvelo/ui/components/equalizer_dialog.dart';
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
  String _filter = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _pushSubScreen(Widget screen) {
    Navigator.of(context)
        .push(MotionMaterialPageRoute<void>(builder: (_) => screen));
  }

  void _showLanguageSheet(AppStrings strings, LirveloThemeTokens tokens) {
    showMotionBottomSheet<void>(
      context: context,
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
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: tokens.borderColor,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    sheetStrings.languageLabel,
                    style: tokens.displayStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: tokens.textColor,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final entry in [
                    (AppLanguage.tr, sheetStrings.languageTR),
                    (AppLanguage.en, sheetStrings.languageEN),
                  ])
                    ListTile(
                      key: Key('settings_language_option_${entry.$1.name}'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        entry.$2,
                        style: TextStyle(
                          color: tokens.textColor,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      trailing: current == entry.$1
                          ? Icon(
                              Icons.check_circle_rounded,
                              color: tokens.accentColor,
                            )
                          : null,
                      onTap: () {
                        sheetRef
                            .read(appLanguageProvider.notifier)
                            .setLanguage(entry.$1);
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
    final parts = <String>[
      strings.trackCountLabel(trackCount),
      filterState.minTrackDurationSec > 0
          ? strings.secShort(filterState.minTrackDurationSec)
          : strings.minDurationOff,
    ];
    if (filterState.hideDuplicates && hiddenDuplicates > 0) {
      parts.add(strings.hiddenDuplicatesCount(hiddenDuplicates));
    }
    return parts.join(' · ');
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
        icon: Icons.graphic_eq_rounded,
        iconColor: tokens.accentColor,
        onTap: openAppearance,
      ),
      _SearchableSettingEntry(
        title: strings.nowPlayingBgTitle,
        category: strings.settingsCategoryAppearance,
        keywords: 'glow backdrop ışık arka plan cover artwork',
        icon: Icons.blur_on_rounded,
        iconColor: tokens.accentColor,
        onTap: openAppearance,
      ),
      _SearchableSettingEntry(
        title: strings.alphabetScrollerFastTitle,
        category: strings.settingsCategoryAppearance,
        keywords: 'a-z alphabet scroller index harf çubuğu',
        icon: Icons.sort_by_alpha_rounded,
        iconColor: tokens.accentColor,
        onTap: openAppearance,
      ),
      _SearchableSettingEntry(
        title: strings.reduceMotionTitle,
        category: strings.settingsCategoryAppearance,
        keywords: 'reduce motion low power battery animation glow marquee düşük güç pil animasyon',
        icon: Icons.battery_saver_rounded,
        iconColor: tokens.accentColor,
        onTap: openAppearance,
      ),
      _SearchableSettingEntry(
        title: strings.densityTitle,
        category: strings.settingsCategoryAppearance,
        keywords: 'density compact comfortable yoğunluk text scale corner language dil türkçe english',
        icon: Icons.tune_rounded,
        iconColor: tokens.accentColor,
        onTap: openAppearance,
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
        icon: Icons.equalizer_rounded,
        iconColor: tokens.accentColor,
        onTap: () => showEqualizerSheet(context),
      ),
      _SearchableSettingEntry(
        title: strings.disableBuiltInDspTitle,
        category: strings.settingsCategoryAudio,
        keywords: 'dsp wavelet poweramp external eq harici ekolayzer',
        icon: Icons.tune_rounded,
        iconColor: tokens.accentColor,
        onTap: openAudio,
      ),
      _SearchableSettingEntry(
        title: strings.replayGainTitle,
        category: strings.settingsCategoryAudio,
        keywords: 'replaygain normalization preamp clipping ses dengeleme',
        icon: Icons.volume_up_rounded,
        iconColor: tokens.accentColor,
        onTap: openAudio,
      ),
      _SearchableSettingEntry(
        title: strings.autoContinueTitle,
        category: strings.settingsCategoryAudio,
        keywords: 'auto continue queue end sıra bitince devam et',
        icon: Icons.queue_music_rounded,
        iconColor: tokens.accentColor,
        onTap: openAudio,
      ),
      _SearchableSettingEntry(
        title: strings.pauseOnDisconnectTitle,
        category: strings.settingsCategoryAudio,
        keywords: 'bluetooth headphone kulaklık interruption skip speed sleep timer uyku',
        icon: Icons.bedtime_outlined,
        iconColor: tokens.accentColor,
        onTap: openAudio,
      ),
      _SearchableSettingEntry(
        title: strings.autoFetchLyricsTitle,
        category: strings.settingsCategoryLyrics,
        keywords:
            'lyrics şarkı sözü romaji transliteration scroll font alignment',
        icon: Icons.lyrics_outlined,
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
        icon: Icons.info_outline_rounded,
        iconColor: tokens.accentColor,
        onTap: () => showAboutLirveloDialog(context, strings, tokens),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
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
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    strings.settingsTitle,
                    style: tokens.displayStyle(
                      fontSize: 31,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -1,
                      color: tokens.textColor,
                    ),
                  ),
                ),
                ClipRect(
                  child: Align(
                    heightFactor: .54,
                    alignment: Alignment.topCenter,
                    child: RecordPrint(size: 82, label: tokens.accentColor),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),

            // Compact Pill Search Bar
            SizedBox(
              height: 50,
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
                    Icons.search_rounded,
                    color: tokens.subtextColor,
                    size: 20,
                  ),
                  suffixIcon: _filter.isNotEmpty
                      ? IconButton(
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
                    borderRadius: BorderRadius.circular(tokens.controlRadius),
                    borderSide: BorderSide(color: tokens.borderColor),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(tokens.controlRadius),
                    borderSide: BorderSide(
                      color: tokens.borderColor.withValues(alpha: 0.7),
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
            const SizedBox(height: 12),

            if (isSearching) ...[
              SettingsGroupHeader(title: strings.settingsSearchResultsHeader),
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
                SettingsGroupCard(
                  children: [
                    for (int i = 0; i < searchMatches.length; i++) ...[
                      if (i > 0) const SettingsDivider(),
                      SettingsHubTile(
                        icon: searchMatches[i].icon,
                        iconColor: searchMatches[i].iconColor,
                        title: searchMatches[i].title,
                        subtitle: searchMatches[i].category,
                        onTap: searchMatches[i].onTap,
                      ),
                    ],
                  ],
                ),
            ] else ...[
              // Group 1: Visual, Audio & Lyrics
              SettingsGroupCard(
                children: [
                  SettingsHubTile(
                    key: const Key('settings_hub_appearance'),
                    icon: Icons.palette_outlined,
                    iconColor: tokens.accentColor,
                    title: strings.settingsCategoryAppearance,
                    subtitle: _appearanceSummary(strings, tokens),
                    onTap: () =>
                        _pushSubScreen(const AppearanceSettingsScreen()),
                  ),
                  const SettingsDivider(),
                  SettingsHubTile(
                    key: const Key('settings_hub_audio'),
                    icon: Icons.headphones_rounded,
                    iconColor: tokens.secondaryAccentColor,
                    title: strings.settingsCategoryAudio,
                    subtitle: _audioSummary(strings, appSettings, rgState),
                    onTap: () => _pushSubScreen(const AudioSettingsScreen()),
                  ),
                  const SettingsDivider(),
                  SettingsHubTile(
                    key: const Key('settings_hub_lyrics'),
                    icon: Icons.lyrics_outlined,
                    iconColor: tokens.accentColor,
                    title: strings.settingsCategoryLyrics,
                    subtitle: _lyricsSummary(strings, appSettings, lyricsState),
                    onTap: () => _pushSubScreen(const LyricsSettingsScreen()),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Group 2: Library & Backup/Setup
              SettingsGroupCard(
                children: [
                  SettingsHubTile(
                    key: const Key('settings_hub_library'),
                    icon: Icons.library_music_outlined,
                    iconColor: tokens.secondaryAccentColor,
                    title: strings.settingsCategoryLibrary,
                    subtitle: _librarySummary(
                      strings,
                      filterState,
                      allTracks.length,
                      hiddenDuplicates,
                    ),
                    onTap: () => _pushSubScreen(const LibrarySettingsScreen()),
                  ),
                  const SettingsDivider(),
                  SettingsHubTile(
                    key: const Key('settings_hub_backup'),
                    icon: Icons.storage_rounded,
                    iconColor: tokens.accentColor,
                    title: strings.settingsCategoryBackup,
                    subtitle: strings.settingsBackupSummary,
                    onTap: () => _pushSubScreen(const BackupSettingsScreen()),
                  ),
                  const SettingsDivider(),
                  ValueListenableBuilder(
                    valueListenable: onlineConsent,
                    builder: (context, granted, _) => SwitchListTile(
                      key: const Key('settings_hub_online_access'),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 4,
                      ),
                      secondary: SizedBox.square(
                        dimension: 38,
                        child: Icon(
                          Icons.language_rounded,
                          size: 26,
                          color: tokens.accentColor,
                        ),
                      ),
                      title: Text(
                        strings.onlineConsentTitle,
                        style: TextStyle(
                          color: tokens.textColor,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Text(
                        strings.onlineConsentDescription,
                        style: TextStyle(
                          color: tokens.subtextColor,
                          fontSize: 12,
                        ),
                      ),
                      value: granted,
                      onChanged: updateOnlineConsent,
                    ),
                  ),
                  const SettingsDivider(),
                  SettingsHubTile(
                    key: const Key('settings_hub_language'),
                    icon: Icons.translate_rounded,
                    iconColor: tokens.accentColor,
                    title: strings.languageLabel,
                    subtitle: strings.isTurkish
                        ? strings.languageTR
                        : strings.languageEN,
                    onTap: () => _showLanguageSheet(strings, tokens),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Group 3: About Lirvelo
              SettingsGroupCard(
                children: [
                  SettingsHubTile(
                    key: const Key('settings_hub_about'),
                    icon: Icons.info_outline_rounded,
                    iconColor: tokens.subtextColor,
                    title: strings.settingsCategoryAbout,
                    subtitle: strings.settingsAboutSummary,
                    onTap: () =>
                        showAboutLirveloDialog(context, strings, tokens),
                  ),
                ],
              ),
              const SizedBox(height: 16),
            ],
          ],
        ),
      ),
    );
  }
}
