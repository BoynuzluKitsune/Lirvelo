use crate::api::library::{get_connection, normalize_for_search, validate_safe_file_path};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::time::{SystemTime, UNIX_EPOCH};

const MAX_BACKUP_FILE_BYTES: u64 = 10 * 1024 * 1024; // 10 MiB
const MAX_BACKUP_FAVORITES: usize = 50_000;
const MAX_BACKUP_PLAYLISTS: usize = 2_000;
const MAX_BACKUP_TRACKS_PER_PLAYLIST: usize = 20_000;
const MAX_BACKUP_PLAY_STATS: usize = 50_000;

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
    pub name: String,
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

fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64
}

pub fn export_backup_json(
    db_path: String,
    output_file_path: String,
) -> Result<(), String> {
    let out_path = validate_safe_file_path(&output_file_path, Some("json"))?;
    let conn = get_connection(&db_path)?;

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
    let favorites: Vec<FavoriteBackupItem> =
        fav_rows.collect::<Result<Vec<_>, _>>().map_err(|e| e.to_string())?;

    // Playlists
    let mut pl_stmt = conn
        .prepare("SELECT id, name FROM playlists")
        .map_err(|e| e.to_string())?;
    let pl_rows = pl_stmt
        .query_map([], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)))
        .map_err(|e| e.to_string())?;

    let mut playlists = Vec::new();
    for pl_res in pl_rows {
        let (pl_id, pl_name) = pl_res.map_err(|e| e.to_string())?;
        let mut tr_stmt = conn
            .prepare("SELECT t.path, t.title, t.artist, t.duration_ms FROM playlist_entries pe JOIN tracks t ON t.id = pe.track_id WHERE pe.playlist_id = ?1 ORDER BY pe.position")
            .map_err(|e| e.to_string())?;
        let tr_rows = tr_stmt
            .query_map([pl_id], |r| {
                Ok(BackupTrackRef {
                    path: r.get(0)?,
                    title: r.get(1)?,
                    artist: r.get(2)?,
                    duration_ms: r.get(3)?,
                })
            })
            .map_err(|e| e.to_string())?;
        let tracks: Vec<BackupTrackRef> =
            tr_rows.collect::<Result<Vec<_>, _>>().map_err(|e| e.to_string())?;
        let track_paths: Vec<String> = tracks.iter().map(|t| t.path.clone()).collect();

        playlists.push(PlaylistBackupItem {
            name: pl_name,
            track_paths,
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
    let play_stats: Vec<PlayStatBackupItem> =
        ps_rows.collect::<Result<Vec<_>, _>>().map_err(|e| e.to_string())?;

    let payload = AppBackupPayload {
        version: 1,
        exported_at: now(),
        favorites,
        playlists,
        play_stats,
    };

    let json = serde_json::to_string_pretty(&payload).map_err(|e| e.to_string())?;
    if let Ok(meta) = fs::symlink_metadata(&out_path) {
        if meta.file_type().is_symlink() {
            return Err("Refusing to overwrite symlink backup destination".to_string());
        }
    }
    let tmp_path = out_path.with_extension("json.tmp");
    if let Ok(meta) = fs::symlink_metadata(&tmp_path) {
        if meta.file_type().is_symlink() {
            return Err("Refusing to write to symlink temporary path".to_string());
        }
    }
    fs::write(&tmp_path, json).map_err(|e| e.to_string())?;
    if let Err(e) = fs::rename(&tmp_path, &out_path) {
        let _ = fs::remove_file(&tmp_path);
        return Err(e.to_string());
    }

    Ok(())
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
            for &(id, cand_dur) in candidates {
                if let Some(d) = cand_dur.filter(|&v| v > 0) {
                    let diff = (d - target_dur).abs();
                    if diff <= 2_000 && best.is_none_or(|(_, best_diff)| diff < best_diff) {
                        best = Some((id, diff));
                    }
                }
            }
            if let Some((id, _)) = best {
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
) -> Result<String, String> {
    let in_path = validate_safe_file_path(&input_file_path, Some("json"))?;
    let meta = fs::symlink_metadata(&in_path).map_err(|e| e.to_string())?;
    if !meta.file_type().is_file() {
        return Err("Backup path must be a regular file".to_string());
    }
    if meta.len() == 0 || meta.len() > MAX_BACKUP_FILE_BYTES {
        return Err("Backup file size is outside allowed bounds (1B..10MB)".to_string());
    }

    let json = fs::read_to_string(&in_path).map_err(|e| e.to_string())?;
    let payload: AppBackupPayload =
        serde_json::from_str(&json).map_err(|e| format!("Invalid backup JSON: {e}"))?;

    if payload.version != 1 {
        return Err(format!("Unsupported backup schema version: {}", payload.version));
    }
    if payload.favorites.len() > MAX_BACKUP_FAVORITES
        || payload.playlists.len() > MAX_BACKUP_PLAYLISTS
        || payload.play_stats.len() > MAX_BACKUP_PLAY_STATS
    {
        return Err("Backup payload exceeds maximum supported item count".to_string());
    }

    let conn = get_connection(&db_path)?;
    let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
    let track_index = BackupTrackIndex::load(&tx)?;

    // Restore Favorites
    for fav in payload.favorites {
        if fav.path.trim().is_empty() || fav.path.contains('\0') {
            continue;
        }
        let track_id = track_index.resolve(
            &fav.path,
            Some(&fav.title),
            fav.artist.as_deref(),
            fav.duration_ms,
        );
        if let Some(id) = track_id {
            tx.execute(
                "INSERT INTO favorites(track_id, added_at) VALUES(?1, ?2) ON CONFLICT(track_id) DO NOTHING",
                rusqlite::params![id, fav.added_at],
            )
            .map_err(|e| e.to_string())?;
        }
    }

    // Restore Playlists (idempotent merge by case-insensitive playlist name)
    for pl in payload.playlists {
        let clean_name = pl.name.trim();
        if clean_name.is_empty() || clean_name.len() > 200 {
            continue;
        }
        let ts = now();
        let existing_pl_id: Option<i64> = tx
            .query_row(
                "SELECT id FROM playlists WHERE name = ?1 COLLATE NOCASE LIMIT 1",
                [clean_name],
                |r| r.get(0),
            )
            .ok();

        let (pl_id, mut existing_tracks, mut max_pos, was_existing) =
            if let Some(id) = existing_pl_id {
                let mut existing: HashSet<i64> = {
                    let mut stmt = tx
                        .prepare("SELECT track_id FROM playlist_entries WHERE playlist_id = ?1")
                        .map_err(|e| e.to_string())?;
                    let rows = stmt
                        .query_map([id], |r| r.get(0))
                        .map_err(|e| e.to_string())?;
                    rows.filter_map(Result::ok).collect()
                };
                let max_p: i64 = tx
                    .query_row(
                        "SELECT COALESCE(MAX(position), -1) FROM playlist_entries WHERE playlist_id = ?1",
                        [id],
                        |r| r.get(0),
                    )
                    .unwrap_or(-1);
                // Keep HashSet mutable
                let _ = &mut existing;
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
                .into_iter()
                .take(MAX_BACKUP_TRACKS_PER_PLAYLIST)
                .collect()
        } else {
            pl.track_paths
                .into_iter()
                .take(MAX_BACKUP_TRACKS_PER_PLAYLIST)
                .map(|path| BackupTrackRef {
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
                continue;
            }
            let track_id = track_index.resolve(
                &tr.path,
                tr.title.as_deref(),
                tr.artist.as_deref(),
                tr.duration_ms,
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

    // Restore Play Stats
    for ps in payload.play_stats {
        if ps.path.trim().is_empty() || ps.path.contains('\0') || ps.play_count < 0 {
            continue;
        }
        let track_id = track_index.resolve(
            &ps.path,
            ps.title.as_deref(),
            ps.artist.as_deref(),
            ps.duration_ms,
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
                rusqlite::params![id, ps.play_count, ps.last_played],
            )
            .map_err(|e| e.to_string())?;
        }
    }

    tx.commit().map_err(|e| e.to_string())?;
    Ok("Restore successful".to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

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
            "../evil/backup.json".to_string()
        )
        .is_err());
        assert!(export_backup_json(
            ":memory:".to_string(),
            "/tmp/a/../../evil.json".to_string()
        )
        .is_err());

        let tmp = std::env::temp_dir().join(format!("sonea_bad_ver_{}.json", now()));
        fs::write(
            &tmp,
            r#"{"version":99,"exported_at":1,"favorites":[],"playlists":[],"play_stats":[]}"#,
        )
        .unwrap();
        let res = import_backup_json(":memory:".to_string(), tmp.to_string_lossy().to_string());
        let _ = fs::remove_file(&tmp);
        assert!(res.is_err());
    }

    #[test]
    fn test_backup_restore_is_idempotent_and_merges_playlists() {
        let dir = std::env::temp_dir().join(format!(
            "sonea_backup_idem_{}",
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
                name: "night drive".to_string(),
                track_paths: vec!["/music/a.flac".to_string(), "/music/b.flac".to_string()],
                tracks: vec![
                    BackupTrackRef {
                        path: "/music/a.flac".to_string(),
                        title: Some("Alpha".to_string()),
                        artist: Some("Artist A".to_string()),
                        duration_ms: Some(200_000),
                    },
                    BackupTrackRef {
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

        import_backup_json(db.clone(), backup_file.to_string_lossy().to_string()).unwrap();
        import_backup_json(db.clone(), backup_file.to_string_lossy().to_string()).unwrap();

        let conn = get_connection(&db).unwrap();
        let pl_count: i64 = conn
            .query_row("SELECT COUNT(*) FROM playlists", [], |r| r.get(0))
            .unwrap();
        assert_eq!(pl_count, 1, "must merge into existing playlist instead of duplicating");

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
            "sonea_backup_portable_{}",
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
                name: "Portable".to_string(),
                track_paths: vec![],
                tracks: vec![
                    BackupTrackRef {
                        path: "/storage/OLD-SD/Music/cagri.flac".to_string(),
                        title: Some("Çağrı".to_string()),
                        artist: Some("Duman".to_string()),
                        duration_ms: Some(240_000),
                    },
                    BackupTrackRef {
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

        import_backup_json(db.clone(), backup_file.to_string_lossy().to_string()).unwrap();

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
