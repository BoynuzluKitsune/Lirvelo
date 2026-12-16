<div align="center">
  <p><strong>English</strong> · <a href="README.tr.md">Türkçe</a></p>
  <img src="assets/icon/logo.svg" width="104" height="104" alt="">
  <h1>Lirvelo</h1>
  <p><strong>Your music. Your space.</strong></p>
  <p>An open-source, offline-first music player for your local collection on Android and Windows.</p>
  <p>
    <strong><a href="https://github.com/BoynuzluKitsune/Lirvelo/releases/latest">Download Android APK &amp; Windows EXE</a></strong>
  </p>
  <p><sub>Android 8.0+ (ARM64) · Windows 10/11 (x64 Setup) · <a href="LICENSE">GPL-3.0</a></sub></p>
</div>

<p align="center">
  <img src="docs/readme/screenshots/library.png" width="216" alt="Library screen with album covers and a track list">
  <img src="docs/readme/screenshots/now-playing.png" width="216" alt="Now Playing screen with cover art and playback controls">
  <img src="docs/readme/screenshots/lyrics.png" width="216" alt="Time-synced lyrics with the current line highlighted">
</p>

## Built for your local library

- **Listen your way.** Gapless playback, shuffle that keeps the current track playing, and a custom sleep timer with fade-out. Tune the sound with a five-band equalizer, Loudness Enhancer, and ReplayGain with Opus support and adjustable preamp.
- **Keep your collection organized.** Browse by track, album, artist, or folder with Turkish-aware sorting. Import CSV, M3U, XSPF, and JSPF playlists and match entries to your local tracks.
- **Follow the lyrics.** Read embedded lyrics and local `.lrc` files offline. Enable online lookup to find missing lyrics for one track or in bulk.
- **Make it yours.** Choose a cover-driven theme or AMOLED Pure Black. Set corner styles and motion preferences, use bundled fonts offline, and control playback from five Android home-screen widgets.

<p align="center">
  <img src="docs/readme/screenshots/settings.png" width="216" alt="Settings screen with playback and appearance categories">
  <img src="docs/readme/screenshots/about.png" width="216" alt="About screen with Lirvelo branding and project information">
</p>

## Privacy

Lirvelo has no ads, accounts, trackers, analytics, Google Mobile Services, or Firebase. Your local library and playlists work offline. Online lyrics, manual metadata lookup, and supported playlist URL imports use HTTPS and require your permission.

## Build from source

<details>
<summary>Toolchain and build commands</summary>

Use Flutter **3.50** with Dart **3.14**, JDK **17**, Android SDK Platform **36**, Build-Tools **36.0.0**, NDK **28.2.13676358**, and stable Rust via `rustup`.

```sh
git clone https://github.com/BoynuzluKitsune/Lirvelo.git
cd Lirvelo
flutter doctor
flutter doctor --android-licenses
rustup target add --toolchain stable aarch64-linux-android
flutter pub get
flutter build apk --release --target-platform android-arm64
```

Gradle builds the Rust library and writes the APK to `build/app/outputs/flutter-apk/app-release.apk`. If release signing is unconfigured, the local build uses the debug keystore. For Windows x64 builds and installer packaging, see [Windows build guide](docs/windows.md). See the [contributing guide](CONTRIBUTING.md) for checks and binding generation.

</details>

## Project links

[Report a bug or suggest a feature](https://github.com/BoynuzluKitsune/Lirvelo/issues/new/choose) · [Report a security issue privately](SECURITY.md) · [Support development](https://buymeacoffee.com/kitsunerei)

Lirvelo is licensed under [GPL-3.0](LICENSE). See the [third-party licenses and notices](THIRD_PARTY_LICENSES.md). Color palettes draw on Sanzo Wada's *A Dictionary of Color Combinations*.
