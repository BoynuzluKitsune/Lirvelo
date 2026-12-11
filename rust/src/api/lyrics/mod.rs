mod bulk;
mod bulk_http;
#[cfg(test)]
mod bulk_tests;
mod cache;
mod lrc_parser;
mod normalize;
mod providers;

use crate::frb_generated::StreamSink;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LyricLine {
    pub time_ms: i64,
    pub text: String,
    pub transliterated: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LyricsResult {
    pub track_id: i64,
    pub lines: Vec<LyricLine>,
    pub plain_text: Option<String>,
    pub is_synced: bool,
    pub is_instrumental: bool,
    pub source: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LyricsCandidateDto {
    pub source: String,
    pub title: String,
    pub artist: String,
    pub duration_secs: Option<u32>,
    pub is_synced: bool,
    pub preview: String,
    pub synced_lrc: Option<String>,
    pub plain_lyrics: Option<String>,
}

#[flutter_rust_bridge::frb(unignore)]
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BulkDownloadProgress {
    pub total: u32,
    pub processed: u32,
    pub success_synced: u32,
    pub success_plain: u32,
    pub instrumental_count: u32,
    pub not_found: u32,
    pub finished: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LyricsCoverageStats {
    pub total_tracks: u32,
    pub synced_count: u32,
    pub plain_count: u32,
    pub instrumental_count: u32,
    pub not_found_count: u32,
}

/// Immediately signals all running bulk lyrics download worker threads to stop.
pub fn cancel_bulk_lyrics_download() {
    cache::cancel_bulk_lyrics_download();
}

pub fn cancel_bulk_download() {
    cache::cancel_bulk_download();
}

pub fn parse_lrc(lrc_text: &str) -> Vec<LyricLine> {
    lrc_parser::parse_lrc(lrc_text)
}

pub fn is_likely_instrumental_metadata(title: &str, album: &str, file_path: &str) -> bool {
    normalize::is_likely_instrumental_metadata(title, album, file_path)
}

pub fn get_lyrics(
    db_path: String,
    track_id: i64,
    allow_network: bool,
    force_refresh: bool,
) -> Result<Option<LyricsResult>, String> {
    cache::get_lyrics_internal(db_path, track_id, allow_network, force_refresh, None)
}

/// Permanently marks [track_id] as an instrumental track (`source = 'manual_instrumental'`),
/// which is preserved across automatic lyrics cache clears just like custom lyrics.
pub fn mark_track_instrumental(db_path: String, track_id: i64) -> Result<(), String> {
    cache::mark_track_instrumental(db_path, track_id)
}

/// Bypasses any negative/stale cache and re-runs the online synced-first cascade.
pub fn refetch_track_lyrics(
    db_path: String,
    track_id: i64,
) -> Result<Option<LyricsResult>, String> {
    get_lyrics(db_path, track_id, true, true)
}

/// Searches LRCLIB, KuGou, NetEase, QQ Music, Musixmatch, and Genius (manual-only)
/// and returns deduplicated, score-sorted candidates for the in-app manual lyrics picker.
pub fn search_lyrics_candidates(
    query: String,
    artist: Option<String>,
    duration_secs: Option<u32>,
) -> Result<Vec<LyricsCandidateDto>, String> {
    providers::search_lyrics_candidates(query, artist, duration_secs)
}

/// Persists user-selected or manually pasted lyrics into SQLite for [track_id].
pub fn save_custom_lyrics(
    db_path: String,
    track_id: i64,
    synced_lrc: Option<String>,
    plain_lyrics: Option<String>,
    source: String,
) -> Result<(), String> {
    cache::save_custom_lyrics(db_path, track_id, synced_lrc, plain_lyrics, source)
}

pub fn clean_for_lyrics_query(input: &str) -> String {
    normalize::clean_for_lyrics_query(input)
}

pub fn get_lyrics_coverage(db_path: String) -> Result<LyricsCoverageStats, String> {
    cache::get_lyrics_coverage(db_path)
}

pub fn bulk_download_lyrics(db_path: String, sink: StreamSink<String>) -> Result<(), String> {
    crate::api::simple::require_online_consent()?;
    cache::bulk_download_lyrics(db_path, sink)
}

pub fn clear_all_lyrics(db_path: String) -> Result<(), String> {
    cache::clear_all_lyrics(db_path)
}

/// Deletes auto-fetched cached lyrics (including `not_found` entries) while
/// preserving user-saved custom/manual lyrics and manually marked instrumental tracks.
/// Returns the count cleared.
pub fn clear_auto_lyrics_cache(db_path: String) -> Result<u32, String> {
    cache::clear_auto_lyrics_cache(db_path)
}

#[cfg(test)]
mod tests {
    use super::cache::*;
    use super::lrc_parser::*;
    use super::normalize::*;
    use super::providers::*;
    use super::{
        cancel_bulk_lyrics_download, clean_for_lyrics_query, clear_auto_lyrics_cache, get_lyrics,
        get_lyrics_coverage, is_likely_instrumental_metadata, mark_track_instrumental, parse_lrc,
        save_custom_lyrics,
    };
    use crate::api::library::get_connection;
    use crate::api::translit::transliterate_text;
    use std::fs;
    use std::sync::atomic::Ordering;
    use std::time::{Duration, Instant};

    #[test]
    fn test_parse_lrc_timestamps_and_sorting() {
        let lrc = "[00:10.50]Second line\n[00:02.10]First line\n[01:00.00]Third line";
        let parsed = parse_lrc(lrc);
        assert_eq!(parsed.len(), 3);
        assert_eq!(parsed[0].time_ms, 2100);
        assert_eq!(parsed[0].text, "First line");
        assert_eq!(parsed[1].time_ms, 10500);
        assert_eq!(parsed[1].text, "Second line");
        assert_eq!(parsed[2].time_ms, 60000);
        assert_eq!(parsed[2].text, "Third line");
    }

    #[test]
    fn test_parse_lrc_multi_timestamp_and_instrumental() {
        let lrc = "[00:01.0]First\n[00:05.00]\n[00:10.000]Third";
        let parsed = parse_lrc(lrc);
        assert_eq!(parsed.len(), 3);
        assert_eq!(parsed[0].time_ms, 1000);
        assert_eq!(parsed[0].text, "First");
        assert_eq!(parsed[1].time_ms, 5000);
        assert_eq!(parsed[1].text, "♪");
        assert_eq!(parsed[2].time_ms, 10000);
        assert_eq!(parsed[2].text, "Third");
    }

    #[test]
    fn test_parse_lrc_offset_tag_and_malformed_utf8_no_panic() {
        let lrc =
            "[offset:500]\n[offset:]\n[OFFSET:İ]\n[999999999999999999:99]bad\n[00:02.00]First line";
        let parsed = parse_lrc(lrc);
        assert_eq!(parsed.len(), 1);
        assert_eq!(parsed[0].time_ms, 2500);
    }

    #[test]
    fn test_clean_for_lyrics_query_comprehensive() {
        assert_eq!(
            clean_for_lyrics_query("Song Title (Official Video) [HD]"),
            "Song Title"
        );
        assert_eq!(
            clean_for_lyrics_query("Track Name feat. Artist B"),
            "Track Name"
        );
        assert_eq!(clean_for_lyrics_query("3分29秒 [Lyric Video]"), "3分29秒");
        assert_eq!(clean_for_lyrics_query("Çağrı (Remastered 2024)"), "Çağrı");
        assert_eq!(
            clean_for_lyrics_query("01 - アイドル（TV Size）.flac"),
            "アイドル"
        );
        assert_eq!(
            clean_for_lyrics_query("[07] Gurenge 【Full Ver.】 (Official MV).mp3"),
            "Gurenge"
        );
        assert_eq!(clean_for_lyrics_query("1979 (Remastered 2012)"), "1979");
    }

    #[test]
    fn test_split_artist_title_and_clean_artist_suffixes() {
        assert_eq!(clean_artist_channel_suffixes("Aimer - Topic"), "Aimer");
        assert_eq!(clean_artist_channel_suffixes("TarkanVEVO"), "Tarkan");
        assert_eq!(
            clean_artist_channel_suffixes("Mabel Matiz Official Channel"),
            "Mabel Matiz"
        );

        let dq1 = decompose_query_parts(
            "01 - Duman – Senden Daha Güzel (Official Video)",
            "<unknown>",
            "",
            "",
            245_000,
        );
        assert_eq!(dq1.clean_artist, "Duman");
        assert_eq!(dq1.clean_title, "Senden Daha Güzel");

        let dq2 = decompose_query_parts(
            "Unknown",
            "Various Artists",
            "",
            "/music/[04] Sezen Aksu | Gülümse.flac",
            280_000,
        );
        assert_eq!(dq2.clean_artist, "Sezen Aksu");
        assert_eq!(dq2.clean_title, "Gülümse");
    }

    #[test]
    fn test_extract_cjk_romaji_variants() {
        let v1 = extract_cjk_latin_variants("残響散歌 (Zankyosanka)");
        assert!(v1.contains(&"残響散歌".to_string()));
        assert!(v1.contains(&"Zankyosanka".to_string()));

        let v2 = extract_cjk_latin_variants("Gurenge / 紅蓮華");
        assert!(v2.contains(&"紅蓮華".to_string()));
        assert!(v2.contains(&"Gurenge".to_string()));
    }

    #[test]
    fn test_decode_base64_and_kugou_lrc_bom() {
        // UTF-8 BOM + "[00:01.00]Hello\n[00:05.00]World"
        let b64 = "77u/WzAwOjAxLjAwXUhlbGxvClswMDowNS4wMF1Xb3JsZA==";
        let bytes = decode_base64(b64).expect("valid base64");
        let text = String::from_utf8(bytes).expect("valid utf8");
        assert!(text.starts_with('\u{FEFF}'));
        let parsed = parse_lrc(&text);
        assert_eq!(parsed.len(), 2);
        assert_eq!(parsed[0].text, "Hello");
        assert_eq!(parsed[1].time_ms, 5000);
        assert_eq!(parsed[1].text, "World");
        assert!(decode_base64("!!!invalid!!!").is_none());
    }

    #[test]
    fn test_extract_genius_lyrics_containers() {
        let html = r#"
            <html><body>
            <div data-lyrics-container="true">Line one &amp; two<br/>Line three&#x27;s test<br>Line four</div>
            <div data-lyrics-container="true"><span>Chorus &quot;hey&quot;</span><br/>End line</div>
            </body></html>
        "#;
        let extracted = extract_genius_lyrics_from_html(html).expect("extracted genius lyrics");
        assert!(extracted.contains("Line one & two"));
        assert!(extracted.contains("Line three's test"));
        assert!(extracted.contains("Chorus \"hey\""));
    }

    #[test]
    fn test_candidate_scoring_prefers_duration_and_synced() {
        let synced_exact = score_candidate(
            "アイドル",
            "YOASOBI",
            Some(213),
            true,
            "アイドル",
            "YOASOBI",
            214.0,
        );
        let plain_exact = score_candidate(
            "アイドル",
            "YOASOBI",
            Some(213),
            false,
            "アイドル",
            "YOASOBI",
            214.0,
        );
        let wrong_dur = score_candidate(
            "アイドル",
            "YOASOBI",
            Some(90),
            true,
            "アイドル",
            "YOASOBI",
            214.0,
        );
        assert!(synced_exact > plain_exact);
        assert!(synced_exact > wrong_dur);
        assert!(synced_exact >= HIGH_CONFIDENCE_SYNCED_SCORE);
    }

    #[test]
    fn test_instrumental_placeholder_filter() {
        assert!(is_instrumental_placeholder("[00:00.00]纯音乐，请欣赏"));
        assert!(is_instrumental_placeholder("This song is an instrumental"));
        assert!(!is_usable_synced_lrc("[00:00.00]纯音乐，请欣赏"));
        assert!(!is_usable_synced_lrc(
            "[00:01.00]Only two lines\n[00:05.00]Should be rejected"
        ));
        assert!(is_usable_synced_lrc(
            "[00:01.00]First real lyric\n[00:05.00]Second real lyric\n[00:09.00]Third real lyric"
        ));
    }

    #[test]
    fn test_strip_tilde_and_anime_ost_suffixes() {
        assert_eq!(clean_for_lyrics_query("GO!!! ~NARUTO OPENING"), "GO!!!");
        assert_eq!(
            clean_for_lyrics_query("Blue Bird ～Naruto Shippuden OP～"),
            "Blue Bird"
        );
        assert_eq!(clean_for_lyrics_query("Sign - TV Size"), "Sign");
        assert_eq!(
            clean_for_lyrics_query("Silhouette - Opening Theme"),
            "Silhouette"
        );
    }

    #[test]
    fn test_parse_lrc_strips_enhanced_inline_word_timestamps() {
        let lrc = "[00:12.00]<00:12.00>We <00:12.40>are <00:12.80>fighting <00:13.20>dreamers\n[00:16.50]<00:16.50>高みを目指して";
        let parsed = parse_lrc(lrc);
        assert_eq!(parsed.len(), 2);
        assert_eq!(parsed[0].text, "We are fighting dreamers");
        assert_eq!(parsed[1].text, "高みを目指して");
        assert!(!parsed[0].text.contains('<'));
        assert!(!parsed[1].text.contains('<'));
    }

    #[test]
    fn test_synced_first_never_blocked_by_higher_scoring_plain() {
        let dq = decompose_query_parts("GO!!! ~NARUTO OPENING", "FLOW", "", "", 93_000);
        let plain = ScoredCandidate {
            source: "lrclib".to_string(),
            title: "GO!!!".to_string(),
            artist: "FLOW".to_string(),
            duration_secs: Some(93),
            synced_lrc: None,
            plain_lyrics: Some(
                "We are fighting dreamers\nTakami wo mezashite\nFighting dreamers".to_string(),
            ),
            is_synced: false,
            is_instrumental: false,
            score: 95.0,
        };
        let synced = ScoredCandidate {
            source: "kugou".to_string(),
            title: "GO!!!".to_string(),
            artist: "FLOW".to_string(),
            duration_secs: Some(236),
            synced_lrc: Some(
                "[00:12.00]We are fighting dreamers\n[00:16.00]Line 2\n[00:20.00]Line 3"
                    .to_string(),
            ),
            plain_lyrics: None,
            is_synced: true,
            is_instrumental: false,
            score: 66.0,
        };

        let mut best_synced = None;
        let mut best_inst = None;
        let mut best_plain = None;
        record_candidate(
            plain,
            &dq,
            &mut best_synced,
            &mut best_inst,
            &mut best_plain,
        );
        record_candidate(
            synced,
            &dq,
            &mut best_synced,
            &mut best_inst,
            &mut best_plain,
        );

        let chosen =
            select_best_synced_first(best_synced, best_inst, best_plain).expect("must pick synced");
        assert!(chosen.is_synced);
        assert_eq!(chosen.source, "kugou");
    }

    #[test]
    fn test_strict_gate_rejects_short_title_and_wrong_artist_false_positives() {
        let valid_lrc = "[00:05.00]Line one\n[00:10.00]Line two\n[00:15.00]Line three".to_string();

        // 1. Short title "99" by "MOB CHOIR" MUST reject synced "99 Problems" by "JAY-Z"
        let dq_99 = decompose_query_parts("99", "MOB CHOIR", "", "", 90_000);
        let jayz = ScoredCandidate {
            source: "lrclib".to_string(),
            title: "99 Problems".to_string(),
            artist: "JAY-Z".to_string(),
            duration_secs: Some(90),
            synced_lrc: Some(valid_lrc.clone()),
            plain_lyrics: None,
            is_synced: true,
            is_instrumental: false,
            score: 88.0,
        };
        assert!(!passes_auto_match_gates(&jayz, &dq_99));

        // Even same artist "MOB CHOIR" MUST reject "99 Problems" for short title "99"
        let wrong_title_same_artist = ScoredCandidate {
            artist: "MOB CHOIR".to_string(),
            ..jayz.clone()
        };
        assert!(!passes_auto_match_gates(&wrong_title_same_artist, &dq_99));

        // 2. "again" by "YUI" MUST reject synced "Again" by "Fetty Wap" (wrong artist)
        let dq_again = decompose_query_parts("again", "YUI", "", "", 254_000);
        let fetty = ScoredCandidate {
            source: "kugou".to_string(),
            title: "Again".to_string(),
            artist: "Fetty Wap".to_string(),
            duration_secs: Some(254),
            synced_lrc: Some(valid_lrc.clone()),
            plain_lyrics: None,
            is_synced: true,
            is_instrumental: false,
            score: 93.0,
        };
        assert!(!passes_auto_match_gates(&fetty, &dq_again));

        // 3. "GO!!! ~NARUTO OPENING" (93s) by "FLOW" MUST accept "GO!!!" by "FLOW"
        let dq_go = decompose_query_parts("GO!!! ~NARUTO OPENING", "FLOW", "", "", 93_000);
        let flow_full = ScoredCandidate {
            source: "netease".to_string(),
            title: "GO!!!".to_string(),
            artist: "FLOW".to_string(),
            duration_secs: Some(236),
            synced_lrc: Some(valid_lrc.clone()),
            plain_lyrics: None,
            is_synced: true,
            is_instrumental: false,
            score: 66.0,
        };
        assert!(passes_auto_match_gates(&flow_full, &dq_go));

        // 4. First timestamp after track duration MUST be rejected
        let after_end = ScoredCandidate {
            synced_lrc: Some(
                "[02:00.00]Too late 1\n[02:10.00]Too late 2\n[02:20.00]Too late 3".to_string(),
            ),
            ..flow_full
        };
        assert!(!passes_auto_match_gates(&after_end, &dq_go));
    }

    #[test]
    fn test_strict_gate_cjk_romaji_and_multi_artist_matching() {
        let sim_yk = artist_similarity("Yonezu Kenshi", "米津玄師");
        let sim_ky = artist_similarity("Kenshi Yonezu", "米津玄師");
        assert!(
            sim_yk >= 0.50,
            "Yonezu Kenshi vs 米津玄師 sim={sim_yk}, translit={:?}",
            transliterate_text("米津玄師")
        );
        assert!(
            sim_ky >= 0.50,
            "Kenshi Yonezu vs 米津玄師 sim={sim_ky}, translit={:?}",
            transliterate_text("米津玄師")
        );
        assert!(artist_similarity("Hitorie", "ヒトリエ") >= 0.95);
        assert!(artist_similarity("Aimer, SawanoHiroyuki", "Aimer") >= 0.95);
        assert!(artist_similarity("Fetty Wap", "YUI") < 0.20);
    }

    #[test]
    fn test_clear_auto_lyrics_cache_preserves_custom_and_manual_rows() {
        let dir = std::env::temp_dir().join(format!("lirvelo_clear_cache_{}", now_ts()));
        fs::create_dir_all(&dir).unwrap();
        let db = dir.join("test.sqlite3").to_string_lossy().to_string();
        crate::api::library::initialize_database(db.clone()).unwrap();

        {
            let conn = get_connection(&db).unwrap();
            conn.execute_batch(
                "INSERT INTO tracks(id,path,title,file_modified,added_at) VALUES
                    (1,'/a.flac','A',1,1),
                    (2,'/b.flac','B',1,1),
                    (3,'/c.flac','C',1,1),
                    (4,'/d.flac','D',1,1),
                    (5,'/e.flac','E',1,1);
                 INSERT INTO lyrics(track_id,source,synced_lrc,plain,status,fetched_at,last_attempt_at) VALUES
                    (1,'lrclib','[00:01.00]a',NULL,'found',1,1),
                    (2,'kugou','[00:01.00]b',NULL,'found',1,1),
                    (3,'cascade',NULL,NULL,'not_found',1,1),
                    (4,'manual','[00:01.00]manual',NULL,'found',1,1),
                    (5,'custom',NULL,'custom plain','found',1,1);",
            )
            .unwrap();
        }

        let cleared = clear_auto_lyrics_cache(db.clone()).unwrap();
        assert_eq!(cleared, 3);

        let conn = get_connection(&db).unwrap();
        let remaining: Vec<(i64, String)> = conn
            .prepare("SELECT track_id, source FROM lyrics ORDER BY track_id")
            .unwrap()
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))
            .unwrap()
            .map(Result::unwrap)
            .collect();
        assert_eq!(
            remaining,
            vec![(4, "manual".to_string()), (5, "custom".to_string())]
        );

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_validate_genius_url_blocks_spoofed_hosts() {
        assert!(validate_genius_url("https://genius.com/Flow-go-lyrics").is_some());
        assert!(validate_genius_url("http://genius.com/Flow-go-lyrics").is_none());
        assert!(validate_genius_url("https://genius.com@evil.example/lyrics").is_none());
        assert!(validate_genius_url("https://genius.com.evil.example/lyrics").is_none());
        assert!(validate_genius_url("https://127.0.0.1/genius.com").is_none());
    }

    #[test]
    fn test_is_likely_instrumental_metadata() {
        // Explicit vocal-less / instrumental markers -> true
        assert!(is_likely_instrumental_metadata(
            "Gurenge (Instrumental)",
            "Demon Slayer",
            "/music/02 Gurenge (Instrumental).flac"
        ));
        assert!(is_likely_instrumental_metadata(
            "Unravel (Off Vocal)",
            "",
            "/music/unravel.mp3"
        ));
        assert!(is_likely_instrumental_metadata(
            "Piano Sonata No. 14 in C-sharp minor",
            "Beethoven Complete Sonatas",
            "/music/moonlight.flac"
        ));
        assert!(is_likely_instrumental_metadata(
            "Main Theme (BGM)",
            "Anime OST",
            "/music/bgm01.mp3"
        ));
        assert!(is_likely_instrumental_metadata(
            "Cello Suite No. 1, BWV 1007: I. Prelude (Allegro)",
            "Bach",
            "/music/bwv1007.flac"
        ));

        // Normal vocal tracks -> false
        assert!(!is_likely_instrumental_metadata(
            "GO!!! ~NARUTO OPENING",
            "FLOW",
            "/music/FLOW - GO!!!.flac"
        ));
        assert!(!is_likely_instrumental_metadata(
            "again",
            "HOLIDAYS IN THE SUN",
            "/music/YUI - again.mp3"
        ));
        assert!(!is_likely_instrumental_metadata(
            "Righteous",
            "Legends Never Die",
            "/music/Juice WRLD - Righteous.flac"
        ));
    }

    #[test]
    fn test_provider_instrumental_flag_persists_in_sqlite() {
        let dir = std::env::temp_dir().join(format!("lirvelo_inst_persist_{}", now_ts()));
        fs::create_dir_all(&dir).unwrap();
        let db = dir.join("test.sqlite3").to_string_lossy().to_string();
        crate::api::library::initialize_database(db.clone()).unwrap();

        // 1. Verify LRCLIB instrumental:true produces a gated instrumental candidate
        let dq = decompose_query_parts(
            "River Flows in You",
            "Yiruma",
            "First Love",
            "/music/river.flac",
            188_000,
        );
        let lrclib_item = LrclibResponse {
            track_name: Some("River Flows in You".to_string()),
            artist_name: Some("Yiruma".to_string()),
            duration: Some(188.0),
            plain_lyrics: None,
            synced_lyrics: None,
            instrumental: Some(true),
        };
        let cand = extract_lrclib_candidate(lrclib_item, &dq).expect("instrumental candidate");
        assert!(cand.is_instrumental);
        assert!(passes_auto_match_gates(&cand, &dq));

        // Wrong artist must NOT pass instrumental confirmation gate
        let wrong_artist_cand = ScoredCandidate {
            artist: "Someone Else".to_string(),
            ..cand.clone()
        };
        assert!(!passes_auto_match_gates(&wrong_artist_cand, &dq));

        // 2. Verify SQLite persistence + Stage 0 cache hit + coverage + manual override
        {
            let conn = get_connection(&db).unwrap();
            conn.execute_batch(
                "INSERT INTO tracks(id,path,title,artist,duration_ms,file_modified,added_at) VALUES
                    (1,'/music/river.flac','River Flows in You','Yiruma',188000,1,1),
                    (2,'/music/unravel_inst.flac','Unravel (Instrumental)','TK',238000,1,1);
                 INSERT INTO lyrics(track_id,source,synced_lrc,plain,status,fetched_at,last_attempt_at) VALUES
                    (1,'lrclib',NULL,NULL,'instrumental',10,10);",
            )
            .unwrap();
        }

        // Cached provider instrumental row returns immediately with is_instrumental = true
        let cached = get_lyrics(db.clone(), 1, false, false)
            .unwrap()
            .expect("cached instrumental");
        assert!(cached.is_instrumental);
        assert!(!cached.is_synced);
        assert_eq!(cached.source, "lrclib");

        // Without network, track 2 is NOT short-circuited to instrumental at 0ms
        let offline = get_lyrics(db.clone(), 2, false, false).unwrap();
        assert!(offline.is_none());

        // Title-only instrumental check still detects explicit title markers
        assert!(is_title_explicit_instrumental("Main Theme (Instrumental)"));
        // Folder/album names alone do NOT trigger title-only instrumental detection
        assert!(!is_title_explicit_instrumental("Regular Vocal Song"));

        // Coverage counts cached provider instrumental row accurately
        let stats = get_lyrics_coverage(db.clone()).unwrap();
        assert_eq!(stats.total_tracks, 2);
        assert_eq!(stats.instrumental_count, 1);
        assert_eq!(stats.synced_count, 0);

        // User saving custom lyrics overrides instrumental status
        save_custom_lyrics(
            db.clone(),
            1,
            Some("[00:01.00]Line 1\n[00:05.00]Line 2\n[00:09.00]Line 3".to_string()),
            None,
            "custom".to_string(),
        )
        .unwrap();
        let custom = get_lyrics(db.clone(), 1, false, false)
            .unwrap()
            .expect("custom lyrics override");
        assert!(!custom.is_instrumental);
        assert!(custom.is_synced);
        assert_eq!(custom.source, "custom");

        // clear_auto_lyrics_cache clears auto-detected cached rows (not_found/instrumental) while preserving custom
        get_connection(&db)
            .unwrap()
            .execute(
                "INSERT INTO lyrics(track_id, source, synced_lrc, plain, status, fetched_at, last_attempt_at) VALUES (2, 'heuristic', NULL, NULL, 'instrumental', 20, 20)",
                [],
            )
            .unwrap();
        let cleared = clear_auto_lyrics_cache(db.clone()).unwrap();
        assert_eq!(cleared, 1);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_rate_limit_cooldown_skips_and_resumes() {
        let base_now: u64 = 1_700_000_000;
        // Reset slot to 0 before asserting
        PROVIDER_COOLDOWN_UNTIL[ProviderId::Genius as usize].store(0, Ordering::Relaxed);
        assert!(!is_provider_in_cooldown_at(ProviderId::Genius, base_now));

        trigger_provider_cooldown_at(ProviderId::Genius, base_now, CIRCUIT_BREAKER_COOLDOWN_SECS);
        assert!(is_provider_in_cooldown_at(ProviderId::Genius, base_now));
        assert!(is_provider_in_cooldown_at(
            ProviderId::Genius,
            base_now + CIRCUIT_BREAKER_COOLDOWN_SECS - 1
        ));
        assert!(!is_provider_in_cooldown_at(
            ProviderId::Genius,
            base_now + CIRCUIT_BREAKER_COOLDOWN_SECS
        ));
        assert!(!is_provider_in_cooldown_at(
            ProviderId::Genius,
            base_now + CIRCUIT_BREAKER_COOLDOWN_SECS + 5
        ));
        // Clean up global slot so other tests are unaffected
        PROVIDER_COOLDOWN_UNTIL[ProviderId::Genius as usize].store(0, Ordering::Relaxed);
    }

    #[test]
    fn test_provider_circuit_breaker_three_strikes_and_reset() {
        let base_now: u64 = 1_750_000_000;
        let idx = ProviderId::QqMusic as usize;
        PROVIDER_COOLDOWN_UNTIL[idx].store(0, Ordering::Relaxed);
        PROVIDER_FAILURE_STREAK[idx].store(0, Ordering::Relaxed);

        // Strike 1 & 2 do NOT trip cooldown yet
        assert!(!record_provider_failure_at(ProviderId::QqMusic, base_now));
        assert!(!is_provider_in_cooldown_at(ProviderId::QqMusic, base_now));
        assert!(!record_provider_failure_at(ProviderId::QqMusic, base_now));
        assert!(!is_provider_in_cooldown_at(ProviderId::QqMusic, base_now));

        // Healthy response resets streak back to 0
        record_provider_success(ProviderId::QqMusic);
        assert_eq!(PROVIDER_FAILURE_STREAK[idx].load(Ordering::Relaxed), 0);

        // Now 3 consecutive failures trip the 5-minute (300s) cooldown
        assert!(!record_provider_failure_at(ProviderId::QqMusic, base_now));
        assert!(!record_provider_failure_at(ProviderId::QqMusic, base_now));
        assert!(record_provider_failure_at(ProviderId::QqMusic, base_now));
        assert!(is_provider_in_cooldown_at(ProviderId::QqMusic, base_now));
        assert!(is_provider_in_cooldown_at(
            ProviderId::QqMusic,
            base_now + CIRCUIT_BREAKER_COOLDOWN_SECS - 1
        ));
        assert!(!is_provider_in_cooldown_at(
            ProviderId::QqMusic,
            base_now + CIRCUIT_BREAKER_COOLDOWN_SECS
        ));

        PROVIDER_COOLDOWN_UNTIL[idx].store(0, Ordering::Relaxed);
        PROVIDER_FAILURE_STREAK[idx].store(0, Ordering::Relaxed);
    }

    #[test]
    fn test_negative_cache_ttl_seven_days_skips_auto_refetch() {
        let now = now_ts();
        assert!(is_negative_cache_fresh(now - 60, 0, now));
        assert!(is_negative_cache_fresh(
            now - NEGATIVE_CACHE_TTL_SECS + 1,
            0,
            now
        ));
        assert!(!is_negative_cache_fresh(
            now - NEGATIVE_CACHE_TTL_SECS,
            0,
            now
        ));
        assert!(!is_negative_cache_fresh(0, 0, now));

        let dir = std::env::temp_dir().join(format!("lirvelo_neg_ttl_{now}"));
        fs::create_dir_all(&dir).unwrap();
        let db = dir.join("test.sqlite3").to_string_lossy().to_string();
        crate::api::library::initialize_database(db.clone()).unwrap();

        {
            let conn = get_connection(&db).unwrap();
            conn.execute_batch(&format!(
                "INSERT INTO tracks(id,path,title,artist,duration_ms,file_modified,added_at)
                 VALUES (1,'/music/rare_song.flac','Rare Unlisted Song','Unknown Indie',210000,1,1);
                 INSERT INTO lyrics(track_id,source,synced_lrc,plain,status,fetched_at,last_attempt_at,last_checked_at)
                 VALUES (1,'cascade',NULL,NULL,'not_found',{now},{now},{now});"
            ))
            .unwrap();
        }

        // Fresh negative cache must return Ok(None) immediately with 0 network calls
        let start = Instant::now();
        let res = get_lyrics(db.clone(), 1, true, false).unwrap();
        assert!(res.is_none());
        assert!(
            start.elapsed() < Duration::from_millis(200),
            "expected instant negative-cache short-circuit without network call"
        );

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_qq_music_lyric_decoding_and_instrumental_detection() {
        // 1. Plain nobase64=1 JSON lyric with HTML entities
        let plain_qq =
            "[00:01.00]I&apos;m standing &amp; singing\n[00:05.00]Line two\n[00:09.00]Line three";
        let decoded_plain = decode_qq_music_lyric_text(plain_qq).expect("decoded plain QQ LRC");
        assert!(decoded_plain.contains("I'm standing & singing"));
        assert!(is_usable_synced_lrc(&decoded_plain));

        // 2. Base64-encoded QQ Music LRC fallback
        let b64 =
            "WzAwOjAxLjAwXUZpcnN0IGxpbmUKWzAwOjA1LjAwXVNlY29uZCBsaW5lClswMDowOS4wMF1UaGlyZCBsaW5l";
        let decoded_b64 = decode_qq_music_lyric_text(b64).expect("decoded base64 QQ LRC");
        assert!(is_usable_synced_lrc(&decoded_b64));

        // 3. QQ Music pure-music instrumental placeholder
        let inst_qq = "[00:00.00]此歌曲为没有填词的纯音乐，请您欣赏";
        let decoded_inst = decode_qq_music_lyric_text(inst_qq).expect("decoded inst");
        assert!(is_instrumental_placeholder(&decoded_inst));
        assert!(!is_usable_synced_lrc(&decoded_inst));
    }

    #[test]
    fn test_mark_track_instrumental_persists_and_survives_clear_auto_cache() {
        let dir = std::env::temp_dir().join(format!("lirvelo_manual_inst_{}", now_ts()));
        fs::create_dir_all(&dir).unwrap();
        let db = dir.join("test.sqlite3").to_string_lossy().to_string();
        crate::api::library::initialize_database(db.clone()).unwrap();

        {
            let conn = get_connection(&db).unwrap();
            conn.execute_batch(
                "INSERT INTO tracks(id,path,title,artist,duration_ms,file_modified,added_at) VALUES
                    (1,'/music/ambient.flac','Ambient Drift','Artist A',240000,1,1),
                    (2,'/music/auto.flac','Auto Song','Artist B',200000,1,1);
                 INSERT INTO lyrics(track_id,source,synced_lrc,plain,status,fetched_at,last_attempt_at,last_checked_at) VALUES
                    (2,'lrclib','[00:01.00]a\n[00:05.00]b\n[00:09.00]c',NULL,'found',1,1,1);",
            )
            .unwrap();
        }

        mark_track_instrumental(db.clone(), 1).unwrap();
        let res = get_lyrics(db.clone(), 1, false, false)
            .unwrap()
            .expect("manual instrumental row");
        assert!(res.is_instrumental);
        assert_eq!(res.source, "manual_instrumental");

        let cleared = clear_auto_lyrics_cache(db.clone()).unwrap();
        assert_eq!(cleared, 1);

        // Manually marked instrumental MUST survive clear_auto_lyrics_cache
        let after_clear = get_lyrics(db.clone(), 1, false, false)
            .unwrap()
            .expect("manual instrumental must be preserved");
        assert!(after_clear.is_instrumental);
        assert_eq!(after_clear.source, "manual_instrumental");

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_expanded_instrumental_heuristics() {
        assert!(is_likely_instrumental_metadata(
            "Opening Theme (OST)",
            "Soundtrack",
            "/music/opening_ost.flac"
        ));
        assert!(is_likely_instrumental_metadata(
            "Main Theme (Orchestral)",
            "",
            "/music/main.flac"
        ));
        assert!(is_likely_instrumental_metadata(
            "Sunset (Acoustic Inst)",
            "",
            "/music/sunset.mp3"
        ));
        assert!(is_likely_instrumental_metadata(
            "Waltz in C-sharp minor, Op. 64 No. 2",
            "Chopin",
            "/music/waltz.flac"
        ));
        assert!(is_likely_instrumental_metadata(
            "Nocturne Op. 9 No. 2",
            "Chopin",
            "/music/nocturne.flac"
        ));

        // Vocal pop tracks with album "(OST)" or single-word title "Symphony" stay false
        assert!(!is_likely_instrumental_metadata(
            "GO!!! ~NARUTO OPENING",
            "Naruto (OST)",
            "/music/flow_go.flac"
        ));
        assert!(!is_likely_instrumental_metadata(
            "Symphony",
            "What Is Love?",
            "/music/clean_bandit_symphony.mp3"
        ));
    }

    #[test]
    fn test_cancel_bulk_lyrics_download_sets_flag() {
        let _guard = super::bulk_tests::TEST_BULK_LOCK.lock().unwrap();
        CANCEL_BULK_DOWNLOAD.store(false, Ordering::SeqCst);
        assert!(!is_cancelled(Some(&CANCEL_BULK_DOWNLOAD)));
        cancel_bulk_lyrics_download();
        assert!(is_cancelled(Some(&CANCEL_BULK_DOWNLOAD)));
        CANCEL_BULK_DOWNLOAD.store(false, Ordering::SeqCst);
    }

    #[test]
    fn test_word_boundary_safety_english_and_turkish_noise_stripping() {
        // Word-boundary safety: "Alive", "Deliverance", "live_recording" must NOT be stripped
        assert_eq!(
            clean_for_lyrics_query("Pearl Jam - Alive (Alive)"),
            "Pearl Jam - Alive (Alive)"
        );
        assert_eq!(
            clean_for_lyrics_query("Deliverance (Live)"),
            "Deliverance (Live)"
        );
        assert_eq!(
            clean_for_lyrics_query("Track (live_recording)"),
            "Track (live_recording)"
        );

        // English noise tags stripped
        assert_eq!(clean_for_lyrics_query("Song (Slowed + Reverb)"), "Song");
        assert_eq!(clean_for_lyrics_query("Song [Sped Up]"), "Song");
        assert_eq!(clean_for_lyrics_query("Song (Nightcore)"), "Song");
        assert_eq!(clean_for_lyrics_query("Song - 8D Audio"), "Song");

        // Turkish noise tags & Unicode casing stripped
        assert_eq!(clean_for_lyrics_query("İSTANBUL (Resmi Klip)"), "İSTANBUL");
        assert_eq!(clean_for_lyrics_query("Şarkı (Yavaşlatılmış)"), "Şarkı");
        assert_eq!(clean_for_lyrics_query("Parça - Resmi Video"), "Parça");

        // Version tags use original-first + cleaned fallback in decompose_query_parts
        let dq_tr = decompose_query_parts("Parça (Canlı)", "Sanatçı", "", "", 200_000);
        assert_eq!(dq_tr.clean_title, "Parça (Canlı)");
        assert!(dq_tr.title_variants.contains(&"Parça (Canlı)".to_string()));
        assert!(dq_tr.title_variants.contains(&"Parça".to_string()));

        let dq_en = decompose_query_parts("Deliverance (Live)", "Opeth", "", "", 300_000);
        assert_eq!(dq_en.clean_title, "Deliverance (Live)");
        assert!(dq_en.title_variants.contains(&"Deliverance".to_string()));
    }

    #[test]
    fn test_parse_retry_after_secs_clamps_bounds() {
        assert_eq!(super::providers::parse_retry_after_secs("30"), Some(30));
        assert_eq!(super::providers::parse_retry_after_secs("1"), Some(5));
        assert_eq!(super::providers::parse_retry_after_secs("9999"), Some(600));
        assert_eq!(super::providers::parse_retry_after_secs("invalid"), None);
    }

    #[test]
    fn test_multi_pass_lyrics_waterfall_and_non_blocking_folder_heuristic() {
        // Folder/album containing OST/Score/Instrumental must not block title check
        assert!(!is_title_explicit_instrumental("Let It Go"));
        assert!(is_title_explicit_instrumental("Let It Go (Instrumental)"));

        // Pass 1: Artist - Title split; Pass 2: feat. stripping; deduplicated
        let fallbacks = build_fallback_search_queries(
            "Daft Punk - Get Lucky (feat. Pharrell Williams)",
            "Daft Punk feat. Pharrell Williams",
            "Daft Punk feat. Pharrell Williams",
            "Daft Punk - Get Lucky",
        );
        assert_eq!(fallbacks.len(), 2);
        assert_eq!(
            fallbacks[0],
            ("Daft Punk".to_string(), "Get Lucky".to_string())
        );
        assert_eq!(
            fallbacks[1],
            ("Daft Punk".to_string(), "Daft Punk - Get Lucky".to_string())
        );

        // Deduplication skips passes identical to primary clean query
        let deduped = build_fallback_search_queries(
            "Simple Song",
            "Simple Artist",
            "Simple Artist",
            "Simple Song",
        );
        assert!(deduped.is_empty());
    }
}
