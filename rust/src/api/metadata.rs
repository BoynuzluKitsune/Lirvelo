use crate::api::library::{
    get_connection, map_track, normalize_for_search, track_search_fields, Track, TRACK_SELECT,
};
use crate::online_http::ConsentRequest;
use rusqlite::params;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::fs;
use std::io::Read;
use std::path::{Component, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

const MAX_COVER_DOWNLOAD_BYTES: u64 = 5 * 1024 * 1024; // 5 MiB
const MAX_MB_SEARCH_RESPONSE_BYTES: u64 = 2 * 1024 * 1024; // 2 MiB
const LIRVELO_USER_AGENT: &str = concat!(
    "Lirvelo/",
    env!("CARGO_PKG_VERSION"),
    " (https://github.com/BoynuzluKitsune/Lirvelo)"
);
static COVER_TMP_SEQ: AtomicU64 = AtomicU64::new(0);
static MB_HTTP_CLIENT: OnceLock<Result<reqwest::blocking::Client, String>> = OnceLock::new();
static COVER_HTTP_CLIENT: OnceLock<Result<reqwest::blocking::Client, String>> = OnceLock::new();
static MB_COVER_FALLBACK_CACHE: OnceLock<Mutex<HashMap<String, Vec<String>>>> = OnceLock::new();

fn shared_mb_client() -> Result<&'static reqwest::blocking::Client, String> {
    crate::api::simple::require_online_consent()?;
    MB_HTTP_CLIENT
        .get_or_init(|| {
            reqwest::blocking::Client::builder()
                .connect_timeout(Duration::from_secs(4))
                .timeout(Duration::from_secs(8))
                .https_only(true)
                .no_proxy()
                .pool_max_idle_per_host(2)
                .redirect(reqwest::redirect::Policy::none())
                .user_agent(LIRVELO_USER_AGENT)
                .build()
                .map_err(|e| e.to_string())
        })
        .as_ref()
        .map_err(Clone::clone)
}

fn shared_cover_client() -> Result<&'static reqwest::blocking::Client, String> {
    crate::api::simple::require_online_consent()?;
    COVER_HTTP_CLIENT
        .get_or_init(|| {
            let redirect_policy = reqwest::redirect::Policy::custom(|attempt| {
                if let Err(error) = crate::api::simple::require_online_consent() {
                    return attempt.error(error);
                }
                if attempt.previous().len() >= 4 {
                    return attempt.error("Too many cover redirects");
                }
                if validate_trusted_cover_url(attempt.url().as_str()).is_ok() {
                    attempt.follow()
                } else {
                    attempt.error("Blocked redirect to untrusted cover host")
                }
            });
            reqwest::blocking::Client::builder()
                .connect_timeout(Duration::from_secs(4))
                .timeout(Duration::from_secs(10))
                .https_only(true)
                .no_proxy()
                .pool_max_idle_per_host(2)
                .redirect(redirect_policy)
                .user_agent(LIRVELO_USER_AGENT)
                .build()
                .map_err(|e| e.to_string())
        })
        .as_ref()
        .map_err(Clone::clone)
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MetadataCandidate {
    pub mbid: String,
    pub title: String,
    pub artist: String,
    pub album: Option<String>,
    pub year: Option<i64>,
    pub cover_url: Option<String>,
}

#[derive(Deserialize)]
struct MbArtistCredit {
    name: Option<String>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize, Clone, Debug, Default)]
struct MbReleaseGroup {
    id: Option<String>,
    #[serde(rename = "primary-type")]
    primary_type: Option<String>,
    #[serde(rename = "secondary-types")]
    secondary_types: Option<Vec<String>>,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Deserialize, Clone, Debug, Default)]
struct MbRelease {
    id: Option<String>,
    title: Option<String>,
    date: Option<String>,
    status: Option<String>,
    #[serde(rename = "release-group")]
    release_group: Option<MbReleaseGroup>,
}

