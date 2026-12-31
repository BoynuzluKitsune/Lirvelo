import 'package:lirvelo/core/app_version.dart';
import 'package:lirvelo/settings/app_settings_controller.dart'
    show NowPlayingBgEffect, NowPlayingStyle;
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart' show ProgressBarStyle;

import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AppLanguage { tr, en }

class AppStrings {
  const AppStrings(this.language);

  final AppLanguage language;

  String get playbackSyncFailed => isTurkish
      ? 'Çalan parça sırayla eşleşmediği için oynatma duraklatıldı. Parçayı tekrar seçin.'
      : 'Playback paused because the track did not match the queue. Select the track again.';

  bool get isTurkish => language == AppLanguage.tr;

  // The Android launcher reads these from values[-tr]/strings.xml before Flutter starts.
  Map<String, String> get androidWidgetStrings => {
    'widget_tap_to_play': isTurkish ? 'Oynat' : 'Tap to play',
    'widget_shuffle_action': isTurkish ? 'Karıştır' : 'Shuffle',
    'widget_up_next_label': isTurkish ? 'Sıradakiler' : 'Up Next',
    'widget_queue_empty': isTurkish ? 'Sıra boş' : 'Queue is empty',
    'widget_playlists_empty': isTurkish
        ? 'Lirvelo’da bir çalma listesi oluştur'
        : 'Create a playlist in Lirvelo',
    'widget_cd_cover': isTurkish ? 'Albüm kapağı' : 'Album cover',
    'widget_cd_prev': isTurkish ? 'Önceki şarkı' : 'Previous track',
    'widget_cd_play_pause': isTurkish ? 'Oynat veya duraklat' : 'Play or pause',
    'widget_cd_next': isTurkish ? 'Sonraki şarkı' : 'Next track',
    'widget_cd_shuffle': isTurkish
        ? 'Karışık çalmayı aç veya kapat'
        : 'Toggle shuffle',
    'widget_desc_micro_pill': isTurkish
        ? 'Kapağı ve şarkının ilerleyişini gör. Oynat, duraklat veya şarkı değiştir.'
        : 'See the cover and song progress. Play, pause or skip tracks.',
    'widget_desc_studio_card': isTurkish
        ? 'Albüm kapağını ve ses biçimini gör. Oynatmayı ve karışık çalmayı yönet.'
        : 'See the cover and audio format. Control playback and shuffle.',
    'widget_desc_cover_tile': isTurkish
        ? 'Albüm kapağını ve oynatma düğmelerini bir arada gör.'
        : 'Show the album cover with compact playback controls.',
    'widget_desc_up_next_desk': isTurkish
        ? 'Oynatmayı yönet ve sıradaki üç şarkıdan birine geç.'
        : 'Control playback and jump to any of the next three tracks.',
    'widget_desc_quick_mix_dock': isTurkish
        ? 'Kütüphaneni karışık çal veya üç çalma listesinden birini başlat.'
        : 'Shuffle your library or start one of three playlists.',
    'widget_label_micro_pill': isTurkish
        ? 'Lirvelo Mini Oynatıcı'
        : 'Lirvelo Micro Pill',
    'widget_label_studio_card': isTurkish
        ? 'Lirvelo Stüdyo Kartı'
        : 'Lirvelo Studio Card',
    'widget_label_cover_tile': isTurkish
        ? 'Lirvelo Albüm Kapağı'
        : 'Lirvelo Cover Tile',
    'widget_label_up_next_desk': isTurkish
        ? 'Lirvelo Sıradakiler'
        : 'Lirvelo Up Next Desk',
    'widget_label_quick_mix_dock': isTurkish
        ? 'Lirvelo Hızlı Karışım'
        : 'Lirvelo Quick Mix Dock',
    'widget_sample_title': isTurkish ? 'Mavi Saat' : 'Blue Hour',
    'widget_sample_artist': 'Mira Sol',
    'widget_sample_title_1': isTurkish ? 'Gelgit' : 'Tides',
    'widget_sample_artist_1': 'Lena Park',
    'widget_sample_title_2': isTurkish ? 'Gece Yolu' : 'Night Drive',
    'widget_sample_artist_2': 'Deniz Ekin',
    'widget_sample_title_3': isTurkish ? 'İlk Işık' : 'First Light',
    'widget_sample_artist_3': 'Nova Vale',
    'widget_sample_mix_1': isTurkish ? 'Odak' : 'Focus',
    'widget_sample_mix_2': isTurkish ? 'Yolculuk' : 'Road Trip',
    'widget_sample_mix_3': isTurkish ? 'Sakin' : 'Chill',
    'widget_sample_format': 'FLAC',
  };

  // Tabs
  String get tabLibrary => isTurkish ? 'Kütüphane' : 'Library';
  String get tabPlaylists => isTurkish ? 'Çalma Listeleri' : 'Playlists';
  String get tabSettings => isTurkish ? 'Ayarlar' : 'Settings';

  // Library Sub-tabs
  String get autoMore => isTurkish ? 'Devamı' : 'More';
  String get autoSongs => isTurkish ? 'Şarkılar' : 'Songs';
  String get subTabTracks => isTurkish ? 'Şarkılar' : 'Tracks';
  String get subTabAlbums => isTurkish ? 'Albümler' : 'Albums';
  String get subTabArtists => isTurkish ? 'Sanatçılar' : 'Artists';
  String get tabFiles => isTurkish ? 'Dosyalar' : 'Files';

  // Count formatters (Turkish uses singular noun after numbers; English singular/plural)
  String trackCountLabel(int count) =>
      isTurkish ? '$count şarkı' : '$count ${count == 1 ? 'track' : 'tracks'}';

  String albumCountLabel(int count) =>
      isTurkish ? '$count albüm' : '$count ${count == 1 ? 'album' : 'albums'}';

  String tracksIndexedLabel(int count) => isTurkish
      ? '$count şarkı indekslendi'
      : '$count ${count == 1 ? 'track' : 'tracks'} indexed';

  String tracksReadyLabel(int count) => isTurkish
      ? '$count şarkı hazır'
      : '$count ${count == 1 ? 'track' : 'tracks'} ready';

  String fileCountLabel(int count) =>
      isTurkish ? '$count dosya' : '$count ${count == 1 ? 'file' : 'files'}';

  String foldersHiddenLabel(int count) => isTurkish
      ? '$count klasör gizli'
      : '$count ${count == 1 ? 'folder' : 'folders'} hidden';

  // Library UI
  String get libraryTitle => isTurkish ? 'Kütüphane' : 'Library';
  String get searchPlaceholder => isTurkish
      ? 'Şarkı, albüm, sanatçı ara...'
      : 'Search tracks, albums, artists...';
  String get scanButton => isTurkish ? 'Yenile' : 'Scan';
  String get scanMusicAction => isTurkish ? 'Müzikleri Tara' : 'Scan Music';
  String get preparingLibrary =>
      isTurkish ? 'Kütüphane hazırlanıyor...' : 'Preparing library...';
  String get scanSnapshotError => isTurkish
      ? 'Müzik taraması doğrulanamadı veya kaydedilemedi. Lütfen tekrar deneyin.'
      : 'Could not verify or save the music scan. Please try again.';
  String get noMusicFound => isTurkish
      ? 'Müzik bulunamadı. Cihazınızı tarayın.'
      : 'No music found. Scan your device.';
  String get noAlbumsFound =>
      isTurkish ? 'Albüm bulunamadı' : 'No albums found';
  String get noArtistsFound =>
      isTurkish ? 'Sanatçı bulunamadı' : 'No artists found';
  String scanProgress(int processed, int total, int unreadable) => isTurkish
      ? '$processed / $total · $unreadable okunamadı'
      : '$processed / $total · $unreadable unreadable';
  String scanningLiveCounter(int processed, int total) {
    if (total > 0) {
      return isTurkish
          ? 'Taranıyor: $processed / $total şarkı'
          : 'Scanning: $processed / $total tracks';
    }
    return isTurkish ? 'Müzikler taranıyor...' : 'Scanning audio files...';
  }

  String scanSummary(int indexed, int skipped, int unreadable, int ms) =>
      isTurkish
      ? 'Tarama: $indexed eklendi · $skipped atlandı · $unreadable okunamadı · ${ms}ms'
      : 'Scan: $indexed indexed · $skipped skipped · $unreadable unreadable · ${ms}ms';

  // Permissions
  String get permissionRequired => isTurkish
      ? 'Müzik arşivinizi oluşturmak için ses dosyalarına erişim izni gerekir.'
      : 'Audio access is needed to index your local music library.';
  String get permissionSettingsRequired => isTurkish
      ? 'Müziklerinizi taramak için uygulama ayarlarından ses izni verin.'
      : 'Allow audio access in app settings to scan your music.';
  String get allowAccess => isTurkish ? 'İzin Ver' : 'Allow Access';
  String get openSettings => isTurkish ? 'Ayarları Aç' : 'Open Settings';

  // Playback / Mini Player / Now Playing
  String get noTrackSelected =>
      isTurkish ? 'Şarkı seçilmedi' : 'No track selected';
  String get unknownArtist =>
      isTurkish ? 'Bilinmeyen Sanatçı' : 'Unknown Artist';
  String get unknownAlbum => isTurkish ? 'Bilinmeyen Albüm' : 'Unknown Album';
  String get coverTab => isTurkish ? 'Kapak' : 'Cover';
  String get lyricsTab => isTurkish ? 'Sözler' : 'Lyrics';
  String get tooltipPlay => isTurkish ? 'Oynat' : 'Play';
  String get tooltipPause => isTurkish ? 'Duraklat' : 'Pause';
  String get tooltipNext => isTurkish ? 'Sonraki' : 'Next';
  String get tooltipPrevious => isTurkish ? 'Önceki' : 'Previous';
  String get tooltipShuffle => isTurkish ? 'Karıştır' : 'Shuffle';
  String get tooltipRepeat => isTurkish ? 'Tekrarla' : 'Repeat';
  String get tooltipFavorite => isTurkish ? 'Favori' : 'Favorite';
  String get tooltipMore => isTurkish ? 'Diğer' : 'More';
  String get tooltipMute => isTurkish ? 'Sesi Kapat' : 'Mute';
  String get tooltipUnmute => isTurkish ? 'Sesi Aç' : 'Unmute';

  // Modal Actions
  String get menuQueue => isTurkish ? 'Oynatma Sırası' : 'Current Queue';
  String get menuSleepTimer => isTurkish ? 'Uyku Zamanlayıcısı' : 'Sleep Timer';
  String get menuTrackInfo => isTurkish ? 'Şarkı Bilgisi' : 'Track Information';
  String get infoYear => isTurkish ? 'Yıl' : 'Year';
  String get infoDuration => isTurkish ? 'Süre' : 'Duration';
  String get infoFormat => isTurkish ? 'Format' : 'Format';
  String get infoSampleRate => isTurkish ? 'Örnekleme' : 'Sample Rate';
  String get infoBitDepth => isTurkish ? 'Bit Derinliği' : 'Bit Depth';
  String get infoBitrate => isTurkish ? 'Bit Hızı' : 'Bitrate';
  String get infoReplayGain => 'ReplayGain';
  String get infoPath => isTurkish ? 'Dosya' : 'Path';
  String get close => isTurkish ? 'Kapat' : 'Close';
  String get onlineConsentTitle =>
      isTurkish ? 'Çevrimiçi erişim' : 'Online access';
  String get onlineConsentDescription => isTurkish
      ? 'Şarkı sözleri, kapak görselleri ve çalma listeleri için harici hizmetlere bağlanmaya izin ver.'
      : 'Allow connections to external services for lyrics, cover art, and playlist imports.';
  String get onlineConsentAllow => isTurkish ? 'İzin ver' : 'Allow';
  String get sleepCustom => isTurkish ? 'Özel süre' : 'Custom duration';
  String get sleepCustomHint => isTurkish ? '1–240 dakika' : '1–240 minutes';
  String get sleepStart => isTurkish ? 'Başlat' : 'Start';
  String get importPlaylist =>
      isTurkish ? 'Çalma Listesi İçe Aktar' : 'Import Playlist';
  String get playlistImportFromFile => isTurkish ? 'Dosyadan' : 'From file';
  String get playlistImportFromUrl => isTurkish ? 'Bağlantıdan' : 'From URL';
  String get playlistImportChooseFile =>
      isTurkish ? 'Dosya seç' : 'Choose file';
  String get playlistImportFormats => isTurkish
      ? 'Çevrimdışı aktarım için Exportify CSV, M3U, M3U8, XSPF veya JSPF dosyası seçin.'
      : 'Choose an Exportify CSV, M3U, M3U8, XSPF, or JSPF file to import offline.';
  String get playlistImportFileTooLarge => isTurkish
      ? 'En fazla 10 MB boyutunda bir çalma listesi dosyası seçin.'
      : 'Choose a playlist file of 10 MB or less.';
  String get playlistImportUrlHint => isTurkish
      ? 'Spotify, YouTube veya YouTube Music çalma listesi bağlantısı kullanın. 100 parçadan uzun listeler için Exportify CSV önerilir.'
      : 'Use a Spotify, YouTube, or YouTube Music playlist link. Exportify CSV is recommended for playlists over 100 tracks.';
  String get playlistImportPreview =>
      isTurkish ? 'Eşleşmeleri önizle' : 'Preview matches';
  String get playlistImportClearName =>
      isTurkish ? 'Liste adını temizle' : 'Clear playlist name';
  String get playlistImportChangeSource =>
      isTurkish ? 'Kaynağı değiştir' : 'Change source';
  String get playlistImportSpotifyLimit => isTurkish
      ? 'Spotify önizlemesi yaklaşık 100 parçayla sınırlı. Listenin tamamı için Exportify CSV dosyası kullanın.'
      : 'Spotify’s preview is limited to about 100 tracks. Use an Exportify CSV file for the full playlist.';
  String get playlistImportYouTubeConsentWall => isTurkish
      ? 'YouTube, çalma listesini bir onay sayfasının arkasında tutuyor. Listeyi dosyadan içe aktarabilirsiniz.'
      : 'YouTube requires consent on its website to view this playlist. You can import the playlist from a file.';
  String get playlistImportConsentRequired => isTurkish
      ? 'Bağlantıdan içe aktarmak için çevrimiçi erişime izin verin.'
      : 'Allow online access to import from a URL.';
  String get playlistImportEmpty => isTurkish
      ? 'Çalma listesinde parça bulunamadı.'
      : 'No tracks were found in the playlist.';
  String playlistImportMatched(int count) =>
      isTurkish ? 'Eşleşen ($count)' : 'Matched ($count)';
  String playlistImportReview(int count) =>
      isTurkish ? 'İncelenecek ($count)' : 'Needs review ($count)';
  String playlistImportUnmatched(int count) =>
      isTurkish ? 'Eşleşmeyen ($count)' : 'Unmatched ($count)';
  String get playlistImportReviewHint => isTurkish
      ? 'Eklemek istediğiniz önerilen eşleşmeleri işaretleyin.'
      : 'Check the suggested matches you want to include.';
  String playlistImportProposal(String match, int score) =>
      isTurkish ? '→ $match · %$score' : '→ $match · $score%';
  String get playlistImportShowUnmatched => isTurkish
      ? 'Kitaplıkta bulunamayan parçalar'
      : 'Tracks missing from your library';
  String playlistImportSuccess(String name) =>
      isTurkish ? '“$name” içe aktarıldı.' : 'Imported “$name”.';
  String get playlistUrl =>
      isTurkish ? 'Çalma listesi bağlantısı' : 'Playlist URL';
  String get importPlaylistAction => isTurkish ? 'İçe aktar' : 'Import';
  String get importPlaylistFailed => isTurkish
      ? 'Çalma listesi aktarılamadı.'
      : 'Could not import the playlist.';

