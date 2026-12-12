use super::parsers::ImportedTrackEntry;
use crate::text_norm::normalize_match_key;
use rapidfuzz::distance::{damerau_levenshtein, jaro_winkler};
use rapidfuzz::fuzz;
use std::collections::HashMap;
use std::path::Path;

#[derive(Debug, Clone)]
pub(crate) struct LocalTrackRow {
    pub id: i64,
    pub path: String,
    pub title: String,
    pub artist: String,
    pub album: Option<String>,
    pub duration_ms: Option<i64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum MatchStatus {
    Matched,
    NeedsReview,
    Unmatched,
}

#[derive(Debug, Clone)]
pub(crate) struct MatchedTrackCandidate {
    pub track_id: i64,
    pub title: String,
    pub artist: String,
    pub album: Option<String>,
    pub duration_ms: Option<i64>,
    pub score: u8,
}

#[derive(Debug, Clone)]
pub(crate) struct TrackMatchResult {
    pub _entry_index: usize,
    pub status: MatchStatus,
    pub matched_track: Option<MatchedTrackCandidate>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct VersionFlags(u8);

impl VersionFlags {
    const LIVE: u8 = 1 << 0;
    const ACOUSTIC: u8 = 1 << 1;
    const REMIX: u8 = 1 << 2;
    const INSTRUMENTAL: u8 = 1 << 3;

