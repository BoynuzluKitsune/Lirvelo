use crate::api::library::{
    get_connection, map_track, normalize_for_search, validate_safe_file_path, Track, TRACK_SELECT,
};
use rusqlite::params;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

const MAX_PLAYLIST_IMPORT_BYTES: u64 = 5 * 1024 * 1024; // 5 MiB
const MAX_PLAYLIST_IMPORT_ENTRIES: usize = 10_000;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Playlist {
    pub id: i64,
    pub name: String,
    pub created_at: i64,
    pub updated_at: i64,
    pub track_count: u32,
}

#[derive(Debug, Clone)]
pub struct PlaylistSummary {
    pub playlist: Playlist,
    pub cover_paths: Vec<String>,
    pub total_duration_ms: i64,
    pub matching_track_ids: Vec<i64>,
}

#[derive(Debug, Clone)]
pub struct PlaylistEntry {
    pub entry_id: i64,
    pub track: Track,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlaylistImportReport {
    pub playlist_id: i64,
    pub playlist_name: String,
    pub total_entries: u32,
    pub matched_count: u32,
    pub unmatched_entries: Vec<String>,
}

fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64
}

fn sanitize_single_line(input: &str) -> String {
    input
        .chars()
        .filter(|&c| c != '\r' && c != '\n' && c != '\0')
        .collect()
}

pub fn create_playlist(db_path: String, name: String) -> Result<Playlist, String> {
    let trimmed = name.trim();
    if trimmed.is_empty() {
        return Err("Playlist name cannot be empty".to_string());
    }
    if trimmed.len() > 200 {
        return Err("Playlist name is too long".to_string());
    }
    let conn = get_connection(&db_path)?;
    let ts = now();
    conn.execute(
        "INSERT INTO playlists(name, created_at, updated_at) VALUES(?1, ?2, ?3)",
        params![trimmed, ts, ts],
    )
    .map_err(|e| e.to_string())?;

    let id = conn.last_insert_rowid();
    Ok(Playlist {
        id,
        name: trimmed.to_string(),
        created_at: ts,
        updated_at: ts,
        track_count: 0,
    })
}

pub fn rename_playlist(db_path: String, playlist_id: i64, new_name: String) -> Result<(), String> {
    let trimmed = new_name.trim();
    if trimmed.is_empty() {
        return Err("Playlist name cannot be empty".to_string());
    }
    if trimmed.len() > 200 {
        return Err("Playlist name is too long".to_string());
    }
    let conn = get_connection(&db_path)?;
    let ts = now();
    conn.execute(
        "UPDATE playlists SET name = ?1, updated_at = ?2 WHERE id = ?3",
        params![trimmed, ts, playlist_id],
    )
    .map_err(|e| e.to_string())?;
    Ok(())
}

pub fn delete_playlist(db_path: String, playlist_id: i64) -> Result<(), String> {
    let conn = get_connection(&db_path)?;
    conn.execute("DELETE FROM playlists WHERE id = ?1", [playlist_id])
        .map_err(|e| e.to_string())?;
    Ok(())
}

pub fn list_playlists(db_path: String) -> Result<Vec<Playlist>, String> {
    let conn = get_connection(&db_path)?;
    let sql = "SELECT p.id, p.name, p.created_at, p.updated_at, (SELECT COUNT(*) FROM playlist_entries pe WHERE pe.playlist_id = p.id) FROM playlists p ORDER BY p.name COLLATE NOCASE";
    let mut stmt = conn.prepare(sql).map_err(|e| e.to_string())?;
    let rows = stmt
        .query_map([], |r| {
            Ok(Playlist {
                id: r.get(0)?,
                name: r.get(1)?,
                created_at: r.get(2)?,
                updated_at: r.get(3)?,
                track_count: r.get(4)?,
            })
        })
        .map_err(|e| e.to_string())?;

    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())
}

pub fn list_playlist_summaries(
    db_path: String,
    selected_track_ids: Vec<i64>,
) -> Result<Vec<PlaylistSummary>, String> {
    let conn = get_connection(&db_path)?;
    let mut stmt = conn
        .prepare(
            "SELECT p.id, p.name, p.created_at, p.updated_at, pe.entry_id,
                t.id, t.duration_ms, t.cover_path
         FROM playlists p
         LEFT JOIN playlist_entries pe ON pe.playlist_id = p.id
         LEFT JOIN tracks t ON t.id = pe.track_id AND t.unavailable = 0
         ORDER BY p.name COLLATE NOCASE, p.id, pe.position",
        )
        .map_err(|e| e.to_string())?;
    let selected: HashSet<_> = selected_track_ids.into_iter().collect();
    let mut matched = HashSet::new();
    let mut rows = stmt.query([]).map_err(|e| e.to_string())?;
    let mut summaries: Vec<PlaylistSummary> = Vec::new();
    while let Some(row) = rows.next().map_err(|e| e.to_string())? {
        let id = row.get(0).map_err(|e| e.to_string())?;
        if summaries
            .last()
            .is_none_or(|summary| summary.playlist.id != id)
        {
            summaries.push(PlaylistSummary {
                playlist: Playlist {
                    id,
                    name: row.get(1).map_err(|e| e.to_string())?,
                    created_at: row.get(2).map_err(|e| e.to_string())?,
                    updated_at: row.get(3).map_err(|e| e.to_string())?,
                    track_count: 0,
                },
                cover_paths: Vec::new(),
                total_duration_ms: 0,
                matching_track_ids: Vec::new(),
            });
            matched.clear();
        }
        let summary = summaries
            .last_mut()
            .expect("playlist summary for joined row");
        if row
            .get::<_, Option<i64>>(4)
            .map_err(|e| e.to_string())?
            .is_some()
        {
            summary.playlist.track_count += 1;
        }
        let duration: Option<i64> = row.get(6).map_err(|e| e.to_string())?;
        summary.total_duration_ms = summary
            .total_duration_ms
            .saturating_add(duration.unwrap_or(0));
        let track_id: Option<i64> = row.get(5).map_err(|e| e.to_string())?;
        if let Some(track_id) = track_id.filter(|id| selected.contains(id) && matched.insert(*id)) {
            summary.matching_track_ids.push(track_id);
        }
        if summary.cover_paths.len() < 4 {
            let cover: Option<String> = row.get(7).map_err(|e| e.to_string())?;
            if let Some(path) = cover.as_deref().map(str::trim).filter(|path| {
                !path.is_empty() && !summary.cover_paths.iter().any(|seen| seen == path)
            }) {
                summary.cover_paths.push(path.to_owned());
            }
        }
    }
    Ok(summaries)
}

