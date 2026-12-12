use std::sync::atomic::{AtomicBool, Ordering};

static ONLINE_CONSENT: AtomicBool = AtomicBool::new(false);

#[flutter_rust_bridge::frb(sync)]
pub fn set_online_consent(granted: bool) {
    ONLINE_CONSENT.store(granted, Ordering::SeqCst);
    if !granted {
        super::lyrics::cancel_bulk_lyrics_download();
    }
}

pub(crate) fn require_online_consent() -> Result<(), String> {
    if ONLINE_CONSENT.load(Ordering::SeqCst) {
        Ok(())
    } else {
        Err("ONLINE_CONSENT_REQUIRED".to_string())
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn online_is_disabled_by_default() {
        assert!(super::require_online_consent().is_err());
        assert_eq!(
            crate::api::playlist_import::import_playlist_from_url(
                ":memory:".to_owned(),
                "https://open.spotify.com/playlist/test".to_owned(),
                true,
            )
            .unwrap_err(),
            "ONLINE_CONSENT_REQUIRED"
        );
        assert_eq!(
            crate::api::lyrics::search_lyrics_candidates("test".to_owned(), None, None)
                .unwrap_err(),
            "ONLINE_CONSENT_REQUIRED"
        );
    }
}

#[flutter_rust_bridge::frb(init)]
pub fn init_app() {
    #[cfg(target_os = "android")]
    {
        let scan_timing = option_env!("LIRVELO_SCAN_TIMING") == Some("1");
        let level_spec = if cfg!(debug_assertions) || scan_timing {
            "error,rust_lib_lirvelo=info"
        } else {
            "error"
        };
        let max_level = if cfg!(debug_assertions) || scan_timing {
            log::LevelFilter::Info
        } else {
            log::LevelFilter::Error
        };
        let filter = android_logger::FilterBuilder::new()
            .parse(level_spec)
            .build();
        let _ = android_logger::init_once(
            android_logger::Config::default()
                .with_max_level(max_level)
                .with_filter(filter),
        );
    }
    flutter_rust_bridge::setup_default_user_utils();
}
