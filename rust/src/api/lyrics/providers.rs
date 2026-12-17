use super::bulk_http::{self, ProviderSend};
use super::cache::is_cancelled;
use super::lrc_parser::{
    build_lyrics_preview, is_credit_only_line, is_instrumental_placeholder, is_usable_plain_lyrics,
    is_usable_synced_lrc, strip_lrc_timestamps, MAX_LRC_BYTES,
};
use super::normalize::{
    best_title_similarity, build_fallback_search_queries, decompose_query_parts,
    normalize_for_match, passes_auto_match_gates, sanitize_lyrics_param, score_candidate_with_sim,
    DecomposedQuery, ScoredCandidate, HIGH_CONFIDENCE_SYNCED_SCORE, MIN_AUTO_MATCH_SCORE,
};
use super::LyricsCandidateDto;
use crate::api::library::Track;
use crate::online_http::ConsentRequest;
use serde::Deserialize;
use std::collections::HashSet;
use std::io::Read;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const MAX_HTTP_RESPONSE_BYTES: u64 = 2 * 1024 * 1024; // 2 MiB
const CONNECT_TIMEOUT_MS: u64 = 2_500;
const REQUEST_TIMEOUT_MS: u64 = 4_000;
const CIRCUIT_BREAKER_THRESHOLD: u32 = 3;
pub(crate) const CIRCUIT_BREAKER_COOLDOWN_SECS: u64 = 5 * 60; // 5 minutes
const MUSIXMATCH_TOKEN_TTL_SECS: u64 = 20 * 60;

const LIRVELO_USER_AGENT: &str = concat!(
    "Lirvelo/",
    env!("CARGO_PKG_VERSION"),
    " (https://github.com/BoynuzluKitsune/Lirvelo)"
);
const BROWSER_USER_AGENT: &str =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36";
const NETEASE_REFERER: &str = "https://music.163.com/";
const QQ_MUSIC_REFERER: &str = "https://y.qq.com/";
const MUSIXMATCH_APP_ID: &str = "web-desktop-app-v1.0";

static MUSIXMATCH_TOKEN_CACHE: OnceLock<Mutex<Option<(String, Instant)>>> = OnceLock::new();
static SHARED_HTTP_CLIENT: OnceLock<Result<reqwest::blocking::Client, String>> = OnceLock::new();

#[flutter_rust_bridge::frb(ignore)]
#[derive(Debug, Clone, Copy)]
pub(crate) enum ProviderId {
    Lrclib = 0,
    Kugou = 1,
    Netease = 2,
    QqMusic = 3,
    Musixmatch = 4,
    Genius = 5,
}

pub(crate) static PROVIDER_COOLDOWN_UNTIL: [AtomicU64; 6] = [
    AtomicU64::new(0),
    AtomicU64::new(0),
    AtomicU64::new(0),
    AtomicU64::new(0),
    AtomicU64::new(0),
    AtomicU64::new(0),
];

pub(crate) static PROVIDER_FAILURE_STREAK: [AtomicU32; 6] = [
    AtomicU32::new(0),
    AtomicU32::new(0),
    AtomicU32::new(0),
    AtomicU32::new(0),
    AtomicU32::new(0),
    AtomicU32::new(0),
];

pub(crate) fn now_epoch_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

pub(crate) fn is_provider_in_cooldown_at(provider: ProviderId, now_secs: u64) -> bool {
    PROVIDER_COOLDOWN_UNTIL[provider as usize].load(Ordering::Relaxed) > now_secs
}

pub(crate) fn trigger_provider_cooldown_at(
    provider: ProviderId,
    now_secs: u64,
    duration_secs: u64,
) {
    let until = now_secs.saturating_add(duration_secs);
    PROVIDER_COOLDOWN_UNTIL[provider as usize].fetch_max(until, Ordering::Relaxed);
}

pub(crate) fn is_provider_in_cooldown(provider: ProviderId) -> bool {
    let cooling = is_provider_in_cooldown_at(provider, now_epoch_secs());
    if cooling {
        bulk_http::mark_transient();
    }
    cooling
}

/// Records a consecutive failure (timeout, network error, 429/403/5xx, or captcha)
/// for [provider]. After [CIRCUIT_BREAKER_THRESHOLD] (3) consecutive failures,
/// trips a 5-minute cooldown and resets the streak counter.
pub(crate) fn record_provider_failure_at(provider: ProviderId, now_secs: u64) -> bool {
    let idx = provider as usize;
    let streak = PROVIDER_FAILURE_STREAK[idx].fetch_add(1, Ordering::Relaxed) + 1;
    if streak >= CIRCUIT_BREAKER_THRESHOLD {
        PROVIDER_FAILURE_STREAK[idx].store(0, Ordering::Relaxed);
        trigger_provider_cooldown_at(provider, now_secs, CIRCUIT_BREAKER_COOLDOWN_SECS);
        return true;
    }
    false
}

pub(crate) fn record_provider_failure(provider: ProviderId) {
    if bulk_http::active() {
        bulk_http::mark_transient();
    } else {
        let _ = record_provider_failure_at(provider, now_epoch_secs());
    }
}

pub(crate) fn record_provider_success(provider: ProviderId) {
    PROVIDER_FAILURE_STREAK[provider as usize].store(0, Ordering::Relaxed);
}

pub(crate) fn note_http_status_at(
    provider: ProviderId,
    status: reqwest::StatusCode,
    now_secs: u64,
) {
    let code = status.as_u16();
    if code == 429 || code == 403 || status.is_server_error() {
        let _ = record_provider_failure_at(provider, now_secs);
    } else if status.is_success() || code == 404 {
        record_provider_success(provider);
    }
}

pub(crate) fn parse_retry_after_secs(raw: &str) -> Option<u64> {
    raw.trim().parse::<u64>().ok().map(|s| s.clamp(5, 600))
}

pub(crate) fn note_http_status(provider: ProviderId, status: reqwest::StatusCode) {
    note_http_status_at(provider, status, now_epoch_secs());
}

fn note_http_response(provider: ProviderId, resp: &reqwest::blocking::Response) {
    if resp.status().as_u16() == 429 {
        let retry_secs = resp
            .headers()
            .get(reqwest::header::RETRY_AFTER)
            .and_then(|v| v.to_str().ok())
            .and_then(parse_retry_after_secs)
            .unwrap_or(60);
        trigger_provider_cooldown_at(provider, now_epoch_secs(), retry_secs);
        return;
    }
    note_http_status(provider, resp.status());
}

