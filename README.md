<div align="center">
  <p><strong>English</strong> · <a href="README.tr.md">Türkçe</a></p>
  <img src="assets/icon/logo.svg" width="104" height="104" alt="">
  <h1>Lirvelo</h1>
  <p><strong>Your music. Your space.</strong></p>
  <p>An open-source music player for Android and Windows. Listen to your own files offline, without ads or an account.</p>
  <p><strong><a href="https://github.com/BoynuzluKitsune/Lirvelo/releases/latest">Download latest release</a></strong> · Android ARM64 · Windows x64 · <a href="LICENSE">GPL-3.0</a></p>
</div>

<p align="center">
  <img src="docs/readme/screenshots/windows-albums.png" width="76%" alt="Albums on Windows">
  <img src="docs/readme/screenshots/android-albums.jpg" width="19%" alt="Albums and playback controls on Android">
</p>

## What’s new in v1.6.1

- **Preview a backup before restoring it.** Check the counts for tracks, playlists and favorites. Once you confirm, Lirvelo saves a local safety copy of your current library before restoring the backup.
- **Open files in the same Windows player.** If Lirvelo is running, opening an audio file from File Explorer sends it to the existing window.
- **Take your library filters into Android Auto.** Browsing and search now respect your minimum track length, excluded folders and duplicate settings.
- **Keep listening history accurate.** Seeking forward no longer counts skipped time as listening time. When a queue mixes external files with library tracks, Lirvelo saves the library tracks for your next session.

[Full changelog](CHANGELOG.md)

## Download and install

Choose your platform on the [latest published release](https://github.com/BoynuzluKitsune/Lirvelo/releases/latest). These are the expected filenames for v1.6.1.

| Platform | Installer |
| --- | --- |
| Android 8.0+ (ARM64) | `Lirvelo-v1.6.1-Android-arm64.apk` |
| Windows 10/11 (x64) | `Lirvelo-v1.6.1-Windows-x64-Setup.exe` |

**Android** · Open the APK to install it. If you use F-Droid or IzzyOnDroid, search your enabled repositories for `com.lirvelo.app`. Availability varies. Keep the same update source because signing keys can differ.

**Windows** · Download `SHA256SUMS.txt` from the same release. In your Downloads folder, run this PowerShell command with the filename you downloaded.

```powershell
Get-FileHash .\Lirvelo-v1.6.1-Windows-x64-Setup.exe -Algorithm SHA256
```

SmartScreen may flag the unsigned installer. Proceed only if you trust the source and the entire SHA-256 hash matches the entry for your file.

## Built for your local library

- **Listen your way.** Gapless playback, shuffle that keeps the current track playing, and a custom sleep timer with fade-out. Tune the sound with a five-band equalizer, Loudness Enhancer, and ReplayGain with Opus support and adjustable preamp.
- **Keep your collection organized.** Browse by track, album, artist, or folder with Turkish-aware sorting. Import CSV, M3U, XSPF, and JSPF playlists and match entries to your local tracks.
- **Follow the lyrics.** Read embedded lyrics and local `.lrc` files offline. Enable online lookup to find missing lyrics for one track or in bulk.
- **Make it yours.** Choose a cover-driven theme or AMOLED Pure Black. Set corner styles and motion preferences, use bundled fonts offline, and control playback from five Android home-screen widgets.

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
flutter build apk --release --target-platform android-arm64 --split-per-abi
```

Gradle builds the Rust library and writes the APK to `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`. If release signing is unconfigured, the local build uses the debug keystore. For Windows x64 builds and installer packaging, see [Windows build guide](docs/windows.md). See the [contributing guide](CONTRIBUTING.md) for checks and binding generation.

</details>

## Project links

[Report a bug or suggest a feature](https://github.com/BoynuzluKitsune/Lirvelo/issues/new/choose) · [Report a security issue privately](SECURITY.md) · [Support development](https://buymeacoffee.com/kitsunerei)

Lirvelo is licensed under [GPL-3.0](LICENSE). See the [third-party licenses and notices](THIRD_PARTY_LICENSES.md). Color palettes draw on Sanzo Wada's *A Dictionary of Color Combinations*.
