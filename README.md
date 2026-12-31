<p align="right"><strong>English</strong> · <a href="README.tr.md">Türkçe</a></p>

![Lirvelo — Android & Windows](docs/readme/brand/cover.png)

<p align="center"><strong>An open-source music player for your local files. Listen offline, without ads or an account.</strong></p>

<p align="center">
  <a href="https://github.com/BoynuzluKitsune/Lirvelo/releases/download/v1.6.1/Lirvelo-v1.6.1-Android-arm64.apk"><img src="docs/readme/brand/android.svg" width="36%" alt="Download Android APK"></a>
  <a href="https://github.com/BoynuzluKitsune/Lirvelo/releases/download/v1.6.1/Lirvelo-v1.6.1-Windows-x64-Setup.exe"><img src="docs/readme/brand/windows.svg" width="36%" alt="Download Windows EXE"></a>
</p>
<p align="center"><sub>Android 8.0+ (ARM64) · Windows 10/11 (x64) · <a href="https://github.com/BoynuzluKitsune/Lirvelo/releases/tag/v1.6.1">v1.6.1</a> · <a href="https://github.com/BoynuzluKitsune/Lirvelo/releases/latest">Latest release</a></sub></p>

## Android and Windows

![Android library, album cover, and synced lyrics screens](docs/readme/screenshots/android-gallery.webp)

<p align="center"><sub>Library · Now Playing · Synced Lyrics</sub></p>

![Windows desktop library with album grid and persistent player bar](docs/readme/screenshots/windows-albums.webp)

<p align="center"><sub>Browse albums beside the active cover and keep playback controls within reach.</sub></p>

## Five player themes

![Five Now Playing layouts on Android](docs/readme/brand/player-themes.png)

<p align="center"><sub>Classic · Full-Bleed · Ambient Mesh · Lyrics-First · Minimal Focus</sub></p>

## Synced lyrics on Windows

![Windows player with album artwork and synchronized lyrics](docs/readme/screenshots/windows-lyrics.webp)

Follow the current line next to the album cover. Embedded lyrics and local `.lrc` files work offline. You can also search LRCLIB for one track or an entire batch.

## Android widgets and equalizer

![Five home screen widgets and the five-band equalizer](docs/readme/brand/android-controls.png)

Skip a track, check the queue or start a playlist from your home screen. In the player, choose an EQ preset or adjust each of the five bands yourself.

## Your music library

Open a single file on Android or Windows without adding it to your library. If Lirvelo is already running on Windows, the track opens in the same window.

<table>
<tr>
<td width="50%" valign="top"><strong>Library</strong><br>Browse tracks, albums, artists and folders. Import M3U, CSV, XSPF or JSPF playlists and match them to local files.</td>
<td width="50%" valign="top"><strong>Playback</strong><br>Play albums without gaps. Shuffle the queue without interrupting the current track, or set a sleep timer that fades the music out.</td>
</tr>
<tr>
<td width="50%" valign="top"><strong>Sound</strong><br>Use ReplayGain and the preamp to balance volume across albums. ReplayGain also works with Opus files.</td>
<td width="50%" valign="top"><strong>Appearance</strong><br>Match the colors to the cover art or use a pure black background. Adjust corner shapes and animation speed.</td>
</tr>
<tr>
<td width="50%" valign="top"><strong>Android Auto</strong><br>Search by voice or browse albums and playlists. Your folder exclusions and track filters also apply in the car.</td>
<td width="50%" valign="top"><strong>Backups</strong><br>Preview track, playlist and favorite counts before restoring. Lirvelo saves a local copy of your current library first.</td>
</tr>
</table>

## Privacy

Your library and playlists stay on your device. Lirvelo has no ads, trackers or analytics. Online searches for lyrics and track details, and imports from playlist links, require your permission and use HTTPS. See [PRIVACY.md](PRIVACY.md) for details.

## Installation and releases

<details>
<summary><strong>Installation and file verification</strong></summary>

**Android** · Open the APK to install it. If you use F-Droid or IzzyOnDroid, search your enabled repositories for `com.lirvelo.app`. Availability varies. Keep the same update source because signing keys can differ.

**Windows** · Download [SHA256SUMS.txt](https://github.com/BoynuzluKitsune/Lirvelo/releases/download/v1.6.1/SHA256SUMS.txt) from the same release. In your Downloads folder, run this PowerShell command with the filename you downloaded.

```powershell
Get-FileHash .\Lirvelo-v1.6.1-Windows-x64-Setup.exe -Algorithm SHA256
```

SmartScreen may flag the unsigned installer. Proceed only if you trust the source and the entire SHA-256 hash matches the entry for your file.

</details>

<details>
<summary><strong>What’s new in v1.6.1</strong></summary>

- **Preview a backup before restoring it.** Check the counts for tracks, playlists and favorites. Once you confirm, Lirvelo saves a local safety copy of your current library before restoring the backup.
- **Open files in the same Windows player.** If Lirvelo is running, opening an audio file from File Explorer sends it to the existing window.
- **Take your library filters into Android Auto.** Browsing and search now respect your minimum track length, excluded folders and duplicate settings.
- **Keep listening history accurate.** Seeking forward no longer counts skipped time as listening time. When a queue mixes external files with library tracks, Lirvelo saves the library tracks for your next session.

[Full changelog](CHANGELOG.md)

</details>

<a name="build-from-source"></a>

<details>
<summary><strong>Build from source</strong></summary>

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

## Feedback and support

[Report a bug or suggest a feature](https://github.com/BoynuzluKitsune/Lirvelo/issues/new/choose) · [Report a security issue privately](SECURITY.md) · [Support development](https://buymeacoffee.com/kitsunerei)

Lirvelo is licensed under [GPL-3.0](LICENSE). See the [third-party licenses and notices](THIRD_PARTY_LICENSES.md). Color palettes draw on Sanzo Wada's *A Dictionary of Color Combinations*.
