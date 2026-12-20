use crate::frb_generated::StreamSink;
use lofty::config::{ParseOptions, ParsingMode};
use lofty::file::{AudioFile, TaggedFileExt};
use lofty::probe::Probe;
use lofty::tag::Accessor;
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::error::Error;
use std::fs;
use std::io::{self, ErrorKind};
use std::mem::ManuallyDrop;
use std::ops::{Deref, DerefMut};
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{Instant, SystemTime, UNIX_EPOCH};
use unicode_normalization::UnicodeNormalization;
mod dedup;
mod metadata;
mod scan;
mod schema;

#[cfg(test)]
use metadata::*;
use scan::run_incremental_scan;
#[cfg(test)]
use scan::*;
use schema::migrate;

const SCHEMA_VERSION: i32 = 12;
const EXTENSIONS: &[&str] = &[
    "mp3", "flac", "m4a", "aac", "ogg", "opus", "wav", "aiff", "wv",
];
const MAX_POOL_SIZE: usize = 4;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SavedPlaybackState {
    pub queue_track_ids: Vec<i64>,
    pub current_index: i32,
    pub position_ms: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Track {
    pub id: i64,
    pub path: String,
    pub title: String,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub album_artist: Option<String>,
    pub duration_ms: Option<i64>,
    pub track_no: Option<i64>,
    pub year: Option<i64>,
    pub format: Option<String>,
    pub bitrate: Option<i64>,
    pub sample_rate: Option<i64>,
    pub bit_depth: Option<i64>,
    pub channels: Option<i64>,
    pub cover_path: Option<String>,
    pub file_modified: i64,
    pub added_at: i64,
    pub play_count: i64,
    pub last_played: Option<i64>,
    pub replaygain_track_gain: Option<f64>,
    pub replaygain_album_gain: Option<f64>,
    pub replaygain_track_peak: Option<f64>,
    pub file_size: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MediaPath {
    pub path: String,
    pub file_modified: i64,
}

#[derive(Debug, Clone)]
pub struct ScanVolume {
    pub scope: String,
    pub completed: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ScanProgress {
    pub processed: u32,
    pub total: u32,
    pub current_path: String,
    pub finished: bool,
    pub error: Option<String>,
    pub indexed: u32,
    pub skipped: u32,
    pub unreadable: u32,
    pub scanned_count: u32,
    pub total_count: u32,
    pub found_count: u32,
}

/// Validates a filesystem path against null bytes, control chars, parent traversal (`..`),
/// and optional expected file extension (CWE-22).
#[flutter_rust_bridge::frb(ignore)]
pub(crate) fn validate_safe_file_path(
    raw: &str,
    required_ext: Option<&str>,
) -> Result<PathBuf, String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err("File path cannot be empty".to_string());
    }
    if trimmed.len() > 1024 {
        return Err("File path exceeds maximum allowed length".to_string());
    }
    if trimmed.bytes().any(|b| b == 0 || b == b'\n' || b == b'\r') {
        return Err("File path contains invalid control characters".to_string());
    }
    let path = PathBuf::from(trimmed);
    for comp in path.components() {
        if matches!(comp, Component::ParentDir) {
            return Err("Path traversal ('..') is not allowed".to_string());
        }
    }
    if let Some(ext) = required_ext {
        let actual = path
            .extension()
            .and_then(|e| e.to_str())
            .map(|s| s.to_ascii_lowercase());
        if actual.as_deref() != Some(ext) {
            return Err(format!("Expected a .{ext} file path"));
        }
    }
    Ok(path)
}

#[flutter_rust_bridge::frb(ignore)]
pub(crate) fn escape_like_pattern(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for c in input.chars() {
        match c {
            '\\' | '%' | '_' => {
                out.push('\\');
                out.push(c);
            }
            other => out.push(other),
        }
    }
    out
}

fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64
}

