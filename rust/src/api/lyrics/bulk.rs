use super::bulk_http::{self, BulkHttp};
use super::cache::{
    now_ts, read_embedded_lyrics, read_sidecar_lyrics, CANCEL_BULK_DOWNLOAD,
    NEGATIVE_CACHE_TTL_SECS,
};
use super::normalize::{
    build_fallback_search_queries, decompose_query_parts, is_title_explicit_instrumental,
    ScoredCandidate,
};
use super::providers::fetch_synced_provider_lyrics;
use super::BulkDownloadProgress;
use crate::api::library::{get_connection, map_track, Track, TRACK_SELECT};
use crate::api::simple::require_online_consent;
use crate::frb_generated::StreamSink;
use rusqlite::params;
use serde::Serialize;
use std::collections::HashMap;
use std::path::Path;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{mpsc, Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

const WORKERS: usize = 4;
const BATCH_SIZE: usize = 25;
const WRITE_INTERVAL: Duration = Duration::from_millis(500);
const PROGRESS_INTERVAL: Duration = Duration::from_millis(200);
const PROTECTED: &str = "status IN ('found','instrumental') OR synced_lrc IS NOT NULL
    OR LOWER(source) IN ('custom','manual','manual_instrumental','embedded','sidecar')
    OR LOWER(source) LIKE 'manual:%'";

static RUNNING: Mutex<bool> = Mutex::new(false);
static HTTP: OnceLock<BulkHttp> = OnceLock::new();

struct Job;

impl Job {
    fn start() -> Result<Self, String> {
        let mut running = RUNNING.lock().unwrap();
        if *running {
            return Err("Bulk lyrics job already running".to_owned());
        }
        CANCEL_BULK_DOWNLOAD.store(false, Ordering::SeqCst);
        *running = true;
        Ok(Self)
    }
}

impl Drop for Job {
    fn drop(&mut self) {
        *RUNNING.lock().unwrap() = false;
    }
}

#[derive(Serialize)]
pub(super) struct Progress {
    #[serde(flatten)]
    pub(super) counts: BulkDownloadProgress,
    pub(super) skipped: u32,
    pub(super) failed: u32,
    pub(super) cancelled: bool,
    pub(super) error: bool,
}

pub(super) enum Outcome {
    Found(ScoredCandidate),
    Miss,
    Instrumental,
    Failed,
}

pub(super) fn download(db_path: &str, sink: StreamSink<String>) -> Result<(), String> {
    let http = HTTP.get_or_init(BulkHttp::new);
    run(
        db_path,
        || require_online_consent().is_ok(),
        |track| {
            bulk_http::install(http);
            let result = fetch_synced_provider_lyrics(track, Some(&CANCEL_BULK_DOWNLOAD));
            let transient = bulk_http::take_transient();
            match result {
                Ok(Some(candidate)) => Outcome::Found(candidate),
                Ok(None) if transient => Outcome::Failed,
                Ok(None) => Outcome::Miss,
                Err(_) => Outcome::Failed,
            }
        },
        |progress| {
            if let Ok(json) = serde_json::to_string(progress) {
                let _ = sink.add(json);
            }
        },
    )
    .map(|_| ())
}

pub(super) fn run(
    db_path: &str,
    consent: impl Fn() -> bool + Sync,
    fetch: impl Fn(&Track) -> Outcome + Sync,
    emit: impl Fn(&Progress),
) -> Result<usize, String> {
    let _job = Job::start()?;
    let mut progress = Progress {
        counts: BulkDownloadProgress {
            total: 0,
            processed: 0,
            success_synced: 0,
            success_plain: 0,
            instrumental_count: 0,
            not_found: 0,
            finished: false,
        },
        skipped: 0,
        failed: 0,
        cancelled: false,
        error: false,
    };
    let stopped = || CANCEL_BULK_DOWNLOAD.load(Ordering::SeqCst) || !consent();
    emit(&progress);
    let result = if stopped() {
        Ok(0)
    } else {
        process(db_path, &stopped, &fetch, &emit, &mut progress)
    };
    progress.counts.finished = true;
    progress.cancelled = stopped();
    progress.error = result.is_err();
    // Release before publishing the terminal event so its consumer can restart.
    drop(_job);
    emit(&progress);
    result
}

fn has_local(track: &Track) -> bool {
    read_sidecar_lyrics(Path::new(&track.path), track.id).is_some()
        || read_embedded_lyrics(&track.path, track.id).is_some()
}

fn process(
    db_path: &str,
    stopped: &(impl Fn() -> bool + Sync),
    fetch: &(impl Fn(&Track) -> Outcome + Sync),
    emit: &impl Fn(&Progress),
    progress: &mut Progress,
) -> Result<usize, String> {
    let tracks = {
        let conn = get_connection(db_path)?;
        let mut stmt = conn
            .prepare(&format!(
                "{TRACK_SELECT} WHERE t.unreadable=0 AND t.unavailable=0 AND NOT EXISTS (
                SELECT 1 FROM lyrics WHERE track_id=t.id AND (
                    ({PROTECTED}) OR (status='not_found' AND
                        COALESCE(NULLIF(last_checked_at,0),last_attempt_at) >= ?1)))
            ORDER BY t.id"
            ))
            .map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map(
                [now_ts().saturating_sub(NEGATIVE_CACHE_TTL_SECS)],
                map_track,
            )
            .map_err(|e| e.to_string())?;
        rows.collect::<Result<Vec<_>, _>>()
            .map_err(|e| e.to_string())?
    };
    progress.counts.total = tracks.len() as u32;
    let mut keys = HashMap::new();
    let mut groups: Vec<Vec<Track>> = Vec::new();
    for track in tracks {
        if stopped() {
            break;
        }
        if has_local(&track) {
            progress.skipped += 1;
            progress.counts.processed += 1;
            continue;
        }
        let duration = track.duration_ms.unwrap_or(0);
        let query = decompose_query_parts(
            &track.title,
            track.artist.as_deref().unwrap_or(""),
            track.album.as_deref().unwrap_or(""),
            &track.path,
            duration,
        );
        let fallbacks: Vec<_> = build_fallback_search_queries(
            &track.title,
            track.artist.as_deref().unwrap_or(""),
            &query.clean_artist,
            &query.clean_title,
        )
        .into_iter()
        .map(|(artist, title)| {
            let fallback = decompose_query_parts(
                &title,
                &artist,
                track.album.as_deref().unwrap_or(""),
                &track.path,
                duration,
            );
            (fallback.raw_title, fallback.raw_artist)
        })
        .collect();
        let key = (
            query.raw_title,
            query.raw_artist,
            query.album,
            duration,
            fallbacks,
            is_title_explicit_instrumental(&track.title),
        );
        let index = *keys.entry(key).or_insert(groups.len());
        if index == groups.len() {
            groups.push(Vec::new());
        }
        groups[index].push(track);
    }
    let next = AtomicUsize::new(0);
    let (tx, rx) = mpsc::sync_channel(WORKERS);
    let mut writes = 0;
    std::thread::scope(|scope| {
        for _ in 0..WORKERS.min(groups.len()) {
            let (tx, next, groups) = (tx.clone(), &next, &groups);
            scope.spawn(move || {
                while !stopped() {
                    let index = next.fetch_add(1, Ordering::Relaxed);
                    let Some(group) = groups.get(index) else {
                        break;
                    };
                    let track = &group[0];
                    let mut outcome = fetch(track);
                    if stopped() {
                        break;
                    }
                    if matches!(outcome, Outcome::Miss)
                        && is_title_explicit_instrumental(&track.title)
                    {
                        outcome = Outcome::Instrumental;
                    }
                    if tx.send((index, outcome)).is_err() {
                        break;
                    }
                }
            });
        }
        drop(tx);
        let rx = rx;
        let mut pending = Vec::with_capacity(BATCH_SIZE);
        let mut last_emit = Instant::now();
        let mut batch_started = Instant::now();
        loop {
            let timeout = if pending.is_empty() {
                WRITE_INTERVAL
            } else {
                WRITE_INTERVAL.saturating_sub(batch_started.elapsed())
            };
            match rx.recv_timeout(timeout) {
                Ok((index, outcome)) => {
                    let shared = Arc::new(outcome);
                    for track in &groups[index] {
                        if pending.is_empty() {
                            batch_started = Instant::now();
                        }
                        pending.push((track, shared.clone()));
                        if pending.len() >= BATCH_SIZE {
                            writes += persist(db_path, progress, std::mem::take(&mut pending))?;
                        }
                    }
                }
                Err(mpsc::RecvTimeoutError::Timeout) => {}
                Err(mpsc::RecvTimeoutError::Disconnected) => break,
            }
            if !pending.is_empty() && batch_started.elapsed() >= WRITE_INTERVAL {
                writes += persist(db_path, progress, std::mem::take(&mut pending))?;
            }
            if last_emit.elapsed() >= PROGRESS_INTERVAL {
                emit(progress);
                last_emit = Instant::now();
            }
        }
        writes += persist(db_path, progress, pending)?;
        Ok(writes)
    })
}

