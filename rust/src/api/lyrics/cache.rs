use super::lrc_parser::{build_lyrics_result_from_text, parse_lrc, MAX_LRC_BYTES};
use super::normalize::is_title_explicit_instrumental;
use super::providers::fetch_synced_provider_lyrics;
use super::{LyricsCoverageStats, LyricsResult};
use crate::api::library::{get_connection, Track};
use crate::frb_generated::StreamSink;
use lofty::file::TaggedFileExt;
use lofty::probe::Probe;
use lofty::tag::ItemKey;
use rusqlite::{params, OptionalExtension};
use std::fs;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

pub(crate) const NEGATIVE_CACHE_TTL_SECS: i64 = 7 * 24 * 60 * 60; // 7 days

pub(crate) static CANCEL_BULK_DOWNLOAD: AtomicBool = AtomicBool::new(false);

pub(crate) fn is_cancelled(cancel_flag: Option<&AtomicBool>) -> bool {
    cancel_flag.is_some_and(|flag| flag.load(Ordering::SeqCst))
}

pub(crate) fn is_negative_cache_fresh(
    last_checked_at: i64,
    last_attempt_at: i64,
    now_secs: i64,
) -> bool {
    let checked = if last_checked_at > 0 {
        last_checked_at
    } else {
        last_attempt_at
    };
    checked > 0 && now_secs.saturating_sub(checked) < NEGATIVE_CACHE_TTL_SECS
}

/// Immediately signals all running bulk lyrics download worker threads to stop.
pub(crate) fn cancel_bulk_lyrics_download() {
    CANCEL_BULK_DOWNLOAD.store(true, Ordering::SeqCst);
}

pub(crate) fn cancel_bulk_download() {
    cancel_bulk_lyrics_download();
}

pub(crate) fn now_ts() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64
}

pub(crate) fn read_sidecar_lyrics(track_path: &Path, track_id: i64) -> Option<LyricsResult> {
    for ext in ["lrc", "txt"] {
        let candidate_path = track_path.with_extension(ext);
        if let Ok(meta) = fs::symlink_metadata(&candidate_path) {
            if meta.file_type().is_file() && meta.len() <= MAX_LRC_BYTES as u64 {
                if let Ok(text) = fs::read_to_string(&candidate_path) {
                    if let Some(res) = build_lyrics_result_from_text(track_id, &text, "sidecar") {
                        return Some(res);
                    }
                }
            }
        }
    }
    None
}

pub(crate) fn read_embedded_lyrics(track_path: &str, track_id: i64) -> Option<LyricsResult> {
    let probe = Probe::open(track_path).ok()?;
    let file = probe.read().ok()?;
    let tag = file.primary_tag().or_else(|| file.first_tag())?;
    let text = tag.get_string(ItemKey::Lyrics)?;
    build_lyrics_result_from_text(track_id, text, "embedded")
}

