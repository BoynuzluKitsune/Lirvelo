# Lirvelo v1.5.0 Phase 1 — Performance, Battery, Memory & P0 Reliability

**Base commit:** `68f4740`  
**Host environment:** Windows 11 x64, Flutter / Dart (`flutter test --no-pub`), Rust / Cargo (`cargo test --locked`), Android Gradle (`:app:testDebugUnitTest` with Android Studio JBR).  
**Physical device status:** No ADB device was attached during this run (`adb devices` returned empty). All physical-device Xiaomi 14T Pro metrics below are explicitly marked `PENDING` — zero numbers are extrapolated or fabricated.

---

## 1. Host Measured Before (1A) vs. After (1F) Results

All host measurements were captured using `test/playback/phase1_perf_benchmark_test.dart` and the targeted unit/widget suites with synthetic temporary SQLite/audio/cover fixtures (zero real network, zero audio hardware).

| Subphase | Metric | Before (1A) | After (1F) | Delta / Notes |
|---|---|---:|---:|---|
| **1B** | 5,000-track `setQueue` wall-clock | `635 ms` | `172 ms` | **-72.9% (3.69x faster)** |
| **1B** | Emitted `MediaSession` queue length (5,000-track queue) | `5,000` items | `50` items | **-99.0%** (sliding window `[2475, 2525)`) |
| **1B** | `PlaybackState.queueIndex` at real index `2500` | `2500` | `25` | Strictly aligned with window |
| **1B** | Sync `File.existsSync`/`lengthSync` in `_trackToMediaItem` | Per-item (`existsSync` + `lengthSync`) | `0` | Direct `Uri.file(rawCover)` |
| **1C** | Single 5,000-track `.session.json` size | `23,987 B` | `24,000 B` | +13 B for `"revision":1` |
| **1C** | Structural full-queue rewrites during steady playback | 5s cadence (~12 writes/min, ~287 KB/min) | `0` structural writes/min | Position-only `.session.pos.json` on 45s cadence + pause/seek/track-change/lifecycle |
| **1D** | `updateWidgetProgress` IPC when 0 widgets / screen off | Unconditional 1s IPC on Android; `writeProgress` before `isInteractive`/`ids.isEmpty()` check | `0` IPCs & `0` `writeProgress` calls | Native-driven `onWidgetProgressState` + `getWidgetProgressState` + Kotlin gate |
| **1D** | `SleepTimerController` timer wakeups (countdown, 60s) | `240`/min (`Timer.periodic(250ms)`) | `60`/min foreground (1s coarse), `1` wakeup until fade window in background | `<=250ms` cadence used only in final `2.5s` fade window |
| **1D** | `SleepTimerController` periodic timers in End-of-Track mode | `240`/min (`Timer.periodic(250ms)`) | `0` periodic timers | Driven by `playbackControllerProvider` + `onSleepTrackEnd` |
| **1E** | `ArtworkThumbnail.isValidCoverFile` (1,000 checks, 50 paths) | `40,681 µs` | `3,600 µs` (`50` disk checks) | **-91.2% (11.3x faster)**; bounded 2,048-entry LRU |
| **1E** | `SyncedLyricsView` active-line transitions (150 lines x 20 ticks) | `523 ms` | `514 ms` (`0` `stripEnhancedLrcTags` calls during transitions) | Regex stripping runs once per `LyricsResult` load |
| **1E** | `BackupSettingsScreen` 500-file cover scan on UI thread | `17,215 µs` UI thread block | `0 µs` UI thread block (`25,815 µs` off-thread `Isolate.run`) | Moved off UI thread |

