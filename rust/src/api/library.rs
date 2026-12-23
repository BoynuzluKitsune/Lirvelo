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
#[flutter_rust_bridge::frb(ignore)]
pub(crate) use metadata::{decode_cover_bounded, BoundedDecodeResult};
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
pub struct BrowseTrackRow {
    pub id: i64,
    pub title: String,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub occurrence: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BrowsePlaylistRow {
    pub id: i64,
    pub name: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BrowseFilterPolicy {
    pub min_duration_ms: i64,
    pub excluded_folders: Vec<String>,
    pub hide_duplicates: bool,
}

#[flutter_rust_bridge::frb(ignore)]
struct BrowseCandidate {
    id: i64,
    path: String,
    title: String,
    artist: Option<String>,
    album: Option<String>,
    duration_ms: Option<i64>,
    format: Option<String>,
    bitrate: Option<i64>,
    cover_path: Option<String>,
    file_size: Option<i64>,
}

fn browse_candidate_meta(c: &BrowseCandidate) -> dedup::DedupMeta<'_> {
    dedup::DedupMeta {
        title: &c.title,
        artist: c.artist.as_deref(),
        duration_ms: c.duration_ms,
        format: c.format.as_deref(),
        file_size: c.file_size,
        bitrate: c.bitrate,
        cover_path: c.cover_path.as_deref(),
        path: &c.path,
    }
}

fn normalize_folder_key(raw: &str) -> String {
    let mut s = raw.trim().replace('\\', "/");
    while s.len() > 1 && s.ends_with('/') {
        let b = s.as_bytes();
        if s.len() == 3 && b[0].is_ascii_alphabetic() && b[1] == b':' {
            break;
        }
        s.pop();
    }
    let bytes = s.as_bytes();
    let is_windows_drive =
        bytes.len() >= 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':';
    if cfg!(windows) || is_windows_drive {
        s.make_ascii_lowercase();
    }
    s
}

fn parent_folder_key(track_path: &str) -> String {
    let normalized = track_path.trim().replace('\\', "/");
    match normalized.rfind('/') {
        Some(0) => "/".to_string(),
        Some(pos) => normalize_folder_key(&normalized[..pos]),
        None => String::new(),
    }
}

fn excluded_folder_set(policy: &BrowseFilterPolicy) -> HashSet<String> {
    policy
        .excluded_folders
        .iter()
        .map(|f| normalize_folder_key(f))
        .filter(|f| !f.is_empty())
        .collect()
}

fn is_path_excluded(track_path: &str, excluded: &HashSet<String>) -> bool {
    if excluded.is_empty() {
        return false;
    }
    excluded.contains(&parent_folder_key(track_path))
}

fn is_policy_active(policy: Option<&BrowseFilterPolicy>) -> bool {
    policy.is_some_and(|p| {
        p.min_duration_ms > 0 || !p.excluded_folders.is_empty() || p.hide_duplicates
    })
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

fn map_browse_track(row: &rusqlite::Row<'_>) -> rusqlite::Result<BrowseTrackRow> {
    let occ: i64 = row.get(4)?;
    Ok(BrowseTrackRow {
        id: row.get(0)?,
        title: row.get(1)?,
        artist: row.get(2)?,
        album: row.get(3)?,
        occurrence: occ.max(0) as u32,
    })
}

pub fn browse_tracks_page(
    db_path: String,
    kind: String,
    filter: String,
    limit: u32,
    offset: u32,
    filter_policy: Option<BrowseFilterPolicy>,
) -> Result<Vec<BrowseTrackRow>, String> {
    if limit == 0 {
        return Ok(Vec::new());
    }
    let conn = get_connection(&db_path)?;
    let limit_i64 = i64::from(limit.min(200));
    let offset_i64 = i64::from(offset);

    if kind == "playlist" {
        let Ok(playlist_id) = filter.trim().parse::<i64>() else {
            return Ok(Vec::new());
        };
        if playlist_id <= 0 {
            return Ok(Vec::new());
        }
        let mut stmt = conn
            .prepare(
                "SELECT track_id, title, artist, album, occurrence
                 FROM (
                     SELECT t.id AS track_id, t.title, t.artist, t.album,
                            (ROW_NUMBER() OVER (PARTITION BY pe.track_id ORDER BY pe.position ASC) - 1) AS occurrence,
                            pe.position
                     FROM playlist_entries pe
                     JOIN tracks t ON t.id = pe.track_id
                     WHERE pe.playlist_id = ?1 AND t.unavailable = 0
                 )
                 ORDER BY position ASC
                 LIMIT ?2 OFFSET ?3",
            )
            .map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map(params![playlist_id, limit_i64, offset_i64], map_browse_track)
            .map_err(|e| e.to_string())?;
        return rows
            .collect::<Result<Vec<_>, _>>()
            .map_err(|e| e.to_string());
    }

    if is_policy_active(filter_policy.as_ref()) {
        let policy = filter_policy.as_ref().expect("active filter policy");
        let min_dur = policy.min_duration_ms.max(0);
        let excluded = excluded_folder_set(policy);
        let recent_cap = if kind == "recent" { Some(500usize) } else { None };
        let (sql, filter_param): (&str, Option<String>) = match kind.as_str() {
            "songs" => (
                "SELECT t.id, t.path, t.title, t.artist, t.album, t.duration_ms, t.format, t.bitrate, t.cover_path, t.file_size
                 FROM tracks t INDEXED BY tracks_sort_title
                 WHERE t.unreadable = 0 AND t.unavailable = 0 AND COALESCE(t.duration_ms, 0) >= ?1
                 ORDER BY t.title_sort, t.id",
                None,
            ),
            "search" => {
                let trimmed = filter.trim();
                if trimmed.is_empty() {
                    return Ok(Vec::new());
                }
                let pat = format!("%{}%", escape_like_pattern(&normalize_for_search(trimmed)));
                (
                    "SELECT t.id, t.path, t.title, t.artist, t.album, t.duration_ms, t.format, t.bitrate, t.cover_path, t.file_size
                     FROM tracks t INDEXED BY tracks_sort_title
                     WHERE t.unreadable = 0 AND t.unavailable = 0 AND COALESCE(t.duration_ms, 0) >= ?1 AND t.search_text LIKE ?2 ESCAPE '\\'
                     ORDER BY t.title_sort, t.id",
                    Some(pat),
                )
            }
            "album" => {
                let trimmed = filter.trim();
                if trimmed.is_empty() {
                    return Ok(Vec::new());
                }
                (
                    "SELECT t.id, t.path, t.title, t.artist, t.album, t.duration_ms, t.format, t.bitrate, t.cover_path, t.file_size
                     FROM tracks t INDEXED BY tracks_sort_title
                     WHERE t.unreadable = 0 AND t.unavailable = 0 AND COALESCE(t.duration_ms, 0) >= ?1 AND trim(COALESCE(t.album, '')) = ?2
                     ORDER BY t.title_sort, t.id",
                    Some(trimmed.to_string()),
                )
            }
            "artist" => {
                let trimmed = filter.trim();
                if trimmed.is_empty() {
                    return Ok(Vec::new());
                }
                (
                    "SELECT t.id, t.path, t.title, t.artist, t.album, t.duration_ms, t.format, t.bitrate, t.cover_path, t.file_size
                     FROM tracks t INDEXED BY tracks_sort_title
                     WHERE t.unreadable = 0 AND t.unavailable = 0 AND COALESCE(t.duration_ms, 0) >= ?1 AND trim(COALESCE(t.artist, '')) = ?2
                     ORDER BY t.title_sort, t.id",
                    Some(trimmed.to_string()),
                )
            }
            "favorites" => (
                "SELECT t.id, t.path, t.title, t.artist, t.album, t.duration_ms, t.format, t.bitrate, t.cover_path, t.file_size
                 FROM tracks t
                 JOIN favorites f ON f.track_id = t.id
                 WHERE t.unreadable = 0 AND t.unavailable = 0 AND COALESCE(t.duration_ms, 0) >= ?1
                 ORDER BY f.added_at DESC",
                None,
            ),
            "recent" => (
                "SELECT t.id, t.path, t.title, t.artist, t.album, t.duration_ms, t.format, t.bitrate, t.cover_path, t.file_size
                 FROM tracks t
                 JOIN play_stats p ON p.track_id = t.id
                 WHERE t.unreadable = 0 AND t.unavailable = 0 AND COALESCE(t.duration_ms, 0) >= ?1 AND p.last_played IS NOT NULL
                 ORDER BY p.last_played DESC",
                None,
            ),
            _ => return Ok(Vec::new()),
        };

        let mut stmt = conn.prepare(sql).map_err(|e| e.to_string())?;
        let map_cand = |row: &rusqlite::Row<'_>| -> rusqlite::Result<BrowseCandidate> {
            Ok(BrowseCandidate {
                id: row.get(0)?,
                path: row.get(1)?,
                title: row.get(2)?,
                artist: row.get(3)?,
                album: row.get(4)?,
                duration_ms: row.get(5)?,
                format: row.get(6)?,
                bitrate: row.get(7)?,
                cover_path: row.get(8)?,
                file_size: row.get(9)?,
            })
        };
        let mut rows = match filter_param.as_deref() {
            Some(p) => stmt.query(params![min_dur, p]).map_err(|e| e.to_string())?,
            None => stmt.query(params![min_dur]).map_err(|e| e.to_string())?,
        };

        let limit_usize = limit.min(200) as usize;
        let offset_usize = offset as usize;
        if !policy.hide_duplicates {
            let mut out = Vec::with_capacity(limit_usize);
            let mut seen_allowed = 0usize;
            while let Some(row) = rows.next().map_err(|e| e.to_string())? {
                if recent_cap.is_some_and(|cap| seen_allowed >= cap) {
                    break;
                }
                let cand = map_cand(row).map_err(|e| e.to_string())?;
                if is_path_excluded(&cand.path, &excluded) {
                    continue;
                }
                if seen_allowed >= offset_usize {
                    out.push(BrowseTrackRow {
                        id: cand.id,
                        title: cand.title,
                        artist: cand.artist,
                        album: cand.album,
                        occurrence: 0,
                    });
                    if out.len() >= limit_usize {
                        break;
                    }
                }
                seen_allowed += 1;
            }
            return Ok(out);
        }

        let mut candidates = Vec::new();
        while let Some(row) = rows.next().map_err(|e| e.to_string())? {
            if recent_cap.is_some_and(|cap| candidates.len() >= cap) {
                break;
            }
            let cand = map_cand(row).map_err(|e| e.to_string())?;
            if is_path_excluded(&cand.path, &excluded) {
                continue;
            }
            candidates.push(cand);
        }
        let deduped = dedup::deduplicate_items(candidates, browse_candidate_meta);
        return Ok(deduped
            .into_iter()
            .skip(offset_usize)
            .take(limit_usize)
            .map(|cand| BrowseTrackRow {
                id: cand.id,
                title: cand.title,
                artist: cand.artist,
                album: cand.album,
                occurrence: 0,
            })
            .collect());
    }

    match kind.as_str() {
        "songs" => {
            let mut stmt = conn
                .prepare(
                    "SELECT t.id, t.title, t.artist, t.album, 0
                     FROM tracks t INDEXED BY tracks_sort_title
                     WHERE t.unreadable = 0 AND t.unavailable = 0
                     ORDER BY t.title_sort, t.id
                     LIMIT ?1 OFFSET ?2",
                )
                .map_err(|e| e.to_string())?;
            let rows = stmt
                .query_map(params![limit_i64, offset_i64], map_browse_track)
                .map_err(|e| e.to_string())?;
            rows.collect::<Result<Vec<_>, _>>()
                .map_err(|e| e.to_string())
        }
        "search" => {
            let trimmed = filter.trim();
            if trimmed.is_empty() {
                return Ok(Vec::new());
            }
            let pat = format!("%{}%", escape_like_pattern(&normalize_for_search(trimmed)));
            let mut stmt = conn
                .prepare(
                    "SELECT t.id, t.title, t.artist, t.album, 0
                     FROM tracks t INDEXED BY tracks_sort_title
                     WHERE t.unreadable = 0 AND t.unavailable = 0 AND t.search_text LIKE ?1 ESCAPE '\\'
                     ORDER BY t.title_sort, t.id
                     LIMIT ?2 OFFSET ?3",
                )
                .map_err(|e| e.to_string())?;
            let rows = stmt
                .query_map(params![pat, limit_i64, offset_i64], map_browse_track)
                .map_err(|e| e.to_string())?;
            rows.collect::<Result<Vec<_>, _>>()
                .map_err(|e| e.to_string())
        }
        "album" => {
            let trimmed = filter.trim();
            if trimmed.is_empty() {
                return Ok(Vec::new());
            }
            let mut stmt = conn
                .prepare(
                    "SELECT t.id, t.title, t.artist, t.album, 0
                     FROM tracks t INDEXED BY tracks_sort_title
                     WHERE t.unreadable = 0 AND t.unavailable = 0 AND trim(COALESCE(t.album, '')) = ?1
                     ORDER BY t.title_sort, t.id
                     LIMIT ?2 OFFSET ?3",
                )
                .map_err(|e| e.to_string())?;
            let rows = stmt
                .query_map(params![trimmed, limit_i64, offset_i64], map_browse_track)
                .map_err(|e| e.to_string())?;
            rows.collect::<Result<Vec<_>, _>>()
                .map_err(|e| e.to_string())
        }
        "artist" => {
            let trimmed = filter.trim();
            if trimmed.is_empty() {
                return Ok(Vec::new());
            }
            let mut stmt = conn
                .prepare(
                    "SELECT t.id, t.title, t.artist, t.album, 0
                     FROM tracks t INDEXED BY tracks_sort_title
                     WHERE t.unreadable = 0 AND t.unavailable = 0 AND trim(COALESCE(t.artist, '')) = ?1
                     ORDER BY t.title_sort, t.id
                     LIMIT ?2 OFFSET ?3",
                )
                .map_err(|e| e.to_string())?;
            let rows = stmt
                .query_map(params![trimmed, limit_i64, offset_i64], map_browse_track)
                .map_err(|e| e.to_string())?;
            rows.collect::<Result<Vec<_>, _>>()
                .map_err(|e| e.to_string())
        }
        "favorites" => {
            let mut stmt = conn
                .prepare(
                    "SELECT t.id, t.title, t.artist, t.album, 0
                     FROM tracks t
                     JOIN favorites f ON f.track_id = t.id
                     WHERE t.unreadable = 0 AND t.unavailable = 0
                     ORDER BY f.added_at DESC
                     LIMIT ?1 OFFSET ?2",
                )
                .map_err(|e| e.to_string())?;
            let rows = stmt
                .query_map(params![limit_i64, offset_i64], map_browse_track)
                .map_err(|e| e.to_string())?;
            rows.collect::<Result<Vec<_>, _>>()
                .map_err(|e| e.to_string())
        }
        "recent" => {
            if offset_i64 >= 500 {
                return Ok(Vec::new());
            }
            let capped = limit_i64.min(500 - offset_i64);
            let mut stmt = conn
                .prepare(
                    "SELECT t.id, t.title, t.artist, t.album, 0
                     FROM tracks t
                     JOIN play_stats p ON p.track_id = t.id
                     WHERE t.unreadable = 0 AND t.unavailable = 0 AND p.last_played IS NOT NULL
                     ORDER BY p.last_played DESC
                     LIMIT ?1 OFFSET ?2",
                )
                .map_err(|e| e.to_string())?;
            let rows = stmt
                .query_map(params![capped, offset_i64], map_browse_track)
                .map_err(|e| e.to_string())?;
            rows.collect::<Result<Vec<_>, _>>()
                .map_err(|e| e.to_string())
        }
        _ => Ok(Vec::new()),
    }
}

pub fn browse_groups_page(
    db_path: String,
    kind: String,
    limit: u32,
    offset: u32,
    filter_policy: Option<BrowseFilterPolicy>,
) -> Result<Vec<String>, String> {
    if limit == 0 {
        return Ok(Vec::new());
    }
    let conn = get_connection(&db_path)?;
    let limit_i64 = i64::from(limit.min(200));
    let offset_i64 = i64::from(offset);

    if is_policy_active(filter_policy.as_ref()) {
        let policy = filter_policy.as_ref().expect("active filter policy");
        let min_dur = policy.min_duration_ms.max(0);
        let excluded = excluded_folder_set(policy);
        let (sql, is_album) = match kind.as_str() {
            "albums" => (
                "SELECT id, path, title, artist, album, duration_ms, format, bitrate, cover_path, file_size
                 FROM tracks INDEXED BY tracks_sort_album
                 WHERE unreadable = 0 AND unavailable = 0 AND album_sort != ''
                   AND length(CAST(trim(album) AS BLOB)) <= 768
                   AND COALESCE(duration_ms, 0) >= ?1
                 ORDER BY album_sort, album, id",
                true,
            ),
            "artists" => (
                "SELECT id, path, title, artist, album, duration_ms, format, bitrate, cover_path, file_size
                 FROM tracks INDEXED BY tracks_sort_artist_group
                 WHERE unreadable = 0 AND unavailable = 0 AND artist_sort != ''
                   AND length(CAST(trim(artist) AS BLOB)) <= 768
                   AND COALESCE(duration_ms, 0) >= ?1
                 ORDER BY artist_sort, artist, id",
                false,
            ),
            _ => return Ok(Vec::new()),
        };
        let mut stmt = conn.prepare(sql).map_err(|e| e.to_string())?;
        let mut rows = stmt.query(params![min_dur]).map_err(|e| e.to_string())?;
        let mut candidates = Vec::new();
        while let Some(row) = rows.next().map_err(|e| e.to_string())? {
            let cand = BrowseCandidate {
                id: row.get(0).map_err(|e| e.to_string())?,
                path: row.get(1).map_err(|e| e.to_string())?,
                title: row.get(2).map_err(|e| e.to_string())?,
                artist: row.get(3).map_err(|e| e.to_string())?,
                album: row.get(4).map_err(|e| e.to_string())?,
                duration_ms: row.get(5).map_err(|e| e.to_string())?,
                format: row.get(6).map_err(|e| e.to_string())?,
                bitrate: row.get(7).map_err(|e| e.to_string())?,
                cover_path: row.get(8).map_err(|e| e.to_string())?,
                file_size: row.get(9).map_err(|e| e.to_string())?,
            };
            if is_path_excluded(&cand.path, &excluded) {
                continue;
            }
            candidates.push(cand);
        }
        let filtered = if policy.hide_duplicates {
            dedup::deduplicate_items(candidates, browse_candidate_meta)
        } else {
            candidates
        };
        let mut seen = HashSet::new();
        let mut groups = Vec::new();
        for cand in filtered {
            let raw = if is_album {
                cand.album.as_deref()
            } else {
                cand.artist.as_deref()
            };
            if let Some(name) = raw.map(str::trim).filter(|n| !n.is_empty() && n.len() <= 768) {
                if seen.insert(name.to_string()) {
                    groups.push(name.to_string());
                }
            }
        }
        return Ok(groups
            .into_iter()
            .skip(offset as usize)
            .take(limit.min(200) as usize)
            .collect());
    }

    let sql = match kind.as_str() {
        "albums" => {
            "SELECT trim(album) FROM tracks INDEXED BY tracks_sort_album
             WHERE unreadable = 0 AND unavailable = 0 AND album_sort != ''
               AND length(CAST(trim(album) AS BLOB)) <= 768
             GROUP BY album_sort, album
             ORDER BY album_sort, album
             LIMIT ?1 OFFSET ?2"
        }
        "artists" => {
            "SELECT trim(artist) FROM tracks INDEXED BY tracks_sort_artist_group
             WHERE unreadable = 0 AND unavailable = 0 AND artist_sort != ''
               AND length(CAST(trim(artist) AS BLOB)) <= 768
             GROUP BY artist_sort, artist
             ORDER BY artist_sort, artist
             LIMIT ?1 OFFSET ?2"
        }
        _ => return Ok(Vec::new()),
    };
    let mut stmt = conn.prepare(sql).map_err(|e| e.to_string())?;
    let rows = stmt
        .query_map(params![limit_i64, offset_i64], |r| r.get(0))
        .map_err(|e| e.to_string())?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())
}