#[derive(Deserialize)]
struct MbRecording {
    id: String,
    title: String,
    #[serde(rename = "artist-credit")]
    artist_credit: Option<Vec<MbArtistCredit>>,
    releases: Option<Vec<MbRelease>>,
}

#[derive(Deserialize)]
struct MbSearchResponse {
    recordings: Option<Vec<MbRecording>>,
}

fn sanitize_query_term(input: &str) -> String {
    input
        .chars()
        .filter(|c| !c.is_control() && *c != '"')
        .take(180)
        .collect::<String>()
        .trim()
        .to_string()
}

fn is_valid_mbid(id: &str) -> bool {
    !id.is_empty() && id.len() <= 64 && id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')
}

fn parse_release_date_key(raw: Option<&str>) -> (u32, u32, u32) {
    let Some(s) = raw.map(str::trim).filter(|s| !s.is_empty()) else {
        return (9999, 99, 99);
    };
    let mut parts = s.split('-');
    let year = parts
        .next()
        .and_then(|p| p.parse::<u32>().ok())
        .filter(|&y| (1000..=9999).contains(&y))
        .unwrap_or(9999);
    let month = parts
        .next()
        .and_then(|p| p.parse::<u32>().ok())
        .filter(|&m| (1..=12).contains(&m))
        .unwrap_or(99);
    let day = parts
        .next()
        .and_then(|p| p.parse::<u32>().ok())
        .filter(|&d| (1..=31).contains(&d))
        .unwrap_or(99);
    (year, month, day)
}

fn score_release(rel: &MbRelease, local_album: Option<&str>) -> i32 {
    let mut score: i32 = 0;

    if let Some(status) = rel.status.as_deref() {
        let s = status.trim().to_ascii_lowercase();
        if s == "official" {
            score += 100;
        } else if s == "bootleg" || s == "pseudo-release" {
            score -= 200;
        }
    }

    let album_matches = match (local_album, rel.title.as_deref()) {
        (Some(loc), Some(rel_t)) => {
            let nl = normalize_for_search(loc);
            let nr = normalize_for_search(rel_t);
            !nl.is_empty() && nl == nr
        }
        _ => false,
    };
    if album_matches {
        score += 80;
    }

    if let Some(rg) = rel.release_group.as_ref() {
        if let Some(pt) = rg.primary_type.as_deref() {
            match pt.trim().to_ascii_lowercase().as_str() {
                "album" => score += 50,
                "ep" => score += 35,
                "single" => score += 30,
                _ => {}
            }
        }
        if let Some(sec) = rg.secondary_types.as_ref() {
            let has_penalized_secondary = sec.iter().any(|t| {
                matches!(
                    t.trim().to_ascii_lowercase().as_str(),
                    "compilation" | "remix" | "live" | "dj-mix" | "mixtape/street" | "soundtrack"
                )
            });
            if has_penalized_secondary && !album_matches {
                score -= 120;
            }
        }
    }

    score
}

type ScoredRelease<'a> = (i32, (u32, u32, u32), usize, &'a MbRelease);

fn rank_releases<'a>(releases: &'a [MbRelease], local_album: Option<&str>) -> Vec<&'a MbRelease> {
    let mut scored: Vec<ScoredRelease<'a>> = releases
        .iter()
        .enumerate()
        .map(|(idx, rel)| {
            (
                score_release(rel, local_album),
                parse_release_date_key(rel.date.as_deref()),
                idx,
                rel,
            )
        })
        .collect();
    scored.sort_by(|a, b| {
        b.0.cmp(&a.0)
            .then_with(|| a.1.cmp(&b.1))
            .then_with(|| a.2.cmp(&b.2))
    });
    scored.into_iter().map(|(_, _, _, r)| r).collect()
}

#[cfg(test)]
fn select_best_release<'a>(
    releases: &'a [MbRelease],
    local_album: Option<&str>,
) -> Option<&'a MbRelease> {
    rank_releases(releases, local_album).into_iter().next()
}