pub fn normalize_for_search(text: &str) -> String {
    let mut mapped = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            'İ' | 'I' | 'ı' => mapped.push('i'),
            other => mapped.push(other),
        }
    }
    let lower = mapped.to_lowercase();
    let stripped: String = lower
        .nfd()
        .filter(|&c| !('\u{0300}'..='\u{036F}').contains(&c))
        .collect();
    stripped.nfc().collect()
}

fn get_pool() -> &'static Mutex<HashMap<String, Vec<Connection>>> {
    static POOL: OnceLock<Mutex<HashMap<String, Vec<Connection>>>> = OnceLock::new();
    POOL.get_or_init(|| Mutex::new(HashMap::new()))
}

fn get_migrated() -> &'static Mutex<HashSet<String>> {
    static MIGRATED: OnceLock<Mutex<HashSet<String>>> = OnceLock::new();
    MIGRATED.get_or_init(|| Mutex::new(HashSet::new()))
}

pub(crate) struct PooledConn {
    conn: ManuallyDrop<Connection>,
    db_path: String,
}

impl Deref for PooledConn {
    type Target = Connection;
    fn deref(&self) -> &Self::Target {
        &self.conn
    }
}

impl DerefMut for PooledConn {
    fn deref_mut(&mut self) -> &mut Self::Target {
        &mut self.conn
    }
}

impl Drop for PooledConn {
    fn drop(&mut self) {
        // SAFETY: `self.conn` is never accessed again after `Drop::drop`.
        let conn = unsafe { ManuallyDrop::take(&mut self.conn) };
        if let Ok(mut pool) = get_pool().lock() {
            let list = pool.entry(self.db_path.clone()).or_default();
            if list.len() < MAX_POOL_SIZE {
                list.push(conn);
            }
        }
    }
}

