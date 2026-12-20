use super::*;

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
pub(super) fn deduplicate_tracks(tracks: Vec<Track>) -> Vec<Track> {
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