  String get cancel => isTurkish ? 'İptal' : 'Cancel';
  String get done => isTurkish ? 'Bitti' : 'Done';

  // Synced Lyrics UI, Modes & Manual Picker
  String get modeOff => isTurkish ? 'Kapalı' : 'Off';
  String get modeUnder => isTurkish ? 'Aあ Altta' : 'Aあ Under';
  String get modeLatin => isTurkish ? 'Aa Latin' : 'Aa Latin';
  String get noLyricsSaved =>
      isTurkish ? 'Şarkı sözü bulunamadı' : 'No lyrics saved';
  String get lyricsNotFoundTitle =>
      isTurkish ? 'Şarkı sözü bulunamadı' : 'No lyrics found';
  String get lyricsLoadingLabel =>
      isTurkish ? 'Şarkı sözleri aranıyor...' : 'Searching for lyrics...';
  String get lyricsLoadErrorTitle =>
      isTurkish ? 'Şarkı sözleri yüklenemedi' : 'Couldn\'t load lyrics';
  String get lyricsLoadErrorSubtitle => isTurkish
      ? 'Çevrimdışı olabilirsiniz veya söz sağlayıcısı yanıt vermedi.'
      : 'You may be offline or the lyrics provider did not respond.';
  String get lyricsOnlineConsentTitle => isTurkish
      ? 'Çevrimiçi söz araması kapalı'
      : 'Online lyrics search is off';
  String get lyricsOnlineConsentSubtitle => isTurkish
      ? 'Çevrimiçi söz getirmek için izin verin veya menüden manuel ekleyin.'
      : 'Allow online connections to fetch lyrics, or add them from the menu.';
  String get lyricsActionsMenuTooltip =>
      isTurkish ? 'Söz seçenekleri' : 'Lyrics options';
  String get retry => isTurkish ? 'Tekrar Dene' : 'Retry';
  String get searchLyrics => isTurkish ? 'Söz Ara' : 'Search Lyrics';
  String get retryLyrics => isTurkish ? 'Yeniden Dene' : 'Retry';
  String get pasteLyricsAction =>
      isTurkish ? 'Manuel Yapıştır' : 'Paste Manually';
  String get searchLyricsTab => isTurkish ? 'Çevrimiçi Ara' : 'Search Online';
  String get pasteLyricsTab =>
      isTurkish ? 'Söz Yapıştır / Düzenle' : 'Paste / Edit Lyrics';
  String get pasteLyricsHint => isTurkish
      ? 'Düz metin veya [00:12.50] zaman damgalı LRC sözleri yapıştırın...'
      : 'Paste plain text or timestamped [00:12.50] LRC lyrics...';
  String get saveLyricsAction => isTurkish ? 'Sözleri Kaydet' : 'Save Lyrics';
  String get pasteLyricsEmptyError => isTurkish
      ? 'Kaydetmeden önce şarkı sözü girin.'
      : 'Enter lyrics before saving.';
  String get searchLyricsTitle =>
      isTurkish ? 'Şarkı Sözü Ara ve Seç' : 'Search & Pick Lyrics';
  String get searchLyricsQueryLabel => isTurkish ? 'Parça Adı' : 'Track Title';
  String get searchLyricsArtistLabel =>
      isTurkish ? 'Sanatçı (isteğe bağlı)' : 'Artist (optional)';
  String get searchLyricsButton => isTurkish ? 'Ara' : 'Search';
  String get searchLyricsSearching => isTurkish
      ? 'LRCLIB, KuGou, NetEase, QQ Music ve Musixmatch aranıyor...'
      : 'Searching LRCLIB, KuGou, NetEase, QQ Music & Musixmatch...';
  String get searchLyricsEmpty => isTurkish
      ? 'Eşleşen söz bulunamadı. Parça veya sanatçı adını düzenleyip deneyin.'
      : 'No matching lyrics found. Try editing the title or artist.';
  String get searchLyricsApplied =>
      isTurkish ? 'Sözler kaydedildi' : 'Lyrics saved and applied';
  String get searchLyricsFailed => isTurkish
      ? 'Arama başarısız oldu. İnternet bağlantınızı kontrol edin.'
      : 'Search failed. Check your internet connection.';
  String get lyricsSyncedBadge => isTurkish ? 'Senkronize' : 'Synced';
  String get lyricsPlainBadge => isTurkish ? 'Düz Metin' : 'Plain';
  String get instrumentalBadge => isTurkish ? 'Enstrümantal' : 'Instrumental';
  String get instrumentalTrackTitle =>
      isTurkish ? 'Enstrümantal Parça' : 'Instrumental Track';
  String get instrumentalTrackSubtitle => isTurkish
      ? 'Vokal içermeyen enstrümantal parça.'
      : 'Instrumental track with no vocals.';
  String get searchLyricsAnyway =>
      isTurkish ? 'Yine de Söz Ara' : 'Search Anyway';
  String get pasteLyricsShort => isTurkish ? 'Söz Yapıştır' : 'Paste Lyrics';
  String get markAsInstrumental =>
      isTurkish ? 'Enstrümantal Olarak İşaretle' : 'Mark as Instrumental';
  String get markedAsInstrumental => isTurkish
      ? 'Parça enstrümantal olarak işaretlendi'
      : 'Track marked as instrumental';
  String get lyricsSourceLrclib => 'LRCLIB';
  String get lyricsSourceKugou => 'KuGou';
  String get lyricsSourceNetease => 'NetEase';
  String get lyricsSourceQqMusic => 'QQ Music';
  String get lyricsSourceMusixmatch => 'Musixmatch';
  String get lyricsSourceLyricsOvh => 'Lyrics.ovh';
  String get lyricsSourceGenius => 'Genius';
  String get lyricsSourceEmbedded => isTurkish ? 'Gömülü' : 'Embedded';
  String get lyricsSourceSidecar => isTurkish ? 'Yerel Dosya' : 'Sidecar';
  String get lyricsSourceManual => isTurkish ? 'Manuel' : 'Manual';
  String get lyricsSourceHeuristic =>
      isTurkish ? 'Otomatik Algılama' : 'Auto-Detected';

  String lyricsSourceLabel(String source) {
    final normalized = source.toLowerCase();
    if (normalized.contains('kugou')) return lyricsSourceKugou;
    if (normalized.contains('netease')) return lyricsSourceNetease;
    if (normalized.contains('qq')) return lyricsSourceQqMusic;
    if (normalized.contains('musixmatch')) return lyricsSourceMusixmatch;
    if (normalized.contains('lrclib')) return lyricsSourceLrclib;
    if (normalized.contains('genius')) return lyricsSourceGenius;
    if (normalized.contains('lyrics_ovh') ||
        normalized.contains('lyrics.ovh')) {
      return lyricsSourceLyricsOvh;
    }
    if (normalized.contains('embedded')) return lyricsSourceEmbedded;
    if (normalized.contains('sidecar')) return lyricsSourceSidecar;
    if (normalized.contains('manual') || normalized.contains('custom')) {
      return lyricsSourceManual;
    }
    if (normalized.contains('heuristic')) return lyricsSourceHeuristic;
    return source;
  }

  String lyricsCoverageBadge(int found, int instrumental, int total) {
    if (instrumental > 0) {
      return isTurkish
          ? '$found / $total · $instrumental enstrümantal'
          : '$found / $total · $instrumental inst.';
    }
    return isTurkish ? '$found / $total şarkı sözü' : '$found / $total lyrics';
  }

  String lyricsBulkProgress(
    int processed,
    int total,
    int found,
    int instrumental,
    int missing,
  ) {
    if (instrumental > 0) {
      return isTurkish
          ? '$processed / $total — Bulunan: $found · Enstrümantal: $instrumental · Eksik: $missing'
          : '$processed / $total — Found: $found · Instrumental: $instrumental · Missing: $missing';
    }
    return isTurkish
        ? '$processed / $total — Bulunan: $found · Eksik: $missing'
        : '$processed / $total — Found: $found · Missing: $missing';
  }

  String lyricsBulkLastRun(
    int processed,
    int total,
    int found,
    int instrumental,
    int missing,
  ) {
    if (instrumental > 0) {
      return isTurkish
          ? 'Son indirme: $found bulundu · $instrumental enstrümantal · $missing bulunamadı ($processed/$total)'
          : 'Last run: $found found · $instrumental instrumental · $missing missing ($processed/$total)';
    }
    return isTurkish
        ? 'Son indirme: $found bulundu · $missing bulunamadı ($processed/$total)'
        : 'Last run: $found found · $missing missing ($processed/$total)';
  }

  String lyricsBulkDetails(
    int failed,
    int skipped,
    bool cancelled,
    bool error,
  ) {
    return [
      if (failed > 0) isTurkish ? 'Başarısız: $failed' : 'Failed: $failed',
      if (skipped > 0) isTurkish ? 'Atlanan: $skipped' : 'Skipped: $skipped',
      if (cancelled) isTurkish ? 'İptal edildi' : 'Cancelled',
      if (error) isTurkish ? 'İndirme durdu' : 'Download stopped',
    ].join(' · ');
  }

  String get lyricsBulkIdleHint => isTurkish
      ? 'Eksik sözler paralel indirilir; mevcut senkronize ve enstrümantal parçalar atlanır.'
      : 'Fetches missing lyrics in parallel; synced and instrumental tracks are skipped.';

  // Settings UI
  String get settingsTitle => isTurkish ? 'Ayarlar' : 'Settings';
  String get desktopNoSettingsMatch =>
      isTurkish ? 'Bu aramayla eşleşen ayar yok.' : 'No matching settings.';
  String get searchSettings =>
      isTurkish ? 'Ayarlarda ara...' : 'Search settings...';
  String get languageTR => 'Türkçe';
  String get languageEN => 'English';

  String get themePacksSection =>
      isTurkish ? 'Sanzo Wada Renk Koleksiyonu' : 'Sanzo Wada Color Collection';
  String get themeGalleryTitle => isTurkish ? 'Tema Galerisi' : 'Theme Gallery';
  String get themeCollectionSubtitle => isTurkish
      ? 'Haishoku Soukan (1933–34) — 4 renkli stüdyo paletleri ve özel tipografi'
      : 'Haishoku Soukan (1933–34) — 4-color studio plates & bespoke typography';

  String get densityTitle => isTurkish ? 'Liste Yoğunluğu' : 'List Density';

  String get seekbarTitle =>
      isTurkish ? 'İlerleme Çubuğu Stili' : 'Seekbar Style';
  String get seekbarWaveform => isTurkish ? 'Dalga Formu' : 'Waveform';
  String get seekbarThinLine => isTurkish ? 'İnce Çizgi' : 'Thin Line';
  String get seekbarSquiggly => isTurkish ? 'Dalgalı' : 'Squiggly';
  String get seekbarSegmented => isTurkish ? 'Parçalı' : 'Segmented';
  String get seekbarAnalogRuler =>
      isTurkish ? 'Analog Cetvel' : 'Analog Ruler';
  String get nowPlayingSwipeUpTitle =>
      isTurkish ? 'Yukarı kaydırma hareketi' : 'Swipe-up gesture';
  String get nowPlayingSwipeUpQueue =>
      isTurkish ? 'Sıradaki Şarkılar' : 'Up Next';
  String get nowPlayingSwipeUpLyrics => isTurkish ? 'Sözler' : 'Lyrics';
  String get onboardingSwipeUpAction => isTurkish
      ? 'Oynatma ekranında yukarı kaydırma'
      : 'Now Playing swipe-up action';
  String get onboardingSwipeUpQueue => isTurkish ? 'Sıra' : 'Queue';
  String get nowPlayingSwipeUpShortQueue => isTurkish ? 'Sıradaki' : 'Up Next';
  String get nowPlayingSwipeUpShortLyrics => isTurkish ? 'Sözler' : 'Lyrics';