pub(crate) fn get_connection(db_path: &str) -> Result<PooledConn, String> {
    if let Some(parent) = Path::new(db_path).parent() {
        if !db_path.is_empty() && db_path != ":memory:" {
            fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
    }

    // Hold migration lock until migration succeeds so concurrent startup queries
    // never observe unmigrated tables, and failed migrations can be retried cleanly.
    let already_migrated = {
        let migrated = get_migrated().lock().map_err(|e| e.to_string())?;
        migrated.contains(db_path)
    };

    if already_migrated {
        if let Ok(mut pool) = get_pool().lock() {
            if let Some(list) = pool.get_mut(db_path) {
                if let Some(conn) = list.pop() {
                    return Ok(PooledConn {
                        conn: ManuallyDrop::new(conn),
                        db_path: db_path.to_string(),
                    });
                }
            }
        }
    }

    let conn = open_connection(db_path)?;

    if !already_migrated {
        let mut migrated = get_migrated().lock().map_err(|e| e.to_string())?;
        if !migrated.contains(db_path) {
            migrate(&conn)?;
            migrated.insert(db_path.to_string());
        }
    }

    Ok(PooledConn {
        conn: ManuallyDrop::new(conn),
        db_path: db_path.to_string(),
    })
}

pub(crate) fn open_connection(db_path: &str) -> Result<Connection, String> {
    let conn = Connection::open(db_path).map_err(|e| e.to_string())?;
    conn.busy_timeout(std::time::Duration::from_secs(5))
        .map_err(|e| e.to_string())?;
    conn.execute_batch(
        "PRAGMA journal_mode = WAL;
         PRAGMA synchronous = NORMAL;
         PRAGMA temp_store = MEMORY;
         PRAGMA cache_size = -8000;
         PRAGMA foreign_keys = ON;",
    )
    .map_err(|e| e.to_string())?;
    Ok(conn)
}

#[flutter_rust_bridge::frb(ignore)]
pub(crate) fn run_sqlite_idle_maintenance(
    conn: &Connection,
    checkpoint_wal: bool,
) -> Result<(i64, i64, i64), String> {
    conn.execute_batch("PRAGMA shrink_memory;")
        .map_err(|e| e.to_string())?;
    if !checkpoint_wal {
        return Ok((0, 0, 0));
    }
    conn.query_row("PRAGMA wal_checkpoint(PASSIVE);", [], |row| {
        Ok((row.get(0)?, row.get(1)?, row.get(2)?))
    })
    .map_err(|e| e.to_string())
}

#[flutter_rust_bridge::frb(ignore)]
pub(crate) fn shrink_pooled_connections(db_path: &str) {
    if let Ok(mut pool) = get_pool().lock() {
        if let Some(conns) = pool.get_mut(db_path) {
            for conn in conns.iter() {
                let _ = conn.execute_batch("PRAGMA shrink_memory;");
            }
        }
    }
}

pub fn initialize_database(db_path: String) -> Result<(), String> {
    get_connection(&db_path).map(|_| ())
}

pub fn count_available_tracks(db_path: String) -> Result<u32, String> {
    let conn = get_connection(&db_path)?;
    let count: i64 = conn
        .query_row(
            "SELECT COUNT(*) FROM tracks WHERE unavailable = 0",
            [],
            |row| row.get(0),
        )
        .map_err(|e| e.to_string())?;
    Ok(count.max(0) as u32)
}

pub(crate) fn map_track(row: &rusqlite::Row<'_>) -> rusqlite::Result<Track> {
    Ok(Track {
        id: row.get(0)?,
        path: row.get(1)?,
        title: row.get(2)?,
        artist: row.get(3)?,
        album: row.get(4)?,
        album_artist: row.get(5)?,
        duration_ms: row.get(6)?,
        track_no: row.get(7)?,
        year: row.get(8)?,
        format: row.get(9)?,
        bitrate: row.get(10)?,
        sample_rate: row.get(11)?,
        bit_depth: row.get(12)?,
        channels: row.get(13)?,
        cover_path: row.get(14)?,
        file_modified: row.get(15)?,
        added_at: row.get(16)?,
        play_count: row.get(17)?,
        last_played: row.get(18)?,
        replaygain_track_gain: row.get(19)?,
        replaygain_album_gain: row.get(20)?,
        replaygain_track_peak: row.get(21)?,
        file_size: row.get(22)?,
    })
}

pub const TRACK_SELECT: &str = "SELECT t.id,t.path,t.title,t.artist,t.album,t.album_artist,t.duration_ms,t.track_no,t.year,t.format,t.bitrate,t.sample_rate,t.bit_depth,t.channels,t.cover_path,t.file_modified,t.added_at,COALESCE(p.play_count,0),p.last_played,t.replaygain_track_gain,t.replaygain_album_gain,t.replaygain_track_peak,t.file_size FROM tracks t LEFT JOIN play_stats p ON p.track_id=t.id";

fn search_tracks_sql(sort: Option<&str>) -> String {
    let (index, order) = match sort {
        Some("nameDesc") => ("tracks_sort_title", "t.title_sort DESC, t.id DESC"),
        Some("artist") => ("tracks_sort_artist", "t.artist_sort, t.title_sort, t.id"),
        Some("added") => ("tracks_sort_added", "t.added_at DESC, t.id DESC"),
        Some("duration") => ("tracks_sort_duration", "t.duration_ms ASC NULLS LAST, t.id"),
        _ => ("tracks_sort_title", "t.title_sort, t.id"),
    };
    let source = TRACK_SELECT.replacen(
        "FROM tracks t",
        &format!("FROM tracks t INDEXED BY {index}"),
        1,
    );
    format!("{source} WHERE t.unreadable = 0 AND t.unavailable = 0 AND (?1 = '' OR t.search_text LIKE ?2 ESCAPE '\\') ORDER BY {order}")
}

pub fn search_tracks(
    db_path: String,
    query: String,
    sort: Option<String>,
) -> Result<Vec<Track>, String> {
    let conn = get_connection(&db_path)?;
    let trimmed = query.trim();
    let norm_query = escape_like_pattern(&normalize_for_search(trimmed));
    let pat = format!("%{norm_query}%");
    let sql = search_tracks_sql(sort.as_deref());
    let mut stmt = conn.prepare(&sql).map_err(|e| e.to_string())?;
    let rows = stmt
        .query_map(params![trimmed, pat], map_track)
        .map_err(|e| e.to_string())?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())
}