pub(crate) fn get_lyrics_internal(
    db_path: String,
    track_id: i64,
    allow_network: bool,
    force_refresh: bool,
    cancel_flag: Option<&AtomicBool>,
) -> Result<Option<LyricsResult>, String> {
    let conn = get_connection(&db_path)?;

    let track_sql = format!("{} WHERE t.id = ?1", crate::api::library::TRACK_SELECT);
    let track: Track = conn
        .query_row(&track_sql, [track_id], crate::api::library::map_track)
        .map_err(|e| e.to_string())?;

    // Read existing cached lyrics once so we can serve immediately (when !force_refresh),
    // enforce the 7-day negative-cache TTL on `not_found` rows, OR safely preserve
    // previously cached lyrics if a force-refresh encounters a transient failure.
    let mut negative_cache_fresh = false;
    let existing_cached: Option<LyricsResult> = {
        struct CachedLyricsRow {
            source: String,
            synced_lrc: Option<String>,
            plain: Option<String>,
            status: String,
            last_checked_at: i64,
            last_attempt_at: i64,
        }
        let cached: Option<CachedLyricsRow> = conn
            .query_row(
                "SELECT source, synced_lrc, plain, status, last_checked_at, last_attempt_at FROM lyrics WHERE track_id = ?1",
                [track_id],
                |r| {
                    Ok(CachedLyricsRow {
                        source: r.get(0)?,
                        synced_lrc: r.get(1)?,
                        plain: r.get(2)?,
                        status: r.get(3)?,
                        last_checked_at: r.get(4)?,
                        last_attempt_at: r.get(5)?,
                    })
                },
            )
            .optional()
            .map_err(|e| e.to_string())?;

        cached.and_then(|row| {
            let CachedLyricsRow {
                source,
                synced_lrc,
                plain,
                status,
                last_checked_at,
                last_attempt_at,
            } = row;
            if status == "instrumental" {
                return Some(LyricsResult {
                    track_id,
                    lines: Vec::new(),
                    plain_text: None,
                    is_synced: false,
                    is_instrumental: true,
                    source,
                });
            }
            if status == "not_found" {
                negative_cache_fresh =
                    is_negative_cache_fresh(last_checked_at, last_attempt_at, now_ts());
                return None;
            }
            if status != "found" {
                return None;
            }
            if let Some(lrc) = synced_lrc {
                let lines = parse_lrc(&lrc);
                if !lines.is_empty() {
                    return Some(LyricsResult {
                        track_id,
                        lines,
                        plain_text: plain,
                        is_synced: true,
                        is_instrumental: false,
                        source,
                    });
                }
            }
            if let Some(plain_text) = plain {
                if !plain_text.trim().is_empty() {
                    return Some(LyricsResult {
                        track_id,
                        lines: Vec::new(),
                        plain_text: Some(plain_text),
                        is_synced: false,
                        is_instrumental: false,
                        source,
                    });
                }
            }
            None
        })
    };

    // Stage 0a: Local SQLite cache (zero-latency, preserves manual picks & instrumental flags)
    if !force_refresh {
        if let Some(cached_res) = existing_cached {
            return Ok(Some(cached_res));
        }
    }

    // Stage 0b: Sidecar .lrc / .txt & embedded audio tags (skip if force-refreshing from network)
    if !force_refresh {
        let track_path = Path::new(&track.path);
        if let Some(res) = read_sidecar_lyrics(track_path, track_id) {
            return Ok(Some(res));
        }

        if let Some(res) = read_embedded_lyrics(&track.path, track_id) {
            return Ok(Some(res));
        }
    }

    if !allow_network
        || is_cancelled(cancel_flag)
        || crate::api::simple::require_online_consent().is_err()
    {
        return Ok(existing_cached);
    }

    // Stage 0d: 7-day negative-cache TTL skips automatic re-fetching on `not_found` rows.
    // Manual Retry (`force_refresh: true`) and manual Search always bypass TTL.
    if !force_refresh && negative_cache_fresh {
        return Ok(None);
    }

    // Stages 1-2: Fast-path LRCLIB exact -> Parallel JSON synced race (LRCLIB, KuGou, NetEase, QQ Music, Musixmatch)
    log::debug!(
        "[Lyrics] Running fast JSON synced-first cascade for track #{}",
        track.id
    );
    let fetched = fetch_synced_provider_lyrics(&track, cancel_flag)?;
    if is_cancelled(cancel_flag) && fetched.is_none() {
        return Ok(existing_cached);
    }
    let now = now_ts();

    if let Some(best) = fetched {
        if best.is_instrumental {
            // Never overwrite existing verified synced lyrics with an instrumental flag
            if let Some(prev) = existing_cached.as_ref() {
                if prev.is_synced {
                    return Ok(existing_cached);
                }
            }
            conn.execute(
                "INSERT INTO lyrics(track_id, source, synced_lrc, plain, status, fetched_at, last_attempt_at, last_checked_at)
                 VALUES(?1, ?2, NULL, NULL, 'instrumental', ?3, ?3, ?3)
                 ON CONFLICT(track_id) DO UPDATE SET
                     source=excluded.source, synced_lrc=NULL, plain=NULL,
                     status='instrumental', fetched_at=excluded.fetched_at,
                     last_attempt_at=excluded.last_attempt_at, last_checked_at=excluded.last_checked_at",
                params![track_id, best.source, now],
            )
            .map_err(|e| e.to_string())?;

            return Ok(Some(LyricsResult {
                track_id,
                lines: Vec::new(),
                plain_text: None,
                is_synced: false,
                is_instrumental: true,
                source: best.source,
            }));
        }

        // Never downgrade previously cached synced lyrics to plain text on a refresh.
        if !best.is_synced {
            if let Some(prev) = existing_cached.as_ref() {
                if prev.is_synced {
                    return Ok(existing_cached);
                }
            }
        }

        let synced_val = best.synced_lrc.as_deref();
        let plain_val = best.plain_lyrics.as_deref();

        conn.execute(
            "INSERT INTO lyrics(track_id, source, synced_lrc, plain, status, fetched_at, last_attempt_at, last_checked_at)
             VALUES(?1, ?2, ?3, ?4, 'found', ?5, ?5, ?5)
             ON CONFLICT(track_id) DO UPDATE SET
                 source=excluded.source, synced_lrc=excluded.synced_lrc, plain=excluded.plain,
                 status='found', fetched_at=excluded.fetched_at,
                 last_attempt_at=excluded.last_attempt_at, last_checked_at=excluded.last_checked_at",
            params![track_id, best.source, synced_val, plain_val, now],
        )
        .map_err(|e| e.to_string())?;

        let lines = best
            .synced_lrc
            .as_deref()
            .map(parse_lrc)
            .unwrap_or_default();
        let is_synced = !lines.is_empty();

        Ok(Some(LyricsResult {
            track_id,
            lines,
            plain_text: best.plain_lyrics,
            is_synced,
            is_instrumental: false,
            source: best.source,
        }))
    } else if let Some(prev) = existing_cached
        .as_ref()
        .filter(|p| !force_refresh || !p.is_instrumental || p.source == "manual_instrumental")
    {
        // Preserve already-cached lyrics (or manual instrumental) if force-refresh finds nothing.
        let _ = conn.execute(
            "UPDATE lyrics SET last_attempt_at = ?1, last_checked_at = ?1 WHERE track_id = ?2",
            params![now, track_id],
        );
        let _ = prev;
        Ok(existing_cached)
    } else if is_title_explicit_instrumental(&track.title) {
        conn.execute(
            "INSERT INTO lyrics(track_id, source, synced_lrc, plain, status, fetched_at, last_attempt_at, last_checked_at)
             VALUES(?1, 'heuristic', NULL, NULL, 'instrumental', ?2, ?2, ?2)
             ON CONFLICT(track_id) DO UPDATE SET
                 source='heuristic', synced_lrc=NULL, plain=NULL,
                 status='instrumental', fetched_at=excluded.fetched_at,
                 last_attempt_at=excluded.last_attempt_at, last_checked_at=excluded.last_checked_at",
            params![track_id, now],
        )
        .map_err(|e| e.to_string())?;

        Ok(Some(LyricsResult {
            track_id,
            lines: Vec::new(),
            plain_text: None,
            is_synced: false,
            is_instrumental: true,
            source: "heuristic".to_string(),
        }))
    } else {
        conn.execute(
            "INSERT INTO lyrics(track_id, source, synced_lrc, plain, status, fetched_at, last_attempt_at, last_checked_at)
             VALUES(?1, 'cascade', NULL, NULL, 'not_found', ?2, ?2, ?2)
             ON CONFLICT(track_id) DO UPDATE SET
                 source='cascade', synced_lrc=NULL, plain=NULL,
                 status='not_found', last_attempt_at=excluded.last_attempt_at, last_checked_at=excluded.last_checked_at",
            params![track_id, now],
        )
        .map_err(|e| e.to_string())?;

        Ok(None)
    }
}

