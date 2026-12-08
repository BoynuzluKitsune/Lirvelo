<div align="center">

<img src="assets/icon/logo.svg" alt="Sonea" width="84" />

# Sonea

A local music player for Android, built with Flutter and Rust.

<p>
  <a href="https://github.com/BoynuzluKitsune/Sonea/releases/latest"><img src="https://img.shields.io/github/v/release/BoynuzluKitsune/Sonea?style=flat-square&label=release&color=78C7C7" alt="Release" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-555555?style=flat-square" alt="License" /></a>
  <a href="https://github.com/BoynuzluKitsune/Sonea/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/BoynuzluKitsune/Sonea/ci.yml?style=flat-square&label=ci" alt="CI" /></a>
</p>

[Download](#install) · [Features](#features) · [Themes](#themes) · [Build](#build) · [Türkçe](#turkce)

</div>

<br />

<div align="center">
<table>
  <tr>
    <td align="center"><img src="docs/screenshots/library.png" alt="Library" width="172"></td>
    <td align="center"><img src="docs/screenshots/now_playing.png" alt="Now Playing" width="172"></td>
    <td align="center"><img src="docs/screenshots/lyrics.png" alt="Synced Lyrics" width="172"></td>
    <td align="center"><img src="docs/screenshots/settings.png" alt="Settings" width="172"></td>
    <td align="center"><img src="docs/screenshots/about.png" alt="About" width="172"></td>
  </tr>
  <tr>
    <td align="center"><sub>Library</sub></td>
    <td align="center"><sub>Now Playing</sub></td>
    <td align="center"><sub>Synced Lyrics</sub></td>
    <td align="center"><sub>Settings</sub></td>
    <td align="center"><sub>About</sub></td>
  </tr>
</table>
</div>

## About

Sonea is built for people who still keep their music locally on their phone. Scanning, SQLite indexing, tag reading, cover caching, lyrics matching, and offline Romaji transliteration run in Rust; the interface runs in Flutter; playback and widgets run natively on Android.

There are no ads, no accounts, and no telemetry. Network access is used only for opt-in online lyrics lookup (disabled by default, HTTPS-only) and manual MusicBrainz / Cover Art Archive metadata search.

## Install

Requires **Android 8.0+** (`arm64-v8a`).

- **GitHub Releases:** Download the latest `Sonea-v*-arm64.apk` from the [Releases](https://github.com/BoynuzluKitsune/Sonea/releases/latest) page.
- **Obtainium:** Add `https://github.com/BoynuzluKitsune/Sonea` to track updates automatically.

## Features

- **Library & folders:** Browse by Tracks, Albums, Artists, or Folders, with `# A–Z` fast scrolling, short-audio filtering, folder exclusion, and non-destructive duplicate hiding across folders.
- **Playback:** Gapless playback, 5-band equalizer, ReplayGain (`Track` / `Album` with anti-clipping), fade-out sleep timer, auto-continue after queue end, and session restore on launch.
- **Playlists:** 2×2 auto-collage or custom cover art, multi-criteria sorting, drag-and-drop manual reordering, and `.m3u8` export.
- **Synced lyrics:** Reads embedded tags and local `.lrc` files first, with optional multi-source online lookup, instrumental track detection (plus 1-tap *Mark as Instrumental*), manual search/paste, and offline Japanese, Korean, and Cyrillic transliteration.
- **Home screen widgets:** 5 native Android widgets (*Cover Tile*, *Micro Pill*, *Quick Mix Dock*, *Studio Card*, *Up Next Desk*) that follow the active theme and Light/Dark mode.
- **Performance:** Optional Reduce Motion / Low-Power mode and lifecycle-gated animations to stay light on older devices.

## Themes

Sonea ships with 10 dual-mode (`System | Light | Dark`) color palettes adapted from Sanzo Wada's *A Dictionary of Color Combinations* (1933–34), each paired with its own typography.

<details>
<summary>View all 10 palettes</summary>

| Plate | Name | Typography | Palette |
| :---: | :--- | :--- | :--- |
| `No. 255` | Kuro & Asagi *(Default)* | Plus Jakarta Sans | `#0B0C0E` · `#78C7C7` · `#C2B038` · `#B85A14` |
| `No. 340` | Taisho Avant-Garde | Space Grotesk + Inter | `#0B0C0E` · `#1EA67E` · `#E8451E` · `#B0B8B6` |
| `No. 303` | Showa Studio | IBM Plex Sans | `#171C16` · `#E8451E` · `#EEE098` · `#B0B8B6` |
| `No. 288` | Kenpou Vinyl | Newsreader + Inter | `#0B0C0E` · `#F59614` · `#5E2F42` · `#4A3316` |
| `No. 331` | Kachi Indigo | Outfit | `#10102A` · `#C9265B` · `#8E5EB8` · `#3B248C` |
| `No. 271` | Tetsu Jade | DM Sans | `#101E1B` · `#8CC7A1` · `#1E7E84` · `#B81D4E` |
| `No. 329` | Kakitsubata Dusk | Fraunces + Inter | `#1A2226` · `#F2B84B` · `#B5A3B8` · `#3D1236` |
| `No. 263` | Kuriume Ceramic | Manrope | `#1A2226` · `#E0A672` · `#B0DAC8` · `#A63A14` |
| `No. 348` | Haishoku Finale | Playfair Display + Inter | `#171C16` · `#C4C18E` · `#2E5929` · `#3D1236` |
| `No. 343` | Shiracha Editorial | Lora + IBM Plex Sans | `#EFE8D4` · `#133F66` · `#A63A14` · `#524E2E` |

</details>

<a id="build"></a>
<details>
<summary><strong>Build from source</strong></summary>

Requires Flutter (`>= 3.50`, Dart `^3.14.0`), Rust (`stable` + `aarch64-linux-android`), Android SDK (`compileSdk 36`, `minSdk 26`), and NDK `28.2.13676358`.

```bash
flutter pub get
cargo clippy --manifest-path rust/Cargo.toml --all-targets -- -D warnings
cargo test --manifest-path rust/Cargo.toml
flutter analyze lib test
flutter test
flutter build apk --release --target-platform android-arm64
```

If you modify exported Rust FFI functions, regenerate bindings with `flutter_rust_bridge_codegen generate` (`2.11.1`). For release signing, create a local `android/key.properties` (`storePassword`, `keyPassword`, `keyAlias`, `storeFile`); otherwise Gradle falls back to debug signing.

</details>

<a id="turkce"></a>
<details>
<summary><strong>Türkçe özet</strong></summary>

**Sonea**, müziğini hâlâ telefonunda yerel olarak saklayanlar için Flutter ve Rust ile geliştirilmiş ücretsiz ve reklamsız bir Android müzik çalardır. Kütüphane tarama, SQLite dizinleme, kapak önbelleği, şarkı sözü eşleştirme ve çevrimdışı Romaji çevirisi Rust tarafında çalışır.

- **Kütüphane ve klasörler:** Şarkılar, Albümler, Sanatçılar ve Dosyalar görünümleri; `# A–Z` hızlı kaydırıcı, kısa ses filtresi, klasör gizleme ve farklı klasörlerdeki aynı parçaları gizleme.
- **Oynatma:** Kesintisiz çalma, 5 bant ekolayzır, ses dengeleme (ReplayGain), uyku zamanlayıcısı, sıra bitince devam etme ve açılışta kaldığı yerden devam.
- **Çalma listeleri:** 2×2 otomatik kolaj veya özel kapak, sıralama seçenekleri, sürükle-bırak düzenleme ve `.m3u8` dışa aktarma.
- **Şarkı sözleri:** Gömülü etiket ve yerel `.lrc` öncelikli zaman senkronize sözler, isteğe bağlı çevrimiçi arama, enstrümantal parça tespiti, elle arama/yapıştırma ve çevrimdışı Japonca/Korece/Kiril transliterasyonu.
- **Tema ve widget'lar:** Sanzo Wada'nın renk paletlerinden uyarlanan 10 adet Aydınlık/Karanlık tema, düşük güç modu ve temaya uyumlu 5 ana ekran widget'ı.

</details>

## Support & Feedback

Found a bug or have a suggestion? Open an [Issue](https://github.com/BoynuzluKitsune/Sonea/issues/new/choose) or join [Discussions](https://github.com/BoynuzluKitsune/Sonea/discussions).

Sonea is free and open-source. Optional support is welcome via [GitHub Sponsors](https://github.com/sponsors/BoynuzluKitsune) or [Buy Me a Coffee](https://buymeacoffee.com/kitsunerei).

## License

[GPL-3.0](LICENSE) — third-party licenses are listed in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

Color palettes adapted from Sanzo Wada's *Haishoku Soukan* (1933–34). Built with Flutter, Rust, `flutter_rust_bridge`, `just_audio`, `lofty`, `rusqlite`, `lindera`, and `wana_kana`.