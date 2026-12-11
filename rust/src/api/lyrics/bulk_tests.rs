use super::bulk::{run, Outcome};
use super::cache::cancel_bulk_lyrics_download;
use crate::api::library::{get_connection, Track};
use crate::api::lyrics::normalize::ScoredCandidate;
use rusqlite::params;
use std::sync::atomic::AtomicUsize;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

static REQUESTS: AtomicUsize = AtomicUsize::new(0);
static ACTIVE: AtomicUsize = AtomicUsize::new(0);
static PEAK: AtomicUsize = AtomicUsize::new(0);
pub(super) static TEST_BULK_LOCK: Mutex<()> = Mutex::new(());

fn fetch(track: &Track) -> Outcome {
    let active = ACTIVE.fetch_add(1, Ordering::Relaxed) + 1;
    REQUESTS.fetch_add(1, Ordering::Relaxed);
    PEAK.fetch_max(active, Ordering::Relaxed);
    std::thread::sleep(Duration::from_millis(20));
    ACTIVE.fetch_sub(1, Ordering::Relaxed);
    Outcome::Found(ScoredCandidate {
        source: "mock".to_owned(),
        title: track.title.clone(),
        artist: "Fixture Artist".to_owned(),
        duration_secs: Some(180),
        synced_lrc: Some("[00:10.00]Fixture lyrics\n[00:20.00]Second line".to_owned()),
        plain_lyrics: None,
        is_synced: true,
        is_instrumental: false,
        score: 100.0,
    })
}

fn fixture(size: i64, label: &str) -> String {
    let db = std::env::temp_dir()
        .join(format!(
            "lirvelo-bulk-{}-{size}-{label}.sqlite3",
            std::process::id()
        ))
        .to_string_lossy()
        .into_owned();
    crate::api::library::initialize_database(db.clone()).unwrap();
    let mut conn = get_connection(&db).unwrap();
    let tx = conn.transaction().unwrap();
    for id in 1..=size {
        tx.execute(
            "INSERT INTO tracks(id,path,title,artist,duration_ms,file_modified,added_at)
             VALUES(?1,?2,?3,'Fixture Artist',180000,1,1)",
            params![id, format!("/fixture/{id}.flac"), format!("Track {id}")],
        )
        .unwrap();
        if id % 4 == 0 {
            tx.execute(
                "INSERT INTO lyrics(track_id,source,synced_lrc,status,fetched_at,last_attempt_at,last_checked_at)
                 VALUES(?1,'cached','[00:10]Cached lyric','found',1,1,1)",
                [id],
            )
            .unwrap();
        }
    }
    tx.commit().unwrap();
    db
}

#[test]
#[ignore = "opt-in wall-clock benchmark; run alone with --ignored --nocapture"]
fn bulk_fixture_benchmark() {
    let _guard = TEST_BULK_LOCK.lock().unwrap();
    for size in [100, 1000] {
        REQUESTS.store(0, Ordering::Relaxed);
        PEAK.store(0, Ordering::Relaxed);
        let db = fixture(size, "complete");
        let events = AtomicUsize::new(0);
        let start = Instant::now();
        let writes = run(
            &db,
            || true,
            fetch,
            |_| {
                events.fetch_add(1, Ordering::Relaxed);
            },
        )
        .unwrap();
        let elapsed = start.elapsed();
        let requests = REQUESTS.load(Ordering::Relaxed);
        let db = fixture(size, "cancel");
        let cancelled = Mutex::new(None);
        run(
            &db,
            || true,
            fetch,
            |progress| {
                if !progress.counts.finished && progress.counts.processed > 0 {
                    let mut cancelled = cancelled.lock().unwrap();
                    if cancelled.is_none() {
                        *cancelled = Some(Instant::now());
                        cancel_bulk_lyrics_download();
                    }
                }
            },
        )
        .unwrap();
        let cancel_ms = cancelled
            .into_inner()
            .unwrap()
            .unwrap()
            .elapsed()
            .as_secs_f64()
            * 1000.0;
        println!(
            "bulk fixture={size} seconds={:.3} tracks/s={:.2} requests={requests} tx={writes} events={} peak={} cancel_ms={cancel_ms:.2}",
            elapsed.as_secs_f64(), size as f64 / elapsed.as_secs_f64(),
            events.load(Ordering::Relaxed), PEAK.load(Ordering::Relaxed),
        );
    }
}