/// Permanently marks [track_id] as an instrumental track (`source = 'manual_instrumental'`),
/// which is preserved across automatic lyrics cache clears just like custom lyrics.
pub(crate) fn mark_track_instrumental(db_path: String, track_id: i64) -> Result<(), String> {
    let conn = get_connection(&db_path)?;
    let now = now_ts();
    conn.execute(
        "INSERT INTO lyrics(track_id, source, synced_lrc, plain, status, fetched_at, last_attempt_at, last_checked_at)
         VALUES(?1, 'manual_instrumental', NULL, NULL, 'instrumental', ?2, ?2, ?2)
         ON CONFLICT(track_id) DO UPDATE SET
             source='manual_instrumental', synced_lrc=NULL, plain=NULL,
             status='instrumental', fetched_at=excluded.fetched_at,
             last_attempt_at=excluded.last_attempt_at, last_checked_at=excluded.last_checked_at",
        params![track_id, now],
    )
    .map_err(|e| e.to_string())?;
    Ok(())
}

/// Persists user-selected or manually pasted lyrics into SQLite for [track_id].
pub(crate) fn save_custom_lyrics(
    db_path: String,
    track_id: i64,
    synced_lrc: Option<String>,
    plain_lyrics: Option<String>,
    source: String,
) -> Result<(), String> {
    let clean_synced = synced_lrc
        .map(|s| s.strip_prefix('\u{FEFF}').unwrap_or(&s).trim().to_string())
        .filter(|s| !s.is_empty());
    let clean_plain = plain_lyrics
        .map(|s| s.strip_prefix('\u{FEFF}').unwrap_or(&s).trim().to_string())
        .filter(|s| !s.is_empty());

    if clean_synced.is_none() && clean_plain.is_none() {
        return Err("Lyrics content cannot be empty".to_string());
    }
    if clean_synced
        .as_ref()
        .is_some_and(|s| s.len() > MAX_LRC_BYTES)
        || clean_plain
            .as_ref()
            .is_some_and(|s| s.len() > MAX_LRC_BYTES)
    {
        return Err("Lyrics content exceeds maximum allowed size".to_string());
    }

    let safe_source: String = source
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == '_' || *c == '-' || *c == ':')
        .take(32)
        .collect();
    let final_source = if safe_source.is_empty() {
        "manual".to_string()
    } else {
        safe_source
    };

    let conn = get_connection(&db_path)?;
    let now = now_ts();
    conn.execute(
        "INSERT INTO lyrics(track_id, source, synced_lrc, plain, status, fetched_at, last_attempt_at, last_checked_at)
         VALUES(?1, ?2, ?3, ?4, 'found', ?5, ?5, ?5)
         ON CONFLICT(track_id) DO UPDATE SET
             source=excluded.source, synced_lrc=excluded.synced_lrc, plain=excluded.plain,
             status='found', fetched_at=excluded.fetched_at,
             last_attempt_at=excluded.last_attempt_at, last_checked_at=excluded.last_checked_at",
        params![
            track_id,
            final_source,
            clean_synced.as_deref(),
            clean_plain.as_deref(),
            now
        ],
    )
    .map_err(|e| e.to_string())?;

    Ok(())
}