/// Searches LRCLIB, KuGou, NetEase, QQ Music, Musixmatch, and Genius (manual-only)
/// and returns deduplicated, score-sorted candidates for the in-app manual lyrics picker.
pub(crate) fn search_lyrics_candidates(
    query: String,
    artist: Option<String>,
    duration_secs: Option<u32>,
) -> Result<Vec<LyricsCandidateDto>, String> {
    let raw_query = sanitize_lyrics_param(&query);
    if raw_query.is_empty() {
        return Ok(Vec::new());
    }
    let raw_artist = artist
        .as_deref()
        .map(sanitize_lyrics_param)
        .unwrap_or_default();

    let dur_ms = i64::from(duration_secs.unwrap_or(0)) * 1000;
    let dq = decompose_query_parts(&raw_query, &raw_artist, "", "", dur_ms);

    let client = shared_http_client()?;

    // Run all synced JSON providers + manual-only Genius CONCURRENTLY via std::thread::scope
    let (lrclib_res, kugou_res, netease_res, qq_res, mxm_res, genius_res) =
        std::thread::scope(|s| {
            let h_lrc = s.spawn(|| search_lrclib_candidates(client, &dq, None));
            let h_kg = s.spawn(|| search_kugou_candidates(client, &dq, 3, None));
            let h_ne = s.spawn(|| search_netease_candidates(client, &dq, 3, None));
            let h_qq = s.spawn(|| search_qq_music_candidates(client, &dq, 3, None));
            let h_mxm = s.spawn(|| fetch_musixmatch_candidate(client, &dq, None));
            let h_gen = s.spawn(|| fetch_genius_lyrics(client, &dq));
            (
                h_lrc.join().unwrap_or_default(),
                h_kg.join().unwrap_or_default(),
                h_ne.join().unwrap_or_default(),
                h_qq.join().unwrap_or_default(),
                h_mxm.join().ok().flatten(),
                h_gen.join().ok().flatten(),
            )
        });

    let mut candidates = Vec::new();
    candidates.extend(lrclib_res);
    candidates.extend(kugou_res);
    candidates.extend(netease_res);
    candidates.extend(qq_res);
    if let Some(mxm) = mxm_res {
        candidates.push(mxm);
    }
    if let Some(gen) = genius_res {
        candidates.push(gen);
    }

    // Manual picker shows singable lyrics candidates (exclude instrumental-only markers)
    candidates
        .retain(|c| !c.is_instrumental && (c.synced_lrc.is_some() || c.plain_lyrics.is_some()));

    candidates.sort_by(|a, b| {
        b.score
            .partial_cmp(&a.score)
            .unwrap_or(std::cmp::Ordering::Equal)
    });

    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for c in candidates {
        let key = format!(
            "{}|{}|{}|{}",
            c.source,
            normalize_for_match(&c.title),
            normalize_for_match(&c.artist),
            c.is_synced
        );
        if !seen.insert(key) {
            continue;
        }
        let preview = build_lyrics_preview(c.synced_lrc.as_deref(), c.plain_lyrics.as_deref());
        if preview.is_empty() {
            continue;
        }
        out.push(LyricsCandidateDto {
            source: c.source,
            title: c.title,
            artist: c.artist,
            duration_secs: c.duration_secs,
            is_synced: c.is_synced,
            preview,
            synced_lrc: c.synced_lrc,
            plain_lyrics: c.plain_lyrics,
        });
        if out.len() >= 16 {
            break;
        }
    }

    Ok(out)
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize)]
pub(crate) struct LrclibResponse {
    #[serde(rename = "trackName")]
    pub(crate) track_name: Option<String>,
    #[serde(rename = "artistName")]
    pub(crate) artist_name: Option<String>,
    #[serde(rename = "syncedLyrics")]
    pub(crate) synced_lyrics: Option<String>,
    #[serde(rename = "plainLyrics")]
    pub(crate) plain_lyrics: Option<String>,
    pub(crate) duration: Option<f64>,
    pub(crate) instrumental: Option<bool>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize)]
struct KugouSearchRoot {
    candidates: Option<Vec<KugouCandidate>>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize)]
struct KugouCandidate {
    id: Option<String>,
    accesskey: Option<String>,
    song: Option<String>,
    singer: Option<String>,
    duration: Option<i64>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize)]
struct KugouDownloadRoot {
    content: Option<String>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize)]
struct NeteaseSearchRoot {
    result: Option<NeteaseSearchResult>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize)]
struct NeteaseSearchResult {
    songs: Option<Vec<NeteaseSong>>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize)]
struct NeteaseSong {
    id: i64,
    name: Option<String>,
    artists: Option<Vec<NeteaseArtist>>,
    duration: Option<i64>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize)]
struct NeteaseArtist {
    name: Option<String>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize)]
struct NeteaseLyricRoot {
    lrc: Option<NeteaseLyricBody>,
    nolyric: Option<bool>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize)]
struct NeteaseLyricBody {
    lyric: Option<String>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize)]
struct QqSearchRoot {
    data: Option<QqSearchData>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize)]
struct QqSearchData {
    song: Option<QqSongPage>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize)]
struct QqSongPage {
    list: Option<Vec<QqSongItem>>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize)]
struct QqSongItem {
    songmid: Option<String>,
    songname: Option<String>,
    singer: Option<Vec<QqSinger>>,
    interval: Option<u32>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize)]
struct QqSinger {
    name: Option<String>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize)]
struct QqLyricRoot {
    lyric: Option<String>,
}

pub(crate) fn shared_http_client() -> Result<&'static reqwest::blocking::Client, String> {
    crate::api::simple::require_online_consent()?;
    SHARED_HTTP_CLIENT
        .get_or_init(|| {
            reqwest::blocking::Client::builder()
                .connect_timeout(Duration::from_millis(CONNECT_TIMEOUT_MS))
                .timeout(Duration::from_millis(REQUEST_TIMEOUT_MS))
                .https_only(true)
                .no_proxy()
                .redirect(reqwest::redirect::Policy::custom(|attempt| {
                    if let Err(error) = crate::api::simple::require_online_consent() {
                        return attempt.error(error);
                    }
                    reqwest::redirect::Policy::default().redirect(attempt)
                }))
                .pool_max_idle_per_host(8)
                .user_agent(LIRVELO_USER_AGENT)
                .build()
                .map_err(|e| e.to_string())
        })
        .as_ref()
        .map_err(Clone::clone)
}

pub(crate) fn read_bounded_bytes(resp: reqwest::blocking::Response) -> Option<Vec<u8>> {
    if !resp.status().is_success() {
        return None;
    }
    if resp
        .content_length()
        .is_some_and(|len| len > MAX_HTTP_RESPONSE_BYTES)
    {
        return None;
    }
    let mut buf = Vec::new();
    if resp
        .take(MAX_HTTP_RESPONSE_BYTES + 1)
        .read_to_end(&mut buf)
        .is_err()
    {
        return None;
    }
    if (buf.len() as u64) > MAX_HTTP_RESPONSE_BYTES {
        return None;
    }
    Some(buf)
}

pub(crate) fn read_bounded_json<T: for<'de> Deserialize<'de>>(
    resp: reqwest::blocking::Response,
) -> Option<T> {
    let success = resp.status().is_success();
    let decoded = read_bounded_bytes(resp).and_then(|buf| serde_json::from_slice(&buf).ok());
    if success && decoded.is_none() {
        bulk_http::mark_transient();
    }
    decoded
}

/// Zero-dependency RFC 4648 Base64 decoder (ignores ASCII whitespace).
pub(crate) fn decode_base64(input: &str) -> Option<Vec<u8>> {
    let mut out = Vec::with_capacity((input.len() * 3) / 4);
    let mut quad = [0u8; 4];
    let mut q_len = 0usize;

    for b in input.bytes() {
        if b.is_ascii_whitespace() {
            continue;
        }
        let val = match b {
            b'A'..=b'Z' => b - b'A',
            b'a'..=b'z' => b - b'a' + 26,
            b'0'..=b'9' => b - b'0' + 52,
            b'+' | b'-' => 62,
            b'/' | b'_' => 63,
            b'=' => 64,
            _ => return None,
        };
        quad[q_len] = val;
        q_len += 1;
        if q_len == 4 {
            if quad[0] == 64 || quad[1] == 64 {
                return None;
            }
            out.push((quad[0] << 2) | (quad[1] >> 4));
            if quad[2] != 64 {
                out.push((quad[1] << 4) | (quad[2] >> 2));
                if quad[3] != 64 {
                    out.push((quad[2] << 6) | quad[3]);
                }
            }
            q_len = 0;
        }
    }

    if q_len == 2 {
        out.push((quad[0] << 2) | (quad[1] >> 4));
    } else if q_len == 3 {
        out.push((quad[0] << 2) | (quad[1] >> 4));
        out.push((quad[1] << 4) | (quad[2] >> 2));
    } else if q_len == 1 {
        return None;
    }

    Some(out)
}

// ============================================================================
// Smarter Metadata Normalization, Splitting & Script Variants
// ============================================================================