  String get glowTitle =>
      isTurkish ? 'Dinamik Kapak Işığı' : 'Dynamic Cover Glow';

  // Offline Lyrics Section
  String get clearLyrics => isTurkish ? 'Sözleri Temizle' : 'Clear Lyrics';
  String lyricsCoverage(int synced, int plain, int notFound, int total) =>
      isTurkish
      ? '$synced / $total senkronize · $plain düz metin · $notFound bulunamadı'
      : '$synced / $total synced · $plain plain · $notFound not found';

  // Smart Playlists & User Playlists
  String get playlistsTitle => isTurkish ? 'Çalma Listeleri' : 'Playlists';
  String get yourPlaylists => isTurkish ? 'Listelerin' : 'Your Playlists';
  String get smartFavorites => isTurkish ? 'Favoriler' : 'Favorites';
  String get smartRecentlyPlayed =>
      isTurkish ? 'Son Çalınanlar' : 'Recently Played';
  String get smartMostPlayed => isTurkish ? 'Çok Dinlenenler' : 'Most Played';
  String get playAll => isTurkish ? 'Tümünü Oynat' : 'Play All';
  String get shuffleAll => isTurkish ? 'Karıştır' : 'Shuffle';
  String get newPlaylist => isTurkish ? 'Yeni Çalma Listesi' : 'New Playlist';
  String get playlistName => isTurkish ? 'Liste Adı' : 'Playlist Name';
  String get create => isTurkish ? 'Oluştur' : 'Create';
  String get rename => isTurkish ? 'Yeniden Adlandır' : 'Rename';
  String get delete => isTurkish ? 'Sil' : 'Delete';
  String get deletePlaylistTitle =>
      isTurkish ? 'Çalma Listesini Sil' : 'Delete Playlist';
  String deletePlaylistConfirm(String name) => isTurkish
      ? '"$name" çalma listesi silinsin mi?'
      : 'Delete playlist "$name"?';
  String get changeCoverImage =>
      isTurkish ? 'Kapak Resmi Değiştir' : 'Change Cover Image';
  String get resetToAutoCollage =>
      isTurkish ? 'Otomatik 2x2 Kolaja Dön' : 'Reset to Auto 2x2 Collage';
  String get playlistCoverUpdated => isTurkish
      ? 'Çalma listesi kapağı güncellendi.'
      : 'Playlist cover updated.';
  String get playlistCoverReset => isTurkish
      ? 'Otomatik 2x2 kolaj kapağına dönüldü.'
      : 'Reset to automatic 2x2 collage.';
  String get addToPlaylist =>
      isTurkish ? 'Çalma Listesine Ekle' : 'Add to Playlist';
  String get removeFromPlaylist =>
      isTurkish ? 'Listeden Çıkar' : 'Remove from Playlist';
  String get exportPlaylist =>
      isTurkish ? 'Listeyi Dışa Aktar (.m3u8)' : 'Export Playlist (.m3u8)';
  String get noUserPlaylists => isTurkish
      ? 'Henüz özel çalma listesi oluşturulmadı'
      : 'No user playlists created yet';

  // Sleep Timer
  String get sleepTimerTitle =>
      isTurkish ? 'Uyku Zamanlayıcısı' : 'Sleep Timer';
  String get sleepEndOfTrack =>
      isTurkish ? 'Şarkı bitiminde durdur' : 'End of Current Track';
  String sleepMinutes(int mins) => isTurkish ? '$mins dakika' : '$mins minutes';
  String sleepTimerRemaining(int minutes, int seconds) => isTurkish
      ? 'Kalan süre: $minutes dakika $seconds saniye'
      : 'Time remaining: $minutes minutes $seconds seconds';
  String get cancelTimer =>
      isTurkish ? 'Zamanlayıcıyı İptal Et' : 'Cancel Timer';

  String get seekbarLabel => isTurkish ? 'Oynatma konumu' : 'Playback position';
  String seekbarPercentage(int percentage) =>
      isTurkish ? '%$percentage' : '$percentage%';

  String seekbarPosition(Duration position, Duration total) {
    String spokenDuration(Duration value) {
      final minutes = value.inMinutes;
      final seconds = value.inSeconds.remainder(60);
      if (isTurkish) {
        return [
          if (minutes > 0) '$minutes dakika',
          '$seconds saniye',
        ].join(' ');
      }
      return [
        if (minutes > 0) minutes == 1 ? '1 minute' : '$minutes minutes',
        seconds == 1 ? '1 second' : '$seconds seconds',
      ].join(' ');
    }

    final elapsed = spokenDuration(position);
    final length = spokenDuration(total);
    return isTurkish ? '$length içinde $elapsed' : '$elapsed of $length';
  }

  String get libraryHealthTitle =>
      isTurkish ? 'Kütüphane Sağlık Taraması' : 'Library Health Scan';
  String get libraryHealthDescription => isTurkish
      ? 'Dosyaları ve kütüphane bilgilerini denetler. Hiçbir dosya veya kayıt değiştirilmez.'
      : 'Checks files and library information without modifying either.';
  String get healthStart => isTurkish ? 'Taramayı Başlat' : 'Start Scan';
  String get healthCancelling =>
      isTurkish ? 'Tarama durduruluyor…' : 'Stopping scan…';
  String get healthCancelled =>
      isTurkish ? 'Tarama iptal edildi.' : 'Scan cancelled.';
  String get healthFailed => isTurkish
      ? 'Sağlık taraması tamamlanamadı.'
      : 'The health scan could not be completed.';
  String healthProgress(bool hashing, int processed, int total) {
    final phase = hashing
        ? (isTurkish ? 'Kopyalar denetleniyor' : 'Checking duplicates')
        : (isTurkish ? 'Parçalar denetleniyor' : 'Checking tracks');
    return total == 0 ? phase : '$phase ($processed/$total)';
  }

  String get healthAllHealthy =>
      isTurkish ? 'Sorun bulunamadı.' : 'All healthy';
  String get healthUnavailable =>
      isTurkish ? 'Erişilemeyen parçalar' : 'Unavailable tracks';
  String get healthUnreadable =>
      isTurkish ? 'Okunamayan dosyalar' : 'Unreadable files';
  String get healthDuplicates =>
      isTurkish ? 'Birebir kopya dosyalar' : 'Exact duplicate files';
  String get healthMissingMetadata =>
      isTurkish ? 'Eksik parça bilgileri' : 'Missing metadata';
  String healthDuplicateGroup(int number, int count) => isTurkish
      ? 'Kopya grubu $number ($count dosya)'
      : 'Duplicate group $number ($count files)';
  String get healthArtwork => isTurkish ? 'Kapak resmi' : 'Artwork';
  String get healthTrackTitle => isTurkish ? 'Parça adı' : 'Title';
  String get healthArtist => isTurkish ? 'Sanatçı' : 'Artist';
  String get healthAlbum => isTurkish ? 'Albüm' : 'Album';
  String get healthReplayGain => 'ReplayGain';

  // Backup & Restore
  String get exportBackup =>
      isTurkish ? 'Yedeği Dışa Aktar (JSON)' : 'Export Backup (JSON)';
  String get importBackup =>
      isTurkish ? 'Yedekten Geri Yükle (JSON)' : 'Import Backup (JSON)';
  String get backupSuccess =>
      isTurkish ? 'Yedek oluşturuldu' : 'Backup created';
  String get restoreSuccess =>
      isTurkish ? 'Yedek geri yüklendi' : 'Backup restored';
  String backupLibrarySizeLimit(int mib) => isTurkish
      ? 'Kitaplık yedeği $mib MiB sınırını aşıyor.'
      : 'The library backup exceeds the $mib MiB limit.';
  String backupLibraryCountLimit(int playlists, int entries, int collection) =>
      isTurkish
      ? 'Yedek sınırları aşıldı. En fazla $playlists çalma listesi, liste başına $entries parça ve favoriler ile dinleme kayıtlarının her biri için $collection kayıt desteklenir.'
      : 'Backup limits exceeded. The backup supports up to $playlists playlists, $entries entries per playlist, and $collection records each for favorites and play stats.';
  String backupSettingsSizeLimit(int kib) => isTurkish
      ? 'Ayar yedeği $kib KiB sınırını aşıyor.'
      : 'The settings backup exceeds the $kib KiB limit.';
  String backupUnmatchedTracks(int count) => isTurkish
      ? 'Eşleşmeyen parça başvurusu sayısı $count.'
      : 'Unmatched track references ($count).';
  String get backupSettingsMissing => isTurkish
      ? 'Yedeğe ait ayar dosyası bulunamadı.'
      : 'The companion settings file is missing.';
  String get backupSettingsIncomplete => isTurkish
      ? 'Ayarların tümü geri yüklenemedi.'
      : 'Some or all settings could not be restored.';
  String backupSettingsReport(int applied, int missing, int skipped) =>
      isTurkish
      ? '$applied ayar uygulandı, $missing ayar yedekte yok, $skipped ayar atlandı.'
      : 'Settings applied ($applied), missing from backup ($missing), skipped ($skipped).';
  String get legacyBackupPlaylistConflictTitle =>
      isTurkish ? 'Çalma listesi adı çakışıyor' : 'Playlist name conflict';
  String legacyBackupPlaylistConflict(String name) => isTurkish
      ? 'Eski yedekte “$name” adlı çalma listesi ayırt edilemiyor. Yedek geri yüklenmedi. Çakışan çalma listelerini yeniden adlandırın veya yeni biçimde bir yedek kullanın.'
      : 'The legacy backup cannot distinguish playlists named “$name”. The backup was not restored. Rename the conflicting playlists or use a backup in the new format.';
  String get backupPlaylistReplacementTitle =>
      isTurkish ? 'Çalma listeleri değiştirilsin mi?' : 'Replace playlists?';
  String get backupPlaylistReplacementBody => isTurkish
      ? 'Yedek, eşleşen çalma listelerinin içeriğini değiştirecek. Yedekte olmayan veya eşleşmeyen parçalar bu listelerden kaldırılacak.'
      : 'The backup will replace the contents of matching playlists. Tracks absent from the backup or unavailable for matching will be removed from those playlists.';
  String get backupReplacePlaylists =>
      isTurkish ? 'Listeleri Değiştir' : 'Replace Playlists';
  String get backupExportDialogTitle =>
      isTurkish ? 'Yedeği Dışa Aktar' : 'Export Backup';
  String get backupExportDialogBody => isTurkish
      ? 'Dahil edilenler: favoriler, çalma listeleri, dinleme istatistikleri ve uygulama ayarları.\n\nHariç tutulanlar: ses dosyaları ve kapak önbelleği. Uygulama kaldırıldığında yedeğin korunması için harici bir konum seçin.'
      : 'Included: favorites, playlists, play statistics, and app settings.\n\nExcluded: audio files and cover cache. Choose an external location so your backup survives app uninstall.';
  String get backupChooseExternalLocation =>
      isTurkish ? 'Konum Seç' : 'Choose Location';
  String get backupSaveLocally =>
      isTurkish ? 'Uygulama Klasörüne Kaydet' : 'Save to App Folder';
  String get backupSelectSourceTitle =>
      isTurkish ? 'Yedek Dosyası Seç' : 'Choose Backup File';
  String get backupBrowseExternalFile => isTurkish
      ? 'Cihazdan / Harici Dosya Seç'
      : 'Browse Device / External File';
  String get backupLocalBackupsLabel =>
      isTurkish ? 'Yerel yedekler' : 'Local backups';
  String get backupPreviewTitle =>
      isTurkish ? 'Yedek Önizlemesi' : 'Backup Preview';
  String backupPreviewSummary({
    required String fileName,
    required String dateLabel,
    required int tracks,
    required int playlists,
    required int playlistEntries,
    required int favorites,
    required int playStats,
    required int lyrics,
    required int settings,
  }) => isTurkish
      ? 'Dosya: $fileName\nTarih: $dateLabel\nBaşvurulan parçalar: $tracks\nÇalma listeleri: $playlists ($playlistEntries kayıt)\nFavoriler: $favorites\nDinleme istatistikleri: $playStats\nŞarkı sözleri: $lyrics\nAyarlar: $settings\n\nGeri yüklemeden önce otomatik bir yerel güvenlik yedeği oluşturulacaktır.'
      : 'File: $fileName\nDate: $dateLabel\nReferenced tracks: $tracks\nPlaylists: $playlists ($playlistEntries entries)\nFavorites: $favorites\nPlay statistics: $playStats\nLyrics: $lyrics\nSettings: $settings\n\nAn automatic local safety backup will be created before restoring.';
  String get backupConfirmRestore =>
      isTurkish ? 'Yedeği Geri Yükle' : 'Restore Backup';
  String backupSafetyCreatedNote(String fileName) => isTurkish
      ? 'Güvenlik yedeği oluşturuldu: $fileName'
      : 'Safety backup created: $fileName';

