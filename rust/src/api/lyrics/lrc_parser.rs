use super::{LyricLine, LyricsResult};
use crate::api::translit::transliterate_text;

pub(crate) const MAX_LRC_BYTES: usize = 512 * 1024; // 512 KiB

pub(crate) fn is_offset_tag(trimmed: &str) -> Option<&str> {
    if trimmed.len() >= 9
        && trimmed.is_char_boundary(8)
        && trimmed.as_bytes()[..8].eq_ignore_ascii_case(b"[offset:")
        && trimmed.ends_with(']')
    {
        trimmed.get(8..trimmed.len() - 1)
    } else {
        None
    }
}

pub(crate) fn parse_lrc(lrc_text: &str) -> Vec<LyricLine> {
    if lrc_text.len() > MAX_LRC_BYTES {
        return Vec::new();
    }
    let clean_text = lrc_text.strip_prefix('\u{FEFF}').unwrap_or(lrc_text);
    let mut global_offset_ms: i64 = 0;

    for raw_line in clean_text.lines() {
        let trimmed = raw_line.trim();
        if let Some(val) = is_offset_tag(trimmed) {
            if let Ok(offset) = val.trim().parse::<i64>() {
                global_offset_ms = offset.clamp(-600_000, 600_000);
            }
        }
    }

    let mut lines = Vec::new();

    for raw_line in clean_text.lines() {
        let trimmed = raw_line.trim();
        if trimmed.is_empty() || is_offset_tag(trimmed).is_some() {
            continue;
        }

        let mut timestamps = Vec::new();
        let mut text_start = 0;

        while text_start < trimmed.len() && trimmed.as_bytes()[text_start] == b'[' {
            let Some(rest) = trimmed.get(text_start..) else {
                break;
            };
            if let Some(close_idx) = rest.find(']') {
                if let Some(tag_content) = rest.get(1..close_idx) {
                    if let Some(time_ms) = parse_timestamp(tag_content) {
                        timestamps.push(time_ms);
                    }
                }
                text_start += close_idx + 1;
            } else {
                break;
            }
        }

        if timestamps.is_empty() {
            continue;
        }

        let raw_line_text = trimmed.get(text_start..).unwrap_or("").trim();
        let mut line_text = strip_inline_word_timestamps(raw_line_text);
        if line_text.is_empty() {
            line_text = "♪".to_string();
        }

        for time_ms in timestamps {
            let adjusted_time = time_ms.saturating_add(global_offset_ms).max(0);
            let transliterated = if line_text == "♪" {
                None
            } else {
                transliterate_text(&line_text)
            };
            lines.push(LyricLine {
                time_ms: adjusted_time,
                text: line_text.clone(),
                transliterated,
            });
        }
    }

    lines.sort_by_key(|l| l.time_ms);
    lines
}

pub(crate) fn parse_timestamp(tag: &str) -> Option<i64> {
    let mut parts = tag.split(':');
    let min_str = parts.next()?;
    let sec_str = parts.next()?;
    if parts.next().is_some() {
        return None;
    }

    let minutes: i64 = min_str.trim().parse().ok()?;
    if !(0..=600).contains(&minutes) {
        return None;
    }
    let mut sec_parts = sec_str.split(&['.', ','][..]);
    let seconds: i64 = sec_parts.next()?.trim().parse().ok()?;
    if !(0..=59).contains(&seconds) {
        return None;
    }

    let millis: i64 = if let Some(ms_str) = sec_parts.next() {
        let trimmed = ms_str.trim();
        if trimmed.len() == 1 {
            trimmed.parse::<i64>().ok()?.checked_mul(100)?
        } else if trimmed.len() == 2 {
            trimmed.parse::<i64>().ok()?.checked_mul(10)?
        } else if trimmed.len() == 3 {
            trimmed.parse::<i64>().ok()?
        } else {
            0
        }
    } else {
        0
    };

    minutes
        .checked_mul(60)?
        .checked_add(seconds)?
        .checked_mul(1000)?
        .checked_add(millis)
}

/// Strips enhanced-LRC inline word timestamps like `<00:12.40>` or `<1:05.120>`
/// while preserving non-timestamp angle brackets.
pub(crate) fn strip_inline_word_timestamps(line: &str) -> String {
    if !line.contains('<') {
        return line.trim().to_string();
    }
    let mut out = String::with_capacity(line.len());
    let mut cursor = 0usize;
    while cursor < line.len() {
        let rest = &line[cursor..];
        let Some(lt_rel) = rest.find('<') else {
            out.push_str(rest);
            break;
        };
        out.push_str(&rest[..lt_rel]);
        let tag_start = cursor + lt_rel;
        if let Some(gt_rel) = line[tag_start + 1..].find('>') {
            let inner = &line[tag_start + 1..tag_start + 1 + gt_rel];
            if parse_timestamp(inner).is_some() {
                cursor = tag_start + 1 + gt_rel + 1;
                continue;
            }
        }
        out.push('<');
        cursor = tag_start + 1;
    }

    // Collapse duplicate spaces left behind by stripped tags without altering CJK spacing.
    let mut normalized = String::with_capacity(out.len());
    let mut prev_space = false;
    for ch in out.trim().chars() {
        if ch.is_whitespace() {
            if !prev_space {
                normalized.push(' ');
                prev_space = true;
            }
        } else {
            normalized.push(ch);
            prev_space = false;
        }
    }
    normalized
}