pub fn get_playlist_tracks(db_path: String, playlist_id: i64) -> Result<Vec<Track>, String> {
    Ok(get_playlist_entries(db_path, playlist_id)?
        .into_iter()
        .map(|entry| entry.track)
        .collect())
}

pub fn get_playlist_entries(
    db_path: String,
    playlist_id: i64,
) -> Result<Vec<PlaylistEntry>, String> {
    load_playlist_entries(&db_path, playlist_id, false)
}

fn load_playlist_entries(
    db_path: &str,
    playlist_id: i64,
    include_unavailable: bool,
) -> Result<Vec<PlaylistEntry>, String> {
    let conn = get_connection(db_path)?;
    let select = TRACK_SELECT.replacen(" FROM tracks", ", pe.entry_id FROM tracks", 1);
    let sql = format!(
        "{select} JOIN playlist_entries pe ON pe.track_id = t.id
         WHERE pe.playlist_id = ?1 AND (?2 OR t.unavailable = 0) ORDER BY pe.position ASC"
    );
    let mut stmt = conn.prepare(&sql).map_err(|e| e.to_string())?;
    let rows = stmt
        .query_map(params![playlist_id, include_unavailable], |row| {
            Ok(PlaylistEntry {
                entry_id: row.get("entry_id")?,
                track: map_track(row)?,
            })
        })
        .map_err(|e| e.to_string())?;

    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())
}

pub fn add_track_to_playlist(
    db_path: String,
    playlist_id: i64,
    track_id: i64,
) -> Result<(), String> {
    let _ = add_tracks_to_playlist(db_path, playlist_id, vec![track_id])?;
    Ok(())
}

pub fn add_tracks_to_playlist(
    db_path: String,
    playlist_id: i64,
    track_ids: Vec<i64>,
) -> Result<u32, String> {
    let conn = get_connection(&db_path)?;
    let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;

    let mut existing: std::collections::HashSet<i64> = tx
        .prepare("SELECT track_id FROM playlist_entries WHERE playlist_id = ?1")
        .map_err(|e| e.to_string())?
        .query_map([playlist_id], |r| r.get(0))
        .map_err(|e| e.to_string())?
        .filter_map(Result::ok)
        .collect();

    let mut to_insert = Vec::new();
    for tid in track_ids {
        if existing.insert(tid) {
            to_insert.push(tid);
        }
    }

    if to_insert.is_empty() {
        tx.commit().map_err(|e| e.to_string())?;
        return Ok(0);
    }

    let existing_entries = load_ordered_entry_ids(&tx, playlist_id)?;
    if !existing_entries.is_empty() {
        // Free non-negative slots to satisfy UNIQUE(playlist_id, position) before shifting down.
        tx.execute(
            "UPDATE playlist_entries SET position = -entry_id WHERE playlist_id = ?1",
            [playlist_id],
        )
        .map_err(|e| e.to_string())?;
        let offset = to_insert.len() as i64;
        let mut update = tx
            .prepare(
                "UPDATE playlist_entries SET position = ?1 WHERE entry_id = ?2 AND playlist_id = ?3",
            )
            .map_err(|e| e.to_string())?;
        for (idx, entry_id) in existing_entries.iter().enumerate() {
            update
                .execute(params![offset + idx as i64, entry_id, playlist_id])
                .map_err(|e| e.to_string())?;
        }
    }

    {
        let mut insert = tx
            .prepare(
                "INSERT INTO playlist_entries(playlist_id, position, track_id) VALUES(?1, ?2, ?3)",
            )
            .map_err(|e| e.to_string())?;
        for (idx, tid) in to_insert.iter().enumerate() {
            insert
                .execute(params![playlist_id, idx as i64, tid])
                .map_err(|e| e.to_string())?;
        }
    }

    tx.execute(
        "UPDATE playlists SET updated_at = ?1 WHERE id = ?2",
        params![now(), playlist_id],
    )
    .map_err(|e| e.to_string())?;

    let added = to_insert.len() as u32;
    tx.commit().map_err(|e| e.to_string())?;
    Ok(added)
}

pub fn remove_playlist_entries(
    db_path: String,
    playlist_id: i64,
    entry_ids: Vec<i64>,
) -> Result<u32, String> {
    if entry_ids.is_empty() {
        return Ok(0);
    }
    let conn = get_connection(&db_path)?;
    let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
    let ids = serde_json::to_string(&entry_ids).map_err(|e| e.to_string())?;
    let removed = tx
        .execute(
            "DELETE FROM playlist_entries WHERE playlist_id = ?1
         AND entry_id IN (SELECT value FROM json_each(?2))",
            params![playlist_id, ids],
        )
        .map_err(|e| e.to_string())?;
    if removed > 0 {
        let remaining = load_ordered_entry_ids(&tx, playlist_id)?;
        write_entry_order(&tx, playlist_id, &remaining)?;
    }
    tx.commit().map_err(|e| e.to_string())?;
    Ok(removed as u32)
}

pub fn reorder_playlist_entries(
    db_path: String,
    playlist_id: i64,
    ordered_entry_ids: Vec<i64>,
) -> Result<(), String> {
    if ordered_entry_ids.is_empty() {
        return Ok(());
    }
    let conn = get_connection(&db_path)?;
    let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
    let mut current = load_ordered_entry_ids(&tx, playlist_id)?;
    let requested: HashSet<_> = ordered_entry_ids.iter().copied().collect();
    if requested.len() != ordered_entry_ids.len()
        || current.iter().filter(|id| requested.contains(id)).count() != requested.len()
    {
        return Err("Invalid playlist entry order".to_string());
    }
    // Hidden tracks and entries added after the detail loaded keep their slots.
    for (slot, id) in current
        .iter_mut()
        .filter(|id| requested.contains(id))
        .zip(ordered_entry_ids)
    {
        *slot = id;
    }
    write_entry_order(&tx, playlist_id, &current)?;
    tx.commit().map_err(|e| e.to_string())
}

fn load_ordered_entry_ids(
    conn: &rusqlite::Connection,
    playlist_id: i64,
) -> Result<Vec<i64>, String> {
    let mut stmt = conn
        .prepare("SELECT entry_id FROM playlist_entries WHERE playlist_id = ?1 ORDER BY position")
        .map_err(|e| e.to_string())?;
    let rows = stmt
        .query_map([playlist_id], |row| row.get(0))
        .map_err(|e| e.to_string())?;
    rows.collect::<Result<_, _>>().map_err(|e| e.to_string())
}