pub fn list_albums(
    db_path: String,
    query: String,
    sort: Option<String>,
) -> Result<Vec<String>, String> {
    let order = match sort.as_deref() {
        Some("nameDesc") => "album_sort DESC, album DESC",
        Some("artist") => {
            "MIN(coalesce(nullif(album_artist_sort, ''), artist_sort)), album_sort, album"
        }
        Some("year") => "MAX(year) DESC NULLS LAST, album_sort, album",
        Some("trackCount") => "COUNT(*) DESC, album_sort, album",
        _ => "album_sort, album",
    };
    list_group(&db_path, &query, "album", "tracks_sort_album", order)
}

pub fn list_artists(
    db_path: String,
    query: String,
    sort: Option<String>,
) -> Result<Vec<String>, String> {
    let order = match sort.as_deref() {
        Some("nameDesc") => "artist_sort DESC, artist DESC",
        Some("trackCount") => "COUNT(*) DESC, artist_sort, artist",
        Some("albumCount") => "COUNT(DISTINCT nullif(trim(album), '')) DESC, artist_sort, artist",
        _ => "artist_sort, artist",
    };
    list_group(
        &db_path,
        &query,
        "artist",
        "tracks_sort_artist_group",
        order,
    )
}

fn list_group(
    db_path: &str,
    query: &str,
    column: &str,
    index: &str,
    order: &str,
) -> Result<Vec<String>, String> {
    let conn = get_connection(db_path)?;
    let trimmed = query.trim();
    let norm_query = escape_like_pattern(&normalize_for_search(trimmed));
    let pat = format!("%{norm_query}%");
    let sql = format!(
        "SELECT trim({column}) FROM tracks INDEXED BY {index} WHERE unreadable = 0 AND unavailable = 0
         AND {column}_sort != '' AND (?1 = '' OR search_text LIKE ?2 ESCAPE '\\')
         GROUP BY {column}_sort, {column} ORDER BY {order}"
    );
    let mut stmt = conn.prepare(&sql).map_err(|e| e.to_string())?;
    let rows = stmt
        .query_map(params![trimmed, pat], |r| r.get(0))
        .map_err(|e| e.to_string())?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())
}

#[cfg(feature = "bench-support")]
pub(crate) fn benchmark_rescan(conn: &Connection, covers: &Path, paths: Vec<MediaPath>) -> u32 {
    let count = paths.len();
    let stats = run_incremental_scan(conn, covers, paths, &[], |_| Ok(())).unwrap();
    assert_eq!(stats.skipped as usize, count);
    stats.skipped
}

#[cfg(feature = "bench-support")]
pub(crate) fn release_benchmark_fixture(database: &str) {
    get_pool().lock().unwrap().remove(database);
    get_migrated().lock().unwrap().remove(database);
}

pub fn scan_paths(
    db_path: String,
    cache_dir: String,
    paths: Vec<MediaPath>,
    volumes: Vec<ScanVolume>,
    sink: StreamSink<String>,
) -> Result<u32, String> {
    let conn = get_connection(&db_path)?;
    let covers_dir = PathBuf::from(cache_dir).join("covers");

    let stats = run_incremental_scan(&conn, &covers_dir, paths, &volumes, |progress| {
        let json = serde_json::to_string(&progress).map_err(|e| e.to_string())?;
        sink.add(json)
            .map_err(|_| "Scan progress stream closed".to_owned())
    })?;

    let _ = run_sqlite_idle_maintenance(&conn, true);
    drop(conn);
    shrink_pooled_connections(&db_path);

    Ok(stats.total)
}

