use crate::api::library::{get_connection, normalize_for_search, validate_safe_file_path};
use rusqlite::{params, OptionalExtension, Transaction};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

const MAX_BACKUP_FILE_BYTES: u64 = 10 * 1024 * 1024; // 10 MiB
const MAX_BACKUP_COLLECTION_ENTRIES: usize = 50_000;
const MAX_BACKUP_PLAYLISTS: usize = 2_000;
const MAX_BACKUP_TRACKS_PER_PLAYLIST: usize = 20_000;
const BACKUP_SIZE_LIMIT: &str = "BACKUP_LIBRARY_SIZE_LIMIT";
const BACKUP_COUNT_LIMIT: &str = "BACKUP_LIBRARY_COUNT_LIMIT";
// Keep IDs exact in JSON consumers and leave headroom in SQLite's AUTOINCREMENT counters.
const MAX_BACKUP_ID: i64 = (1 << 53) - 1;
static BACKUP_TEMP_SEQUENCE: AtomicU64 = AtomicU64::new(0);

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FavoriteBackupItem {
    pub path: String,
    pub title: String,
    pub artist: Option<String>,
    pub added_at: i64,
    #[serde(default)]
    pub duration_ms: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BackupTrackRef {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub entry_id: Option<i64>,
    pub path: String,
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub artist: Option<String>,
    #[serde(default)]
    pub duration_ms: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlaylistBackupItem {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<i64>,
    pub name: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub track_paths: Vec<String>,
    #[serde(default)]
    pub tracks: Vec<BackupTrackRef>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlayStatBackupItem {
    pub path: String,
    pub play_count: i64,
    pub last_played: Option<i64>,
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub artist: Option<String>,
    #[serde(default)]
    pub duration_ms: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AppBackupPayload {
    pub version: u32,
    pub exported_at: i64,
    pub favorites: Vec<FavoriteBackupItem>,
    pub playlists: Vec<PlaylistBackupItem>,
    pub play_stats: Vec<PlayStatBackupItem>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Default, Serialize, Deserialize)]
struct RestoreSummary {
    unmatched_track_references: usize,
}

fn validate_backup_counts(payload: &AppBackupPayload) -> Result<(), String> {
    if payload.favorites.len() > MAX_BACKUP_COLLECTION_ENTRIES
        || payload.play_stats.len() > MAX_BACKUP_COLLECTION_ENTRIES
        || payload.playlists.len() > MAX_BACKUP_PLAYLISTS
        || payload.playlists.iter().any(|playlist| {
            playlist.tracks.len() > MAX_BACKUP_TRACKS_PER_PLAYLIST
                || playlist.track_paths.len() > MAX_BACKUP_TRACKS_PER_PLAYLIST
        })
    {
        return Err(BACKUP_COUNT_LIMIT.into());
    }
    Ok(())
}

fn validate_v2_playlists(playlists: &[PlaylistBackupItem]) -> Result<(), String> {
    let mut playlist_ids = HashSet::new();
    let mut entry_ids = HashSet::new();
    for playlist in playlists {
        playlist
            .id
            .filter(|id| (1..=MAX_BACKUP_ID).contains(id) && playlist_ids.insert(*id))
            .ok_or("Missing or duplicate backup playlist ID")?;
        if playlist.name.trim().is_empty()
            || playlist.name.len() > 200
            || !playlist.track_paths.is_empty()
        {
            return Err("Invalid backup playlist".into());
        }
        for entry in &playlist.tracks {
            entry
                .entry_id
                .filter(|id| (1..=MAX_BACKUP_ID).contains(id) && entry_ids.insert(*id))
                .ok_or("Missing or duplicate backup playlist entry ID")?;
            if entry.path.trim().is_empty() || entry.path.contains('\0') {
                return Err("Invalid backup playlist track path".into());
            }
        }
    }
    Ok(())
}

fn encode_backup(payload: &AppBackupPayload) -> Result<Vec<u8>, String> {
    validate_backup_counts(payload)?;
    if payload.version == 2 {
        validate_v2_playlists(&payload.playlists)?;
    }
    let json = serde_json::to_vec_pretty(payload).map_err(|e| e.to_string())?;
    if json.len() as u64 > MAX_BACKUP_FILE_BYTES {
        return Err(BACKUP_SIZE_LIMIT.into());
    }
    Ok(json)
}

fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64
}

pub fn export_backup_json(db_path: String, output_file_path: String) -> Result<(), String> {
    let out_path = validate_safe_file_path(&output_file_path, Some("json"))?;
    let conn = get_connection(&db_path)?;

    // Keep all reads on one SQLite snapshot. Release it before encoding or I/O.
    let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
    let payload = read_backup_snapshot(&tx)?;
    tx.commit().map_err(|e| e.to_string())?;
    let json = encode_backup(&payload)?;
    write_backup_atomically(&out_path, |file| file.write_all(&json)).map_err(|e| e.to_string())
}

fn read_backup_snapshot(conn: &Transaction<'_>) -> Result<AppBackupPayload, String> {
    // Favorites
    let mut fav_stmt = conn
        .prepare("SELECT t.path, t.title, t.artist, f.added_at, t.duration_ms FROM favorites f JOIN tracks t ON t.id = f.track_id")
        .map_err(|e| e.to_string())?;
    let fav_rows = fav_stmt
        .query_map([], |r| {
            Ok(FavoriteBackupItem {
                path: r.get(0)?,
                title: r.get(1)?,
                artist: r.get(2)?,
                added_at: r.get(3)?,
                duration_ms: r.get(4)?,
            })
        })
        .map_err(|e| e.to_string())?;
    let favorites: Vec<FavoriteBackupItem> = fav_rows
        .collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())?;

    // Playlists
    let mut pl_stmt = conn
        .prepare("SELECT id, name FROM playlists ORDER BY id")
        .map_err(|e| e.to_string())?;
    let pl_rows = pl_stmt
        .query_map([], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)))
        .map_err(|e| e.to_string())?;

    let mut playlists = Vec::new();
    for pl_res in pl_rows {
        let (pl_id, pl_name) = pl_res.map_err(|e| e.to_string())?;
        let mut tr_stmt = conn
            .prepare("SELECT t.path, t.title, t.artist, t.duration_ms, pe.entry_id FROM playlist_entries pe JOIN tracks t ON t.id = pe.track_id WHERE pe.playlist_id = ?1 ORDER BY pe.position")
            .map_err(|e| e.to_string())?;
        let tr_rows = tr_stmt
            .query_map([pl_id], |r| {
                Ok(BackupTrackRef {
                    entry_id: Some(r.get(4)?),
                    path: r.get(0)?,
                    title: r.get(1)?,
                    artist: r.get(2)?,
                    duration_ms: r.get(3)?,
                })
            })
            .map_err(|e| e.to_string())?;
        let tracks: Vec<BackupTrackRef> = tr_rows
            .collect::<Result<Vec<_>, _>>()
            .map_err(|e| e.to_string())?;
        playlists.push(PlaylistBackupItem {
            id: Some(pl_id),
            name: pl_name,
            track_paths: Vec::new(),
            tracks,
        });
    }

    // Play Stats
    let mut ps_stmt = conn
        .prepare("SELECT t.path, p.play_count, p.last_played, t.title, t.artist, t.duration_ms FROM play_stats p JOIN tracks t ON t.id = p.track_id")
        .map_err(|e| e.to_string())?;
    let ps_rows = ps_stmt
        .query_map([], |r| {
            Ok(PlayStatBackupItem {
                path: r.get(0)?,
                play_count: r.get(1)?,
                last_played: r.get(2)?,
                title: r.get(3)?,
                artist: r.get(4)?,
                duration_ms: r.get(5)?,
            })
        })
        .map_err(|e| e.to_string())?;
    let play_stats: Vec<PlayStatBackupItem> = ps_rows
        .collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())?;

    Ok(AppBackupPayload {
        version: 2,
        exported_at: now(),
        favorites,
        playlists,
        play_stats,
    })
}