fn write_entry_order(
    tx: &rusqlite::Transaction<'_>,
    playlist_id: i64,
    order: &[i64],
) -> Result<(), String> {
    // Free the nonnegative slots without deleting any surviving entries.
    tx.execute(
        "UPDATE playlist_entries SET position = -entry_id WHERE playlist_id = ?1",
        [playlist_id],
    )
    .map_err(|e| e.to_string())?;
    let mut update = tx
        .prepare(
            "UPDATE playlist_entries SET position = ?1 WHERE entry_id = ?2 AND playlist_id = ?3",
        )
        .map_err(|e| e.to_string())?;
    for (position, id) in order.iter().enumerate() {
        update
            .execute(params![position as i64, id, playlist_id])
            .map_err(|e| e.to_string())?;
    }
    tx.execute(
        "UPDATE playlists SET updated_at = ?1 WHERE id = ?2",
        params![now(), playlist_id],
    )
    .map_err(|e| e.to_string())?;
    Ok(())
}
fn unescape_xml_entities(input: &str) -> String {
    if !input.contains('&') {
        return input.to_string();
    }
    let mut out = String::with_capacity(input.len());
    let mut cursor = 0;
    while cursor < input.len() {
        let rest = &input[cursor..];
        let Some(amp_rel) = rest.find('&') else {
            out.push_str(rest);
            break;
        };
        out.push_str(&rest[..amp_rel]);
        let amp_idx = cursor + amp_rel;
        if let Some(semi_rel) = input[amp_idx + 1..].find(';') {
            if semi_rel <= 10 {
                let entity = &input[amp_idx + 1..amp_idx + 1 + semi_rel];
                let decoded: Option<char> = match entity {
                    "amp" => Some('&'),
                    "lt" => Some('<'),
                    "gt" => Some('>'),
                    "quot" => Some('"'),
                    "apos" => Some('\''),
                    _ if entity.starts_with("#x") || entity.starts_with("#X") => {
                        u32::from_str_radix(&entity[2..], 16)
                            .ok()
                            .and_then(char::from_u32)
                    }
                    _ if entity.starts_with('#') => {
                        entity[1..].parse::<u32>().ok().and_then(char::from_u32)
                    }
                    _ => None,
                };
                if let Some(ch) = decoded {
                    out.push(ch);
                    cursor = amp_idx + 1 + semi_rel + 1;
                    continue;
                }
            }
        }
        out.push('&');
        cursor = amp_idx + 1;
    }
    out
}

fn percent_decode_uri(input: &str) -> String {
    let trimmed = input.trim();
    let stripped = if let Some(rest) = trimmed.strip_prefix("file://localhost") {
        rest
    } else if let Some(rest) = trimmed.strip_prefix("file://") {
        rest
    } else {
        trimmed
    };

    if !stripped.contains('%') {
        return stripped.to_string();
    }
    let bytes = stripped.as_bytes();
    let mut decoded = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let Ok(hex) = std::str::from_utf8(&bytes[i + 1..i + 3]) {
                if let Ok(val) = u8::from_str_radix(hex, 16) {
                    decoded.push(val);
                    i += 3;
                    continue;
                }
            }
        }
        decoded.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&decoded).to_string()
}

struct ParsedPlaylistEntry {
    raw_label: String,
    location: Option<String>,
    title: Option<String>,
    artist: Option<String>,
    album: Option<String>,
}

fn extract_xml_tag_value(block: &str, block_lower: &str, tag: &str) -> Option<String> {
    let open_exact = format!("<{tag}>");
    let open_prefix = format!("<{tag} ");
    let close_tag = format!("</{tag}>");
    let open_start = block_lower
        .find(&open_exact)
        .or_else(|| block_lower.find(&open_prefix))?;
    let after_lt = &block[open_start..];
    let gt_rel = after_lt.find('>')?;
    let val_start = open_start + gt_rel + 1;
    let close_rel = block_lower[val_start..].find(&close_tag)?;
    let raw = block[val_start..val_start + close_rel].trim();
    let unescaped = unescape_xml_entities(raw).trim().to_string();
    if unescaped.is_empty() {
        None
    } else {
        Some(unescaped)
    }
}

fn parse_xspf_entries(content: &str) -> Vec<ParsedPlaylistEntry> {
    let lower = content.to_ascii_lowercase();
    let mut entries = Vec::new();
    let mut cursor = 0usize;

    while entries.len() < MAX_PLAYLIST_IMPORT_ENTRIES {
        let Some(rel_start) = lower[cursor..]
            .find("<track>")
            .or_else(|| lower[cursor..].find("<track "))
        else {
            break;
        };
        let block_start = cursor + rel_start;
        let Some(rel_end) = lower[block_start..].find("</track>") else {
            break;
        };
        let block_end = block_start + rel_end + "</track>".len();
        let block = &content[block_start..block_end];
        let block_lower = &lower[block_start..block_end];

        let raw_loc = extract_xml_tag_value(block, block_lower, "location")
            .map(|l| percent_decode_uri(&l))
            .filter(|l| !l.is_empty());
        let title = extract_xml_tag_value(block, block_lower, "title");
        let artist = extract_xml_tag_value(block, block_lower, "creator");
        let album = extract_xml_tag_value(block, block_lower, "album");

        if raw_loc.is_some() || title.is_some() {
            let raw_label = raw_loc
                .clone()
                .or_else(|| match (&artist, &title) {
                    (Some(a), Some(t)) => Some(format!("{a} - {t}")),
                    (_, Some(t)) => Some(t.clone()),
                    _ => None,
                })
                .unwrap_or_default();
            if !raw_label.is_empty() {
                entries.push(ParsedPlaylistEntry {
                    raw_label,
                    location: raw_loc,
                    title,
                    artist,
                    album,
                });
            }
        }
        cursor = block_end;
    }

    // Fallback for flat <location>...</location> lists without <track> wrappers
    if entries.is_empty() {
        let mut loc_cursor = 0usize;
        while entries.len() < MAX_PLAYLIST_IMPORT_ENTRIES {
            let Some(rel_open) = lower[loc_cursor..].find("<location>") else {
                break;
            };
            let val_start = loc_cursor + rel_open + "<location>".len();
            let Some(rel_close) = lower[val_start..].find("</location>") else {
                break;
            };
            let val_end = val_start + rel_close;
            let decoded =
                percent_decode_uri(&unescape_xml_entities(content[val_start..val_end].trim()));
            if !decoded.is_empty() {
                entries.push(ParsedPlaylistEntry {
                    raw_label: decoded.clone(),
                    location: Some(decoded),
                    title: None,
                    artist: None,
                    album: None,
                });
            }
            loc_cursor = val_end + "</location>".len();
        }
    }

    entries
}

fn parse_artist_title_pair(raw: &str) -> (Option<String>, Option<String>) {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return (None, None);
    }
    if let Some((a, t)) = trimmed.split_once(" - ") {
        let artist = a.trim();
        let title = t.trim();
        if !artist.is_empty() && !title.is_empty() {
            return (Some(artist.to_string()), Some(title.to_string()));
        }
    }
    (None, Some(trimmed.to_string()))
}

