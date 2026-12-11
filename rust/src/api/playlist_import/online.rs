use super::parsers::{ImportedTrackEntry, ParsedPlaylist};
use super::ssrf::{build_ssrf_guarded_client, read_capped_body, validate_target_url};
use crate::online_http::ConsentRequest;
use serde_json::Value;

pub(crate) fn fetch_online_playlist(
    url: &str,
    allow_online: bool,
) -> Result<ParsedPlaylist, String> {
    if !allow_online {
        return Err("ONLINE_CONSENT_REQUIRED".to_string());
    }

    crate::api::simple::require_online_consent()?;
    let parsed = validate_target_url(url)?;
    let host = parsed.host_str().unwrap_or_default().to_ascii_lowercase();

    if host == "open.spotify.com" {
        let playlist_id = extract_spotify_playlist_id(&parsed)
            .ok_or_else(|| "Invalid Spotify playlist URL".to_string())?;
        return fetch_spotify_embed(&playlist_id);
    }

    let list_id = extract_youtube_list_id(&parsed)
        .ok_or_else(|| "Invalid YouTube playlist URL (missing list= parameter)".to_string())?;
    fetch_youtube_innertube(&list_id)
}

fn extract_spotify_playlist_id(url: &reqwest::Url) -> Option<String> {
    let mut segs = url.path_segments()?;
    while let Some(seg) = segs.next() {
        if seg == "playlist" {
            return segs
                .next()
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty());
        }
    }
    None
}

fn extract_youtube_list_id(url: &reqwest::Url) -> Option<String> {
    url.query_pairs()
        .find(|(k, _)| k == "list")
        .map(|(_, v)| v.trim().to_string())
        .filter(|v| !v.is_empty())
}

fn fetch_spotify_embed(playlist_id: &str) -> Result<ParsedPlaylist, String> {
    let client = build_ssrf_guarded_client("open.spotify.com")?;
    let embed_url = format!("https://open.spotify.com/embed/playlist/{playlist_id}");
    let resp = client
        .get(&embed_url)
        .send_with_consent()
        .map_err(|e| format!("Spotify request failed: {e}"))?;
    if !resp.status().is_success() {
        return Err(format!("Spotify returned HTTP {}", resp.status()));
    }
    let html = read_capped_body(resp)?;
    parse_spotify_embed_html(&html)
}

pub(crate) fn parse_spotify_embed_html(html: &str) -> Result<ParsedPlaylist, String> {
    let marker = r#"<script id="__NEXT_DATA__" type="application/json">"#;
    let start = html
        .find(marker)
        .ok_or_else(|| "Spotify embed missing __NEXT_DATA__".to_string())?
        + marker.len();
    let end = html[start..]
        .find("</script>")
        .ok_or_else(|| "Spotify embed malformed __NEXT_DATA__".to_string())?
        + start;

    let root: Value = serde_json::from_str(&html[start..end])
        .map_err(|e| format!("Failed to parse Spotify __NEXT_DATA__: {e}"))?;

    let entity = root
        .pointer("/props/pageProps/state/data/entity")
        .ok_or_else(|| "Spotify embed missing playlist entity".to_string())?;

    let name = entity
        .get("name")
        .and_then(|v| v.as_str())
        .unwrap_or("Spotify Playlist")
        .to_string();

    let track_list = entity
        .get("trackList")
        .and_then(|v| v.as_array())
        .ok_or_else(|| "Spotify embed missing trackList".to_string())?;

    let mut entries = Vec::with_capacity(track_list.len());
    for item in track_list {
        let title = item
            .get("title")
            .and_then(|v| v.as_str())
            .unwrap_or_default()
            .trim()
            .to_string();
        if title.is_empty() {
            continue;
        }
        let artist = item
            .get("subtitle")
            .and_then(|v| v.as_str())
            .unwrap_or_default()
            .trim()
            .to_string();
        let duration_ms = item
            .get("duration")
            .and_then(|v| v.as_i64())
            .filter(|&d| d > 0);

        entries.push(ImportedTrackEntry {
            title,
            artist,
            album: None,
            duration_ms,
            source_path: None,
        });
    }

    let mut warnings = Vec::new();
    if entries.len() >= 100 {
        warnings.push(
            "Spotify embed is limited to ~100 tracks. Export via Exportify CSV for full playlists."
                .to_string(),
        );
    }

    Ok(ParsedPlaylist {
        name,
        format: "spotify_embed".to_string(),
        entries,
        warnings,
    })
}