fn write_backup_atomically(
    destination: &Path,
    write: impl FnOnce(&mut File) -> io::Result<()>,
) -> io::Result<()> {
    if !destination.is_absolute() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "Backup destination must be absolute",
        ));
    }
    match fs::symlink_metadata(destination) {
        Ok(metadata) if !metadata.is_file() => {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "Backup destination must be a regular non-symlink file",
            ));
        }
        Err(error) if error.kind() != io::ErrorKind::NotFound => return Err(error),
        _ => {}
    }
    let seq = BACKUP_TEMP_SEQUENCE.fetch_add(1, Ordering::Relaxed);
    let temp = destination.with_extension(format!("json.{}.{seq}.tmp", std::process::id()));
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temp)?;
    let written = write(&mut file).and_then(|()| file.sync_all());
    drop(file);
    let result = written.and_then(|()| fs::rename(&temp, destination));
    if result.is_err() {
        let _ = fs::remove_file(temp);
    }
    result
}

fn read_backup_bytes(input: &Path) -> Result<Vec<u8>, String> {
    if !input.is_absolute()
        || !fs::symlink_metadata(input)
            .map_err(|e| e.to_string())?
            .is_file()
    {
        return Err("Backup path must be an absolute regular non-symlink file".to_string());
    }
    let file = File::open(input).map_err(|e| e.to_string())?;
    let meta = file.metadata().map_err(|e| e.to_string())?;
    if !meta.is_file() || meta.len() == 0 || meta.len() > MAX_BACKUP_FILE_BYTES {
        return Err("Backup file size is outside allowed bounds (1B..10MB)".to_string());
    }
    let mut bytes = Vec::with_capacity(meta.len() as usize);
    file.take(MAX_BACKUP_FILE_BYTES + 1)
        .read_to_end(&mut bytes)
        .map_err(|e| e.to_string())?;
    if bytes.is_empty() || bytes.len() as u64 > MAX_BACKUP_FILE_BYTES {
        return Err("Backup file size is outside allowed bounds (1B..10MB)".to_string());
    }
    Ok(bytes)
}