  // ReplayGain & Crossfade
  String get replayGainTitle => isTurkish
      ? 'Ses Dengeleme (ReplayGain)'
      : 'Volume Normalization (ReplayGain)';
  String get replayGainSubtitle => isTurkish
      ? 'Parçalar arasındaki ses farkını dengeler'
      : 'Balances loudness across tracks';
  String get replayGainOff => isTurkish ? 'Kapalı' : 'Off';
  String get replayGainTrack => isTurkish ? 'Şarkı' : 'Track';
  String get replayGainAlbum => isTurkish ? 'Albüm' : 'Album';
  String get preAmpTitle =>
      isTurkish ? 'Ön Yükseltme (Pre-Amp)' : 'Pre-Amp Gain';
  String get preventClippingTitle =>
      isTurkish ? 'Ses Kırpılmasını Önle' : 'Prevent Clipping';
  String get preventClippingSubtitle => isTurkish
      ? 'Tepe noktalarında bozulmayı engeller'
      : 'Avoids distortion on loud peaks';

  // Opt-in Metadata Editor
  String get editMetadataTitle =>
      isTurkish ? 'Etiket ve Kapak Düzenle' : 'Edit Tags & Cover';
  String get searchMusicBrainz =>
      isTurkish ? 'Çevrimiçi Ara (MusicBrainz)' : 'Search Online (MusicBrainz)';
  String get applyMetadata =>
      isTurkish ? 'Etiketleri Uygula' : 'Apply Metadata';
  String get pickCoverFromGallery =>
      isTurkish ? 'Galeriden Kapak Seç' : 'Pick Cover from Gallery';
  String get searching => isTurkish
      ? 'Müzik veritabanında aranıyor...'
      : 'Searching MusicBrainz...';
  String get fieldTitle => isTurkish ? 'Şarkı Adı' : 'Title';
  String get fieldArtist => isTurkish ? 'Sanatçı' : 'Artist';
  String get fieldAlbum => isTurkish ? 'Albüm' : 'Album';
  String get musicBrainzResults =>
      isTurkish ? 'MusicBrainz Sonuçları' : 'MusicBrainz Results';
  String get metadataUpdated =>
      isTurkish ? 'Şarkı bilgileri güncellendi' : 'Track metadata updated';
  String get metadataLocalOnlyNotice => isTurkish
      ? 'Değişiklikler yalnızca Lirvelo kütüphanesine kaydedilir; orijinal ses dosyası değiştirilmez.'
      : "Changes are saved to Lirvelo's library only; the original audio file is not modified.";

  // Files Tab & Folder Actions
  String folderTrackCount(int count) => trackCountLabel(count);
  String addedFolderToPlaylist(int count, String name) => isTurkish
      ? '$count şarkı "$name" listesine eklendi'
      : 'Added $count ${count == 1 ? 'track' : 'tracks'} to "$name"';
  String get backToFolders => isTurkish ? 'Klasörlere Dön' : 'Back to Folders';
  String get noFilesFound =>
      isTurkish ? 'Klasör bulunamadı' : 'No folders found';

  // Filters & Queue Actions
  String get minDurationTitle =>
      isTurkish ? 'Kısa Sesleri Gizle' : 'Hide Short Audio';
  String get minDurationOff => isTurkish ? 'Kapalı' : 'Off';
  String secShort(int s) => isTurkish ? '$s sn' : '${s}s';
  String get excludedFoldersTitle =>
      isTurkish ? 'Gizlenen Klasörler' : 'Excluded Folders';
  String get hideFolder => isTurkish ? 'Klasörü Gizle' : 'Hide Folder';
  String get folderHidden => isTurkish ? 'Klasör gizlendi' : 'Folder hidden';
  String get undo => isTurkish ? 'Geri Al' : 'Undo';

  String get playNext => isTurkish ? 'Sıradaki Olarak Çal' : 'Play Next';
  String get addToQueue => isTurkish ? 'Sıraya Ekle' : 'Add to Queue';
  String get addedToQueue => isTurkish ? 'Sıraya eklendi' : 'Added to queue';
  String get playNextAdded =>
      isTurkish ? 'Sıradaki parça olarak ayarlandı' : 'Playing next';
  String selectedCount(int count) =>
      isTurkish ? '$count seçildi' : '$count selected';
  String get selectAll => isTurkish ? 'Tümünü Seç' : 'Select All';
  String get clearSelection => isTurkish ? 'Temizle' : 'Clear';
  String removedTracksFromPlaylist(int count) => isTurkish
      ? '$count şarkı çalma listesinden kaldırıldı'
      : (count == 1
            ? '1 track removed from playlist'
            : '$count tracks removed from playlist');
  String addedTracksToQueue(int count) => isTurkish
      ? '$count şarkı sıraya eklendi'
      : (count == 1
            ? '1 track added to queue'
            : '$count tracks added to queue');

  // Settings Sections

  // Subtitles & Settings UI
  String get alphabetScrollerTitle =>
      isTurkish ? 'Alfabe Çubuğu' : 'Alphabet Bar';
  String get alphabetScrollerSubtitle => isTurkish
      ? 'Listelerin sağ kenarında hızlı A–Z geçişi'
      : 'Quick A–Z jump along track lists';
  String get dynamicGlowSubtitle => isTurkish
      ? 'Kapak görselinden yumuşak arka plan ışığı üret'
      : 'Create ambient glow from cover art';
  String get equalizerSubtitle => isTurkish
      ? 'Frekans bantlarını ve hazır ses profillerini ayarla'
      : 'Adjust frequency bands and sound presets';
  String get equalizerTitle =>
      isTurkish ? '5-Bant Ekolayzer' : '5-Band Equalizer';
  String get disableBuiltInDspTitle =>
      isTurkish ? 'Dahili ses işlemcisini kapat' : 'Disable built-in DSP';
  String get disableBuiltInDspSubtitle => isTurkish
      ? 'Wavelet veya Poweramp EQ gibi harici ekolayzer uygulamalarıyla uyumluluk için dahili EQ ve ses yükseltmeyi kapatır'
      : 'Bypasses built-in EQ and loudness boost for external equalizer apps like Wavelet or Poweramp EQ';
  String get experimentalAudioOffloadTitle => isTurkish
      ? 'Donanım ses boşaltma (Deneysel)'
      : 'Hardware audio offload (Experimental)';
  String get experimentalAudioOffloadSubtitle => isTurkish
      ? 'Ekran kapalıyken pil tasarrufu sağlar. Ekolayzer, ReplayGain veya özel oynatma hızı etkinken otomatik olarak devre dışı kalır.'
      : 'Saves battery during screen-off playback. Automatically bypassed when Equalizer, ReplayGain, or custom playback speed is active.';
  String get eqResetFlat => isTurkish ? 'Düz sıfırla' : 'Reset flat';
  String get eqDspBypassedBanner => isTurkish
      ? 'Harici ekolayzer uyumluluğu için dahili ses işlemcisi kapalı.'
      : 'Built-in DSP is disabled for external equalizer compatibility.';
  String get eqReenableDsp => isTurkish ? 'Etkinleştir' : 'Re-enable';
  String get clearAutoLyricsTitle =>
      isTurkish ? 'Önbelleği Temizle' : 'Clear Lyrics Cache';
  String get clearAutoLyricsDialogTitle => isTurkish
      ? 'Söz Önbelleği Temizlensin mi?'
      : 'Clear Auto-Fetched Lyrics Cache?';
  String get clearAutoLyricsDialogBody => isTurkish
      ? 'Otomatik indirilen şarkı sözleri silinir ve bir sonraki çalmada yeniden aranır. Elle eklediğiniz sözler ve enstrümantal işaretleri korunur.'
      : 'Auto-fetched lyrics are removed and re-fetched on next playback. Manual lyrics and instrumental marks stay untouched.';
  String get clearAutoLyricsConfirm => isTurkish ? 'Temizle' : 'Clear';
  String clearAutoLyricsSuccess(int count) {
    if (count == 0) {
      return isTurkish
          ? 'Temizlenecek önbellek bulunamadı.'
          : 'No cached lyrics to clear.';
    }
    return isTurkish
        ? '$count parçanın söz önbelleği temizlendi.'
        : 'Cleared cache for $count ${count == 1 ? 'track' : 'tracks'}.';
  }

  String foldersExcludedCount(int count) => isTurkish
      ? '$count klasör gizlendi'
      : '$count ${count == 1 ? 'folder' : 'folders'} excluded';
  String get addToFavorites =>
      isTurkish ? 'Favorilere Ekle' : 'Add to Favorites';
  String addedTracksToFavorites(int count) => isTurkish
      ? '$count şarkı Favorilere eklendi'
      : 'Added $count ${count == 1 ? 'track' : 'tracks'} to Favorites';

  String get appearanceModeTitle =>
      isTurkish ? 'Görünüm Modu' : 'Appearance Mode';
  String get modeSystem => isTurkish ? 'Sistem' : 'System';
  String get modeLight => isTurkish ? 'Aydınlık' : 'Light';
  String get modeDark => isTurkish ? 'Karanlık' : 'Dark';

  // Sanzo Wada 10 Curated 4-Color Themes (TR & EN)
  String themeName(String packId) {
    switch (packId) {
      case 'wada_255':
        return 'Kuro & Asagi';
      case 'wada_340':
        return isTurkish ? 'Taisho Avangart' : 'Taisho Avant-Garde';
      case 'wada_303':
        return isTurkish ? 'Showa Stüdyo' : 'Showa Studio';
      case 'wada_288':
        return isTurkish ? 'Kenpou Plak' : 'Kenpou Vinyl';
      case 'wada_331':
        return isTurkish ? 'Kachi Çivit' : 'Kachi Indigo';
      case 'wada_271':
        return isTurkish ? 'Tetsu Yeşim' : 'Tetsu Jade';
      case 'wada_329':
        return isTurkish ? 'Kakitsubata Alacası' : 'Kakitsubata Dusk';
      case 'wada_263':
        return isTurkish ? 'Kuriume Seramik' : 'Kuriume Ceramic';
      case 'wada_348':
        return isTurkish ? 'Haishoku Final' : 'Haishoku Finale';
      case 'wada_343':
        return isTurkish ? 'Shiracha Editoryal' : 'Shiracha Editorial';
      default:
        return 'Kuro & Asagi';
    }
  }

  String themeMood(String packId) {
    switch (packId) {
      case 'wada_255':
        return isTurkish
            ? 'Saf odyofil berraklığı · Kalamin & Pirit'
            : 'Crisp audiophile clarity · Calamine & Pyrite';
      case 'wada_340':
        return isTurkish
            ? '1920’ler Tokyo afiş modernizmi · Deniz Yeşili'
            : '1920s Tokyo poster modernism · Sea Green';
      case 'wada_303':
        return isTurkish
            ? 'Analog mastering konsolu · Şeftali & Napoli'
            : 'Analog mastering console · Peach & Naples';
      case 'wada_288':
        return isTurkish
            ? 'Sıcak caz-kissa plak atmosferi · Kehribar'
            : 'Warm jazz-kissa vinyl sleeve · Amber & Sepia';
      case 'wada_331':
        return isTurkish
            ? 'Gece elektroniği & city-pop · Hint Gülü'
            : 'Nocturnal electronic & city-pop · Indian Lake';
      case 'wada_271':
        return isTurkish
            ? 'Sakin mimari denge · Kobalt Yeşili & Nar'
            : 'Calm architectural balance · Cobalt & Lacquer';
      case 'wada_329':
        return isTurkish
            ? 'Süsen alacakaranlık baskısı · Krem & Lavanta'
            : 'Iris twilight woodblock · Cream & Lavender';
      case 'wada_263':
        return isTurkish
            ? 'Dokunsal taş seramik · Tarçın & Turkuaz'
            : 'Tactile stoneware craft · Cinnamon & Turquoise';
      case 'wada_348':
        return isTurkish
            ? 'Klasik konser salonu · Zeytin & Mürdüm'
            : 'Classical concert hall · Olive Buff & Plum';
      case 'wada_343':
        return isTurkish
            ? 'Washi kâğıdı gündüz okuma · Çivit & Toprak'
            : 'Daylight washi bookbinding · Indigo & Sienna';
      default:
        return '';
    }
  }

  // ===========================================================================
  // 4-Step First-Launch Setup Wizard & Smart Defaults
  // ===========================================================================
  String get onboardingSkip => isTurkish ? 'Atla' : 'Skip';
  String get onboardingBack => isTurkish ? 'Geri' : 'Back';
  String get onboardingContinue => isTurkish ? 'Devam Et' : 'Continue';
  String get onboardingStartListening =>
      isTurkish ? "Lirvelo'ya Başla" : 'Start Listening';
  String get onboardingScanAndStart =>
      isTurkish ? 'Müziğimi Tara ve Başla' : 'Scan My Music & Start';

  // Step 1: Welcome, Language & Appearance
  String get onboardingTagline => isTurkish
      ? 'Sade, çevrimdışı odaklı ve stüdyo kalitesinde yerel müzik çalar.'
      : 'Calm, offline-first, studio-grade local music player.';
  String get onboardingPreviewTrack => 'Midnight Echoes';
  String get onboardingPreviewArtist => 'Lirvelo Studio';

  // Step 2: Music Permission & Smart Library Filter
  String get onboardingStep2Title =>
      isTurkish ? 'Müzik İzni ve Akıllı Filtre' : 'Music Access & Smart Filter';
  String get onboardingStep2Subtitle => isTurkish
      ? 'Yerel müziklerini taramak için izin ver; sesli notları ve zil seslerini gizle.'
      : 'Allow library access and filter out voice notes and ringtones.';
  String get onboardingPermissionGranted =>
      isTurkish ? 'Ses erişim izni verildi' : 'Audio access granted';
  String get onboardingPermissionPrompt => isTurkish
      ? 'Ses dosyalarına erişim izni'
      : 'Local audio files permission';
  String get onboardingGrantPermission =>
      isTurkish ? 'İzin Ver' : 'Grant Permission';
  String get onboardingPermissionBadgeGranted =>
      isTurkish ? 'Verildi' : 'Granted';
  String get onboardingShortAudioTitle =>
      isTurkish ? 'Kısa Sesleri Gizle' : 'Hide Short Audio';
  String get onboardingShortAudioHint => isTurkish
      ? 'WhatsApp sesli notlarını, zil seslerini ve kısa bildirimleri gizler.'
      : 'Hides voice notes, ringtones, and notification clips.';