fn build_cover_fallback_urls(ranked: &[&MbRelease]) -> Vec<String> {
    let mut urls = Vec::new();
    for (i, rel) in ranked.iter().enumerate() {
        if i > 0 {
            if let Some(rel_id) = rel.id.as_deref().filter(|id| is_valid_mbid(id)) {
                urls.push(format!(
                    "https://coverartarchive.org/release/{rel_id}/front-1200"
                ));
            }
        }
        if let Some(rg_id) = rel
            .release_group
            .as_ref()
            .and_then(|rg| rg.id.as_deref())
            .filter(|id| is_valid_mbid(id))
        {
            urls.push(format!(
                "https://coverartarchive.org/release-group/{rg_id}/front-1200"
            ));
        }
    }
    urls
}

fn parse_year_prefix(raw: &str) -> Option<i64> {
    let prefix: String = raw.trim().chars().take(4).collect();
    if prefix.len() == 4 && prefix.chars().all(|c| c.is_ascii_digit()) {
        prefix
            .parse::<i64>()
            .ok()
            .filter(|&y| (1000..=9999).contains(&y))
    } else {
        None
    }
}

/// Strictly parses URL with RFC-3986 parser and enforces HTTPS-only trusted hosts (CWE-918).
fn validate_trusted_cover_url(raw: &str) -> Result<reqwest::Url, String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > 1024 {
        return Err("Invalid cover URL length".to_string());
    }
    if trimmed.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return Err("Cover URL contains invalid characters".to_string());
    }
    let parsed = reqwest::Url::parse(trimmed).map_err(|_| "Malformed cover URL".to_string())?;
    if parsed.scheme() != "https" {
        return Err("Only HTTPS cover URLs are allowed".to_string());
    }
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return Err("Userinfo is not allowed in cover URL".to_string());
    }
    let host = parsed
        .host_str()
        .ok_or_else(|| "Missing cover URL host".to_string())?
        .to_ascii_lowercase();
    let trusted =
        host == "coverartarchive.org" || host == "archive.org" || host.ends_with(".archive.org");
    if !trusted {
        return Err(format!("Untrusted cover host: {host}"));
    }
    Ok(parsed)
}

pub fn search_track_metadata(
    title: String,
    artist: Option<String>,
) -> Result<Vec<MetadataCandidate>, String> {
    let clean_title = sanitize_query_term(&title);
    if clean_title.is_empty() {
        return Ok(Vec::new());
    }

    let client = shared_mb_client()?;

    let query_str = if let Some(ref art) = artist {
        let clean_art = sanitize_query_term(art);
        if !clean_art.is_empty() {
            format!("recording:\"{clean_title}\" AND artist:\"{clean_art}\"")
        } else {
            format!("recording:\"{clean_title}\"")
        }
    } else {
        format!("recording:\"{clean_title}\"")
    };

    let url = format!(
        "https://musicbrainz.org/ws/2/recording/?query={}&fmt=json&limit=5",
        urlencode(&query_str)
    );

    let resp = client.get(&url).send_with_consent()?;
    if !resp.status().is_success() {
        return Err(format!("MusicBrainz HTTP error: {}", resp.status()));
    }
    if resp
        .content_length()
        .is_some_and(|len| len > MAX_MB_SEARCH_RESPONSE_BYTES)
    {
        return Err("MusicBrainz response too large".to_string());
    }
    let mut body = Vec::new();
    resp.take(MAX_MB_SEARCH_RESPONSE_BYTES + 1)
        .read_to_end(&mut body)
        .map_err(|e| e.to_string())?;
    if (body.len() as u64) > MAX_MB_SEARCH_RESPONSE_BYTES {
        return Err("MusicBrainz response exceeded size cap".to_string());
    }

    let data: MbSearchResponse = serde_json::from_slice(&body).map_err(|e| e.to_string())?;
    let recordings = data.recordings.unwrap_or_default();

    let mut candidates = Vec::new();
    for rec in recordings {
        let rec_artist = rec
            .artist_credit
            .as_ref()
            .and_then(|ac| ac.first())
            .and_then(|a| a.name.clone())
            .unwrap_or_else(|| "Unknown Artist".to_string());

        let ranked = rec
            .releases
            .as_deref()
            .map(|rels| rank_releases(rels, None))
            .unwrap_or_default();
        let best_rel = ranked.first().copied();
        let album = best_rel.and_then(|r| r.title.clone());
        let year = best_rel
            .and_then(|r| r.date.as_deref())
            .and_then(parse_year_prefix);

        let top_rel_id = best_rel
            .and_then(|r| r.id.as_deref())
            .filter(|id| is_valid_mbid(id));
        let cover_url = top_rel_id
            .map(|rel_id| format!("https://coverartarchive.org/release/{rel_id}/front-1200"))
            .or_else(|| {
                best_rel
                    .and_then(|r| r.release_group.as_ref())
                    .and_then(|rg| rg.id.as_deref())
                    .filter(|id| is_valid_mbid(id))
                    .map(|rg_id| {
                        format!("https://coverartarchive.org/release-group/{rg_id}/front-1200")
                    })
            });

        if let (Some(primary_url), Some(rel_id)) = (cover_url.as_ref(), top_rel_id) {
            let fallbacks = build_cover_fallback_urls(&ranked);
            if !fallbacks.is_empty() {
                let cache = MB_COVER_FALLBACK_CACHE.get_or_init(|| Mutex::new(HashMap::new()));
                if let Ok(mut guard) = cache.lock() {
                    if guard.len() > 256 {
                        guard.clear();
                    }
                    guard.insert(primary_url.clone(), fallbacks);
                    let _ = rel_id;
                }
            }
        }

        candidates.push(MetadataCandidate {
            mbid: rec.id,
            title: rec.title,
            artist: rec_artist,
            album,
            year,
            cover_url,
        });
    }

    Ok(candidates)
}

