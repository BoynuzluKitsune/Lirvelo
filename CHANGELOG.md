# Changelog

## [1.5.1]

### Core stability & reliability

- **Library scanning:** Prevented empty incremental no-op scans from wiping available tracks, added two-phase `scanId` commit/discard around MediaStore queries, tracked per-volume MediaStore version and generation on Android 11+, and preserved newer search results across scan completion reloads.
- **Playback engine:** Eliminated `_serializeTransition` reentrancy deadlocks and made `pause()`/`stop()` immediate, wrapped seeks in `_safeSeek` with error-stream/timeout recovery, unified play-intent revisions across focus/error transitions, fixed `RepeatMode.one` corrupt-track loops, added a 10-minute idle-pause wake-lock/foreground release timer, serialized safe Audio Offload swaps and queue mutations, and guarded audio-focus denial and init/dispose races.
- **Platform & UI reliability:** Applied ReplayGain on restored first tracks, guarded `MainActivity` channel cleanup and pending `MethodChannel.Result` completion on destroy, offloaded `LirveloWidgetBase.onUpdate()` off the main thread with safe `goAsync()` handling, capped notification permission prompts to once per session, sanitized paths with spaces in `AppLogger`, and persisted equalizer slider changes on `onChangeEnd` / dialog dispose.

### Desktop & Now Playing UX

- **Default style:** Set `Ambient Mesh` as the default Now Playing style for fresh installs and resets while preserving existing preferences and legacy numeric/string backups.
- **Desktop sidebar continuity:** Added subtle, zero-ticker per-style atmospheric backgrounds to the desktop right sidebar (`DesktopRightPanel`), respecting Reduce Motion and high-contrast accessibility.
- **External links:** Fixed `openExternalUrl` dispatch on Windows (`com.lirvelo.app/desktop` with strict HTTPS allowlisting and `ShellExecuteW` status checks) and added a copy-link fallback toast when launching fails.
- **Minimalist desktop lyrics states:** Centered the desktop empty/instrumental lyrics view, moved lyrics actions to a top-right menu, and strictly distinguished loading, instrumental, error (with Retry), online-consent-off, and not-found states.
- **Keyboard shortcuts & volume:** Added arrow-key track navigation (repeat-blocked), arrow-key in-app volume (`±5%`, repeat-enabled), `M`, `Space`, and `Esc` in desktop expanded Now Playing alongside a shared in-app volume/mute control across all five styles.

## [1.5.0]

### Windows desktop

- Install the x64 player with a single WPF Setup executable. Add local folders by dragging them into the window and browse the queue and synced lyrics alongside your library.
- Adjust playback with libmpv, FFmpeg equalizer filters and ReplayGain. Control music through Windows System Media Transport Controls (SMTC) and optionally keep playback running in the system tray.

### Android and Windows

- Choose from five Now Playing layouts on both platforms — Classic, Full Bleed, Minimal Focus, Lyrics First and Ambient Mesh.
- Save playback position separately from the full queue and keep compatibility with older sessions.

### Android

- Redesigned all five home-screen widgets with updated previews and Turkish and English labels.
- Reduced widget progress updates, bounded the media session queue and tuned local playback buffering. Added memory-pressure handling and incremental MediaStore scanning.
