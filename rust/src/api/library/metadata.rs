use super::*;
use std::sync::Condvar;

pub(super) const MAX_COVER_DIMENSION: u32 = 4096;
pub(super) const MAX_COVER_PIXELS: u64 = 16_777_216; // 4096 * 4096
pub(super) const MAX_COVER_DECODE_ALLOC_BYTES: u64 = 80 * 1024 * 1024;

#[flutter_rust_bridge::frb(ignore)]
pub(crate) enum BoundedDecodeResult {
    Decoded(image::DynamicImage),
    RejectedDimensions {
        #[cfg_attr(not(test), allow(dead_code))]
        width: u32,
        #[cfg_attr(not(test), allow(dead_code))]
        height: u32,
    },
    DecodeFailed,
}

#[flutter_rust_bridge::frb(ignore)]
pub(crate) fn decode_cover_bounded(bytes: &[u8]) -> BoundedDecodeResult {
    let reader = match image::ImageReader::new(std::io::Cursor::new(bytes)).with_guessed_format() {
        Ok(r) => r,
        Err(_) => return BoundedDecodeResult::DecodeFailed,
    };
    let (width, height) = match reader.into_dimensions() {
        Ok(dims) => dims,
        Err(_) => return BoundedDecodeResult::DecodeFailed,
    };
    let pixels = u64::from(width) * u64::from(height);
    if width == 0
        || height == 0
        || width > MAX_COVER_DIMENSION
        || height > MAX_COVER_DIMENSION
        || pixels > MAX_COVER_PIXELS
    {
        log::warn!(
            "Rejecting oversized cover image dimensions: {width}x{height} ({pixels} pixels)"
        );
        return BoundedDecodeResult::RejectedDimensions { width, height };
    }
    let mut reader = match image::ImageReader::new(std::io::Cursor::new(bytes)).with_guessed_format()
    {
        Ok(r) => r,
        Err(_) => return BoundedDecodeResult::DecodeFailed,
    };
    let mut limits = image::Limits::default();
    limits.max_image_width = Some(MAX_COVER_DIMENSION);
    limits.max_image_height = Some(MAX_COVER_DIMENSION);
    limits.max_alloc = Some(MAX_COVER_DECODE_ALLOC_BYTES);
    reader.limits(limits);
    match reader.decode() {
        Ok(img) => BoundedDecodeResult::Decoded(img),
        Err(_) => BoundedDecodeResult::DecodeFailed,
    }
}

struct InFlightGuard<'a, T: Eq + std::hash::Hash> {
    lock: &'a Mutex<HashSet<T>>,
    cv: &'a Condvar,
    key: Option<T>,
}

impl<T: Eq + std::hash::Hash> Drop for InFlightGuard<'_, T> {
    fn drop(&mut self) {
        if let Some(key) = self.key.take() {
            if let Ok(mut set) = self.lock.lock() {
                set.remove(&key);
            }
            self.cv.notify_all();
        }
    }
}

#[flutter_rust_bridge::frb(ignore)]
pub(super) struct CoverScanCache {
    covers: Mutex<HashMap<String, Option<String>>>,
    in_flight_covers: (Mutex<HashSet<String>>, Condvar),
    dir_covers: Mutex<HashMap<PathBuf, Option<PathBuf>>>,
    in_flight_dirs: (Mutex<HashSet<PathBuf>>, Condvar),
    #[cfg(test)]
    dir_scans: AtomicUsize,
    #[cfg(test)]
    cover_decodes: AtomicUsize,
}

#[flutter_rust_bridge::frb(ignore)]
impl Default for CoverScanCache {
    fn default() -> Self {
        Self::new(HashMap::new())
    }
}

#[flutter_rust_bridge::frb(ignore)]
impl CoverScanCache {
    pub(super) fn new(preloaded: HashMap<String, String>) -> Self {
        let covers = preloaded.into_iter().map(|(k, v)| (k, Some(v))).collect();
        Self {
            covers: Mutex::new(covers),
            in_flight_covers: (Mutex::new(HashSet::new()), Condvar::new()),
            dir_covers: Mutex::new(HashMap::new()),
            in_flight_dirs: (Mutex::new(HashSet::new()), Condvar::new()),
            #[cfg(test)]
            dir_scans: AtomicUsize::new(0),
            #[cfg(test)]
            cover_decodes: AtomicUsize::new(0),
        }
    }