fn fallback_cover_url(url: &str) -> Option<String> {
    url.trim()
        .strip_suffix("/front-1200")
        .map(|prefix| format!("{prefix}/front-500"))
}

fn validate_local_track_cover_path(raw: &str) -> Result<String, String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.contains('\0') {
        return Err("Invalid local cover path".to_string());
    }
    let path = PathBuf::from(trimmed);
    if path.components().any(|c| matches!(c, Component::ParentDir)) {
        return Err("Invalid local cover path".to_string());
    }
    let in_track_covers = path
        .components()
        .any(|c| matches!(c, Component::Normal(os) if os.to_str() == Some("track_covers")));
    if !in_track_covers {
        return Err("Local cover must reside in track_covers".to_string());
    }
    let ext_ok = path
        .extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| e.eq_ignore_ascii_case("jpg") || e.eq_ignore_ascii_case("jpeg"));
    if !ext_ok {
        return Err("Local cover must be a JPEG image".to_string());
    }
    let meta = fs::metadata(&path).map_err(|_| "Local cover file does not exist".to_string())?;
    if !meta.is_file() || meta.len() == 0 {
        return Err("Local cover file is empty".to_string());
    }
    Ok(trimmed.to_string())
}

enum CoverFetchOutcome {
    Bytes(Vec<u8>),
    RetryFallback,
    Unavailable,
}

fn try_fetch_cover_once(
    client: &reqwest::blocking::Client,
    raw_url: &str,
) -> Result<CoverFetchOutcome, String> {
    let safe_url = validate_trusted_cover_url(raw_url)?;
    let Ok(resp) = client.get(safe_url).send_with_consent() else {
        return Ok(CoverFetchOutcome::Unavailable);
    };
    if resp.status() == reqwest::StatusCode::NOT_FOUND {
        return Ok(CoverFetchOutcome::RetryFallback);
    }
    if !resp.status().is_success() {
        return Ok(CoverFetchOutcome::Unavailable);
    }
    if resp
        .content_length()
        .is_some_and(|len| len > MAX_COVER_DOWNLOAD_BYTES)
    {
        return Ok(CoverFetchOutcome::RetryFallback);
    }
    let mut bytes = Vec::new();
    let read_ok = resp
        .take(MAX_COVER_DOWNLOAD_BYTES + 1)
        .read_to_end(&mut bytes)
        .is_ok();
    if !read_ok || (bytes.len() as u64) > MAX_COVER_DOWNLOAD_BYTES {
        return Ok(CoverFetchOutcome::RetryFallback);
    }
    if bytes.is_empty() {
        return Ok(CoverFetchOutcome::Unavailable);
    }
    Ok(CoverFetchOutcome::Bytes(bytes))
}

