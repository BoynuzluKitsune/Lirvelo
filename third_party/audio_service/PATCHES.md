# Vendored `audio_service` Patches

- **Upstream package:** `audio_service` `0.18.19` (`https://github.com/ryanheise/audio_service`)
- **Wired via:** `dependency_overrides.audio_service.path = third_party/audio_service` in `pubspec.yaml`

## Modified / Added Files

1. **`android/src/main/java/com/ryanheise/audioservice/AudioService.java`**
   - **Pause wakelock release (`enterPlayingState` / `exitPlayingState` / `acquireWakeLock` / `releaseWakeLock` / `stop`):** Releases the partial wake lock immediately when playback pauses while keeping the foreground notification active, and avoids duplicate acquire/release transitions across notification and headset resumes.
   - **Android Auto / MediaBrowser caller validation (`onGetRoot`, `isTrustedBrowserInstall`):** Rejects untrusted third-party callers before exposing `BrowserRoot`, allowing only same-UID, system, and known trusted Android Auto / Bluetooth media controller signing certificates.
2. **`android/src/main/java/com/ryanheise/audioservice/BrowserAccess.java`** (Lirvelo addition)
   - Pure Java helper encapsulating UID, package, and SHA-256 signer verification for `AudioService.onGetRoot`.
3. **`android/src/main/java/com/ryanheise/audioservice/AudioServicePlaybackLifecycle.java`** (Lirvelo addition, Phase 0.5B)
   - Pure Java state machine encapsulating `playing`, `processingState`, and `notificationCreated` transitions for `AudioService.setState`, separating transition decisions from Android wake lock and foreground service side effects.

## Regression Tests

- `python tool/test_audio_service_wakelock.py` (compiles and verifies `AudioService.java` + `AudioServicePlaybackLifecycle.java` pause/resume/idle/stop wakelock transitions)
- `android/app/src/test/kotlin/com/lirvelo/app/AudioServicePlaybackLifecycleTest.kt` (unit tests for `AudioServicePlaybackLifecycle`)
- `android/app/src/test/kotlin/com/lirvelo/app/BrowserAccessTest.kt` (unit tests for `BrowserAccess` caller allowlist)

## Upgrade Procedure

1. Diff upstream `audio_service` `0.18.19` against the target version.
2. Copy the new upstream sources into `third_party/audio_service/` while retaining `BrowserAccess.java`, `AudioServicePlaybackLifecycle.java`, and `PATCHES.md`.
3. Re-apply the `AudioServicePlaybackLifecycle`, wake lock release, and `onGetRoot` `BrowserAccess` hunks to `AudioService.java`.
4. Update the version pin in `pubspec.yaml` and run:
   - `python tool/test_audio_service_wakelock.py`
   - `.\android\gradlew.bat -p android testDebugUnitTest`
   - `flutter analyze --no-pub lib test`
   - `flutter test --no-pub --reporter compact`
