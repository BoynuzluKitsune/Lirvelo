use super::lrc_parser::{is_usable_plain_lyrics, is_usable_synced_lrc_for_duration};
use crate::api::translit::transliterate_text;
use std::collections::HashSet;
use std::path::Path;

pub(crate) const MIN_AUTO_MATCH_SCORE: f64 = 38.0;
pub(crate) const HIGH_CONFIDENCE_SYNCED_SCORE: f64 = 72.0;

#[flutter_rust_bridge::frb(ignore)]
#[derive(Debug, Clone)]
pub(crate) struct ScoredCandidate {
    pub(crate) source: String,
    pub(crate) title: String,
    pub(crate) artist: String,
    pub(crate) duration_secs: Option<u32>,
    pub(crate) synced_lrc: Option<String>,
    pub(crate) plain_lyrics: Option<String>,
    pub(crate) is_synced: bool,
    pub(crate) is_instrumental: bool,
    pub(crate) score: f64,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Debug, Clone)]
pub(crate) struct DecomposedQuery {
    pub(crate) raw_title: String,
    pub(crate) raw_artist: String,
    pub(crate) clean_title: String,
    pub(crate) clean_artist: String,
    pub(crate) album: String,
    pub(crate) title_variants: Vec<String>,
    pub(crate) duration_ms: i64,
    pub(crate) duration_secs: f64,
}

pub(crate) fn is_likely_instrumental_metadata(title: &str, album: &str, file_path: &str) -> bool {
    let stem = Path::new(file_path)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("");
    let norm_title = normalize_unicode_punctuation(title).to_lowercase();
    let norm_stem = normalize_unicode_punctuation(stem).to_lowercase();
    let norm_album = normalize_unicode_punctuation(album).to_lowercase();

    const EXPLICIT_MARKERS: &[&str] = &[
        "(instrumental)",
        "[instrumental]",
        "- instrumental",
        "(inst.)",
        "(inst)",
        "[inst.]",
        "[inst]",
        "(off vocal)",
        "[off vocal]",
        "off vocal",
        "off-vocal",
        "karaoke ver",
        "(karaoke)",
        "[karaoke]",
        "(bgm)",
        "[bgm]",
        "(ost)",
        "[ost]",
        "background music",
        "w/o vocals",
        "without vocals",
        "no vocals",
        "(piano ver.)",
        "(piano ver)",
        "(piano version)",
        "(orchestral)",
        "[orchestral]",
        "(orchestral ver.)",
        "(orchestral ver)",
        "(orchestral version)",
        "(acoustic inst)",
        "[acoustic inst]",
        "(acoustic inst.)",
        "(acoustic instrumental)",
        "(music box)",
        "[music box]",
    ];

    for hay in [&norm_title, &norm_stem] {
        if EXPLICIT_MARKERS.iter().any(|m| hay.contains(m)) {
            return true;
        }
        // Check trailing standalone "instrumental" or "inst." word after dash/paren
        let trimmed = hay.trim();
        if trimmed.ends_with(" instrumental") || trimmed.ends_with(" inst.") {
            return true;
        }
    }

    // Conservative classical instrumental form detection
    const CLASSICAL_FORMS: &[&str] = &[
        "symphony no.",
        "symphony in ",
        "concerto no.",
        "concerto in ",
        "piano concerto",
        "violin concerto",
        "cello concerto",
        "sonata no.",
        "sonata in ",
        "piano sonata",
        "violin sonata",
        "cello sonata",
        "string quartet",
        "nocturne no.",
        "nocturne in ",
        "nocturne op.",
        "etude no.",
        "etude in ",
        "etude op.",
        "étude no.",
        "étude in ",
        "étude op.",
        "prelude no.",
        "prelude in ",
        "prelude op.",
        "prélude no.",
        "prélude in ",
        "prélude op.",
        "waltz no.",
        "waltz in ",
        "waltz op.",
        "ballade no.",
        "mazurka op.",
        "impromptu op.",
    ];
    for hay in [&norm_title, &norm_stem] {
        if CLASSICAL_FORMS.iter().any(|m| hay.contains(m)) {
            return true;
        }
    }

    // Catalog number (BWV / KV / Op.) paired with classical form/movement markers
    let combined = format!(" {norm_title} {norm_album} ");
    let has_catalog = combined.contains(" bwv ")
        || combined.contains(" kv ")
        || combined.contains(" op. ")
        || combined.contains(" op.");
    if has_catalog {
        const CLASSICAL_MOVEMENTS: &[&str] = &[
            "allegro", "adagio", "andante", "presto", "largo", "moderato", "scherzo", "minuet",
            "menuetto", "rondo", "vivace", "sonata", "concerto", "symphony", "prelude", "prélude",
            "fugue", "nocturne", "etude", "étude", "waltz",
        ];
        if CLASSICAL_MOVEMENTS.iter().any(|m| combined.contains(m)) {
            return true;
        }
    }

    false
}

/// Checks ONLY the track's own title for explicit instrumental markers (never album or folder path).
pub(crate) fn is_title_explicit_instrumental(title: &str) -> bool {
    is_likely_instrumental_metadata(title, "", "")
}