    pub(super) fn resolve_dir_cover(
        &self,
        dir: &Path,
        scanner: impl Fn(&Path) -> Option<PathBuf>,
    ) -> Option<PathBuf> {
        let key = dir.to_path_buf();
        let (lock, cv) = &self.in_flight_dirs;
        let _guard = loop {
            if let Ok(cache) = self.dir_covers.lock() {
                if let Some(cached) = cache.get(&key) {
                    return cached.clone();
                }
            }
            let mut in_flight = match lock.lock() {
                Ok(g) => g,
                Err(_) => return scanner(dir),
            };
            if in_flight.contains(&key) {
                let _guard = cv.wait(in_flight);
                continue;
            }
            in_flight.insert(key.clone());
            break InFlightGuard {
                lock,
                cv,
                key: Some(key.clone()),
            };
        };

        // Re-check cache after acquiring single-flight ownership.
        if let Ok(cache) = self.dir_covers.lock() {
            if let Some(cached) = cache.get(&key) {
                return cached.clone();
            }
        }
        #[cfg(test)]
        self.dir_scans.fetch_add(1, Ordering::Relaxed);
        let found = scanner(dir);
        if let Ok(mut cache) = self.dir_covers.lock() {
            cache.insert(key, found.clone());
        }
        found
    }

    pub(super) fn resolve_cover(
        &self,
        key: &str,
        encode: impl FnOnce() -> Option<String>,
    ) -> Option<String> {
        let key_owned = key.to_string();
        let (lock, cv) = &self.in_flight_covers;
        let _guard = loop {
            if let Ok(cache) = self.covers.lock() {
                if let Some(cached) = cache.get(&key_owned) {
                    return cached.clone();
                }
            }
            let mut in_flight = match lock.lock() {
                Ok(g) => g,
                Err(_) => return encode(),
            };
            if in_flight.contains(&key_owned) {
                let _guard = cv.wait(in_flight);
                continue;
            }
            in_flight.insert(key_owned.clone());
            break InFlightGuard {
                lock,
                cv,
                key: Some(key_owned.clone()),
            };
        };

        if let Ok(cache) = self.covers.lock() {
            if let Some(cached) = cache.get(&key_owned) {
                return cached.clone();
            }
        }
        #[cfg(test)]
        self.cover_decodes.fetch_add(1, Ordering::Relaxed);
        let result = encode();
        if let Ok(mut cache) = self.covers.lock() {
            cache.insert(key_owned, result.clone());
        }
        result
    }

    #[cfg(test)]
    pub(super) fn dir_scan_count(&self) -> usize {
        self.dir_scans.load(Ordering::Relaxed)
    }

    #[cfg(test)]
    pub(super) fn cover_decode_count(&self) -> usize {
        self.cover_decodes.load(Ordering::Relaxed)
    }

    #[cfg(test)]
    pub(super) fn cover_count(&self) -> usize {
        self.covers.lock().map(|c| c.len()).unwrap_or(0)
    }
}

#[cfg(test)]
pub(super) static TRACKED_DIR_READS: std::sync::Mutex<Option<(PathBuf, usize)>> =
    std::sync::Mutex::new(None);

pub(super) fn parse_replaygain(value: &str) -> Option<f64> {
    value
        .trim()
        .to_ascii_lowercase()
        .trim_end_matches("db")
        .trim()
        .parse::<f64>()
        .ok()
        .filter(|gain| gain.is_finite())
}

pub(super) fn parse_opus_r128(value: &str) -> Option<f64> {
    let q78 = value.trim().parse::<i16>().ok()?;
    Some(f64::from(q78) / 256.0 + 5.0)
}

pub(super) struct ParsedTrack {
    pub(super) path: String,
    pub(super) title: String,
    title_from_tag: bool,
    pub(super) artist: Option<String>,
    pub(super) album: Option<String>,
    album_artist: Option<String>,
    pub(super) duration_ms: Option<i64>,
    track_no: Option<i64>,
    pub(super) year: Option<i64>,
    format: Option<String>,
    bitrate: Option<i64>,
    sample_rate: Option<i64>,
    bit_depth: Option<i64>,
    channels: Option<i64>,
    cover_path: Option<String>,
    pub(super) file_modified: i64,
    pub(super) file_size: i64,
    pub(super) unreadable: bool,
    search_text: String,
    norm_artist: String,
    norm_album: String,
    rg_track_gain: Option<f64>,
    rg_album_gain: Option<f64>,
    rg_track_peak: Option<f64>,
}