pub fn browse_playlists_page(
    db_path: String,
    limit: u32,
    offset: u32,
) -> Result<Vec<BrowsePlaylistRow>, String> {
    if limit == 0 {
        return Ok(Vec::new());
    }
    let conn = get_connection(&db_path)?;
    let limit = i64::from(limit.min(200));
    let offset = i64::from(offset);
    let mut stmt = conn
        .prepare("SELECT id, name FROM playlists ORDER BY name COLLATE NOCASE LIMIT ?1 OFFSET ?2")
        .map_err(|e| e.to_string())?;
    let rows = stmt
        .query_map(params![limit, offset], |r| {
            Ok(BrowsePlaylistRow {
                id: r.get(0)?,
                name: r.get(1)?,
            })
        })
        .map_err(|e| e.to_string())?;
    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())
}

pub fn find_track_by_path(db_path: String, path: String) -> Result<Option<Track>, String> {
    let trimmed = path.trim();
    if trimmed.is_empty() {
        return Ok(None);
    }
    let conn = get_connection(&db_path)?;
    let exact_sql = format!(
        "{TRACK_SELECT} WHERE t.unreadable = 0 AND t.unavailable = 0 AND t.path = ?1 LIMIT 1"
    );
    if let Some(track) = conn
        .query_row(&exact_sql, params![trimmed], map_track)
        .optional()
        .map_err(|e| e.to_string())?
    {
        return Ok(Some(track));
    }

    let bytes = trimmed.as_bytes();
    let looks_windows_drive = bytes.len() >= 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':';
    if cfg!(windows) || trimmed.contains('\\') || looks_windows_drive {
        let mut win_norm = trimmed.replace('/', "\\");
        while win_norm.len() > 3 && win_norm.ends_with('\\') {
            win_norm.pop();
        }
        let norm_sql = format!(
            "{TRACK_SELECT} WHERE t.unreadable = 0 AND t.unavailable = 0 AND replace(t.path, '/', '\\') = ?1 COLLATE NOCASE LIMIT 1"
        );
        return conn
            .query_row(&norm_sql, params![win_norm], map_track)
            .optional()
            .map_err(|e| e.to_string());
    }
    Ok(None)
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