  // Step 3: Audio, Visuals & Synced Lyrics
  String get onboardingStep3Title =>
      isTurkish ? 'Ses, Görünüm ve Şarkı Sözleri' : 'Audio, Visuals & Lyrics';
  String get onboardingStep3Subtitle => isTurkish
      ? 'Oynatma deneyimini ve senkronize şarkı sözlerini ayarla.'
      : 'Fine-tune playback behavior and time-synced lyrics.';
  String get seekbarLineShort => isTurkish ? 'İnce Çizgi' : 'Line';
  String get autoFetchLyricsTitle =>
      isTurkish ? 'Sözleri Otomatik İndir' : 'Auto-Fetch Synced Lyrics';
  String get autoFetchLyricsSubtitle => isTurkish
      ? 'İsteğe bağlı: yalnızca parça adı ve sanatçıyı HTTPS üzerinden göndererek zaman damgalı sözleri indirir'
      : 'Optional: sends only track title and artist over HTTPS to fetch time-synced lyrics';
  String get romajiTranslitTitle =>
      isTurkish ? 'Romaji / Latin Okunuş' : 'Romaji Transliteration';
  String get romajiTranslitSubtitle => isTurkish
      ? 'Japonca, Korece ve Kiril sözlerin altında Latin okunuşu göster'
      : 'Show Latin reading below Japanese, Korean & Cyrillic lines';

  // Step 4: Ready to Listen
  String get onboardingStep4Title =>
      isTurkish ? 'Dinlemeye Hazırsın' : 'Ready to Listen';
  String get onboardingStep4Subtitle => isTurkish
      ? 'Kurulum özetin hazır. Tüm ayarları istediğin zaman değiştirebilirsin.'
      : 'Your setup summary is ready. Adjust any setting anytime.';
  String get onboardingSummaryTheme =>
      isTurkish ? 'Aktif Tema' : 'Active Theme';
  String get onboardingSummaryFilter =>
      isTurkish ? 'Kısa Ses Filtresi' : 'Short-Audio Filter';
  String get onboardingSummarySeekbar =>
      isTurkish ? 'İlerleme Çubuğu' : 'Progress Bar';
  String get onboardingSummaryAudio =>
      isTurkish ? 'Ses Motoru' : 'Audio Engine';
  String get onboardingSummaryLyrics =>
      isTurkish ? 'Şarkı Sözleri ve Romaji' : 'Lyrics & Romaji';
  String get statusEnabled => isTurkish ? 'Açık' : 'On';
  String get statusDisabled => isTurkish ? 'Kapalı' : 'Off';

  String themeModeLabel(String modeName) {
    switch (modeName) {
      case 'light':
        return modeLight;
      case 'dark':
        return modeDark;
      default:
        return modeSystem;
    }
  }

  // Settings General / Setup Convenience Actions
  String get rerunSetupWizardTitle =>
      isTurkish ? 'Kurulum Sihirbazını Aç' : 'Re-run Setup Wizard';
  String get rerunSetupWizardSubtitle => isTurkish
      ? 'Dil, tema, filtre ve söz ayarlarını adım adım düzenle'
      : 'Walk through language, theme, filter, and lyrics setup';
  String get resetDefaultsTitle =>
      isTurkish ? 'Varsayılanlara Sıfırla' : 'Reset to Recommended Defaults';
  String get resetDefaultsSubtitle => isTurkish
      ? 'Listeleri ve sözleri silmeden önerilen ayarlara dön'
      : 'Restore defaults without deleting playlists or cached lyrics';
  String get resetDefaultsDialogTitle => isTurkish
      ? 'Varsayılan Ayarlara Dönülsün mü?'
      : 'Reset to Recommended Defaults?';
  String get resetDefaultsDialogBody => isTurkish
      ? 'Tema, görünüm, kısa ses filtresi (30 sn), ses dengeleme ve söz tercihleri sıfırlanır. Çalma listeleriniz ve indirilen sözler korunur.'
      : 'Theme, layout, short-audio filter (30s), ReplayGain, and lyrics preferences reset to defaults. Playlists and cached lyrics are preserved.';
  String get resetDefaultsConfirm => isTurkish ? 'Sıfırla' : 'Reset';
  String get resetDefaultsSuccess => isTurkish
      ? 'Önerilen varsayılan ayarlar yüklendi.'
      : 'Recommended defaults restored.';

  // ===========================================================================
  // v1.1.0 Additions: Universal Add to Playlist, Sorting, Auto-Continue, Jumps
  // ===========================================================================
  String get newPlaylistInlineAction =>
      isTurkish ? '+ Yeni Çalma Listesi' : '+ New Playlist';
  String get alreadyInPlaylistBadge => isTurkish ? 'Listede' : 'Added';
  String trackAlreadyInPlaylist(String name) =>
      isTurkish ? '"$name" listesinde zaten var' : 'Already in "$name"';
  String addedSingleToPlaylist(String name) =>
      isTurkish ? '"$name" listesine eklendi' : 'Added to "$name"';
  String addedTracksToPlaylist(int count, String name) => isTurkish
      ? '$count şarkı "$name" listesine eklendi'
      : 'Added $count ${count == 1 ? 'track' : 'tracks'} to "$name"';
  String playlistCreatedAndAdded(String name, int count) => isTurkish
      ? '"$name" oluşturuldu · ${trackCountLabel(count)}'
      : 'Created "$name" · ${trackCountLabel(count)}';

  // Playlist Sorting
  String get sortLabel => isTurkish ? 'Sıralama' : 'Sort';
  String get sortNameAsc => isTurkish ? 'Ad (A–Z)' : 'Name (A–Z)';
  String get sortNameDesc => isTurkish ? 'Ad (Z–A)' : 'Name (Z–A)';
  String get sortLibraryRecentlyAdded =>
      isTurkish ? 'Son Eklenenler' : 'Recently Added';
  String get sortLibraryYear => isTurkish ? 'Yıl (En Yeni)' : 'Year (Newest)';
  String get sortTrackCount => isTurkish ? 'Parça Sayısı' : 'Track Count';
  String get sortAlbumCount => isTurkish ? 'Albüm Sayısı' : 'Album Count';
  String get sortCustom => isTurkish ? 'Özel Sıralama' : 'Custom Order';
  String get sortTitleAsc => isTurkish ? 'Başlık (A–Z)' : 'Title (A–Z)';
  String get sortTitleDesc => isTurkish ? 'Başlık (Z–A)' : 'Title (Z–A)';
  String get sortArtistAsc => isTurkish ? 'Sanatçı (A–Z)' : 'Artist (A–Z)';
  String get sortDateNewest =>
      isTurkish ? 'Eklenme Tarihi (En Yeni)' : 'Date Added (Newest)';
  String get sortDateOldest =>
      isTurkish ? 'Eklenme Tarihi (En Eski)' : 'Date Added (Oldest)';
  String get sortDurationShortest =>
      isTurkish ? 'Süre (En Kısa)' : 'Duration (Shortest)';
  String get sortDurationLongest =>
      isTurkish ? 'Süre (En Uzun)' : 'Duration (Longest)';

  String formatTotalDuration(int totalMs) {
    if (totalMs <= 0) return '';
    final totalMinutes = totalMs ~/ 60000;
    final hours = totalMinutes ~/ 60;
    final mins = totalMinutes % 60;
    if (hours > 0) {
      return isTurkish ? '${hours}sa ${mins}dk' : '${hours}h ${mins}m';
    }
    if (totalMinutes > 0) {
      return isTurkish ? '$totalMinutes dk' : '$totalMinutes min';
    }
    final secs = (totalMs / 1000).round();
    return isTurkish ? '$secs sn' : '${secs}s';
  }

  // Queue-End Auto-Continue
  String get autoContinueTitle =>
      isTurkish ? 'Sıra Bitince Devam Et' : 'Auto-Continue Queue';
  String get autoContinueSubtitle => isTurkish
      ? 'Sıra bitince kütüphaneden karışık çalmaya devam et'
      : 'Keep playing shuffled tracks when the queue ends';

  // Quick Jump to Album / Artist
  String get goToAlbum => isTurkish ? 'Albüme Git' : 'Go to Album';
  String get goToArtist => isTurkish ? 'Sanatçıya Git' : 'Go to Artist';
  String get backToAlbums => isTurkish ? 'Albümlere Dön' : 'Back to Albums';
  String get backToArtists => isTurkish ? 'Sanatçılara Dön' : 'Back to Artists';

  // Settings & Dialogs (Zero Hardcoded UI Copy)
  String get eqPresetsLabel => isTurkish ? 'Önayarlar' : 'Presets';
  String get eqPresetFlat => isTurkish ? 'Düz' : 'Flat';
  String get eqPresetBassBoost => isTurkish ? 'Bas Güçlendirme' : 'Bass Boost';
  String get eqPresetVocal => isTurkish ? 'Vokal' : 'Vocal';
  String get eqPresetRock => 'Rock';
  String get eqPresetElectronic => isTurkish ? 'Elektronik' : 'Electronic';
  String get eqPresetCustom => isTurkish ? 'Özel' : 'Custom';
  String eqPresetLabel(String presetId) {
    switch (presetId) {
      case 'flat':
      case 'Flat':
        return eqPresetFlat;
      case 'bass_boost':
      case 'Bass Boost':
        return eqPresetBassBoost;
      case 'vocal':
      case 'Vocal':
        return eqPresetVocal;
      case 'rock':
      case 'Rock':
        return eqPresetRock;
      case 'electronic':
      case 'Electronic':
        return eqPresetElectronic;
      case 'custom':
      case 'Custom':
        return eqPresetCustom;
      default:
        return eqPresetCustom;
    }
  }

  String get coverCacheCleared =>
      isTurkish ? 'Kapak önbelleği temizlendi' : 'Cover cache cleared';
  String get noBackupFound =>
      isTurkish ? 'Yedek dosyası bulunamadı' : 'No backup file found';
  String get alphabetScrollerFastTitle =>
      isTurkish ? 'A–Z Harf Çubuğu' : 'A–Z Index Bar';
  String get alphabetScrollerFastSubtitle => isTurkish
      ? 'Şarkı listesinin sağ kenarında hızlı harf geçişi'
      : 'Quick letter jump along the right edge of tracks';
  String get densityOptionCompact => isTurkish ? 'Kompakt' : 'Compact';
  String get densityOptionNormal => 'Normal';
  String get densityOptionComfortable => isTurkish ? 'Rahat' : 'Comfortable';
  String get textScaleTitle => isTurkish ? 'Yazı Boyutu' : 'Text Size';
  String get sizeSmall => isTurkish ? 'Küçük' : 'Small';
  String get sizeMedium => isTurkish ? 'Orta' : 'Medium';
  String get sizeLarge => isTurkish ? 'Büyük' : 'Large';
  String get cornerStyleTitle => isTurkish ? 'Köşe Stili' : 'Corner Style';
  String get cornerStyleSharp => isTurkish ? 'Keskin' : 'Sharp';
  String get cornerStyleSoft => isTurkish ? 'Yumuşak' : 'Soft';
  String get cornerStyleRounded => isTurkish ? 'Yuvarlak' : 'Rounded';
  String get nowPlayingBgTitle =>
      isTurkish ? 'Şimdi Çalıyor Arka Planı' : 'Now Playing Backdrop';
  String get nowPlayingBgSubtle => isTurkish ? 'Hafif Işık' : 'Subtle Glow';
  String get nowPlayingBgRich => isTurkish ? 'Derin Işık' : 'Rich Glow';
  String get formatBadgesTitle =>
      isTurkish ? 'Ses Formatı Rozetleri' : 'Audio Format Badges';
  String get formatBadgesSubtitle => isTurkish
      ? 'Listelerde FLAC, MP3 ve OPUS etiketlerini göster'
      : 'Show FLAC, MP3, and OPUS tags on track rows';
  String get startupTabTitle => isTurkish ? 'Başlangıç Sekmesi' : 'Startup Tab';
  String get languageLabel => isTurkish ? 'Dil' : 'Language';
  String get pauseOnDisconnectTitle => isTurkish
      ? 'Kulaklık Çıkarılınca Duraklat'
      : 'Pause on Headphone Disconnect';
  String get pauseOnDisconnectSubtitle => isTurkish
      ? 'Kulaklık veya Bluetooth bağlantısı kesildiğinde durdur'
      : 'Pause automatically when wired or Bluetooth audio disconnects';
  String get interruptionBehaviorTitle =>
      isTurkish ? 'Ses Kesintisi' : 'Audio Interruptions';
  String get interruptionDuck => isTurkish ? 'Sesi Kıs' : 'Duck Volume';
  String get interruptionPause => isTurkish ? 'Duraklat' : 'Pause';
  String get seekSkipIntervalTitle =>
      isTurkish ? 'Atlama Süresi' : 'Skip Interval';
  String get defaultPlaybackSpeedTitle =>
      isTurkish ? 'Oynatma Hızı' : 'Playback Speed';
  String minsChipShort(int mins) => isTurkish ? '$mins dk' : '${mins}m';
  String get sectionLibraryScanHeader =>
      isTurkish ? 'Kütüphane ve Tarama' : 'Library & Scanning';
  String get autoScanStartupTitle =>
      isTurkish ? 'Açılışta Hızlı Tarama' : 'Auto-Scan on Launch';
  String get excludedFoldersSubtitleHint => isTurkish
      ? 'Sesli not veya bildirim klasörlerini gizle'
      : 'Hide folders like voice notes or notifications';
  String get scanLibraryTitle =>
      isTurkish ? 'Kütüphaneyi Tara' : 'Scan Library';
  String get quickScanButton => isTurkish ? 'Tara' : 'Scan';
  String get lyricsFontSizeTitle => isTurkish ? 'Söz Boyutu' : 'Lyrics Size';
  String get lyricsAlignmentTitle => isTurkish ? 'Hizalama' : 'Alignment';
  String get alignLeft => isTurkish ? 'Sol' : 'Left';
  String get alignCenter => isTurkish ? 'Orta' : 'Center';
  String get lyricsAutoScrollTitle =>
      isTurkish ? 'Otomatik Kaydırma' : 'Auto-Scroll';
  String get lyricsReturnToActive =>
      isTurkish ? 'Aktif satıra dön' : 'Return to active line';
  String get downloadAllLyricsTitle =>
      isTurkish ? 'Tüm Sözleri İndir' : 'Download All Lyrics';
  String get coverCacheDbTitle =>
      isTurkish ? 'Önbellek ve Veritabanı' : 'Cache & Database';
  String get calculatingLabel =>
      isTurkish ? 'Hesaplanıyor...' : 'Calculating...';
  String storageSummaryLine(
    String coversSize,
    String filesCount,
    String dbSize,
  ) => isTurkish
      ? 'Kapaklar: $coversSize ($filesCount) · DB: $dbSize'
      : 'Covers: $coversSize ($filesCount) · DB: $dbSize';
  String get clearCoverCacheButton =>
      isTurkish ? 'Kapak Önbelleğini Temizle' : 'Clear Cover Cache';
  String get exportBackupSubtitle => isTurkish
      ? 'Çalma listelerini ve tercihleri JSON olarak kaydet'
      : 'Save playlists and preferences as JSON';
  String get importBackupSubtitle => isTurkish
      ? 'Son JSON yedeğinden listeleri ve tercihleri yükle'
      : 'Restore playlists and preferences from JSON';
  String get hideDuplicatesTitle =>
      isTurkish ? 'Aynı Parçaları Gizle' : 'Hide Duplicate Tracks';
  String get hideDuplicatesSubtitle => isTurkish
      ? 'Yalnızca en yüksek kaliteli kopyayı göster'
      : 'Show only the highest-quality copy';
  String hiddenDuplicatesCount(int count) => isTurkish
      ? '$count yinelenen kopya gizlendi'
      : '$count duplicate ${count == 1 ? 'copy' : 'copies'} hidden';
  String hiddenDuplicatesShort(int count) => isTurkish
      ? '$count yinelenen kayıt'
      : '$count ${count == 1 ? 'duplicate' : 'duplicates'}';