pub(super) const UPSERT_TRACK_SQL: &str = "INSERT INTO tracks(
    path,title,artist,album,album_artist,duration_ms,track_no,year,format,
    bitrate,sample_rate,bit_depth,channels,cover_path,file_modified,file_size,added_at,
    unreadable,search_text,norm_artist,norm_album,replaygain_track_gain,replaygain_album_gain,replaygain_track_peak
) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,?17,?18,?19,?20,?21,?22,?23,?24)
ON CONFLICT(path) DO UPDATE SET
    title=CASE WHEN ?25 AND tracks.id NOT IN (SELECT track_id FROM track_metadata_overrides)
        THEN excluded.title ELSE tracks.title END,
    artist=CASE WHEN tracks.id IN (SELECT track_id FROM track_metadata_overrides)
        THEN tracks.artist ELSE COALESCE(excluded.artist, tracks.artist) END,
    album=CASE WHEN tracks.id IN (SELECT track_id FROM track_metadata_overrides)
        THEN tracks.album ELSE COALESCE(excluded.album, tracks.album) END,
    album_artist=COALESCE(excluded.album_artist, tracks.album_artist),
    duration_ms=excluded.duration_ms,
    track_no=COALESCE(excluded.track_no, tracks.track_no),
    year=CASE WHEN tracks.id IN (SELECT track_id FROM track_metadata_overrides)
        THEN tracks.year ELSE COALESCE(excluded.year, tracks.year) END,
    format=excluded.format,
    bitrate=excluded.bitrate,
    sample_rate=excluded.sample_rate,
    bit_depth=excluded.bit_depth,
    channels=excluded.channels,
    cover_path=CASE
        WHEN tracks.id IN (SELECT track_id FROM track_metadata_overrides WHERE cover_edited)
            OR tracks.cover_path LIKE '%/track_covers/%' OR tracks.cover_path LIKE '%\\track_covers\\%'
        THEN tracks.cover_path
        ELSE excluded.cover_path
    END,
    file_modified=excluded.file_modified,
    file_size=excluded.file_size,
    unreadable=excluded.unreadable,
    unavailable=0,
    search_text=excluded.search_text,
    norm_artist=excluded.norm_artist,
    norm_album=excluded.norm_album,
    replaygain_track_gain=excluded.replaygain_track_gain,
    replaygain_album_gain=excluded.replaygain_album_gain,
    replaygain_track_peak=excluded.replaygain_track_peak
RETURNING id,title,artist,album,album_artist";

pub(super) fn preload_cover_cache(covers_dir: &Path) -> HashMap<String, String> {
    let mut cache = HashMap::new();
    if let Ok(entries) = fs::read_dir(covers_dir) {
        for entry in entries.flatten() {
            let p = entry.path();
            if p.extension().and_then(|e| e.to_str()) == Some("jpg") {
                let valid = entry
                    .metadata()
                    .map(|m| m.is_file() && m.len() > 0)
                    .unwrap_or(false);
                if valid {
                    if let Some(stem) = p.file_stem().and_then(|s| s.to_str()) {
                        cache.insert(stem.to_string(), p.to_string_lossy().to_string());
                    }
                }
            }
        }
    }
    cache
}

fn scan_dir_for_sidecar_cover(dir: &Path) -> Option<PathBuf> {
    #[cfg(test)]
    if let Some((_, reads)) = TRACKED_DIR_READS
        .lock()
        .unwrap()
        .as_mut()
        .filter(|(path, _)| path == dir)
    {
        *reads += 1;
    }
    const NAMES: &[&str] = &[
        "cover.jpg",
        "cover.jpeg",
        "cover.png",
        "folder.jpg",
        "folder.jpeg",
        "folder.png",
        "front.jpg",
        "front.jpeg",
        "front.png",
        "album.jpg",
        "album.png",
    ];
    let entries = fs::read_dir(dir).ok()?;
    let mut best: Option<PathBuf> = None;
    let mut best_rank = usize::MAX;
    for entry in entries.flatten() {
        let fname_os = entry.file_name();
        let Some(fname) = fname_os.to_str() else {
            continue;
        };
        let lower = fname.to_ascii_lowercase();
        let Some(rank) = NAMES.iter().position(|&cand| cand == lower) else {
            continue;
        };
        if rank >= best_rank {
            continue;
        }
        let p = entry.path();
        let is_regular_file = fs::symlink_metadata(&p)
            .map(|m| m.file_type().is_file())
            .unwrap_or(false);
        if !is_regular_file {
            continue;
        }
        best_rank = rank;
        best = Some(p);
        if rank == 0 {
            break;
        }
    }
    best
}