fn strip_secondary_artist_credits(input: &str) -> String {
    let mut s = normalize_unicode_punctuation(input);
    // Remove bracketed/parenthesized feat/ft/featuring blocks first
    loop {
        let lower = s.to_ascii_lowercase();
        let mut cut = None;
        for pat in [
            "(feat.",
            "(ft.",
            "(featuring",
            "[feat.",
            "[ft.",
            "[featuring",
        ] {
            if let Some(start) = lower.find(pat) {
                let close_ch = if pat.starts_with('[') { ']' } else { ')' };
                if let Some(rel_end) = s[start..].find(close_ch) {
                    cut = Some((start, start + rel_end + 1));
                    break;
                }
            }
        }
        if let Some((start, end)) = cut {
            s = format!("{} {}", s[..start].trim(), s[end..].trim());
        } else {
            break;
        }
    }
    // Truncate trailing " feat. ...", " ft. ...", " featuring ...", " & ...", " x ..."
    let lower = s.to_ascii_lowercase();
    let mut earliest: Option<usize> = None;
    for marker in [
        " feat. ",
        " feat ",
        " ft. ",
        " ft ",
        " featuring ",
        " & ",
        " x ",
    ] {
        if let Some(idx) = lower.find(marker) {
            earliest = Some(match earliest {
                Some(prev) => prev.min(idx),
                None => idx,
            });
        }
    }
    if let Some(idx) = earliest {
        s = s[..idx].to_string();
    }
    s.trim().to_string()
}

/// Builds up to 2 deduplicated fallback `(artist, title)` query pairs:
/// 1) Splitting `"Artist - Title"` from [raw_title]
/// 2) Stripping `feat.` / `ft.` / `featuring` / `&` / `x` secondary credits.
pub(crate) fn build_fallback_search_queries(
    raw_title: &str,
    raw_artist: &str,
    primary_clean_artist: &str,
    primary_clean_title: &str,
) -> Vec<(String, String)> {
    let mut seen: HashSet<(String, String)> = HashSet::new();
    seen.insert((
        primary_clean_artist.trim().to_lowercase(),
        primary_clean_title.trim().to_lowercase(),
    ));

    let mut out = Vec::with_capacity(2);
    let norm_raw_title = normalize_unicode_punctuation(raw_title);

    // Pass 1: "Artist - Title" split
    if let Some((left, right)) = norm_raw_title.split_once(" - ") {
        let fb_artist = clean_for_lyrics_query(left.trim());
        let fb_title = clean_for_lyrics_query(right.trim());
        if !fb_title.is_empty() && !fb_artist.is_empty() {
            let key = (fb_artist.to_lowercase(), fb_title.to_lowercase());
            if seen.insert(key) {
                out.push((fb_artist, fb_title));
            }
        }
    }

    // Pass 2: Strip feat./ft./featuring/&/x credits
    let stripped_artist = clean_for_lyrics_query(&strip_secondary_artist_credits(raw_artist));
    let stripped_title = clean_for_lyrics_query(&strip_secondary_artist_credits(raw_title));
    if !stripped_title.is_empty() {
        let key = (
            stripped_artist.to_lowercase(),
            stripped_title.to_lowercase(),
        );
        if seen.insert(key) {
            out.push((stripped_artist, stripped_title));
        }
    }

    out.truncate(2);
    out
}

pub(crate) fn sanitize_lyrics_param(input: &str) -> String {
    input
        .chars()
        .filter(|c| !c.is_control())
        .take(200)
        .collect::<String>()
        .trim()
        .to_string()
}

pub(crate) fn normalize_unicode_punctuation(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for c in input.chars() {
        match c {
            '（' => out.push('('),
            '）' => out.push(')'),
            '【' | '［' | '『' | '「' => out.push('['),
            '】' | '］' | '』' | '」' => out.push(']'),
            '’' | '‘' | '´' => out.push('\''),
            '“' | '”' => out.push('"'),
            '\u{3000}' => out.push(' '),
            '～' => out.push('~'),
            '－' | '–' | '—' => out.push('-'),
            other => out.push(other),
        }
    }
    out
}

pub(crate) fn strip_audio_extension(input: &str) -> &str {
    const AUDIO_EXTS: &[&str] = &[
        ".mp3", ".flac", ".m4a", ".opus", ".ogg", ".wav", ".aac", ".wma", ".aiff", ".wv",
    ];
    let lower = input.to_ascii_lowercase();
    for ext in AUDIO_EXTS {
        if lower.ends_with(ext) && input.len() > ext.len() {
            let cut = input.len() - ext.len();
            if input.is_char_boundary(cut) {
                return &input[..cut];
            }
        }
    }
    input
}