pub(crate) fn extract_lrclib_candidate(
    item: LrclibResponse,
    dq: &DecomposedQuery,
) -> Option<ScoredCandidate> {
    let title = item
        .track_name
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| dq.clean_title.clone());
    let artist = item
        .artist_name
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| dq.clean_artist.clone());
    let dur = item.duration.filter(|d| *d > 0.0).map(|d| d.round() as u32);
    let title_sim = best_title_similarity(&title, &dq.title_variants);

    if item.instrumental.unwrap_or(false) {
        let score = score_candidate_with_sim(
            title_sim,
            &artist,
            dur,
            false,
            &dq.clean_artist,
            dq.duration_secs,
        );
        return Some(ScoredCandidate {
            source: "lrclib".to_string(),
            title,
            artist,
            duration_secs: dur,
            synced_lrc: None,
            plain_lyrics: None,
            is_synced: false,
            is_instrumental: true,
            score,
        });
    }

    let synced = item.synced_lyrics.filter(|s| is_usable_synced_lrc(s));
    let plain = item
        .plain_lyrics
        .map(|s| s.trim().to_string())
        .filter(|s| is_usable_plain_lyrics(s));

    if synced.is_none() && plain.is_none() {
        return None;
    }

    let is_synced = synced.is_some();
    let score = score_candidate_with_sim(
        title_sim,
        &artist,
        dur,
        is_synced,
        &dq.clean_artist,
        dq.duration_secs,
    );

    Some(ScoredCandidate {
        source: "lrclib".to_string(),
        title,
        artist,
        duration_secs: dur,
        synced_lrc: synced,
        plain_lyrics: plain,
        is_synced,
        is_instrumental: false,
        score,
    })
}

pub(crate) fn fetch_lrclib_exact(
    client: &reqwest::blocking::Client,
    title: &str,
    artist: &str,
    album: &str,
    dq: &DecomposedQuery,
    cancel_flag: Option<&AtomicBool>,
) -> Option<ScoredCandidate> {
    if is_cancelled(cancel_flag)
        || is_provider_in_cooldown(ProviderId::Lrclib)
        || title.is_empty()
        || artist.is_empty()
        || dq.duration_secs <= 0.0
    {
        return None;
    }
    let url = if album.is_empty() {
        format!(
            "https://lrclib.net/api/get?track_name={}&artist_name={}&duration={}",
            urlencode(title),
            urlencode(artist),
            dq.duration_secs.round() as i64
        )
    } else {
        format!(
            "https://lrclib.net/api/get?track_name={}&artist_name={}&album_name={}&duration={}",
            urlencode(title),
            urlencode(artist),
            urlencode(album),
            dq.duration_secs.round() as i64
        )
    };

    let resp = match client.get(&url).send_for(ProviderId::Lrclib) {
        Ok(r) => r,
        Err(_) => {
            record_provider_failure(ProviderId::Lrclib);
            return None;
        }
    };
    note_http_response(ProviderId::Lrclib, &resp);
    let data = read_bounded_json::<LrclibResponse>(resp)?;
    extract_lrclib_candidate(data, dq)
}

pub(crate) fn search_lrclib_candidates(
    client: &reqwest::blocking::Client,
    dq: &DecomposedQuery,
    cancel_flag: Option<&AtomicBool>,
) -> Vec<ScoredCandidate> {
    if is_cancelled(cancel_flag) || is_provider_in_cooldown(ProviderId::Lrclib) {
        return Vec::new();
    }

    let mut urls = Vec::new();
    if !dq.clean_title.is_empty() && !dq.clean_artist.is_empty() {
        urls.push(format!(
            "https://lrclib.net/api/search?track_name={}&artist_name={}",
            urlencode(&dq.clean_title),
            urlencode(&dq.clean_artist)
        ));
    }
    let combined = format!("{} {}", dq.clean_artist, dq.clean_title)
        .trim()
        .to_string();
    if !combined.is_empty() {
        urls.push(format!(
            "https://lrclib.net/api/search?q={}",
            urlencode(&combined)
        ));
    }

    let mut out = Vec::new();
    for url in urls {
        if is_cancelled(cancel_flag) || is_provider_in_cooldown(ProviderId::Lrclib) {
            return out;
        }
        match client.get(&url).send_for(ProviderId::Lrclib) {
            Ok(resp) => {
                note_http_response(ProviderId::Lrclib, &resp);
                if let Some(items) = read_bounded_json::<Vec<LrclibResponse>>(resp) {
                    for item in items.into_iter().take(12) {
                        if let Some(cand) = extract_lrclib_candidate(item, dq) {
                            out.push(cand);
                        }
                    }
                }
            }
            Err(_) => {
                record_provider_failure(ProviderId::Lrclib);
            }
        }
        if out
            .iter()
            .any(|c| c.is_synced && c.score >= HIGH_CONFIDENCE_SYNCED_SCORE)
        {
            return out;
        }
    }

    // Fallback: title-only search + CJK/Romaji variants (critical when artist tag is a channel/wrong)
    for variant in dq.title_variants.iter().take(3) {
        if variant.is_empty()
            || is_cancelled(cancel_flag)
            || is_provider_in_cooldown(ProviderId::Lrclib)
        {
            continue;
        }
        let q_url = format!("https://lrclib.net/api/search?q={}", urlencode(variant));
        match client.get(&q_url).send_for(ProviderId::Lrclib) {
            Ok(resp) => {
                note_http_response(ProviderId::Lrclib, &resp);
                if let Some(items) = read_bounded_json::<Vec<LrclibResponse>>(resp) {
                    for item in items.into_iter().take(10) {
                        if let Some(cand) = extract_lrclib_candidate(item, dq) {
                            out.push(cand);
                        }
                    }
                }
            }
            Err(_) => {
                record_provider_failure(ProviderId::Lrclib);
            }
        }
        if out
            .iter()
            .any(|c| c.is_synced && c.score >= HIGH_CONFIDENCE_SYNCED_SCORE)
        {
            break;
        }
    }

    out
}

// ============================================================================
// Stage 3: KuGou Music (Synced LRC)
// ============================================================================