pub(super) fn find_sidecar_cover_bytes(
    audio_path: &Path,
    cover_cache: Option<&CoverScanCache>,
) -> Option<Vec<u8>> {
    let dir = audio_path.parent()?;
    let chosen = match cover_cache {
        Some(cache) => cache.resolve_dir_cover(dir, scan_dir_for_sidecar_cover)?,
        None => scan_dir_for_sidecar_cover(dir)?,
    };
    let meta = fs::metadata(&chosen).ok()?;
    if meta.len() == 0 || meta.len() > 16 * 1024 * 1024 {
        return None;
    }
    fs::read(chosen).ok()
}

pub(super) fn is_audio(path: &Path) -> bool {
    path.extension()
        .and_then(|v| v.to_str())
        .is_some_and(|e| EXTENSIONS.contains(&e.to_ascii_lowercase().as_str()))
}

pub(super) fn parse_audio_metadata(
    path: &Path,
    modified: i64,
    file_size: i64,
    covers: &Path,
    cover_cache: Option<&CoverScanCache>,
) -> Option<ParsedTrack> {
    let parse_options = ParseOptions::new().parsing_mode(ParsingMode::Relaxed);
    let parsed = if file_size <= 0 {
        log::debug!("Audio unreadable: empty file");
        None
    } else {
        match Probe::open(path) {
            Ok(probe) => match probe.options(parse_options).read() {
                Ok(file) => Some(file),
                Err(e) => {
                    log::debug!("Audio unreadable: parse error ({:?})", e);
                    let mut cause = e.source();
                    while let Some(error) = cause {
                        if error.downcast_ref::<io::Error>().is_some_and(|io| {
                            matches!(io.kind(), ErrorKind::NotFound | ErrorKind::PermissionDenied)
                                || (io.raw_os_error().is_some()
                                    && io.kind() != ErrorKind::InvalidInput)
                        }) {
                            return None;
                        }
                        cause = error.source();
                    }
                    None
                }
            },
            Err(e) => {
                log::debug!("Audio unreadable: open error ({:?})", e);
                return None;
            }
        }
    };
    Some(build_parsed_track(
        path,
        modified,
        file_size,
        covers,
        cover_cache,
        parsed,
    ))
}