fn fetch_youtube_innertube(list_id: &str) -> Result<ParsedPlaylist, String> {
    let client = build_ssrf_guarded_client("www.youtube.com")?;
    let browse_url = "https://www.youtube.com/youtubei/v1/browse?prettyPrint=false";
    let browse_id = if list_id.starts_with("VL") {
        list_id.to_string()
    } else {
        format!("VL{list_id}")
    };

    let mut entries = Vec::new();
    let mut playlist_name = "YouTube Playlist".to_string();
    let mut continuation: Option<String> = None;

    for page in 0..10 {
        let body = if let Some(ref token) = continuation {
            serde_json::json!({
                "context": {
                    "client": {
                        "clientName": "WEB",
                        "clientVersion": "2.20241126.01.00"
                    }
                },
                "continuation": token
            })
        } else {
            serde_json::json!({
                "context": {
                    "client": {
                        "clientName": "WEB",
                        "clientVersion": "2.20241126.01.00"
                    }
                },
                "browseId": browse_id
            })
        };

        let resp = client
            .post(browse_url)
            .json(&body)
            .send_with_consent()
            .map_err(|e| format!("YouTube InnerTube request failed: {e}"))?;
        if !resp.status().is_success() {
            return Err(format!("YouTube returned HTTP {}", resp.status()));
        }
        let raw = read_capped_body(resp)?;
        let json: Value = serde_json::from_str(&raw)
            .map_err(|e| format!("Failed to parse YouTube InnerTube JSON: {e}"))?;

        if page == 0 {
            if let Some(title) = json
                .pointer("/header/playlistHeaderRenderer/title/simpleText")
                .and_then(|v| v.as_str())
            {
                if !title.trim().is_empty() {
                    playlist_name = title.trim().to_string();
                }
            }
            if !has_youtube_playlist_canary(&json) {
                return Err("YOUTUBE_CONSENT_WALL".to_string());
            }
        }

        continuation = None;
        collect_youtube_tracks(&json, &mut entries, &mut continuation);
        if continuation.is_none() {
            break;
        }
    }

    Ok(ParsedPlaylist {
        name: playlist_name,
        format: "youtube_innertube".to_string(),
        entries,
        warnings: Vec::new(),
    })
}

pub(crate) fn has_youtube_playlist_canary(json: &Value) -> bool {
    let s = json.to_string();
    s.contains("playlistVideoRenderer") || s.contains("musicResponsiveListItemRenderer")
}

fn collect_youtube_tracks(
    val: &Value,
    entries: &mut Vec<ImportedTrackEntry>,
    next_cont: &mut Option<String>,
) {
    match val {
        Value::Object(map) => {
            if let Some(renderer) = map.get("playlistVideoRenderer") {
                let title = renderer
                    .pointer("/title/runs/0/text")
                    .and_then(|v| v.as_str())
                    .unwrap_or_default()
                    .trim()
                    .to_string();
                let artist = renderer
                    .pointer("/shortBylineText/runs/0/text")
                    .and_then(|v| v.as_str())
                    .unwrap_or_default()
                    .trim()
                    .to_string();
                let duration_ms = renderer
                    .get("lengthSeconds")
                    .and_then(|v| v.as_str())
                    .and_then(|s| s.parse::<i64>().ok())
                    .filter(|&s| s > 0)
                    .map(|s| s * 1000);
                if !title.is_empty() {
                    entries.push(ImportedTrackEntry {
                        title,
                        artist,
                        album: None,
                        duration_ms,
                        source_path: None,
                    });
                }
            }
            if next_cont.is_none() {
                if let Some(tok) = map
                    .get("continuationEndpoint")
                    .and_then(|v| v.pointer("/continuationCommand/token"))
                    .and_then(|v| v.as_str())
                {
                    *next_cont = Some(tok.to_string());
                }
            }
            for child in map.values() {
                collect_youtube_tracks(child, entries, next_cont);
            }
        }
        Value::Array(arr) => {
            for child in arr {
                collect_youtube_tracks(child, entries, next_cont);
            }
        }
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fail_closed_when_allow_online_is_false() {
        let err =
            fetch_online_playlist("https://open.spotify.com/playlist/123", false).unwrap_err();
        assert_eq!(err, "ONLINE_CONSENT_REQUIRED");
    }

    #[test]
    fn youtube_consent_wall_canary_rejects_empty_shell() {
        let fake_consent = serde_json::json!({ "responseContext": {}, "consentBump": true });
        assert!(!has_youtube_playlist_canary(&fake_consent));
    }
}