pub(crate) fn search_kugou_candidates(
    client: &reqwest::blocking::Client,
    dq: &DecomposedQuery,
    max_downloads: usize,
    cancel_flag: Option<&AtomicBool>,
) -> Vec<ScoredCandidate> {
    if is_cancelled(cancel_flag) || is_provider_in_cooldown(ProviderId::Kugou) {
        return Vec::new();
    }

    let mut keywords = Vec::new();
    let primary = format!("{} {}", dq.clean_artist, dq.clean_title)
        .trim()
        .to_string();
    if !primary.is_empty() {
        keywords.push(primary);
    }
    for v in dq.title_variants.iter().skip(1).take(2) {
        let alt = format!("{} {v}", dq.clean_artist).trim().to_string();
        if !alt.is_empty() && !keywords.contains(&alt) {
            keywords.push(alt);
        }
    }

    let mut out = Vec::new();
    for keyword in keywords {
        if is_cancelled(cancel_flag) || is_provider_in_cooldown(ProviderId::Kugou) {
            return out;
        }
        let url = if dq.duration_ms > 0 {
            format!(
                "https://lyrics.kugou.com/search?ver=1&man=yes&client=pc&keyword={}&duration={}",
                urlencode(&keyword),
                dq.duration_ms
            )
        } else {
            format!(
                "https://lyrics.kugou.com/search?ver=1&man=yes&client=pc&keyword={}",
                urlencode(&keyword)
            )
        };

        let resp = match client
            .get(&url)
            .header("User-Agent", BROWSER_USER_AGENT)
            .send_for(ProviderId::Kugou)
        {
            Ok(r) => r,
            Err(_) => {
                record_provider_failure(ProviderId::Kugou);
                continue;
            }
        };
        note_http_status(ProviderId::Kugou, resp.status());
        let Some(root) = read_bounded_json::<KugouSearchRoot>(resp) else {
            continue;
        };
        let list = root.candidates.unwrap_or_default();
        if list.is_empty() {
            continue;
        }

        let mut ranked: Vec<(f64, String, String, String, String, Option<u32>)> = list
            .into_iter()
            .filter_map(|c| {
                let id = c.id?.trim().to_string();
                let accesskey = c.accesskey?.trim().to_string();
                if id.is_empty() || accesskey.is_empty() {
                    return None;
                }
                let song = c
                    .song
                    .filter(|s| !s.trim().is_empty())
                    .unwrap_or_else(|| dq.clean_title.clone());
                let singer = c.singer.unwrap_or_default().trim().to_string();
                let dur_secs = c.duration.filter(|ms| *ms > 0).map(|ms| (ms / 1000) as u32);
                let sim = best_title_similarity(&song, &dq.title_variants);
                let meta_score = score_candidate_with_sim(
                    sim,
                    &singer,
                    dur_secs,
                    false,
                    &dq.clean_artist,
                    dq.duration_secs,
                );
                Some((meta_score, id, accesskey, song, singer, dur_secs))
            })
            .collect();

        ranked.sort_by(|a, b| b.0.partial_cmp(&a.0).unwrap_or(std::cmp::Ordering::Equal));

        for (meta_score, id, accesskey, song, singer, dur_secs) in
            ranked.into_iter().take(max_downloads)
        {
            if meta_score < 12.0
                || is_cancelled(cancel_flag)
                || is_provider_in_cooldown(ProviderId::Kugou)
            {
                continue;
            }
            let dl_url = format!(
                "https://lyrics.kugou.com/download?ver=1&client=pc&id={}&accesskey={}&fmt=lrc&charset=utf8",
                urlencode(&id),
                urlencode(&accesskey)
            );
            let dl_resp = match client
                .get(&dl_url)
                .header("User-Agent", BROWSER_USER_AGENT)
                .send_for(ProviderId::Kugou)
            {
                Ok(r) => r,
                Err(_) => {
                    record_provider_failure(ProviderId::Kugou);
                    continue;
                }
            };
            note_http_status(ProviderId::Kugou, dl_resp.status());
            let Some(dl_root) = read_bounded_json::<KugouDownloadRoot>(dl_resp) else {
                continue;
            };
            let Some(b64) = dl_root.content else {
                continue;
            };
            let Some(decoded_bytes) = decode_base64(&b64) else {
                continue;
            };
            let Ok(raw_utf8) = String::from_utf8(decoded_bytes) else {
                continue;
            };
            let lrc = raw_utf8
                .strip_prefix('\u{FEFF}')
                .unwrap_or(&raw_utf8)
                .trim()
                .to_string();
            if lrc.is_empty() || lrc.len() > MAX_LRC_BYTES {
                continue;
            }
            if is_instrumental_placeholder(&lrc) {
                let sim = best_title_similarity(&song, &dq.title_variants);
                let score = score_candidate_with_sim(
                    sim,
                    &singer,
                    dur_secs,
                    false,
                    &dq.clean_artist,
                    dq.duration_secs,
                );
                out.push(ScoredCandidate {
                    source: "kugou".to_string(),
                    title: song,
                    artist: singer,
                    duration_secs: dur_secs,
                    synced_lrc: None,
                    plain_lyrics: None,
                    is_synced: false,
                    is_instrumental: true,
                    score,
                });
                continue;
            }
            let is_synced = is_usable_synced_lrc(&lrc);
            if !is_synced {
                continue;
            }
            let sim = best_title_similarity(&song, &dq.title_variants);
            let final_score = score_candidate_with_sim(
                sim,
                &singer,
                dur_secs,
                true,
                &dq.clean_artist,
                dq.duration_secs,
            );
            out.push(ScoredCandidate {
                source: "kugou".to_string(),
                title: song,
                artist: singer,
                duration_secs: dur_secs,
                synced_lrc: Some(lrc),
                plain_lyrics: None,
                is_synced: true,
                is_instrumental: false,
                score: final_score,
            });
        }

        if out
            .iter()
            .any(|c| c.is_synced && c.score >= HIGH_CONFIDENCE_SYNCED_SCORE)
        {
            break;
        }
    }

    out
}

// ============================================================================
// Stage 4: NetEase Cloud Music (POST Search + Synced LRC)
// ============================================================================

pub(crate) fn search_netease_candidates(
    client: &reqwest::blocking::Client,
    dq: &DecomposedQuery,
    max_lyric_fetches: usize,
    cancel_flag: Option<&AtomicBool>,
) -> Vec<ScoredCandidate> {
    if is_cancelled(cancel_flag) || is_provider_in_cooldown(ProviderId::Netease) {
        return Vec::new();
    }

    let mut queries = Vec::new();
    let primary = format!("{} {}", dq.clean_title, dq.clean_artist)
        .trim()
        .to_string();
    if !primary.is_empty() {
        queries.push(primary);
    }
    for v in dq.title_variants.iter().skip(1).take(2) {
        let alt = format!("{v} {}", dq.clean_artist).trim().to_string();
        if !alt.is_empty() && !queries.contains(&alt) {
            queries.push(alt);
        }
    }
    if queries.is_empty() {
        return Vec::new();
    }

    let mut out = Vec::new();
    let mut fetched_song_ids = HashSet::new();

    for query in queries {
        if is_cancelled(cancel_flag) || is_provider_in_cooldown(ProviderId::Netease) {
            return out;
        }
        let form_body = format!("s={}&type=1&limit=8&offset=0", urlencode(&query));
        let resp = match client
            .post("https://music.163.com/api/search/get")
            .header("Referer", NETEASE_REFERER)
            .header("User-Agent", BROWSER_USER_AGENT)
            .header("Cookie", "os=pc")
            .header("Content-Type", "application/x-www-form-urlencoded")
            .body(form_body)
            .send_for(ProviderId::Netease)
        {
            Ok(r) => r,
            Err(_) => {
                record_provider_failure(ProviderId::Netease);
                continue;
            }
        };
        note_http_status(ProviderId::Netease, resp.status());

        let Some(root) = read_bounded_json::<NeteaseSearchRoot>(resp) else {
            continue;
        };
        let songs = root.result.and_then(|r| r.songs).unwrap_or_default();
        if songs.is_empty() {
            continue;
        }

        let mut ranked_songs: Vec<(f64, i64, String, String, Option<u32>)> = songs
            .into_iter()
            .filter_map(|song| {
                let name = song.name?.trim().to_string();
                if name.is_empty() {
                    return None;
                }
                let artist_str = song
                    .artists
                    .unwrap_or_default()
                    .into_iter()
                    .filter_map(|a| a.name)
                    .map(|n| n.trim().to_string())
                    .filter(|n| !n.is_empty())
                    .collect::<Vec<_>>()
                    .join(", ");
                let dur_secs = song
                    .duration
                    .filter(|ms| *ms > 0)
                    .map(|ms| (ms / 1000) as u32);
                let sim = best_title_similarity(&name, &dq.title_variants);
                let meta_score = score_candidate_with_sim(
                    sim,
                    &artist_str,
                    dur_secs,
                    false,
                    &dq.clean_artist,
                    dq.duration_secs,
                );
                Some((meta_score, song.id, name, artist_str, dur_secs))
            })
            .collect();

        ranked_songs.sort_by(|a, b| b.0.partial_cmp(&a.0).unwrap_or(std::cmp::Ordering::Equal));

        for (meta_score, song_id, title, artist, dur_secs) in
            ranked_songs.into_iter().take(max_lyric_fetches)
        {
            if meta_score < 12.0
                || !fetched_song_ids.insert(song_id)
                || is_cancelled(cancel_flag)
                || is_provider_in_cooldown(ProviderId::Netease)
            {
                continue;
            }
            let lyric_url =
                format!("https://music.163.com/api/song/lyric?id={song_id}&lv=1&kv=1&tv=-1");
            let lresp = match client
                .get(&lyric_url)
                .header("Referer", NETEASE_REFERER)
                .header("User-Agent", BROWSER_USER_AGENT)
                .header("Cookie", "os=pc")
                .send_for(ProviderId::Netease)
            {
                Ok(r) => r,
                Err(_) => {
                    record_provider_failure(ProviderId::Netease);
                    continue;
                }
            };
            note_http_status(ProviderId::Netease, lresp.status());
            let Some(lroot) = read_bounded_json::<NeteaseLyricRoot>(lresp) else {
                continue;
            };
            if lroot.nolyric.unwrap_or(false) {
                let sim = best_title_similarity(&title, &dq.title_variants);
                let score = score_candidate_with_sim(
                    sim,
                    &artist,
                    dur_secs,
                    false,
                    &dq.clean_artist,
                    dq.duration_secs,
                );
                out.push(ScoredCandidate {
                    source: "netease".to_string(),
                    title,
                    artist,
                    duration_secs: dur_secs,
                    synced_lrc: None,
                    plain_lyrics: None,
                    is_synced: false,
                    is_instrumental: true,
                    score,
                });
                continue;
            }
            let Some(raw_lrc) = lroot.lrc.and_then(|b| b.lyric) else {
                continue;
            };
            let trimmed = raw_lrc.strip_prefix('\u{FEFF}').unwrap_or(&raw_lrc).trim();
            if trimmed.is_empty() || trimmed.len() > MAX_LRC_BYTES {
                continue;
            }
            if is_instrumental_placeholder(trimmed) {
                let sim = best_title_similarity(&title, &dq.title_variants);
                let score = score_candidate_with_sim(
                    sim,
                    &artist,
                    dur_secs,
                    false,
                    &dq.clean_artist,
                    dq.duration_secs,
                );
                out.push(ScoredCandidate {
                    source: "netease".to_string(),
                    title,
                    artist,
                    duration_secs: dur_secs,
                    synced_lrc: None,
                    plain_lyrics: None,
                    is_synced: false,
                    is_instrumental: true,
                    score,
                });
                continue;
            }

            let is_synced = is_usable_synced_lrc(trimmed);
            let (synced_lrc, plain_lyrics) = if is_synced {
                (Some(trimmed.to_string()), None)
            } else {
                let stripped_plain: String = trimmed
                    .lines()
                    .map(strip_lrc_timestamps)
                    .map(str::trim)
                    .filter(|l| !l.is_empty() && !is_credit_only_line(l))
                    .collect::<Vec<_>>()
                    .join("\n");
                if stripped_plain.lines().count() < 2 {
                    continue;
                }
                (None, Some(stripped_plain))
            };

            let sim = best_title_similarity(&title, &dq.title_variants);
            let final_score = score_candidate_with_sim(
                sim,
                &artist,
                dur_secs,
                is_synced,
                &dq.clean_artist,
                dq.duration_secs,
            );
            out.push(ScoredCandidate {
                source: "netease".to_string(),
                title,
                artist,
                duration_secs: dur_secs,
                synced_lrc,
                plain_lyrics,
                is_synced,
                is_instrumental: false,
                score: final_score,
            });
        }

        if out
            .iter()
            .any(|c| c.is_synced && c.score >= HIGH_CONFIDENCE_SYNCED_SCORE)
        {
            break;
        }
    }

    out
}

