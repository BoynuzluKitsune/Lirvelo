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

fn migrate(conn: &Connection) -> Result<(), String> {
    let version: i32 = conn
        .pragma_query_value(None, "user_version", |row| row.get(0))
        .map_err(|e| e.to_string())?;
    if version > SCHEMA_VERSION {
        return Err(format!(
            "Database schema {version} is newer than supported schema {SCHEMA_VERSION}"
        ));
    }
    if version < 1 {
        let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
        tx.execute_batch(
            "CREATE TABLE tracks (
                id INTEGER PRIMARY KEY,
                path TEXT NOT NULL UNIQUE,
                title TEXT NOT NULL,
                artist TEXT,
                album TEXT,
                album_artist TEXT,
                duration_ms INTEGER,
                track_no INTEGER,
                year INTEGER,
                format TEXT,
                bitrate INTEGER,
                sample_rate INTEGER,
                bit_depth INTEGER,
                channels INTEGER,
                cover_path TEXT,
                file_modified INTEGER NOT NULL,
                file_size INTEGER NOT NULL DEFAULT 0,
                added_at INTEGER NOT NULL,
                unreadable INTEGER NOT NULL DEFAULT 0,
                search_text TEXT NOT NULL DEFAULT '',
                norm_artist TEXT NOT NULL DEFAULT '',
                norm_album TEXT NOT NULL DEFAULT '',
                replaygain_track_gain REAL,
                replaygain_album_gain REAL,
                replaygain_track_peak REAL
            );
            CREATE TABLE favorites (track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE, added_at INTEGER NOT NULL);
            CREATE TABLE play_stats (track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE, play_count INTEGER NOT NULL DEFAULT 0, last_played INTEGER);
            CREATE INDEX tracks_title_idx ON tracks(title COLLATE NOCASE);
            CREATE INDEX tracks_artist_idx ON tracks(artist COLLATE NOCASE);
            CREATE INDEX tracks_album_idx ON tracks(album COLLATE NOCASE);
            CREATE INDEX tracks_search_idx ON tracks(search_text);
            CREATE INDEX tracks_unreadable_idx ON tracks(unreadable);
            CREATE TABLE IF NOT EXISTS playback_state (
                id INTEGER PRIMARY KEY CHECK (id = 1),
                queue_json TEXT NOT NULL,
                current_index INTEGER NOT NULL,
                position_ms INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS lyrics (
                track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
                source TEXT NOT NULL,
                synced_lrc TEXT,
                plain TEXT,
                status TEXT NOT NULL,
                fetched_at INTEGER NOT NULL,
                last_attempt_at INTEGER NOT NULL,
                last_checked_at INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX lyrics_status_idx ON lyrics(status);
            CREATE TABLE IF NOT EXISTS playlists (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                created_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS playlist_entries (
                playlist_id INTEGER REFERENCES playlists(id) ON DELETE CASCADE,
                position INTEGER NOT NULL,
                track_id INTEGER REFERENCES tracks(id) ON DELETE CASCADE,
                PRIMARY KEY (playlist_id, position)
            );
            CREATE INDEX playlist_entries_track_idx ON playlist_entries(track_id);
            PRAGMA user_version = 10;",
        )
        .map_err(|e| e.to_string())?;
        tx.commit().map_err(|e| e.to_string())?;
        migrate_library_sort(conn)?;
        migrate_playlist_entry_ids(conn)?;
        return ensure_track_metadata_overrides(conn);
    }
    if version < 2 {
        let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
        tx.execute_batch(
            "ALTER TABLE tracks ADD COLUMN unreadable INTEGER NOT NULL DEFAULT 0;
             ALTER TABLE tracks ADD COLUMN search_text TEXT NOT NULL DEFAULT '';
             ALTER TABLE tracks ADD COLUMN norm_artist TEXT NOT NULL DEFAULT '';
             ALTER TABLE tracks ADD COLUMN norm_album TEXT NOT NULL DEFAULT '';
             CREATE INDEX IF NOT EXISTS tracks_search_idx ON tracks(search_text);
             CREATE INDEX IF NOT EXISTS tracks_unreadable_idx ON tracks(unreadable);
             UPDATE tracks SET unreadable = 1 WHERE duration_ms IS NULL;",
        )
        .map_err(|e| e.to_string())?;

        struct MigrationRow {
            id: i64,
            title: String,
            artist: Option<String>,
            album: Option<String>,
            album_artist: Option<String>,
        }

        let rows: Vec<MigrationRow> = {
            let mut stmt = tx
                .prepare("SELECT id, title, artist, album, album_artist FROM tracks")
                .map_err(|e| e.to_string())?;
            let mapped = stmt
                .query_map([], |r| {
                    Ok(MigrationRow {
                        id: r.get(0)?,
                        title: r.get(1)?,
                        artist: r.get(2)?,
                        album: r.get(3)?,
                        album_artist: r.get(4)?,
                    })
                })
                .map_err(|e| e.to_string())?;
            let mut items = Vec::new();
            for item in mapped {
                items.push(item.map_err(|e| e.to_string())?);
            }
            items
        };

        for row in rows {
            let norm_title = normalize_for_search(&row.title);
            let norm_art = row
                .artist
                .as_deref()
                .map(normalize_for_search)
                .unwrap_or_default();
            let norm_alb = row
                .album
                .as_deref()
                .map(normalize_for_search)
                .unwrap_or_default();
            let norm_alb_art = row
                .album_artist
                .as_deref()
                .map(normalize_for_search)
                .unwrap_or_default();
            let search_text = format!("{norm_title} {norm_art} {norm_alb} {norm_alb_art}");
            tx.execute(
                "UPDATE tracks SET search_text = ?1, norm_artist = ?2, norm_album = ?3 WHERE id = ?4",
                params![search_text, norm_art, norm_alb, row.id],
            )
            .map_err(|e| e.to_string())?;
        }

        tx.execute_batch("PRAGMA user_version = 2;")
            .map_err(|e| e.to_string())?;
        tx.commit().map_err(|e| e.to_string())?;
    }
    if version < 3 {
        let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS playback_state (
                id INTEGER PRIMARY KEY CHECK (id = 1),
                queue_json TEXT NOT NULL,
                current_index INTEGER NOT NULL,
                position_ms INTEGER NOT NULL
            );
            PRAGMA user_version = 3;",
        )
        .map_err(|e| e.to_string())?;
        tx.commit().map_err(|e| e.to_string())?;
    }
    if version < 4 {
        let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS lyrics (
                track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
                source TEXT NOT NULL,
                synced_lrc TEXT,
                plain TEXT,
                status TEXT NOT NULL,
                fetched_at INTEGER NOT NULL,
                last_attempt_at INTEGER NOT NULL
            );
            PRAGMA user_version = 4;",
        )
        .map_err(|e| e.to_string())?;
        tx.commit().map_err(|e| e.to_string())?;
    }
    if version < 5 {
        let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS playlists (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                created_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS playlist_entries (
                playlist_id INTEGER REFERENCES playlists(id) ON DELETE CASCADE,
                position INTEGER NOT NULL,
                track_id INTEGER REFERENCES tracks(id) ON DELETE CASCADE,
                PRIMARY KEY (playlist_id, position)
            );
            PRAGMA user_version = 5;",
        )
        .map_err(|e| e.to_string())?;
        tx.commit().map_err(|e| e.to_string())?;
    }
    if version < 6 {
        let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
        tx.execute_batch(
            "ALTER TABLE tracks ADD COLUMN replaygain_track_gain REAL;
             ALTER TABLE tracks ADD COLUMN replaygain_album_gain REAL;
             ALTER TABLE tracks ADD COLUMN replaygain_track_peak REAL;
             PRAGMA user_version = 6;",
        )
        .map_err(|e| e.to_string())?;
        tx.commit().map_err(|e| e.to_string())?;
    }
    if version < 7 {
        let has_file_size: bool = conn
            .prepare("PRAGMA table_info(tracks)")
            .and_then(|mut stmt| {
                let names: Vec<String> = stmt
                    .query_map([], |r| r.get::<_, String>(1))?
                    .filter_map(Result::ok)
                    .collect();
                Ok(names.iter().any(|n| n == "file_size"))
            })
            .unwrap_or(false);
        let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
        if !has_file_size {
            tx.execute_batch("ALTER TABLE tracks ADD COLUMN file_size INTEGER NOT NULL DEFAULT 0;")
                .map_err(|e| e.to_string())?;
        }
        tx.execute_batch("PRAGMA user_version = 7;")
            .map_err(|e| e.to_string())?;
        tx.commit().map_err(|e| e.to_string())?;
    }
    if version < 8 {
        let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
        tx.execute_batch(
            "CREATE INDEX IF NOT EXISTS tracks_album_idx ON tracks(album COLLATE NOCASE);
             CREATE TABLE IF NOT EXISTS lyrics (
                 track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
                 source TEXT NOT NULL,
                 synced_lrc TEXT,
                 plain TEXT,
                 status TEXT NOT NULL,
                 fetched_at INTEGER NOT NULL,
                 last_attempt_at INTEGER NOT NULL
             );
             CREATE INDEX IF NOT EXISTS lyrics_status_idx ON lyrics(status);
             CREATE TABLE IF NOT EXISTS playlists (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 name TEXT NOT NULL,
                 created_at INTEGER NOT NULL,
                 updated_at INTEGER NOT NULL
             );
             CREATE TABLE IF NOT EXISTS playlist_entries (
                 playlist_id INTEGER REFERENCES playlists(id) ON DELETE CASCADE,
                 position INTEGER NOT NULL,
                 track_id INTEGER REFERENCES tracks(id) ON DELETE CASCADE,
                 PRIMARY KEY (playlist_id, position)
             );
             CREATE INDEX IF NOT EXISTS playlist_entries_track_idx ON playlist_entries(track_id);
             PRAGMA user_version = 8;",
        )
        .map_err(|e| e.to_string())?;
        tx.commit().map_err(|e| e.to_string())?;
    }
    if version < 9 {
        let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
        // Normalize playlist_entries positions to contiguous 0..N-1 per playlist.
        let playlist_ids: Vec<i64> = {
            let mut stmt = tx
                .prepare("SELECT id FROM playlists")
                .map_err(|e| e.to_string())?;
            let rows = stmt
                .query_map([], |r| r.get(0))
                .map_err(|e| e.to_string())?;
            rows.collect::<Result<Vec<_>, _>>()
                .map_err(|e| e.to_string())?
        };
        for pid in playlist_ids {
            let tids: Vec<i64> = {
                let mut stmt = tx
                    .prepare(
                        "SELECT track_id FROM playlist_entries WHERE playlist_id = ?1 ORDER BY position ASC, rowid ASC",
                    )
                    .map_err(|e| e.to_string())?;
                let rows = stmt
                    .query_map([pid], |r| r.get(0))
                    .map_err(|e| e.to_string())?;
                rows.collect::<Result<Vec<_>, _>>()
                    .map_err(|e| e.to_string())?
            };
            tx.execute("DELETE FROM playlist_entries WHERE playlist_id = ?1", [pid])
                .map_err(|e| e.to_string())?;
            let mut ins = tx
                .prepare(
                    "INSERT INTO playlist_entries(playlist_id, position, track_id) VALUES(?1, ?2, ?3)",
                )
                .map_err(|e| e.to_string())?;
            for (pos, tid) in tids.into_iter().enumerate() {
                ins.execute(params![pid, pos as i64, tid])
                    .map_err(|e| e.to_string())?;
            }
        }
        tx.execute_batch("PRAGMA user_version = 9;")
            .map_err(|e| e.to_string())?;
        tx.commit().map_err(|e| e.to_string())?;
    }
    if version < 10 {
        let has_last_checked_at: bool = conn
            .prepare("PRAGMA table_info(lyrics)")
            .and_then(|mut stmt| {
                let names: Vec<String> = stmt
                    .query_map([], |r| r.get::<_, String>(1))?
                    .filter_map(Result::ok)
                    .collect();
                Ok(names.iter().any(|n| n == "last_checked_at"))
            })
            .unwrap_or(false);
        let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
        if !has_last_checked_at {
            tx.execute_batch(
                "ALTER TABLE lyrics ADD COLUMN last_checked_at INTEGER NOT NULL DEFAULT 0;",
            )
            .map_err(|e| e.to_string())?;
        }
        tx.execute_batch(
            "UPDATE lyrics SET last_checked_at = last_attempt_at WHERE last_checked_at = 0;
             PRAGMA user_version = 10;",
        )
        .map_err(|e| e.to_string())?;
        tx.commit().map_err(|e| e.to_string())?;
    }
    if version < 11 {
        migrate_library_sort(conn)?;
    } else {
        add_track_availability(conn)?;
    }
    if version < 12 {
        migrate_playlist_entry_ids(conn)?;
    }
    ensure_track_metadata_overrides(conn)
}

fn ensure_track_metadata_overrides(conn: &Connection) -> Result<(), String> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS track_metadata_overrides (
            track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
            cover_edited INTEGER NOT NULL DEFAULT 0
         );",
    )
    .map_err(|e| e.to_string())
}

fn migrate_playlist_entry_ids(conn: &Connection) -> Result<(), String> {
    let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
    let has_entry_id: bool = tx
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM pragma_table_info('playlist_entries') WHERE name = 'entry_id')",
            [],
            |row| row.get(0),
        )
        .map_err(|e| e.to_string())?;
    if !has_entry_id {
        tx.execute_batch(
            "CREATE TABLE playlist_entries_v12 (
                 entry_id INTEGER PRIMARY KEY AUTOINCREMENT,
                 playlist_id INTEGER REFERENCES playlists(id) ON DELETE CASCADE,
                 position INTEGER NOT NULL,
                 track_id INTEGER REFERENCES tracks(id) ON DELETE CASCADE,
                 UNIQUE (playlist_id, position)
             );
             INSERT INTO playlist_entries_v12(playlist_id, position, track_id)
                 SELECT playlist_id, position, track_id FROM playlist_entries ORDER BY playlist_id, position;
             DROP TABLE playlist_entries;
             ALTER TABLE playlist_entries_v12 RENAME TO playlist_entries;
             CREATE INDEX playlist_entries_track_idx ON playlist_entries(track_id);",
        )
        .map_err(|e| e.to_string())?;
    }
    tx.pragma_update(None, "user_version", 12)
        .map_err(|e| e.to_string())?;
    tx.commit().map_err(|e| e.to_string())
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

fn add_track_availability(conn: &Connection) -> Result<(), String> {
    // Early v11 databases already have the sort columns but lack availability.
    let exists: bool = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM pragma_table_xinfo('tracks') WHERE name = 'unavailable')",
            [],
            |row| row.get(0),
        )
        .map_err(|e| e.to_string())?;
    if !exists {
        conn.execute_batch("ALTER TABLE tracks ADD COLUMN unavailable INTEGER NOT NULL DEFAULT 0;")
            .map_err(|e| e.to_string())?;
    }
    Ok(())
}

