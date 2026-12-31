# Privacy Policy

Lirvelo is an offline-first music player for Android and Windows. It has no user accounts, ads, analytics, or crash telemetry.

## Fonts and Bundled Assets

All 11 font families are bundled locally. Runtime font fetching is disabled (`GoogleFonts.config.allowRuntimeFetching = false`).

## Explicit Online Consent

Network access for optional features is controlled by the in-app **Online Access** consent preference (`online_consent_granted`), which defaults to **off**.

- Both the Dart layer (`ConsentHttpOverrides`) and the Rust core (`require_online_consent()`) block outbound requests when consent is off or when a URL does not use `https://`.
- Restoring a backup cannot silently turn online consent on (`BackupValidator` allows restoring `online_consent_granted` only when it is `false`).
- You can withdraw consent at any time in **Settings**.

## Optional Network Requests

Requests below occur only after you enable online consent and trigger the corresponding feature:

- **Lyrics lookup:** Lirvelo checks embedded tags and local `.lrc` files first. When online lookup or batch fetching runs, track title, artist, album, and duration may be sent over HTTPS to **LRCLIB**, **KuGou**, **NetEase Cloud Music**, **QQ Music**, and **Musixmatch**. Manual lyrics search can also query **Genius** (`genius.com`).
- **Metadata and cover art:** Embedded and folder artwork are read locally. When you manually search for track metadata or artwork online, Lirvelo queries **MusicBrainz** (`musicbrainz.org`, redirects disabled) and downloads artwork only from allowed HTTPS hosts (**Cover Art Archive** / **Internet Archive**: `coverartarchive.org`, `archive.org`, `*.archive.org`).
- **Playlist link import:** Local playlist imports (`.m3u`, `.m3u8`, `.pls`, `.csv`, `.xspf`, `.jspf`) stay completely offline. When you paste an online playlist URL, Lirvelo sends SSRF-guarded HTTPS requests (port 443, global IP check, no proxy) only to allowed hosts: **Spotify** (`open.spotify.com` embed page) and **YouTube / YouTube Music** (`youtube.com`, `www.youtube.com`, `music.youtube.com`, `youtu.be`).
- **External links:** GitHub and Buy Me a Coffee links in About/Support open in your external browser only when you tap or click them.

When you use an optional online feature or open an external link, the destination service receives your IP address, standard HTTP headers (including the Lirvelo `User-Agent`), and the query sent to it under that service's own privacy policy.

## Local Storage and Backups

The following data stays on your device inside the application support directory:

- `lirvelo.db`: indexed track paths, tags, favorites, playlists, play counts/history, and cached lyrics.
- `lirvelo.db.session.json` and `lirvelo.db.session.pos.json`: playback queue and resume position.
- `cache/covers/`, `playlist_covers/`, and `track_covers/`: cached and user-selected artwork.
- Application preferences (`SharedPreferences`), including theme, playback, and library filter settings.

Library backups (local backups, pre-restore safety backups, and SAF / Save As exports) are saved as **unencrypted JSON files** and do not include your audio files.

### Android Permissions

- `READ_MEDIA_AUDIO` / `READ_EXTERNAL_STORAGE` (API 32 and below): read local audio files.
- `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_MEDIA_PLAYBACK`, `WAKE_LOCK`: background playback.
- `POST_NOTIFICATIONS` (optional): playback notification controls.
- `INTERNET`, `ACCESS_NETWORK_STATE`: used only for the optional, consent-gated HTTPS features listed above.

## Data Control and Deletion

Lirvelo does not delete your local music files. Within the app, you can clear the cover cache, edit or remove playlists and favorites, and turn off online consent.

- **Android:** Clearing app storage or uninstalling Lirvelo deletes its internal database, cached artwork, preferences, and app-owned backups. Files you exported to an external location via SAF remain until you delete them.
- **Windows:** Uninstalling removes the program files tracked by the installer manifest. User data in the application support directory and any exported backup files remain on disk until you remove them manually.