// ============================================================================
// Stage 4b: QQ Music (Fast JSON Search + Synced LRC with Referer: https://y.qq.com/)
// ============================================================================

/// Decodes a QQ Music lyric field (supports both `nobase64=1` plain LRC and
/// Base64-encoded LRC fallback) and decodes HTML entities.
pub(crate) fn decode_qq_music_lyric_text(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let decoded_utf8 = if !trimmed.contains('[') && !trimmed.contains('\n') {
        if let Some(bytes) = decode_base64(trimmed) {
            String::from_utf8(bytes).ok()?
        } else {
            trimmed.to_string()
        }
    } else {
        trimmed.to_string()
    };
    let no_bom = decoded_utf8
        .strip_prefix('\u{FEFF}')
        .unwrap_or(&decoded_utf8);
    let cleaned = decode_html_entities(no_bom).trim().to_string();
    if cleaned.is_empty() || cleaned.len() > MAX_LRC_BYTES {
        None
    } else {
        Some(cleaned)
    }
}

pub(crate) fn search_qq_music_candidates(
    client: &reqwest::blocking::Client,
    dq: &DecomposedQuery,
    max_downloads: usize,
    cancel_flag: Option<&AtomicBool>,
) -> Vec<ScoredCandidate> {
    if is_cancelled(cancel_flag) || is_provider_in_cooldown(ProviderId::QqMusic) {
        return Vec::new();
    }

    let mut queries = Vec::new();
    let primary = format!("{} {}", dq.clean_title, dq.clean_artist)
        .trim()
        .to_string();
    if !primary.is_empty() {
        queries.push(primary);
    }
    for v in dq.title_variants.iter().skip(1).take(2) {
        let alt = format!("{v} {}", dq.clean_artist).trim().to_string();
        if !alt.is_empty() && !queries.contains(&alt) {
            queries.push(alt);
        }
    }
    if queries.is_empty() {
        return Vec::new();
    }

    let mut out = Vec::new();
    let mut fetched_mids = HashSet::new();

    for query in queries {
        if is_cancelled(cancel_flag) || is_provider_in_cooldown(ProviderId::QqMusic) {
            return out;
        }
        let search_url = format!(
            "https://c.y.qq.com/soso/fcgi-bin/client_search_cp?w={}&p=1&n=6&format=json",
            urlencode(&query)
        );
        let resp = match client
            .get(&search_url)
            .header("Referer", QQ_MUSIC_REFERER)
            .header("User-Agent", BROWSER_USER_AGENT)
            .send_for(ProviderId::QqMusic)
        {
            Ok(r) => r,
            Err(_) => {
                record_provider_failure(ProviderId::QqMusic);
                continue;
            }
        };
        note_http_status(ProviderId::QqMusic, resp.status());
        let Some(root) = read_bounded_json::<QqSearchRoot>(resp) else {
            continue;
        };
        let list = root
            .data
            .and_then(|d| d.song)
            .and_then(|s| s.list)
            .unwrap_or_default();
        if list.is_empty() {
            continue;
        }

        let mut ranked: Vec<(f64, String, String, String, Option<u32>)> = list
            .into_iter()
            .filter_map(|song| {
                let mid = song.songmid?.trim().to_string();
                let name = song.songname?.trim().to_string();
                if mid.is_empty() || name.is_empty() {
                    return None;
                }
                let artist_str = song
                    .singer
                    .unwrap_or_default()
                    .into_iter()
                    .filter_map(|s| s.name)
                    .map(|n| n.trim().to_string())
                    .filter(|n| !n.is_empty())
                    .collect::<Vec<_>>()
                    .join(", ");
                let dur_secs = song.interval.filter(|s| *s > 0);
                let sim = best_title_similarity(&name, &dq.title_variants);
                let meta_score = score_candidate_with_sim(
                    sim,
                    &artist_str,
                    dur_secs,
                    false,
                    &dq.clean_artist,
                    dq.duration_secs,
                );
                Some((meta_score, mid, name, artist_str, dur_secs))
            })
            .collect();

        ranked.sort_by(|a, b| b.0.partial_cmp(&a.0).unwrap_or(std::cmp::Ordering::Equal));

        for (meta_score, mid, title, artist, dur_secs) in ranked.into_iter().take(max_downloads) {
            if meta_score < 12.0
                || !fetched_mids.insert(mid.clone())
                || is_cancelled(cancel_flag)
                || is_provider_in_cooldown(ProviderId::QqMusic)
            {
                continue;
            }
            let lyric_url = format!(
                "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?songmid={}&format=json&nobase64=1",
                urlencode(&mid)
            );
            let lresp = match client
                .get(&lyric_url)
                .header("Referer", QQ_MUSIC_REFERER)
                .header("User-Agent", BROWSER_USER_AGENT)
                .send_for(ProviderId::QqMusic)
            {
                Ok(r) => r,
                Err(_) => {
                    record_provider_failure(ProviderId::QqMusic);
                    continue;
                }
            };
            note_http_status(ProviderId::QqMusic, lresp.status());
            let Some(lroot) = read_bounded_json::<QqLyricRoot>(lresp) else {
                continue;
            };
            let Some(raw_lyric) = lroot.lyric.as_deref() else {
                continue;
            };
            let Some(lrc) = decode_qq_music_lyric_text(raw_lyric) else {
                continue;
            };
            if is_instrumental_placeholder(&lrc) {
                let sim = best_title_similarity(&title, &dq.title_variants);
                let score = score_candidate_with_sim(
                    sim,
                    &artist,
                    dur_secs,
                    false,
                    &dq.clean_artist,
                    dq.duration_secs,
                );
                out.push(ScoredCandidate {
                    source: "qq_music".to_string(),
                    title,
                    artist,
                    duration_secs: dur_secs,
                    synced_lrc: None,
                    plain_lyrics: None,
                    is_synced: false,
                    is_instrumental: true,
                    score,
                });
                continue;
            }
            if !is_usable_synced_lrc(&lrc) {
                continue;
            }
            let sim = best_title_similarity(&title, &dq.title_variants);
            let final_score = score_candidate_with_sim(
                sim,
                &artist,
                dur_secs,
                true,
                &dq.clean_artist,
                dq.duration_secs,
            );
            out.push(ScoredCandidate {
                source: "qq_music".to_string(),
                title,
                artist,
                duration_secs: dur_secs,
                synced_lrc: Some(lrc),
                plain_lyrics: None,
                is_synced: true,
                is_instrumental: false,
                score: final_score,
            });
        }

        if out
            .iter()
            .any(|c| c.is_synced && c.score >= HIGH_CONFIDENCE_SYNCED_SCORE)
        {
            break;
        }
    }

    out
}