fn persist(
    db_path: &str,
    progress: &mut Progress,
    pending: Vec<(&Track, Arc<Outcome>)>,
) -> Result<usize, String> {
    let pending: Vec<_> = pending
        .into_iter()
        .filter(|(track, outcome)| {
            if matches!(outcome.as_ref(), Outcome::Failed) {
                progress.failed += 1;
            } else if has_local(track) {
                progress.skipped += 1;
            } else {
                return true;
            }
            progress.counts.processed += 1;
            false
        })
        .collect();
    if pending.is_empty() {
        return Ok(0);
    }
    let mut conn = get_connection(db_path)?;
    let transaction = conn.transaction().map_err(|e| e.to_string())?;
    let now = now_ts();
    let mut saved = Vec::with_capacity(pending.len());
    {
        let mut statement = transaction.prepare(&format!(
            "INSERT INTO lyrics(track_id,source,synced_lrc,plain,status,fetched_at,last_attempt_at,last_checked_at)
             SELECT ?1,?2,?3,?4,?5,?6,?6,?6 FROM tracks WHERE id=?1 AND unreadable=0 AND unavailable=0
                AND path=?8 AND file_modified=?9 AND title=?10 AND artist IS ?11
                AND album IS ?12 AND duration_ms IS ?13
             ON CONFLICT(track_id) DO UPDATE SET
                source=excluded.source,synced_lrc=excluded.synced_lrc,plain=excluded.plain,
                status=excluded.status,fetched_at=excluded.fetched_at,
                last_attempt_at=excluded.last_attempt_at,last_checked_at=excluded.last_checked_at
             WHERE NOT ({PROTECTED}) AND NOT (
                lyrics.status='not_found' AND COALESCE(NULLIF(last_checked_at,0),last_attempt_at)>=?7)"
        )).map_err(|e| e.to_string())?;
        for (track, outcome) in &pending {
            let (source, synced, plain, status) = match outcome.as_ref() {
                Outcome::Found(found) if found.is_instrumental => {
                    (found.source.as_str(), None, None, "instrumental")
                }
                Outcome::Found(found) => (
                    found.source.as_str(),
                    found.synced_lrc.as_deref(),
                    found.plain_lyrics.as_deref(),
                    "found",
                ),
                Outcome::Instrumental => ("heuristic", None, None, "instrumental"),
                Outcome::Miss => ("cascade", None, None, "not_found"),
                Outcome::Failed => {
                    unreachable!("failed outcomes are filtered before the transaction")
                }
            };
            let written = statement
                .execute(params![
                    track.id,
                    source,
                    synced,
                    plain,
                    status,
                    now,
                    now.saturating_sub(NEGATIVE_CACHE_TTL_SECS),
                    track.path,
                    track.file_modified,
                    track.title,
                    track.artist,
                    track.album,
                    track.duration_ms,
                ])
                .map_err(|e| e.to_string())?;
            saved.push((written, status, synced.is_some()));
        }
    }
    transaction.commit().map_err(|e| e.to_string())?;
    for (written, status, synced) in saved {
        match (written, status, synced) {
            (0, _, _) => progress.skipped += 1,
            (_, "not_found", _) => progress.counts.not_found += 1,
            (_, "instrumental", _) => progress.counts.instrumental_count += 1,
            (_, _, true) => progress.counts.success_synced += 1,
            _ => progress.counts.success_plain += 1,
        }
        progress.counts.processed += 1;
    }
    Ok(1)
}
