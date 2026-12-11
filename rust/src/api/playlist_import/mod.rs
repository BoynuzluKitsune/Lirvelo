pub(crate) mod matcher;
pub(crate) mod online;
pub(crate) mod parsers;
pub(crate) mod ssrf;

use matcher::{match_entries_against_library, LocalTrackRow, MatchStatus};
use parsers::{parse_playlist_file, ParsedPlaylist};
use rusqlite::params;
#[cfg(test)]
use rusqlite::Connection;
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone)]
pub struct PlaylistImportItem {
    pub title: String,
    pub artist: String,
    pub album: Option<String>,
    pub duration_ms: Option<i64>,
    pub status: String,
    pub matched_track_id: Option<i64>,
    pub matched_title: Option<String>,
    pub matched_artist: Option<String>,
    pub matched_album: Option<String>,
    pub matched_duration_ms: Option<i64>,
    pub score: u8,
}

#[derive(Debug, Clone)]
pub struct PlaylistImportPreview {
    pub playlist_name: String,
    pub format: String,
    pub total_entries: u32,
    pub matched_count: u32,
    pub needs_review_count: u32,
    pub unmatched_count: u32,
    pub warnings: Vec<String>,
    pub items: Vec<PlaylistImportItem>,
}

pub fn import_playlist_from_file(
    db_path: String,
    file_path: String,
) -> Result<PlaylistImportPreview, String> {
    let parsed = parse_playlist_file(Path::new(&file_path))?;
    build_preview(&db_path, parsed)
}

pub fn import_playlist_from_url(
    db_path: String,
    url: String,
    allow_online: bool,
) -> Result<PlaylistImportPreview, String> {
    let parsed = online::fetch_online_playlist(&url, allow_online)?;
    build_preview(&db_path, parsed)
}

pub fn commit_imported_playlist(
    db_path: String,
    playlist_name: String,
    track_ids: Vec<i64>,
) -> Result<i64, String> {
    let trimmed = playlist_name.trim();
    if trimmed.is_empty() {
        return Err("Playlist name cannot be empty".to_string());
    }

    let mut conn = super::library::open_connection(&db_path)?;
    let tx = conn
        .transaction()
        .map_err(|e| format!("Failed to start transaction: {e}"))?;

    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);

    tx.execute(
        "INSERT INTO playlists(name, created_at, updated_at) VALUES(?1, ?2, ?3)",
        params![trimmed, now, now],
    )
    .map_err(|e| format!("Failed to insert playlist: {e}"))?;

    let playlist_id = tx.last_insert_rowid();

    {
        let mut stmt = tx
            .prepare(
                "INSERT INTO playlist_entries(playlist_id, position, track_id) VALUES(?1, ?2, ?3)",
            )
            .map_err(|e| format!("Failed to prepare playlist_entries insert: {e}"))?;
        for (pos, track_id) in track_ids.iter().enumerate() {
            stmt.execute(params![playlist_id, pos as i64, track_id])
                .map_err(|e| format!("Failed to insert playlist entry: {e}"))?;
        }
    }

    tx.commit()
        .map_err(|e| format!("Failed to commit playlist transaction: {e}"))?;

    Ok(playlist_id)
}

fn build_preview(db_path: &str, parsed: ParsedPlaylist) -> Result<PlaylistImportPreview, String> {
    let local_tracks = load_local_tracks(db_path)?;
    let results = match_entries_against_library(&parsed.entries, local_tracks);

    let mut matched_count = 0u32;
    let mut needs_review_count = 0u32;
    let mut unmatched_count = 0u32;
    let mut items = Vec::with_capacity(parsed.entries.len());

    for (entry, res) in parsed.entries.into_iter().zip(results) {
        let status_str = match res.status {
            MatchStatus::Matched => {
                matched_count += 1;
                "matched"
            }
            MatchStatus::NeedsReview => {
                needs_review_count += 1;
                "needs_review"
            }
            MatchStatus::Unmatched => {
                unmatched_count += 1;
                "unmatched"
            }
        }
        .to_string();

        let (
            matched_track_id,
            matched_title,
            matched_artist,
            matched_album,
            matched_duration_ms,
            score,
        ) = if let Some(cand) = res.matched_track {
            (
                Some(cand.track_id),
                Some(cand.title),
                Some(cand.artist),
                cand.album,
                cand.duration_ms,
                cand.score,
            )
        } else {
            (None, None, None, None, None, 0)
        };

        items.push(PlaylistImportItem {
            title: entry.title,
            artist: entry.artist,
            album: entry.album,
            duration_ms: entry.duration_ms,
            status: status_str,
            matched_track_id,
            matched_title,
            matched_artist,
            matched_album,
            matched_duration_ms,
            score,
        });
    }

    Ok(PlaylistImportPreview {
        playlist_name: parsed.name,
        format: parsed.format,
        total_entries: items.len() as u32,
        matched_count,
        needs_review_count,
        unmatched_count,
        warnings: parsed.warnings,
        items,
    })
}

fn load_local_tracks(db_path: &str) -> Result<Vec<LocalTrackRow>, String> {
    let conn = super::library::open_connection(db_path)?;
    let mut stmt = conn
        .prepare(
            "SELECT id, path, title, COALESCE(artist, ''), album, duration_ms
             FROM tracks
             WHERE unreadable = 0",
        )
        .map_err(|e| format!("Failed to query tracks: {e}"))?;

    let rows = stmt
        .query_map([], |row| {
            Ok(LocalTrackRow {
                id: row.get(0)?,
                path: row.get(1)?,
                title: row.get(2)?,
                artist: row.get(3)?,
                album: row.get(4)?,
                duration_ms: row.get(5)?,
            })
        })
        .map_err(|e| format!("Failed to map tracks: {e}"))?;

    let mut out = Vec::new();
    for r in rows {
        out.push(r.map_err(|e| format!("Failed to read track row: {e}"))?);
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn commit_imported_playlist_creates_playlist_and_entries_atomically() {
        let dir = std::env::temp_dir();
        let db_path = dir.join("lirvelo_commit_import_test.db");
        let _ = std::fs::remove_file(&db_path);

        {
            let conn = Connection::open(&db_path).unwrap();
            conn.execute_batch(
                "CREATE TABLE tracks (
                    id INTEGER PRIMARY KEY,
                    path TEXT NOT NULL UNIQUE,
                    title TEXT NOT NULL,
                    artist TEXT,
                    album TEXT,
                    duration_ms INTEGER,
                    unreadable INTEGER NOT NULL DEFAULT 0
                );
                CREATE TABLE playlists (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );
                CREATE TABLE playlist_entries (
                    playlist_id INTEGER REFERENCES playlists(id) ON DELETE CASCADE,
                    position INTEGER NOT NULL,
                    track_id INTEGER REFERENCES tracks(id) ON DELETE CASCADE,
                    PRIMARY KEY (playlist_id, position)
                );
                INSERT INTO tracks(id, path, title, artist, duration_ms) VALUES (1, '/a.flac', 'A', 'X', 1000);
                INSERT INTO tracks(id, path, title, artist, duration_ms) VALUES (2, '/b.flac', 'B', 'Y', 2000);",
            )
            .unwrap();
        }

        let pid = commit_imported_playlist(
            db_path.to_string_lossy().into_owned(),
            "My Imported Mix".to_string(),
            vec![1, 2],
        )
        .unwrap();

        let conn = Connection::open(&db_path).unwrap();
        let count: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM playlist_entries WHERE playlist_id = ?1",
                params![pid],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(count, 2);

        drop(conn);
        let _ = std::fs::remove_file(&db_path);
    }
}