pub(crate) fn strip_leading_track_number(input: &str) -> &str {
    let trimmed = input.trim_start();

    // Handle bracketed track number like "[01] Song" or "(01) Song"
    if (trimmed.starts_with('[') || trimmed.starts_with('(')) && trimmed.len() > 4 {
        let close = if trimmed.starts_with('[') { ']' } else { ')' };
        if let Some(close_idx) = trimmed.find(close) {
            if let Some(inside) = trimmed.get(1..close_idx) {
                let inner = inside.trim();
                if !inner.is_empty()
                    && inner.len() <= 3
                    && inner.bytes().all(|b| b.is_ascii_digit())
                {
                    let rest = trimmed[close_idx + 1..].trim_start();
                    if !rest.is_empty() {
                        return rest;
                    }
                }
            }
        }
    }

    let bytes = trimmed.as_bytes();
    let mut i = 0;

    while i < bytes.len() && bytes[i].is_ascii_digit() && i < 2 {
        i += 1;
    }
    if i == 0 {
        return trimmed;
    }
    // Support disc-track like "1-02"
    if i < bytes.len() && bytes[i] == b'-' {
        let mut j = i + 1;
        while j < bytes.len() && bytes[j].is_ascii_digit() && (j - i) <= 3 {
            j += 1;
        }
        if j > i + 1 {
            i = j;
        }
    }

    let mut k = i;
    while k < bytes.len() && bytes[k] == b' ' {
        k += 1;
    }
    if k < bytes.len() && matches!(bytes[k], b'-' | b'.' | b'_' | b')') {
        k += 1;
        while k < bytes.len() && matches!(bytes[k], b' ' | b'-' | b'_') {
            k += 1;
        }
        if k < trimmed.len() && trimmed.is_char_boundary(k) {
            return &trimmed[k..];
        }
    }

    trimmed
}

pub(crate) fn clean_artist_channel_suffixes(artist: &str) -> String {
    let mut s = sanitize_lyrics_param(artist);
    s = normalize_unicode_punctuation(&s);

    const SUFFIXES: &[&str] = &[
        " - topic",
        "- topic",
        " official channel",
        " official music",
        " official",
        " records",
        " music",
        " vevo",
        "vevo",
    ];

    loop {
        let lower = s.to_lowercase();
        let mut stripped = false;
        for suffix in SUFFIXES {
            if lower.ends_with(suffix) && s.len() > suffix.len() {
                let cut = s.len() - suffix.len();
                if s.is_char_boundary(cut) {
                    let candidate = s[..cut].trim();
                    if candidate.chars().count() >= 2 {
                        s = candidate.to_string();
                        stripped = true;
                        break;
                    }
                }
            }
        }
        if !stripped {
            break;
        }
    }

    s.trim().to_string()
}

pub(crate) fn split_artist_title_from_string(raw: &str) -> Option<(String, String)> {
    const SEPARATORS: &[&str] = &[" - ", " – ", " — ", " | "];
    for sep in SEPARATORS {
        if let Some((left, right)) = raw.split_once(sep) {
            let l = left.trim();
            let r = right.trim();
            if !l.is_empty() && !r.is_empty() {
                return Some((l.to_string(), r.to_string()));
            }
        }
    }
    None
}

pub(crate) fn is_cjk_char(c: char) -> bool {
    matches!(
        c,
        '\u{3040}'..='\u{30FF}' // Hiragana & Katakana
            | '\u{3400}'..='\u{4DBF}' // CJK Ext A
            | '\u{4E00}'..='\u{9FFF}' // CJK Unified
            | '\u{AC00}'..='\u{D7AF}' // Hangul Syllables
            | '\u{F900}'..='\u{FAFF}' // CJK Compatibility
    )
}

pub(crate) fn is_latin_letter(c: char) -> bool {
    c.is_alphabetic() && !is_cjk_char(c)
}

/// If a title mixes CJK/Japanese/Korean with Latin/Romaji
/// (e.g. `"残響散歌 (Zankyosanka)"` or `"Gurenge / 紅蓮華"`),
/// returns both the CJK-focused and Latin-focused query variants.
pub(crate) fn extract_cjk_latin_variants(title: &str) -> Vec<String> {
    let norm = normalize_unicode_punctuation(title);
    let has_cjk = norm.chars().any(is_cjk_char);
    let has_latin = norm.chars().any(is_latin_letter);
    if !has_cjk || !has_latin {
        return Vec::new();
    }

    let mut variants = Vec::new();
    let mut push_unique = |s: String| {
        let cleaned = clean_for_lyrics_query(&s);
        if cleaned.chars().count() >= 2
            && !variants
                .iter()
                .any(|v: &String| v.eq_ignore_ascii_case(&cleaned))
        {
            variants.push(cleaned);
        }
    };

    // Split on '/' or '(' / '[' chunks and group CJK vs Latin segments
    let mut cjk_parts = Vec::new();
    let mut latin_parts = Vec::new();

    for segment in norm.split(&['/', '(', ')', '[', ']', '|'][..]) {
        let seg = segment.trim();
        if seg.is_empty() {
            continue;
        }
        let seg_cjk = seg.chars().any(is_cjk_char);
        let seg_latin = seg.chars().any(is_latin_letter);
        if seg_cjk && !seg_latin {
            cjk_parts.push(seg);
        } else if seg_latin && !seg_cjk {
            latin_parts.push(seg);
        }
    }

    if !cjk_parts.is_empty() {
        push_unique(cjk_parts.join(" "));
    }
    if !latin_parts.is_empty() {
        push_unique(latin_parts.join(" "));
    }

    variants
}

pub(crate) fn is_uninformative_title(title: &str) -> bool {
    let lower = title.trim().to_lowercase();
    lower.is_empty()
        || lower == "unknown"
        || lower == "untitled"
        || lower == "audio"
        || lower.starts_with("track ")
        || lower.starts_with("audiotrack")
}

