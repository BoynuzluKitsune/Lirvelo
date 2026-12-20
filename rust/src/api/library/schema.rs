use super::*;

pub(super) fn migrate(conn: &Connection) -> Result<(), String> {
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
