use super::*;

use super::metadata::*;

pub(super) const SCAN_CHUNK_SIZE: usize = 500;

#[flutter_rust_bridge::frb(ignore)]
#[derive(Debug, Default, Clone, Copy)]
pub(super) struct IncrementalScanStats {
    pub(super) total: u32,
    #[cfg_attr(not(test), allow(dead_code))]
    pub(super) indexed: u32,
    #[cfg_attr(not(test), allow(dead_code))]
    pub(super) skipped: u32,
    #[allow(dead_code)]
    pub(super) unreadable: u32,
}

pub(super) fn run_incremental_scan<F>(
    conn: &Connection,
    covers_dir: &Path,
    paths: Vec<MediaPath>,
    volumes: &[ScanVolume],
    on_progress: F,
) -> Result<IncrementalScanStats, String>
where
    F: FnMut(ScanProgress) -> Result<(), String> + Send,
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

pub(super) fn run_scan<F, P>(
    conn: &Connection,
    covers_dir: &Path,
    paths: Vec<MediaPath>,
    volumes: &[ScanVolume],
    on_progress: F,
    parse: P,
    metadata: impl Fn(&Path) -> io::Result<fs::Metadata>,
) -> Result<IncrementalScanStats, String>
where
    F: FnMut(ScanProgress) -> Result<(), String> + Send,
    P: Fn(&Path, i64, i64, &Path, Option<&CoverScanCache>) -> Option<ParsedTrack> + Sync,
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
    let progress_cb = Mutex::new((0u32, on_progress, None));
    let check_delivery = || {
        let guard = progress_cb
            .lock()
            .map_err(|_| "Scan progress lock poisoned")?;
        match &guard.2 {
            Some(error) => Err(String::clone(error)),
            None => Ok(()),
        }
    };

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
            let (ref mut max_emitted, ref mut cb, ref mut error) = *guard;
            if error.is_some() {
                return;
            }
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

            *error = cb(ScanProgress {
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
            })
            .err();
        }
    };

    // Emit initial snapshot immediately so UI never stays stuck at "0 / 0".
    if total > 0 {
        emit_progress(true, "", false);
        check_delivery()?;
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
        check_delivery()?;
    }

    // 3. Parse only new or modified files in parallel using a bounded thread pool (2..=4 threads),
    //    streaming live progress updates via AtomicUsize every ~85ms.
    let parse_timing = (option_env!("LIRVELO_SCAN_TIMING") == Some("1")).then(Instant::now);
    let parse_results = if to_parse.is_empty() {
        Vec::new()
    } else {
        let cover_cache = CoverScanCache::new(preload_cover_cache(covers_dir));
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
                        local.push((idx, parsed.ok_or(p_str.as_str())));
                    }
                    if let Ok(mut guard) = results_ref.lock() {
                        guard.extend(local);
                    }
                });
            }
        });
        let mut results = results
            .into_inner()
            .map_err(|_| "Scan results lock poisoned")?;
        // Preserve provider order regardless of worker completion order.
        results.sort_unstable_by_key(|(idx, _)| *idx);
        results
    };
    let parsed_tracks: Vec<_> = parse_results
        .into_iter()
        .filter_map(|(_, result)| match result {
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
    // A dropped progress stream must never authorize missing-track reconciliation.
    check_delivery()?;
    let mut committed_indexed: u32 = 0;
    let ts = now();

    // MediaPath does not carry a volume or MediaStore ID. Persist content
    // identity independently of editable tags and filename-derived titles.
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS scan_fingerprints(
        track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
        digest BLOB NOT NULL)",
    )
    .map_err(|e| e.to_string())?;
    let mut old = HashMap::new();
    let mut legacy = HashMap::new();
    let mut known = HashSet::new();
    let mut backfill = Vec::new();
    {
        let mut stmt = conn
            .prepare(
                "SELECT t.id,t.path,f.digest,t.file_size,t.duration_ms,t.title,t.artist,t.album
             FROM tracks t LEFT JOIN scan_fingerprints f ON t.id=f.track_id",
            )
            .map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map([], |r| {
                let key = (
                    r.get::<_, i64>(3)?,
                    r.get::<_, Option<i64>>(4)?,
                    r.get::<_, String>(5)?,
                    r.get::<_, Option<String>>(6)?,
                    r.get::<_, Option<String>>(7)?,
                );
                Ok((
                    r.get::<_, i64>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, Option<Vec<u8>>>(2)?,
                    key,
                ))
            })
            .map_err(|e| e.to_string())?;
        for row in rows {
            let (id, path, digest, key) = row.map_err(|e| e.to_string())?;
            let candidate = Some((id, path.clone()));
            if digest.is_none() && seen.contains(&path) && existing_map.contains_key(&path) {
                backfill.push((id, path.clone()));
            }
            let fallback = if let Some(hash) = digest {
                old.entry(hash)
                    .and_modify(|v| *v = None)
                    .or_insert(candidate);
                None
            } else {
                candidate
            };
            legacy
                .entry(key)
                .and_modify(|v| *v = None)
                .or_insert(fallback);
            known.insert(path);
        }
    }
    let mut counts = HashMap::new();
    let mut metadata_counts = HashMap::new();
    let mut hashes = HashMap::new();
    let key = |t: &ParsedTrack| {
        (
            t.file_size,
            t.duration_ms,
            t.title.clone(),
            t.artist.clone(),
            t.album.clone(),
        )
    };
    for track in &parsed_tracks {
        check_delivery()?;
        *metadata_counts.entry(key(track)).or_insert(0usize) += 1;
        if let Some(hash) = fingerprint(&track.path) {
            *counts.entry(hash.clone()).or_insert(0usize) += 1;
            hashes.insert(&track.path, hash);
        }
    }
    for batch in backfill.chunks(SCAN_CHUNK_SIZE) {
        let mut updates = Vec::new();
        for (id, path) in batch {
            check_delivery()?;
            if hashes.contains_key(path) || failed.contains(path) {
                continue;
            }
            if let Some(hash) = fingerprint(path) {
                // A surviving copy rules out transferring a missing row.
                old.insert(hash.clone(), None);
                updates.push((id, hash));
            }
        }
        let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
        for (id, hash) in updates {
            tx.execute(
                "INSERT OR IGNORE INTO scan_fingerprints VALUES(?1,?2)",
                rusqlite::params![id, hash],
            )
            .map_err(|e| e.to_string())?;
        }
        tx.commit().map_err(|e| e.to_string())?;
    }
    let mut moves = HashMap::new();
    for track in &parsed_tracks {
        if known.contains(&track.path) {
            continue;
        }
        let Some(hash) = hashes.get(&track.path) else {
            continue;
        };
        if counts[hash] != 1 {
            continue;
        }
        let identity = key(track);
        let candidate = old.get(hash).or_else(|| {
            if track.file_size > 0
                && track.duration_ms.is_some_and(|ms| ms > 0)
                && track.artist.is_some()
                && metadata_counts[&identity] == 1
            {
                legacy.get(&identity)
            } else {
                None
            }
        });
        let Some(Some((id, path))) = candidate else {
            continue;
        };
        if !seen.contains(path)
            && !failed.contains(path)
            && completed_scope(path, volumes).is_some_and(Path::is_dir)
            && matches!(metadata(Path::new(path)), Err(e) if e.kind()==ErrorKind::NotFound)
        {
            moves.insert(&track.path, (*id, path));
        }
    }

    for chunk in parsed_tracks.chunks(SCAN_CHUNK_SIZE) {
        let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
        {
            let mut stmt = tx.prepare(UPSERT_TRACK_SQL).map_err(|e| e.to_string())?;
            for track in chunk {
                if let Some((id, previous)) = moves.get(&track.path) {
                    tx.execute("UPDATE tracks SET path=?1,file_modified=?2,unavailable=0 WHERE id=?3 AND path=?4",
                        rusqlite::params![track.path,track.file_modified,id,previous]).map_err(|e| e.to_string())?;
                }
                upsert_parsed_track(&tx, &mut stmt, track, ts)?;
                if let Some(hash) = hashes.get(&track.path) {
                    tx.execute("INSERT OR REPLACE INTO scan_fingerprints SELECT id,?2 FROM tracks WHERE path=?1",
                        rusqlite::params![track.path,hash]).map_err(|e| e.to_string())?;
                } else {
                    tx.execute("DELETE FROM scan_fingerprints WHERE track_id=(SELECT id FROM tracks WHERE path=?1)",[&track.path]).map_err(|e| e.to_string())?;
                }
            }
        }
        tx.commit().map_err(|e| e.to_string())?;
        committed_indexed += chunk.len() as u32;
        emit_progress(
            true,
            chunk.last().map(|t| t.path.as_str()).unwrap_or(""),
            false,
        );
        check_delivery()?;
    }

    let reconcile_timing = write_timing.map(|_| Instant::now());
    remove_missing_tracks_with_mount_check(
        conn,
        &seen,
        &failed,
        volumes,
        Path::is_dir,
        metadata,
        || {
            emit_progress(true, "", false);
            check_delivery()
        },
    )?;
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

pub(super) fn removable_storage_volume_root(track_path: &str) -> Option<String> {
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

fn completed_scope<'a>(path: &str, volumes: &'a [ScanVolume]) -> Option<&'a Path> {
    let track_path = Path::new(path);
    let removable_root = removable_storage_volume_root(path);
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
    matching
        .next()
        .filter(|volume| volume.completed && matching.all(|other| other.completed))
        .map(|volume| Path::new(&volume.scope))
}