#[test]
fn bulk_guards_cache_consent_and_transactions() {
    let _guard = TEST_BULK_LOCK.lock().unwrap();
    let db = fixture(40, "guards");
    let requests = AtomicUsize::new(0);
    let count = || requests.load(Ordering::SeqCst);
    let terminal = std::cell::Cell::new(None);
    let collect = |p: &super::bulk::Progress| {
        if p.counts.finished {
            terminal.set(Some((
                p.counts.total,
                p.counts.processed,
                p.failed,
                p.skipped,
                p.cancelled,
            )));
        }
    };
    let mocked = |track: &Track| {
        requests.fetch_add(1, Ordering::SeqCst);
        fetch(track)
    };
    assert_eq!(run(&db, || false, mocked, collect).unwrap(), 0);
    assert_eq!(count(), 0);
    assert_eq!(terminal.get(), Some((0, 0, 0, 0, true)));

    let consent = AtomicBool::new(true);
    assert_eq!(
        run(
            &db,
            || consent.load(Ordering::SeqCst),
            |_| {
                if consent.swap(false, Ordering::SeqCst) {
                    requests.fetch_add(1, Ordering::SeqCst);
                }
                Outcome::Miss
            },
            collect
        )
        .unwrap(),
        0,
    );
    assert_eq!(count(), 1);
    assert_eq!(terminal.get(), Some((30, 0, 0, 0, true)));
    requests.store(0, Ordering::SeqCst);
    PEAK.store(0, Ordering::SeqCst);

    let c = get_connection(&db).unwrap();
    c.execute(
        "UPDATE tracks SET title='Ocean Window' WHERE id IN (1,2)",
        [],
    )
    .unwrap();
    drop(c);
    let first_event = std::cell::Cell::new(true);
    assert_eq!(
        run(&db, || true, |track| {
            if track.id == 3 {
                requests.fetch_add(1, Ordering::SeqCst);
                return Outcome::Failed;
            }
                if track.id == 1 {
                let conn = get_connection(&db).unwrap();
                conn.execute_batch(
                    "INSERT INTO lyrics(track_id,source,plain,status,fetched_at,last_attempt_at,last_checked_at)
                       VALUES(1,'manual','Preserved manual lyric','found',1,1,1);
                     INSERT INTO lyrics(track_id,source,synced_lrc,status,fetched_at,last_attempt_at,last_checked_at)
                       VALUES(2,'custom','[00:10]Preserved synced lyric','found',1,1,1);"
                ).unwrap();
            }
                if track.id == 5 {
                    get_connection(&db).unwrap().execute(
                        "UPDATE tracks SET path='/fixture/replaced.flac' WHERE id=5", [],
                    ).unwrap();
                }
            mocked(track)
        }, |p| {
            if first_event.replace(false) {
                assert!(run(&db, || true, |_| panic!("duplicate issued request"), |_| {}).is_err());
            }
            collect(p);
        }).unwrap(),
        2,
    );
    assert_eq!(terminal.get(), Some((30, 30, 1, 3, false)));
    assert_eq!(count(), 29);
    assert!((2..=4).contains(&PEAK.load(Ordering::SeqCst)));
    let conn = get_connection(&db).unwrap();
    let protected: i64 = conn
        .query_row(
            "SELECT count(*) FROM lyrics WHERE
           (track_id=1 AND plain='Preserved manual lyric') OR
           (track_id=2 AND synced_lrc='[00:10]Preserved synced lyric')",
            [],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(protected, 2);
    let transient: i64 = conn
        .query_row(
            "SELECT count(*) FROM lyrics WHERE track_id IN (3,5)",
            [],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(transient, 0);
    conn.execute(
        "INSERT INTO lyrics(track_id,source,status,fetched_at,last_attempt_at,last_checked_at)
         VALUES(3,'cascade','not_found',?1,?1,?1),
               (5,'cascade','not_found',?1,?1,?1)",
        [super::cache::now_ts()],
    )
    .unwrap();
    drop(conn);
    assert_eq!(
        run(&db, || true, |_| panic!("cache issued request"), collect).unwrap(),
        0
    );
    assert_eq!(terminal.get(), Some((0, 0, 0, 0, false)));
}