// ============================================================================
// Stage 5: Musixmatch Public Desktop API (Cached Token + Synced/Plain)
// ============================================================================

pub(crate) fn get_musixmatch_token(
    client: &reqwest::blocking::Client,
    force_refresh: bool,
) -> Option<String> {
    if is_provider_in_cooldown(ProviderId::Musixmatch) {
        return None;
    }
    let lock = MUSIXMATCH_TOKEN_CACHE.get_or_init(|| Mutex::new(None));
    if !force_refresh {
        if let Ok(guard) = lock.lock() {
            if let Some((tok, fetched_at)) = guard.as_ref() {
                if fetched_at.elapsed() < Duration::from_secs(MUSIXMATCH_TOKEN_TTL_SECS) {
                    return Some(tok.clone());
                }
            }
        }
    }

    let url =
        format!("https://apic-desktop.musixmatch.com/ws/1.1/token.get?app_id={MUSIXMATCH_APP_ID}");
    let resp = match client
        .get(&url)
        .header("User-Agent", BROWSER_USER_AGENT)
        .header("Cookie", "AWSELB=unknown")
        .send_for(ProviderId::Musixmatch)
    {
        Ok(r) => r,
        Err(_) => {
            record_provider_failure(ProviderId::Musixmatch);
            return None;
        }
    };
    note_http_status(ProviderId::Musixmatch, resp.status());
    let json: serde_json::Value = read_bounded_json(resp)?;
    let status = json
        .pointer("/message/header/status_code")
        .and_then(serde_json::Value::as_i64)
        .unwrap_or(0);
    if status == 429 || status == 401 || status == 402 {
        // 401/402/429 in Musixmatch header indicates captcha or rate-limit
        record_provider_failure(ProviderId::Musixmatch);
        return None;
    }
    if status != 200 {
        if status != 404 {
            bulk_http::mark_transient();
        }
        return None;
    }
    let Some(token) = json
        .pointer("/message/body/user_token")
        .and_then(serde_json::Value::as_str)
    else {
        bulk_http::mark_transient();
        return None;
    };
    let token = token.trim().to_string();
    if token.is_empty()
        || token.eq_ignore_ascii_case("UpgradeOnlyUpgradeOnlyUpgradeOnlyUpgradeOnly")
    {
        record_provider_failure(ProviderId::Musixmatch);
        return None;
    }

    if let Ok(mut guard) = lock.lock() {
        *guard = Some((token.clone(), Instant::now()));
    }
    record_provider_success(ProviderId::Musixmatch);
    Some(token)
}

pub(crate) fn invalidate_musixmatch_token() {
    if let Some(lock) = MUSIXMATCH_TOKEN_CACHE.get() {
        if let Ok(mut guard) = lock.lock() {
            *guard = None;
        }
    }
}

pub(crate) fn query_musixmatch_endpoint(
    client: &reqwest::blocking::Client,
    endpoint: &str,
    token: &str,
    dq: &DecomposedQuery,
    cancel_flag: Option<&AtomicBool>,
) -> Option<(i64, serde_json::Value)> {
    if is_cancelled(cancel_flag) || is_provider_in_cooldown(ProviderId::Musixmatch) {
        return None;
    }
    let mut url = format!(
        "https://apic-desktop.musixmatch.com/ws/1.1/{endpoint}?app_id={MUSIXMATCH_APP_ID}&usertoken={}&q_track={}",
        urlencode(token),
        urlencode(&dq.clean_title)
    );
    if !dq.clean_artist.is_empty() {
        url.push_str(&format!("&q_artist={}", urlencode(&dq.clean_artist)));
    }
    if endpoint == "matcher.subtitle.get" {
        url.push_str("&subtitle_format=lrc");
        if dq.duration_secs > 0.0 {
            url.push_str(&format!(
                "&f_subtitle_length={}&f_subtitle_length_max_deviation=5",
                dq.duration_secs.round() as i64
            ));
        }
    }

    let resp = match client
        .get(&url)
        .header("User-Agent", BROWSER_USER_AGENT)
        .header("Cookie", "AWSELB=unknown")
        .send_for(ProviderId::Musixmatch)
    {
        Ok(r) => r,
        Err(_) => {
            record_provider_failure(ProviderId::Musixmatch);
            return None;
        }
    };
    note_http_status(ProviderId::Musixmatch, resp.status());
    let json: serde_json::Value = read_bounded_json(resp)?;
    let status = json
        .pointer("/message/header/status_code")
        .and_then(serde_json::Value::as_i64)
        .unwrap_or(0);
    if status == 429 || status == 402 {
        record_provider_failure(ProviderId::Musixmatch);
    } else if status == 200 || status == 404 {
        record_provider_success(ProviderId::Musixmatch);
    } else {
        bulk_http::mark_transient();
    }
    Some((status, json))
}

pub(crate) fn fetch_musixmatch_candidate(
    client: &reqwest::blocking::Client,
    dq: &DecomposedQuery,
    cancel_flag: Option<&AtomicBool>,
) -> Option<ScoredCandidate> {
    if dq.clean_title.is_empty()
        || is_cancelled(cancel_flag)
        || is_provider_in_cooldown(ProviderId::Musixmatch)
    {
        return None;
    }

    for attempt in 0..2 {
        if is_cancelled(cancel_flag) {
            return None;
        }
        let token = get_musixmatch_token(client, attempt > 0)?;

        // 1. Try synced LRC subtitle
        if let Some((status, json)) =
            query_musixmatch_endpoint(client, "matcher.subtitle.get", &token, dq, cancel_flag)
        {
            if status == 401 {
                invalidate_musixmatch_token();
                record_provider_failure(ProviderId::Musixmatch);
                continue;
            }
            if status == 200 {
                if let Some(body) = json
                    .pointer("/message/body/subtitle/subtitle_body")
                    .and_then(serde_json::Value::as_str)
                {
                    let trimmed = body.trim();
                    if is_usable_synced_lrc(trimmed) {
                        let dur = json
                            .pointer("/message/body/subtitle/subtitle_length")
                            .and_then(serde_json::Value::as_u64)
                            .map(|d| d as u32);
                        let score = score_candidate_with_sim(
                            0.92,
                            &dq.clean_artist,
                            dur,
                            true,
                            &dq.clean_artist,
                            dq.duration_secs,
                        );
                        return Some(ScoredCandidate {
                            source: "musixmatch".to_string(),
                            title: dq.clean_title.clone(),
                            artist: dq.clean_artist.clone(),
                            duration_secs: dur,
                            synced_lrc: Some(trimmed.to_string()),
                            plain_lyrics: None,
                            is_synced: true,
                            is_instrumental: false,
                            score,
                        });
                    }
                }
            }
        }

        // 2. Fallback to plain lyrics
        if let Some((status, json)) =
            query_musixmatch_endpoint(client, "matcher.lyrics.get", &token, dq, cancel_flag)
        {
            if status == 401 {
                invalidate_musixmatch_token();
                record_provider_failure(ProviderId::Musixmatch);
                continue;
            }
            if status == 200 {
                if let Some(body) = json
                    .pointer("/message/body/lyrics/lyrics_body")
                    .and_then(serde_json::Value::as_str)
                {
                    let cleaned: String = body
                        .lines()
                        .take_while(|line| !line.contains("******* This Lyrics is NOT"))
                        .collect::<Vec<_>>()
                        .join("\n")
                        .trim()
                        .to_string();
                    if !cleaned.is_empty() && cleaned.len() <= MAX_LRC_BYTES {
                        return Some(ScoredCandidate {
                            source: "musixmatch".to_string(),
                            title: dq.clean_title.clone(),
                            artist: dq.clean_artist.clone(),
                            duration_secs: None,
                            synced_lrc: None,
                            plain_lyrics: Some(cleaned),
                            is_synced: false,
                            is_instrumental: false,
                            score: 62.0,
                        });
                    }
                }
            }
        }
        break;
    }

    None
}