  String get settingsSectionMusic => isTurkish ? 'MÜZİK' : 'MUSIC';
  String get settingsSectionApp => isTurkish ? 'UYGULAMA' : 'APP';
  String get settingsOnlineAccessSummary => isTurkish
      ? 'Şarkı sözleri, kapaklar ve listeler'
      : 'Lyrics, cover art & playlists';
  String get settingsBackupShortSummary =>
      isTurkish ? 'JSON yedekleri ve önbellek' : 'JSON backups & cache';
  String get settingsAboutTrailing => 'v$lirveloVersion · GPL-3.0';

  String get settingsCategoryAppearance =>
      isTurkish ? 'Görünüm ve Tema' : 'Appearance & Themes';
  String get settingsCategoryAudio =>
      isTurkish ? 'Ses ve Oynatma' : 'Audio & Playback';
  String get settingsCategoryLyrics => isTurkish ? 'Şarkı Sözleri' : 'Lyrics';
  String get settingsCategoryLibrary =>
      isTurkish ? 'Kütüphane ve Tarama' : 'Library & Scanning';
  String get settingsCategoryBackup =>
      isTurkish ? 'Yedekleme ve Kurulum' : 'Backup & Setup';
  String get settingsCategoryAbout => isTurkish ? 'Hakkında' : 'About';
  String get settingsBackupSummary => isTurkish
      ? 'JSON yedekleme, önbellek ve kurulum'
      : 'JSON backup, cache & setup';
  String get settingsAboutSummary => 'Lirvelo v$lirveloVersion · GPL-3.0';
  String get settingsNoMatches =>
      isTurkish ? 'Eşleşen ayar bulunamadı' : 'No matching settings';
  String get settingsSearchResultsHeader =>
      isTurkish ? 'Arama Sonuçları' : 'Search Results';
  String get settingsGroupDisplay => isTurkish ? 'Görünüm' : 'Display';
  String get settingsGroupInterface => isTurkish ? 'Arayüz' : 'Interface';
  String get settingsGroupReplayGain =>
      isTurkish ? 'Ses Dengeleme' : 'ReplayGain';
  String get settingsGroupPlayback => isTurkish ? 'Oynatma' : 'Playback';
  String get settingsGroupLyricsDisplay => isTurkish ? 'Görünüm' : 'Display';
  String get settingsGroupLyricsSources =>
      isTurkish ? 'Otomatik ve Çevrimdışı' : 'Auto-Fetch & Offline';
  String get settingsGroupLibraryFilters =>
      isTurkish ? 'Kütüphane Filtreleri' : 'Library Filters';
  String get settingsGroupStorage =>
      isTurkish ? 'Depolama ve Yedekleme' : 'Storage & Backup';
  String get settingsGroupSetup =>
      isTurkish ? 'Kurulum ve Sıfırlama' : 'Setup & Reset';
  String get aboutVersion =>
      isTurkish ? 'Sürüm $lirveloVersion' : 'Version $lirveloVersion';
  String get aboutDescription => isTurkish
      ? 'Çevrimdışı odaklı, sade ve stüdyo kalitesinde yerel müzik çalar.'
      : 'Minimalist, offline-first audiophile local music player.';
  String get aboutLicenseLabel =>
      isTurkish ? 'Lisans: GNU GPL-3.0' : 'License: GNU GPL-3.0';
  String get aboutOpenSourceBody => isTurkish
      ? 'Flutter ve Rust ile geliştirilmiş özgür ve açık kaynaklı yazılım. Sanzo Wada (1933–34) renk paletlerinden ilham alır.'
      : 'Free and open-source software built with Flutter & Rust, inspired by Sanzo Wada (1933–34) color plates.';

  String get reduceMotionTitle =>
      isTurkish ? 'Düşük Güç Modu' : 'Reduce Motion';
  String get reduceMotionSubtitle => isTurkish
      ? 'Eski cihazlar ve pil ömrü için geçiş ve animasyonları azalt'
      : 'Disable cover glow, marquee, and heavy transitions to save battery';

  String get animationSpeedTitle =>
      isTurkish ? 'Animasyon hızı' : 'Animation speed';
  String get animationSpeedFast => isTurkish ? 'Hızlı' : 'Fast';
  String get animationSpeedRelaxed => isTurkish ? 'Akıcı' : 'Relaxed';

  String get dynamicCoverThemeTitle =>
      isTurkish ? 'Müziğe göre dinamik tema' : 'Dynamic theme from artwork';
  String get onboardingDynamicCoverTheme =>
      isTurkish ? 'Dinamik Kapak Teması' : 'Dynamic Cover Theme';
  String get dynamicCoverThemeSubtitle => isTurkish
      ? 'Uygulama ve widget renklerini çalan albüm kapağına göre uyumlu şekilde uyarlar'
      : 'Harmoniously adapts app and widget colors to the currently playing album cover';

  String get moreMenuGroupLibrary =>
      isTurkish ? 'Kütüphane ve Sıra' : 'Library & Queue';
  String get moreMenuGroupAudio => isTurkish ? 'Ses' : 'Audio';
  String get moreMenuGroupTrack => isTurkish ? 'Parça' : 'Track';
  String get aboutReportIssue =>
      isTurkish ? 'Sorun Bildir / Geri Bildirim' : 'Report a Bug / Feedback';
  String get aboutGithubRepo =>
      isTurkish ? 'GitHub Deposu' : 'GitHub Repository';
  String get openLinkFailed =>
      isTurkish ? 'Bağlantı açılamadı' : 'Could not open link';
  String get copyLinkAction => isTurkish ? 'Bağlantıyı Kopyala' : 'Copy Link';
  String get linkCopied => isTurkish ? 'Bağlantı kopyalandı' : 'Link copied';
  String lyricsRomajiCycleTooltip(String modeLabel) =>
      isTurkish ? 'Okunuş: $modeLabel' : 'Transliteration: $modeLabel';
  String get onboardingSupportFootnote => isTurkish
      ? 'Lirvelo tamamen ücretsiz ve reklamsız. Geliştirmeyi desteklemek istersen bir kahve ısmarlayabilirsin'
      : 'Lirvelo is completely free and ad-free. If you\'d like to support development, you can buy me a coffee';
  String get onboardingSupportButton => isTurkish ? 'Destek Ol' : 'Support';
  String get aboutSupportHeader =>
      isTurkish ? 'Geliştirmeye Destek Ol' : 'Support Development';
  String get aboutSupportSubtitle => isTurkish
      ? 'Lirvelo tamamen ücretsiz ve açık kaynaktır. İsteğe bağlı destek için:'
      : 'Lirvelo is free and open-source. Optional support:';
  String get aboutGithubSponsors => 'GitHub Sponsors';
  String get aboutBuyMeACoffee => 'Buy Me a Coffee';

  String get viewAsGrid => isTurkish ? 'Izgara görünümü' : 'Grid view';
  String get viewAsList => isTurkish ? 'Liste görünümü' : 'List view';
  String get renamePlaylistTitle =>
      isTurkish ? 'Çalma Listesini Yeniden Adlandır' : 'Rename Playlist';
  String get playlistRenamed =>
      isTurkish ? 'Çalma listesi yeniden adlandırıldı' : 'Playlist renamed';
  String playlistExported(String fileName) =>
      isTurkish ? 'Dışa aktarıldı: $fileName' : 'Exported: $fileName';
  String get emptyPlaylistHint => isTurkish
      ? 'Bu çalma listesinde henüz şarkı yok'
      : 'No tracks in this playlist yet';
  String get addTracksToPlaylistAction =>
      isTurkish ? 'Şarkı Ekle' : 'Add Tracks';
  String get playShort => isTurkish ? 'Oynat' : 'Play';

  String get excludeFolderDialogTitle =>
      isTurkish ? 'Klasör Gizle' : 'Exclude Folder';
  String get addAction => isTurkish ? 'Ekle' : 'Add';
  String errorMessageLabel(Object err) =>
      isTurkish ? 'Hata: $err' : 'Error: $err';

  String get pureBlackTitle =>
      isTurkish ? 'AMOLED Saf Siyah' : 'AMOLED Pure Black';
  String get pureBlackSubtitle => isTurkish
      ? 'OLED ekranlar için karanlık modda gerçek #000000 siyah arka plan kullan'
      : 'Use true #000000 black backgrounds in dark mode for OLED screens';
  String get infoChannels => isTurkish ? 'Kanallar' : 'Channels';
  String get infoFileSize => isTurkish ? 'Dosya Boyutu' : 'File Size';
  String get infoReplayGainAlbum =>
      isTurkish ? 'ReplayGain (Albüm)' : 'ReplayGain (Album)';
  String get infoReplayGainPeak =>
      isTurkish ? 'ReplayGain Tepe' : 'ReplayGain Peak';
  String get copyPathTooltip => isTurkish ? 'Yolu kopyala' : 'Copy path';
  String get pathCopied =>
      isTurkish ? 'Dosya yolu kopyalandı' : 'File path copied';

  String get replayGainActiveTrackLabel =>
      isTurkish ? 'Etkin Parça Kazancı' : 'Active Track Gain';
  String get replayGainTagLabel => isTurkish ? 'Etiket' : 'Tag';
  String get replayGainNoTag => isTurkish ? 'Etiket yok' : 'No tag';
  String get replayGainEffectiveLabel => isTurkish ? 'Uygulanan' : 'Effective';