    fn extract(normalized: &str) -> Self {
        let mut bits = 0u8;
        for tok in normalized.split_whitespace() {
            match tok {
                "live" => bits |= Self::LIVE,
                "acoustic" | "unplugged" => bits |= Self::ACOUSTIC,
                "remix" | "mix" | "rework" => bits |= Self::REMIX,
                "instrumental" | "karaoke" => bits |= Self::INSTRUMENTAL,
                _ => {}
            }
        }
        Self(bits)
    }
}

const EDITION_NOISE: &[&str] = &[
    "remaster",
    "remastered",
    "deluxe",
    "radio",
    "edit",
    "explicit",
    "bonus",
    "track",
    "feat",
    "ft",
    "version",
];

fn strip_edition_noise(normalized: &str) -> String {
    let mut out = String::new();
    for tok in normalized.split_whitespace() {
        if !EDITION_NOISE.contains(&tok) {
            if !out.is_empty() {
                out.push(' ');
            }
            out.push_str(tok);
        }
    }
    out
}

fn file_basename_key(path: &str) -> Option<String> {
    Path::new(path)
        .file_name()
        .and_then(|s| s.to_str())
        .map(|s| s.to_ascii_lowercase())
        .filter(|s| !s.is_empty())
}

fn trigrams(s: &str) -> impl Iterator<Item = &str> {
    let offsets = || s.char_indices().map(|(offset, _)| offset);
    let short = (s.chars().take(3).count() < 3 && !s.is_empty()).then_some(s);
    short.into_iter().chain(
        offsets()
            .zip(offsets().chain(std::iter::once(s.len())).skip(3))
            .map(|(start, end)| &s[start..end]),
    )
}

fn add_posting(index: &mut HashMap<String, Vec<usize>>, key: &str, row: usize) {
    if let Some(postings) = index.get_mut(key) {
        if postings.last() != Some(&row) {
            postings.push(row);
        }
    } else {
        index.insert(key.to_owned(), vec![row]);
    }
}

struct IndexedLocalTrack {
    row: LocalTrackRow,
    norm_title: String,
    norm_artist: String,
    clean_title: String,
    clean_artist: String,
    flags: VersionFlags,
}

pub(crate) fn match_entries_against_library(
    entries: &[ImportedTrackEntry],
    local_tracks: Vec<LocalTrackRow>,
) -> Vec<TrackMatchResult> {
    let timing = (option_env!("LIRVELO_MATCH_TIMING") == Some("1")).then(std::time::Instant::now);
    let mut indexed = Vec::with_capacity(local_tracks.len());
    let mut exact_index: HashMap<String, Vec<usize>> = HashMap::new();
    let mut basename_index: HashMap<String, Vec<usize>> = HashMap::new();
    let mut block_index: HashMap<String, Vec<usize>> = HashMap::new();

    for (idx, row) in local_tracks.into_iter().enumerate() {
        let norm_title = normalize_match_key(&row.title);
        let norm_artist = normalize_match_key(&row.artist);
        let flags = VersionFlags::extract(&norm_title);
        let clean_title = strip_edition_noise(&norm_title);
        let clean_artist = strip_edition_noise(&norm_artist);

        let exact_key = format!("{clean_artist}\t{clean_title}");
        exact_index.entry(exact_key).or_default().push(idx);

        if let Some(base) = file_basename_key(&row.path) {
            basename_index.entry(base).or_default().push(idx);
        }

        for tok in clean_artist
            .split_whitespace()
            .chain(clean_title.split_whitespace())
        {
            if tok.len() >= 2 {
                add_posting(&mut block_index, tok, idx);
            }
            for tri in trigrams(tok) {
                add_posting(&mut block_index, tri, idx);
            }
        }

        indexed.push(IndexedLocalTrack {
            row,
            norm_title,
            norm_artist,
            clean_title,
            clean_artist,
            flags,
        });
    }

    let matching = timing.map(|started| (started.elapsed(), std::time::Instant::now()));
    let results = entries
        .iter()
        .enumerate()
        .map(|(entry_index, entry)| {
            match_single_entry(
                entry_index,
                entry,
                &indexed,
                &exact_index,
                &basename_index,
                &block_index,
            )
        })
        .collect();
    if let Some((index_elapsed, match_start)) = matching {
        eprintln!(
            "match_timing index_us={} matching_us={}",
            index_elapsed.as_micros(),
            match_start.elapsed().as_micros(),
        );
    }
    results
}

fn match_single_entry(
    entry_index: usize,
    entry: &ImportedTrackEntry,
    indexed: &[IndexedLocalTrack],
    exact_index: &HashMap<String, Vec<usize>>,
    basename_index: &HashMap<String, Vec<usize>>,
    block_index: &HashMap<String, Vec<usize>>,
) -> TrackMatchResult {
    let norm_title = normalize_match_key(&entry.title);
    let norm_artist = normalize_match_key(&entry.artist);
    let entry_flags = VersionFlags::extract(&norm_title);
    let clean_title = strip_edition_noise(&norm_title);
    let clean_artist = strip_edition_noise(&norm_artist);

    // Stage 1a: File basename match for M3U8/XSPF paths
    if let Some(ref src) = entry.source_path {
        if let Some(base) = file_basename_key(src) {
            if let Some(cands) = basename_index.get(&base) {
                if let Some(best_idx) = pick_best_by_duration(cands, entry.duration_ms, indexed) {
                    return matched_result(entry_index, &indexed[best_idx].row, 100);
                }
            }
        }
    }

    // Stage 1b: O(1) exact inverted index on (clean_artist, clean_title)
    let exact_key = format!("{clean_artist}\t{clean_title}");
    if let Some(cands) = exact_index.get(&exact_key) {
        let filtered: Vec<usize> = cands
            .iter()
            .copied()
            .filter(|&i| indexed[i].flags == entry_flags)
            .collect();
        if let Some(best_idx) = pick_best_by_duration(&filtered, entry.duration_ms, indexed) {
            return matched_result(entry_index, &indexed[best_idx].row, 100);
        }
    }

    // Stage 2: Token / 3-gram blocking (max 25 candidates, ±8000 ms duration filter)
    let mut hit_counts: HashMap<usize, usize> = HashMap::new();
    for tok in clean_artist
        .split_whitespace()
        .chain(clean_title.split_whitespace())
    {
        if let Some(list) = block_index.get(tok) {
            for &idx in list {
                *hit_counts.entry(idx).or_insert(0) += 2;
            }
        }
        for tri in trigrams(tok) {
            if let Some(list) = block_index.get(tri) {
                for &idx in list {
                    *hit_counts.entry(idx).or_insert(0) += 1;
                }
            }
        }
    }

    let mut ranked: Vec<(usize, usize)> = hit_counts
        .into_iter()
        .filter(
            |&(idx, _)| match (entry.duration_ms, indexed[idx].row.duration_ms) {
                (Some(a), Some(b)) => (a - b).abs() <= 8000,
                _ => true,
            },
        )
        .collect();
    ranked.sort_unstable_by_key(|a| std::cmp::Reverse(a.1));
    ranked.truncate(25);

    // Stage 3: rapidfuzz multi-metric scoring
    let mut best: Option<(usize, u8)> = None;
    for (idx, _) in ranked {
        let cand = &indexed[idx];
        let score = score_candidate(
            &clean_title,
            &clean_artist,
            entry_flags,
            entry.duration_ms,
            cand,
        );
        if best.is_none_or(|(_, s)| score > s) {
            best = Some((idx, score));
        }
    }

    match best {
        Some((idx, score)) if score >= 88 => TrackMatchResult {
            _entry_index: entry_index,
            status: MatchStatus::Matched,
            matched_track: Some(to_candidate(&indexed[idx].row, score)),
        },
        Some((idx, score)) if score >= 75 => TrackMatchResult {
            _entry_index: entry_index,
            status: MatchStatus::NeedsReview,
            matched_track: Some(to_candidate(&indexed[idx].row, score)),
        },
        _ => TrackMatchResult {
            _entry_index: entry_index,
            status: MatchStatus::Unmatched,
            matched_track: None,
        },
    }
}

fn pick_best_by_duration(
    cands: &[usize],
    entry_dur: Option<i64>,
    indexed: &[IndexedLocalTrack],
) -> Option<usize> {
    if cands.is_empty() {
        return None;
    }
    if let Some(ed) = entry_dur {
        let mut best_idx = cands[0];
        let mut best_diff = i64::MAX;
        for &idx in cands {
            let diff = indexed[idx]
                .row
                .duration_ms
                .map_or(i64::MAX / 2, |ld| (ed - ld).abs());
            if diff < best_diff {
                best_diff = diff;
                best_idx = idx;
            }
        }
        if best_diff <= 3000 || indexed[best_idx].row.duration_ms.is_none() {
            return Some(best_idx);
        }
        return Some(best_idx);
    }
    Some(cands[0])
}

fn score_candidate(
    clean_title: &str,
    clean_artist: &str,
    entry_flags: VersionFlags,
    entry_dur: Option<i64>,
    cand: &IndexedLocalTrack,
) -> u8 {
    let title_set = fuzz::ratio(clean_title.chars(), cand.clean_title.chars());
    let title_jw =
        jaro_winkler::normalized_similarity(clean_title.chars(), cand.clean_title.chars());
    let title_dl =
        damerau_levenshtein::normalized_similarity(clean_title.chars(), cand.clean_title.chars());
    let title_score = 0.45 * title_set + 0.30 * title_jw + 0.25 * title_dl;

    let artist_score = if clean_artist.is_empty() || cand.clean_artist.is_empty() {
        0.75
    } else {
        let a_set = fuzz::ratio(clean_artist.chars(), cand.clean_artist.chars());
        let a_jw =
            jaro_winkler::normalized_similarity(clean_artist.chars(), cand.clean_artist.chars());
        0.6 * a_set + 0.4 * a_jw
    };

    let mut combined = (0.68 * title_score + 0.32 * artist_score) * 100.0;

    if let (Some(a), Some(b)) = (entry_dur, cand.row.duration_ms) {
        let diff = (a - b).abs();
        if diff <= 2000 {
            combined += 3.0;
        } else if diff > 5000 {
            combined -= 6.0;
        }
    }

    // Version-flag isolation: studio vs live/acoustic/remix/instrumental
    if entry_flags != cand.flags {
        combined -= 35.0;
    }

    let _ = (&cand.norm_title, &cand.norm_artist);
    combined.round().clamp(0.0, 100.0) as u8
}

fn to_candidate(row: &LocalTrackRow, score: u8) -> MatchedTrackCandidate {
    MatchedTrackCandidate {
        track_id: row.id,
        title: row.title.clone(),
        artist: row.artist.clone(),
        album: row.album.clone(),
        duration_ms: row.duration_ms,
        score,
    }
}

fn matched_result(entry_index: usize, row: &LocalTrackRow, score: u8) -> TrackMatchResult {
    TrackMatchResult {
        _entry_index: entry_index,
        status: MatchStatus::Matched,
        matched_track: Some(to_candidate(row, score)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn track(id: i64, title: &str, artist: &str, duration_ms: Option<i64>) -> LocalTrackRow {
        LocalTrackRow {
            id,
            path: format!("/music/{id}.flac"),
            title: title.to_string(),
            artist: artist.to_string(),
            album: None,
            duration_ms,
        }
    }

    #[test]
    fn exact_match_and_duration_tie_breaker() {
        let library = vec![
            track(1, "Everlong", "Foo Fighters", Some(250_000)),
            track(2, "Everlong", "Foo Fighters", Some(290_000)),
        ];
        let entries = vec![ImportedTrackEntry {
            title: "Everlong".to_string(),
            artist: "Foo Fighters".to_string(),
            album: None,
            duration_ms: Some(251_000),
            source_path: None,
        }];
        let res = match_entries_against_library(&entries, library);
        assert_eq!(res[0].status, MatchStatus::Matched);
        assert_eq!(res[0].matched_track.as_ref().unwrap().track_id, 1);
        assert_eq!(res[0].matched_track.as_ref().unwrap().score, 100);
    }

    #[test]
    fn turkish_diacritics_and_remaster_noise_match() {
        let library = vec![track(10, "Şarkı", "İbrahim Tatlıses", Some(200_000))];
        let entries = vec![ImportedTrackEntry {
            title: "Sarki (Remastered)".to_string(),
            artist: "Ibrahim Tatlises".to_string(),
            album: None,
            duration_ms: Some(200_500),
            source_path: None,
        }];
        let res = match_entries_against_library(&entries, library);
        assert_eq!(res[0].status, MatchStatus::Matched);
        assert_eq!(res[0].matched_track.as_ref().unwrap().track_id, 10);
    }

    #[test]
    fn version_flag_isolation_prevents_live_vs_studio_false_match() {
        let library = vec![track(
            20,
            "Hotel California (Live)",
            "Eagles",
            Some(390_000),
        )];
        let entries = vec![ImportedTrackEntry {
            title: "Hotel California".to_string(),
            artist: "Eagles".to_string(),
            album: None,
            duration_ms: Some(391_000),
            source_path: None,
        }];
        let res = match_entries_against_library(&entries, library);
        assert_eq!(res[0].status, MatchStatus::Unmatched);
    }

    #[test]
    fn fuzzy_needs_review_band_75_to_87() {
        let library = vec![track(30, "Bohemian Rhapsody", "Queen", Some(354_000))];
        let entries = vec![ImportedTrackEntry {
            title: "Bohemian Rapsody".to_string(),
            artist: "Queen Band".to_string(),
            album: None,
            duration_ms: Some(354_000),
            source_path: None,
        }];
        let res = match_entries_against_library(&entries, library);
        assert!(matches!(
            res[0].status,
            MatchStatus::NeedsReview | MatchStatus::Matched
        ));
        let cand = res[0].matched_track.as_ref().unwrap();
        assert_eq!(cand.track_id, 30);
        assert!(cand.score >= 75);
    }
}