fn download_single_cover_with_size_fallback(
    client: &reqwest::blocking::Client,
    raw_url: &str,
) -> Result<Option<Vec<u8>>, String> {
    match try_fetch_cover_once(client, raw_url)? {
        CoverFetchOutcome::Bytes(bytes) => Ok(Some(bytes)),
        CoverFetchOutcome::RetryFallback => {
            if let Some(fb) = fallback_cover_url(raw_url) {
                match try_fetch_cover_once(client, &fb)? {
                    CoverFetchOutcome::Bytes(bytes) => Ok(Some(bytes)),
                    _ => Ok(None),
                }
            } else {
                Ok(None)
            }
        }
        CoverFetchOutcome::Unavailable => Ok(None),
    }
}

fn download_cover_bytes(
    client: &reqwest::blocking::Client,
    raw_url: &str,
) -> Result<Option<Vec<u8>>, String> {
    if let Some(bytes) = download_single_cover_with_size_fallback(client, raw_url)? {
        return Ok(Some(bytes));
    }
    let fallbacks = MB_COVER_FALLBACK_CACHE
        .get()
        .and_then(|m| m.lock().ok())
        .and_then(|guard| guard.get(raw_url.trim()).cloned())
        .unwrap_or_default();
    for fb_url in fallbacks {
        if let Ok(Some(bytes)) = download_single_cover_with_size_fallback(client, &fb_url) {
            return Ok(Some(bytes));
        }
    }
    Ok(None)
}

fn cleanup_stale_track_cover(
    conn: &rusqlite::Connection,
    covers_dir: &std::path::Path,
    old_cover: Option<&str>,
    new_cover: Option<&str>,
) {
    if let (Some(old), Some(new)) = (old_cover.map(str::trim), new_cover.map(str::trim)) {
        if !old.is_empty() && old != new {
            let old_path = PathBuf::from(old);
            let inside_dir = old_path.parent() == Some(covers_dir)
                && !old_path
                    .components()
                    .any(|c| matches!(c, Component::ParentDir));
            if inside_dir {
                let ref_count: i64 = conn
                    .query_row(
                        "SELECT COUNT(*) FROM tracks WHERE cover_path = ?1",
                        [old],
                        |r| r.get(0),
                    )
                    .unwrap_or(1);
                if ref_count == 0 {
                    if let Ok(meta) = fs::symlink_metadata(&old_path) {
                        if meta.file_type().is_file() {
                            let _ = fs::remove_file(&old_path);
                        }
                    }
                }
            }
        }
    }
    if let Ok(entries) = fs::read_dir(covers_dir) {
        for entry in entries.flatten() {
            let p = entry.path();
            if p.extension().and_then(|e| e.to_str()) == Some("tmp") {
                if let Ok(meta) = fs::symlink_metadata(&p) {
                    if meta.file_type().is_file() {
                        let _ = fs::remove_file(&p);
                    }
                }
            }
        }
    }
}