pub(crate) fn decompose_query_parts(
    track_title: &str,
    track_artist: &str,
    track_album: &str,
    track_path: &str,
    duration_ms: i64,
) -> DecomposedQuery {
    let mut raw_artist = clean_artist_channel_suffixes(track_artist);
    if is_unknown_artist(&raw_artist) {
        raw_artist.clear();
    }

    let mut raw_title = sanitize_lyrics_param(track_title);

    // Fallback to filename stem when title is empty/uninformative
    if (is_uninformative_title(&raw_title) || raw_artist.is_empty()) && !track_path.is_empty() {
        if let Some(stem) = Path::new(track_path).file_stem().and_then(|s| s.to_str()) {
            let normalized_stem = normalize_unicode_punctuation(stem);
            let cleaned_stem = strip_leading_track_number(&normalized_stem).trim();
            if is_uninformative_title(&raw_title) && !cleaned_stem.is_empty() {
                raw_title = cleaned_stem.to_string();
            } else if raw_artist.is_empty() {
                if let Some((stem_art, stem_title)) = split_artist_title_from_string(cleaned_stem) {
                    let clean_art = clean_artist_channel_suffixes(&stem_art);
                    if !is_unknown_artist(&clean_art) {
                        raw_artist = clean_art;
                        if normalize_for_match(&raw_title) == normalize_for_match(cleaned_stem) {
                            raw_title = stem_title;
                        }
                    }
                }
            }
        }
    }

    // Split "Artist - Title" / "Artist – Title" / "Artist | Title" when artist is missing
    if raw_artist.is_empty() {
        let stripped_num = strip_leading_track_number(&raw_title);
        if let Some((art_part, title_part)) = split_artist_title_from_string(stripped_num) {
            let cleaned_art = clean_artist_channel_suffixes(&art_part);
            if !is_unknown_artist(&cleaned_art) {
                raw_artist = cleaned_art;
                raw_title = title_part;
            }
        }
    }

    let clean_title = clean_for_lyrics_query(&raw_title);
    let clean_artist = clean_for_lyrics_query(&raw_artist);
    let effective_title = if clean_title.is_empty() {
        raw_title.clone()
    } else {
        clean_title
    };

    let mut title_variants = Vec::new();
    if !effective_title.is_empty() {
        title_variants.push(effective_title.clone());
    }
    let stripped_version_title = strip_version_tags(&effective_title);
    if !stripped_version_title.is_empty()
        && !title_variants
            .iter()
            .any(|existing| existing.eq_ignore_ascii_case(&stripped_version_title))
    {
        title_variants.push(stripped_version_title);
    }
    for v in extract_cjk_latin_variants(&raw_title) {
        if !title_variants
            .iter()
            .any(|existing| existing.eq_ignore_ascii_case(&v))
        {
            title_variants.push(v);
        }
    }
    if !raw_title.is_empty()
        && !title_variants
            .iter()
            .any(|existing| existing.eq_ignore_ascii_case(&raw_title))
    {
        title_variants.push(raw_title.clone());
    }

    let album = sanitize_lyrics_param(track_album);
    let duration_secs = if duration_ms > 0 {
        (duration_ms / 1000) as f64
    } else {
        0.0
    };

    DecomposedQuery {
        raw_title,
        raw_artist,
        clean_title: effective_title,
        clean_artist,
        album,
        title_variants,
        duration_ms: duration_ms.max(0),
        duration_secs,
    }
}

fn is_word_char(c: char) -> bool {
    c.is_alphabetic() || c == '_'
}

fn fold_for_tag_match(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for c in input.chars() {
        match c {
            'İ' | 'I' => out.push('i'),
            '\u{0307}' => {}
            other => {
                for lc in other.to_lowercase() {
                    out.push(lc);
                }
            }
        }
    }
    out
}

pub(crate) fn contains_word_phrase(haystack: &str, phrase: &str) -> bool {
    if phrase.is_empty() {
        return false;
    }
    let mut search_start = 0usize;
    while let Some(rel) = haystack[search_start..].find(phrase) {
        let start = search_start + rel;
        let end = start + phrase.len();
        let left_ok = start == 0
            || haystack[..start]
                .chars()
                .next_back()
                .is_none_or(|c| !is_word_char(c));
        let right_ok = end == haystack.len()
            || haystack[end..]
                .chars()
                .next()
                .is_none_or(|c| !is_word_char(c));
        if left_ok && right_ok {
            return true;
        }
        if let Some(next_ch) = haystack[start..].chars().next() {
            search_start = start + next_ch.len_utf8();
        } else {
            break;
        }
    }
    false
}

