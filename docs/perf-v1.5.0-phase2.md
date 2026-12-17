# Lirvelo v1.5.0 Phase 2 — ExoPlayer Tuning, Audio Offload, Memory Hygiene & Incremental MediaStore

**Host environment:** Windows 11 x64, Flutter / Dart, Rust / Cargo (`cargo test --locked`), Android Gradle (`:app:testDebugUnitTest`).  
**Physical device status:** No ADB device was attached during this run (`adb devices` returned empty). All Xiaomi 14T Pro on-device measurements are explicitly marked `PENDING`.

---

## 1. Subphase Summary & Tuning Constants

### 2A — ExoPlayer `AndroidLoadControl` (`just_audio_backend.dart`, `lirvelo_audio_handler.dart`)
Tuned for local flash/SD playback (reducing ExoPlayer `Native Heap` vs. `just_audio`'s 50s default while keeping high-bitrate FLAC/WAV underrun-free):

| Constant | Default (`just_audio`) | Lirvelo 2A |
|---|---:|---:|
| `minBufferDuration` | `50s` | `15s` |
| `maxBufferDuration` | `50s` | `30s` |
| `bufferForPlaybackDuration` | `2,500 ms` | `1,000 ms` |
| `bufferForPlaybackAfterRebufferDuration` | `5,000 ms` | `2,000 ms` |
| `targetBufferBytes` | Uncapped | `8 MiB` (`8 * 1024 * 1024`) |
| `prioritizeTimeOverSizeThresholds` | `false` | `false` |
| `backBufferDuration` | `0s` | `0s` |

### 2B — Opt-in Experimental `AndroidAudioOffloadPreferences` with DSP Auto-Bypass
- Persisted setting `experimentalAudioOffload` (default `false`, key `settings_experimental_audio_offload`), included in `AppSettings.toJson()` and `BackupValidator.allowedSettingsKeys`.
- Exposed only on Android (`!kIsWeb && defaultTargetPlatform == TargetPlatform.android`) in `AudioSettingsScreen` with TR/EN copy.
- Pure gate `shouldEnableAudioOffload(...)` enables `AndroidAudioOffloadMode.enabled` (`isGaplessSupportRequired: true`) **only** when `isAndroid && experimentalAudioOffload && !disableBuiltInDsp && !equalizerEnabled && replayGainMode == ReplayGainMode.off && replayGainPreAmpDb == 0.0 && playbackSpeed == 1.0`. Any DSP change safely reconfigures `LirveloAudioHandler`.

### 2C — Measured Memory & SQLite Hygiene
- **Flutter `ImageCache` (`lib/core/memory_hygiene.dart`, `lib/main.dart`):**
  - Android: `maximumSize = 200`, `maximumSizeBytes = 48 MiB`
  - Desktop/Windows: `maximumSize = 200`, `maximumSizeBytes = 64 MiB`
  - Background lifecycle transitions (`didChangeAppLifecycleState`) do **not** evict `ImageCache`. Cache is trimmed only on real OS memory pressure (`didHaveMemoryPressure` → `handleLirveloMemoryPressure`).
- **Rust SQLite Maintenance (`rust/src/api/library.rs`):**
  - `run_sqlite_idle_maintenance` runs `PRAGMA shrink_memory;` + `PRAGMA wal_checkpoint(PASSIVE);`, and `shrink_pooled_connections` trims idle pooled connections after `scan_paths(...)`.
  - **Host benchmark (`sqlite_shrink_memory_and_passive_checkpoint_are_fast_and_safe_under_concurrent_reads`, 5,000-track DB, 4 concurrent reader threads, 20 iterations):**
    - Median: `20 µs`, Max: `38,030 µs`, `busy=0`, `16,449` concurrent reads with `0` errors.

### 2D — API 30+ `MediaStore.getGeneration` Incremental Scan + Deleted-File Detection
- `MediaStoreIncrementalScanner.kt` persists `(schemaVersion=1, generation, excludedSignature, id->(path, fileModified))` atomically in `noBackupFilesDir`.
- On API 30+, queries lightweight `_ID`-only projection for deleted-file detection and `GENERATION_MODIFIED > savedGeneration` for new/updated rows:
  - **`INCREMENTAL_NOOP`**: `0` changed rows, `0` deleted IDs, same generation → `LibraryController.scan()` skips Rust `invokeScanPaths` completely.
  - **`INCREMENTAL_DELTA`**: merges changed/new rows and prunes deleted IDs before passing the reconciled snapshot to Rust.
  - **Clean Full-Scan Fallback**: API < 30, `forceFull` (explicit user rescan), missing/corrupt state, schema mismatch, excluded-folder change, generation reset, or ID drift.

---

## 2. Xiaomi 14T Pro ADB Verification Commands (`PENDING`)

| Check | Status | Commands |
|---|---|---|
| **2A Native Heap (ExoPlayer buffer)** | `PENDING` | `adb shell dumpsys meminfo com.lirvelo.app` (compare `Native Heap` during 24-bit/96kHz FLAC playback) |
| **2B Audio Offload active state** | `PENDING` | *(enable experimental offload, disable EQ/ReplayGain, 1.0x speed, start playback)*<br>`adb shell dumpsys media.audio_flinger \| findstr -i "offload"`<br>`adb shell dumpsys batterystats com.lirvelo.app` |
| **2C Memory pressure & SQLite RSS** | `PENDING` | `adb shell am send-trim-memory com.lirvelo.app RUNNING_CRITICAL`<br>`adb shell dumpsys meminfo com.lirvelo.app` |
| **2D Incremental MediaStore scan** | `PENDING` | `$env:LIRVELO_SCAN_TIMING='1'; flutter run --profile --no-pub -d <device-id> --dart-define=LIRVELO_SCAN_TIMING=true`<br>`adb logcat -s Lirvelo \| findstr scan_timing` |

---

## 3. Per-Subphase Rollback Notes

- **2A:** Remove `audioLoadConfiguration` from `JustAudioBackend.init` and `LirveloAudioHandler` to restore `just_audio` defaults (`50s` buffers).
- **2B:** Remove `setAndroidAudioOffloadActive` calls in `PlaybackController` / `JustAudioBackend` and hide the Android switch in `AudioSettingsScreen`; `experimentalAudioOffload` defaults to `false` so existing users are unaffected.
- **2C:** Revert `didHaveMemoryPressure` in `lib/main.dart` and remove `run_sqlite_idle_maintenance` / `shrink_pooled_connections` at the end of `scan_paths` in `rust/src/api/library.rs`.
- **2D:** Pass `forceFull = true` in `MainActivity.kt` `queryAudioFiles` (or revert `MediaStoreIncrementalScanner.kt` + `MainActivity.kt` changes) to force full MediaStore enumeration on every scan.