// ============================================================================
// Manual-Only Fallback: Genius Public Search (Excluded from Auto-Fetch)
// ============================================================================

pub(crate) fn decode_html_entities(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    while let Some(amp_idx) = rest.find('&') {
        out.push_str(&rest[..amp_idx]);
        let after = &rest[amp_idx + 1..];
        if let Some(semi_idx) = after.find(';') {
            if semi_idx <= 10 {
                let entity = &after[..semi_idx];
                let decoded = match entity {
                    "amp" => Some('&'),
                    "lt" => Some('<'),
                    "gt" => Some('>'),
                    "quot" => Some('"'),
                    "apos" => Some('\''),
                    "nbsp" => Some(' '),
                    s if s.starts_with("#x") || s.starts_with("#X") => {
                        u32::from_str_radix(&s[2..], 16)
                            .ok()
                            .and_then(char::from_u32)
                    }
                    s if s.starts_with('#') => s[1..].parse::<u32>().ok().and_then(char::from_u32),
                    _ => None,
                };
                if let Some(ch) = decoded {
                    out.push(ch);
                    rest = &after[semi_idx + 1..];
                    continue;
                }
            }
        }
        out.push('&');
        rest = after;
    }
    out.push_str(rest);
    out
}

/// Extracts plain lyrics text from Genius HTML `data-lyrics-container="true"` blocks.
pub(crate) fn extract_genius_lyrics_from_html(html: &str) -> Option<String> {
    const MARKER: &str = "data-lyrics-container=\"true\"";
    let mut sections = Vec::new();
    let mut search_from = 0usize;

    while let Some(rel_idx) = html[search_from..].find(MARKER) {
        let abs_idx = search_from + rel_idx;
        let Some(open_end_rel) = html[abs_idx..].find('>') else {
            break;
        };
        let content_start = abs_idx + open_end_rel + 1;
        let mut cursor = content_start;
        let mut depth: i32 = 1;

        while cursor < html.len() && depth > 0 {
            let remaining = &html[cursor..];
            let next_lt = remaining.find('<');
            let Some(lt_rel) = next_lt else {
                break;
            };
            let tag_start = cursor + lt_rel;
            let Some(gt_rel) = html[tag_start..].find('>') else {
                break;
            };
            let tag_end = tag_start + gt_rel + 1;
            let tag_inner = html[tag_start + 1..tag_end - 1].trim();
            let lower_tag = tag_inner.to_ascii_lowercase();

            if lower_tag.starts_with("div") && !lower_tag.ends_with('/') {
                depth += 1;
            } else if lower_tag.starts_with("/div") {
                depth -= 1;
                if depth == 0 {
                    let block = &html[content_start..tag_start];
                    sections.push(strip_html_block_to_lyrics(block));
                    search_from = tag_end;
                    break;
                }
            }
            cursor = tag_end;
        }
        if depth != 0 {
            break;
        }
    }

    let joined = sections
        .into_iter()
        .filter(|s| !s.trim().is_empty())
        .collect::<Vec<_>>()
        .join("\n\n");

    let cleaned = joined.trim().to_string();
    if cleaned.lines().count() >= 3 && cleaned.len() <= MAX_LRC_BYTES {
        Some(cleaned)
    } else {
        None
    }
}

pub(crate) fn strip_html_block_to_lyrics(block: &str) -> String {
    let mut out = String::with_capacity(block.len());
    let mut cursor = 0usize;
    while cursor < block.len() {
        let remaining = &block[cursor..];
        let Some(lt_rel) = remaining.find('<') else {
            out.push_str(remaining);
            break;
        };
        out.push_str(&remaining[..lt_rel]);
        let tag_start = cursor + lt_rel;
        let Some(gt_rel) = block[tag_start..].find('>') else {
            break;
        };
        let tag_inner = block[tag_start + 1..tag_start + gt_rel].trim();
        let lower = tag_inner.to_ascii_lowercase();
        if lower.starts_with("br") || lower.starts_with("/p") || lower.starts_with("/div") {
            out.push('\n');
        }
        cursor = tag_start + gt_rel + 1;
    }

    let decoded = decode_html_entities(&out);
    let mut lines = Vec::new();
    let mut blank_run = 0;
    for line in decoded.lines() {
        let t = line.trim();
        if t.is_empty() {
            blank_run += 1;
            if blank_run <= 1 && !lines.is_empty() {
                lines.push("");
            }
        } else {
            blank_run = 0;
            lines.push(t);
        }
    }
    lines.join("\n").trim().to_string()
}

/// Strictly parses and validates that a Genius lyric URL is HTTPS on `genius.com` (CWE-918).
pub(crate) fn validate_genius_url(raw: &str) -> Option<reqwest::Url> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > 1024 {
        return None;
    }
    if trimmed.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return None;
    }
    let parsed = reqwest::Url::parse(trimmed).ok()?;
    if parsed.scheme() != "https" {
        return None;
    }
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return None;
    }
    let host = parsed.host_str()?.to_ascii_lowercase();
    if host != "genius.com" {
        return None;
    }
    Some(parsed)
}

pub(crate) fn fetch_genius_lyrics(
    client: &reqwest::blocking::Client,
    dq: &DecomposedQuery,
) -> Option<ScoredCandidate> {
    if is_provider_in_cooldown(ProviderId::Genius) {
        return None;
    }
    let query = format!("{} {}", dq.clean_artist, dq.clean_title)
        .trim()
        .to_string();
    if query.is_empty() {
        return None;
    }

    let search_url = format!(
        "https://genius.com/api/search/song?q={}&per_page=5",
        urlencode(&query)
    );
    let resp = match client
        .get(&search_url)
        .header("User-Agent", BROWSER_USER_AGENT)
        .send_with_consent()
    {
        Ok(r) => r,
        Err(_) => {
            record_provider_failure(ProviderId::Genius);
            return None;
        }
    };
    note_http_status(ProviderId::Genius, resp.status());
    let json: serde_json::Value = read_bounded_json(resp)?;

    let sections = json.pointer("/response/sections")?.as_array()?;
    let mut best_hit: Option<(f64, String, String, reqwest::Url)> = None;

    for section in sections {
        let Some(hits) = section.get("hits").and_then(serde_json::Value::as_array) else {
            continue;
        };
        for hit in hits {
            let Some(res) = hit.get("result") else {
                continue;
            };
            let Some(url_str) = res.get("url").and_then(serde_json::Value::as_str) else {
                continue;
            };
            // Strict RFC-3986 SSRF host allowlist
            let Some(safe_url) = validate_genius_url(url_str) else {
                continue;
            };
            let title = res
                .get("title")
                .and_then(serde_json::Value::as_str)
                .unwrap_or("")
                .trim();
            let artist = res
                .get("artist_names")
                .and_then(serde_json::Value::as_str)
                .unwrap_or("")
                .trim();
            let sim = best_title_similarity(title, &dq.title_variants);
            let score = score_candidate_with_sim(sim, artist, None, false, &dq.clean_artist, 0.0);
            if score >= 35.0
                && best_hit
                    .as_ref()
                    .is_none_or(|(best_s, _, _, _)| score > *best_s)
            {
                best_hit = Some((score, title.to_string(), artist.to_string(), safe_url));
            }
        }
    }

    let (score, title, artist, page_url) = best_hit?;
    if is_provider_in_cooldown(ProviderId::Genius) {
        return None;
    }
    let page_resp = match client
        .get(page_url)
        .header("User-Agent", BROWSER_USER_AGENT)
        .send_with_consent()
    {
        Ok(r) => r,
        Err(_) => {
            record_provider_failure(ProviderId::Genius);
            return None;
        }
    };
    note_http_status(ProviderId::Genius, page_resp.status());
    let bytes = read_bounded_bytes(page_resp)?;
    let html = String::from_utf8_lossy(&bytes);
    let plain = extract_genius_lyrics_from_html(&html)?;

    Some(ScoredCandidate {
        source: "genius".to_string(),
        title,
        artist,
        duration_secs: None,
        synced_lrc: None,
        plain_lyrics: Some(plain),
        is_synced: false,
        is_instrumental: false,
        score,
    })
}