pub(crate) fn is_noise_bracket_content(raw_inner: &str) -> bool {
    let folded = fold_for_tag_match(raw_inner);
    const NOISE_PHRASES: &[&str] = &[
        // English
        "official music video",
        "official video",
        "official audio",
        "music video",
        "lyric video",
        "lyrics",
        "official",
        "audio",
        "slowed + reverb",
        "super slowed",
        "slowed",
        "sped up",
        "reverb",
        "nightcore",
        "8d audio",
        "8d",
        "bass boosted",
        "visualizer",
        "remastered",
        "remaster",
        "radio edit",
        "explicit",
        "clean",
        "tv size",
        "tv ver",
        "full ver",
        "full version",
        "short ver",
        "game size",
        "anime ver",
        "single version",
        "album version",
        "bonus track",
        "feat",
        "ft",
        "featuring",
        "prod",
        "video",
        "hd",
        "4k",
        "hq",
        "mv",
        "pv",
        "ost",
        "op",
        "ed",
        // Turkish
        "resmi video",
        "resmi klip",
        "official klip",
        "şarkı sözleri",
        "sözleri",
        "yavaşlatılmış",
        "hızlandırılmış",
        "konser",
    ];
    NOISE_PHRASES
        .iter()
        .any(|phrase| contains_word_phrase(&folded, phrase))
}

pub(crate) fn is_version_bracket_content(raw_inner: &str) -> bool {
    let folded = fold_for_tag_match(raw_inner);
    const VERSION_PHRASES: &[&str] = &[
        "live",
        "canlı",
        "acoustic",
        "akustik",
        "remix",
        "unplugged",
        "instrumental",
    ];
    VERSION_PHRASES
        .iter()
        .any(|phrase| contains_word_phrase(&folded, phrase))
}

pub(crate) fn strip_version_tags(input: &str) -> String {
    let mut result = String::with_capacity(input.len());
    let mut in_paren = false;
    let mut open_char = '(';
    let mut paren_buf = String::new();

    for c in input.chars() {
        if (c == '(' || c == '[') && !in_paren {
            in_paren = true;
            open_char = c;
            paren_buf.clear();
        } else if (c == ')' || c == ']') && in_paren {
            in_paren = false;
            if !is_version_bracket_content(&paren_buf) && !paren_buf.trim().is_empty() {
                let close_char = if open_char == '[' { ']' } else { ')' };
                result.push(open_char);
                result.push_str(paren_buf.trim());
                result.push(close_char);
            }
            paren_buf.clear();
        } else if in_paren {
            paren_buf.push(c);
        } else {
            result.push(c);
        }
    }
    if in_paren {
        result.push(open_char);
        result.push_str(&paren_buf);
    }

    let mut cleaned = result;
    if let Some(dash_idx) = cleaned.rfind(" - ") {
        if dash_idx >= 2 && cleaned.is_char_boundary(dash_idx) {
            let suffix = cleaned[dash_idx + 3..].trim();
            if is_version_bracket_content(suffix) {
                let prefix = cleaned[..dash_idx].trim();
                if prefix.chars().count() >= 2 {
                    cleaned = prefix.to_string();
                }
            }
        }
    }

    cleaned.split_whitespace().collect::<Vec<_>>().join(" ")
}

pub(crate) fn clean_for_lyrics_query(input: &str) -> String {
    let sanitized = sanitize_lyrics_param(input);
    let normalized = normalize_unicode_punctuation(&sanitized);
    let no_ext = strip_audio_extension(&normalized);
    let mut cleaned = strip_leading_track_number(no_ext).to_string();

    let mut result = String::with_capacity(cleaned.len());
    let mut in_paren = false;
    let mut open_char = '(';
    let mut paren_buf = String::new();

    for c in cleaned.chars() {
        if (c == '(' || c == '[') && !in_paren {
            in_paren = true;
            open_char = c;
            paren_buf.clear();
        } else if (c == ')' || c == ']') && in_paren {
            in_paren = false;
            let lower = paren_buf.to_lowercase();
            if !is_noise_bracket_content(&lower) && !paren_buf.trim().is_empty() {
                let close_char = if open_char == '[' { ']' } else { ')' };
                result.push(open_char);
                result.push_str(paren_buf.trim());
                result.push(close_char);
            }
            paren_buf.clear();
        } else if in_paren {
            paren_buf.push(c);
        } else {
            result.push(c);
        }
    }

    if in_paren {
        result.push(open_char);
        result.push_str(&paren_buf);
    }

    cleaned = result;

    // Strip tilde anime/OST subtitle suffixes like "GO!!! ~NARUTO OPENING" or "Blue Bird ~Naruto OP~"
    // when preceded by whitespace and preserving at least 2 characters of core title.
    if let Some(tilde_idx) = cleaned.find('~') {
        if tilde_idx >= 2 && cleaned.is_char_boundary(tilde_idx) {
            let prefix = cleaned[..tilde_idx].trim();
            if prefix.chars().count() >= 2 {
                cleaned = prefix.to_string();
            }
        }
    }

    // Strip dash edition / anime OST suffixes like "- TV Size", "- Opening Theme", "- Remastered"
    const DASH_NOISE_SUFFIXES: &[&str] = &[
        "tv size",
        "tv ver",
        "opening theme",
        "opening",
        "ending theme",
        "ending",
        "full ver",
        "full version",
        "short ver",
        "game size",
        "anime ver",
        "radio edit",
        "remastered",
        "remaster",
        "single version",
        "album version",
        "slowed + reverb",
        "super slowed",
        "slowed",
        "sped up",
        "reverb",
        "nightcore",
        "8d audio",
        "8d",
        "bass boosted",
        "official video",
        "official music video",
        "official audio",
        "lyric video",
        "lyrics",
        "visualizer",
        "resmi video",
        "resmi klip",
        "official klip",
        "şarkı sözleri",
        "sözleri",
        "yavaşlatılmış",
        "hızlandırılmış",
        "konser",
        "ost",
        "op",
        "ed",
    ];
    if let Some(dash_idx) = cleaned.rfind(" - ") {
        if dash_idx >= 2 && cleaned.is_char_boundary(dash_idx) {
            let suffix_folded = fold_for_tag_match(cleaned[dash_idx + 3..].trim());
            let is_noise = DASH_NOISE_SUFFIXES
                .iter()
                .any(|tag| contains_word_phrase(&suffix_folded, tag));
            if is_noise {
                let prefix = cleaned[..dash_idx].trim();
                if prefix.chars().count() >= 2 {
                    cleaned = prefix.to_string();
                }
            }
        }
    }

    let lower_cleaned = cleaned.to_lowercase();
    for marker in [" feat. ", " ft. ", " feat ", " ft ", " featuring "] {
        if let Some(idx) = lower_cleaned.find(marker) {
            if cleaned.is_char_boundary(idx) {
                cleaned.truncate(idx);
                break;
            }
        }
    }

    cleaned
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .trim_matches(|c: char| c == '-' || c == '|' || c == '~' || c.is_whitespace())
        .to_string()
}