#[allow(clippy::too_many_arguments)]
pub fn apply_track_metadata(
    db_path: String,
    covers_dir: String,
    track_id: i64,
    title: String,
    artist: String,
    album: Option<String>,
    year: Option<i64>,
    cover_url: Option<String>,
) -> Result<Track, String> {
    let dir = PathBuf::from(&covers_dir);
    if dir.components().any(|c| matches!(c, Component::ParentDir)) {
        return Err("Invalid covers directory path".to_string());
    }

    let conn = get_connection(&db_path)?;

    let mut new_cover_path: Option<String> = None;

    if let Some(url) = cover_url {
        let trimmed = url.trim();
        if !trimmed.is_empty() {
            if trimmed.starts_with("https://") || trimmed.starts_with("http://") {
                let client = shared_cover_client()?;
                if let Some(bytes) = download_cover_bytes(client, trimmed)? {
                    let mut hasher = Sha256::new();
                    hasher.update(&bytes);
                    let hash_bytes = hasher.finalize();
                    let hash = hash_bytes
                        .iter()
                        .map(|b| format!("{b:02x}"))
                        .collect::<String>();
                    let _ = fs::create_dir_all(&dir);
                    let dest = dir.join(format!("{hash}.jpg"));
                    let seq = COVER_TMP_SEQ.fetch_add(1, Ordering::Relaxed);
                    let tmp_path = dir.join(format!("{hash}.{seq}.tmp"));

                    if let crate::api::library::BoundedDecodeResult::Decoded(img) =
                        crate::api::library::decode_cover_bounded(&bytes)
                    {
                        let thumb_rgb = img.thumbnail(1024, 1024).to_rgb8();
                        if let Ok(mut out_file) = fs::File::create(&tmp_path) {
                            let mut encoder = image::codecs::jpeg::JpegEncoder::new_with_quality(
                                &mut out_file,
                                92,
                            );
                            if encoder.encode_image(&thumb_rgb).is_ok()
                                && fs::rename(&tmp_path, &dest).is_ok()
                            {
                                new_cover_path = dest.to_str().map(String::from);
                            } else {
                                let _ = fs::remove_file(&tmp_path);
                            }
                        }
                    }
                }
            } else {
                new_cover_path = Some(validate_local_track_cover_path(trimmed)?);
            }
        }
    }

    let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
    let (album_artist, old_cover_path): (Option<String>, Option<String>) = tx
        .query_row(
            "SELECT album_artist, cover_path FROM tracks WHERE id = ?1",
            [track_id],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .map_err(|e| e.to_string())?;
    let (search_text, norm_art, norm_alb) = track_search_fields(
        &title,
        Some(&artist),
        album.as_deref(),
        album_artist.as_deref(),
    );
    tx.execute(
        "UPDATE tracks SET title=?1, artist=?2, album=?3, year=?4,
         cover_path=COALESCE(?5,cover_path), search_text=?6, norm_artist=?7, norm_album=?8 WHERE id=?9",
        params![title, artist, album, year, new_cover_path, search_text, norm_art, norm_alb, track_id],
    ).map_err(|e| e.to_string())?;
    tx.execute(
        "INSERT INTO track_metadata_overrides(track_id,cover_edited) VALUES(?1,?2)
         ON CONFLICT(track_id) DO UPDATE SET cover_edited=cover_edited OR excluded.cover_edited",
        params![track_id, new_cover_path.is_some()],
    )
    .map_err(|e| e.to_string())?;

    let sql = format!("{TRACK_SELECT} WHERE t.id = ?1");
    let updated = tx
        .query_row(&sql, [track_id], map_track)
        .map_err(|e| e.to_string())?;
    tx.commit().map_err(|e| e.to_string())?;
    if new_cover_path.is_some() {
        cleanup_stale_track_cover(
            &conn,
            &dir,
            old_cover_path.as_deref(),
            new_cover_path.as_deref(),
        );
    }
    Ok(updated)
}

fn urlencode(s: &str) -> String {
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_metadata_candidate_serialize() {
        let candidate = MetadataCandidate {
            mbid: "test-mbid".to_string(),
            title: "Test Title".to_string(),
            artist: "Test Artist".to_string(),
            album: Some("Test Album".to_string()),
            year: Some(2024),
            cover_url: Some("https://coverartarchive.org/release/123/front-500".to_string()),
        };
        let json = serde_json::to_string(&candidate).unwrap();
        assert!(json.contains("test-mbid"));
    }

    #[test]
    fn test_cover_url_enforces_https_and_trusted_hosts() {
        assert!(validate_trusted_cover_url("http://coverartarchive.org/release/1/front").is_err());
        assert!(validate_trusted_cover_url("https://evil.example.com/x.jpg").is_err());
        assert!(validate_trusted_cover_url("https://127.0.0.1/secret").is_err());
        assert!(validate_trusted_cover_url("https://127.0.0.1?.archive.org").is_err());
        assert!(validate_trusted_cover_url("https://127.0.0.1#.archive.org").is_err());
        assert!(validate_trusted_cover_url("https://127.0.0.1\\.archive.org").is_err());
        assert!(validate_trusted_cover_url("https://coverartarchive.org@evil.com/x").is_err());
        assert!(
            validate_trusted_cover_url("https://coverartarchive.org/release/123/front-1200")
                .is_ok()
        );
        assert!(
            validate_trusted_cover_url("https://coverartarchive.org/release/123/front-500").is_ok()
        );
        assert!(
            validate_trusted_cover_url("https://ia800100.us.archive.org/item/cover.jpg").is_ok()
        );
        assert_eq!(
            fallback_cover_url("https://coverartarchive.org/release/123/front-1200").as_deref(),
            Some("https://coverartarchive.org/release/123/front-500")
        );
        assert_eq!(
            fallback_cover_url("https://coverartarchive.org/release/123/front-500"),
            None
        );
    }

    #[test]
    fn test_validate_local_track_cover_path_enforces_track_covers_and_jpeg() {
        let dir = std::env::temp_dir().join("lirvelo_meta_cover_test");
        let track_covers = dir.join("track_covers");
        let _ = fs::create_dir_all(&track_covers);
        let valid_jpg = track_covers.join("track_1.jpg");
        fs::write(&valid_jpg, b"fake-jpeg-bytes").unwrap();
        let bad_png = track_covers.join("track_1.png");
        fs::write(&bad_png, b"png").unwrap();

        assert!(validate_local_track_cover_path(valid_jpg.to_str().unwrap()).is_ok());
        assert!(validate_local_track_cover_path(bad_png.to_str().unwrap()).is_err());
        assert!(validate_local_track_cover_path("/tmp/track_covers/../evil.jpg").is_err());
        assert!(validate_local_track_cover_path("/tmp/other/track_1.jpg").is_err());

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_parse_year_prefix_handles_multibyte_utf8() {
        assert_eq!(parse_year_prefix("2024-08-01"), Some(2024));
        assert_eq!(parse_year_prefix("İstanbul"), None);
        assert_eq!(parse_year_prefix("日本語年"), None);
    }

    #[test]
    fn test_apply_track_metadata_updates_db() {
        let db_path = "file:test_apply_metadata?mode=memory&cache=shared";
        crate::api::library::initialize_database(db_path.to_string()).unwrap();
        let conn = get_connection(db_path).unwrap();

        conn.execute(
            "INSERT INTO tracks(path, title, file_modified, added_at) VALUES ('/test/song.mp3', 'Old Title', 1000, 1000)",
            [],
        )
        .unwrap();

        let track_id = conn.last_insert_rowid();

        let updated = apply_track_metadata(
            db_path.to_string(),
            "/tmp/covers".to_string(),
            track_id,
            "New Title".to_string(),
            "New Artist".to_string(),
            Some("New Album".to_string()),
            Some(2025),
            None,
        )
        .unwrap();

        assert_eq!(updated.title, "New Title");
        assert_eq!(updated.artist.as_deref(), Some("New Artist"));
        assert_eq!(updated.album.as_deref(), Some("New Album"));
        assert_eq!(updated.year, Some(2025));
    }

    #[test]
    fn test_select_best_release_prefers_official_earliest_and_album_match() {
        let bootleg = MbRelease {
            id: Some("rel-bootleg".to_string()),
            title: Some("Greatest Hits Live".to_string()),
            date: Some("1995-01-01".to_string()),
            status: Some("Bootleg".to_string()),
            release_group: Some(MbReleaseGroup {
                id: Some("rg-bootleg".to_string()),
                primary_type: Some("Album".to_string()),
                secondary_types: Some(vec!["Live".to_string()]),
            }),
        };
        let compilation = MbRelease {
            id: Some("rel-comp".to_string()),
            title: Some("Best Of 2020".to_string()),
            date: Some("2020-05-01".to_string()),
            status: Some("Official".to_string()),
            release_group: Some(MbReleaseGroup {
                id: Some("rg-comp".to_string()),
                primary_type: Some("Album".to_string()),
                secondary_types: Some(vec!["Compilation".to_string()]),
            }),
        };
        let reissue = MbRelease {
            id: Some("rel-reissue".to_string()),
            title: Some("OK Computer".to_string()),
            date: Some("2017-06-23".to_string()),
            status: Some("Official".to_string()),
            release_group: Some(MbReleaseGroup {
                id: Some("rg-orig".to_string()),
                primary_type: Some("Album".to_string()),
                secondary_types: None,
            }),
        };
        let original = MbRelease {
            id: Some("rel-orig".to_string()),
            title: Some("OK Computer".to_string()),
            date: Some("1997-05-21".to_string()),
            status: Some("Official".to_string()),
            release_group: Some(MbReleaseGroup {
                id: Some("rg-orig".to_string()),
                primary_type: Some("Album".to_string()),
                secondary_types: None,
            }),
        };

        let releases = vec![bootleg, compilation, reissue, original];
        let best = select_best_release(&releases, Some("OK Computer")).expect("best release");
        assert_eq!(best.id.as_deref(), Some("rel-orig"));
    }

    #[test]
    fn test_apply_track_metadata_cleans_up_unreferenced_old_cover_and_preserves_shared() {
        let dir = std::env::temp_dir().join(format!(
            "lirvelo_i07_cover_cleanup_{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let track_covers = dir.join("track_covers");
        fs::create_dir_all(&track_covers).unwrap();
        let old_unique = track_covers.join("old_unique.jpg");
        let old_shared = track_covers.join("old_shared.jpg");
        let new_cover = track_covers.join("new_cover.jpg");
        let stale_tmp = track_covers.join("leftover.tmp");
        fs::write(&old_unique, b"old1").unwrap();
        fs::write(&old_shared, b"old2").unwrap();
        fs::write(&new_cover, b"new").unwrap();
        fs::write(&stale_tmp, b"tmp").unwrap();

        let db_path = format!(
            "file:lirvelo_i07_db_{}?mode=memory&cache=shared",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        );
        crate::api::library::initialize_database(db_path.clone()).unwrap();
        let conn = get_connection(&db_path).unwrap();
        conn.execute(
            "INSERT INTO tracks(id, path, title, cover_path, file_modified, added_at)
             VALUES (1, '/a.mp3', 'A', ?1, 1, 1),
                    (2, '/b.mp3', 'B', ?2, 1, 1),
                    (3, '/c.mp3', 'C', ?2, 1, 1)",
            params![old_unique.to_str().unwrap(), old_shared.to_str().unwrap()],
        )
        .unwrap();
        drop(conn);

        apply_track_metadata(
            db_path.clone(),
            track_covers.to_string_lossy().into_owned(),
            1,
            "A".to_string(),
            "Art".to_string(),
            None,
            None,
            Some(new_cover.to_string_lossy().into_owned()),
        )
        .unwrap();
        assert!(!old_unique.exists());
        assert!(!stale_tmp.exists());
        assert!(new_cover.exists());

        // Replacing track 2's cover must keep old_shared because track 3 still references it.
        apply_track_metadata(
            db_path,
            track_covers.to_string_lossy().into_owned(),
            2,
            "B".to_string(),
            "Art".to_string(),
            None,
            None,
            Some(new_cover.to_string_lossy().into_owned()),
        )
        .unwrap();
        assert!(old_shared.exists());

        let _ = fs::remove_dir_all(&dir);
    }
}