fn parse_playlist_entries(content: &str, ext_lower: &str) -> Vec<ParsedPlaylistEntry> {
    let lower_sample = content
        .chars()
        .take(2048)
        .collect::<String>()
        .to_ascii_lowercase();
    if ext_lower == "xspf"
        || lower_sample.contains("<playlist")
        || lower_sample.contains("<tracklist")
        || lower_sample.contains("<location>")
    {
        return parse_xspf_entries(content);
    }

    let is_pls = ext_lower == "pls"
        || content
            .lines()
            .take(10)
            .any(|l| l.trim().eq_ignore_ascii_case("[playlist]"));
    if is_pls {
        let mut files: HashMap<String, String> = HashMap::new();
        let mut titles: HashMap<String, String> = HashMap::new();
        let mut order: Vec<String> = Vec::new();
        for line in content.lines() {
            let trimmed = line.trim();
            if trimmed.is_empty() || trimmed.starts_with('#') || trimmed.starts_with('[') {
                continue;
            }
            let Some((key, val)) = trimmed.split_once('=') else {
                continue;
            };
            let key_lower = key.trim().to_ascii_lowercase();
            let val_trimmed = val.trim();
            if val_trimmed.is_empty() {
                continue;
            }
            if let Some(idx) = key_lower.strip_prefix("file") {
                if !idx.is_empty() && idx.chars().all(|c| c.is_ascii_digit()) {
                    if !files.contains_key(idx) {
                        order.push(idx.to_string());
                    }
                    files.insert(idx.to_string(), percent_decode_uri(val_trimmed));
                }
            } else if let Some(idx) = key_lower.strip_prefix("title") {
                if !idx.is_empty() && idx.chars().all(|c| c.is_ascii_digit()) {
                    titles.insert(idx.to_string(), val_trimmed.to_string());
                }
            }
        }
        return order
            .into_iter()
            .take(MAX_PLAYLIST_IMPORT_ENTRIES)
            .filter_map(|idx| {
                let path = files.remove(&idx)?;
                let (artist, title) = titles
                    .get(&idx)
                    .map(|t| parse_artist_title_pair(t))
                    .unwrap_or((None, None));
                Some(ParsedPlaylistEntry {
                    raw_label: path.clone(),
                    location: Some(path),
                    title,
                    artist,
                    album: None,
                })
            })
            .collect();
    }

    let mut entries = Vec::new();
    let mut pending_extinf: (Option<String>, Option<String>) = (None, None);
    for line in content.lines() {
        if entries.len() >= MAX_PLAYLIST_IMPORT_ENTRIES {
            break;
        }
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if trimmed.starts_with("#EXTINF:") || trimmed.starts_with("#extinf:") {
            if let Some((_, meta_part)) = trimmed.split_once(',') {
                pending_extinf = parse_artist_title_pair(meta_part);
            }
            continue;
        }
        if trimmed.starts_with('#') {
            continue;
        }
        let decoded = percent_decode_uri(trimmed);
        let (artist, title) = pending_extinf;
        pending_extinf = (None, None);
        entries.push(ParsedPlaylistEntry {
            raw_label: trimmed.to_string(),
            location: Some(decoded),
            title,
            artist,
            album: None,
        });
    }
    entries
}

struct LibraryCandidate {
    id: i64,
    norm_path: String,
    filename_lower: String,
    stem_tokens: HashSet<String>,
    norm_stem: String,
    norm_title: String,
    title_tokens: HashSet<String>,
    norm_artist: String,
    artist_tokens: HashSet<String>,
    norm_album: String,
    album_tokens: HashSet<String>,
}

