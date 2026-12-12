use crate::frb_generated::StreamSink;
use lofty::{config::ParseOptions, file::TaggedFileExt, probe::Probe, tag::Accessor};
use rusqlite::{Connection, OpenFlags};
use serde::Serialize;
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    fs::{self, File},
    io::{self, ErrorKind, Read, Seek, SeekFrom},
    path::Path,
    sync::{
        atomic::{AtomicBool, AtomicU32, Ordering},
        Arc, Mutex,
    },
    thread,
    time::{Duration, Instant},
};

const PROGRESS_INTERVAL: Duration = Duration::from_millis(200);
const IO_CHUNK: usize = 64 * 1024;

struct Job {
    id: u32,
    cancelled: Arc<AtomicBool>,
    started: bool,
}

static JOB: Mutex<Option<Job>> = Mutex::new(None);
static NEXT_ID: AtomicU32 = AtomicU32::new(1);

#[flutter_rust_bridge::frb(sync)]
pub fn reserve_health_scan() -> Result<u32, String> {
    let mut job = JOB.lock().map_err(|e| e.to_string())?;
    if job.is_some() {
        return Err("A health scan is already running".into());
    }
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    *job = Some(Job {
        id,
        cancelled: Arc::new(AtomicBool::new(false)),
        started: false,
    });
    Ok(id)
}

#[flutter_rust_bridge::frb(sync)]
pub fn cancel_health_scan(id: u32) {
    if let Ok(mut slot) = JOB.lock() {
        if let Some(job) = slot.as_ref().filter(|job| job.id == id) {
            job.cancelled.store(true, Ordering::Relaxed);
            if !job.started {
                *slot = None;
            }
        }
    }
}

struct RunningJob(u32);

impl Drop for RunningJob {
    fn drop(&mut self) {
        if let Ok(mut slot) = JOB.lock() {
            if slot.as_ref().is_some_and(|job| job.id == self.0) {
                *slot = None;
            }
        }
    }
}

pub fn run_health_scan(db_path: String, id: u32, sink: StreamSink<String>) -> Result<(), String> {
    let cancelled = {
        let mut slot = JOB.lock().map_err(|e| e.to_string())?;
        let Some(job) = slot.as_mut().filter(|job| job.id == id && !job.started) else {
            let _ = sink.add(encode_event(&Event::Cancelled)?);
            return Ok(());
        };
        job.started = true;
        Arc::clone(&job.cancelled)
    };
    let running = RunningJob(id);
    let result = thread::Builder::new()
        .name("lirvelo-library-health".into())
        .spawn(move || {
            #[cfg(target_os = "android")]
            // Zero targets only this worker thread on Android/Linux. Failure is best effort.
            unsafe {
                libc::setpriority(libc::PRIO_PROCESS, 0, 10);
            }
            let send = |event: &Event| {
                if encode_event(event)
                    .and_then(|json| sink.add(json).map_err(|e| e.to_string()))
                    .is_err()
                {
                    cancelled.store(true, Ordering::Relaxed);
                }
            };
            let result = scan(
                Path::new(&db_path),
                &cancelled,
                &send,
                read_core_tags,
                hash_file,
            );
            drop(running);
            match result {
                Ok(Some(report)) => send(&Event::Completed { report }),
                Ok(None) => send(&Event::Cancelled),
                Err(error) => {
                    log::warn!("Library health scan failed: {error}");
                    send(&Event::Failed);
                }
            }
        })
        .map_err(|e| e.to_string())?;
    result
        .join()
        .map_err(|_| "Health scan worker failed".into())
}

fn encode_event(event: &Event) -> Result<String, String> {
    serde_json::to_string(event).map_err(|e| e.to_string())
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Debug, Clone, Serialize)]
struct HealthTrack {
    id: i64,
    title: String,
    path: String,
}

struct IndexedTrack {
    track: HealthTrack,
    unavailable: bool,
    cover_path: Option<String>,
    has_gain: bool,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Debug, Serialize)]
