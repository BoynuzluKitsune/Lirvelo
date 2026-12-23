# Vendored `just_audio_media_kit` Patches

- **Upstream package:** `just_audio_media_kit` `2.1.0` (`https://github.com/Pato05/just_audio_media_kit`)
- **Wired via:** `dependencies.just_audio_media_kit.path = third_party/just_audio_media_kit` in `pubspec.yaml`

## Modified Files

1. **`lib/just_audio_media_kit.dart`**
   - Exposes `activePlayer` / `singlePlayer` and shared `setAudioFilters(String graph)` so Lirvelo preserves FFmpeg EQ/DSP filters across player recreation and idle transitions.
2. **`lib/mediakit_player.dart`**
   - Configures Windows `gapless-audio=yes` and `audio-stream-silence=yes` once on startup so the audio device stays open cleanly between tracks.
   - Adds `setReplayGainBoost(double db)` via mpv `volume-gain`.
   - Coalesces rapid opens/jumps, handles literal Windows file paths safely, preserves source order on batch append/insert, exposes `playlistIndices` / `matchesPlayingTrack` / `refreshPlayingIndex` for playback identity verification, and adds a 10-second load fallback to avoid stuck loading states.
3. **`lib/src/set_property_io.dart` & `lib/src/set_property_noop.dart`**
   - Exposes typed `setProperty` helper for libmpv runtime property updates on IO platforms with a safe no-op stub elsewhere.

## Regression Tests

- `third_party/just_audio_media_kit/test/rapid_transition_test.dart`
- `tool/windows_rapid_skip_test.dart` (real `libmpv-2.dll` rapid-skip & identity verification)

## Upgrade Procedure

1. Diff upstream `just_audio_media_kit` `2.1.0` against the target version.
2. Merge upstream changes into `third_party/just_audio_media_kit/` while preserving `PATCHES.md`, `test/rapid_transition_test.dart`, and `test/windows_platform.dart`.
3. Re-apply the hunks in `lib/just_audio_media_kit.dart`, `lib/mediakit_player.dart`, and `lib/src/set_property_*.dart`.
4. Run:
   - `dart analyze third_party/just_audio_media_kit/lib`
   - `Push-Location third_party\just_audio_media_kit; flutter test --no-pub test/rapid_transition_test.dart; Pop-Location`
   - `flutter build windows --release --no-pub`
   - `flutter test --no-pub --reporter expanded tool/windows_rapid_skip_test.dart`