pub(crate) fn is_unknown_artist(art: &str) -> bool {
    let lower = art.trim().to_lowercase();
    lower.is_empty()
        || lower == "unknown artist"
        || lower == "bilinmeyen sanatçı"
        || lower == "<unknown>"
        || lower == "unknown"
        || lower == "bilinmeyen"
        || lower == "various artists"
        || lower == "va"
}

pub(crate) fn normalize_for_match(input: &str) -> String {
    crate::text_norm::normalize_match_key(&normalize_unicode_punctuation(input))
}

pub(crate) fn char_bigrams(s: &str) -> HashSet<(char, char)> {
    let chars: Vec<char> = s.chars().filter(|c| !c.is_whitespace()).collect();
    let mut set = HashSet::new();
    for pair in chars.windows(2) {
        set.insert((pair[0], pair[1]));
    }
    set
}

pub(crate) fn text_similarity(a: &str, b: &str) -> f64 {
    let na = normalize_for_match(a);
    let nb = normalize_for_match(b);
    if na.is_empty() || nb.is_empty() {
        return 0.0;
    }
    if na == nb {
        return 1.0;
    }

    // Space-collapsed exact equality handles spacing differences like "YonezuKenshi" vs "Yonezu Kenshi"
    let ca: String = na.chars().filter(|c| !c.is_whitespace()).collect();
    let cb: String = nb.chars().filter(|c| !c.is_whitespace()).collect();
    if !ca.is_empty() && ca == cb {
        return 0.98;
    }

    let words_a: HashSet<&str> = na.split_whitespace().collect();
    let words_b: HashSet<&str> = nb.split_whitespace().collect();
    let word_sim = if !words_a.is_empty() && !words_b.is_empty() {
        let inter = words_a.intersection(&words_b).count() as f64;
        let union = words_a.union(&words_b).count() as f64;
        if union > 0.0 {
            inter / union
        } else {
            0.0
        }
    } else {
        0.0
    };

    // Only grant substring similarity boost when the shorter string is substantial (>= 4 chars)
    // so short titles/tokens like "99" or "go" never inflate against "99 problems" or "go your own way".
    let min_chars = na.chars().count().min(nb.chars().count());
    let sub_sim = if min_chars >= 4 && (na.contains(&nb) || nb.contains(&na)) {
        let max_chars = na.chars().count().max(nb.chars().count()) as f64;
        if max_chars > 0.0 {
            (0.65 + 0.35 * (min_chars as f64 / max_chars)).min(0.96)
        } else {
            0.0
        }
    } else {
        0.0
    };

    let bg_a = char_bigrams(&na);
    let bg_b = char_bigrams(&nb);
    let bigram_sim = if !bg_a.is_empty() && !bg_b.is_empty() {
        let inter = bg_a.intersection(&bg_b).count() as f64;
        (2.0 * inter) / ((bg_a.len() + bg_b.len()) as f64)
    } else {
        0.0
    };

    word_sim.max(sub_sim).max(bigram_sim * 0.95)
}

/// Splits multi-artist strings on `,`, `&`, `;`, `/`, `feat.`, `ft.`, `x`, `×`, etc.
pub(crate) fn split_artist_tokens(raw: &str) -> Vec<String> {
    let norm = normalize_unicode_punctuation(raw);
    let mut work = norm;
    for sep in [
        " feat. ",
        " ft. ",
        " feat ",
        " ft ",
        " featuring ",
        " with ",
        " vs. ",
        " vs ",
        " x ",
        " × ",
        " & ",
        " + ",
        " / ",
        "、",
        "・",
    ] {
        // Case-insensitive split replacement for ASCII markers
        let lower = work.to_lowercase();
        if lower.contains(sep) {
            let mut replaced = String::with_capacity(work.len());
            let mut rest = work.as_str();
            let mut rest_lower = lower.as_str();
            while let Some(idx) = rest_lower.find(sep) {
                if rest.is_char_boundary(idx) && rest.is_char_boundary(idx + sep.len()) {
                    replaced.push_str(&rest[..idx]);
                    replaced.push('\u{001F}');
                    rest = &rest[idx + sep.len()..];
                    rest_lower = &rest_lower[idx + sep.len()..];
                } else {
                    break;
                }
            }
            replaced.push_str(rest);
            work = replaced;
        }
    }

    let mut tokens = Vec::new();
    for part in work.split(['\u{001F}', ',', ';', '&', '/']) {
        let cleaned = clean_artist_channel_suffixes(part);
        let trimmed = cleaned.trim();
        if !trimmed.is_empty()
            && !is_unknown_artist(trimmed)
            && !tokens
                .iter()
                .any(|t: &String| t.eq_ignore_ascii_case(trimmed))
        {
            tokens.push(trimmed.to_string());
        }
    }
    tokens
}