pub(crate) fn track_search_fields(
    title: &str,
    artist: Option<&str>,
    album: Option<&str>,
    album_artist: Option<&str>,
) -> (String, String, String) {
    let title = normalize_for_search(title);
    let artist = normalize_for_search(artist.unwrap_or_default());
    let album = normalize_for_search(album.unwrap_or_default());
    let album_artist = normalize_for_search(album_artist.unwrap_or_default());
    (
        format!("{title} {artist} {album} {album_artist}"),
        artist,
        album,
    )
}

pub fn should_count_play(position_ms: i64, duration_ms: Option<i64>) -> bool {
    let threshold_ms = match duration_ms {
        Some(d) if d > 0 => std::cmp::min(30_000, d / 2),
        _ => 30_000,
    };
    position_ms >= threshold_ms
}

pub fn record_play(db_path: String, track_id: i64) -> Result<(), String> {
    let conn = get_connection(&db_path)?;
    let now_ts = now();
    conn.execute(
        "INSERT INTO play_stats(track_id, play_count, last_played)
         VALUES (?1, 1, ?2)
         ON CONFLICT(track_id) DO UPDATE SET
             play_count = play_count + 1,
             last_played = excluded.last_played",
        params![track_id, now_ts],
    )
    .map_err(|e| e.to_string())?;
    Ok(())
}

pub fn save_playback_state(
    db_path: String,
    queue_track_ids: Vec<i64>,
    current_index: i32,
    position_ms: i64,
) -> Result<(), String> {
    let conn = get_connection(&db_path)?;
    let json = serde_json::to_string(&queue_track_ids).map_err(|e| e.to_string())?;
    conn.execute(
        "INSERT INTO playback_state(id, queue_json, current_index, position_ms)
         VALUES(1, ?1, ?2, ?3)
         ON CONFLICT(id) DO UPDATE SET
             queue_json = excluded.queue_json,
             current_index = excluded.current_index,
             position_ms = excluded.position_ms",
        params![json, current_index, position_ms],
    )
    .map_err(|e| e.to_string())?;
    Ok(())
}

pub fn load_playback_state(db_path: String) -> Result<Option<SavedPlaybackState>, String> {
    let conn = get_connection(&db_path)?;
    let res: Option<(String, i32, i64)> = conn
        .query_row(
            "SELECT queue_json, current_index, position_ms FROM playback_state WHERE id = 1",
            [],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()
        .map_err(|e| e.to_string())?;

    if let Some((json, current_index, position_ms)) = res {
        let queue_track_ids: Vec<i64> = serde_json::from_str(&json).unwrap_or_default();
        Ok(Some(SavedPlaybackState {
            queue_track_ids,
            current_index,
            position_ms,
        }))
    } else {
        Ok(None)
    }
}

pub fn clear_playback_state(db_path: String) -> Result<(), String> {
    let conn = get_connection(&db_path)?;
    conn.execute("DELETE FROM playback_state WHERE id = 1", [])
        .map_err(|e| e.to_string())?;
    Ok(())
}

pub fn get_tracks_by_ids(db_path: String, ids: Vec<i64>) -> Result<Vec<Track>, String> {
    if ids.is_empty() {
        return Ok(Vec::new());
    }
    let conn = get_connection(&db_path)?;
    let ids_json = serde_json::to_string(&ids).map_err(|e| e.to_string())?;
    let sql = format!("{TRACK_SELECT} JOIN json_each(?1) j ON t.id = j.value WHERE t.unavailable = 0 ORDER BY j.key");
    let mut stmt = conn.prepare(&sql).map_err(|e| e.to_string())?;
    let rows = stmt
        .query_map(params![ids_json], map_track)
        .map_err(|e| e.to_string())?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())
}