pub(super) fn build_parsed_track(
    path: &Path,
    modified: i64,
    file_size: i64,
    covers: &Path,
    cover_cache: Option<&CoverScanCache>,
    parsed: Option<lofty::file::TaggedFile>,
) -> ParsedTrack {
    let display = path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Unknown track")
        .to_owned();
    let unreadable = parsed.is_none();
    let mut title = display;
    let mut title_from_tag = false;
    let mut artist = None;
    let mut album = None;
    let mut album_artist = None;
    let mut track_no = None;
    let mut year = None;
    let mut cover_path = None;
    let mut rg_track_gain: Option<f64> = None;
    let mut rg_album_gain: Option<f64> = None;
    let mut rg_track_peak: Option<f64> = None;

    let (duration_ms, bitrate, sample_rate, bit_depth, channels, format) = if let Some(file) =
        parsed
    {
        let primary = file.primary_tag();
        let tags = || {
            primary.into_iter().chain(
                file.tags()
                    .iter()
                    .filter(|tag| !primary.is_some_and(|first| std::ptr::eq(first, *tag))),
            )
        };
        use lofty::tag::ItemKey;
        if let Some(tagged_title) = tags().find_map(|tag| clean_tag_text(tag.title())) {
            title = tagged_title;
            title_from_tag = true;
        }
        artist = tags().find_map(|tag| clean_tag_text(tag.artist()));
        album = tags().find_map(|tag| clean_tag_text(tag.album()));
        album_artist = tags().find_map(|tag| clean_tag_text(tag.get_string(ItemKey::AlbumArtist)));
        track_no = tags().find_map(|tag| tag.track().map(i64::from));
        year = tags().find_map(|tag| {
            tag.get_string(ItemKey::Year)
                .and_then(parse_year_str)
                .or_else(|| {
                    tag.get_string(ItemKey::RecordingDate)
                        .and_then(parse_year_str)
                })
        });
        if let Some(tag) = tags().next() {
            rg_track_gain = tag
                .get_string(ItemKey::ReplayGainTrackGain)
                .and_then(parse_replaygain);
            rg_album_gain = tag
                .get_string(ItemKey::ReplayGainAlbumGain)
                .and_then(parse_replaygain);
            rg_track_peak = tag
                .get_string(ItemKey::ReplayGainTrackPeak)
                .and_then(parse_replaygain)
                .filter(|peak| *peak > 0.0);
            if file.file_type() == lofty::file::FileType::Opus {
                rg_track_gain = tag
                    .get_string(ItemKey::R128TrackGain)
                    .and_then(parse_opus_r128)
                    .or(rg_track_gain);
                rg_album_gain = tag
                    .get_string(ItemKey::R128AlbumGain)
                    .and_then(parse_opus_r128)
                    .or(rg_album_gain);
            }
        }
        // Search across ALL tags in the file (ID3v2, VorbisComments, MP4, APE, etc.)
        // because FLAC/MP3 files often store CoverFront outside the primary tag.
        let preferred_pic = file
            .tags()
            .iter()
            .flat_map(|t| t.pictures().iter())
            .find(|p| p.pic_type() == lofty::picture::PictureType::CoverFront)
            .or_else(|| file.tags().iter().flat_map(|t| t.pictures().iter()).next());
        if let Some(pic) = preferred_pic {
            cover_path = cache_cover_dedup(pic.data(), covers, cover_cache);
        }
        if cover_path.is_none() {
            if let Some(sidecar) = find_sidecar_cover_bytes(path, cover_cache) {
                cover_path = cache_cover_dedup(&sidecar, covers, cover_cache);
            }
        }
        let props = file.properties();
        (
            Some(props.duration().as_millis() as i64),
            Some(i64::from(props.audio_bitrate().unwrap_or(0))),
            Some(i64::from(props.sample_rate().unwrap_or(0))),
            props.bit_depth().map(i64::from),
            Some(i64::from(props.channels().unwrap_or(0))),
            path.extension()
                .and_then(|x| x.to_str())
                .map(str::to_uppercase),
        )
    } else {
        (
            None,
            None,
            None,
            None,
            None,
            path.extension()
                .and_then(|x| x.to_str())
                .map(str::to_uppercase),
        )
    };

    let (search_text, norm_art, norm_alb) = track_search_fields(
        &title,
        artist.as_deref(),
        album.as_deref(),
        album_artist.as_deref(),
    );

    ParsedTrack {
        path: path.to_string_lossy().to_string(),
        title,
        title_from_tag,
        artist,
        album,
        album_artist,
        duration_ms,
        track_no,
        year,
        format,
        bitrate,
        sample_rate,
        bit_depth,
        channels,
        cover_path,
        file_modified: modified,
        file_size,
        unreadable,
        search_text,
        norm_artist: norm_art,
        norm_album: norm_alb,
        rg_track_gain,
        rg_album_gain,
        rg_track_peak,
    }
}

#[cfg_attr(not(test), allow(dead_code))]
pub(super) fn index_file(
    conn: &Connection,
    path: &Path,
    modified: i64,
    covers: &Path,
) -> Result<bool, String> {
    let file_size = fs::metadata(path).map(|m| m.len() as i64).unwrap_or(0);
    let track = parse_audio_metadata(path, modified, file_size, covers, None)
        .ok_or_else(|| "Audio file could not be opened".to_string())?;
    let tx = conn.unchecked_transaction().map_err(|e| e.to_string())?;
    {
        let mut stmt = tx.prepare(UPSERT_TRACK_SQL).map_err(|e| e.to_string())?;
        upsert_parsed_track(&tx, &mut stmt, &track, now())?;
    }
    tx.commit().map_err(|e| e.to_string())?;
    Ok(track.unreadable)
}

fn clean_tag_text(value: Option<impl AsRef<str>>) -> Option<String> {
    value
        .map(|value| value.as_ref().trim().to_owned())
        .filter(|value| !value.is_empty())
}

