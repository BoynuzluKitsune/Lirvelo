use rusqlite::{params, Connection};
use rust_lib_lirvelo::{
    api::{library, lyrics, playlists},
    bench_support,
};
use std::{
    env, fs,
    hint::black_box,
    path::PathBuf,
    time::{Instant, SystemTime, UNIX_EPOCH},
};

struct Fixture(PathBuf);

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn sample<T>(name: &str, samples: usize, mut work: impl FnMut() -> T) {
    sample_batched(name, samples, || (), |_| work());
}

fn sample_batched<I, T>(
    name: &str,
    samples: usize,
    mut setup: impl FnMut() -> I,
    mut work: impl FnMut(I) -> T,
) {
    black_box(work(setup()));
    let mut micros = Vec::with_capacity(samples);
    for _ in 0..samples {
        let input = setup();
        let start = Instant::now();
        let output = black_box(work(input));
        micros.push(start.elapsed().as_micros());
        drop(output);
    }
    micros.sort_unstable();
    println!(
        "{name}: median_us={} samples={samples} range_us={}..{}",
        micros[samples / 2],
        micros[0],
        micros[samples - 1]
    );
}

struct ScanTimingLogger;

impl log::Log for ScanTimingLogger {
    fn enabled(&self, metadata: &log::Metadata<'_>) -> bool {
        metadata.level() == log::Level::Info
    }

    fn log(&self, record: &log::Record<'_>) {
        if self.enabled(record.metadata()) {
            eprintln!("{}", record.args());
        }
    }

    fn flush(&self) {}
}

fn main() {
    if option_env!("LIRVELO_SCAN_TIMING") == Some("1") {
        log::set_logger(&ScanTimingLogger).unwrap();
        log::set_max_level(log::LevelFilter::Info);
    }
    let samples = if env::args().any(|arg| arg == "--quick") {
        3
    } else {
        11
    };
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let root =
        Fixture(env::temp_dir().join(format!("lirvelo-perf-{}-{stamp}", std::process::id())));
    fs::create_dir(&root.0).unwrap();
    for n in [1_000, 10_000, 15_000] {
        let folder = root.0.join(n.to_string());
        fs::create_dir(&folder).unwrap();
        let database = folder.join("fixture.sqlite").to_string_lossy().into_owned();
        let covers = folder.join("covers");
        library::initialize_database(database.clone()).unwrap();
        let mut setup = Connection::open(&database).unwrap();
        let tx = setup.transaction().unwrap();
        let mut paths = Vec::with_capacity(n);
        for index in 0..n {
            let path = folder.join(format!("{index}.flac"));
            fs::write(&path, [0]).unwrap();
            let path = path.to_string_lossy().into_owned();
            let title = format!("İstanbul Işık Şarkısı – Çağrı {}", index / 2);
            let artist = format!("Yağmur Şahin {}", index / 2 % 37);
            let search = library::normalize_for_search(&format!("{title} {artist}"));
            tx.execute(
                "INSERT INTO tracks(path,title,artist,album,duration_ms,file_modified,file_size,added_at,format,search_text)
                 VALUES(?1,?2,?3,'Güneş',180000,1,1,1,'FLAC',?4)",
                params![path, title, artist, search],
            ).unwrap();
            paths.push(library::MediaPath {
                path,
                file_modified: 1,
            });
        }
        if n == 1_000 {
            for id in 1..=100 {
                tx.execute(
                    "INSERT INTO playlists VALUES(?1,?2,0,0)",
                    params![id, format!("Mix {id}")],
                )
                .unwrap();
                for position in 0..10 {
                    tx.execute("INSERT INTO playlist_entries(playlist_id,position,track_id) VALUES(?1,?2,?3)",
                        params![id, position, (id - 1) * 10 + position + 1]).unwrap();
                }
            }
        }
        tx.commit().unwrap();
        drop(setup);
        let tracks = library::search_tracks(database.clone(), String::new(), None).unwrap();
        let entries: Vec<_> = tracks
            .iter()
            .step_by(n / 25)
            .map(|track| (track.title.clone(), track.artist.clone().unwrap()))
            .collect();
        let matches = bench_support::playlist_match_fixture(&entries, tracks.clone());
        let lrc: String = (0..n)
            .map(|i| format!("[{}:{:02}.50]Çağrı\n", i / 60, i % 60))
            .collect();
        assert_eq!(lyrics::parse_lrc(&lrc).len(), n);
        println!("fixture_tracks={n}");
        sample("sort_title", samples, || {
            library::search_tracks(database.clone(), String::new(), None).unwrap()
        });
        sample("substring_search", samples, || {
            library::search_tracks(database.clone(), "Işık Şarkısı – Çağrı 12".into(), None)
                .unwrap()
        });
        sample("normalize_turkish", samples, || {
            for track in &tracks {
                black_box(library::normalize_for_search(black_box(&track.title)));
            }
        });
        sample_batched(
            "deduplicate",
            samples,
            || tracks.clone(),
            library::deduplicate_tracks,
        );
        sample_batched(
            "playlist_match",
            samples,
            || matches.clone(),
            bench_support::match_playlist,
        );
        sample("parse_lrc", samples, || lyrics::parse_lrc(&lrc));
        sample_batched(
            "unchanged_rescan",
            samples,
            || paths.clone(),
            |paths| bench_support::unchanged_rescan(&database, &covers, paths),
        );
        if n == 1_000 {
            println!(
                "playlist_overview_sql_100={:?} (per-playlist, batched)",
                bench_support::playlist_overview_sql_counts(&database)
            );
            sample("playlist_summary_100", samples, || {
                playlists::list_playlist_summaries(database.clone(), vec![]).unwrap()
            });
        }
        bench_support::release_fixture(&database);
    }
}