pub fn toggle_favorite(db_path: String, track_id: i64) -> Result<bool, String> {
    let conn = get_connection(&db_path)?;
    let exists: bool = conn
        .query_row(
            "SELECT COUNT(*) FROM favorites WHERE track_id = ?1",
            [track_id],
            |r| Ok(r.get::<_, i64>(0)? > 0),
        )
        .unwrap_or(false);

    if exists {
        conn.execute("DELETE FROM favorites WHERE track_id = ?1", [track_id])
            .map_err(|e| e.to_string())?;
        Ok(false)
    } else {
        conn.execute(
            "INSERT INTO favorites(track_id, added_at) VALUES (?1, ?2)",
            params![track_id, now()],
        )
        .map_err(|e| e.to_string())?;
        Ok(true)
    }
}

pub fn is_favorite(db_path: String, track_id: i64) -> Result<bool, String> {
    let conn = get_connection(&db_path)?;
    let exists: bool = conn
        .query_row(
            "SELECT COUNT(*) FROM favorites WHERE track_id = ?1",
            [track_id],
            |r| Ok(r.get::<_, i64>(0)? > 0),
        )
        .unwrap_or(false);
    Ok(exists)
}

pub fn add_tracks_to_favorites(db_path: String, track_ids: Vec<i64>) -> Result<u32, String> {
    let conn = get_connection(&db_path)?;
    let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
    let ts = now();
    let mut added = 0;

    for tid in track_ids {
        let count: u32 = tx
            .query_row(
                "SELECT COUNT(*) FROM favorites WHERE track_id = ?1",
                [tid],
                |r| r.get(0),
            )
            .unwrap_or(0);

        if count == 0 {
            tx.execute(
                "INSERT INTO favorites(track_id, added_at) VALUES (?1, ?2)",
                params![tid, ts],
            )
            .map_err(|e| e.to_string())?;
            added += 1;
        }
    }

    tx.commit().map_err(|e| e.to_string())?;
    Ok(added)
}

pub fn list_favorite_tracks(db_path: String) -> Result<Vec<Track>, String> {
    let conn = get_connection(&db_path)?;
    let sql = format!(
        "{TRACK_SELECT} JOIN favorites f ON f.track_id = t.id WHERE t.unreadable = 0 AND t.unavailable = 0 ORDER BY f.added_at DESC"
    );
    let mut stmt = conn.prepare(&sql).map_err(|e| e.to_string())?;
    let rows = stmt.query_map([], map_track).map_err(|e| e.to_string())?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())
}

pub fn list_recently_played_tracks(db_path: String, limit: u32) -> Result<Vec<Track>, String> {
    let conn = get_connection(&db_path)?;
    let sql = format!(
        "{TRACK_SELECT} WHERE t.unreadable = 0 AND t.unavailable = 0 AND p.last_played IS NOT NULL ORDER BY p.last_played DESC LIMIT ?1"
    );
    let mut stmt = conn.prepare(&sql).map_err(|e| e.to_string())?;
    let rows = stmt
        .query_map(params![limit], map_track)
        .map_err(|e| e.to_string())?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())
}

pub fn list_most_played_tracks(db_path: String, limit: u32) -> Result<Vec<Track>, String> {
    let conn = get_connection(&db_path)?;
    let sql = format!(
        "{TRACK_SELECT} WHERE t.unreadable = 0 AND t.unavailable = 0 AND p.play_count > 0 ORDER BY p.play_count DESC, p.last_played DESC LIMIT ?1"
    );
    let mut stmt = conn.prepare(&sql).map_err(|e| e.to_string())?;
    let rows = stmt
        .query_map(params![limit], map_track)
        .map_err(|e| e.to_string())?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())
}

/// O(N) 2-tier non-destructive duplicate track deduplication.
///
/// - Tier 1 (tagged): normalized non-empty `(title, artist)` + duration within `±2` seconds.
/// - Tier 2 (untagged): identical `(file_size, duration_ms / 1000)` when both are > 0.
/// - Deterministically keeps the single best copy without deleting anything from disk.
pub fn deduplicate_tracks(tracks: Vec<Track>) -> Vec<Track> {
    dedup::deduplicate_tracks(tracks)
}

#[cfg(test)]
mod tests;