  // --- Desktop (Windows) UI Strings ---
  String get desktopWelcomeTitle =>
      isTurkish ? 'Müziğin,\nburada.' : 'Your music.\nYour space.';
  String get desktopWelcomeSubtitle => isTurkish
      ? 'Müzik klasörlerini ekle; Lirvelo parçalarını, albümlerini ve sözleri bilgisayarında düzenlesin.'
      : 'Add your music folders so Lirvelo can organize your tracks, albums, and lyrics locally on this computer.';
  String get desktopAddFolder => isTurkish ? 'Klasör ekle' : 'Add folder';
  String get desktopChooseMusicFolder =>
      isTurkish ? 'Müzik klasörü seç' : 'Choose music folder';
  String get desktopAddMusicLater =>
      isTurkish ? 'Daha sonra ekle' : 'Add music later';
  String get desktopStartListening =>
      isTurkish ? 'Dinlemeye başla' : 'Start listening';
  String get desktopAddedFolders =>
      isTurkish ? 'Seçili müzik klasörleri' : 'Selected music folders';
  String get desktopDropFoldersHint => isTurkish
      ? 'Klasörleri buraya sürükleyip bırakabilirsin'
      : 'You can also drag and drop folders here';
  String get desktopThemeQuickPick =>
      isTurkish ? 'Görünüm ve tema' : 'Appearance & theme';
  String get desktopSwitchToOtherLanguage => isTurkish ? 'English' : 'Türkçe';
  String get desktopScanningLabel => isTurkish ? 'Taranıyor…' : 'Scanning…';
  String get desktopNavCollection => isTurkish ? 'ARŞİV' : 'COLLECTION';
  String get desktopNavTracks => isTurkish ? 'Parçalar' : 'Tracks';
  String get desktopNavAlbums => isTurkish ? 'Albümler' : 'Albums';
  String get desktopNavArtists => isTurkish ? 'Sanatçılar' : 'Artists';
  String get desktopNavFolders => isTurkish ? 'Klasörler' : 'Folders';
  String get desktopNavLibraryTools =>
      isTurkish ? 'Arşiv sağlığı' : 'Library health';
  String get desktopSearchHint => isTurkish
      ? 'Parça, sanatçı veya albüm ara'
      : 'Search tracks, artists, or albums';
  String get desktopSearchShortcutHint => 'Ctrl+F';
  String get desktopRescan => isTurkish ? 'Yeniden tara' : 'Rescan';
  String get desktopPlayAll => isTurkish ? 'Oynat' : 'Play';
  String get desktopShuffleAll => isTurkish ? 'Karışık çal' : 'Shuffle';
  String get desktopBuildLibraryTitle =>
      isTurkish ? 'Arşivin henüz boş' : 'Build your library';
  String get desktopBuildLibrarySubtitle => isTurkish
      ? 'Bir müzik klasörü sürükleyip bırak veya bilgisayarından seç.'
      : 'Drop a music folder here or choose one on your computer.';
  String get desktopEmptyFiltered => isTurkish
      ? 'Filtrelerle eşleşen parça yok'
      : 'No tracks match your filters';
  String get desktopEmptySearch =>
      isTurkish ? 'Sonuç bulunamadı' : 'No results found';
  String desktopSelectedCount(int count) =>
      isTurkish ? '$count seçildi' : '$count selected';
  String get desktopPlaySelected =>
      isTurkish ? 'Seçilenleri çal' : 'Play selected';
  String get desktopColTitle => isTurkish ? 'Parça' : 'Title';
  String get desktopColArtist => isTurkish ? 'Sanatçı' : 'Artist';
  String get desktopColAlbum => isTurkish ? 'Albüm' : 'Album';
  String get desktopColFormat => isTurkish ? 'Biçim' : 'Format';
  String get desktopColDuration => isTurkish ? 'Süre' : 'Time';
  String get desktopRevealInExplorer =>
      isTurkish ? 'Dosya Gezgini\'nde göster' : 'Reveal in Explorer';
  String get desktopNothingPlaying =>
      isTurkish ? 'Parça seçilmedi' : 'Nothing playing';
  String get desktopQueueTitle => isTurkish ? 'Çalma sırası' : 'Queue';
  String get desktopQueueEmpty =>
      isTurkish ? 'Sıra boş' : 'Your queue is empty';
  String get desktopClearQueue => isTurkish ? 'Sırayı temizle' : 'Clear queue';
  String get desktopLyricsTab => isTurkish ? 'Şarkı sözleri' : 'Lyrics';
  String get desktopNowPlayingTooltip =>
      isTurkish ? 'Şimdi çalıyor' : 'Now playing';
  String get desktopVolumeTooltip => isTurkish ? 'Ses' : 'Volume';
  String get desktopMuteTooltip => isTurkish ? 'Sessiz' : 'Mute';
  String get desktopManagedFoldersTitle =>
      isTurkish ? 'Müzik klasörleri' : 'Music folders';
  String get desktopManagedFoldersSubtitle => isTurkish
      ? 'Lirvelo bu klasörlerdeki müzik dosyalarını otomatik izler.'
      : 'Lirvelo watches and scans local music files in these folders.';
  String get desktopNoFoldersAdded =>
      isTurkish ? 'Henüz klasör eklenmedi.' : 'No folders added yet.';
  String get desktopRemoveFolder =>
      isTurkish ? 'Klasörü kaldır' : 'Remove folder';
  String get desktopFolderAddedToast =>
      isTurkish ? 'Müzik klasörü eklendi' : 'Music folder added';
  String get desktopFolderRemovedToast =>
      isTurkish ? 'Klasör kaldırıldı' : 'Folder removed';
  String get desktopSettingsCategoryDesktop =>
      isTurkish ? 'Masaüstü' : 'Desktop';
  String get desktopMinimizeToTrayTitle => isTurkish
      ? 'Pencere kapatıldığında sistem tepsisine küçült'
      : 'Minimize to system tray on close';
  String get desktopMinimizeToTraySubtitle => isTurkish
      ? 'Açıkken X düğmesi uygulamayı kapatmaz, bildirim alanına küçültür.'
      : 'When enabled, the close button hides Lirvelo in the notification area instead of exiting.';
  String get desktopShortcutsTitle =>
      isTurkish ? 'Klavye kısayolları' : 'Keyboard shortcuts';
  String get desktopShortcutPlayPause =>
      isTurkish ? 'Oynat / Duraklat' : 'Play / Pause';
  String get desktopShortcutSearch =>
      isTurkish ? 'Arşivde ara' : 'Focus search';
  String get desktopShortcutPrevNext =>
      isTurkish ? 'Önceki / Sonraki parça' : 'Previous / Next track';
  String get desktopShortcutSeek =>
      isTurkish ? 'İleri / Geri sar' : 'Seek forward / backward';
  String get desktopShortcutVolume =>
      isTurkish ? 'Ses seviyesi' : 'Adjust volume';
  String get desktopShortcutMute =>
      isTurkish ? 'Sesi kapat / aç' : 'Toggle mute';
  String get desktopShortcutQueue =>
      isTurkish ? 'Çalma sırası paneli' : 'Toggle queue panel';
  String get desktopShortcutLyrics =>
      isTurkish ? 'Şarkı sözleri paneli' : 'Toggle lyrics panel';
  String get desktopShortcutFullscreen =>
      isTurkish ? 'Tam ekran' : 'Toggle fullscreen';
  String get desktopShortcutEscape =>
      isTurkish ? 'Tam ekran veya paneli kapat' : 'Close overlay / Now Playing';
  String get desktopFavoritesFilter => isTurkish ? 'Favoriler' : 'Favorites';
  String get desktopMyPlaylists => isTurkish ? 'Listelerim' : 'My playlists';
  String get desktopEmptyPlaylistsHint => isTurkish
      ? 'Yeni bir çalma listesi oluştur veya dosyadan içe aktar.'
      : 'Create a playlist or import one from your computer.';
  String get desktopBackToCollection => isTurkish ? 'Geri' : 'Back';
  String get desktopCloseLabel => isTurkish ? 'Kapat' : 'Close';
  String get favoriteChangeFailed => isTurkish
      ? 'Favoriler güncellenemedi. Tekrar deneyin.'
      : 'Could not update favorites. Try again.';
  String get desktopFavoriteAdd =>
      isTurkish ? 'Favorilere ekle' : 'Add to favorites';
  String get desktopFavoriteRemove =>
      isTurkish ? 'Favorilerden çıkar' : 'Remove from favorites';
  String get desktopEditTags => isTurkish ? 'Etiketleri düzenle' : 'Edit tags';
  String get desktopShuffleAction => isTurkish ? 'Karıştır' : 'Shuffle';
  String get desktopPreviousAction => isTurkish ? 'Önceki' : 'Previous';
  String get desktopNextAction => isTurkish ? 'Sonraki' : 'Next';
  String get desktopRepeatAction => isTurkish ? 'Tekrarla' : 'Repeat';
  String get desktopSearchLyricsAction =>
      isTurkish ? 'Şarkı sözü ara' : 'Search lyrics';
  String get desktopRemoveFromQueue =>
      isTurkish ? 'Sıradan çıkar' : 'Remove from queue';
  String get desktopLanguageLabel => isTurkish ? 'Dil' : 'Language';
  String get desktopGridViewTooltip =>
      isTurkish ? 'Izgara görünümü' : 'Grid view';
  String get desktopListViewTooltip =>
      isTurkish ? 'Liste görünümü' : 'List view';
  String get desktopSortLabel => isTurkish ? 'Sırala' : 'Sort';
  String get desktopColumnsLabel => isTurkish ? 'Sütunlar' : 'Columns';
  String get desktopColBitrate => isTurkish ? 'Bit hızı' : 'Bitrate';
  String get desktopColYear => isTurkish ? 'Yıl' : 'Year';
  String get desktopColFolder => isTurkish ? 'Klasör' : 'Folder';
  String get desktopAddFilterLabel => isTurkish ? 'Filtre ekle' : 'Add filter';
  String get desktopLosslessFilter =>
      isTurkish ? 'Kayıpsız (Lossless)' : 'Lossless';
  String get desktopClearFilters => isTurkish ? 'Temizle' : 'Clear';
  String desktopFormatFilterLabel(String format) =>
      isTurkish ? 'Biçim: $format' : 'Format: $format';
  String desktopFolderFilterLabel(String folder) =>
      isTurkish ? 'Klasör: $folder' : 'Folder: $folder';
  String get desktopCreatePlaylistFromFolder =>
      isTurkish ? 'Klasörden liste oluştur' : 'Create playlist from folder';
  String get desktopAddAllToFavorites =>
      isTurkish ? 'Tümünü favorilere ekle' : 'Add all to favorites';
  String get desktopSelectAll => isTurkish ? 'Tümünü seç' : 'Select all';
  String get desktopDeselectAll => isTurkish ? 'Seçimi kaldır' : 'Deselect all';
  String get desktopSaveQueueAsPlaylist =>
      isTurkish ? 'Sırayı liste olarak kaydet' : 'Save queue as playlist';
  String get desktopResizeResetTooltip => isTurkish
      ? 'Boyutlandırmak için sürükle (sıfırlamak için çift tıkla)'
      : 'Drag to resize (double-click to reset)';
  String get desktopStepLabel => isTurkish ? 'Adım' : 'Step';
  String get desktopNextStep => isTurkish ? 'Devam' : 'Continue';
  String get desktopPrevStep => isTurkish ? 'Geri' : 'Back';
  String get desktopSkipSetup => isTurkish ? 'Atla' : 'Skip';
  String get desktopSetupStep1Title =>
      isTurkish ? 'Görünümünü seç' : 'Choose your look';
  String get desktopSetupStep2Title =>
      isTurkish ? 'Müzik klasörlerin' : 'Your music folders';
  String get desktopSetupStep3Title =>
      isTurkish ? 'Ses ve şarkı sözleri' : 'Audio & lyrics';
  String get desktopSetupStep4Title =>
      isTurkish ? 'Her şey hazır' : 'You’re all set';
  String get desktopHideDuplicatesTitle =>
      isTurkish ? 'Yinelenen parçaları gizle' : 'Hide duplicate tracks';
  String get desktopSettingsCategoryAppearanceShort =>
      isTurkish ? 'Görünüm' : 'Appearance';
  String get desktopSettingsCategoryAudioShort => isTurkish ? 'Ses' : 'Audio';
  String get desktopSettingsCategoryLibraryShort =>
      isTurkish ? 'Kütüphane' : 'Library';
  String get desktopSettingsCategoryLyricsShort =>
      isTurkish ? 'Şarkı Sözleri' : 'Lyrics';
  String get desktopSettingsCategoryBackupShort =>
      isTurkish ? 'Yedekleme' : 'Backup';
  String get desktopResetSetupWizard =>
      isTurkish ? 'Kurulum sihirbazını yeniden başlat' : 'Restart setup wizard';
  String get desktopSidebarPlaylists =>
      isTurkish ? 'ÇALMA LİSTELERİ' : 'PLAYLISTS';
  String get desktopTabNowPlaying => isTurkish ? 'Şimdi' : 'Now';
  String get desktopUpNextPreview => isTurkish ? 'Sıradaki' : 'Up next';
  String get desktopLyricsPreview => isTurkish ? 'Şarkı sözleri' : 'Lyrics';
  String get desktopSeeAllQueue => isTurkish ? 'Tümünü gör' : 'See all';
  String get desktopViewLyrics => isTurkish ? 'Sözleri aç' : 'Open lyrics';
  String get desktopCollapsePanel => isTurkish ? 'Daralt' : 'Collapse';
  String get desktopPlayerLabel => isTurkish ? 'ŞİMDİ ÇALIYOR' : 'NOW PLAYING';
  String get desktopPlayingPanel => isTurkish ? 'Şimdi çalan' : 'Now playing';
  String get desktopOpenPlayingPanel =>
      isTurkish ? 'Şimdi çalan panelini aç' : 'Show now playing panel';
  String get desktopHidePlayingPanel =>
      isTurkish ? 'Şimdi çalan panelini gizle' : 'Hide now playing panel';
  String get desktopExpandPanel => isTurkish ? 'Genişlet' : 'Expand';
  String get desktopNoLyricsYet =>
      isTurkish ? 'Şarkı sözü bulunamadı' : 'No lyrics available';
  String get desktopPlaybackSection => isTurkish ? 'Oynatma' : 'Playback';
  String get desktopThemeAndVisualsSection =>
      isTurkish ? 'Tema ve Görünüm' : 'Theme & Visuals';
  String get desktopLibraryManagementSection =>
      isTurkish ? 'Kütüphane Yönetimi' : 'Library Management';
  String get desktopLyricsPreferencesSection =>
      isTurkish ? 'Şarkı Sözleri' : 'Lyrics Preferences';
  String get desktopBackupAndToolsSection =>
      isTurkish ? 'Yedekleme ve Araçlar' : 'Backup & Tools';
  String get desktopOpenEqualizer =>
      isTurkish ? 'Ekolayzırı aç' : 'Open equalizer';
  String get desktopOpenLibraryHealth =>
      isTurkish ? 'Arşiv sağlığını aç' : 'Open archive health';
  String get desktopOpenBackupScreen =>
      isTurkish ? 'Yedekleme ve geri yükleme' : 'Backup & restore';
  String get desktopOpenLyricsManager =>
      isTurkish ? 'Toplu söz indirme ve ayarlar' : 'Bulk lyrics & settings';
  String get desktopCoverGlowTitle =>
      isTurkish ? 'Kapak Işıltısı' : 'Dynamic Cover Glow';
  String get desktopProgressStyleTitle =>
      isTurkish ? 'İlerleme Çubuğu' : 'Progress Bar';
  String get desktopProgressThin => isTurkish ? 'İnce' : 'Thin';
  String get desktopProgressWave => isTurkish ? 'Dalga' : 'Wave';
  String get desktopProgressSquiggle => isTurkish ? 'Kıvrımlı' : 'Squiggle';
  String get desktopProgressSegmented => isTurkish ? 'Parçalı' : 'Segmented';
  String get desktopProgressRuler => isTurkish ? 'Cetvel' : 'Ruler';
  String get liquidGlassTitle =>
      isTurkish ? 'Sıvı Cam Yüzeyler' : 'Liquid Glass Surfaces';
  String get liquidGlassSubtitle => isTurkish
      ? 'Yüzen çubuk ve kaplama panellerinde isteğe bağlı yarı saydam cam efekti'
      : 'Optional translucent glass effect on floating chrome and overlay panels';
  String get desktopAnimNormal => isTurkish ? 'Normal' : 'Normal';
  String get desktopAnimOff => isTurkish ? 'Kapalı' : 'Off';
  String get desktopSkipIntervalTitle =>
      isTurkish ? 'Sarma Süresi' : 'Skip Interval';
  String get desktopJapaneseRomajiTitle =>
      isTurkish ? 'Japonca Romaji' : 'Japanese Romaji';
  String get desktopLyricsAlignLeft => isTurkish ? 'Sol' : 'Left';
  String get desktopLyricsAlignCenter => isTurkish ? 'Orta' : 'Center';
  String get desktopTabLyricsShort => isTurkish ? 'Sözler' : 'Lyrics';
  String get desktopCoverTab => isTurkish ? 'Kapak' : 'Cover';
  String get desktopTabQueueShort => isTurkish ? 'Sıra' : 'Queue';
  String get desktopSettingsCategoryAboutShort =>
      isTurkish ? 'Hakkında' : 'About';
  String get desktopPreviewLabel =>
      isTurkish ? 'Canlı Önizleme' : 'Live Preview';
  String get desktopCreatePlaylistTooltip =>
      isTurkish ? 'Yeni çalma listesi' : 'New playlist';
  String get desktopColumnsPresetMinimal => isTurkish ? 'Sade' : 'Minimal';
  String get desktopColumnsPresetStandard =>
      isTurkish ? 'Standart' : 'Standard';
  String get desktopColumnsPresetAudiophile =>
      isTurkish ? 'Odyofil' : 'Audiophile';
  String get desktopCustomizeColumns =>
      isTurkish ? 'Sütunları özelleştir' : 'Customize columns';
  String get desktopDragToReorder =>
      isTurkish ? 'Sıralamak için sürükle' : 'Drag to reorder';
  String get moveUp => isTurkish ? 'Yukarı Taşı' : 'Move Up';
  String get moveDown => isTurkish ? 'Aşağı Taşı' : 'Move Down';
  String get playlistSortRecent =>
      isTurkish ? 'Son Güncellenen' : 'Recently Updated';
  String get desktopExcludeFolderHint =>
      isTurkish ? r'Örn: C:\Music\Sesli Notlar' : r'e.g. C:\Music\Voice Notes';