struct MetadataIssue {
    track: HealthTrack,
    artwork: bool,
    title: bool,
    artist: bool,
    album: bool,
    replay_gain: bool,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Default, Debug, Serialize)]
struct Report {
    unavailable: Vec<HealthTrack>,
    unreadable: Vec<HealthTrack>,
    duplicates: Vec<Vec<HealthTrack>>,
    missing_metadata: Vec<MetadataIssue>,
}

#[derive(Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
enum Event {
    Progress {
        processed: usize,
        total: usize,
        hashing: bool,
    },
    Completed {
        report: Report,
    },
    Cancelled,
    Failed,
}

struct Progress<'a> {
    send: &'a dyn Fn(&Event),
    last: Option<(Instant, bool)>,
}

impl Progress<'_> {
    fn update(&mut self, processed: usize, total: usize, hashing: bool) {
        if self
            .last
            .is_none_or(|(last, phase)| phase != hashing || last.elapsed() >= PROGRESS_INTERVAL)
        {
            (self.send)(&Event::Progress {
                processed,
                total,
                hashing,
            });
            self.last = Some((Instant::now(), hashing));
        }
    }
}

fn snapshot(db: &Path, cancelled: &AtomicBool) -> rusqlite::Result<Vec<IndexedTrack>> {
    let conn = Connection::open_with_flags(db, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    conn.busy_timeout(Duration::from_millis(200))?;
    let mut statement = conn.prepare(
        "SELECT id,title,path,unavailable,cover_path,
                replaygain_track_gain IS NOT NULL OR replaygain_album_gain IS NOT NULL
         FROM tracks ORDER BY id",
    )?;
    let mut rows = statement.query([])?;
    let mut tracks = Vec::new();
    while !cancelled.load(Ordering::Relaxed) {
        let Some(row) = rows.next()? else { break };
        tracks.push(IndexedTrack {
            track: HealthTrack {
                id: row.get(0)?,
                title: row.get(1)?,
                path: row.get(2)?,
            },
            unavailable: row.get(3)?,
            cover_path: row.get(4)?,
            has_gain: row.get(5)?,
        });
    }
    Ok(tracks)
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Default)]
struct CoreTags {
    title: bool,
    artist: bool,
    album: bool,
}