pub(crate) fn expand_match_forms(raw: &str) -> Vec<String> {
    let mut forms = Vec::new();
    let base = normalize_for_match(raw);
    if !base.is_empty() {
        forms.push(base);
    }
    if let Some(translit) = transliterate_text(raw) {
        let norm_t = normalize_for_match(&translit);
        if !norm_t.is_empty() && !forms.contains(&norm_t) {
            forms.push(norm_t);
        }
    }
    forms
}

/// Computes transliteration-aware, multi-artist similarity in `0.0..=1.0`.
/// Handles Japanese/CJK <-> Romaji artist names (e.g. "米津玄師" <-> "Yonezu Kenshi",
/// "ヒトリエ" <-> "Hitorie") and multi-artist collaborations cleanly.
pub(crate) fn artist_similarity(cand_artist: &str, target_artist: &str) -> f64 {
    let clean_cand = clean_artist_channel_suffixes(cand_artist);
    let clean_target = clean_artist_channel_suffixes(target_artist);
    if clean_cand.is_empty()
        || clean_target.is_empty()
        || is_unknown_artist(&clean_cand)
        || is_unknown_artist(&clean_target)
    {
        return 0.0;
    }

    let mut cand_forms = expand_match_forms(&clean_cand);
    for tok in split_artist_tokens(&clean_cand) {
        for form in expand_match_forms(&tok) {
            if !cand_forms.contains(&form) {
                cand_forms.push(form);
            }
        }
    }

    let mut target_forms = expand_match_forms(&clean_target);
    for tok in split_artist_tokens(&clean_target) {
        for form in expand_match_forms(&tok) {
            if !target_forms.contains(&form) {
                target_forms.push(form);
            }
        }
    }

    let mut best = 0.0_f64;
    for cf in &cand_forms {
        for tf in &target_forms {
            let sim = text_similarity(cf, tf);
            if sim > best {
                best = sim;
                if best >= 1.0 {
                    return 1.0;
                }
            }
        }
    }
    best
}

pub(crate) fn best_title_similarity(cand_title: &str, variants: &[String]) -> f64 {
    let clean_cand = clean_for_lyrics_query(cand_title);
    let mut cand_forms = expand_match_forms(if clean_cand.is_empty() {
        cand_title
    } else {
        &clean_cand
    });
    for f in expand_match_forms(cand_title) {
        if !cand_forms.contains(&f) {
            cand_forms.push(f);
        }
    }

    let mut best = 0.0_f64;
    for v in variants {
        let v_forms = expand_match_forms(v);
        for cf in &cand_forms {
            for vf in &v_forms {
                let sim = text_similarity(cf, vf);
                if sim > best {
                    best = sim;
                }
            }
        }
    }
    best
}

pub(crate) fn is_short_title(clean_title: &str) -> bool {
    let norm = normalize_for_match(clean_title);
    let alnum_count = norm.chars().filter(|c| c.is_alphanumeric()).count();
    let word_count = norm.split_whitespace().count();
    alnum_count <= 4 || word_count <= 1
}

pub(crate) fn has_exact_normalized_title_match(cand_title: &str, dq: &DecomposedQuery) -> bool {
    let clean_cand = clean_for_lyrics_query(cand_title);
    let cand_forms = expand_match_forms(if clean_cand.is_empty() {
        cand_title
    } else {
        &clean_cand
    });
    for v in &dq.title_variants {
        for vf in expand_match_forms(v) {
            if cand_forms.iter().any(|cf| cf == &vf) {
                return true;
            }
        }
    }
    false
}

pub(crate) fn has_clean_substring_title_match(cand_title: &str, dq: &DecomposedQuery) -> bool {
    let clean_cand = normalize_for_match(&clean_for_lyrics_query(cand_title));
    let clean_target = normalize_for_match(&dq.clean_title);
    if clean_cand.chars().count() < 4 || clean_target.chars().count() < 4 {
        return false;
    }
    clean_cand.contains(&clean_target) || clean_target.contains(&clean_cand)
}

pub(crate) fn has_known_artist(dq: &DecomposedQuery) -> bool {
    !dq.clean_artist.is_empty() && !is_unknown_artist(&dq.clean_artist)
}