  // Now Playing Layouts (v1.5.0 Phase 3)
  String get nowPlayingStyleTitle =>
      isTurkish ? 'Şimdi Çalıyor Düzeni' : 'Now Playing Style';
  String get nowPlayingStyleSubtitle => isTurkish
      ? 'Mobil ve masaüstü oynatma ekranı için görsel sahne seçin'
      : 'Choose the visual stage for mobile and desktop playback';

  // Appearance & Surface Finish (v1.7.0 Phase 7A)
  String get surfaceFinishTitle =>
      isTurkish ? 'Yüzey Dokusu' : 'Surface Finish';
  String get surfaceFinishMatte => isTurkish ? 'Mat' : 'Matte';
  String get surfaceFinishGlass => isTurkish ? 'Sıvı Cam' : 'Liquid Glass';
  String get dynamicCoverPaletteNote => isTurkish
      ? 'Seçili Sanzo Wada paleti temel ve yedek renk olarak kalır; Dinamik Kapak Teması açıkken vurgu ve yüzey tonları aktif kapağa uyarlanır, kapalıyken renk çıkarımı yapılmaz.'
      : 'Your selected Sanzo Wada palette stays the base and fallback; when Dynamic Cover Theme is on, accents and surfaces adapt to the active cover, and zero color extraction runs when off.';
  String get nowPlayingBgSubtitle => isTurkish
      ? 'Şimdi Çalınıyor arka planındaki atmosferik parlaklık yoğunluğu (Dinamik Kapak Temasından bağımsızdır).'
      : 'Ambient glow intensity behind Now Playing (independent of Dynamic Cover Theme).';

  // Accessibility & Empty/Error Recovery (v1.7.0 Phase 1B + 7B)
  String get clearSearchTooltip =>
      isTurkish ? 'Aramayı temizle' : 'Clear search';
  String get refreshTooltip => isTurkish ? 'Yenile' : 'Refresh';
  String get addExcludedFolderTooltip =>
      isTurkish ? 'Hariç tutulan klasör ekle' : 'Add excluded folder';
  String get rescanLibraryAction =>
      isTurkish ? 'Kitaplığı yeniden tara' : 'Rescan library';
  String get lyricsOfflineConsentHint => isTurkish
      ? 'Çevrimiçi arama kapalı. Sözleri yerel olarak yapıştırabilir veya çevrimiçi arama izni verebilirsiniz.'
      : 'Online search is off. You can paste lyrics locally or grant consent to search online.';

  String get playerStyleSheetTitle =>
      isTurkish ? 'Oynatıcı stili' : 'Player style';
  String get queueEmptyUpcoming =>
      isTurkish ? 'Sırada başka şarkı yok' : 'No upcoming tracks';
  String get queueClearUpcoming =>
      isTurkish ? 'Sıradakileri temizle' : 'Clear upcoming';
  String get removeFromFavorites =>
      isTurkish ? 'Favorilerden çıkar' : 'Remove from favorites';
  String removedTracksFromFavorites(int count) => isTurkish
      ? '$count şarkı favorilerden çıkarıldı'
      : 'Removed $count ${count == 1 ? 'track' : 'tracks'} from favorites';
  String get selectTracksAction => isTurkish ? 'Parça seç' : 'Select tracks';
  String get searchInPlaylistHint =>
      isTurkish ? 'Listede ara...' : 'Search in list...';
  String get playlistSearchNoMatches =>
      isTurkish ? 'Eşleşen şarkı bulunamadı' : 'No matching tracks';

  // Wave 3 (Boards 08–14)
  String get interfaceMotionTitle =>
      isTurkish ? 'Arayüz ve hareket' : 'Interface & motion';
  String get interfaceMotionSubtitle =>
      isTurkish ? 'Yoğunluk, yazı ve animasyon' : 'Density, text & animation';
  String get settingsGroupLayout => isTurkish ? 'Düzen' : 'Layout';
  String get settingsGroupMotion => isTurkish ? 'Hareket' : 'Motion';
  String get surfaceAndGlowTitle =>
      isTurkish ? 'Yüzey ve ışık' : 'Surface & glow';
  String get coverGlowIndependentNote => isTurkish
      ? 'Kapak ışığı, dinamik temadan bağımsızdır.'
      : 'Cover glow is independent of dynamic theme.';
  String get settingsGroupEqualizer => isTurkish ? 'Ekolayzer' : 'Equalizer';
  String get storageCoversLegend => isTurkish ? 'Kapaklar' : 'Covers';
  String get storageDatabaseLegend => isTurkish ? 'Veritabanı' : 'Database';
  String get onboardingStartButton => isTurkish ? 'Başla' : 'Start';
  String get onboardingStep1Header =>
      isTurkish ? 'Dil ve palet' : 'Language & palette';
  String get onboardingSummaryRomaji =>
      isTurkish ? 'Romaji / Latin okunuş' : 'Romaji / Latin reading';

  String progressBarStyleLabel(ProgressBarStyle style) => switch (style) {
    ProgressBarStyle.thinLine => seekbarThinLine,
    ProgressBarStyle.waveform => seekbarWaveform,
    ProgressBarStyle.squiggly => seekbarSquiggly,
    ProgressBarStyle.segmented => seekbarSegmented,
    ProgressBarStyle.analogRuler => seekbarAnalogRuler,
  };

  String nowPlayingBgLabel(NowPlayingBgEffect effect) => switch (effect) {
    NowPlayingBgEffect.off => modeOff,
    NowPlayingBgEffect.subtle => nowPlayingBgSubtle,
    NowPlayingBgEffect.rich => nowPlayingBgRich,
  };

  String formatPlaybackSpeedBadge(double speed) {
    final text = (speed * 10 == (speed * 10).roundToDouble())
        ? speed.toStringAsFixed(1)
        : speed.toStringAsFixed(2);
    return isTurkish ? '${text.replaceAll('.', ',')}×' : '${text}x';
  }

  String nowPlayingStyleShortDesc(NowPlayingStyle style) => switch (style) {
    NowPlayingStyle.classic => isTurkish ? 'Kapak ve plak' : 'Cover and vinyl',
    NowPlayingStyle.fullBleed =>
      isTurkish ? 'Kenardan kenara' : 'Edge-to-edge art',
    NowPlayingStyle.minimalFocus =>
      isTurkish ? 'Sade kontroller' : 'Clean controls',
    NowPlayingStyle.lyricsFirst =>
      isTurkish ? 'Öncelik sözlerde' : 'Lyrics front and center',
    NowPlayingStyle.ambientMesh =>
      isTurkish ? 'Kapaktan gelen renkler' : 'Colors from the cover',
  };

  String nowPlayingStyleName(NowPlayingStyle style) => switch (style) {
    NowPlayingStyle.classic => isTurkish ? 'Klasik Plak' : 'Classic',
    NowPlayingStyle.fullBleed => isTurkish ? 'Tam Ekran Kapak' : 'Full-Bleed',
    NowPlayingStyle.minimalFocus =>
      isTurkish ? 'Minimal Odak' : 'Minimal Focus',
    NowPlayingStyle.lyricsFirst => isTurkish ? 'Söz Odaklı' : 'Lyrics-First',
    NowPlayingStyle.ambientMesh => isTurkish ? 'Ambiyans Ağı' : 'Ambient Mesh',
  };

  String nowPlayingStyleDesc(NowPlayingStyle style) => switch (style) {
    NowPlayingStyle.classic =>
      isTurkish
          ? 'Dönen plak, kapak ve dengeli kontroller'
          : 'Spinning vinyl sleeve with balanced controls',
    NowPlayingStyle.fullBleed =>
      isTurkish
          ? 'Tam ekran kapak ve sinematik alt kontrol paneli'
          : 'Edge-to-edge cover art with editorial scrims',
    NowPlayingStyle.minimalFocus =>
      isTurkish
          ? 'Geniş boşluklu, sade galeri düzeni'
          : 'Distraction-free gallery layout with clean focus',
    NowPlayingStyle.lyricsFirst =>
      isTurkish
          ? 'Geniş senkronize şarkı sözü sahnesi ve ince bar'
          : 'Expansive synced lyrics stage with slim transport',
    NowPlayingStyle.ambientMesh =>
      isTurkish
          ? 'Kapak paletinden türetilen çok duraklı ton geçişi'
          : 'Multi-stop tonal mesh from the cover palette',
  };
}

final appLanguageProvider = NotifierProvider<AppLanguageNotifier, AppLanguage>(
  AppLanguageNotifier.new,
);

class AppLanguageNotifier extends Notifier<AppLanguage> {
  static const _kLangKey = 'app_language_code';

  /// Detects initial language from device locale (`tr` -> Turkish, otherwise English).
  static AppLanguage detectSystemLanguage() {
    final code = ui.PlatformDispatcher.instance.locale.languageCode
        .toLowerCase();
    return code == 'tr' ? AppLanguage.tr : AppLanguage.en;
  }

  @override
  AppLanguage build() {
    _loadLang();
    return AppLanguage.en;
  }

  Future<void> _loadLang() async {
    final prefs = await SharedPreferences.getInstance();
    final code = prefs.getString(_kLangKey);
    if (code == 'en') {
      state = AppLanguage.en;
    } else if (code == 'tr') {
      state = AppLanguage.tr;
    }
  }

  Future<void> setLanguage(AppLanguage language) async {
    state = language;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kLangKey, language == AppLanguage.tr ? 'tr' : 'en');
  }

  Future<void> resetToSystemDefault() async {
    state = detectSystemLanguage();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kLangKey);
  }
}

final stringsProvider = Provider<AppStrings>((ref) {
  final lang = ref.watch(appLanguageProvider);
  return AppStrings(lang);
});