fn scan(
    db: &Path,
    cancelled: &AtomicBool,
    send: &dyn Fn(&Event),
    read_tags: impl Fn(&Path, &AtomicBool) -> io::Result<CoreTags>,
    hash: impl Fn(&Path, &AtomicBool) -> io::Result<[u8; 32]>,
) -> Result<Option<Report>, String> {
    let tracks = snapshot(db, cancelled).map_err(|e| e.to_string())?;
    let mut progress = Progress { send, last: None };
    let mut report = Report::default();
    let mut sizes: BTreeMap<u64, Vec<HealthTrack>> = BTreeMap::new();
    let mut unreadable = BTreeMap::new();
    let total = tracks.len();
    progress.update(0, total, false);
    for (i, row) in tracks.into_iter().enumerate() {
        if cancelled.load(Ordering::Relaxed) {
            return Ok(None);
        }
        let track = row.track;
        if row.unavailable {
            report.unavailable.push(track);
            progress.update(i + 1, total, false);
            continue;
        }
        let path = Path::new(&track.path);
        match fs::metadata(path) {
            Ok(meta) if meta.is_file() => {
                sizes.entry(meta.len()).or_default().push(track.clone());
                match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    read_tags(path, cancelled)
                })) {
                    Ok(Ok(tags)) => {
                        let issue = MetadataIssue {
                            track,
                            artwork: !row.cover_path.as_deref().is_some_and(|cover| {
                                fs::metadata(cover)
                                    .is_ok_and(|meta| meta.is_file() && meta.len() > 0)
                            }),
                            title: !tags.title,
                            artist: !tags.artist,
                            album: !tags.album,
                            replay_gain: !row.has_gain,
                        };
                        if issue.artwork
                            || issue.title
                            || issue.artist
                            || issue.album
                            || issue.replay_gain
                        {
                            report.missing_metadata.push(issue);
                        }
                    }
                    Ok(Err(error)) if error.kind() == ErrorKind::NotFound => {}
                    _ => {
                        unreadable.insert(track.id, track);
                    }
                }
            }
            Err(error) if error.kind() == ErrorKind::NotFound => {}
            _ => {
                unreadable.insert(track.id, track);
            }
        }
        progress.update(i + 1, total, false);
        thread::sleep(Duration::from_millis(1));
    }

    let hash_total = sizes
        .values()
        .filter(|group| group.len() > 1)
        .map(Vec::len)
        .sum();
    let mut processed = 0;
    if hash_total > 0 {
        progress.update(0, hash_total, true);
    }
    for (size, group) in sizes.into_iter().filter(|(_, group)| group.len() > 1) {
        let mut hashes: BTreeMap<[u8; 32], Vec<HealthTrack>> = BTreeMap::new();
        for track in group {
            if cancelled.load(Ordering::Relaxed) {
                return Ok(None);
            }
            match hash(Path::new(&track.path), cancelled) {
                Ok(digest) => hashes.entry(digest).or_default().push(track),
                Err(error) if error.kind() == ErrorKind::NotFound => {}
                Err(_) => {
                    unreadable.insert(track.id, track);
                }
            }
            processed += 1;
            progress.update(processed, hash_total, true);
            thread::sleep(Duration::from_millis(1));
        }
        for candidates in hashes.into_values().filter(|tracks| tracks.len() > 1) {
            let mut verified: Vec<Vec<HealthTrack>> = Vec::new();
            for candidate in candidates {
                let mut group = None;
                for matches in &mut verified {
                    match same_bytes(&matches[0].path, &candidate.path, size, cancelled) {
                        Ok(true) => {
                            group = Some(matches);
                            break;
                        }
                        Ok(false) => {}
                        Err(_) if cancelled.load(Ordering::Relaxed) => return Ok(None),
                        Err((left, error)) => {
                            let track = if left { &matches[0] } else { &candidate };
                            if error.kind() != ErrorKind::NotFound {
                                unreadable.insert(track.id, track.clone());
                            }
                            if !left {
                                break;
                            }
                        }
                    }
                }
                match group {
                    Some(matches) => matches.push(candidate),
                    None => verified.push(vec![candidate]),
                }
            }
            report
                .duplicates
                .extend(verified.into_iter().filter(|group| group.len() > 1));
        }
    }
    if cancelled.load(Ordering::Relaxed) {
        return Ok(None);
    }
    report.unreadable = unreadable.into_values().collect();
    Ok(Some(report))
}

fn check_cancelled(cancelled: &AtomicBool) -> io::Result<()> {
    if cancelled.load(Ordering::Relaxed) {
        // Read::read_exact retries Interrupted; use a distinct kind for tag parsing.
        return Err(io::Error::other("Health scan cancelled"));
    }
    Ok(())
}

struct ScanReader<'a> {
    file: File,
    cancelled: &'a AtomicBool,
}

impl Read for ScanReader<'_> {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        check_cancelled(self.cancelled)?;
        self.file.read(buffer)
    }
}

impl Seek for ScanReader<'_> {
    fn seek(&mut self, position: SeekFrom) -> io::Result<u64> {
        check_cancelled(self.cancelled)?;
        self.file.seek(position)
    }
}

fn read_core_tags(path: &Path, cancelled: &AtomicBool) -> io::Result<CoreTags> {
    let reader = ScanReader {
        file: File::open(path)?,
        cancelled,
    };
    let tagged = Probe::new(reader)
        .guess_file_type()?
        .options(
            ParseOptions::new()
                .read_properties(false)
                .read_cover_art(false),
        )
        .read()
        .map_err(io::Error::other)?;
    let mut tags = CoreTags::default();
    for tag in tagged.tags() {
        tags.title |= tag.title().is_some_and(|value| !value.trim().is_empty());
        tags.artist |= tag.artist().is_some_and(|value| !value.trim().is_empty());
        tags.album |= tag.album().is_some_and(|value| !value.trim().is_empty());
    }
    Ok(tags)
}