### `RepaintBoundary` Measured Evidence (1E)
- **`ArtworkThumbnail` (60-item `ListView`):** `visible_rb=45`, `total_offset_layers=40`. Kept `RepaintBoundary` in `ArtworkThumbnail` to isolate `ClipRRect` + `Image` compositing from parent list/player rebuilds (250ms position ticks, hover states).
- **`SyncedLyricsView` (150 enhanced LRC lines, 20 transitions):** `rb_count=151`, `offset_layers=309`. Kept the outer `RepaintBoundary` around `ShaderMask` (`saveLayer` isolation) and kept per-line `RepaintBoundary` (`key: _lineKeys[index]`) so inactive lines do not re-rasterize when `AnimatedOpacity`/`AnimatedScale` animate the 2 transitioning lines.

---

## 2. Xiaomi 14T Pro ADB Verification Commands (Device Metrics: `PENDING`)

Run with a single physical Xiaomi 14T Pro connected over USB (`adb devices`):

| Scenario | Status | Commands |
|---|---|---|
| **Cold start** | `PENDING` | `adb shell am force-stop com.lirvelo.app`<br>`adb shell am start -W -n com.lirvelo.app/.MainActivity` |
| **Library scroll (profile FrameTiming)** | `PENDING` | `flutter drive --profile --no-pub -d <device-id> --driver=test_driver/perf_driver.dart --target=integration_test/perf_profile_test.dart --dart-define=PERF_TRACKS=10000` |
| **5,000-track queue & memory** | `PENDING` | `adb shell dumpsys meminfo com.lirvelo.app` (capture `Total PSS`, `Java Heap`, `Native Heap`, `Graphics` before/after queuing 5,000 tracks) |
| **Now Playing + Synced Lyrics GPU/CPU** | `PENDING` | `adb shell dumpsys gfxinfo com.lirvelo.app reset`<br>*(play track with enhanced LRC for 30s)*<br>`adb shell dumpsys gfxinfo com.lirvelo.app framestats`<br>`adb shell dumpsys cpuinfo \| findstr com.lirvelo.app` |
| **15m / 60m screen-off playback (battery & wakeups)** | `PENDING` | `adb shell dumpsys batterystats --reset`<br>*(start playback, turn screen off for 15m / 60m)*<br>`adb shell dumpsys batterystats com.lirvelo.app`<br>`adb shell dumpsys alarm \| findstr lirvelo` |

---

## 3. Per-Subphase Rollback Notes

- **1B (MediaSession queue windowing & `_trackToMediaItem`):**
  - Revert `lib/playback/lirvelo_audio_handler.dart` to restore full-queue `queue.add(...)` and synchronous `File.existsSync()`/`lengthSync()` in `_trackToMediaItem()`, and remove `test/playback/media_session_window_test.dart`.
- **1C (Split crash-consistent session persistence):**
  - Revert `lib/playback/playback_session.dart` and `lib/playback/playback_controller.dart`, and remove `test/playback/session_persistence_v1_5_test.dart`. Existing `.session.json` files remain readable because v1.5.0 keeps all v1.4.0 keys intact; `.session.pos.json` is simply ignored by v1.4.0 code.
- **1D (Native widget IPC gating & `SleepTimerController`):**
  - Revert `android/app/src/main/kotlin/com/lirvelo/app/widget/{LirveloWidgetUpdater.kt,LirveloWidgetBridgePlugin.kt,LirveloWidgetBase.kt}`, `lib/playback/{playback_backend.dart,just_audio_backend.dart,lirvelo_audio_handler.dart,playback_controller.dart,sleep_timer_controller.dart}`, and remove `LirveloWidgetUpdaterAndSignalTest.kt` + `test/playback/widget_progress_ipc_test.dart`.
- **1E (Artwork LRU, Lyrics pre-strip, Async Backup stats, Rust User-Agent):**
  - Revert `lib/ui/components/artwork_thumbnail.dart`, the 1-line invalidation hooks (`metadata_editor_dialog.dart`, `playlist_cover_service.dart`, `library_refresh.dart`, `library_controller.dart`), `lib/ui/now_playing/synced_lyrics_view.dart`, `lib/ui/settings/backup_settings_screen.dart`, and line 18 of `rust/src/api/metadata.rs`, and remove `test/ui/phase1_artwork_lyrics_backup_test.dart`.