fn normalize_match_text(input: &str) -> String {
    normalize_for_search(input)
        .chars()
        .map(|c| if c.is_alphanumeric() { c } else { ' ' })
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

fn tokenize(norm: &str) -> HashSet<String> {
    norm.split_whitespace()
        .filter(|w| w.chars().count() >= 2)
        .map(str::to_string)
        .collect()
}

fn token_jaccard(a: &HashSet<String>, b: &HashSet<String>) -> f64 {
    if a.is_empty() || b.is_empty() {
        return 0.0;
    }
    let inter = a.intersection(b).count() as f64;
    let union = a.union(b).count() as f64;
    if union > 0.0 {
        inter / union
    } else {
        0.0
    }
}

fn normalize_slash_path(raw: &str) -> String {
    raw.trim().replace('\\', "/")
}

fn match_entry_to_track(
    entry: &ParsedPlaylistEntry,
    candidates: &[LibraryCandidate],
) -> Option<i64> {
    // 1. Exact path match or unique relative path suffix
    if let Some(loc) = entry.location.as_deref() {
        let norm_loc = normalize_slash_path(loc);
        if !norm_loc.is_empty() {
            if let Some(exact) = candidates.iter().find(|c| c.norm_path == norm_loc) {
                return Some(exact.id);
            }
            let suffix = format!("/{}", norm_loc.trim_start_matches('/'));
            let suffix_matches: Vec<&LibraryCandidate> = candidates
                .iter()
                .filter(|c| c.norm_path.ends_with(&suffix))
                .collect();
            if suffix_matches.len() == 1 {
                return Some(suffix_matches[0].id);
            }
        }
    }

    let entry_filename = entry
        .location
        .as_deref()
        .and_then(|l| Path::new(l).file_name())
        .and_then(|n| n.to_str())
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_default();

    let entry_stem = entry
        .location
        .as_deref()
        .and_then(|l| Path::new(l).file_stem())
        .and_then(|s| s.to_str())
        .map(normalize_match_text)
        .unwrap_or_default();
    let entry_stem_tokens = tokenize(&entry_stem);

    let entry_title = entry
        .title
        .as_deref()
        .map(normalize_match_text)
        .unwrap_or_default();
    let entry_title_tokens = tokenize(&entry_title);

    let entry_artist = entry
        .artist
        .as_deref()
        .map(normalize_match_text)
        .unwrap_or_default();
    let entry_artist_tokens = tokenize(&entry_artist);

    let entry_album = entry
        .album
        .as_deref()
        .map(normalize_match_text)
        .unwrap_or_default();
    let entry_album_tokens = tokenize(&entry_album);

    // 2. Exact filename match (unique, or disambiguated by metadata)
    if !entry_filename.is_empty() {
        let file_matches: Vec<&LibraryCandidate> = candidates
            .iter()
            .filter(|c| c.filename_lower == entry_filename)
            .collect();
        if file_matches.len() == 1 {
            return Some(file_matches[0].id);
        }
    }

    // 3. Scored metadata + stem fallback with strict threshold & ambiguity margin
    let mut scored: Vec<(i64, f64)> = Vec::new();
    for cand in candidates {
        let mut score = 0.0;

        if !entry_filename.is_empty() && cand.filename_lower == entry_filename {
            score += 45.0;
        }

        if !entry_title.is_empty() {
            if cand.norm_title == entry_title {
                score += 60.0;
            } else {
                let sim = token_jaccard(&entry_title_tokens, &cand.title_tokens);
                if sim > 0.0 {
                    score += sim * 50.0;
                }
            }
        } else if !entry_stem.is_empty() {
            if cand.norm_title == entry_stem || cand.norm_stem == entry_stem {
                score += 60.0;
            } else {
                let sim = token_jaccard(&entry_stem_tokens, &cand.title_tokens)
                    .max(token_jaccard(&entry_stem_tokens, &cand.stem_tokens));
                if sim > 0.0 {
                    score += sim * 45.0;
                }
            }
        }

        if !entry_artist.is_empty() {
            if cand.norm_artist == entry_artist {
                score += 35.0;
            } else {
                let sim = token_jaccard(&entry_artist_tokens, &cand.artist_tokens);
                if sim > 0.0 {
                    score += sim * 28.0;
                } else if !cand.norm_artist.is_empty() {
                    score -= 35.0;
                }
            }
        }

        if !entry_album.is_empty() {
            if cand.norm_album == entry_album {
                score += 15.0;
            } else {
                let sim = token_jaccard(&entry_album_tokens, &cand.album_tokens);
                if sim > 0.0 {
                    score += sim * 10.0;
                }
            }
        }

        if score >= 60.0 {
            scored.push((cand.id, score));
        }
    }

    if scored.is_empty() {
        return None;
    }
    scored.sort_by(|a, b| b.1.partial_cmp(&a.1).unwrap_or(std::cmp::Ordering::Equal));
    if scored.len() >= 2 && (scored[0].1 - scored[1].1) < 5.0 {
        return None;
    }
    Some(scored[0].0)
}

pub fn import_playlist_file(
    db_path: String,
    file_path: String,
) -> Result<PlaylistImportReport, String> {
    let validated_path = validate_safe_file_path(&file_path, None)?;
    let meta = fs::symlink_metadata(&validated_path).map_err(|e| e.to_string())?;
    if !meta.file_type().is_file() {
        return Err("Playlist import path must be a regular file".to_string());
    }
    if meta.len() > MAX_PLAYLIST_IMPORT_BYTES {
        return Err("Playlist file exceeds 5MB limit".to_string());
    }

    let content = fs::read_to_string(&validated_path).map_err(|e| e.to_string())?;
    let stem = validated_path
        .file_stem()
        .and_then(|s| s.to_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("Imported Playlist");
    let ext_lower = validated_path
        .extension()
        .and_then(|s| s.to_str())
        .map(str::to_ascii_lowercase)
        .unwrap_or_default();

    let parsed_entries = parse_playlist_entries(&content, &ext_lower);

    let conn = get_connection(&db_path)?;
    let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
    let ts = now();
    tx.execute(
        "INSERT INTO playlists(name, created_at, updated_at) VALUES(?1, ?2, ?3)",
        params![stem, ts, ts],
    )
    .map_err(|e| e.to_string())?;
    let playlist_id = tx.last_insert_rowid();

    let library_candidates: Vec<LibraryCandidate> = {
        let mut stmt = tx
            .prepare("SELECT id, path, title, artist, album FROM tracks WHERE unreadable = 0")
            .map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map([], |r| {
                Ok((
                    r.get::<_, i64>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, String>(2)?,
                    r.get::<_, Option<String>>(3)?,
                    r.get::<_, Option<String>>(4)?,
                ))
            })
            .map_err(|e| e.to_string())?;
        let mut items = Vec::new();
        for row in rows {
            let (id, path, title, artist, album) = row.map_err(|e| e.to_string())?;
            let norm_path = normalize_slash_path(&path);
            let filename_lower = Path::new(&path)
                .file_name()
                .and_then(|s| s.to_str())
                .map(|s| s.to_ascii_lowercase())
                .unwrap_or_default();
            let norm_stem = Path::new(&path)
                .file_stem()
                .and_then(|s| s.to_str())
                .map(normalize_match_text)
                .unwrap_or_default();
            let norm_title = normalize_match_text(&title);
            let norm_artist = artist
                .as_deref()
                .map(normalize_match_text)
                .unwrap_or_default();
            let norm_album = album
                .as_deref()
                .map(normalize_match_text)
                .unwrap_or_default();
            items.push(LibraryCandidate {
                id,
                norm_path,
                filename_lower,
                stem_tokens: tokenize(&norm_stem),
                norm_stem,
                title_tokens: tokenize(&norm_title),
                norm_title,
                artist_tokens: tokenize(&norm_artist),
                norm_artist,
                album_tokens: tokenize(&norm_album),
                norm_album,
            });
        }
        items
    };

    let mut total_entries = 0;
    let mut matched_count = 0;
    let mut unmatched_entries = Vec::new();
    let mut seen_track_ids = HashSet::new();
    let mut next_pos: u32 = 0;

    for entry in parsed_entries {
        total_entries += 1;
        if let Some(track_id) = match_entry_to_track(&entry, &library_candidates) {
            if seen_track_ids.insert(track_id) {
                tx.execute(
                    "INSERT INTO playlist_entries(playlist_id, position, track_id) VALUES(?1, ?2, ?3)",
                    params![playlist_id, next_pos, track_id],
                )
                .map_err(|e| e.to_string())?;
                next_pos = next_pos.saturating_add(1);
            }
            matched_count += 1;
        } else {
            unmatched_entries.push(entry.raw_label);
        }
    }

    tx.commit().map_err(|e| e.to_string())?;

    Ok(PlaylistImportReport {
        playlist_id,
        playlist_name: stem.to_string(),
        total_entries,
        matched_count,
        unmatched_entries,
    })
}

pub fn export_playlist_to_m3u8(
    db_path: String,
    playlist_id: i64,
    output_path: String,
) -> Result<(), String> {
    let out = validate_safe_file_path(&output_path, Some("m3u8"))?;
    if let Ok(meta) = fs::symlink_metadata(&out) {
        if meta.file_type().is_symlink() {
            return Err("Refusing to overwrite symlink playlist export target".to_string());
        }
    }
    let entries = load_playlist_entries(&db_path, playlist_id, true)?;
    let mut m3u = String::from("#EXTM3U\n");
    for PlaylistEntry { track: t, .. } in entries {
        let dur = t.duration_ms.unwrap_or(0) / 1000;
        let artist = sanitize_single_line(t.artist.as_deref().unwrap_or("Unknown"));
        let title = sanitize_single_line(&t.title);
        let path = sanitize_single_line(&t.path);
        m3u.push_str(&format!("#EXTINF:{dur},{artist} - {title}\n{path}\n"));
    }

    fs::write(out, m3u).map_err(|e| e.to_string())?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn batched_summaries_cover_100_playlists_including_empty_and_unavailable_entries() {
        let dir =
            std::env::temp_dir().join(format!("lirvelo-summary-batch-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let db = dir.join("test.sqlite").to_string_lossy().into_owned();
        let conn = get_connection(&db).unwrap();
        conn.execute_batch(
            "WITH RECURSIVE ids(id) AS (VALUES(1) UNION ALL SELECT id+1 FROM ids WHERE id < 100)
             INSERT INTO playlists SELECT id, printf('Mix %03d',id), 1, 2 FROM ids;
             INSERT INTO tracks(id,path,title,file_modified,added_at,duration_ms,cover_path,unavailable) VALUES
                 (1,'/a.flac','A',0,0,100,'  a.jpg  ',0),
                 (2,'/b.flac','B',0,0,200,'b.jpg',0),
                 (3,'/c.flac','C',0,0,300,'c.jpg',0),
                 (4,'/d.flac','D',0,0,400,'d.jpg',0),
                 (5,'/e.flac','E',0,0,500,'e.jpg',0),
                 (6,'/f.flac','F',0,0,600,'hidden.jpg',1);
             INSERT INTO playlist_entries(playlist_id,position,track_id)
                 SELECT p.id, 0, 6 FROM playlists p WHERE p.id < 100
                 UNION ALL SELECT p.id, 1, 2 FROM playlists p WHERE p.id < 100
                 UNION ALL SELECT p.id, 2, 1 FROM playlists p WHERE p.id < 100
                 UNION ALL SELECT p.id, 3, 1 FROM playlists p WHERE p.id < 100
                 UNION ALL SELECT p.id, 4, 3 FROM playlists p WHERE p.id < 100
                 UNION ALL SELECT p.id, 5, 4 FROM playlists p WHERE p.id < 100
                 UNION ALL SELECT p.id, 6, 5 FROM playlists p WHERE p.id < 100;",
        ).unwrap();
        let summaries = list_playlist_summaries(db, vec![1, 5, 6, 99]).unwrap();
        assert_eq!(summaries.len(), 100);
        for (i, summary) in summaries.iter().take(99).enumerate() {
            assert_eq!(summary.playlist.id, i as i64 + 1);
            assert_eq!(summary.playlist.track_count, 7);
            assert_eq!(summary.total_duration_ms, 1600);
            assert_eq!(summary.cover_paths, ["b.jpg", "a.jpg", "c.jpg", "d.jpg"]);
            assert_eq!(summary.matching_track_ids, [1, 5]);
        }
        let empty = summaries.last().unwrap();
        assert_eq!(empty.playlist.track_count, 0);
        assert_eq!(empty.total_duration_ms, 0);
        assert!(empty.cover_paths.is_empty());
        assert!(empty.matching_track_ids.is_empty());
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn duplicate_tracks_can_be_reordered_and_removed_by_entry_id() {
        let dir = std::env::temp_dir().join(format!(
            "lirvelo-playlist-duplicates-{}",
            std::process::id()
        ));
        fs::create_dir_all(&dir).unwrap();
        let db = dir.join("test.sqlite").to_string_lossy().into_owned();
        let conn = get_connection(&db).unwrap();
        conn.execute_batch(
            "INSERT INTO tracks(id,path,title,file_modified,added_at,unavailable)
                 VALUES(1,'/a.flac','A',0,0,0),(2,'/hidden.flac','Hidden',0,0,1),(3,'/b.flac','B',0,0,0);
             INSERT INTO playlists VALUES(7,'Mix',0,0);
             INSERT INTO playlist_entries(entry_id,playlist_id,position,track_id)
                 VALUES(10,7,0,1),(11,7,1,2),(12,7,2,3),(13,7,3,1);",
        ).unwrap();

        reorder_playlist_entries(db.clone(), 7, vec![13, 10, 12]).unwrap();
        assert_eq!(load_ordered_entry_ids(&conn, 7).unwrap(), [13, 11, 10, 12]);
        assert_eq!(remove_playlist_entries(db.clone(), 7, vec![10]).unwrap(), 1);
        assert_eq!(load_ordered_entry_ids(&conn, 7).unwrap(), [13, 11, 12]);
        let visible = get_playlist_entries(db, 7).unwrap();
        assert_eq!(
            visible
                .iter()
                .map(|e| (e.entry_id, e.track.id))
                .collect::<Vec<_>>(),
            [(13, 1), (12, 3)]
        );
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn playlist_export_preserves_unavailable_entries() {
        let dir =
            std::env::temp_dir().join(format!("lirvelo-playlist-export-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let db = dir.join("test.sqlite").to_string_lossy().into_owned();
        let conn = get_connection(&db).unwrap();
        conn.execute_batch(
            "INSERT INTO tracks(id,path,title,file_modified,added_at,unavailable)
                 VALUES(1,'/present.flac','Present',1,1,0),(2,'/offline.flac','Offline',1,1,1);
             INSERT INTO playlists(id,name,created_at,updated_at) VALUES(1,'Saved',1,1);
             INSERT INTO playlist_entries(playlist_id,position,track_id) VALUES(1,0,1),(1,1,2);",
        )
        .unwrap();
        let visible = get_playlist_tracks(db.clone(), 1).unwrap();
        assert_eq!(
            visible.iter().map(|track| track.id).collect::<Vec<_>>(),
            [1]
        );

        let output = dir.join("export.m3u8");
        export_playlist_to_m3u8(db, 1, output.to_string_lossy().into_owned()).unwrap();
        let content = fs::read_to_string(output).unwrap();
        assert!(content.lines().any(|line| line == "/offline.flac"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_playlist_import_report() {
        let report = PlaylistImportReport {
            playlist_id: 1,
            playlist_name: "Test".to_string(),
            total_entries: 5,
            matched_count: 3,
            unmatched_entries: vec!["unmatched.mp3".to_string()],
        };
        assert_eq!(report.matched_count, 3);
        assert_eq!(report.unmatched_entries.len(), 1);
    }

    #[test]
    fn test_playlist_rejects_blank_names_compacts_and_reorders_positions() {
        let dir = std::env::temp_dir().join(format!("lirvelo_pl_test_{}", now()));
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.join("test.sqlite3").to_string_lossy().to_string();
        crate::api::library::initialize_database(db.clone()).unwrap();

        assert!(create_playlist(db.clone(), "   ".to_string()).is_err());
        let pl = create_playlist(db.clone(), "My Mix".to_string()).unwrap();
        assert!(rename_playlist(db.clone(), pl.id, "  ".to_string()).is_err());

        let conn = get_connection(&db).unwrap();
        conn.execute(
            "INSERT INTO tracks(id,path,title,file_modified,added_at) VALUES (1,'/a.flac','A',1,1),(2,'/b.flac','B',1,1),(3,'/c.flac','C',1,1)",
            [],
        )
        .unwrap();
        drop(conn);

        add_track_to_playlist(db.clone(), pl.id, 1).unwrap();
        add_track_to_playlist(db.clone(), pl.id, 2).unwrap();
        add_track_to_playlist(db.clone(), pl.id, 3).unwrap();

        // Sequential single adds prepend newest first: [3, 2, 1].
        let entries = get_playlist_entries(db.clone(), pl.id).unwrap();
        assert_eq!(
            entries.iter().map(|e| e.track.id).collect::<Vec<_>>(),
            vec![3, 2, 1]
        );
        reorder_playlist_entries(
            db.clone(),
            pl.id,
            vec![
                entries[2].entry_id,
                entries[0].entry_id,
                entries[1].entry_id,
            ],
        )
        .unwrap();
        let reordered = get_playlist_tracks(db.clone(), pl.id).unwrap();
        assert_eq!(
            reordered.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![1, 3, 2]
        );

        remove_playlist_entries(db.clone(), pl.id, vec![entries[2].entry_id]).unwrap();
        let remaining = get_playlist_tracks(db.clone(), pl.id).unwrap();
        assert_eq!(
            remaining.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![3, 2]
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_reorder_playlist_entries_persists_custom_order_and_rejects_foreign_ids() {
        let dir = std::env::temp_dir().join(format!(
            "lirvelo_pl_bulk_reorder_{}",
            std::time::SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.join("test.sqlite3").to_string_lossy().to_string();
        crate::api::library::initialize_database(db.clone()).unwrap();

        let pl = create_playlist(db.clone(), "Studio Custom".to_string()).unwrap();

        let conn = get_connection(&db).unwrap();
        conn.execute(
            "INSERT INTO tracks(id,path,title,file_modified,added_at) VALUES
             (10,'/z.flac','Zeta',1,100),
             (20,'/a.flac','Alpha',1,200),
             (30,'/m.flac','Mu',1,300),
             (40,'/b.flac','Beta',1,400)",
            [],
        )
        .unwrap();
        drop(conn);

        let added = add_tracks_to_playlist(db.clone(), pl.id, vec![10, 20, 30]).unwrap();
        assert_eq!(added, 3);

        // Duplicate insertion is ignored cleanly without shifting positions.
        let dup_added = add_tracks_to_playlist(db.clone(), pl.id, vec![20]).unwrap();
        assert_eq!(dup_added, 0);

        // Batch containing duplicate IDs inserts each track at most once and prepends to top.
        let batch_dup = add_tracks_to_playlist(db.clone(), pl.id, vec![40, 40, 20]).unwrap();
        assert_eq!(batch_dup, 1);

        let before_reorder = get_playlist_tracks(db.clone(), pl.id).unwrap();
        assert_eq!(
            before_reorder.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![40, 10, 20, 30]
        );
        let all_entries = get_playlist_entries(db.clone(), pl.id).unwrap();
        remove_playlist_entries(db.clone(), pl.id, vec![all_entries[0].entry_id]).unwrap();
        let entries = get_playlist_entries(db.clone(), pl.id).unwrap();
        let ids: Vec<_> = entries.iter().map(|entry| entry.entry_id).collect();

        // Custom order (10, 20, 30) is returned rather than alphabetical Title order.
        let initial = get_playlist_tracks(db.clone(), pl.id).unwrap();
        assert_eq!(
            initial.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![10, 20, 30]
        );

        // Reorder via reorder_playlist_tracks in a single transaction -> [30, 10, 20].
        reorder_playlist_entries(db.clone(), pl.id, vec![ids[2], ids[0], ids[1]]).unwrap();
        let reordered = get_playlist_tracks(db.clone(), pl.id).unwrap();
        assert_eq!(
            reordered.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![30, 10, 20]
        );

        // Foreign track ID is rejected atomically without altering existing custom order.
        assert!(reorder_playlist_entries(db.clone(), pl.id, vec![ids[2], 999, ids[0]]).is_err());
        let intact = get_playlist_tracks(db.clone(), pl.id).unwrap();
        assert_eq!(
            intact.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![30, 10, 20]
        );

        // Newly added track prepends at position 0 while preserving existing custom order below.
        add_track_to_playlist(db.clone(), pl.id, 40).unwrap();
        let after_prepend = get_playlist_tracks(db.clone(), pl.id).unwrap();
        assert_eq!(
            after_prepend.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![40, 30, 10, 20]
        );

        // Remove middle track by ID (safe even when UI is displaying a sorted view).
        remove_playlist_entries(db.clone(), pl.id, vec![ids[0]]).unwrap();
        let after_remove = get_playlist_tracks(db.clone(), pl.id).unwrap();
        assert_eq!(
            after_remove.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![40, 30, 20]
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_playlist_import_handles_malformed_xspf_and_rejects_traversal() {
        assert!(import_playlist_file(":memory:".to_string(), "../bad.m3u8".to_string()).is_err());

        let dir = std::env::temp_dir().join(format!("lirvelo_xspf_test_{}", now()));
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.join("test.db").to_string_lossy().to_string();
        crate::api::library::initialize_database(db.clone()).unwrap();

        let bad_xspf = dir.join("weird.xspf");
        fs::write(&bad_xspf, "</location><location>broken\n").unwrap();
        let report = import_playlist_file(db, bad_xspf.to_string_lossy().to_string()).unwrap();
        assert_eq!(report.total_entries, 0);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_playlist_import_multiline_xspf_entities_and_scored_matching() {
        let dir = std::env::temp_dir().join(format!(
            "lirvelo_xspf_scored_{}",
            std::time::SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.join("test.db").to_string_lossy().to_string();
        crate::api::library::initialize_database(db.clone()).unwrap();

        let conn = get_connection(&db).unwrap();
        conn.execute(
            "INSERT INTO tracks(id,path,title,artist,album,file_modified,added_at,unreadable) VALUES
             (1,'/storage/emulated/0/Music/Rock & Roll.flac','Rock & Roll','Led Zeppelin','IV',1,1,0),
             (2,'/storage/emulated/0/Music/A/SameSong.mp3','SameSong','Artist One','Album 1',1,1,0),
             (3,'/storage/emulated/0/Music/B/SameSong.mp3','SameSong','Artist Two','Album 2',1,1,0),
             (4,'/storage/emulated/0/Music/Another Love.flac','Another Love','Tom Odell','Long Way Down',1,1,0)",
            [],
        )
        .unwrap();
        drop(conn);

        let xspf_path = dir.join("mix.xspf");
        let xspf = r#"<?xml version="1.0" encoding="UTF-8"?>
<playlist version="1" xmlns="http://xspf.org/ns/0/">
  <trackList>
    <track>
      <location>file:///other/drive/Rock%20%26%20Roll.flac</location>
      <title>Rock &amp; Roll</title>
      <creator>Led Zeppelin</creator>
      <album>IV</album>
    </track>
    <track>
      <location>file:///other/SameSong.mp3</location>
      <title>SameSong</title>
      <creator>Artist Two</creator>
      <album>Album 2</album>
    </track>
    <track>
      <location>file:///other/NonExistent.mp3</location>
      <title>Love</title>
      <creator>Completely Unknown</creator>
    </track>
  </trackList>
</playlist>"#;
        fs::write(&xspf_path, xspf).unwrap();

        let report =
            import_playlist_file(db.clone(), xspf_path.to_string_lossy().to_string()).unwrap();
        assert_eq!(report.total_entries, 3);
        assert_eq!(report.matched_count, 2);
        assert_eq!(report.unmatched_entries.len(), 1);

        let imported = get_playlist_tracks(db, report.playlist_id).unwrap();
        assert_eq!(
            imported.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![1, 3]
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_remove_tracks_from_playlist_batch_compacts_positions_and_handles_empty() {
        let dir = std::env::temp_dir().join(format!(
            "lirvelo_pl_batch_rm_{}",
            std::time::SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.join("test.db").to_string_lossy().to_string();
        crate::api::library::initialize_database(db.clone()).unwrap();

        let conn = get_connection(&db).unwrap();
        conn.execute(
            "INSERT INTO tracks(id,path,title,file_modified,added_at,unreadable) VALUES
             (1,'/a.mp3','A',1,1,0),
             (2,'/b.mp3','B',1,1,0),
             (3,'/c.mp3','C',1,1,0),
             (4,'/d.mp3','D',1,1,0),
             (5,'/e.mp3','E',1,1,0)",
            [],
        )
        .unwrap();
        drop(conn);

        let pl = create_playlist(db.clone(), "Batch".to_string()).unwrap();
        add_tracks_to_playlist(db.clone(), pl.id, vec![1, 2, 3, 4, 5]).unwrap();

        // Empty and non-existent IDs return 0 cleanly
        assert_eq!(
            remove_playlist_entries(db.clone(), pl.id, vec![]).unwrap(),
            0
        );
        assert_eq!(
            remove_playlist_entries(db.clone(), pl.id, vec![999, 1000]).unwrap(),
            0
        );

        // Batch remove with duplicate ID removes 2 and 4 once each and compacts positions to 0, 1, 2
        let entries = get_playlist_entries(db.clone(), pl.id).unwrap();
        let second = entries[1].entry_id;
        let fourth = entries[3].entry_id;
        let removed =
            remove_playlist_entries(db.clone(), pl.id, vec![second, fourth, second, 999]).unwrap();
        assert_eq!(removed, 2);

        let remaining = get_playlist_tracks(db.clone(), pl.id).unwrap();
        assert_eq!(
            remaining.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![1, 3, 5]
        );

        let conn = get_connection(&db).unwrap();
        let positions: Vec<i64> = conn
            .prepare("SELECT position FROM playlist_entries WHERE playlist_id = ?1 ORDER BY position ASC")
            .unwrap()
            .query_map([pl.id], |r| r.get(0))
            .unwrap()
            .map(Result::unwrap)
            .collect();
        assert_eq!(positions, vec![0, 1, 2]);
        drop(conn);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_add_tracks_to_playlist_prepends_new_tracks_preserving_custom_order() {
        let dir = std::env::temp_dir().join(format!(
            "lirvelo_pl_prepend_{}",
            std::time::SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.join("test.db").to_string_lossy().to_string();
        crate::api::library::initialize_database(db.clone()).unwrap();

        let conn = get_connection(&db).unwrap();
        conn.execute(
            "INSERT INTO tracks(id,path,title,file_modified,added_at,unreadable) VALUES
             (1,'/1.flac','One',1,1,0),
             (2,'/2.flac','Two',1,1,0),
             (3,'/3.flac','Three',1,1,0),
             (4,'/4.flac','Four',1,1,0),
             (5,'/5.flac','Five',1,1,0),
             (6,'/6.flac','Six',1,1,0)",
            [],
        )
        .unwrap();
        drop(conn);

        let pl = create_playlist(db.clone(), "Custom".to_string()).unwrap();
        assert_eq!(
            add_tracks_to_playlist(db.clone(), pl.id, vec![1, 2, 3]).unwrap(),
            3
        );
        let initial = get_playlist_entries(db.clone(), pl.id).unwrap();
        // Rearrange into custom order: [2, 3, 1].
        reorder_playlist_entries(
            db.clone(),
            pl.id,
            vec![
                initial[1].entry_id,
                initial[2].entry_id,
                initial[0].entry_id,
            ],
        )
        .unwrap();

        // Single add prepends 4 to index 0, keeping [2, 3, 1] intact below.
        add_track_to_playlist(db.clone(), pl.id, 4).unwrap();
        assert_eq!(
            get_playlist_tracks(db.clone(), pl.id)
                .unwrap()
                .iter()
                .map(|t| t.id)
                .collect::<Vec<_>>(),
            vec![4, 2, 3, 1]
        );

        // Multi-add with duplicates skips existing tracks (2) and prepends [5, 6] to top.
        assert_eq!(
            add_tracks_to_playlist(db.clone(), pl.id, vec![5, 2, 6, 5]).unwrap(),
            2
        );
        assert_eq!(
            get_playlist_tracks(db.clone(), pl.id)
                .unwrap()
                .iter()
                .map(|t| t.id)
                .collect::<Vec<_>>(),
            vec![5, 6, 4, 2, 3, 1]
        );

        let conn = get_connection(&db).unwrap();
        let positions: Vec<i64> = conn
            .prepare("SELECT position FROM playlist_entries WHERE playlist_id = ?1 ORDER BY position ASC")
            .unwrap()
            .query_map([pl.id], |r| r.get(0))
            .unwrap()
            .map(Result::unwrap)
            .collect();
        assert_eq!(positions, vec![0, 1, 2, 3, 4, 5]);
        drop(conn);

        let _ = std::fs::remove_dir_all(&dir);
    }
}