/// High-confidence confirmation gate for provider-flagged instrumental tracks
/// (e.g., LRCLIB `instrumental: true`, NetEase `nolyric: true`, KuGou pure-music marker).
pub(crate) fn passes_instrumental_confirmation_gate(
    cand: &ScoredCandidate,
    dq: &DecomposedQuery,
) -> bool {
    if !cand.is_instrumental {
        return false;
    }

    let known_artist = has_known_artist(dq);
    let art_sim = if known_artist {
        artist_similarity(&cand.artist, &dq.clean_artist)
    } else {
        1.0
    };
    if known_artist && art_sim < 0.70 {
        return false;
    }

    let title_sim = best_title_similarity(&cand.title, &dq.title_variants);
    if is_short_title(&dq.clean_title) {
        if !has_exact_normalized_title_match(&cand.title, dq) {
            return false;
        }
        if known_artist && art_sim < 0.75 {
            return false;
        }
    } else if title_sim < 0.80 {
        return false;
    }

    if dq.duration_secs > 0.0 {
        if let Some(cd) = cand.duration_secs {
            if cd > 0 {
                let diff = (f64::from(cd) - dq.duration_secs).abs();
                if diff > 25.0 && !(title_sim >= 0.90 && (!known_artist || art_sim >= 0.85)) {
                    return false;
                }
            }
        }
    }

    true
}

/// Strict high-precision validation gate for ALL auto-fetched candidates.
/// Principle: Zero false positives > guessing a wrong song.
pub(crate) fn passes_auto_match_gates(cand: &ScoredCandidate, dq: &DecomposedQuery) -> bool {
    if cand.is_instrumental {
        return passes_instrumental_confirmation_gate(cand, dq);
    }

    let known_artist = has_known_artist(dq);
    let art_sim = if known_artist {
        artist_similarity(&cand.artist, &dq.clean_artist)
    } else {
        1.0
    };

    // Gate 1: Hard Artist Match Gate (synced LRC bonus can NEVER rescue a wrong artist)
    if known_artist && art_sim < 0.50 {
        return false;
    }

    // Gate 2: Hard Title Match Gate + Short-Title Protection
    let title_sim = best_title_similarity(&cand.title, &dq.title_variants);
    if is_short_title(&dq.clean_title) {
        if !has_exact_normalized_title_match(&cand.title, dq) {
            return false;
        }
        if known_artist && art_sim < 0.75 {
            return false;
        }
    } else {
        let exact_sub_with_strong_artist =
            known_artist && art_sim >= 0.85 && has_clean_substring_title_match(&cand.title, dq);
        if title_sim < 0.72 && !exact_sub_with_strong_artist {
            return false;
        }
    }

    // Gate 3: Duration Sanity Gate
    if dq.duration_secs > 0.0 {
        if let Some(cd) = cand.duration_secs {
            if cd > 0 {
                let diff = (f64::from(cd) - dq.duration_secs).abs();
                if diff > 25.0 && !(title_sim >= 0.90 && (!known_artist || art_sim >= 0.85)) {
                    return false;
                }
            }
        }
    }

    // Gate 4: Synced LRC / Plain Lyrics Quality & Timestamp Sanity Gate
    if cand.is_synced {
        let Some(lrc) = cand.synced_lrc.as_deref() else {
            return false;
        };
        if !is_usable_synced_lrc_for_duration(lrc, dq.duration_ms) {
            return false;
        }
    } else {
        let Some(plain) = cand.plain_lyrics.as_deref() else {
            return false;
        };
        if !is_usable_plain_lyrics(plain) {
            return false;
        }
    }

    true
}

#[cfg(test)]
pub(crate) fn score_candidate(
    cand_title: &str,
    cand_artist: &str,
    cand_dur_secs: Option<u32>,
    is_synced: bool,
    target_title: &str,
    target_artist: &str,
    target_dur_secs: f64,
) -> f64 {
    let title_sim = text_similarity(cand_title, target_title);
    score_candidate_with_sim(
        title_sim,
        cand_artist,
        cand_dur_secs,
        is_synced,
        target_artist,
        target_dur_secs,
    )
}

pub(crate) fn score_candidate_with_sim(
    title_sim: f64,
    cand_artist: &str,
    cand_dur_secs: Option<u32>,
    is_synced: bool,
    target_artist: &str,
    target_dur_secs: f64,
) -> f64 {
    let artist_score = if target_artist.is_empty() || is_unknown_artist(target_artist) {
        15.0
    } else {
        artist_similarity(cand_artist, target_artist) * 30.0
    };

    let dur_score = if target_dur_secs > 0.0 {
        if let Some(cd) = cand_dur_secs {
            if cd > 0 {
                let diff = (f64::from(cd) - target_dur_secs).abs();
                if diff <= 3.0 {
                    25.0
                } else if diff <= 5.0 {
                    20.0
                } else if diff <= 10.0 {
                    10.0
                } else if diff <= 15.0 {
                    0.0
                } else if diff <= 30.0 {
                    -((diff - 15.0) * 1.5)
                } else {
                    -((diff - 15.0) * 1.8).min(32.0)
                }
            } else {
                0.0
            }
        } else {
            0.0
        }
    } else {
        0.0
    };

    let synced_bonus = if is_synced { 18.0 } else { 0.0 };
    (title_sim * 50.0) + artist_score + dur_score + synced_bonus
}