fn migrate_library_sort(conn: &Connection) -> Result<(), String> {
    let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
    add_track_availability(&tx)?;
    let columns: HashSet<String> = tx
        .prepare("PRAGMA table_xinfo(tracks)")
        .and_then(|mut stmt| stmt.query_map([], |row| row.get(1))?.collect())
        .map_err(|e| e.to_string())?;
    for column in ["title", "artist", "album", "album_artist"] {
        if columns.contains(&format!("{column}_sort")) {
            continue;
        }
        let expression = crate::text_norm::turkish_sort_expression(column);
        tx.execute_batch(&format!(
            "ALTER TABLE tracks ADD COLUMN {column}_sort TEXT
             GENERATED ALWAYS AS ({expression}) VIRTUAL;"
        ))
        .map_err(|e| e.to_string())?;
    }
    tx.execute_batch(
        "CREATE INDEX IF NOT EXISTS tracks_sort_title ON tracks(title_sort, id) WHERE unreadable = 0;
         CREATE INDEX IF NOT EXISTS tracks_sort_artist ON tracks(artist_sort, title_sort, id) WHERE unreadable = 0;
         CREATE INDEX IF NOT EXISTS tracks_sort_added ON tracks(added_at DESC, id DESC) WHERE unreadable = 0;
         CREATE INDEX IF NOT EXISTS tracks_sort_duration ON tracks(duration_ms, id) WHERE unreadable = 0;
         CREATE INDEX IF NOT EXISTS tracks_sort_album ON tracks(album_sort, album, album_artist_sort, artist_sort, year)
             WHERE unreadable = 0;
         CREATE INDEX IF NOT EXISTS tracks_sort_artist_group ON tracks(artist_sort, artist, album)
             WHERE unreadable = 0;
         UPDATE tracks SET file_modified = -1
             WHERE lower(format) IN ('opus', 'ogg', 'oga');
         PRAGMA user_version = 11;",
    ).map_err(|e| e.to_string())?;
    tx.commit().map_err(|e| e.to_string())?;
    Ok(())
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

fn parse_replaygain(value: &str) -> Option<f64> {
    value
        .trim()
        .to_ascii_lowercase()
        .trim_end_matches("db")
        .trim()
        .parse::<f64>()
        .ok()
        .filter(|gain| gain.is_finite())
}

fn parse_opus_r128(value: &str) -> Option<f64> {
    let q78 = value.trim().parse::<i16>().ok()?;
    Some(f64::from(q78) / 256.0 + 5.0)
}

struct ParsedTrack {
    path: String,
    title: String,
    title_from_tag: bool,
    artist: Option<String>,
    album: Option<String>,
    album_artist: Option<String>,
    duration_ms: Option<i64>,
    track_no: Option<i64>,
    year: Option<i64>,
    format: Option<String>,
    bitrate: Option<i64>,
    sample_rate: Option<i64>,
    bit_depth: Option<i64>,
    channels: Option<i64>,
    cover_path: Option<String>,
    file_modified: i64,
    file_size: i64,
    unreadable: bool,
    search_text: String,
    norm_artist: String,
    norm_album: String,
    rg_track_gain: Option<f64>,
    rg_album_gain: Option<f64>,
    rg_track_peak: Option<f64>,
}

const UPSERT_TRACK_SQL: &str = "INSERT INTO tracks(
    path,title,artist,album,album_artist,duration_ms,track_no,year,format,
    bitrate,sample_rate,bit_depth,channels,cover_path,file_modified,file_size,added_at,
    unreadable,search_text,norm_artist,norm_album,replaygain_track_gain,replaygain_album_gain,replaygain_track_peak
) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,?17,?18,?19,?20,?21,?22,?23,?24)
ON CONFLICT(path) DO UPDATE SET
    title=CASE WHEN ?25 AND tracks.id NOT IN (SELECT track_id FROM track_metadata_overrides)
        THEN excluded.title ELSE tracks.title END,
    artist=CASE WHEN tracks.id IN (SELECT track_id FROM track_metadata_overrides)
        THEN tracks.artist ELSE COALESCE(excluded.artist, tracks.artist) END,
    album=CASE WHEN tracks.id IN (SELECT track_id FROM track_metadata_overrides)
        THEN tracks.album ELSE COALESCE(excluded.album, tracks.album) END,
    album_artist=COALESCE(excluded.album_artist, tracks.album_artist),
    duration_ms=excluded.duration_ms,
    track_no=COALESCE(excluded.track_no, tracks.track_no),
    year=CASE WHEN tracks.id IN (SELECT track_id FROM track_metadata_overrides)
        THEN tracks.year ELSE COALESCE(excluded.year, tracks.year) END,
    format=excluded.format,
    bitrate=excluded.bitrate,
    sample_rate=excluded.sample_rate,
    bit_depth=excluded.bit_depth,
    channels=excluded.channels,
    cover_path=CASE
        WHEN tracks.id IN (SELECT track_id FROM track_metadata_overrides WHERE cover_edited)
            OR tracks.cover_path LIKE '%/track_covers/%' OR tracks.cover_path LIKE '%\\track_covers\\%'
        THEN tracks.cover_path
        ELSE excluded.cover_path
    END,
    file_modified=excluded.file_modified,
    file_size=excluded.file_size,
    unreadable=excluded.unreadable,
    unavailable=0,
    search_text=excluded.search_text,
    norm_artist=excluded.norm_artist,
    norm_album=excluded.norm_album,
    replaygain_track_gain=excluded.replaygain_track_gain,
    replaygain_album_gain=excluded.replaygain_album_gain,
    replaygain_track_peak=excluded.replaygain_track_peak
RETURNING id,title,artist,album,album_artist";

#[flutter_rust_bridge::frb(ignore)]
#[derive(Debug, Default, Clone, Copy)]
struct IncrementalScanStats {
    total: u32,
    #[cfg_attr(not(test), allow(dead_code))]
    indexed: u32,
    #[cfg_attr(not(test), allow(dead_code))]
    skipped: u32,
    #[allow(dead_code)]
    unreadable: u32,
}

fn preload_cover_cache(covers_dir: &Path) -> HashMap<String, String> {
    let mut cache = HashMap::new();
    if let Ok(entries) = fs::read_dir(covers_dir) {
        for entry in entries.flatten() {
            let p = entry.path();
            if p.extension().and_then(|e| e.to_str()) == Some("jpg") {
                let valid = entry
                    .metadata()
                    .map(|m| m.is_file() && m.len() > 0)
                    .unwrap_or(false);
                if valid {
                    if let Some(stem) = p.file_stem().and_then(|s| s.to_str()) {
                        cache.insert(stem.to_string(), p.to_string_lossy().to_string());
                    }
                }
            }
        }
    }
    cache
}

fn find_sidecar_cover_bytes(audio_path: &Path) -> Option<Vec<u8>> {
    let dir = audio_path.parent()?;
    const NAMES: &[&str] = &[
        "cover.jpg",
        "cover.jpeg",
        "cover.png",
        "folder.jpg",
        "folder.jpeg",
        "folder.png",
        "front.jpg",
        "front.jpeg",
        "front.png",
        "album.jpg",
        "album.png",
    ];
    let entries = fs::read_dir(dir).ok()?;
    let mut best: Option<PathBuf> = None;
    let mut best_rank = usize::MAX;
    for entry in entries.flatten() {
        let p = entry.path();
        let is_regular_file = fs::symlink_metadata(&p)
            .map(|m| m.file_type().is_file())
            .unwrap_or(false);
        if !is_regular_file {
            continue;
        }
        let Some(fname) = p.file_name().and_then(|n| n.to_str()) else {
            continue;
        };
        let lower = fname.to_ascii_lowercase();
        if let Some(rank) = NAMES.iter().position(|&cand| cand == lower) {
            if rank < best_rank {
                best_rank = rank;
                best = Some(p);
                if rank == 0 {
                    break;
                }
            }
        }
    }
    let chosen = best?;
    let meta = fs::metadata(&chosen).ok()?;
    if meta.len() == 0 || meta.len() > 16 * 1024 * 1024 {
        return None;
    }
    fs::read(chosen).ok()
}

fn run_incremental_scan<F>(
    conn: &Connection,
    covers_dir: &Path,
    paths: Vec<MediaPath>,
    volumes: &[ScanVolume],
    on_progress: F,
) -> Result<IncrementalScanStats, String>
where
    F: FnMut(ScanProgress) + Send,
{
    run_scan(
        conn,
        covers_dir,
        paths,
        volumes,
        on_progress,
        parse_audio_metadata,
        |path| fs::metadata(path),
    )
}

#[cfg(feature = "bench-support")]
pub(crate) fn benchmark_rescan(conn: &Connection, covers: &Path, paths: Vec<MediaPath>) -> u32 {
    let count = paths.len();
    let stats = run_incremental_scan(conn, covers, paths, &[], |_| {}).unwrap();
    assert_eq!(stats.skipped as usize, count);
    stats.skipped
}

#[cfg(feature = "bench-support")]
pub(crate) fn release_benchmark_fixture(database: &str) {
    get_pool().lock().unwrap().remove(database);
    get_migrated().lock().unwrap().remove(database);
}

fn run_scan<F, P>(
    conn: &Connection,
    covers_dir: &Path,
    paths: Vec<MediaPath>,
    volumes: &[ScanVolume],
    on_progress: F,
    parse: P,
    metadata: impl Fn(&Path) -> io::Result<fs::Metadata>,
) -> Result<IncrementalScanStats, String>
where
    F: FnMut(ScanProgress) + Send,
    P: Fn(&Path, i64, i64, &Path, Option<&Mutex<HashMap<String, String>>>) -> Option<ParsedTrack>
        + Sync,
{
    if covers_dir
        .components()
        .any(|c| matches!(c, Component::ParentDir))
    {
        return Err("Invalid covers directory path".to_string());
    }
    fs::create_dir_all(covers_dir).map_err(|e| e.to_string())?;

    let total_usize = paths.len();
    let total = total_usize as u32;
    let mut seen = HashSet::with_capacity(paths.len());
    let mut failed = HashSet::new();
    let mut to_parse: Vec<(String, i64, i64)> = Vec::new();

    // Live atomic counters updated on every single file across filter + parallel parse phases.
    let scanned_count = AtomicUsize::new(0);
    let found_count = AtomicUsize::new(0);
    let skipped_count = AtomicUsize::new(0);
    let unreadable_count = AtomicUsize::new(0);
    let indexed_count = AtomicUsize::new(0);
    let scan_start = Instant::now();
    let last_emit_ms = AtomicU64::new(0);
    let progress_cb = Mutex::new((0u32, on_progress));

    let emit_progress = |force: bool, current_path: &str, finished: bool| {
        let elapsed_ms = scan_start.elapsed().as_millis() as u64;
        if !force {
            let prev = last_emit_ms.load(Ordering::Relaxed);
            if elapsed_ms.saturating_sub(prev) < 85 {
                return;
            }
            if last_emit_ms
                .compare_exchange(prev, elapsed_ms, Ordering::AcqRel, Ordering::Relaxed)
                .is_err()
            {
                return;
            }
        } else {
            last_emit_ms.store(elapsed_ms, Ordering::Release);
        }

        if let Ok(mut guard) = progress_cb.lock() {
            let (ref mut max_emitted, ref mut cb) = *guard;
            let raw_processed = if finished {
                total
            } else {
                (scanned_count.load(Ordering::Acquire).min(total_usize)) as u32
            };
            let processed = raw_processed.max(*max_emitted).min(total);
            *max_emitted = processed;

            let found = found_count.load(Ordering::Acquire).min(total_usize) as u32;
            let indexed = indexed_count.load(Ordering::Acquire).min(total_usize) as u32;
            let skipped = skipped_count.load(Ordering::Acquire).min(total_usize) as u32;
            let unreadable = unreadable_count.load(Ordering::Acquire).min(total_usize) as u32;

            cb(ScanProgress {
                processed,
                total,
                current_path: current_path.to_string(),
                finished,
                error: None,
                indexed,
                skipped,
                unreadable,
                scanned_count: processed,
                total_count: total,
                found_count: found,
            });
        }
    };

    // Emit initial snapshot immediately so UI never stays stuck at "0 / 0".
    if total > 0 {
        emit_progress(true, "", false);
    }

    // 1. Pre-fetch existing (path -> (file_modified, file_size, unreadable, cover_path)) in a single fast query.
    let existing_map: HashMap<String, (i64, i64, i64, Option<String>)> = {
        let mut stmt = conn
            .prepare(
                "SELECT path, file_modified, file_size, unreadable, cover_path
                 FROM tracks WHERE unavailable = 0",
            )
            .map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map([], |r| {
                Ok((r.get(0)?, (r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)))
            })
            .map_err(|e| e.to_string())?;
        rows.collect::<Result<_, _>>().map_err(|e| e.to_string())?
    };

    let probe_timing = (option_env!("LIRVELO_SCAN_TIMING") == Some("1")).then(Instant::now);
    // 2. Fast incremental filter: skip unchanged files without opening or parsing tags,
    //    unless their previously cached cover file was deleted or corrupted on disk.
    for item in paths {
        let path = Path::new(&item.path);
        if !is_audio(path) {
            scanned_count.fetch_add(1, Ordering::Relaxed);
            emit_progress(false, &item.path, false);
            continue;
        }
        let meta = match metadata(path) {
            Ok(m) if m.is_file() => m,
            Err(e) if e.kind() == ErrorKind::NotFound => {
                scanned_count.fetch_add(1, Ordering::Relaxed);
                emit_progress(false, &item.path, false);
                continue;
            }
            _ => {
                failed.insert(item.path.clone());
                unreadable_count.fetch_add(1, Ordering::Relaxed);
                scanned_count.fetch_add(1, Ordering::Relaxed);
                emit_progress(false, &item.path, false);
                continue;
            }
        };
        let disk_size = meta.len() as i64;
        seen.insert(item.path.clone());

        if let Some((old_mod, old_size, old_unread, old_cover)) = existing_map.get(&item.path) {
            let size_unchanged = *old_size == 0 || *old_size == disk_size;
            let cover_intact = match old_cover.as_deref() {
                Some(cp) if !cp.trim().is_empty() => fs::metadata(cp)
                    .map(|m| m.is_file() && m.len() > 0)
                    .unwrap_or(false),
                _ => true,
            };
            if *old_mod == item.file_modified && size_unchanged && cover_intact {
                skipped_count.fetch_add(1, Ordering::Relaxed);
                if *old_unread == 1 {
                    unreadable_count.fetch_add(1, Ordering::Relaxed);
                } else {
                    found_count.fetch_add(1, Ordering::Relaxed);
                }
                let done = scanned_count.fetch_add(1, Ordering::Relaxed) + 1;
                emit_progress(done == 1, &item.path, false);
                continue;
            }
        }

        to_parse.push((item.path, item.file_modified, disk_size));
    }

    if let Some(start) = probe_timing {
        log::info!(
            "scan_timing filesystem_filter_us={}",
            start.elapsed().as_micros()
        );
    }

    // Force an update after fast-skip filtering if any files were skipped.
    if skipped_count.load(Ordering::Relaxed) > 0 && !to_parse.is_empty() {
        emit_progress(true, "", false);
    }

    // 3. Parse only new or modified files in parallel using a bounded thread pool (2..=4 threads),
    //    streaming live progress updates via AtomicUsize every ~85ms.
    let parse_timing = (option_env!("LIRVELO_SCAN_TIMING") == Some("1")).then(Instant::now);
    let parse_results = if to_parse.is_empty() {
        Vec::new()
    } else {
        let cover_cache = Mutex::new(preload_cover_cache(covers_dir));
        let next_idx = AtomicUsize::new(0);
        let worker_count = std::thread::available_parallelism()
            .map(|n| n.get())
            .unwrap_or(2)
            .clamp(2, 4)
            .min(to_parse.len());

        let results = Mutex::new(Vec::with_capacity(to_parse.len()));
        std::thread::scope(|s| {
            for _ in 0..worker_count {
                let to_parse_ref = &to_parse;
                let next_idx_ref = &next_idx;
                let cover_cache_ref = &cover_cache;
                let results_ref = &results;
                let scanned_ref = &scanned_count;
                let found_ref = &found_count;
                let unreadable_ref = &unreadable_count;
                let indexed_ref = &indexed_count;
                let emit_ref = &emit_progress;
                let parse_ref = &parse;
                s.spawn(move || {
                    let mut local = Vec::new();
                    loop {
                        let idx = next_idx_ref.fetch_add(1, Ordering::Relaxed);
                        if idx >= to_parse_ref.len() {
                            break;
                        }
                        let (ref p_str, modified, file_size) = to_parse_ref[idx];
                        let parsed = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                            parse_ref(
                                Path::new(p_str),
                                modified,
                                file_size,
                                covers_dir,
                                Some(cover_cache_ref),
                            )
                        }))
                        .unwrap_or_else(|_| {
                            log::warn!("Audio tag parser panicked");
                            None
                        });
                        if parsed.as_ref().is_none_or(|track| track.unreadable) {
                            unreadable_ref.fetch_add(1, Ordering::Relaxed);
                        } else {
                            found_ref.fetch_add(1, Ordering::Relaxed);
                        }
                        if parsed.is_some() {
                            indexed_ref.fetch_add(1, Ordering::Relaxed);
                        }
                        let done = scanned_ref.fetch_add(1, Ordering::Relaxed) + 1;
                        emit_ref(done == 1, p_str, false);
                        local.push(parsed.ok_or(p_str.as_str()));
                    }
                    if let Ok(mut guard) = results_ref.lock() {
                        guard.extend(local);
                    }
                });
            }
        });
        results.into_inner().unwrap_or_default()
    };
    let parsed_tracks: Vec<_> = parse_results
        .into_iter()
        .filter_map(|result| match result {
            Ok(track) => Some(track),
            Err(path) => {
                failed.insert(path.to_owned());
                None
            }
        })
        .collect();

    if let Some(start) = parse_timing {
        log::info!(
            "scan_timing rust_parse_ms={} candidates={}",
            start.elapsed().as_millis(),
            to_parse.len()
        );
    }
    let write_timing = parse_timing.map(|_| Instant::now());
    // 4. Bulk upsert in 500-row transactions + remove missing tracks.
    let mut committed_indexed: u32 = 0;
    let ts = now();

    for chunk in parsed_tracks.chunks(500) {
        let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
        {
            let mut stmt = tx.prepare(UPSERT_TRACK_SQL).map_err(|e| e.to_string())?;
            for track in chunk {
                upsert_parsed_track(&tx, &mut stmt, track, ts)?;
                committed_indexed += 1;
            }
        }
        tx.commit().map_err(|e| e.to_string())?;
        emit_progress(
            false,
            chunk.last().map(|t| t.path.as_str()).unwrap_or(""),
            false,
        );
    }

    let reconcile_timing = write_timing.map(|_| Instant::now());
    remove_missing_tracks_with_mount_check(conn, &seen, &failed, volumes, Path::is_dir, metadata)?;
    if let Some(start) = reconcile_timing {
        log::info!(
            "scan_timing reconciliation_us={}",
            start.elapsed().as_micros()
        );
    }
    if let Some(start) = write_timing {
        log::info!(
            "scan_timing sqlite_write_and_reconcile_ms={} indexed={committed_indexed}",
            start.elapsed().as_millis()
        );
    }

    let skipped = skipped_count.load(Ordering::Relaxed) as u32;
    let unreadable = unreadable_count.load(Ordering::Relaxed) as u32;
    indexed_count.store(committed_indexed as usize, Ordering::Relaxed);

    emit_progress(true, "", true);

    Ok(IncrementalScanStats {
        total,
        indexed: committed_indexed,
        skipped,
        unreadable,
    })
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
        if let Ok(json) = serde_json::to_string(&progress) {
            let _ = sink.add(json);
        }
    })?;

    let _ = run_sqlite_idle_maintenance(&conn, true);
    drop(conn);
    shrink_pooled_connections(&db_path);

    Ok(stats.total)
}

