# Changelog

## [1.6.1] - 2026-12-23

### Security, reliability, and performance

- Hardened Android Auto / `MediaBrowserServiceCompat` access with caller UID, package, and signer verification in `BrowserAccess`.
- Added per-scan folder cover caching (including negative entries) with filename-first matching before `symlink_metadata`, plus bounded image header dimension checks (`4096 px` / `16M px` / `80 MiB`) and single-flight cover decode deduplication.
- Removed synchronous `existsSync()` / `lengthSync()` checks from `ArtworkThumbnail` and `PlaylistCoversState`, moved Android Auto browse pagination to SQLite (`LIMIT` / `OFFSET` with duplicate playlist occurrence tracking), and replaced full-library scan on external audio open with single-row `find_track_by_path`.
- Eliminated leaked `_disposedSignal` seek callbacks, completed all queued jump waiters cleanly on `dispose()`, fixed Windows EQ `A -> B -> A` debounce ordering, re-read live position/identity/intent after Android Audio Offload swap, switched play stats to real elapsed playback deltas, and rescheduled the 10-minute idle timer if queue sync is active.

### Platform parity, backup, and cleanup

- Added Windows single-instance external audio forwarding over validated UTF-16 `WM_COPYDATA` messages.
- Unified `LibraryQueryPolicy` (minimum duration, excluded folders, duplicate hiding) across library views and Android Auto browsing/search.
- Hardened Android audio focus ownership (`handleAudioSessionActivation: false`) so real `AudioSession.setActive(true)` failures block unintended playback.
- Supported mixed-queue session persistence (persisting `id >= 0` tracks with remapped active index while keeping pure external sessions from overwriting the saved library queue).
- Upgraded Backup & Restore with Android SAF / Windows Save As & Open File pickers, included-data summary before export, backup file selection and content preview before restore, automatic local pre-restore safety backup, and stale metadata cover cleanup.
- Added `PATCHES.md` maintenance documentation for vendored `audio_service` and `just_audio_media_kit`, removed unreferenced dead code (`LyricsController.clearAll`, `LibraryFilterController.toggleExcludedFolder`), and added missing wakelock, rapid-transition, and Windows rapid-skip checks to CI.

## [1.6.0] - 2026-12-19

### Android Auto and opening audio files

- Browse Songs, Albums, Artists, Playlists, Favorites and Recently Played in Android Auto. Search the local library by song, album or artist and start playback from a voice query. Selecting a song keeps its surrounding queue.
- Open audio from Android file managers and other apps via `ACTION_VIEW`, or pass a local audio file to the Windows executable. Lirvelo reuses matching library tracks and plays other files temporarily without importing them or replacing the saved session.

### Playback and library reliability

- Android incremental scans now commit or discard MediaStore changes in two phases. An empty incremental result checks `count_available_tracks` before skipping a full scan.
- SQLite writes stay bounded to 500 tracks per transaction. Scans apply parsed tracks in provider order, preserve committed batches after a failure and check for cancellation before committing missing-track updates and deletions.
- Playback recovers from seek errors and timeouts through `_safeSeek`. Play-intent revisions protect `_wantsPlayback` during interruptions, and a `RepeatMode.one` guard stops retries on corrupt tracks.
- Pausing immediately releases the playback wake lock; staying paused for ten minutes releases idle player resources. Failed Android Audio Offload changes roll back atomically, restored tracks receive ReplayGain immediately, and equalizer changes persist when a drag ends or the dialog closes.
- Android widgets update asynchronously. Activity cleanup releases pending channel requests without detaching a newer owner.
- Rapid skips on Windows coalesce into the latest requested transition. Lirvelo rechecks the libmpv filename before confirming the displayed track.
- Split the playback handler, Rust library and Android activity into focused modules for playback, scanning, metadata, permissions and file handling.

### Desktop and visual updates

- Ambient Mesh is the default for new installations and resets. Existing style choices are preserved. The desktop right sidebar follows the active style.
- Show or hide lyrics in all five desktop Now Playing styles. Empty and instrumental lyrics views use a simpler layout with actions in the corner.
- Use the arrow keys to change tracks or adjust the shared in-app volume. About links on Android and Windows offer a copy fallback if the browser cannot open them.
- Android and Windows icons now share the same logo artwork, with pixel-identical 48 px and 96 px tiles. The Android splash screen uses the same mark. Artwork shadows and circular playback controls follow their visible edges.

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