pub(crate) fn build_lyrics_result_from_text(
    track_id: i64,
    text: &str,
    source: &str,
) -> Option<LyricsResult> {
    let clean_text = text.strip_prefix('\u{FEFF}').unwrap_or(text);
    if clean_text.trim().is_empty() || clean_text.len() > MAX_LRC_BYTES {
        return None;
    }
    let lines = parse_lrc(clean_text);
    let is_synced = !lines.is_empty();
    Some(LyricsResult {
        track_id,
        lines: if is_synced { lines } else { Vec::new() },
        plain_text: if is_synced {
            None
        } else {
            Some(clean_text.trim().to_string())
        },
        is_synced,
        is_instrumental: false,
        source: source.to_string(),
    })
}

pub(crate) fn is_usable_synced_lrc(lrc: &str) -> bool {
    is_usable_synced_lrc_for_duration(lrc, 0)
}

pub(crate) fn is_usable_synced_lrc_for_duration(lrc: &str, track_duration_ms: i64) -> bool {
    let trimmed = lrc.strip_prefix('\u{FEFF}').unwrap_or(lrc).trim();
    if trimmed.is_empty() || trimmed.len() > MAX_LRC_BYTES {
        return false;
    }
    if is_instrumental_placeholder(trimmed) {
        return false;
    }
    let lines = parse_lrc(trimmed);
    let meaningful: Vec<&LyricLine> = lines
        .iter()
        .filter(|l| {
            let t = l.text.trim();
            !t.is_empty() && t != "♪" && !is_credit_only_line(t)
        })
        .collect();
    if meaningful.len() < 3 {
        return false;
    }
    if track_duration_ms > 0 {
        if let Some(first) = meaningful.first() {
            if first.time_ms >= track_duration_ms {
                return false;
            }
        }
    }
    true
}

pub(crate) fn is_usable_plain_lyrics(text: &str) -> bool {
    let trimmed = text.strip_prefix('\u{FEFF}').unwrap_or(text).trim();
    if trimmed.is_empty() || trimmed.len() > MAX_LRC_BYTES {
        return false;
    }
    if is_instrumental_placeholder(trimmed) {
        return false;
    }
    let meaningful = trimmed
        .lines()
        .map(strip_lrc_timestamps)
        .map(str::trim)
        .filter(|l| !l.is_empty() && *l != "♪" && !is_credit_only_line(l))
        .count();
    meaningful >= 3
}

pub(crate) fn is_instrumental_placeholder(text: &str) -> bool {
    let lower = text.to_lowercase();
    let markers = [
        "纯音乐",
        "请欣赏",
        "敬请欣赏",
        "pure music",
        "no lyrics",
        "instrumental only",
        "this song is an instrumental",
        "[instrumental]",
        "(instrumental)",
        "instrumental track",
    ];
    if markers.iter().any(|m| lower.contains(m)) {
        let non_empty_lines = text
            .lines()
            .filter(|l| !strip_lrc_timestamps(l).trim().is_empty())
            .count();
        return non_empty_lines <= 5;
    }
    false
}

pub(crate) fn is_credit_only_line(line: &str) -> bool {
    let trimmed = line.trim();
    const CREDIT_PREFIXES: &[&str] = &[
        "作词",
        "作曲",
        "编曲",
        "制作人",
        "混音",
        "母带",
        "作詞",
        "編曲",
    ];
    CREDIT_PREFIXES.iter().any(|p| trimmed.starts_with(p))
}

pub(crate) fn strip_lrc_timestamps(line: &str) -> &str {
    let mut rest = line.trim();
    while rest.starts_with('[') {
        if let Some(end) = rest.find(']') {
            rest = rest[end + 1..].trim_start();
        } else {
            break;
        }
    }
    rest
}

pub(crate) fn build_lyrics_preview(synced: Option<&str>, plain: Option<&str>) -> String {
    let source_text = synced.or(plain).unwrap_or("");
    let mut picked = Vec::new();
    for raw in source_text.lines() {
        let clean = strip_lrc_timestamps(raw).trim();
        if clean.is_empty() || clean == "♪" || is_credit_only_line(clean) {
            continue;
        }
        picked.push(clean);
        if picked.len() >= 2 {
            break;
        }
    }
    let joined = picked.join(" / ");
    if joined.chars().count() > 140 {
        let truncated: String = joined.chars().take(137).collect();
        format!("{truncated}...")
    } else {
        joined
    }
}

// ============================================================================
// Stage 2: LRCLIB
// ============================================================================