fn removable_storage_volume_root(track_path: &str) -> Option<String> {
    let rest = track_path.strip_prefix("/storage/")?;
    let volume = rest.split('/').next()?;
    if volume.is_empty()
        || volume.eq_ignore_ascii_case("emulated")
        || volume.eq_ignore_ascii_case("self")
    {
        return None;
    }
    Some(format!("/storage/{volume}"))
}

fn remove_missing_tracks_with_mount_check(
    conn: &Connection,
    seen: &HashSet<String>,
    failed: &HashSet<String>,
    volumes: &[ScanVolume],
    is_mount_present: impl Fn(&Path) -> bool,
    metadata: impl Fn(&Path) -> io::Result<fs::Metadata>,
) -> Result<(), String> {
    let missing = (|| -> rusqlite::Result<Vec<String>> {
        let mut stmt = conn.prepare("SELECT path FROM tracks")?;
        let mut rows = stmt.query([])?;
        let mut missing = Vec::new();
        while let Some(row) = rows.next()? {
            let path: &str = row.get_ref(0)?.as_str().map_err(|error| {
                rusqlite::Error::FromSqlConversionFailure(
                    0,
                    rusqlite::types::Type::Text,
                    Box::new(error),
                )
            })?;
            if !seen.contains(path) || failed.contains(path) {
                missing.push(path.to_owned());
            }
        }
        Ok(missing)
    })()
    .map_err(|e| e.to_string())?;

    if missing.is_empty() {
        return Ok(());
    }

    let mut paths_to_delete = Vec::new();
    let mut paths_unavailable = Vec::new();
    for path in missing {
        let track_path = Path::new(&path);
        let removable_root = removable_storage_volume_root(&path);
        let mut matching = volumes.iter().filter(|volume| {
            let scope = Path::new(&volume.scope);
            scope.has_root()
                && scope.parent().is_some()
                && !scope.components().any(|part| part == Component::ParentDir)
                && track_path.starts_with(scope)
                && removable_root
                    .as_deref()
                    .is_none_or(|root| scope == Path::new(root))
        });
        let confirmed_scope = matching
            .next()
            .filter(|volume| volume.completed && matching.all(|other| other.completed))
            .map(|volume| Path::new(&volume.scope));
        // Keep the empty-snapshot guard even if the provider reports success.
        let confirmed_missing =
            !seen.is_empty() && !failed.contains(&path) && confirmed_scope.is_some_and(|scope| {
                matches!(metadata(track_path), Err(error) if error.kind() == ErrorKind::NotFound)
                    && is_mount_present(scope)
            });
        if confirmed_missing {
            paths_to_delete.push(path);
        } else {
            paths_unavailable.push(path);
        }
    }

    let delete_json = serde_json::to_string(&paths_to_delete).map_err(|e| e.to_string())?;
    let unavailable_json = serde_json::to_string(&paths_unavailable).map_err(|e| e.to_string())?;
    let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
    tx.execute(
        "UPDATE tracks SET unavailable = 1 WHERE unavailable = 0
         AND path IN (SELECT value FROM json_each(?1))",
        [unavailable_json],
    )
    .map_err(|e| e.to_string())?;
    tx.execute(
        "DELETE FROM tracks WHERE path IN (SELECT value FROM json_each(?1))",
        [delete_json],
    )
    .map_err(|e| e.to_string())?;
    tx.commit().map_err(|e| e.to_string())?;
    Ok(())
}

fn is_audio(path: &Path) -> bool {
    path.extension()
        .and_then(|v| v.to_str())
        .is_some_and(|e| EXTENSIONS.contains(&e.to_ascii_lowercase().as_str()))
}

fn parse_audio_metadata(
    path: &Path,
    modified: i64,
    file_size: i64,
    covers: &Path,
    cover_cache: Option<&Mutex<HashMap<String, String>>>,
) -> Option<ParsedTrack> {
    let parse_options = ParseOptions::new().parsing_mode(ParsingMode::Relaxed);
    let parsed = if file_size <= 0 {
        log::debug!("Audio unreadable: empty file");
        None
    } else {
        match Probe::open(path) {
            Ok(probe) => match probe.options(parse_options).read() {
                Ok(file) => Some(file),
                Err(e) => {
                    log::debug!("Audio unreadable: parse error ({:?})", e);
                    let mut cause = e.source();
                    while let Some(error) = cause {
                        if error.downcast_ref::<io::Error>().is_some_and(|io| {
                            matches!(io.kind(), ErrorKind::NotFound | ErrorKind::PermissionDenied)
                                || (io.raw_os_error().is_some()
                                    && io.kind() != ErrorKind::InvalidInput)
                        }) {
                            return None;
                        }
                        cause = error.source();
                    }
                    None
                }
            },
            Err(e) => {
                log::debug!("Audio unreadable: open error ({:?})", e);
                return None;
            }
        }
    };
    Some(build_parsed_track(
        path,
        modified,
        file_size,
        covers,
        cover_cache,
        parsed,
    ))
}

fn build_parsed_track(
    path: &Path,
    modified: i64,
    file_size: i64,
    covers: &Path,
    cover_cache: Option<&Mutex<HashMap<String, String>>>,
    parsed: Option<lofty::file::TaggedFile>,
) -> ParsedTrack {
    let display = path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Unknown track")
        .to_owned();
    let unreadable = parsed.is_none();
    let mut title = display;
    let mut title_from_tag = false;
    let mut artist = None;
    let mut album = None;
    let mut album_artist = None;
    let mut track_no = None;
    let mut year = None;
    let mut cover_path = None;
    let mut rg_track_gain: Option<f64> = None;
    let mut rg_album_gain: Option<f64> = None;
    let mut rg_track_peak: Option<f64> = None;

    let (duration_ms, bitrate, sample_rate, bit_depth, channels, format) = if let Some(file) =
        parsed
    {
        let primary = file.primary_tag();
        let tags = || {
            primary.into_iter().chain(
                file.tags()
                    .iter()
                    .filter(|tag| !primary.is_some_and(|first| std::ptr::eq(first, *tag))),
            )
        };
        use lofty::tag::ItemKey;
        if let Some(tagged_title) = tags().find_map(|tag| clean_tag_text(tag.title())) {
            title = tagged_title;
            title_from_tag = true;
        }
        artist = tags().find_map(|tag| clean_tag_text(tag.artist()));
        album = tags().find_map(|tag| clean_tag_text(tag.album()));
        album_artist = tags().find_map(|tag| clean_tag_text(tag.get_string(ItemKey::AlbumArtist)));
        track_no = tags().find_map(|tag| tag.track().map(i64::from));
        year = tags().find_map(|tag| {
            tag.get_string(ItemKey::Year)
                .and_then(parse_year_str)
                .or_else(|| {
                    tag.get_string(ItemKey::RecordingDate)
                        .and_then(parse_year_str)
                })
        });
        if let Some(tag) = tags().next() {
            rg_track_gain = tag
                .get_string(ItemKey::ReplayGainTrackGain)
                .and_then(parse_replaygain);
            rg_album_gain = tag
                .get_string(ItemKey::ReplayGainAlbumGain)
                .and_then(parse_replaygain);
            rg_track_peak = tag
                .get_string(ItemKey::ReplayGainTrackPeak)
                .and_then(parse_replaygain)
                .filter(|peak| *peak > 0.0);
            if file.file_type() == lofty::file::FileType::Opus {
                rg_track_gain = tag
                    .get_string(ItemKey::R128TrackGain)
                    .and_then(parse_opus_r128)
                    .or(rg_track_gain);
                rg_album_gain = tag
                    .get_string(ItemKey::R128AlbumGain)
                    .and_then(parse_opus_r128)
                    .or(rg_album_gain);
            }
        }
        // Search across ALL tags in the file (ID3v2, VorbisComments, MP4, APE, etc.)
        // because FLAC/MP3 files often store CoverFront outside the primary tag.
        let preferred_pic = file
            .tags()
            .iter()
            .flat_map(|t| t.pictures().iter())
            .find(|p| p.pic_type() == lofty::picture::PictureType::CoverFront)
            .or_else(|| file.tags().iter().flat_map(|t| t.pictures().iter()).next());
        if let Some(pic) = preferred_pic {
            cover_path = cache_cover_dedup(pic.data(), covers, cover_cache);
        }
        if cover_path.is_none() {
            if let Some(sidecar) = find_sidecar_cover_bytes(path) {
                cover_path = cache_cover_dedup(&sidecar, covers, cover_cache);
            }
        }
        let props = file.properties();
        (
            Some(props.duration().as_millis() as i64),
            Some(i64::from(props.audio_bitrate().unwrap_or(0))),
            Some(i64::from(props.sample_rate().unwrap_or(0))),
            props.bit_depth().map(i64::from),
            Some(i64::from(props.channels().unwrap_or(0))),
            path.extension()
                .and_then(|x| x.to_str())
                .map(str::to_uppercase),
        )
    } else {
        (
            None,
            None,
            None,
            None,
            None,
            path.extension()
                .and_then(|x| x.to_str())
                .map(str::to_uppercase),
        )
    };

    let (search_text, norm_art, norm_alb) = track_search_fields(
        &title,
        artist.as_deref(),
        album.as_deref(),
        album_artist.as_deref(),
    );

    ParsedTrack {
        path: path.to_string_lossy().to_string(),
        title,
        title_from_tag,
        artist,
        album,
        album_artist,
        duration_ms,
        track_no,
        year,
        format,
        bitrate,
        sample_rate,
        bit_depth,
        channels,
        cover_path,
        file_modified: modified,
        file_size,
        unreadable,
        search_text,
        norm_artist: norm_art,
        norm_album: norm_alb,
        rg_track_gain,
        rg_album_gain,
        rg_track_peak,
    }
}