pub(crate) fn get_lyrics_coverage(db_path: String) -> Result<LyricsCoverageStats, String> {
    let conn = get_connection(&db_path)?;
    let total_tracks: u32 = conn
        .query_row(
            "SELECT COUNT(*) FROM tracks WHERE unreadable = 0 AND unavailable = 0",
            [],
            |r| r.get(0),
        )
        .map_err(|e| e.to_string())?;

    let synced_count: u32 = conn
        .query_row(
            "SELECT COUNT(*) FROM lyrics l JOIN tracks t ON t.id = l.track_id
             WHERE t.unreadable = 0 AND t.unavailable = 0 AND l.status = 'found' AND l.synced_lrc IS NOT NULL",
            [],
            |r| r.get(0),
        )
        .unwrap_or(0);

    let plain_count: u32 = conn
        .query_row(
            "SELECT COUNT(*) FROM lyrics l JOIN tracks t ON t.id = l.track_id
             WHERE t.unreadable = 0 AND t.unavailable = 0 AND l.status = 'found'
               AND l.synced_lrc IS NULL AND l.plain IS NOT NULL",
            [],
            |r| r.get(0),
        )
        .unwrap_or(0);

    let instrumental_count: u32 = conn
        .query_row(
            "SELECT COUNT(*) FROM lyrics l JOIN tracks t ON t.id = l.track_id
             WHERE t.unreadable = 0 AND t.unavailable = 0 AND l.status = 'instrumental'",
            [],
            |r| r.get(0),
        )
        .unwrap_or(0);

    let not_found_count: u32 = conn
        .query_row(
            "SELECT COUNT(*) FROM lyrics l JOIN tracks t ON t.id = l.track_id
             WHERE t.unreadable = 0 AND t.unavailable = 0 AND l.status = 'not_found'",
            [],
            |r| r.get(0),
        )
        .unwrap_or(0);

    Ok(LyricsCoverageStats {
        total_tracks,
        synced_count,
        plain_count,
        instrumental_count,
        not_found_count,
    })
}

pub(crate) fn bulk_download_lyrics(
    db_path: String,
    sink: StreamSink<String>,
) -> Result<(), String> {
    super::bulk::download(&db_path, sink)
}

pub(crate) fn clear_all_lyrics(db_path: String) -> Result<(), String> {
    let conn = get_connection(&db_path)?;
    conn.execute("DELETE FROM lyrics", [])
        .map_err(|e| e.to_string())?;
    Ok(())
}

/// Deletes auto-fetched cached lyrics (including `not_found` entries) while
/// preserving user-saved custom/manual lyrics and manually marked instrumental tracks.
/// Returns the count cleared.
pub(crate) fn clear_auto_lyrics_cache(db_path: String) -> Result<u32, String> {
    let conn = get_connection(&db_path)?;
    let deleted = conn
        .execute(
            "DELETE FROM lyrics
             WHERE LOWER(source) NOT IN ('custom', 'manual', 'manual_instrumental')
               AND LOWER(source) NOT LIKE 'custom:%'
               AND LOWER(source) NOT LIKE 'manual:%'",
            [],
        )
        .map_err(|e| e.to_string())?;
    Ok(deleted as u32)
}
