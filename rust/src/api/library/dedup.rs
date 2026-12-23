use super::*;

#[flutter_rust_bridge::frb(ignore)]
pub(super) struct DedupMeta<'a> {
    pub(super) title: &'a str,
    pub(super) artist: Option<&'a str>,
    pub(super) duration_ms: Option<i64>,
    pub(super) format: Option<&'a str>,
    pub(super) file_size: Option<i64>,
    pub(super) bitrate: Option<i64>,
    pub(super) cover_path: Option<&'a str>,
    pub(super) path: &'a str,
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

fn is_lossless_meta(track: &DedupMeta<'_>) -> bool {
    if let Some(fmt) = track.format {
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
    Path::new(track.path)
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
fn is_better_duplicate_meta(candidate: &DedupMeta<'_>, existing: &DedupMeta<'_>) -> bool {
    let cand_lossless = is_lossless_meta(candidate);
    let exist_lossless = is_lossless_meta(existing);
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

    let cand_cover = candidate.cover_path.is_some_and(|s| !s.trim().is_empty());
    let exist_cover = existing.cover_path.is_some_and(|s| !s.trim().is_empty());
    if cand_cover != exist_cover {
        return cand_cover;
    }

    let cand_copy_marker = has_duplicate_copy_marker(candidate.path);
    let exist_copy_marker = has_duplicate_copy_marker(existing.path);
    if cand_copy_marker != exist_copy_marker {
        return !cand_copy_marker;
    }

    if candidate.path.len() != existing.path.len() {
        return candidate.path.len() < existing.path.len();
    }

    candidate.path < existing.path
}

#[flutter_rust_bridge::frb(ignore)]
pub(super) fn deduplicate_items<T>(
    tracks: Vec<T>,
    meta_of: impl Fn(&T) -> DedupMeta<'_>,
) -> Vec<T> {
    let mut kept: Vec<T> = Vec::with_capacity(tracks.len());
    let mut tagged_buckets: HashMap<(String, std::rc::Rc<str>), Vec<usize>> = HashMap::new();
    let mut artists: HashMap<String, Option<std::rc::Rc<str>>> = HashMap::new();
    let mut untagged_buckets: HashMap<(i64, i64), usize> = HashMap::new();

    for track in tracks {
        let replace_slot = {
            let meta = meta_of(&track);
            let norm_title = normalize_dedup_key(meta.title);
            let norm_artist = meta.artist.and_then(|artist| {
                if let Some(cached) = artists.get(artist) {
                    return cached.clone();
                }
                let normalized = normalize_dedup_key(artist);
                let key = (!is_unknown_artist_for_dedup(&normalized))
                    .then(|| std::rc::Rc::from(normalized));
                artists.insert(artist.to_owned(), key.clone());
                key
            });

            if let Some(norm_artist) = norm_artist.filter(|_| !norm_title.is_empty()) {
                let dur_ms = meta.duration_ms.unwrap_or(0);
                let slots = tagged_buckets.entry((norm_title, norm_artist)).or_default();
                let matched_slot = slots.iter().copied().find(|&idx| {
                    let existing_dur = meta_of(&kept[idx]).duration_ms.unwrap_or(0);
                    if dur_ms > 0 && existing_dur > 0 {
                        (dur_ms - existing_dur).abs() <= 2_000
                    } else {
                        dur_ms <= 0 && existing_dur <= 0
                    }
                });
                if let Some(slot_idx) = matched_slot {
                    let existing_meta = meta_of(&kept[slot_idx]);
                    if is_better_duplicate_meta(&meta, &existing_meta) {
                        Some(slot_idx)
                    } else {
                        continue;
                    }
                } else {
                    slots.push(kept.len());
                    None
                }
            } else {
                let size = meta.file_size.unwrap_or(0);
                let dur_ms = meta.duration_ms.unwrap_or(0);
                if size > 0 && dur_ms > 0 {
                    let key = (size, dur_ms / 1000);
                    if let Some(&slot_idx) = untagged_buckets.get(&key) {
                        let existing_meta = meta_of(&kept[slot_idx]);
                        if is_better_duplicate_meta(&meta, &existing_meta) {
                            Some(slot_idx)
                        } else {
                            continue;
                        }
                    } else {
                        untagged_buckets.insert(key, kept.len());
                        None
                    }
                } else {
                    None
                }
            }
        };
        if let Some(slot_idx) = replace_slot {
            kept[slot_idx] = track;
        } else {
            kept.push(track);
        }
    }

    kept
}

pub(super) fn deduplicate_tracks(tracks: Vec<Track>) -> Vec<Track> {
    deduplicate_items(tracks, |t| DedupMeta {
        title: &t.title,
        artist: t.artist.as_deref(),
        duration_ms: t.duration_ms,
        format: t.format.as_deref(),
        file_size: t.file_size,
        bitrate: t.bitrate,
        cover_path: t.cover_path.as_deref(),
        path: &t.path,
    })
}
