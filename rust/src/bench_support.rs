//! Opt-in access to production algorithms for synthetic host benchmarks.
use crate::api::{
    library::{self, MediaPath, Track},
    playlist_import::{matcher, parsers},
    playlists,
};
use rusqlite::trace::{TraceEvent, TraceEventCodes};
use std::{
    path::Path,
    sync::{
        atomic::{AtomicUsize, Ordering},
        Arc,
    },
};

pub fn unchanged_rescan(database: &str, covers: &Path, paths: Vec<MediaPath>) -> u32 {
    library::benchmark_rescan(&library::get_connection(database).unwrap(), covers, paths)
}

pub fn release_fixture(database: &str) {
    library::release_benchmark_fixture(database);
}

#[derive(Clone)]
pub struct PlaylistMatchFixture {
    entries: Vec<parsers::ImportedTrackEntry>,
    tracks: Vec<matcher::LocalTrackRow>,
}

pub fn playlist_match_fixture(
    entries: &[(String, String)],
    tracks: Vec<Track>,
) -> PlaylistMatchFixture {
    let entries: Vec<_> = entries
        .iter()
        .map(|(title, artist)| parsers::ImportedTrackEntry {
            title: title.clone(),
            artist: artist.clone(),
            album: None,
            duration_ms: None,
            source_path: None,
        })
        .collect();
    let tracks = tracks
        .into_iter()
        .map(|track| matcher::LocalTrackRow {
            id: track.id,
            path: track.path,
            title: track.title,
            artist: track.artist.unwrap_or_default(),
            album: track.album,
            duration_ms: track.duration_ms,
        })
        .collect();
    PlaylistMatchFixture { entries, tracks }
}

pub fn match_playlist(fixture: PlaylistMatchFixture) -> usize {
    matcher::match_entries_against_library(&fixture.entries, fixture.tracks)
        .into_iter()
        .filter(|result| result.status == matcher::MatchStatus::Matched)
        .count()
}

/// Count SQLite statement executions on the fixture's single pooled connection.
pub fn playlist_overview_sql_counts(database: &str) -> (usize, usize) {
    let count = Arc::new(AtomicUsize::new(0));
    let traced = Arc::clone(&count);
    let mut conn = library::get_connection(database).unwrap();
    conn.trace_v2(
        TraceEventCodes::SQLITE_TRACE_STMT,
        Some(move |_: TraceEvent<'_>| {
            traced.fetch_add(1, Ordering::Relaxed);
        }),
    )
    .unwrap();
    drop(conn);

    let list = playlists::list_playlists(database.to_owned()).unwrap();
    library::list_favorite_tracks(database.to_owned()).unwrap();
    for playlist in list {
        playlists::get_playlist_tracks(database.to_owned(), playlist.id).unwrap();
    }
    let per_playlist = count.swap(0, Ordering::Relaxed);
    playlists::list_playlist_summaries(database.to_owned(), vec![]).unwrap();
    library::list_favorite_tracks(database.to_owned()).unwrap();
    let batched = count.load(Ordering::Relaxed);
    library::get_connection(database)
        .unwrap()
        .trace_v2(TraceEventCodes::empty(), None::<fn(TraceEvent<'_>)>)
        .unwrap();
    (per_playlist, batched)
}