// ============================================================================
// Master 6-Provider Parallel Synced-First Cascade Orchestrator
// ============================================================================

pub(crate) fn record_candidate(
    candidate: ScoredCandidate,
    dq: &DecomposedQuery,
    best_synced: &mut Option<ScoredCandidate>,
    best_instrumental: &mut Option<ScoredCandidate>,
    best_plain_fallback: &mut Option<ScoredCandidate>,
) {
    if !passes_auto_match_gates(&candidate, dq) {
        return;
    }
    if candidate.is_synced && candidate.synced_lrc.is_some() {
        if best_synced
            .as_ref()
            .is_none_or(|cur| candidate.score > cur.score)
        {
            *best_synced = Some(candidate);
        }
    } else if candidate.is_instrumental {
        if best_instrumental
            .as_ref()
            .is_none_or(|cur| candidate.score > cur.score)
        {
            *best_instrumental = Some(candidate);
        }
    } else if candidate.plain_lyrics.is_some()
        && best_plain_fallback
            .as_ref()
            .is_none_or(|cur| candidate.score > cur.score)
    {
        *best_plain_fallback = Some(candidate);
    }
}

/// Strictly prioritizes any qualifying synced LRC candidate over plain-text fallbacks,
/// and surfaces provider-confirmed instrumental tracks when no verified lyrics exist.
pub(crate) fn select_best_synced_first(
    best_synced: Option<ScoredCandidate>,
    best_instrumental: Option<ScoredCandidate>,
    best_plain_fallback: Option<ScoredCandidate>,
) -> Option<ScoredCandidate> {
    if let Some(synced) = best_synced {
        if synced.score >= MIN_AUTO_MATCH_SCORE {
            return Some(synced);
        }
    }
    if let Some(plain) = best_plain_fallback {
        if plain.score >= MIN_AUTO_MATCH_SCORE {
            return Some(plain);
        }
    }
    if let Some(inst) = best_instrumental {
        return Some(inst);
    }
    None
}

fn run_single_pass_provider_search(
    client: &reqwest::blocking::Client,
    dq: &DecomposedQuery,
    cancel_flag: Option<&AtomicBool>,
) -> Option<ScoredCandidate> {
    if dq.clean_title.is_empty() || is_cancelled(cancel_flag) {
        return None;
    }

    let mut best_synced: Option<ScoredCandidate> = None;
    let mut best_instrumental: Option<ScoredCandidate> = None;
    let mut best_plain_fallback: Option<ScoredCandidate> = None;

    // Stage 1 (~200ms fast path): LRCLIB exact /api/get lookup.
    // Returns immediately ONLY on verified synced LRC or confirmed instrumental:true.
    // Never short-circuits on plain-only matches so Stage 2 can still find synced LRC.
    if let Some(exact) = fetch_lrclib_exact(
        client,
        &dq.raw_title,
        &dq.raw_artist,
        &dq.album,
        dq,
        cancel_flag,
    ) {
        if (exact.is_synced || exact.is_instrumental) && passes_auto_match_gates(&exact, dq) {
            return Some(exact);
        }
        record_candidate(
            exact,
            dq,
            &mut best_synced,
            &mut best_instrumental,
            &mut best_plain_fallback,
        );
    }
    if !is_cancelled(cancel_flag)
        && (dq.clean_title != dq.raw_title || dq.clean_artist != dq.raw_artist)
    {
        if let Some(exact) = fetch_lrclib_exact(
            client,
            &dq.clean_title,
            &dq.clean_artist,
            "",
            dq,
            cancel_flag,
        ) {
            if (exact.is_synced || exact.is_instrumental) && passes_auto_match_gates(&exact, dq) {
                return Some(exact);
            }
            record_candidate(
                exact,
                dq,
                &mut best_synced,
                &mut best_instrumental,
                &mut best_plain_fallback,
            );
        }
    }

    if is_cancelled(cancel_flag) {
        return None;
    }

    // Bulk workers visit the JSON providers serially so that the worker pool
    // bounds all bulk requests. Single-track lookup keeps its provider race.
    let (lrclib_list, kugou_list, netease_list, qq_list, mxm_opt) = if bulk_http::active() {
        (
            search_lrclib_candidates(client, dq, cancel_flag),
            search_kugou_candidates(client, dq, 2, cancel_flag),
            search_netease_candidates(client, dq, 3, cancel_flag),
            search_qq_music_candidates(client, dq, 2, cancel_flag),
            fetch_musixmatch_candidate(client, dq, cancel_flag),
        )
    } else {
        std::thread::scope(|s| {
            let t_lrc = s.spawn(|| search_lrclib_candidates(client, dq, cancel_flag));
            let t_kg = s.spawn(|| search_kugou_candidates(client, dq, 2, cancel_flag));
            let t_ne = s.spawn(|| search_netease_candidates(client, dq, 3, cancel_flag));
            let t_qq = s.spawn(|| search_qq_music_candidates(client, dq, 2, cancel_flag));
            let t_mxm = s.spawn(|| fetch_musixmatch_candidate(client, dq, cancel_flag));

            (
                t_lrc.join().unwrap_or_default(),
                t_kg.join().unwrap_or_default(),
                t_ne.join().unwrap_or_default(),
                t_qq.join().unwrap_or_default(),
                t_mxm.join().unwrap_or(None),
            )
        })
    };

    for cand in lrclib_list
        .into_iter()
        .chain(kugou_list)
        .chain(netease_list)
        .chain(qq_list)
        .chain(mxm_opt)
    {
        record_candidate(
            cand,
            dq,
            &mut best_synced,
            &mut best_instrumental,
            &mut best_plain_fallback,
        );
    }

    select_best_synced_first(best_synced, best_instrumental, best_plain_fallback)
}

pub(crate) fn fetch_synced_provider_lyrics(
    track: &Track,
    cancel_flag: Option<&AtomicBool>,
) -> Result<Option<ScoredCandidate>, String> {
    if is_cancelled(cancel_flag) {
        return Ok(None);
    }
    let client = shared_http_client()?;
    let raw_artist = track.artist.as_deref().unwrap_or("");
    let album = track.album.as_deref().unwrap_or("");
    let duration_ms = track.duration_ms.unwrap_or(0);
    let dq = decompose_query_parts(&track.title, raw_artist, album, &track.path, duration_ms);

    if dq.clean_title.is_empty() {
        return Ok(None);
    }

    if let Some(found) = run_single_pass_provider_search(client, &dq, cancel_flag) {
        return Ok(Some(found));
    }

    // Bounded, deduplicated fallback passes: Artist - Title split + feat. stripping
    let fallbacks =
        build_fallback_search_queries(&track.title, raw_artist, &dq.clean_artist, &dq.clean_title);
    for (fb_artist, fb_title) in fallbacks {
        if is_cancelled(cancel_flag) {
            break;
        }
        let fb_dq = decompose_query_parts(&fb_title, &fb_artist, album, &track.path, duration_ms);
        if let Some(found) = run_single_pass_provider_search(client, &fb_dq, cancel_flag) {
            return Ok(Some(found));
        }
    }

    Ok(None)
}

pub(crate) fn urlencode(s: &str) -> String {
    let mut res = String::with_capacity(s.len());
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || b == b'-' || b == b'_' || b == b'.' || b == b'~' {
            res.push(b as char);
        } else {
            res.push_str(&format!("%{b:02X}"));
        }
    }
    res
}
