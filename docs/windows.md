# Lirvelo for Windows

Lirvelo for Windows shares the Rust SQLite/metadata/lyrics engine, Dart playback controller, queue, theme tokens (Sanzo Wada palettes, Dark/Light/AMOLED, Dynamic Cover Theme), and settings architecture with the Android app. Each device keeps its library locally with no network sync.

## Using the Desktop Player

- **Setup & Folders:** Add one or more local music folders during onboarding or anytime from the sidebar (`Add folder`) or `Settings -> Library`. You can also drag and drop folders (or audio files) directly onto the window.
- **Navigation & Views:** Browse Tracks, Albums, Artists, Folders, and Playlists from the sidebar. Click any column header in Tracks to sort, use the Favorites filter chip, or press `Ctrl+F` to search.
- **Right Panel (Queue & Lyrics):** Use **Now playing** in the sidebar, the panel icon near the volume slider, or `Ctrl+N` to reopen the album cover. Toggle Queue (`Q`) or Live Synced Lyrics (`L`) in the docked right panel (or overlay drawer on narrower windows). Click album art in the bottom bar to open widescreen Now Playing.
- **Window & Tray Behavior:** By default, closing (`X`) exits Lirvelo cleanly. You can enable **Minimize to system tray on close** under `Settings -> Desktop`.
- **Keyboard Shortcuts:** `Space` Play/Pause, `Ctrl+F` Search, `Ctrl+Left/Right` Previous/Next, `Shift+Left/Right` Seek, `Ctrl+Up/Down` Volume, `M` Mute, `Q` Queue, `L` Lyrics, `F11` Fullscreen, `Esc` Close overlay.

## Local Builds

Use Flutter `3.50.0`, Rust `1.100.0`, Visual Studio Desktop C++ workload, Windows SDK, and .NET Framework 4.8 with its WPF compiler. Set `CARGO_BUILD_BUILD_DIR` to a short path if Cargo hits Windows path limits.

```powershell
$env:CARGO_BUILD_BUILD_DIR = 'C:\lirvelo-cargo'
flutter pub get
dart analyze lib test third_party/just_audio_media_kit/lib
flutter test --no-pub
cargo test --locked --manifest-path rust/Cargo.toml
flutter build windows --release --no-pub
flutter test --no-pub tool/windows_library_test.dart
python .github/scripts/check_windows_audio.py
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\windows\package.ps1 -OutputDirectory dist
if ($LASTEXITCODE) { throw 'Packaging failed' }
$version = (Select-String '^version: ([0-9.]+)\+' pubspec.yaml).Matches[0].Groups[1].Value
$setup = ".\dist\Lirvelo-v$version-Windows-x64-Setup.exe"
if (!(Test-Path -LiteralPath $setup)) { throw "Missing installer $setup" }
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tool\test_windows_setup.ps1 -Setup $setup
Get-FileHash $setup -Algorithm SHA256
```

Run these commands from the repository root. The script checks the runner version, bundles the x64 Visual C++ runtime and compiles the WPF installer and uninstaller. Omitting `-OutputDirectory dist` keeps the CI default of `build/installer`. The local Setup EXE is unsigned.

To regenerate `windows/runner/resources/app_icon.ico` from `assets/icon/logo.svg`:

```powershell
powershell -ExecutionPolicy Bypass -File tool/windows_icon.ps1
```

## Unified Releases

The WPF wizard embeds the x64 payload and uses the version from `pubspec.yaml`. Choose an empty folder for a new installation. Updates retain preferences by default. Clean installs archive the old profile in a sibling `.backup-*` folder. Uninstall preserves modified and unrelated files.

After verifying Android feature parity on Windows, set the repository variable `WINDOWS_PARITY_APPROVED` to `true`. Until then signing and publication stay disabled. Tagging `vX.Y.Z` triggers `.github/workflows/ci.yml`, which builds both `Lirvelo-vX.Y.Z-Android-arm64.apk` and `Lirvelo-vX.Y.Z-Windows-x64-Setup.exe` along with `SHA256SUMS.txt` in the same GitHub Release.