pub(super) fn upsert_parsed_track(
    conn: &Connection,
    stmt: &mut rusqlite::Statement<'_>,
    track: &ParsedTrack,
    added_at: i64,
) -> Result<(), String> {
    let (id, title, artist, album, album_artist): (
        i64,
        String,
        Option<String>,
        Option<String>,
        Option<String>,
    ) = stmt
        .query_row(
            params![
                track.path,
                track.title,
                track.artist,
                track.album,
                track.album_artist,
                track.duration_ms,
                track.track_no,
                track.year,
                track.format,
                track.bitrate,
                track.sample_rate,
                track.bit_depth,
                track.channels,
                track.cover_path,
                track.file_modified,
                track.file_size,
                added_at,
                track.unreadable,
                track.search_text,
                track.norm_artist,
                track.norm_album,
                track.rg_track_gain,
                track.rg_album_gain,
                track.rg_track_peak,
                track.title_from_tag,
            ],
            |row| {
                Ok((
                    row.get(0)?,
                    row.get(1)?,
                    row.get(2)?,
                    row.get(3)?,
                    row.get(4)?,
                ))
            },
        )
        .map_err(|e| e.to_string())?;
    if title != track.title
        || artist != track.artist
        || album != track.album
        || album_artist != track.album_artist
    {
        let (search, artist, album) = track_search_fields(
            &title,
            artist.as_deref(),
            album.as_deref(),
            album_artist.as_deref(),
        );
        conn.execute(
            "UPDATE tracks SET search_text=?1, norm_artist=?2, norm_album=?3 WHERE id=?4",
            params![search, artist, album, id],
        )
        .map_err(|e| e.to_string())?;
    }
    Ok(())
}

pub(super) fn parse_year_str(raw: &str) -> Option<i64> {
    let trimmed = raw.trim();
    if trimmed.len() < 4 {
        return None;
    }
    let prefix: String = trimmed.chars().take(4).collect();
    if prefix.len() == 4 && prefix.chars().all(|c| c.is_ascii_digit()) {
        prefix
            .parse::<i64>()
            .ok()
            .filter(|&y| (1000..=9999).contains(&y))
    } else {
        None
    }
}

pub(super) fn cache_cover_dedup(
    bytes: &[u8],
    covers: &Path,
    cover_cache: Option<&CoverScanCache>,
) -> Option<String> {
    if bytes.is_empty() || bytes.len() > 20 * 1024 * 1024 {
        return None;
    }
    if covers
        .components()
        .any(|c| matches!(c, Component::ParentDir))
    {
        return None;
    }
    let digest = Sha256::digest(bytes);
    let key = digest
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect::<String>();

    let encode = || {
        let path = covers.join(format!("{key}.jpg"));
        if path.parent() != Some(covers) {
            return None;
        }
        let path_str = path.to_string_lossy().to_string();
        let already_valid = fs::metadata(&path)
            .map(|m| m.is_file() && m.len() > 0)
            .unwrap_or(false);
        if !already_valid {
            static COVER_TMP_SEQ: AtomicU64 = AtomicU64::new(0);
            let mut encoded_ok = false;
            match decode_cover_bounded(bytes) {
                BoundedDecodeResult::Decoded(decoded) => {
                    let resized = decoded.thumbnail(512, 512).to_rgb8();
                    let seq = COVER_TMP_SEQ.fetch_add(1, Ordering::Relaxed);
                    let tmp_path = covers.join(format!("{key}.{seq}.tmp"));
                    if let Ok(mut out_file) = fs::File::create(&tmp_path) {
                        let mut encoder =
                            image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out_file, 80);
                        if encoder.encode_image(&resized).is_ok()
                            && fs::rename(&tmp_path, &path).is_ok()
                        {
                            encoded_ok = true;
                        } else {
                            let _ = fs::remove_file(&tmp_path);
                        }
                    }
                }
                BoundedDecodeResult::RejectedDimensions { .. } => {
                    // Never fall back to storing raw bytes for images exceeding decode limits.
                    return None;
                }
                BoundedDecodeResult::DecodeFailed => {
                    // Fallback: if image crate cannot decode an exotic JPEG variant but bytes
                    // are a valid small JPEG (starts with SOI 0xFF 0xD8 0xFF), write directly.
                    if bytes.len() >= 3
                        && bytes.len() <= 1024 * 1024
                        && bytes[0] == 0xFF
                        && bytes[1] == 0xD8
                        && bytes[2] == 0xFF
                    {
                        let seq = COVER_TMP_SEQ.fetch_add(1, Ordering::Relaxed);
                        let tmp_path = covers.join(format!("{key}.{seq}.tmp"));
                        if fs::write(&tmp_path, bytes).is_ok()
                            && fs::rename(&tmp_path, &path).is_ok()
                        {
                            encoded_ok = true;
                        } else {
                            let _ = fs::remove_file(&tmp_path);
                        }
                    }
                }
            }
            if !encoded_ok {
                return None;
            }
        }
        Some(path_str)
    };

    match cover_cache {
        Some(cache) => cache.resolve_cover(&key, encode),
        None => encode(),
    }
}