fn hash_file(path: &Path, cancelled: &AtomicBool) -> io::Result<[u8; 32]> {
    let mut file = File::open(path)?;
    let mut sha = Sha256::new();
    let mut buffer = vec![0; IO_CHUNK];
    loop {
        check_cancelled(cancelled)?;
        let count = file.read(&mut buffer)?;
        if count == 0 {
            return Ok(sha.finalize().into());
        }
        sha.update(&buffer[..count]);
        thread::yield_now();
    }
}

fn same_bytes(
    left: &str,
    right: &str,
    size: u64,
    cancelled: &AtomicBool,
) -> Result<bool, (bool, io::Error)> {
    let left_error = |error| (true, error);
    let right_error = |error| (false, error);
    let mut left = File::open(left).map_err(left_error)?;
    let mut right = File::open(right).map_err(right_error)?;
    let mut a = vec![0; IO_CHUNK];
    let mut b = vec![0; IO_CHUNK];
    let mut remaining = size;
    while remaining > 0 {
        if cancelled.load(Ordering::Relaxed) {
            return Err(left_error(ErrorKind::Interrupted.into()));
        }
        let count = remaining.min(IO_CHUNK as u64) as usize;
        left.read_exact(&mut a[..count]).map_err(left_error)?;
        right.read_exact(&mut b[..count]).map_err(right_error)?;
        if a[..count] != b[..count] {
            return Ok(false);
        }
        remaining -= count as u64;
        thread::yield_now();
    }
    Ok(left.read(&mut a[..1]).map_err(left_error)? == 0
        && right.read(&mut b[..1]).map_err(right_error)? == 0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use rusqlite::params;
    use std::{cell::RefCell, path::PathBuf};

    struct Fixture(PathBuf);

    impl Fixture {
        fn new(name: &str) -> Self {
            let dir = std::env::temp_dir().join(format!(
                "lirvelo-health-{}-{name}-{}",
                std::process::id(),
                NEXT_ID.fetch_add(1, Ordering::Relaxed)
            ));
            fs::create_dir(&dir).unwrap();
            let connection = Connection::open(dir.join("library.sqlite")).unwrap();
            connection
                .execute_batch(
                    "CREATE TABLE tracks (
                    id INTEGER PRIMARY KEY, title TEXT, path TEXT, unavailable INTEGER,
                    cover_path TEXT, replaygain_track_gain REAL, replaygain_album_gain REAL
                );",
                )
                .unwrap();
            Self(dir)
        }

        fn db(&self) -> PathBuf {
            self.0.join("library.sqlite")
        }

        fn track(&self, name: &str, data: Option<&[u8]>, unavailable: bool) -> PathBuf {
            let path = self.0.join(name);
            if let Some(bytes) = data {
                fs::write(&path, bytes).unwrap();
            }
            Connection::open(self.db())
                .unwrap()
                .execute(
                    "INSERT INTO tracks(title,path,unavailable) VALUES(?1,?2,?3)",
                    params![name, path.to_str().unwrap(), unavailable],
                )
                .unwrap();
            path
        }
    }

    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn wave(sample: u8, samples: u32) -> Vec<u8> {
        let mut data = b"RIFF".to_vec();
        data.extend((36 + samples).to_le_bytes());
        data.extend(b"WAVEfmt ");
        data.extend(16u32.to_le_bytes());
        // PCM, mono, 8000 Hz, 8-bit.
        data.extend([1, 0, 1, 0, 64, 31, 0, 0, 64, 31, 0, 0, 1, 0, 8, 0]);
        data.extend(b"data");
        data.extend(samples.to_le_bytes());
        data.resize(data.len() + samples as usize, sample);
        data
    }

    #[test]
    fn reports_all_categories_without_changing_database_or_hashing_unique_sizes() {
        let fixture = Fixture::new("categories");
        let one = fixture.track("one.wav", Some(&wave(127, 128)), false);
        let two = fixture.track("two.wav", Some(&wave(127, 128)), false);
        let different = fixture.track("different.wav", Some(&wave(128, 128)), false);
        fixture.track("unique.wav", Some(&wave(127, 256)), false);
        fixture.track("broken.flac", Some(b"broken"), false);
        fixture.track("panic.wav", Some(&wave(127, 512)), false);
        fixture.track("missing.wav", None, true);
        fixture.track("vanished.wav", None, false);

        let before = fs::read(fixture.db()).unwrap();
        let hashed = RefCell::new(Vec::new());
        let report = scan(
            &fixture.db(),
            &AtomicBool::new(false),
            &|_| {},
            |path, cancelled| {
                // A separate connection can acquire an exclusive lock during file I/O.
                Connection::open(fixture.db())
                    .unwrap()
                    .execute_batch("BEGIN EXCLUSIVE; ROLLBACK;")
                    .unwrap();
                assert_ne!(
                    path.file_name().unwrap(),
                    "panic.wav",
                    "simulated parser panic"
                );
                read_core_tags(path, cancelled)
            },
            |path, cancelled| {
                hashed.borrow_mut().push(path.to_path_buf());
                hash_file(path, cancelled)
            },
        )
        .unwrap()
        .unwrap();

        assert_eq!(
            report
                .unavailable
                .iter()
                .map(|t| t.title.as_str())
                .collect::<Vec<_>>(),
            ["missing.wav"]
        );
        assert_eq!(
            report
                .unreadable
                .iter()
                .map(|t| t.title.as_str())
                .collect::<Vec<_>>(),
            ["broken.flac", "panic.wav"]
        );
        assert_eq!(report.duplicates.len(), 1);
        assert_eq!(
            report.duplicates[0]
                .iter()
                .map(|t| t.title.as_str())
                .collect::<Vec<_>>(),
            ["one.wav", "two.wav"]
        );
        assert_eq!(*hashed.borrow(), [one, two, different]);
        assert_eq!(report.missing_metadata.len(), 4);
        assert!(report.missing_metadata.iter().all(|issue| {
            issue.artwork && issue.title && issue.artist && issue.album && issue.replay_gain
        }));
        assert_eq!(fs::read(fixture.db()).unwrap(), before);
    }

    #[test]
    fn verifies_bytes_even_when_hashes_match() {
        let fixture = Fixture::new("collision");
        fixture.track("one.wav", Some(b"1111"), false);
        fixture.track("two.wav", Some(b"2222"), false);
        fixture.track("three.wav", Some(b"2222"), false);
        let report = scan(
            &fixture.db(),
            &AtomicBool::new(false),
            &|_| {},
            |_, _| Ok(CoreTags::default()),
            |_, _| Ok([0; 32]),
        )
        .unwrap()
        .unwrap();
        assert_eq!(report.duplicates.len(), 1);
        assert_eq!(
            report.duplicates[0]
                .iter()
                .map(|t| t.title.as_str())
                .collect::<Vec<_>>(),
            ["two.wav", "three.wav"]
        );
    }

    #[test]
    fn cancellation_mid_scan_stops_before_inspecting_the_next_file() {
        let fixture = Fixture::new("cancel");
        for i in 0..5 {
            fixture.track(&format!("{i}.wav"), Some(b"audio"), false);
        }
        let inspected = std::cell::Cell::new(0);
        let cancelled = AtomicBool::new(false);
        let result = scan(
            &fixture.db(),
            &cancelled,
            &|_| {},
            |_, token| {
                inspected.set(inspected.get() + 1);
                if inspected.get() == 2 {
                    token.store(true, Ordering::Relaxed);
                }
                Ok(CoreTags::default())
            },
            |_, _| panic!("the hash pass must not start"),
        )
        .unwrap();
        assert!(result.is_none());
        assert_eq!(inspected.get(), 2);
    }
}