fn normalize_backup_key(input: &str) -> String {
    normalize_for_search(input)
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

type MetaTrackMap = HashMap<(String, String), Vec<(i64, Option<i64>)>>;

struct BackupTrackIndex {
    path_map: HashMap<String, i64>,
    meta_map: MetaTrackMap,
}

impl BackupTrackIndex {
    fn load(tx: &rusqlite::Transaction<'_>) -> Result<Self, String> {
        let mut stmt = tx
            .prepare("SELECT id, path, title, artist, duration_ms FROM tracks")
            .map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map([], |r| {
                Ok((
                    r.get::<_, i64>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, String>(2)?,
                    r.get::<_, Option<String>>(3)?,
                    r.get::<_, Option<i64>>(4)?,
                ))
            })
            .map_err(|e| e.to_string())?;

        let mut path_map = HashMap::new();
        let mut meta_map: MetaTrackMap = HashMap::new();

        for row in rows {
            let (id, path, title, artist, duration_ms) = row.map_err(|e| e.to_string())?;
            path_map.insert(path, id);
            let norm_title = normalize_backup_key(&title);
            let norm_artist = artist
                .as_deref()
                .map(normalize_backup_key)
                .unwrap_or_default();
            if !norm_title.is_empty() {
                meta_map
                    .entry((norm_title, norm_artist))
                    .or_default()
                    .push((id, duration_ms));
            }
        }

        Ok(Self { path_map, meta_map })
    }

    fn resolve(
        &self,
        path: &str,
        title: Option<&str>,
        artist: Option<&str>,
        duration_ms: Option<i64>,
        require_unique: bool,
    ) -> Option<i64> {
        if let Some(&id) = self.path_map.get(path) {
            return Some(id);
        }

        let norm_title = title.map(normalize_backup_key).unwrap_or_default();
        if norm_title.is_empty() {
            return None;
        }
        let norm_artist = artist.map(normalize_backup_key).unwrap_or_default();
        let candidates = self.meta_map.get(&(norm_title, norm_artist.clone()))?;

        if let Some(target_dur) = duration_ms.filter(|&d| d > 0) {
            let mut best: Option<(i64, i64)> = None;
            let mut tied = false;
            for &(id, cand_dur) in candidates {
                if let Some(d) = cand_dur.filter(|&v| v > 0) {
                    let diff = (d - target_dur).abs();
                    if diff <= 2_000 && best.is_none_or(|(_, best_diff)| diff < best_diff) {
                        best = Some((id, diff));
                        tied = false;
                    } else if best.is_some_and(|(_, best_diff)| diff == best_diff) {
                        tied = true;
                    }
                }
            }
            if let Some((id, _)) = best.filter(|_| !require_unique || !tied) {
                return Some(id);
            }
        } else if !norm_artist.is_empty() && candidates.len() == 1 {
            return Some(candidates[0].0);
        }

        None
    }
}

pub fn import_backup_json(
    db_path: String,
    input_file_path: String,
    allow_playlist_replacement: bool,
) -> Result<String, String> {
    let in_path = validate_safe_file_path(&input_file_path, Some("json"))?;
    let json = read_backup_bytes(&in_path)?;
    let payload: AppBackupPayload =
        serde_json::from_slice(&json).map_err(|e| format!("Invalid backup JSON: {e}"))?;

    if !matches!(payload.version, 1 | 2) {
        return Err(format!(
            "Unsupported backup schema version: {}",
            payload.version
        ));
    }
    validate_backup_counts(&payload)?;
    if payload.version == 2 {
        validate_v2_playlists(&payload.playlists)?;
    }
    let mut summary = RestoreSummary::default();

    let conn = get_connection(&db_path)?;
    let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
    let track_index = BackupTrackIndex::load(&tx)?;
    if payload.version == 2 {
        restore_v2_playlists(
            &tx,
            &track_index,
            &payload.playlists,
            allow_playlist_replacement,
            &mut summary,
        )?;
    } else {
        restore_legacy_playlists(&tx, &track_index, payload.playlists, &mut summary)?;
    }

    // Restore Favorites
    for fav in payload.favorites {
        if fav.path.trim().is_empty() || fav.path.contains('\0') {
            summary.unmatched_track_references += 1;
            continue;
        }
        let track_id = track_index.resolve(
            &fav.path,
            Some(&fav.title),
            fav.artist.as_deref(),
            fav.duration_ms,
            payload.version == 2,
        );
        if let Some(id) = track_id {
            tx.execute(
                "INSERT INTO favorites(track_id, added_at) VALUES(?1, ?2) ON CONFLICT(track_id) DO NOTHING",
                rusqlite::params![id, fav.added_at],
            )
            .map_err(|e| e.to_string())?;
        } else {
            summary.unmatched_track_references += 1;
        }
    }

    // Restore Play Stats
    for ps in payload.play_stats {
        if ps.path.trim().is_empty() || ps.path.contains('\0') {
            summary.unmatched_track_references += 1;
            continue;
        }
        if ps.play_count < 0 {
            continue;
        }
        let track_id = track_index.resolve(
            &ps.path,
            ps.title.as_deref(),
            ps.artist.as_deref(),
            ps.duration_ms,
            payload.version == 2,
        );
        if let Some(id) = track_id {
            tx.execute(
                "INSERT INTO play_stats(track_id, play_count, last_played) VALUES(?1, ?2, ?3)
                 ON CONFLICT(track_id) DO UPDATE SET
                     play_count = max(play_stats.play_count, excluded.play_count),
                     last_played = CASE
                         WHEN play_stats.last_played IS NULL THEN excluded.last_played
                         WHEN excluded.last_played IS NULL THEN play_stats.last_played
                         ELSE max(play_stats.last_played, excluded.last_played)
                     END",
                params![id, ps.play_count, ps.last_played],
            )
            .map_err(|e| e.to_string())?;
        } else {
            summary.unmatched_track_references += 1;
        }
    }

    tx.commit().map_err(|e| e.to_string())?;
    serde_json::to_string(&summary).map_err(|e| e.to_string())
}

fn restore_v2_playlists(
    tx: &Transaction<'_>,
    tracks: &BackupTrackIndex,
    playlists: &[PlaylistBackupItem],
    allow_replacement: bool,
    summary: &mut RestoreSummary,
) -> Result<(), String> {
    for playlist in playlists {
        let id = playlist.id.ok_or("Missing backup playlist ID")?;

        let existing: Option<String> = tx
            .query_row("SELECT name FROM playlists WHERE id = ?1", [id], |row| {
                row.get(0)
            })
            .optional()
            .map_err(|e| e.to_string())?;
        if existing.as_ref().is_some_and(|name| *name != playlist.name) {
            return Err(format!(
                "Backup playlist ID {id} belongs to a different local playlist"
            ));
        }
        let mut entries = Vec::with_capacity(playlist.tracks.len());
        for entry in &playlist.tracks {
            let entry_id = entry.entry_id.ok_or("Missing backup playlist entry ID")?;
            if let Some(track_id) = tracks.resolve(
                &entry.path,
                entry.title.as_deref(),
                entry.artist.as_deref(),
                entry.duration_ms,
                true,
            ) {
                entries.push((entry_id, track_id));
            } else {
                summary.unmatched_track_references += 1;
            }
        }
        if existing.is_some() && !allow_replacement {
            let restored: HashMap<_, _> = entries.iter().copied().collect();
            let mut stmt = tx
                .prepare("SELECT entry_id,track_id FROM playlist_entries WHERE playlist_id = ?1")
                .map_err(|e| e.to_string())?;
            let rows = stmt
                .query_map([id], |r| {
                    Ok((r.get::<_, i64>(0)?, r.get::<_, Option<i64>>(1)?))
                })
                .map_err(|e| e.to_string())?;
            for row in rows {
                let (entry, track) = row.map_err(|e| e.to_string())?;
                if track.is_none() || restored.get(&entry).copied() != track {
                    return Err(format!(
                        "BACKUP_PLAYLIST_REPLACEMENT_REQUIRED: {}",
                        playlist.name
                    ));
                }
            }
        }
        let ts = now();
        tx.execute(
            "INSERT INTO playlists(id, name, created_at, updated_at) VALUES(?1, ?2, ?3, ?3)
             ON CONFLICT(id) DO UPDATE SET updated_at = excluded.updated_at",
            params![id, playlist.name, ts],
        )
        .map_err(|e| e.to_string())?;
        tx.execute("DELETE FROM playlist_entries WHERE playlist_id = ?1", [id])
            .map_err(|e| e.to_string())?;
        let mut insert = tx
            .prepare(
                "INSERT INTO playlist_entries(entry_id, playlist_id, position, track_id)
             VALUES(?1, ?2, ?3, ?4)",
            )
            .map_err(|e| e.to_string())?;
        for (position, (entry_id, track_id)) in entries.into_iter().enumerate() {
            insert
                .execute(params![entry_id, id, position as i64, track_id])
                .map_err(|e| format!("Could not restore playlist entry {entry_id}: {e}"))?;
        }
    }
    Ok(())
}

fn restore_legacy_playlists(
    tx: &Transaction<'_>,
    track_index: &BackupTrackIndex,
    playlists: Vec<PlaylistBackupItem>,
    summary: &mut RestoreSummary,
) -> Result<(), String> {
    let mut names = HashSet::new();
    for pl in playlists {
        let clean_name = pl.name.trim();
        if clean_name.is_empty() || clean_name.len() > 200 {
            continue;
        }
        let ts = now();
        let mut matches = tx
            .prepare("SELECT id FROM playlists WHERE name = ?1 COLLATE NOCASE LIMIT 2")
            .map_err(|e| e.to_string())?;
        let mut rows = matches.query([clean_name]).map_err(|e| e.to_string())?;
        let existing_pl_id: Option<i64> = rows
            .next()
            .map_err(|e| e.to_string())?
            .map(|row| row.get(0))
            .transpose()
            .map_err(|e| e.to_string())?;
        if rows.next().map_err(|e| e.to_string())?.is_some()
            || !names.insert(clean_name.to_ascii_lowercase())
        {
            return Err(format!("LEGACY_PLAYLIST_NAME_CONFLICT: {clean_name}"));
        }
        drop(rows);

        let (pl_id, mut existing_tracks, mut max_pos, was_existing) = if let Some(id) =
            existing_pl_id
        {
            let existing: HashSet<i64> = {
                let mut stmt = tx
                    .prepare("SELECT track_id FROM playlist_entries WHERE playlist_id = ?1")
                    .map_err(|e| e.to_string())?;
                let rows = stmt
                    .query_map([id], |r| r.get(0))
                    .map_err(|e| e.to_string())?;
                rows.collect::<Result<_, _>>().map_err(|e| e.to_string())?
            };
            let max_p: i64 = tx
                    .query_row(
                        "SELECT COALESCE(MAX(position), -1) FROM playlist_entries WHERE playlist_id = ?1",
                        [id],
                        |r| r.get(0),
                    )
                    .map_err(|e| e.to_string())?;
            (id, existing, max_p, true)
        } else {
            tx.execute(
                "INSERT INTO playlists(name, created_at, updated_at) VALUES(?1, ?2, ?3)",
                rusqlite::params![clean_name, ts, ts],
            )
            .map_err(|e| e.to_string())?;
            (tx.last_insert_rowid(), HashSet::new(), -1i64, false)
        };

        let refs: Vec<BackupTrackRef> = if !pl.tracks.is_empty() {
            pl.tracks
        } else {
            pl.track_paths
                .into_iter()
                .map(|path| BackupTrackRef {
                    entry_id: None,
                    path,
                    title: None,
                    artist: None,
                    duration_ms: None,
                })
                .collect()
        };

        let mut added_count: u32 = 0;
        for tr in refs {
            if tr.path.trim().is_empty() || tr.path.contains('\0') {
                summary.unmatched_track_references += 1;
                continue;
            }
            let track_id = track_index.resolve(
                &tr.path,
                tr.title.as_deref(),
                tr.artist.as_deref(),
                tr.duration_ms,
                false,
            );
            if let Some(id) = track_id {
                if existing_tracks.insert(id) {
                    max_pos += 1;
                    tx.execute(
                        "INSERT INTO playlist_entries(playlist_id, position, track_id) VALUES(?1, ?2, ?3) ON CONFLICT DO NOTHING",
                        rusqlite::params![pl_id, max_pos, id],
                    )
                    .map_err(|e| e.to_string())?;
                    added_count += 1;
                }
            } else {
                summary.unmatched_track_references += 1;
            }
        }

        if was_existing && added_count > 0 {
            tx.execute(
                "UPDATE playlists SET updated_at = ?1 WHERE id = ?2",
                rusqlite::params![ts, pl_id],
            )
            .map_err(|e| e.to_string())?;
        }
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    struct BackupTestDir(std::path::PathBuf);

    impl BackupTestDir {
        fn new() -> Self {
            let sequence = BACKUP_TEMP_SEQUENCE.fetch_add(1, Ordering::Relaxed);
            let path = std::env::temp_dir().join(format!(
                "lirvelo-test-backup-{}-{sequence}",
                std::process::id()
            ));
            fs::create_dir(&path).unwrap();
            Self(path)
        }

        fn path(&self) -> &Path {
            &self.0
        }
    }

    impl Drop for BackupTestDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn backup_accepts_exact_byte_limit_and_rejects_one_extra_byte() {
        let mut payload = AppBackupPayload {
            version: 2,
            exported_at: 0,
            favorites: vec![FavoriteBackupItem {
                path: "/track.flac".into(),
                title: String::new(),
                artist: None,
                added_at: 0,
                duration_ms: None,
            }],
            playlists: vec![],
            play_stats: vec![],
        };
        let overhead = encode_backup(&payload).unwrap().len();
        payload.favorites[0].title = "x".repeat(MAX_BACKUP_FILE_BYTES as usize - overhead);
        let bytes = encode_backup(&payload).unwrap();
        assert_eq!(bytes.len() as u64, MAX_BACKUP_FILE_BYTES);
        let dir = BackupTestDir::new();
        let file = dir.path().join("backup.json");
        fs::write(&file, bytes).unwrap();
        assert_eq!(
            read_backup_bytes(&file).unwrap().len() as u64,
            MAX_BACKUP_FILE_BYTES
        );

        payload.favorites[0].title.push('x');
        assert_eq!(encode_backup(&payload).unwrap_err(), BACKUP_SIZE_LIMIT);
        OpenOptions::new()
            .append(true)
            .open(&file)
            .unwrap()
            .write_all(b" ")
            .unwrap();
        assert!(read_backup_bytes(&file).is_err());
    }

    #[test]
    fn backup_count_limits_accept_exact_boundary_only() {
        let mut payload = AppBackupPayload {
            version: 2,
            exported_at: 0,
            favorites: vec![],
            playlists: vec![],
            play_stats: vec![],
        };
        let playlist = PlaylistBackupItem {
            id: Some(1),
            name: "Mix".into(),
            track_paths: vec![],
            tracks: vec![],
        };
        payload
            .playlists
            .resize(MAX_BACKUP_PLAYLISTS, playlist.clone());
        assert!(validate_backup_counts(&payload).is_ok());
        payload.playlists.push(playlist);
        assert_eq!(
            validate_backup_counts(&payload).unwrap_err(),
            BACKUP_COUNT_LIMIT
        );
        payload.playlists.truncate(1);

        let track = BackupTrackRef {
            entry_id: Some(1),
            path: "/track.flac".into(),
            title: None,
            artist: None,
            duration_ms: None,
        };
        payload.playlists[0]
            .tracks
            .resize(MAX_BACKUP_TRACKS_PER_PLAYLIST, track.clone());
        assert!(validate_backup_counts(&payload).is_ok());
        payload.playlists[0].tracks.push(track);
        assert_eq!(encode_backup(&payload).unwrap_err(), BACKUP_COUNT_LIMIT);
        payload.playlists[0].tracks.clear();
        payload.version = 1;
        payload.playlists[0]
            .track_paths
            .resize(MAX_BACKUP_TRACKS_PER_PLAYLIST, "/track.flac".into());
        assert!(validate_backup_counts(&payload).is_ok());
        payload.playlists[0].track_paths.push("/track.flac".into());
        assert_eq!(
            validate_backup_counts(&payload).unwrap_err(),
            BACKUP_COUNT_LIMIT
        );
        payload.playlists.clear();

        let favorite = FavoriteBackupItem {
            path: "/track.flac".into(),
            title: "Track".into(),
            artist: None,
            added_at: 0,
            duration_ms: None,
        };
        payload
            .favorites
            .resize(MAX_BACKUP_COLLECTION_ENTRIES, favorite.clone());
        assert!(validate_backup_counts(&payload).is_ok());
        payload.favorites.push(favorite);
        assert_eq!(
            validate_backup_counts(&payload).unwrap_err(),
            BACKUP_COUNT_LIMIT
        );
        payload.favorites.clear();

        let stat = PlayStatBackupItem {
            path: "/track.flac".into(),
            play_count: 0,
            last_played: None,
            title: None,
            artist: None,
            duration_ms: None,
        };
        payload
            .play_stats
            .resize(MAX_BACKUP_COLLECTION_ENTRIES, stat.clone());
        assert!(validate_backup_counts(&payload).is_ok());
        payload.play_stats.push(stat);
        assert_eq!(
            validate_backup_counts(&payload).unwrap_err(),
            BACKUP_COUNT_LIMIT
        );
    }

    #[test]
    fn backup_snapshot_stays_consistent_across_a_wal_commit() {
        let dir = BackupTestDir::new();
        let path = dir.path().join("snapshot.sqlite");
        let reader = get_connection(&path.to_string_lossy()).unwrap();
        reader.execute_batch(
            "PRAGMA journal_mode=WAL;
             INSERT INTO tracks(id,path,title,file_modified,added_at)
             VALUES(1,'/song.flac','Song',0,0);
             INSERT INTO favorites(track_id,added_at) VALUES(1,0);
             INSERT INTO playlists(id,name,created_at,updated_at) VALUES(1,'Before',0,0);",
        ).unwrap();
        let writer = rusqlite::Connection::open(&path).unwrap();
        let tx = reader.unchecked_transaction().unwrap();
        // A deferred transaction takes its snapshot on the first read.
        let n: i64 = tx.query_row("SELECT count(*) FROM favorites", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 1);
        writer.execute_batch(
            "BEGIN;
             DELETE FROM favorites;
             UPDATE playlists SET name='After' WHERE id=1;
             COMMIT;",
        ).unwrap();
        let old = read_backup_snapshot(&tx).unwrap();
        tx.commit().unwrap();
        assert_eq!(old.favorites.len(), 1);
        assert_eq!(old.playlists[0].name, "Before");
        let next = reader.unchecked_transaction().unwrap();
        let new = read_backup_snapshot(&next).unwrap();
        next.commit().unwrap();
        assert!(new.favorites.is_empty());
        assert_eq!(new.playlists[0].name, "After");
    }

    #[test]
    fn playlist_export_at_entry_limit_round_trips_and_overflow_keeps_prior_file() {
        let entry_limit = MAX_BACKUP_TRACKS_PER_PLAYLIST as i64;
        let dir = BackupTestDir::new();
        let db = dir
            .path()
            .join("library.sqlite")
            .to_string_lossy()
            .into_owned();
        let output = dir.path().join("backup.json");
        let output_path = output.to_string_lossy().into_owned();
        let conn = get_connection(&db).unwrap();
        conn.execute_batch(
            "INSERT INTO tracks(id,path,title,file_modified,added_at)
             VALUES(1,'/song.flac','Song',0,0);
             INSERT INTO playlists VALUES(1,'Mix',0,0);",
        )
        .unwrap();
        conn.execute(
            "WITH RECURSIVE positions(pos) AS (
                SELECT 0 UNION ALL SELECT pos + 1 FROM positions WHERE pos + 1 < ?1
             )
             INSERT INTO playlist_entries(playlist_id,position,track_id)
             SELECT 1,pos,1 FROM positions",
            [entry_limit],
        )
        .unwrap();
        export_backup_json(db.clone(), output_path.clone()).unwrap();
        let exact = fs::read(&output).unwrap();
        import_backup_json(db.clone(), output_path.clone(), false).unwrap();
        assert_eq!(
            conn.query_row("SELECT count(*) FROM playlist_entries", [], |row| row
                .get::<_, i64>(0))
                .unwrap(),
            entry_limit,
        );
        conn.execute(
            "INSERT INTO playlist_entries(playlist_id,position,track_id) VALUES(1,?1,1)",
            [entry_limit],
        )
        .unwrap();
        assert_eq!(
            export_backup_json(db, output_path).unwrap_err(),
            BACKUP_COUNT_LIMIT
        );
        assert_eq!(fs::read(&output).unwrap(), exact);
    }

    #[test]
    fn v2_partial_restore_reports_unmatched_references_and_replays_cleanly() {
        let dir = BackupTestDir::new();
        let db = dir
            .path()
            .join("library.sqlite")
            .to_string_lossy()
            .into_owned();
        let input = dir.path().join("backup.json");
        let conn = get_connection(&db).unwrap();
        conn.execute("INSERT INTO tracks(id,path,title,file_modified,added_at) VALUES(1,'/song.flac','Song',0,0)", []).unwrap();
        fs::write(
            &input,
            r#"{"version":2,"exported_at":1,
            "favorites":[{"path":"/gone.flac","title":"Gone","added_at":0}],
            "play_stats":[{"path":"/gone.flac","play_count":1}],
            "playlists":[{"id":1,"name":"Mix","tracks":[
                {"entry_id":10,"path":"/song.flac"},
                {"entry_id":11,"path":"/gone.flac"},
                {"entry_id":12,"path":"/song.flac"}]}]}"#,
        )
        .unwrap();
        for _ in 0..2 {
            let result =
                import_backup_json(db.clone(), input.to_string_lossy().into_owned(), false)
                    .unwrap();
            let report: RestoreSummary = serde_json::from_str(&result).unwrap();
            assert_eq!(report.unmatched_track_references, 3);
            let entries: Vec<_> = conn
                .prepare("SELECT entry_id, position FROM playlist_entries ORDER BY position")
                .unwrap()
                .query_map([], |row| Ok((row.get::<_, i64>(0)?, row.get::<_, i64>(1)?)))
                .unwrap()
                .collect::<Result<_, _>>()
                .unwrap();
            assert_eq!(entries, [(10, 0), (12, 1)]);
        }
    }

    #[test]
    fn backup_write_failure_preserves_the_last_complete_file_and_cleans_staging() {
        let dir =
            std::env::temp_dir().join(format!("lirvelo-backup-atomic-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("previous.json");
        fs::write(&path, b"previous").unwrap();
        let error = write_backup_atomically(&path, |file| {
            file.write_all(b"partial")?;
            Err(io::Error::other("simulated write failure"))
        })
        .unwrap_err();
        assert_eq!(error.to_string(), "simulated write failure");
        assert_eq!(fs::read(&path).unwrap(), b"previous");
        assert_eq!(fs::read_dir(&dir).unwrap().count(), 1);
        write_backup_atomically(&path, |file| file.write_all(b"complete")).unwrap();
        assert_eq!(read_backup_bytes(&path).unwrap(), b"complete");
        assert_eq!(fs::read_dir(&dir).unwrap().count(), 1);
        File::options()
            .write(true)
            .open(&path)
            .unwrap()
            .set_len(MAX_BACKUP_FILE_BYTES + 1)
            .unwrap();
        assert!(read_backup_bytes(&path).is_err());
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn v2_round_trip_preserves_playlist_and_entry_ids_and_duplicate_order() {
        let dir = std::env::temp_dir().join(format!("lirvelo-backup-v2-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let source = dir.join("source.sqlite").to_string_lossy().into_owned();
        let target = dir.join("target.sqlite").to_string_lossy().into_owned();
        let output = dir.join("backup.json").to_string_lossy().into_owned();
        let source_conn = get_connection(&source).unwrap();
        source_conn
            .execute_batch(
                "INSERT INTO tracks(id,path,title,file_modified,added_at)
                 VALUES(1,'/a.flac','A',0,0),(2,'/b.flac','B',0,0);
             INSERT INTO playlists VALUES(5,'Mix',0,0),(8,'Mix',0,0);
             INSERT INTO playlist_entries(entry_id,playlist_id,position,track_id)
                 VALUES(10,5,0,1),(23,5,1,2),(17,5,2,1),(31,8,0,2);",
            )
            .unwrap();
        let target_conn = get_connection(&target).unwrap();
        target_conn
            .execute_batch(
                "INSERT INTO tracks(id,path,title,file_modified,added_at)
                 VALUES(100,'/a.flac','A',0,0),(200,'/b.flac','B',0,0);",
            )
            .unwrap();
        export_backup_json(source, output.clone()).unwrap();
        for _ in 0..2 {
            import_backup_json(target.clone(), output.clone(), false).unwrap();
            let entries: Vec<_> = target_conn
                .prepare(
                    "SELECT p.id,p.name,pe.entry_id,pe.track_id
                 FROM playlists p JOIN playlist_entries pe ON pe.playlist_id=p.id
                 ORDER BY p.id,pe.position",
                )
                .unwrap()
                .query_map([], |r| {
                    Ok((
                        r.get::<_, i64>(0)?,
                        r.get::<_, String>(1)?,
                        r.get::<_, i64>(2)?,
                        r.get::<_, i64>(3)?,
                    ))
                })
                .unwrap()
                .collect::<Result<Vec<_>, _>>()
                .unwrap();
            assert_eq!(
                entries,
                [
                    (5, "Mix".into(), 10, 100),
                    (5, "Mix".into(), 23, 200),
                    (5, "Mix".into(), 17, 100),
                    (8, "Mix".into(), 31, 200)
                ]
            );
        }
        target_conn.execute(
            "INSERT INTO playlist_entries(entry_id,playlist_id,position,track_id) VALUES(55,5,3,200)",
            [],
        ).unwrap();
        let conflict = import_backup_json(target.clone(), output.clone(), false).unwrap_err();
        assert_eq!(conflict, "BACKUP_PLAYLIST_REPLACEMENT_REQUIRED: Mix");
        assert_eq!(
            target_conn
                .query_row("SELECT COUNT(*) FROM playlist_entries", [], |r| r
                    .get::<_, i64>(0))
                .unwrap(),
            5
        );
        import_backup_json(target, output, true).unwrap();
        assert_eq!(
            target_conn
                .query_row("SELECT COUNT(*) FROM playlist_entries", [], |r| r
                    .get::<_, i64>(0))
                .unwrap(),
            4
        );
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn v2_refuses_exhausted_ids_and_tied_metadata_matches() {
        let tracks = BackupTrackIndex {
            path_map: HashMap::from([("/song.flac".into(), 1)]),
            meta_map: HashMap::from([(
                ("song".into(), "artist".into()),
                vec![(1, Some(1999)), (2, Some(2001))],
            )]),
        };
        assert_eq!(
            tracks.resolve(
                "/moved.flac",
                Some("Song"),
                Some("Artist"),
                Some(2000),
                true
            ),
            None
        );
        assert_eq!(
            tracks.resolve(
                "/moved.flac",
                Some("Song"),
                Some("Artist"),
                Some(2000),
                false
            ),
            Some(1)
        );

        let dir =
            std::env::temp_dir().join(format!("lirvelo-backup-id-limits-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let db = dir.join("test.sqlite").to_string_lossy().into_owned();
        let input = dir.join("backup.json").to_string_lossy().into_owned();
        let conn = get_connection(&db).unwrap();
        conn.execute("INSERT INTO tracks(id,path,title,file_modified,added_at) VALUES(1,'/song.flac','Song',0,0)", []).unwrap();
        for (playlist_id, entry_id) in [(i64::MAX, 1), (1, i64::MAX)] {
            fs::write(&input, serde_json::json!({
                "version": 2, "exported_at": 1, "favorites": [], "play_stats": [],
                "playlists": [{"id": playlist_id, "name": "Mix", "tracks": [{"entry_id": entry_id, "path": "/song.flac"}]}]
            }).to_string()).unwrap();
            assert!(import_backup_json(db.clone(), input.clone(), false).is_err());
        }
        conn.execute(
            "INSERT INTO playlists(name,created_at,updated_at) VALUES('New',0,0)",
            [],
        )
        .unwrap();
        assert_eq!(conn.last_insert_rowid(), 1);
        conn.execute(
            "INSERT INTO playlist_entries(playlist_id,position,track_id) VALUES(1,0,1)",
            [],
        )
        .unwrap();
        assert_eq!(conn.last_insert_rowid(), 1);
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn v1_ambiguous_playlist_name_rolls_back_restore() {
        let dir =
            std::env::temp_dir().join(format!("lirvelo-backup-v1-conflict-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let db = dir.join("library.sqlite").to_string_lossy().into_owned();
        let input = dir.join("sonea_backup.json");
        let conn = get_connection(&db).unwrap();
        conn.execute_batch("INSERT INTO playlists VALUES(1,'Mix',0,0),(2,'mix',0,0);")
            .unwrap();
        fs::write(
            &input,
            r#"{"version":1,"exported_at":1,"favorites":[],"play_stats":[],
            "playlists":[{"name":"New","track_paths":[]},{"name":"MIX","track_paths":[]}]}"#,
        )
        .unwrap();
        let error =
            import_backup_json(db, input.to_string_lossy().into_owned(), false).unwrap_err();
        assert_eq!(error, "LEGACY_PLAYLIST_NAME_CONFLICT: MIX");
        assert_eq!(
            conn.query_row("SELECT COUNT(*) FROM playlists", [], |r| r.get::<_, i64>(0))
                .unwrap(),
            2
        );
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn test_backup_payload_serialize() {
        let payload = AppBackupPayload {
            version: 1,
            exported_at: 1000,
            favorites: vec![],
            playlists: vec![],
            play_stats: vec![],
        };
        let s = serde_json::to_string(&payload).unwrap();
        assert!(s.contains("\"version\":1"));
    }

    #[test]
    fn test_backup_rejects_path_traversal_and_bad_version() {
        assert!(import_backup_json(
            ":memory:".to_string(),
            "../evil/backup.json".to_string(),
            false
        )
        .is_err());
        assert!(
            export_backup_json(":memory:".to_string(), "/tmp/a/../../evil.json".to_string())
                .is_err()
        );

        let tmp = std::env::temp_dir().join(format!("lirvelo_bad_ver_{}.json", now()));
        fs::write(
            &tmp,
            r#"{"version":99,"exported_at":1,"favorites":[],"playlists":[],"play_stats":[]}"#,
        )
        .unwrap();
        let res = import_backup_json(
            ":memory:".to_string(),
            tmp.to_string_lossy().to_string(),
            false,
        );
        let _ = fs::remove_file(&tmp);
        assert!(res.is_err());
    }

    #[test]
    fn test_backup_restore_is_idempotent_and_merges_playlists() {
        let dir = std::env::temp_dir().join(format!(
            "lirvelo_backup_idem_{}",
            std::time::SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir_all(&dir).unwrap();
        let db = dir.join("test.sqlite3").to_string_lossy().to_string();
        let backup_file = dir.join("backup.json");
        crate::api::library::initialize_database(db.clone()).unwrap();

        let conn = get_connection(&db).unwrap();
        conn.execute(
            "INSERT INTO tracks(id,path,title,artist,duration_ms,file_modified,added_at) VALUES
             (1,'/music/a.flac','Alpha','Artist A',200000,1,1),
             (2,'/music/b.flac','Beta','Artist B',210000,1,1),
             (3,'/music/c.flac','Gamma','Artist C',220000,1,1)",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO playlists(id,name,created_at,updated_at) VALUES (1,'Night Drive',100,100)",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO playlist_entries(playlist_id,position,track_id) VALUES (1,0,1)",
            [],
        )
        .unwrap();
        drop(conn);

        let payload = AppBackupPayload {
            version: 1,
            exported_at: 500,
            favorites: vec![FavoriteBackupItem {
                path: "/music/a.flac".to_string(),
                title: "Alpha".to_string(),
                artist: Some("Artist A".to_string()),
                added_at: 500,
                duration_ms: Some(200_000),
            }],
            playlists: vec![PlaylistBackupItem {
                id: None,
                name: "night drive".to_string(),
                track_paths: vec!["/music/a.flac".to_string(), "/music/b.flac".to_string()],
                tracks: vec![
                    BackupTrackRef {
                        entry_id: None,
                        path: "/music/a.flac".to_string(),
                        title: Some("Alpha".to_string()),
                        artist: Some("Artist A".to_string()),
                        duration_ms: Some(200_000),
                    },
                    BackupTrackRef {
                        entry_id: None,
                        path: "/music/b.flac".to_string(),
                        title: Some("Beta".to_string()),
                        artist: Some("Artist B".to_string()),
                        duration_ms: Some(210_000),
                    },
                ],
            }],
            play_stats: vec![],
        };
        fs::write(&backup_file, serde_json::to_string(&payload).unwrap()).unwrap();

        import_backup_json(db.clone(), backup_file.to_string_lossy().to_string(), false).unwrap();
        import_backup_json(db.clone(), backup_file.to_string_lossy().to_string(), false).unwrap();

        let conn = get_connection(&db).unwrap();
        let pl_count: i64 = conn
            .query_row("SELECT COUNT(*) FROM playlists", [], |r| r.get(0))
            .unwrap();
        assert_eq!(
            pl_count, 1,
            "must merge into existing playlist instead of duplicating"
        );

        let entry_ids: Vec<i64> = {
            let mut stmt = conn
                .prepare("SELECT track_id FROM playlist_entries WHERE playlist_id = 1 ORDER BY position ASC")
                .unwrap();
            stmt.query_map([], |r| r.get(0))
                .unwrap()
                .map(Result::unwrap)
                .collect()
        };
        assert_eq!(entry_ids, vec![1, 2]);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_backup_restore_resolves_moved_paths_via_metadata_and_duration() {
        let dir = std::env::temp_dir().join(format!(
            "lirvelo_backup_portable_{}",
            std::time::SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir_all(&dir).unwrap();
        let db = dir.join("test.sqlite3").to_string_lossy().to_string();
        let backup_file = dir.join("backup.json");
        crate::api::library::initialize_database(db.clone()).unwrap();

        let conn = get_connection(&db).unwrap();
        conn.execute(
            "INSERT INTO tracks(id,path,title,artist,duration_ms,file_modified,added_at) VALUES
             (10,'/storage/NEW-SD/Music/cagri.flac','Çağrı','Duman',240800,1,1),
             (11,'/storage/NEW-SD/Music/live.flac','Çağrı','Duman',300000,1,1)",
            [],
        )
        .unwrap();
        drop(conn);

        let payload = AppBackupPayload {
            version: 1,
            exported_at: 500,
            favorites: vec![FavoriteBackupItem {
                path: "/storage/OLD-SD/Music/cagri.flac".to_string(),
                title: "cagri".to_string(),
                artist: Some("DUMAN".to_string()),
                added_at: 500,
                duration_ms: Some(240_000), // within +/-2s of id=10 (240800)
            }],
            playlists: vec![PlaylistBackupItem {
                id: None,
                name: "Portable".to_string(),
                track_paths: vec![],
                tracks: vec![
                    BackupTrackRef {
                        entry_id: None,
                        path: "/storage/OLD-SD/Music/cagri.flac".to_string(),
                        title: Some("Çağrı".to_string()),
                        artist: Some("Duman".to_string()),
                        duration_ms: Some(240_000),
                    },
                    BackupTrackRef {
                        entry_id: None,
                        path: "/storage/OLD-SD/Music/mismatch.flac".to_string(),
                        title: Some("Çağrı".to_string()),
                        artist: Some("Duman".to_string()),
                        duration_ms: Some(120_000), // >2s diff from both tracks -> must NOT match
                    },
                ],
            }],
            play_stats: vec![PlayStatBackupItem {
                path: "/storage/OLD-SD/Music/cagri.flac".to_string(),
                play_count: 7,
                last_played: Some(900),
                title: Some("Çağrı".to_string()),
                artist: Some("Duman".to_string()),
                duration_ms: Some(240_000),
            }],
        };
        fs::write(&backup_file, serde_json::to_string(&payload).unwrap()).unwrap();

        import_backup_json(db.clone(), backup_file.to_string_lossy().to_string(), false).unwrap();

        let conn = get_connection(&db).unwrap();
        let fav_id: i64 = conn
            .query_row("SELECT track_id FROM favorites LIMIT 1", [], |r| r.get(0))
            .unwrap();
        assert_eq!(fav_id, 10);

        let pl_ids: Vec<i64> = {
            let mut stmt = conn
                .prepare("SELECT track_id FROM playlist_entries ORDER BY position ASC")
                .unwrap();
            stmt.query_map([], |r| r.get(0))
                .unwrap()
                .map(Result::unwrap)
                .collect()
        };
        assert_eq!(pl_ids, vec![10]);

        let plays: i64 = conn
            .query_row(
                "SELECT play_count FROM play_stats WHERE track_id = 10",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(plays, 7);

        let _ = fs::remove_dir_all(&dir);
    }
}