pub(super) fn remove_missing_tracks_with_mount_check(
    conn: &Connection,
    seen: &HashSet<String>,
    failed: &HashSet<String>,
    volumes: &[ScanVolume],
    is_mount_present: impl Fn(&Path) -> bool,
    metadata: impl Fn(&Path) -> io::Result<fs::Metadata>,
    before_commit: impl FnOnce() -> Result<(), String>,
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
        return before_commit();
    }

    let mut confirmed_count = 0;
    for path in &missing {
        let confirmed_scope = completed_scope(path, volumes);
        let track_path = Path::new(path);
        // Keep the empty-snapshot guard even if the provider reports success.
        let confirmed_missing =
            !seen.is_empty() && !failed.contains(path) && confirmed_scope.is_some_and(|scope| {
                matches!(metadata(track_path), Err(error) if error.kind() == ErrorKind::NotFound)
                    && is_mount_present(scope)
            });
        if confirmed_missing {
            confirmed_count += 1;
        }
    }
    log::debug!(
        "Hiding {} tracks, {confirmed_count} confirmed missing",
        missing.len()
    );
    let unavailable_json = serde_json::to_string(&missing).map_err(|e| e.to_string())?;
    let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
    tx.execute(
        "UPDATE tracks SET unavailable = 1 WHERE unavailable = 0
         AND path IN (SELECT value FROM json_each(?1))",
        [unavailable_json],
    )
    .map_err(|e| e.to_string())?;
    before_commit()?;
    tx.commit().map_err(|e| e.to_string())?;
    Ok(())
}

fn fingerprint(path: &str) -> Option<Vec<u8>> {
    use sha2::{Digest, Sha256};
    use std::io::Read;
    let mut file = fs::File::open(path).ok()?;
    let mut digest = Sha256::new();
    let mut buffer = vec![0; 65536];
    loop {
        let n = file.read(&mut buffer).ok()?;
        if n == 0 {
            break;
        }
        digest.update(&buffer[..n]);
    }
    Some(digest.finalize().to_vec())
}