#[cfg_attr(not(test), allow(dead_code))]
fn index_file(
    conn: &Connection,
    path: &Path,
    modified: i64,
    covers: &Path,
) -> Result<bool, String> {
    let file_size = fs::metadata(path).map(|m| m.len() as i64).unwrap_or(0);
    let track = parse_audio_metadata(path, modified, file_size, covers, None)
        .ok_or_else(|| "Audio file could not be opened".to_string())?;
    let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
    {
        let mut stmt = tx.prepare(UPSERT_TRACK_SQL).map_err(|e| e.to_string())?;
        upsert_parsed_track(&tx, &mut stmt, &track, now())?;
    }
    tx.commit().map_err(|e| e.to_string())?;
    Ok(track.unreadable)
}

fn clean_tag_text(value: Option<impl AsRef<str>>) -> Option<String> {
    value
        .map(|value| value.as_ref().trim().to_owned())
        .filter(|value| !value.is_empty())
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

fn upsert_parsed_track(
    conn: &Connection,
    stmt: &mut rusqlite::Statement<'_>,
    track: &ParsedTrack,
    added_at: i64,
) -> Result<(), String> {
    let (id, title, artist, album, album_artist): (
        i64,
        String,
        Option<String>,
        Option<String>,
        Option<String>,
    ) = stmt
        .query_row(
            params![
                track.path,
                track.title,
                track.artist,
                track.album,
                track.album_artist,
                track.duration_ms,
                track.track_no,
                track.year,
                track.format,
                track.bitrate,
                track.sample_rate,
                track.bit_depth,
                track.channels,
                track.cover_path,
                track.file_modified,
                track.file_size,
                added_at,
                track.unreadable,
                track.search_text,
                track.norm_artist,
                track.norm_album,
                track.rg_track_gain,
                track.rg_album_gain,
                track.rg_track_peak,
                track.title_from_tag,
            ],
            |row| {
                Ok((
                    row.get(0)?,
                    row.get(1)?,
                    row.get(2)?,
                    row.get(3)?,
                    row.get(4)?,
                ))
            },
        )
        .map_err(|e| e.to_string())?;
    if title != track.title
        || artist != track.artist
        || album != track.album
        || album_artist != track.album_artist
    {
        let (search, artist, album) = track_search_fields(
            &title,
            artist.as_deref(),
            album.as_deref(),
            album_artist.as_deref(),
        );
        conn.execute(
            "UPDATE tracks SET search_text=?1, norm_artist=?2, norm_album=?3 WHERE id=?4",
            params![search, artist, album, id],
        )
        .map_err(|e| e.to_string())?;
    }
    Ok(())
}

fn parse_year_str(raw: &str) -> Option<i64> {
    let trimmed = raw.trim();
    if trimmed.len() < 4 {
        return None;
    }
    let prefix: String = trimmed.chars().take(4).collect();
    if prefix.len() == 4 && prefix.chars().all(|c| c.is_ascii_digit()) {
        prefix
            .parse::<i64>()
            .ok()
            .filter(|&y| (1000..=9999).contains(&y))
    } else {
        None
    }
}

fn cache_cover_dedup(
    bytes: &[u8],
    covers: &Path,
    cover_cache: Option<&Mutex<HashMap<String, String>>>,
) -> Option<String> {
    if bytes.is_empty() || bytes.len() > 20 * 1024 * 1024 {
        return None;
    }
    if covers
        .components()
        .any(|c| matches!(c, Component::ParentDir))
    {
        return None;
    }
    let digest = Sha256::digest(bytes);
    let key = digest
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect::<String>();

    if let Some(cache_mutex) = cover_cache {
        if let Ok(cache) = cache_mutex.lock() {
            if let Some(existing_path) = cache.get(&key) {
                return Some(existing_path.clone());
            }
        }
    }

    let path = covers.join(format!("{key}.jpg"));
    if path.parent() != Some(covers) {
        return None;
    }
    let path_str = path.to_string_lossy().to_string();
    let already_valid = fs::metadata(&path)
        .map(|m| m.is_file() && m.len() > 0)
        .unwrap_or(false);
    if !already_valid {
        static COVER_TMP_SEQ: AtomicU64 = AtomicU64::new(0);
        let mut encoded_ok = false;
        if let Ok(decoded) = image::load_from_memory(bytes) {
            let resized = decoded.thumbnail(512, 512).to_rgb8();
            let seq = COVER_TMP_SEQ.fetch_add(1, Ordering::Relaxed);
            let tmp_path = covers.join(format!("{key}.{seq}.tmp"));
            if let Ok(mut out_file) = fs::File::create(&tmp_path) {
                let mut encoder =
                    image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out_file, 80);
                if encoder.encode_image(&resized).is_ok() && fs::rename(&tmp_path, &path).is_ok() {
                    encoded_ok = true;
                } else {
                    let _ = fs::remove_file(&tmp_path);
                }
            }
        }
        // Fallback: if image crate cannot decode an exotic JPEG variant but bytes
        // are a valid small JPEG (starts with SOI 0xFF 0xD8 0xFF), write directly.
        if !encoded_ok
            && bytes.len() >= 3
            && bytes.len() <= 1024 * 1024
            && bytes[0] == 0xFF
            && bytes[1] == 0xD8
            && bytes[2] == 0xFF
        {
            let seq = COVER_TMP_SEQ.fetch_add(1, Ordering::Relaxed);
            let tmp_path = covers.join(format!("{key}.{seq}.tmp"));
            if fs::write(&tmp_path, bytes).is_ok() && fs::rename(&tmp_path, &path).is_ok() {
                encoded_ok = true;
            } else {
                let _ = fs::remove_file(&tmp_path);
            }
        }
        if !encoded_ok {
            return None;
        }
    }

    if let Some(cache_mutex) = cover_cache {
        if let Ok(mut cache) = cache_mutex.lock() {
            cache.insert(key, path_str.clone());
        }
    }
    Some(path_str)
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

fn normalize_dedup_key(input: &str) -> String {
    let normalized;
    let base = if input.is_ascii() {
        input
    } else {
        normalized = normalize_for_search(input);
        &normalized
    };
    let mut out = String::with_capacity(base.len());
    let mut pending_space = false;
    for c in base.chars() {
        if c.is_alphanumeric() {
            if pending_space {
                out.push(' ');
                pending_space = false;
            }
            out.push(c.to_ascii_lowercase());
        } else {
            pending_space = !out.is_empty();
        }
    }
    out
}

fn is_unknown_artist_for_dedup(norm_artist: &str) -> bool {
    matches!(
        norm_artist,
        "" | "unknown artist" | "bilinmeyen sanatci" | "unknown" | "bilinmeyen"
    )
}

fn is_lossless_track(track: &Track) -> bool {
    if let Some(fmt) = track.format.as_deref() {
        let upper = fmt.trim().to_ascii_uppercase();
        if matches!(
            upper.as_str(),
            "FLAC" | "WAV" | "ALAC" | "WV" | "WAVPACK" | "AIFF" | "AIF"
        ) || upper.contains("ALAC")
            || upper.contains("LOSSLESS")
        {
            return true;
        }
    }
    Path::new(&track.path)
        .extension()
        .and_then(|e| e.to_str())
        .map(|s| s.to_ascii_uppercase())
        .is_some_and(|ext| {
            matches!(
                ext.as_str(),
                "FLAC" | "WAV" | "ALAC" | "WV" | "AIFF" | "AIF"
            )
        })
}

fn has_duplicate_copy_marker(path: &str) -> bool {
    let lower = path.to_ascii_lowercase();
    lower.contains(" - copy")
        || lower.contains("copy of ")
        || lower.contains(" (1)")
        || lower.contains(" (2)")
        || lower.contains(" (3)")
        || lower.contains("_copy")
}

/// Returns `true` if `candidate` should deterministically win over `existing`:
/// Lossless (`FLAC/WAV/ALAC/WV/AIFF`) > larger file size/bitrate > has embedded artwork > shorter/cleaner path.
fn is_better_duplicate_copy(candidate: &Track, existing: &Track) -> bool {
    let cand_lossless = is_lossless_track(candidate);
    let exist_lossless = is_lossless_track(existing);
    if cand_lossless != exist_lossless {
        return cand_lossless;
    }

    let cand_size = candidate.file_size.unwrap_or(0).max(0);
    let exist_size = existing.file_size.unwrap_or(0).max(0);
    if cand_size != exist_size {
        return cand_size > exist_size;
    }

    let cand_bitrate = candidate.bitrate.unwrap_or(0).max(0);
    let exist_bitrate = existing.bitrate.unwrap_or(0).max(0);
    if cand_bitrate != exist_bitrate {
        return cand_bitrate > exist_bitrate;
    }

    let cand_cover = candidate
        .cover_path
        .as_deref()
        .is_some_and(|s| !s.trim().is_empty());
    let exist_cover = existing
        .cover_path
        .as_deref()
        .is_some_and(|s| !s.trim().is_empty());
    if cand_cover != exist_cover {
        return cand_cover;
    }

    let cand_copy_marker = has_duplicate_copy_marker(&candidate.path);
    let exist_copy_marker = has_duplicate_copy_marker(&existing.path);
    if cand_copy_marker != exist_copy_marker {
        return !cand_copy_marker;
    }

    if candidate.path.len() != existing.path.len() {
        return candidate.path.len() < existing.path.len();
    }

    candidate.path < existing.path
}

/// O(N) 2-tier non-destructive duplicate track deduplication.
///
/// - Tier 1 (tagged): normalized non-empty `(title, artist)` + duration within `±2` seconds.
/// - Tier 2 (untagged): identical `(file_size, duration_ms / 1000)` when both are > 0.
/// - Deterministically keeps the single best copy without deleting anything from disk.
pub fn deduplicate_tracks(tracks: Vec<Track>) -> Vec<Track> {
    let mut kept: Vec<Track> = Vec::with_capacity(tracks.len());
    let mut tagged_buckets: HashMap<(String, std::rc::Rc<str>), Vec<usize>> = HashMap::new();
    let mut artists: HashMap<String, Option<std::rc::Rc<str>>> = HashMap::new();
    let mut untagged_buckets: HashMap<(i64, i64), usize> = HashMap::new();

    for track in tracks {
        let norm_title = normalize_dedup_key(&track.title);
        let norm_artist = track.artist.as_deref().and_then(|artist| {
            if let Some(cached) = artists.get(artist) {
                return cached.clone();
            }
            let normalized = normalize_dedup_key(artist);
            let key =
                (!is_unknown_artist_for_dedup(&normalized)).then(|| std::rc::Rc::from(normalized));
            artists.insert(artist.to_owned(), key.clone());
            key
        });

        if let Some(norm_artist) = norm_artist.filter(|_| !norm_title.is_empty()) {
            let dur_ms = track.duration_ms.unwrap_or(0);
            let slots = tagged_buckets.entry((norm_title, norm_artist)).or_default();
            let matched_slot = slots.iter().copied().find(|&idx| {
                let existing_dur = kept[idx].duration_ms.unwrap_or(0);
                if dur_ms > 0 && existing_dur > 0 {
                    (dur_ms - existing_dur).abs() <= 2_000
                } else {
                    dur_ms <= 0 && existing_dur <= 0
                }
            });
            if let Some(slot_idx) = matched_slot {
                if is_better_duplicate_copy(&track, &kept[slot_idx]) {
                    kept[slot_idx] = track;
                }
            } else {
                let new_idx = kept.len();
                kept.push(track);
                slots.push(new_idx);
            }
        } else {
            let size = track.file_size.unwrap_or(0);
            let dur_ms = track.duration_ms.unwrap_or(0);
            if size > 0 && dur_ms > 0 {
                let key = (size, dur_ms / 1000);
                if let Some(&slot_idx) = untagged_buckets.get(&key) {
                    if is_better_duplicate_copy(&track, &kept[slot_idx]) {
                        kept[slot_idx] = track;
                    }
                } else {
                    let new_idx = kept.len();
                    kept.push(track);
                    untagged_buckets.insert(key, new_idx);
                }
            } else {
                kept.push(track);
            }
        }
    }

    kept
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn metadata_rescan_prefers_primary_tags_and_keeps_saved_edits() {
        use lofty::file::{FileType, TaggedFile};
        use lofty::properties::FileProperties;
        use lofty::tag::{Tag, TagType};

        let dir =
            std::env::temp_dir().join(format!("lirvelo-metadata-rescan-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let db = dir.join("library.sqlite").to_string_lossy().into_owned();
        let media = dir.join("filename fallback.mp3");
        let conn = get_connection(&db).unwrap();

        let mut primary = Tag::new(TagType::Id3v2);
        primary.set_title("Authoritative title".into());
        let mut secondary = Tag::new(TagType::Id3v1);
        secondary.set_title("Secondary title".into());
        secondary.set_artist("Secondary artist".into());
        let tagged = TaggedFile::new(
            FileType::Mpeg,
            FileProperties::default(),
            vec![secondary, primary],
        );
        let parsed = build_parsed_track(&media, 1, 100, &dir, None, Some(tagged));
        assert_eq!(parsed.title, "Authoritative title");
        assert_eq!(parsed.artist.as_deref(), Some("Secondary artist"));

        let upsert = |track: &ParsedTrack| {
            let tx = conn.unchecked_transaction().unwrap();
            upsert_parsed_track(&tx, &mut tx.prepare(UPSERT_TRACK_SQL).unwrap(), track, 1).unwrap();
            tx.commit().unwrap();
        };
        let read = || {
            conn.query_row(
                "SELECT id, title, artist, album, year, search_text FROM tracks",
                [],
                |row| {
                    Ok((
                        row.get::<_, i64>(0)?,
                        row.get::<_, String>(1)?,
                        row.get::<_, Option<String>>(2)?,
                        row.get::<_, Option<String>>(3)?,
                        row.get::<_, Option<i64>>(4)?,
                        row.get::<_, String>(5)?,
                    ))
                },
            )
            .unwrap()
        };
        upsert(&parsed);
        let mut fallback = build_parsed_track(&media, 2, 100, &dir, None, None);
        upsert(&fallback);
        assert_eq!(read().1, "Authoritative title");
        assert!(read().5.contains("authoritative title secondary artist"));
        assert!(!read().5.contains("filename fallback"));
        let id = read().0;

        crate::api::metadata::apply_track_metadata(
            db,
            dir.to_string_lossy().into_owned(),
            id,
            "Edited title".into(),
            "Edited artist".into(),
            None,
            None,
            None,
        )
        .unwrap();
        fallback.file_modified = 3;
        upsert(&fallback);
        let mut incoming = parsed;
        incoming.album = Some("Album in the file".into());
        incoming.year = Some(2023);
        upsert(&incoming);
        let (saved_id, title, artist, album, year, search) = read();
        assert_eq!(saved_id, id);
        assert_eq!(title, "Edited title");
        assert_eq!(artist.as_deref(), Some("Edited artist"));
        assert_eq!((album, year), (None, None));
        assert!(search.contains("edited title edited artist"));
        assert!(!search.contains("authoritative title"));
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn schema_v12_preserves_duplicate_tracks_and_same_named_playlists() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch("PRAGMA foreign_keys = ON").unwrap();
        migrate(&conn).unwrap();
        conn.execute_batch(
            "DROP TABLE playlist_entries;
             CREATE TABLE playlist_entries (
                 playlist_id INTEGER REFERENCES playlists(id) ON DELETE CASCADE,
                 position INTEGER NOT NULL,
                 track_id INTEGER REFERENCES tracks(id) ON DELETE CASCADE,
                 PRIMARY KEY (playlist_id, position)
             );
             INSERT INTO tracks(id,path,title,file_modified,added_at)
                 VALUES(1,'/a.flac','A',0,0),(2,'/b.flac','B',0,0);
             INSERT INTO playlists VALUES(5,'Mix',0,0),(6,'Mix',0,0);
             INSERT INTO playlist_entries VALUES(5,9,1),(5,2,1),(5,6,2),(6,4,2);
             PRAGMA user_version = 11;",
        )
        .unwrap();

        migrate(&conn).unwrap();
        let entries = || {
            conn.prepare("SELECT entry_id,playlist_id,position,track_id FROM playlist_entries ORDER BY playlist_id,position")
                .unwrap().query_map([], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?, r.get::<_, i64>(2)?, r.get::<_, i64>(3)?)))
                .unwrap().collect::<Result<Vec<_>, _>>().unwrap()
        };
        let saved = entries();
        assert_eq!(
            saved,
            [(1, 5, 2, 1), (2, 5, 6, 2), (3, 5, 9, 1), (4, 6, 4, 2)]
        );
        assert_eq!(
            conn.query_row("SELECT COUNT(*) FROM playlists WHERE name='Mix'", [], |r| r
                .get::<_, i64>(0))
                .unwrap(),
            2
        );
        migrate(&conn).unwrap();
        assert_eq!(entries(), saved);
        conn.execute("DELETE FROM playlists WHERE id=6", [])
            .unwrap();
        assert_eq!(entries().len(), 3);
    }

    fn scan_volume(root: &Path, completed: bool) -> ScanVolume {
        ScanVolume {
            scope: root.to_string_lossy().into_owned(),
            completed,
        }
    }

    fn scan_item(path: &Path) -> MediaPath {
        MediaPath {
            path: path.to_string_lossy().into_owned(),
            file_modified: 1,
        }
    }

    #[test]
    fn incomplete_scan_and_permission_failure_preserve_links_until_track_reappears() {
        let root =
            std::env::temp_dir().join(format!("lirvelo-partial-scan-{}", std::process::id()));
        let covers = root.join("covers");
        fs::create_dir_all(&covers).unwrap();
        let missing = root.join("linked.flac");
        let seen = root.join("seen.flac");
        fs::write(&seen, b"audio fixture").unwrap();
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch("PRAGMA foreign_keys = ON").unwrap();
        migrate(&conn).unwrap();
        conn.execute(
            "INSERT INTO tracks(id,path,title,file_modified,added_at,search_text) VALUES(41,?1,'Linked',1,9,'linked')",
            [&scan_item(&missing).path],
        )
        .unwrap();
        conn.execute_batch(
            "INSERT INTO playlists VALUES(1,'Roadtrip',1,1);
             INSERT INTO playlist_entries(playlist_id,position,track_id) VALUES(1,0,41);
             INSERT INTO favorites VALUES(41,4);
             INSERT INTO lyrics(track_id,source,plain,status,fetched_at,last_attempt_at)
                 VALUES(41,'manual','custom text','found',10,10);
             INSERT INTO play_stats VALUES(41,7,16);",
        )
        .unwrap();
        let linked_data = || {
            conn.query_row(
                "SELECT t.id,t.unavailable,pe.position,f.added_at,l.plain,p.play_count,p.last_played
                 FROM tracks t JOIN playlist_entries pe ON pe.track_id=t.id
                 JOIN favorites f ON f.track_id=t.id JOIN lyrics l ON l.track_id=t.id
                 JOIN play_stats p ON p.track_id=t.id WHERE t.path=?1",
                [&scan_item(&missing).path],
                |r| Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?, r.get::<_, i64>(2)?,
                    r.get::<_, i64>(3)?, r.get::<_, String>(4)?, r.get::<_, i64>(5)?,
                    r.get::<_, i64>(6)?)),
            ).unwrap()
        };

        index_file(&conn, &seen, 1, &covers).unwrap();
        run_incremental_scan(
            &conn,
            &covers,
            vec![scan_item(&seen)],
            &[scan_volume(&root, false)],
            |_| {},
        )
        .unwrap();
        assert_eq!(linked_data(), (41, 1, 0, 4, "custom text".into(), 7, 16));
        assert_eq!(
            conn.query_row("SELECT COUNT(*) FROM tracks", [], |r| r.get::<_, i64>(0))
                .unwrap(),
            2
        );
        assert!(conn
            .prepare(&search_tracks_sql(None))
            .unwrap()
            .query_map(["Linked", "%linked%"], map_track)
            .unwrap()
            .next()
            .is_none());

        // The provider listed the file, but metadata access failed. A later
        // NotFound result must not override the observed permission error.
        conn.execute("UPDATE tracks SET unavailable=0 WHERE id=41", [])
            .unwrap();
        let probe_calls = std::cell::Cell::new(0);
        run_scan(
            &conn,
            &covers,
            vec![scan_item(&seen), scan_item(&missing)],
            &[scan_volume(&root, true)],
            |_| {},
            parse_audio_metadata,
            |path| {
                if path == missing {
                    let call = probe_calls.get();
                    probe_calls.set(call + 1);
                    return Err(if call == 0 {
                        ErrorKind::PermissionDenied
                    } else {
                        ErrorKind::NotFound
                    }
                    .into());
                }
                fs::metadata(path)
            },
        )
        .unwrap();
        assert_eq!(probe_calls.get(), 1);
        assert_eq!(linked_data(), (41, 1, 0, 4, "custom text".into(), 7, 16));

        fs::write(&missing, b"returning fixture").unwrap();
        run_incremental_scan(
            &conn,
            &covers,
            vec![scan_item(&seen), scan_item(&missing)],
            &[scan_volume(&root, true)],
            |_| {},
        )
        .unwrap();
        assert_eq!(linked_data(), (41, 0, 0, 4, "custom text".into(), 7, 16));
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn tag_parser_panic_marks_existing_track_unavailable_and_skips_new_track() {
        let root = std::env::temp_dir().join(format!("lirvelo-panic-scan-{}", std::process::id()));
        let covers = root.join("covers");
        fs::create_dir_all(&covers).unwrap();
        let existing = root.join("existing.flac");
        let new = root.join("new.flac");
        let normal = root.join("normal.flac");
        for file in [&existing, &new, &normal] {
            fs::write(file, b"audio fixture").unwrap();
        }
        let conn = Connection::open_in_memory().unwrap();
        migrate(&conn).unwrap();
        conn.execute(
            "INSERT INTO tracks(id,path,title,file_modified,added_at) VALUES(42,?1,'Saved title',0,9)",
            [&scan_item(&existing).path],
        ).unwrap();
        let stats = run_scan(
            &conn,
            &covers,
            vec![scan_item(&existing), scan_item(&new), scan_item(&normal)],
            &[scan_volume(&root, true)],
            |_| {},
            |path, modified, size, covers, cache| {
                if path != normal {
                    panic!("simulated tag parser panic");
                }
                parse_audio_metadata(path, modified, size, covers, cache)
            },
            |path| fs::metadata(path),
        )
        .unwrap();

        assert_eq!(stats.indexed, 1);
        assert_eq!(
            conn.query_row(
                "SELECT title, unavailable FROM tracks WHERE id=42",
                [],
                |r| { Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)) }
            )
            .unwrap(),
            ("Saved title".into(), 1)
        );
        assert!(!conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM tracks WHERE path=?1)",
                [&scan_item(&new).path],
                |r| r.get::<_, bool>(0)
            )
            .unwrap());
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn schema_v10_adds_availability_and_repairs_early_v11() {
        let conn = Connection::open_in_memory().unwrap();
        migrate(&conn).unwrap();
        conn.execute("INSERT INTO tracks(id,path,title,file_modified,added_at) VALUES(17,'/track.flac','Track',1,1)", []).unwrap();
        for old_version in [10, 11] {
            conn.execute_batch("ALTER TABLE tracks DROP COLUMN unavailable;")
                .unwrap();
            conn.pragma_update(None, "user_version", old_version)
                .unwrap();
            migrate(&conn).unwrap();
            assert_eq!(
                conn.pragma_query_value(None, "user_version", |r| r.get::<_, i32>(0))
                    .unwrap(),
                SCHEMA_VERSION
            );
            assert_eq!(
                conn.query_row("SELECT id,unavailable FROM tracks", [], |r| {
                    Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?))
                })
                .unwrap(),
                (17, 0)
            );
        }
        conn.execute("UPDATE tracks SET unavailable=1", []).unwrap();
        migrate(&conn).unwrap();
        assert_eq!(
            conn.query_row("SELECT unavailable FROM tracks", [], |r| r.get::<_, i64>(0))
                .unwrap(),
            1
        );
    }

    #[test]
    fn opus_q78_matches_replaygain_reference() {
        assert_eq!(parse_opus_r128("-3200"), parse_replaygain("-7.50 dB"));
        assert_eq!(parse_opus_r128("-3200"), Some(-7.5));
        assert_eq!(parse_opus_r128("+256"), Some(6.0));
        assert_eq!(parse_opus_r128("32768"), None);
        assert_eq!(parse_opus_r128("-12.50 dB"), None);
    }

    #[test]
    fn library_sort_indexes_follow_turkish_alphabet() {
        let dir = std::env::temp_dir().join(format!("lirvelo-sort-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.join("library.sqlite");
        let path = db.to_string_lossy().into_owned();
        let conn = get_connection(&path).unwrap();
        let alphabetical = [
            "Cz",
            "\u{c7}aa",
            "D",
            "Gz",
            "\u{11e}aa",
            "H",
            "I\u{15f}\u{131}k",
            "\u{130}stanbul",
            "J",
            "Oz",
            "\u{d6}aa",
            "P",
            "Sz",
            "\u{15e}aa",
            "T",
            "Uz",
            "\u{dc}aa",
            "V",
        ];
        for (index, title) in alphabetical.iter().rev().enumerate() {
            let index = index as i64;
            conn.execute(
                "INSERT INTO tracks(path,title,artist,album,file_modified,added_at,duration_ms,year)
                 VALUES (?1,?1,?1,?1,0,?2,?2,?2)",
                params![title, index],
            ).unwrap();
        }
        let names = |sort: &str| {
            search_tracks(path.clone(), "".into(), Some(sort.into()))
                .unwrap()
                .into_iter()
                .map(|track| track.title)
                .collect::<Vec<_>>()
        };
        assert_eq!(names("nameAsc"), alphabetical);
        assert_eq!(names("artist"), alphabetical);
        assert_eq!(names("added"), alphabetical);
        let descending = alphabetical.into_iter().rev().collect::<Vec<_>>();
        assert_eq!(names("nameDesc"), descending);
        assert_eq!(names("duration"), descending);
        assert_eq!(
            list_albums(path.clone(), "".into(), None).unwrap(),
            alphabetical
        );
        assert_eq!(
            list_artists(path.clone(), "".into(), None).unwrap(),
            alphabetical
        );
        assert_eq!(
            list_albums(path.clone(), "".into(), Some("nameDesc".into())).unwrap(),
            descending
        );
        assert_eq!(
            list_artists(path.clone(), "".into(), Some("nameDesc".into())).unwrap(),
            descending
        );
        for (sort, index) in [
            ("nameAsc", "tracks_sort_title"),
            ("nameDesc", "tracks_sort_title"),
            ("artist", "tracks_sort_artist"),
            ("added", "tracks_sort_added"),
            ("duration", "tracks_sort_duration"),
        ] {
            let sql = format!("EXPLAIN QUERY PLAN {}", search_tracks_sql(Some(sort)));
            let mut statement = conn.prepare(&sql).unwrap();
            let plan = statement
                .query_map(["", "%%"], |row| row.get::<_, String>(3))
                .unwrap()
                .collect::<Result<Vec<_>, _>>()
                .unwrap();
            assert!(plan.iter().any(|step| step.contains(index)), "{plan:?}");
            assert!(
                plan.iter().all(|step| !step.contains("TEMP B-TREE")),
                "{plan:?}"
            );
        }

        conn.execute(
            "INSERT INTO tracks(path,title,artist,album,album_artist,file_modified,added_at,year)
             VALUES ('new','New','V','V','A',0,0,2026),
                    ('other','Other','V','New album','B',0,0,2025)",
            [],
        )
        .unwrap();
        for sort in ["artist", "year", "trackCount"] {
            assert_eq!(
                list_albums(path.clone(), "".into(), Some(sort.into())).unwrap()[0],
                "V"
            );
        }
        for sort in ["trackCount", "albumCount"] {
            assert_eq!(
                list_artists(path.clone(), "".into(), Some(sort.into())).unwrap()[0],
                "V"
            );
        }
        let busy: i64 = conn
            .pragma_query_value(None, "busy_timeout", |row| row.get(0))
            .unwrap();
        assert_eq!(busy, 5000);
        drop(conn);
        get_pool().lock().unwrap().remove(&path);
        get_migrated().lock().unwrap().remove(&path);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn migrations_create_schema_and_version() {
        let c = Connection::open_in_memory().unwrap();
        migrate(&c).unwrap();
        let v: i32 = c
            .pragma_query_value(None, "user_version", |r| r.get(0))
            .unwrap();
        assert_eq!(v, SCHEMA_VERSION);
        let cols: Vec<String> = c
            .prepare("PRAGMA table_info(tracks)")
            .unwrap()
            .query_map([], |r| r.get(1))
            .unwrap()
            .map(Result::unwrap)
            .collect();
        for required in [
            "path",
            "album_artist",
            "file_modified",
            "added_at",
            "unreadable",
            "search_text",
            "norm_artist",
            "norm_album",
        ] {
            assert!(
                cols.iter().any(|c| c == required),
                "Missing column {required}"
            );
        }

        let tables: Vec<String> = c
            .prepare("SELECT name FROM sqlite_master WHERE type='table'")
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .map(Result::unwrap)
            .collect();
        assert!(tables.contains(&"playback_state".to_string()));
    }

    #[test]
    fn corrupt_audio_fixture_is_kept_with_filename_metadata_and_hidden_from_search() {
        let root = std::env::temp_dir().join(format!("lirvelo-corrupt-{}", now()));
        std::fs::create_dir_all(&root).unwrap();
        let audio = root.join("Artist - broken.flac");
        std::fs::write(&audio, b"not a flac file").unwrap();
        let c = Connection::open_in_memory().unwrap();
        migrate(&c).unwrap();
        assert!(index_file(&c, &audio, 123, &root).unwrap());
        let (title, artist, modified, unreadable): (String, Option<String>, i64, i64) = c
            .query_row(
                "SELECT title, artist, file_modified, unreadable FROM tracks",
                [],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            )
            .unwrap();
        assert_eq!(title, "Artist - broken");
        assert_eq!(artist, None);
        assert_eq!(modified, 123);
        assert_eq!(unreadable, 1);

        // Verify unreadable track is hidden from search
        let mut stmt = c
            .prepare(&format!("{TRACK_SELECT} WHERE t.unreadable = 0"))
            .unwrap();
        let tracks: Vec<Track> = stmt
            .query_map([], map_track)
            .unwrap()
            .map(Result::unwrap)
            .collect();
        assert_eq!(tracks.len(), 0);

        let _ = std::fs::remove_dir_all(root);
    }

    #[test]
    fn v1_to_v2_migration_on_populated_db() {
        let c = Connection::open_in_memory().unwrap();
        // Create schema v1 manually
        c.execute_batch(
            "CREATE TABLE tracks (
                id INTEGER PRIMARY KEY,
                path TEXT NOT NULL UNIQUE,
                title TEXT NOT NULL,
                artist TEXT,
                album TEXT,
                album_artist TEXT,
                duration_ms INTEGER,
                track_no INTEGER,
                year INTEGER,
                format TEXT,
                bitrate INTEGER,
                sample_rate INTEGER,
                bit_depth INTEGER,
                channels INTEGER,
                cover_path TEXT,
                file_modified INTEGER NOT NULL,
                added_at INTEGER NOT NULL
            );
            CREATE TABLE favorites (track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE, added_at INTEGER NOT NULL);
            CREATE TABLE play_stats (track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE, play_count INTEGER NOT NULL DEFAULT 0, last_played INTEGER);
            PRAGMA user_version = 1;",
        )
        .unwrap();

        // Insert valid track
        c.execute(
            "INSERT INTO tracks (id, path, title, artist, album, duration_ms, file_modified, added_at)
             VALUES (1, '/music/cagri.flac', 'Çağrı', 'Sanatçı', 'Albüm', 240000, 1000, 1000);",
            [],
        )
        .unwrap();

        // Insert corrupt track (duration_ms is NULL)
        c.execute(
            "INSERT INTO tracks (id, path, title, artist, album, duration_ms, file_modified, added_at)
             VALUES (2, '/music/corrupt.wav', 'CorruptBackup', NULL, NULL, NULL, 1000, 1000);",
            [],
        )
        .unwrap();

        // Run migration
        migrate(&c).unwrap();

        let v: i32 = c
            .pragma_query_value(None, "user_version", |r| r.get(0))
            .unwrap();
        assert_eq!(v, SCHEMA_VERSION);

        // Check valid track
        let (unreadable_valid, search_text_valid): (i64, String) = c
            .query_row(
                "SELECT unreadable, search_text FROM tracks WHERE id = 1",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .unwrap();
        assert_eq!(unreadable_valid, 0);
        assert!(search_text_valid.contains("cagri"));
        assert!(search_text_valid.contains("sanatci"));

        // Check corrupt track
        let unreadable_corrupt: i64 = c
            .query_row("SELECT unreadable FROM tracks WHERE id = 2", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(unreadable_corrupt, 1);

        // Verify search queries against migrated DB
        let pat = format!("%{}%", normalize_for_search("ÇAĞRI"));
        let mut stmt = c
            .prepare(&format!(
                "{TRACK_SELECT} WHERE t.unreadable = 0 AND (?1 = '' OR t.search_text LIKE ?2)"
            ))
            .unwrap();
        let hits: Vec<Track> = stmt
            .query_map(params!["ÇAĞRI", pat], map_track)
            .unwrap()
            .map(Result::unwrap)
            .collect();
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0].title, "Çağrı");

        // Empty search returns only valid track (corrupt is hidden)
        let all_hits: Vec<Track> = stmt
            .query_map(params!["", "%"], map_track)
            .unwrap()
            .map(Result::unwrap)
            .collect();
        assert_eq!(all_hits.len(), 1);
    }

    #[test]
    fn search_unicode_normalization_cases() {
        // Turkish: çağrı vs ÇAĞRI
        assert_eq!(normalize_for_search("çağrı"), normalize_for_search("ÇAĞRI"));
        assert_eq!(normalize_for_search("çağrı"), "cagri");

        // Turkish: İstanbul vs istanbul vs İSTANBUL
        assert_eq!(
            normalize_for_search("İstanbul"),
            normalize_for_search("istanbul")
        );
        assert_eq!(
            normalize_for_search("İSTANBUL"),
            normalize_for_search("istanbul")
        );
        assert_eq!(normalize_for_search("İstanbul"), "istanbul");

        // Cyrillic: Привет vs привет vs ПРИВЕТ
        assert_eq!(
            normalize_for_search("Привет"),
            normalize_for_search("привет")
        );
        assert_eq!(
            normalize_for_search("ПРИВЕТ"),
            normalize_for_search("привет")
        );
        assert_eq!(normalize_for_search("Привет"), "привет");

        // Japanese: Kanji and Katakana preserved
        assert_eq!(normalize_for_search("3分29秒"), "3分29秒");
        assert_eq!(normalize_for_search("ヒトリエ"), "ヒトリエ");
        assert_eq!(normalize_for_search("夜に駆ける"), "夜に駆ける");

        // Diacritics in Latin
        assert_eq!(normalize_for_search("Après-Midi"), "apres-midi");
        assert_eq!(normalize_for_search("Canción"), "cancion");
    }

    #[test]
    fn empty_scan_input_preserves_tracks_and_related_data() {
        let c = Connection::open_in_memory().unwrap();
        migrate(&c).unwrap();
        c.execute(
            "INSERT INTO tracks(path,title,file_modified,added_at,unreadable) VALUES('/storage/emulated/0/track.flac','Track',42,1,0)",
            [],
        )
        .unwrap();
        c.execute("INSERT INTO favorites(track_id,added_at) VALUES(1,1)", [])
            .unwrap();
        c.execute(
            "INSERT INTO play_stats(track_id,play_count,last_played) VALUES(1,4,9)",
            [],
        )
        .unwrap();
        remove_missing_tracks_with_mount_check(
            &c,
            &HashSet::new(),
            &HashSet::new(),
            &[scan_volume(Path::new("/storage/emulated/0"), true)],
            |_| true,
            |_| Err(ErrorKind::NotFound.into()),
        )
        .unwrap();
        let counts: (i64, i64, i64) = c
            .query_row(
                "SELECT (SELECT count(*) FROM tracks),(SELECT count(*) FROM favorites),(SELECT count(*) FROM play_stats)",
                [],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .unwrap();
        assert_eq!(counts, (1, 1, 1));
    }

    #[test]
    fn scanner_accepts_supported_audio_extensions() {
        assert!(is_audio(Path::new("song.FLAC")));
        assert!(is_audio(Path::new("song.m4a")));
        assert!(!is_audio(Path::new("corrupt.txt")));
    }

    #[test]
    fn test_should_count_play_rule() {
        // Track 120s: 50% = 60s, min(30s, 60s) = 30s
        assert!(!should_count_play(29_999, Some(120_000)));
        assert!(should_count_play(30_000, Some(120_000)));
        assert!(should_count_play(45_000, Some(120_000)));

        // Track 40s: 50% = 20s, min(30s, 20s) = 20s
        assert!(!should_count_play(19_999, Some(40_000)));
        assert!(should_count_play(20_000, Some(40_000)));
        assert!(should_count_play(25_000, Some(40_000)));

        // Track unknown or 0 duration: default 30s
        assert!(!should_count_play(29_999, None));
        assert!(should_count_play(30_000, None));
        assert!(!should_count_play(29_999, Some(0)));
        assert!(should_count_play(30_000, Some(0)));
    }

    #[test]
    fn test_record_play_updates_stats() {
        let c = Connection::open_in_memory().unwrap();
        migrate(&c).unwrap();
        c.execute(
            "INSERT INTO tracks(id, path, title, file_modified, added_at, unreadable) VALUES(1, 'song.flac', 'Song', 1, 1, 0)",
            [],
        )
        .unwrap();

        // Initially no play stats
        let (play_count_initial, last_played_initial): (i64, Option<i64>) = c
            .query_row(
                "SELECT COALESCE(p.play_count, 0), p.last_played FROM tracks t LEFT JOIN play_stats p ON p.track_id = t.id WHERE t.id = 1",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .unwrap();
        assert_eq!(play_count_initial, 0);
        assert_eq!(last_played_initial, None);

        // Record 1 play
        c.execute(
            "INSERT INTO play_stats(track_id, play_count, last_played) VALUES(1, 1, 100)
             ON CONFLICT(track_id) DO UPDATE SET play_count = play_count + 1, last_played = excluded.last_played",
            [],
        )
        .unwrap();

        let (play_count1, last_played1): (i64, Option<i64>) = c
            .query_row(
                "SELECT play_count, last_played FROM play_stats WHERE track_id = 1",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .unwrap();
        assert_eq!(play_count1, 1);
        assert_eq!(last_played1, Some(100));

        // Record 2nd play
        c.execute(
            "INSERT INTO play_stats(track_id, play_count, last_played) VALUES(1, 1, 200)
             ON CONFLICT(track_id) DO UPDATE SET play_count = play_count + 1, last_played = excluded.last_played",
            [],
        )
        .unwrap();

        let (play_count2, last_played2): (i64, Option<i64>) = c
            .query_row(
                "SELECT play_count, last_played FROM play_stats WHERE track_id = 1",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .unwrap();
        assert_eq!(play_count2, 2);
        assert_eq!(last_played2, Some(200));
    }

    #[test]
    fn parse_year_handles_iso_and_invalid() {
        assert_eq!(parse_year_str("2024"), Some(2024));
        assert_eq!(parse_year_str("2024-05-12"), Some(2024));
        assert_eq!(parse_year_str("  1999/01/01 "), Some(1999));
        assert_eq!(parse_year_str("abcd"), None);
        assert_eq!(parse_year_str("99"), None);
    }

    #[test]
    fn incremental_scan_skips_unchanged_reindexes_modified_and_prunes_deleted() {
        let root = std::env::temp_dir().join(format!("lirvelo_inc_scan_{}", now()));
        let covers = root.join("covers");
        std::fs::create_dir_all(&covers).unwrap();
        let f1 = root.join("alpha.flac");
        let f2 = root.join("beta.mp3");
        std::fs::write(&f1, b"dummy audio 1").unwrap();
        std::fs::write(&f2, b"dummy audio 2").unwrap();

        let conn = Connection::open_in_memory().unwrap();
        migrate(&conn).unwrap();

        let items1 = vec![
            MediaPath {
                path: f1.to_string_lossy().to_string(),
                file_modified: 1000,
            },
            MediaPath {
                path: f2.to_string_lossy().to_string(),
                file_modified: 2000,
            },
        ];

        let volumes = [scan_volume(&root, true)];
        let stats1 =
            run_incremental_scan(&conn, &covers, items1.clone(), &volumes, |_| {}).unwrap();
        assert_eq!(stats1.indexed, 2);
        assert_eq!(stats1.skipped, 0);

        // Second scan with identical mtime & size must skip both without parsing.
        let stats2 = run_incremental_scan(&conn, &covers, items1, &volumes, |_| {}).unwrap();
        assert_eq!(stats2.indexed, 0);
        assert_eq!(stats2.skipped, 2);

        // Modify file size of f1 and delete f2 -> f1 re-indexed, f2 removed from DB.
        std::fs::write(&f1, b"dummy audio 1 updated content longer").unwrap();
        std::fs::remove_file(&f2).unwrap();
        let items3 = vec![MediaPath {
            path: f1.to_string_lossy().to_string(),
            file_modified: 1000, // same mtime, different size
        }];
        let stats3 = run_incremental_scan(&conn, &covers, items3, &volumes, |_| {}).unwrap();
        assert_eq!(stats3.indexed, 1);
        assert_eq!(stats3.skipped, 0);

        let remaining_count: i64 = conn
            .query_row("SELECT COUNT(*) FROM tracks", [], |r| r.get(0))
            .unwrap();
        assert_eq!(remaining_count, 1);

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn cover_cache_deduplicates_identical_bytes_in_memory() {
        let root = std::env::temp_dir().join(format!("lirvelo_cover_dedup_{}", now()));
        std::fs::create_dir_all(&root).unwrap();

        // Build a valid tiny 2x2 PNG in memory.
        let img = image::RgbImage::from_pixel(2, 2, image::Rgb([125, 211, 252]));
        let mut png_bytes = Vec::new();
        {
            let mut cursor = std::io::Cursor::new(&mut png_bytes);
            image::DynamicImage::ImageRgb8(img)
                .write_to(&mut cursor, image::ImageFormat::Png)
                .unwrap();
        }

        let cache = Mutex::new(HashMap::new());
        let p1 = cache_cover_dedup(&png_bytes, &root, Some(&cache)).unwrap();
        let p2 = cache_cover_dedup(&png_bytes, &root, Some(&cache)).unwrap();
        assert_eq!(p1, p2);
        assert_eq!(cache.lock().unwrap().len(), 1);

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn v6_to_v7_migration_is_idempotent_and_scans_valid_wav_audio() {
        let root = std::env::temp_dir().join(format!("lirvelo_v6_v7_{}", now()));
        let covers = root.join("covers");
        std::fs::create_dir_all(&covers).unwrap();

        // Create a valid 0.1s 44.1kHz mono 16-bit PCM WAV with uppercase .WAV extension.
        let wav_path = root.join("Test_Tone.WAV");
        let num_samples: u32 = 4410;
        let data_size: u32 = num_samples * 2;
        let riff_size: u32 = 36 + data_size;
        let mut wav = Vec::with_capacity((44 + data_size) as usize);
        wav.extend_from_slice(b"RIFF");
        wav.extend_from_slice(&riff_size.to_le_bytes());
        wav.extend_from_slice(b"WAVE");
        wav.extend_from_slice(b"fmt ");
        wav.extend_from_slice(&16u32.to_le_bytes()); // PCM chunk size
        wav.extend_from_slice(&1u16.to_le_bytes()); // PCM format
        wav.extend_from_slice(&1u16.to_le_bytes()); // mono
        wav.extend_from_slice(&44100u32.to_le_bytes()); // sample rate
        wav.extend_from_slice(&(44100u32 * 2).to_le_bytes()); // byte rate
        wav.extend_from_slice(&2u16.to_le_bytes()); // block align
        wav.extend_from_slice(&16u16.to_le_bytes()); // bits per sample
        wav.extend_from_slice(b"data");
        wav.extend_from_slice(&data_size.to_le_bytes());
        wav.resize((44 + data_size) as usize, 0u8);
        std::fs::write(&wav_path, &wav).unwrap();

        // Simulate a legacy v6 database without file_size column.
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(
            "CREATE TABLE tracks (
                id INTEGER PRIMARY KEY,
                path TEXT NOT NULL UNIQUE,
                title TEXT NOT NULL,
                artist TEXT,
                album TEXT,
                album_artist TEXT,
                duration_ms INTEGER,
                track_no INTEGER,
                year INTEGER,
                format TEXT,
                bitrate INTEGER,
                sample_rate INTEGER,
                bit_depth INTEGER,
                channels INTEGER,
                cover_path TEXT,
                file_modified INTEGER NOT NULL,
                added_at INTEGER NOT NULL,
                unreadable INTEGER NOT NULL DEFAULT 0,
                search_text TEXT NOT NULL DEFAULT '',
                norm_artist TEXT NOT NULL DEFAULT '',
                norm_album TEXT NOT NULL DEFAULT '',
                replaygain_track_gain REAL,
                replaygain_album_gain REAL,
                replaygain_track_peak REAL
            );
            CREATE TABLE play_stats (track_id INTEGER PRIMARY KEY, play_count INTEGER NOT NULL DEFAULT 0, last_played INTEGER);
            PRAGMA user_version = 6;",
        )
        .unwrap();

        // Migrate v6 -> v7 and verify idempotency if re-run from version 6 with column present.
        migrate(&conn).unwrap();
        conn.pragma_update(None, "user_version", 6).unwrap();
        migrate(&conn).unwrap();
        let ver: i32 = conn
            .pragma_query_value(None, "user_version", |r| r.get(0))
            .unwrap();
        assert_eq!(ver, SCHEMA_VERSION);

        let stats = run_incremental_scan(
            &conn,
            &covers,
            vec![MediaPath {
                path: wav_path.to_string_lossy().to_string(),
                file_modified: 5555,
            }],
            &[],
            |_| {},
        )
        .unwrap();

        assert_eq!(stats.indexed, 1);
        assert_eq!(stats.unreadable, 0);

        let (format, dur, size): (Option<String>, Option<i64>, i64) = conn
            .query_row(
                "SELECT format, duration_ms, file_size FROM tracks LIMIT 1",
                [],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .unwrap();
        assert_eq!(format.as_deref(), Some("WAV"));
        assert!(dur.unwrap_or(0) > 0);
        assert_eq!(size, wav.len() as i64);

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn cache_cover_dedup_resizes_rgba_png_to_max_512_jpeg() {
        let root = std::env::temp_dir().join(format!(
            "lirvelo_cover_test_{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&root).unwrap();

        // Build a synthetic 1024x1024 RGBA PNG image.
        let mut img = image::RgbaImage::new(1024, 1024);
        for (x, y, pixel) in img.enumerate_pixels_mut() {
            *pixel = image::Rgba([((x * 255) / 1024) as u8, ((y * 255) / 1024) as u8, 160, 255]);
        }
        let mut png_bytes = std::io::Cursor::new(Vec::new());
        image::DynamicImage::ImageRgba8(img)
            .write_to(&mut png_bytes, image::ImageFormat::Png)
            .unwrap();
        let raw_png = png_bytes.into_inner();

        let saved_path = cache_cover_dedup(&raw_png, &root, None).expect("cover should be saved");
        let saved_meta = std::fs::metadata(&saved_path).unwrap();
        assert!(saved_meta.len() > 0 && saved_meta.len() < 120 * 1024);

        let decoded = image::open(&saved_path).unwrap();
        assert!(decoded.width() <= 512 && decoded.height() <= 512);

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn incremental_scan_discovers_sidecar_cover_and_regenerates_when_deleted() {
        let root = std::env::temp_dir().join(format!(
            "lirvelo_sidecar_regen_{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let album_dir = root.join("AlbumOne");
        let covers = root.join("covers");
        std::fs::create_dir_all(&album_dir).unwrap();
        std::fs::create_dir_all(&covers).unwrap();

        // Create a valid 0.1s WAV audio file + a sidecar cover.png in the same folder.
        let wav_path = album_dir.join("song.wav");
        let num_samples: u32 = 4410;
        let data_size: u32 = num_samples * 2;
        let riff_size: u32 = 36 + data_size;
        let mut wav = Vec::with_capacity((44 + data_size) as usize);
        wav.extend_from_slice(b"RIFF");
        wav.extend_from_slice(&riff_size.to_le_bytes());
        wav.extend_from_slice(b"WAVE");
        wav.extend_from_slice(b"fmt ");
        wav.extend_from_slice(&16u32.to_le_bytes());
        wav.extend_from_slice(&1u16.to_le_bytes());
        wav.extend_from_slice(&1u16.to_le_bytes());
        wav.extend_from_slice(&44100u32.to_le_bytes());
        wav.extend_from_slice(&88200u32.to_le_bytes());
        wav.extend_from_slice(&2u16.to_le_bytes());
        wav.extend_from_slice(&16u16.to_le_bytes());
        wav.extend_from_slice(b"data");
        wav.extend_from_slice(&data_size.to_le_bytes());
        wav.resize((44 + data_size) as usize, 0);
        std::fs::write(&wav_path, &wav).unwrap();

        let cover_png_path = album_dir.join("cover.png");
        let img = image::RgbImage::from_pixel(640, 640, image::Rgb([30, 140, 210]));
        img.save(&cover_png_path).unwrap();

        let conn = Connection::open_in_memory().unwrap();
        migrate(&conn).unwrap();

        let input = vec![MediaPath {
            path: wav_path.to_string_lossy().to_string(),
            file_modified: 9999,
        }];

        // Pass 1: discovers sidecar cover.png and caches resized JPEG.
        let stats1 = run_incremental_scan(&conn, &covers, input.clone(), &[], |_| {}).unwrap();
        assert_eq!(stats1.indexed, 1);
        let cp1: Option<String> = conn
            .query_row("SELECT cover_path FROM tracks LIMIT 1", [], |r| r.get(0))
            .unwrap();
        let cp1 = cp1.expect("sidecar cover should be indexed");
        assert!(Path::new(&cp1).is_file());

        // Pass 2: unchanged file & intact cover -> skipped.
        let stats2 = run_incremental_scan(&conn, &covers, input.clone(), &[], |_| {}).unwrap();
        assert_eq!(stats2.skipped, 1);
        assert_eq!(stats2.indexed, 0);

        // Pass 3: delete cached cover file -> incremental scan detects missing cover and regenerates it!
        std::fs::remove_file(&cp1).unwrap();
        assert!(!Path::new(&cp1).exists());
        let stats3 = run_incremental_scan(&conn, &covers, input, &[], |_| {}).unwrap();
        assert_eq!(stats3.indexed, 1);
        assert_eq!(stats3.skipped, 0);
        assert!(Path::new(&cp1).is_file());
        assert!(std::fs::metadata(&cp1).unwrap().len() > 0);

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn live_scan_emits_initial_and_intermediate_progress_before_finish() {
        let root = std::env::temp_dir().join(format!("lirvelo_live_progress_{}", now()));
        let covers = root.join("covers");
        std::fs::create_dir_all(&covers).unwrap();

        let mut items = Vec::new();
        for i in 0..8 {
            let p = root.join(format!("track_{i}.mp3"));
            std::fs::write(&p, b"not real mp3 data").unwrap();
            items.push(MediaPath {
                path: p.to_string_lossy().to_string(),
                file_modified: 1000 + i,
            });
        }

        let conn = Connection::open_in_memory().unwrap();
        migrate(&conn).unwrap();

        let mut events: Vec<ScanProgress> = Vec::new();
        let stats = run_incremental_scan(&conn, &covers, items, &[], |ev| {
            events.push(ev);
        })
        .unwrap();

        assert_eq!(stats.total, 8);
        assert!(
            events.len() >= 3,
            "expected initial, intermediate, and final progress events"
        );
        assert!(!events[0].finished);
        assert_eq!(events[0].total_count, 8);
        assert!(
            events.iter().any(|e| !e.finished && e.scanned_count > 0),
            "expected live non-zero scanned_count before finished"
        );
        let last = events.last().unwrap();
        assert!(last.finished);
        assert_eq!(last.processed, 8);
        assert_eq!(last.scanned_count, 8);

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn validate_safe_file_path_rejects_traversal_nul_and_wrong_ext() {
        assert!(validate_safe_file_path("../secret.json", Some("json")).is_err());
        assert!(validate_safe_file_path("/tmp/a/../../etc/passwd", None).is_err());
        assert!(validate_safe_file_path("/tmp/bad\0name.json", Some("json")).is_err());
        assert!(validate_safe_file_path("/tmp/backup.txt", Some("json")).is_err());
        assert!(validate_safe_file_path("/tmp/lirvelo_backup.json", Some("json")).is_ok());
    }

    #[allow(clippy::too_many_arguments)]
    fn make_dedup_track(
        id: i64,
        path: &str,
        title: &str,
        artist: Option<&str>,
        duration_ms: Option<i64>,
        format: Option<&str>,
        bitrate: Option<i64>,
        file_size: Option<i64>,
        cover_path: Option<&str>,
    ) -> Track {
        Track {
            id,
            path: path.to_string(),
            title: title.to_string(),
            artist: artist.map(str::to_string),
            album: Some("Album".to_string()),
            album_artist: None,
            duration_ms,
            track_no: None,
            year: None,
            format: format.map(str::to_string),
            bitrate,
            sample_rate: None,
            bit_depth: None,
            channels: None,
            cover_path: cover_path.map(str::to_string),
            file_modified: 100,
            added_at: 100,
            play_count: 0,
            last_played: None,
            replaygain_track_gain: None,
            replaygain_album_gain: None,
            replaygain_track_peak: None,
            file_size,
        }
    }

    #[test]
    fn deduplicate_tracks_tier1_tagged_prefers_lossless_then_size_cover_path() {
        let mp3_copy = make_dedup_track(
            1,
            "/music/Song.mp3",
            "Çağrı",
            Some("Duman"),
            Some(200_000),
            Some("MP3"),
            Some(320),
            Some(8_000_000),
            Some("/covers/a.jpg"),
        );
        let flac_copy = make_dedup_track(
            2,
            "/music/lossless/Song.flac",
            "cagri",
            Some("DUMAN"),
            Some(201_500), // within +/- 2s
            Some("FLAC"),
            Some(950),
            Some(28_000_000),
            None,
        );
        let different_duration = make_dedup_track(
            3,
            "/music/Song (Live).mp3",
            "Çağrı",
            Some("Duman"),
            Some(245_000), // > 2s diff -> NOT a duplicate
            Some("MP3"),
            Some(320),
            Some(9_000_000),
            None,
        );

        let result = deduplicate_tracks(vec![mp3_copy, flac_copy, different_duration]);
        assert_eq!(result.len(), 2);
        assert_eq!(result[0].id, 2, "FLAC must beat MP3");
        assert_eq!(result[1].id, 3, "Track with >2s duration diff must be kept");

        // Tie-breakers among same-tier lossy copies: size > cover > cleaner/shorter path
        let small = make_dedup_track(
            10,
            "/music/b.mp3",
            "Track X",
            Some("Artist X"),
            Some(180_000),
            Some("MP3"),
            Some(192),
            Some(4_000_000),
            Some("/c.jpg"),
        );
        let large_no_cover = make_dedup_track(
            11,
            "/music/b (1).mp3",
            "Track X",
            Some("Artist X"),
            Some(180_500),
            Some("MP3"),
            Some(320),
            Some(7_000_000),
            None,
        );
        let large_with_cover_dirty = make_dedup_track(
            12,
            "/music/b (1).mp3",
            "Track X",
            Some("Artist X"),
            Some(180_500),
            Some("MP3"),
            Some(320),
            Some(7_000_000),
            Some("/c.jpg"),
        );
        let large_with_cover_clean = make_dedup_track(
            13,
            "/music/b.mp3",
            "Track X",
            Some("Artist X"),
            Some(180_500),
            Some("MP3"),
            Some(320),
            Some(7_000_000),
            Some("/c.jpg"),
        );
        let tied = deduplicate_tracks(vec![
            small,
            large_no_cover,
            large_with_cover_dirty,
            large_with_cover_clean,
        ]);
        assert_eq!(tied.len(), 1);
        assert_eq!(tied[0].id, 13);
    }

    #[test]
    fn deduplicate_tracks_tier2_untagged_matches_file_size_and_duration_seconds() {
        let untagged_copy_1 = make_dedup_track(
            20,
            "/downloads/audio_01 (1).wav",
            "audio_01 (1)",
            None,
            Some(125_400),
            Some("WAV"),
            None,
            Some(12_345_678),
            None,
        );
        let untagged_copy_2 = make_dedup_track(
            21,
            "/music/audio_01.wav",
            "audio_01",
            Some("Unknown Artist"),
            Some(125_900), // same duration_ms / 1000 == 125
            Some("WAV"),
            None,
            Some(12_345_678),
            None,
        );
        let untagged_different_size = make_dedup_track(
            22,
            "/music/audio_02.wav",
            "audio_02",
            None,
            Some(125_100),
            Some("WAV"),
            None,
            Some(9_999_999),
            None,
        );
        let zero_size_a = make_dedup_track(
            23,
            "/music/zero_a.mp3",
            "zero_a",
            None,
            Some(120_000),
            Some("MP3"),
            None,
            Some(0),
            None,
        );
        let zero_size_b = make_dedup_track(
            24,
            "/music/zero_b.mp3",
            "zero_b",
            None,
            Some(120_000),
            Some("MP3"),
            None,
            Some(0),
            None,
        );

        let result = deduplicate_tracks(vec![
            untagged_copy_1,
            untagged_copy_2,
            untagged_different_size,
            zero_size_a,
            zero_size_b,
        ]);
        assert_eq!(result.len(), 4);
        assert_eq!(
            result[0].id, 21,
            "cleaner path should win untagged Tier 2 match"
        );
        assert_eq!(result[1].id, 22);
        assert_eq!(result[2].id, 23);
        assert_eq!(result[3].id, 24);
    }

    #[test]
    fn schema_v10_migrates_last_checked_at_and_selects_file_size() {
        let conn = Connection::open_in_memory().unwrap();
        // Simulate a v9 database without `lyrics.last_checked_at`
        conn.execute_batch(
            "CREATE TABLE tracks (
                id INTEGER PRIMARY KEY,
                path TEXT NOT NULL UNIQUE,
                title TEXT NOT NULL,
                artist TEXT,
                album TEXT,
                album_artist TEXT,
                duration_ms INTEGER,
                track_no INTEGER,
                year INTEGER,
                format TEXT,
                bitrate INTEGER,
                sample_rate INTEGER,
                bit_depth INTEGER,
                channels INTEGER,
                cover_path TEXT,
                file_modified INTEGER NOT NULL,
                file_size INTEGER NOT NULL DEFAULT 0,
                added_at INTEGER NOT NULL,
                unreadable INTEGER NOT NULL DEFAULT 0,
                search_text TEXT NOT NULL DEFAULT '',
                norm_artist TEXT NOT NULL DEFAULT '',
                norm_album TEXT NOT NULL DEFAULT '',
                replaygain_track_gain REAL,
                replaygain_album_gain REAL,
                replaygain_track_peak REAL
            );
            CREATE TABLE play_stats (track_id INTEGER PRIMARY KEY, play_count INTEGER NOT NULL DEFAULT 0, last_played INTEGER);
            CREATE TABLE lyrics (
                track_id INTEGER PRIMARY KEY,
                source TEXT NOT NULL,
                synced_lrc TEXT,
                plain TEXT,
                status TEXT NOT NULL,
                fetched_at INTEGER NOT NULL,
                last_attempt_at INTEGER NOT NULL
            );
            CREATE TABLE playlists (
                id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL,
                created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL
            );
            CREATE TABLE playlist_entries (
                playlist_id INTEGER REFERENCES playlists(id) ON DELETE CASCADE,
                position INTEGER NOT NULL,
                track_id INTEGER REFERENCES tracks(id) ON DELETE CASCADE,
                PRIMARY KEY (playlist_id, position)
            );
            INSERT INTO tracks(id,path,title,file_modified,file_size,added_at) VALUES (1,'/a.flac','A',1,424242,1);
            INSERT INTO lyrics(track_id,source,status,fetched_at,last_attempt_at) VALUES (1,'cascade','not_found',100,555);
            PRAGMA user_version = 9;",
        )
        .unwrap();

        migrate(&conn).unwrap();

        let version: i32 = conn
            .pragma_query_value(None, "user_version", |r| r.get(0))
            .unwrap();
        assert_eq!(version, SCHEMA_VERSION);

        let last_checked: i64 = conn
            .query_row(
                "SELECT last_checked_at FROM lyrics WHERE track_id = 1",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(last_checked, 555);

        let track: Track = conn
            .query_row(&format!("{TRACK_SELECT} WHERE t.id = 1"), [], map_track)
            .unwrap();
        assert_eq!(track.file_size, Some(424242));
    }

    #[test]
    fn clear_playback_state_deletes_persisted_session_row() {
        let dir = std::env::temp_dir().join(format!(
            "lirvelo_clear_pb_{}",
            std::time::SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.join("test.sqlite3").to_string_lossy().to_string();
        initialize_database(db.clone()).unwrap();

        save_playback_state(db.clone(), vec![10, 20, 30], 1, 45_000).unwrap();
        let loaded = load_playback_state(db.clone()).unwrap();
        assert!(loaded.is_some());

        clear_playback_state(db.clone()).unwrap();
        assert!(load_playback_state(db).unwrap().is_none());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn remove_missing_tracks_preserves_unmounted_sd_volume_and_prunes_mounted_missing() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch("PRAGMA foreign_keys = ON").unwrap();
        migrate(&conn).unwrap();

        conn.execute(
            "INSERT INTO tracks(id, path, title, file_modified, added_at, unreadable) VALUES
             (1, '/storage/emulated/0/Music/keep.flac', 'Keep Internal', 1, 1, 0),
             (2, '/storage/emulated/0/Music/deleted.flac', 'Deleted Internal', 1, 1, 0),
             (3, '/storage/1234-5678/Music/sd_unmounted.flac', 'SD Unmounted', 1, 1, 0),
             (4, '/storage/ABCD-EF01/Music/sd_mounted_deleted.flac', 'SD Mounted Deleted', 1, 1, 0)",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO playlists(id, name, created_at, updated_at) VALUES (1, 'Roadtrip', 1, 1)",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO playlist_entries(playlist_id, position, track_id) VALUES (1, 0, 3), (1, 1, 4)",
            [],
        )
        .unwrap();

        let seen = HashSet::from(["/storage/emulated/0/Music/keep.flac".to_string()]);
        let volumes = [
            scan_volume(Path::new("/storage/emulated/0"), true),
            scan_volume(Path::new("/storage/1234-5678"), true),
            scan_volume(Path::new("/storage/ABCD-EF01"), true),
        ];
        remove_missing_tracks_with_mount_check(
            &conn,
            &seen,
            &HashSet::new(),
            &volumes,
            |root| root != Path::new("/storage/1234-5678"),
            |_| Err(ErrorKind::NotFound.into()),
        )
        .unwrap();

        let remaining_ids: Vec<i64> = {
            let mut stmt = conn
                .prepare("SELECT id FROM tracks ORDER BY id ASC")
                .unwrap();
            stmt.query_map([], |r| r.get(0))
                .unwrap()
                .map(Result::unwrap)
                .collect()
        };
        assert_eq!(remaining_ids, vec![1, 3]);
        assert_eq!(
            conn.query_row("SELECT unavailable FROM tracks WHERE id = 3", [], |row| row
                .get::<_, i64>(0))
                .unwrap(),
            1,
        );

        let playlist_track_ids: Vec<i64> = {
            let mut stmt = conn
                .prepare("SELECT track_id FROM playlist_entries WHERE playlist_id = 1 ORDER BY position ASC")
                .unwrap();
            stmt.query_map([], |r| r.get(0))
                .unwrap()
                .map(Result::unwrap)
                .collect()
        };
        assert_eq!(playlist_track_ids, vec![3]);
    }

    #[test]
    fn upsert_track_sql_preserves_custom_track_covers_and_updates_standard_covers() {
        let conn = Connection::open_in_memory().unwrap();
        migrate(&conn).unwrap();

        let insert_or_update = |path: &str, title: &str, cover: Option<&str>| {
            conn.query_row(
                UPSERT_TRACK_SQL,
                params![
                    path,
                    title,
                    Option::<String>::None,
                    Option::<String>::None,
                    Option::<String>::None,
                    180_000_i64,
                    Option::<i64>::None,
                    Option::<i64>::None,
                    "flac",
                    1000_i64,
                    44100_i64,
                    16_i64,
                    2_i64,
                    cover,
                    1_i64,
                    1024_i64,
                    1_i64,
                    0_i64,
                    title.to_lowercase(),
                    "",
                    "",
                    Option::<f64>::None,
                    Option::<f64>::None,
                    Option::<f64>::None,
                    true,
                ],
                |_| Ok(()),
            )
            .unwrap();
        };

        // 1. POSIX custom cover under /track_covers/ must survive re-scan with different or NULL cover
        insert_or_update(
            "/music/custom_posix.flac",
            "Track A",
            Some("/data/user/0/com.lirvelo.app/files/track_covers/1.jpg"),
        );
        insert_or_update(
            "/music/custom_posix.flac",
            "Track A Updated",
            Some("/data/user/0/com.lirvelo.app/files/covers/embedded_hash.jpg"),
        );
        insert_or_update("/music/custom_posix.flac", "Track A Null", None);
        let posix_cover: Option<String> = conn
            .query_row(
                "SELECT cover_path FROM tracks WHERE path = '/music/custom_posix.flac'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(
            posix_cover.as_deref(),
            Some("/data/user/0/com.lirvelo.app/files/track_covers/1.jpg")
        );

        // 2. Windows-style custom cover under \track_covers\ must also survive re-scan
        insert_or_update(
            "C:\\Music\\custom_win.flac",
            "Track B",
            Some("C:\\Users\\Lirvelo\\track_covers\\2.jpg"),
        );
        insert_or_update(
            "C:\\Music\\custom_win.flac",
            "Track B Updated",
            Some("C:\\Users\\Lirvelo\\covers\\hash.jpg"),
        );
        let win_cover: Option<String> = conn
            .query_row(
                "SELECT cover_path FROM tracks WHERE path = 'C:\\Music\\custom_win.flac'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(
            win_cover.as_deref(),
            Some("C:\\Users\\Lirvelo\\track_covers\\2.jpg")
        );

        // 3. Standard cached cover or NULL should update normally on re-scan
        insert_or_update(
            "/music/standard.flac",
            "Track C",
            Some("/data/user/0/com.lirvelo.app/files/covers/old.jpg"),
        );
        insert_or_update(
            "/music/standard.flac",
            "Track C Updated",
            Some("/data/user/0/com.lirvelo.app/files/covers/new.jpg"),
        );
        let std_cover: Option<String> = conn
            .query_row(
                "SELECT cover_path FROM tracks WHERE path = '/music/standard.flac'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(
            std_cover.as_deref(),
            Some("/data/user/0/com.lirvelo.app/files/covers/new.jpg")
        );
    }

    #[test]
    fn sqlite_shrink_memory_and_passive_checkpoint_are_fast_and_safe_under_concurrent_reads() {
        let dir = std::env::temp_dir().join(format!(
            "lirvelo_shrink_bench_{}_{}",
            std::process::id(),
            now()
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let db_path = dir.join("shrink_bench.sqlite");
        let db_str = db_path.to_string_lossy().to_string();

        {
            let conn = get_connection(&db_str).unwrap();
            let tx = conn.unchecked_transaction().unwrap();
            for i in 0..5000 {
                tx.execute(
                    "INSERT INTO tracks (path, title, artist, album, file_modified, file_size, added_at, search_text, norm_artist, norm_album)
                     VALUES (?1, ?2, ?3, ?4, 1, 1024, 1, ?5, 'artist', 'album')",
                    params![
                        format!("/music/track_{i}.flac"),
                        format!("Track {i}"),
                        format!("Artist {}", i % 100),
                        format!("Album {}", i % 50),
                        format!("track {i} artist album")
                    ],
                )
                .unwrap();
            }
            tx.commit().unwrap();
        }

        let stop = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
        let mut readers = Vec::new();
        for _ in 0..4 {
            let db_clone = db_str.clone();
            let stop_clone = stop.clone();
            readers.push(std::thread::spawn(move || {
                let conn = open_connection(&db_clone).unwrap();
                let mut count_sum = 0i64;
                while !stop_clone.load(Ordering::Relaxed) {
                    let count: i64 = conn
                        .query_row("SELECT COUNT(*) FROM tracks", [], |r| r.get(0))
                        .unwrap();
                    assert_eq!(count, 5000);
                    count_sum += 1;
                }
                count_sum
            }));
        }

        let conn = open_connection(&db_str).unwrap();
        let mut samples_us = Vec::with_capacity(20);
        for _ in 0..20 {
            let start = Instant::now();
            let (busy, _log, _checkpointed) =
                run_sqlite_idle_maintenance(&conn, true).unwrap();
            assert_eq!(busy, 0);
            samples_us.push(start.elapsed().as_micros() as u64);
        }

        stop.store(true, Ordering::Relaxed);
        let total_reads: i64 = readers.into_iter().map(|h| h.join().unwrap()).sum();
        assert!(total_reads > 0);

        samples_us.sort_unstable();
        let median_us = samples_us[samples_us.len() / 2];
        let max_us = *samples_us.last().unwrap();
        eprintln!(
            "BENCH_2C_SQLITE_MAINT: samples=20 median_us={median_us} max_us={max_us} concurrent_reads={total_reads}"
        );
        assert!(max_us < 100_000, "idle maintenance took {max_us}us");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn count_available_tracks_excludes_unavailable_and_counts_available_rows() {
        let dir = std::env::temp_dir().join(format!(
            "lirvelo-count-avail-{}",
            std::time::SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir_all(&dir).unwrap();
        let db_path = dir.join("lib.db");
        let db_str = db_path.to_string_lossy().to_string();
        initialize_database(db_str.clone()).unwrap();

        {
            let conn = get_connection(&db_str).unwrap();
            conn.execute(
                "INSERT INTO tracks (path, title, file_modified, file_size, added_at, unreadable, unavailable, search_text, norm_artist, norm_album)
                 VALUES ('/a.flac', 'A', 1, 100, 1, 0, 0, 'a', '', '')",
                [],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO tracks (path, title, file_modified, file_size, added_at, unreadable, unavailable, search_text, norm_artist, norm_album)
                 VALUES ('/b.flac', 'B', 1, 100, 1, 1, 0, 'b', '', '')",
                [],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO tracks (path, title, file_modified, file_size, added_at, unreadable, unavailable, search_text, norm_artist, norm_album)
                 VALUES ('/c.flac', 'C', 1, 100, 1, 0, 1, 'c', '', '')",
                [],
            )
            .unwrap();
        }

        assert_eq!(count_available_tracks(db_str.clone()).unwrap(), 2);

        {
            let conn = get_connection(&db_str).unwrap();
            conn.execute("UPDATE tracks SET unavailable = 1", [])
                .unwrap();
        }
        assert_eq!(count_available_tracks(db_str).unwrap(), 0);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn empty_full_scan_marks_existing_tracks_unavailable() {
        let dir = std::env::temp_dir().join(format!(
            "lirvelo-empty-full-scan-{}",
            std::time::SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir_all(&dir).unwrap();
        let db_path = dir.join("lib.db");
        let db_str = db_path.to_string_lossy().to_string();
        let covers_dir = dir.join("covers");
        initialize_database(db_str.clone()).unwrap();

        {
            let conn = get_connection(&db_str).unwrap();
            conn.execute(
                "INSERT INTO tracks (path, title, file_modified, file_size, added_at, unreadable, unavailable, search_text, norm_artist, norm_album)
                 VALUES ('/storage/emulated/0/Music/gone.flac', 'Gone', 1, 100, 1, 0, 0, 'gone', '', '')",
                [],
            )
            .unwrap();
        }
        assert_eq!(count_available_tracks(db_str.clone()).unwrap(), 1);

        let conn = get_connection(&db_str).unwrap();
        let volumes = vec![ScanVolume {
            scope: "/storage/emulated/0".to_string(),
            completed: true,
        }];
        run_incremental_scan(&conn, &covers_dir, Vec::new(), &volumes, |_| {}).unwrap();
        drop(conn);

        assert_eq!(count_available_tracks(db_str.clone()).unwrap(), 0);
        let conn = get_connection(&db_str).unwrap();
        let row_count: i64 = conn
            .query_row("SELECT COUNT(*) FROM tracks", [], |r| r.get(0))
            .unwrap();
        assert_eq!(row_count, 1);
        let _ = fs::remove_dir_all(&dir);
    }
}
