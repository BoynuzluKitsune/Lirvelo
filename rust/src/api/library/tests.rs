use super::*;

#[test]
fn metadata_rescan_prefers_primary_tags_and_keeps_saved_edits() {
    use lofty::file::{FileType, TaggedFile};
    use lofty::properties::FileProperties;
    use lofty::tag::{Tag, TagType};

    let dir = std::env::temp_dir().join(format!("lirvelo-metadata-rescan-{}", std::process::id()));
    fs::create_dir_all(&dir).unwrap();
    let db = dir.join("library.sqlite").to_string_lossy().into_owned();
    let media = dir.join("filename fallback.mp3");
    let conn = get_connection(&db).unwrap();

    let mut primary = Tag::new(TagType::Id3v2);
    primary.set_title("Authoritative title".into());
    let mut secondary = Tag::new(TagType::Id3v1);
    secondary.set_title("Secondary title".into());
    secondary.set_artist("Secondary artist".into());
    let tagged = TaggedFile::new(
        FileType::Mpeg,
        FileProperties::default(),
        vec![secondary, primary],
    );
    let parsed = build_parsed_track(&media, 1, 100, &dir, None, Some(tagged));
    assert_eq!(parsed.title, "Authoritative title");
    assert_eq!(parsed.artist.as_deref(), Some("Secondary artist"));

    let upsert = |track: &ParsedTrack| {
        let tx = conn.unchecked_transaction().unwrap();
        upsert_parsed_track(&tx, &mut tx.prepare(UPSERT_TRACK_SQL).unwrap(), track, 1).unwrap();
        tx.commit().unwrap();
    };
    let read = || {
        conn.query_row(
            "SELECT id, title, artist, album, year, search_text FROM tracks",
            [],
            |row| {
                Ok((
                    row.get::<_, i64>(0)?,
                    row.get::<_, String>(1)?,
                    row.get::<_, Option<String>>(2)?,
                    row.get::<_, Option<String>>(3)?,
                    row.get::<_, Option<i64>>(4)?,
                    row.get::<_, String>(5)?,
                ))
            },
        )
        .unwrap()
    };
    upsert(&parsed);
    let mut fallback = build_parsed_track(&media, 2, 100, &dir, None, None);
    upsert(&fallback);
    assert_eq!(read().1, "Authoritative title");
    assert!(read().5.contains("authoritative title secondary artist"));
    assert!(!read().5.contains("filename fallback"));
    let id = read().0;

    crate::api::metadata::apply_track_metadata(
        db,
        dir.to_string_lossy().into_owned(),
        id,
        "Edited title".into(),
        "Edited artist".into(),
        None,
        None,
        None,
    )
    .unwrap();
    fallback.file_modified = 3;
    upsert(&fallback);
    let mut incoming = parsed;
    incoming.album = Some("Album in the file".into());
    incoming.year = Some(2023);
    upsert(&incoming);
    let (saved_id, title, artist, album, year, search) = read();
    assert_eq!(saved_id, id);
    assert_eq!(title, "Edited title");
    assert_eq!(artist.as_deref(), Some("Edited artist"));
    assert_eq!((album, year), (None, None));
    assert!(search.contains("edited title edited artist"));
    assert!(!search.contains("authoritative title"));
    let _ = fs::remove_dir_all(dir);
}

#[test]
fn schema_v12_preserves_duplicate_tracks_and_same_named_playlists() {
    let conn = Connection::open_in_memory().unwrap();
    conn.execute_batch("PRAGMA foreign_keys = ON").unwrap();
    migrate(&conn).unwrap();
    conn.execute_batch(
        "DROP TABLE playlist_entries;
         CREATE TABLE playlist_entries (
             playlist_id INTEGER REFERENCES playlists(id) ON DELETE CASCADE,
             position INTEGER NOT NULL,
             track_id INTEGER REFERENCES tracks(id) ON DELETE CASCADE,
             PRIMARY KEY (playlist_id, position)
         );
         INSERT INTO tracks(id,path,title,file_modified,added_at)
             VALUES(1,'/a.flac','A',0,0),(2,'/b.flac','B',0,0);
         INSERT INTO playlists VALUES(5,'Mix',0,0),(6,'Mix',0,0);
         INSERT INTO playlist_entries VALUES(5,9,1),(5,2,1),(5,6,2),(6,4,2);
         PRAGMA user_version = 11;",
    )
    .unwrap();

    migrate(&conn).unwrap();
    let entries = || {
        conn.prepare("SELECT entry_id,playlist_id,position,track_id FROM playlist_entries ORDER BY playlist_id,position")
            .unwrap().query_map([], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?, r.get::<_, i64>(2)?, r.get::<_, i64>(3)?)))
            .unwrap().collect::<Result<Vec<_>, _>>().unwrap()
    };
    let saved = entries();
    assert_eq!(
        saved,
        [(1, 5, 2, 1), (2, 5, 6, 2), (3, 5, 9, 1), (4, 6, 4, 2)]
    );
    assert_eq!(
        conn.query_row("SELECT COUNT(*) FROM playlists WHERE name='Mix'", [], |r| r
            .get::<_, i64>(0))
            .unwrap(),
        2
    );
    migrate(&conn).unwrap();
    assert_eq!(entries(), saved);
    conn.execute("DELETE FROM playlists WHERE id=6", [])
        .unwrap();
    assert_eq!(entries().len(), 3);
}

fn scan_volume(root: &Path, completed: bool) -> ScanVolume {
    ScanVolume {
        scope: root.to_string_lossy().into_owned(),
        completed,
    }
}

fn scan_item(path: &Path) -> MediaPath {
    MediaPath {
        path: path.to_string_lossy().into_owned(),
        file_modified: 1,
    }
}

#[test]
fn incomplete_scan_and_permission_failure_preserve_links_until_track_reappears() {
    let root = std::env::temp_dir().join(format!("lirvelo-partial-scan-{}", std::process::id()));
    let covers = root.join("covers");
    fs::create_dir_all(&covers).unwrap();
    let missing = root.join("linked.flac");
    let seen = root.join("seen.flac");
    fs::write(&seen, b"audio fixture").unwrap();
    let conn = Connection::open_in_memory().unwrap();
    conn.execute_batch("PRAGMA foreign_keys = ON").unwrap();
    migrate(&conn).unwrap();
    conn.execute(
        "INSERT INTO tracks(id,path,title,file_modified,added_at,search_text) VALUES(41,?1,'Linked',1,9,'linked')",
        [&scan_item(&missing).path],
    )
    .unwrap();
    conn.execute_batch(
        "INSERT INTO playlists VALUES(1,'Roadtrip',1,1);
         INSERT INTO playlist_entries(playlist_id,position,track_id) VALUES(1,0,41);
         INSERT INTO favorites VALUES(41,4);
         INSERT INTO lyrics(track_id,source,plain,status,fetched_at,last_attempt_at)
             VALUES(41,'manual','custom text','found',10,10);
         INSERT INTO play_stats VALUES(41,7,16);",
    )
    .unwrap();
    let linked_data =
        || {
            conn.query_row(
            "SELECT t.id,t.unavailable,pe.position,f.added_at,l.plain,p.play_count,p.last_played
             FROM tracks t JOIN playlist_entries pe ON pe.track_id=t.id
             JOIN favorites f ON f.track_id=t.id JOIN lyrics l ON l.track_id=t.id
             JOIN play_stats p ON p.track_id=t.id WHERE t.path=?1",
            [&scan_item(&missing).path],
            |r| Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?, r.get::<_, i64>(2)?,
                r.get::<_, i64>(3)?, r.get::<_, String>(4)?, r.get::<_, i64>(5)?,
                r.get::<_, i64>(6)?)),
        ).unwrap()
        };

    index_file(&conn, &seen, 1, &covers).unwrap();
    run_incremental_scan(
        &conn,
        &covers,
        vec![scan_item(&seen)],
        &[scan_volume(&root, false)],
        |_| Ok(()),
    )
    .unwrap();
    assert_eq!(linked_data(), (41, 1, 0, 4, "custom text".into(), 7, 16));
    assert_eq!(
        conn.query_row("SELECT COUNT(*) FROM tracks", [], |r| r.get::<_, i64>(0))
            .unwrap(),
        2
    );
    assert!(conn
        .prepare(&search_tracks_sql(None))
        .unwrap()
        .query_map(["Linked", "%linked%"], map_track)
        .unwrap()
        .next()
        .is_none());

    // The provider listed the file, but metadata access failed. A later
    // NotFound result must not override the observed permission error.
    conn.execute("UPDATE tracks SET unavailable=0 WHERE id=41", [])
        .unwrap();
    let probe_calls = std::cell::Cell::new(0);
    run_scan(
        &conn,
        &covers,
        vec![scan_item(&seen), scan_item(&missing)],
        &[scan_volume(&root, true)],
        |_| Ok(()),
        parse_audio_metadata,
        |path| {
            if path == missing {
                let call = probe_calls.get();
                probe_calls.set(call + 1);
                return Err(if call == 0 {
                    ErrorKind::PermissionDenied
                } else {
                    ErrorKind::NotFound
                }
                .into());
            }
            fs::metadata(path)
        },
    )
    .unwrap();
    assert_eq!(probe_calls.get(), 1);
    assert_eq!(linked_data(), (41, 1, 0, 4, "custom text".into(), 7, 16));

    fs::write(&missing, b"returning fixture").unwrap();
    run_incremental_scan(
        &conn,
        &covers,
        vec![scan_item(&seen), scan_item(&missing)],
        &[scan_volume(&root, true)],
        |_| Ok(()),
    )
    .unwrap();
    assert_eq!(linked_data(), (41, 0, 0, 4, "custom text".into(), 7, 16));
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn tag_parser_panic_marks_existing_track_unavailable_and_skips_new_track() {
    let root = std::env::temp_dir().join(format!("lirvelo-panic-scan-{}", std::process::id()));
    let covers = root.join("covers");
    fs::create_dir_all(&covers).unwrap();
    let existing = root.join("existing.flac");
    let new = root.join("new.flac");
    let normal = root.join("normal.flac");
    for file in [&existing, &new, &normal] {
        fs::write(file, b"audio fixture").unwrap();
    }
    let conn = Connection::open_in_memory().unwrap();
    migrate(&conn).unwrap();
    conn.execute(
        "INSERT INTO tracks(id,path,title,file_modified,added_at) VALUES(42,?1,'Saved title',0,9)",
        [&scan_item(&existing).path],
    )
    .unwrap();
    let stats = run_scan(
        &conn,
        &covers,
        vec![scan_item(&existing), scan_item(&new), scan_item(&normal)],
        &[scan_volume(&root, true)],
        |_| Ok(()),
        |path, modified, size, covers, cache| {
            if path != normal {
                panic!("simulated tag parser panic");
            }
            parse_audio_metadata(path, modified, size, covers, cache)
        },
        |path| fs::metadata(path),
    )
    .unwrap();

    assert_eq!(stats.indexed, 1);
    assert_eq!(
        conn.query_row(
            "SELECT title, unavailable FROM tracks WHERE id=42",
            [],
            |r| { Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)) }
        )
        .unwrap(),
        ("Saved title".into(), 1)
    );
    assert!(!conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM tracks WHERE path=?1)",
            [&scan_item(&new).path],
            |r| r.get::<_, bool>(0)
        )
        .unwrap());
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn schema_v10_adds_availability_and_repairs_early_v11() {
    let conn = Connection::open_in_memory().unwrap();
    migrate(&conn).unwrap();
    conn.execute("INSERT INTO tracks(id,path,title,file_modified,added_at) VALUES(17,'/track.flac','Track',1,1)", []).unwrap();
    for old_version in [10, 11] {
        conn.execute_batch("ALTER TABLE tracks DROP COLUMN unavailable;")
            .unwrap();
        conn.pragma_update(None, "user_version", old_version)
            .unwrap();
        migrate(&conn).unwrap();
        assert_eq!(
            conn.pragma_query_value(None, "user_version", |r| r.get::<_, i32>(0))
                .unwrap(),
            SCHEMA_VERSION
        );
        assert_eq!(
            conn.query_row("SELECT id,unavailable FROM tracks", [], |r| {
                Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?))
            })
            .unwrap(),
            (17, 0)
        );
    }
    conn.execute("UPDATE tracks SET unavailable=1", []).unwrap();
    migrate(&conn).unwrap();
    assert_eq!(
        conn.query_row("SELECT unavailable FROM tracks", [], |r| r.get::<_, i64>(0))
            .unwrap(),
        1
    );
}

#[test]
fn opus_q78_matches_replaygain_reference() {
    assert_eq!(parse_opus_r128("-3200"), parse_replaygain("-7.50 dB"));
    assert_eq!(parse_opus_r128("-3200"), Some(-7.5));
    assert_eq!(parse_opus_r128("+256"), Some(6.0));
    assert_eq!(parse_opus_r128("32768"), None);
    assert_eq!(parse_opus_r128("-12.50 dB"), None);
}

#[test]
fn library_sort_indexes_follow_turkish_alphabet() {
    let dir = std::env::temp_dir().join(format!("lirvelo-sort-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let db = dir.join("library.sqlite");
    let path = db.to_string_lossy().into_owned();
    let conn = get_connection(&path).unwrap();
    let alphabetical = [
        "Cz",
        "\u{c7}aa",
        "D",
        "Gz",
        "\u{11e}aa",
        "H",
        "I\u{15f}\u{131}k",
        "\u{130}stanbul",
        "J",
        "Oz",
        "\u{d6}aa",
        "P",
        "Sz",
        "\u{15e}aa",
        "T",
        "Uz",
        "\u{dc}aa",
        "V",
    ];
    for (index, title) in alphabetical.iter().rev().enumerate() {
        let index = index as i64;
        conn.execute(
            "INSERT INTO tracks(path,title,artist,album,file_modified,added_at,duration_ms,year)
             VALUES (?1,?1,?1,?1,0,?2,?2,?2)",
            params![title, index],
        )
        .unwrap();
    }
    let names = |sort: &str| {
        search_tracks(path.clone(), "".into(), Some(sort.into()))
            .unwrap()
            .into_iter()
            .map(|track| track.title)
            .collect::<Vec<_>>()
    };
    assert_eq!(names("nameAsc"), alphabetical);
    assert_eq!(names("artist"), alphabetical);
    assert_eq!(names("added"), alphabetical);
    let descending = alphabetical.into_iter().rev().collect::<Vec<_>>();
    assert_eq!(names("nameDesc"), descending);
    assert_eq!(names("duration"), descending);
    assert_eq!(
        list_albums(path.clone(), "".into(), None).unwrap(),
        alphabetical
    );
    assert_eq!(
        list_artists(path.clone(), "".into(), None).unwrap(),
        alphabetical
    );
    assert_eq!(
        list_albums(path.clone(), "".into(), Some("nameDesc".into())).unwrap(),
        descending
    );
    assert_eq!(
        list_artists(path.clone(), "".into(), Some("nameDesc".into())).unwrap(),
        descending
    );
    for (sort, index) in [
        ("nameAsc", "tracks_sort_title"),
        ("nameDesc", "tracks_sort_title"),
        ("artist", "tracks_sort_artist"),
        ("added", "tracks_sort_added"),
        ("duration", "tracks_sort_duration"),
    ] {
        let sql = format!("EXPLAIN QUERY PLAN {}", search_tracks_sql(Some(sort)));
        let mut statement = conn.prepare(&sql).unwrap();
        let plan = statement
            .query_map(["", "%%"], |row| row.get::<_, String>(3))
            .unwrap()
            .collect::<Result<Vec<_>, _>>()
            .unwrap();
        assert!(plan.iter().any(|step| step.contains(index)), "{plan:?}");
        assert!(
            plan.iter().all(|step| !step.contains("TEMP B-TREE")),
            "{plan:?}"
        );
    }

    conn.execute(
        "INSERT INTO tracks(path,title,artist,album,album_artist,file_modified,added_at,year)
         VALUES ('new','New','V','V','A',0,0,2026),
                ('other','Other','V','New album','B',0,0,2025)",
        [],
    )
    .unwrap();
    for sort in ["artist", "year", "trackCount"] {
        assert_eq!(
            list_albums(path.clone(), "".into(), Some(sort.into())).unwrap()[0],
            "V"
        );
    }
    for sort in ["trackCount", "albumCount"] {
        assert_eq!(
            list_artists(path.clone(), "".into(), Some(sort.into())).unwrap()[0],
            "V"
        );
    }
    let busy: i64 = conn
        .pragma_query_value(None, "busy_timeout", |row| row.get(0))
        .unwrap();
    assert_eq!(busy, 5000);
    drop(conn);
    get_pool().lock().unwrap().remove(&path);
    get_migrated().lock().unwrap().remove(&path);
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn migrations_create_schema_and_version() {
    let c = Connection::open_in_memory().unwrap();
    migrate(&c).unwrap();
    let v: i32 = c
        .pragma_query_value(None, "user_version", |r| r.get(0))
        .unwrap();
    assert_eq!(v, SCHEMA_VERSION);
    let cols: Vec<String> = c
        .prepare("PRAGMA table_info(tracks)")
        .unwrap()
        .query_map([], |r| r.get(1))
        .unwrap()
        .map(Result::unwrap)
        .collect();
    for required in [
        "path",
        "album_artist",
        "file_modified",
        "added_at",
        "unreadable",
        "search_text",
        "norm_artist",
        "norm_album",
    ] {
        assert!(
            cols.iter().any(|c| c == required),
            "Missing column {required}"
        );
    }

    let tables: Vec<String> = c
        .prepare("SELECT name FROM sqlite_master WHERE type='table'")
        .unwrap()
        .query_map([], |r| r.get(0))
        .unwrap()
        .map(Result::unwrap)
        .collect();
    assert!(tables.contains(&"playback_state".to_string()));
}

#[test]
fn corrupt_audio_fixture_is_kept_with_filename_metadata_and_hidden_from_search() {
    let root = std::env::temp_dir().join(format!("lirvelo-corrupt-{}", now()));
    std::fs::create_dir_all(&root).unwrap();
    let audio = root.join("Artist - broken.flac");
    std::fs::write(&audio, b"not a flac file").unwrap();
    let c = Connection::open_in_memory().unwrap();
    migrate(&c).unwrap();
    assert!(index_file(&c, &audio, 123, &root).unwrap());
    let (title, artist, modified, unreadable): (String, Option<String>, i64, i64) = c
        .query_row(
            "SELECT title, artist, file_modified, unreadable FROM tracks",
            [],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )
        .unwrap();
    assert_eq!(title, "Artist - broken");
    assert_eq!(artist, None);
    assert_eq!(modified, 123);
    assert_eq!(unreadable, 1);

    // Verify unreadable track is hidden from search
    let mut stmt = c
        .prepare(&format!("{TRACK_SELECT} WHERE t.unreadable = 0"))
        .unwrap();
    let tracks: Vec<Track> = stmt
        .query_map([], map_track)
        .unwrap()
        .map(Result::unwrap)
        .collect();
    assert_eq!(tracks.len(), 0);

    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn v1_to_v2_migration_on_populated_db() {
    let c = Connection::open_in_memory().unwrap();
    // Create schema v1 manually
    c.execute_batch(
        "CREATE TABLE tracks (
            id INTEGER PRIMARY KEY,
            path TEXT NOT NULL UNIQUE,
            title TEXT NOT NULL,
            artist TEXT,
            album TEXT,
            album_artist TEXT,
            duration_ms INTEGER,
            track_no INTEGER,
            year INTEGER,
            format TEXT,
            bitrate INTEGER,
            sample_rate INTEGER,
            bit_depth INTEGER,
            channels INTEGER,
            cover_path TEXT,
            file_modified INTEGER NOT NULL,
            added_at INTEGER NOT NULL
        );
        CREATE TABLE favorites (track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE, added_at INTEGER NOT NULL);
        CREATE TABLE play_stats (track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE, play_count INTEGER NOT NULL DEFAULT 0, last_played INTEGER);
        PRAGMA user_version = 1;",
    )
    .unwrap();

    // Insert valid track
    c.execute(
        "INSERT INTO tracks (id, path, title, artist, album, duration_ms, file_modified, added_at)
         VALUES (1, '/music/cagri.flac', 'Çağrı', 'Sanatçı', 'Albüm', 240000, 1000, 1000);",
        [],
    )
    .unwrap();

    // Insert corrupt track (duration_ms is NULL)
    c.execute(
        "INSERT INTO tracks (id, path, title, artist, album, duration_ms, file_modified, added_at)
         VALUES (2, '/music/corrupt.wav', 'CorruptBackup', NULL, NULL, NULL, 1000, 1000);",
        [],
    )
    .unwrap();

    // Run migration
    migrate(&c).unwrap();

    let v: i32 = c
        .pragma_query_value(None, "user_version", |r| r.get(0))
        .unwrap();
    assert_eq!(v, SCHEMA_VERSION);

    // Check valid track
    let (unreadable_valid, search_text_valid): (i64, String) = c
        .query_row(
            "SELECT unreadable, search_text FROM tracks WHERE id = 1",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    assert_eq!(unreadable_valid, 0);
    assert!(search_text_valid.contains("cagri"));
    assert!(search_text_valid.contains("sanatci"));

    // Check corrupt track
    let unreadable_corrupt: i64 = c
        .query_row("SELECT unreadable FROM tracks WHERE id = 2", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(unreadable_corrupt, 1);

    // Verify search queries against migrated DB
    let pat = format!("%{}%", normalize_for_search("ÇAĞRI"));
    let mut stmt = c
        .prepare(&format!(
            "{TRACK_SELECT} WHERE t.unreadable = 0 AND (?1 = '' OR t.search_text LIKE ?2)"
        ))
        .unwrap();
    let hits: Vec<Track> = stmt
        .query_map(params!["ÇAĞRI", pat], map_track)
        .unwrap()
        .map(Result::unwrap)
        .collect();
    assert_eq!(hits.len(), 1);
    assert_eq!(hits[0].title, "Çağrı");

    // Empty search returns only valid track (corrupt is hidden)
    let all_hits: Vec<Track> = stmt
        .query_map(params!["", "%"], map_track)
        .unwrap()
        .map(Result::unwrap)
        .collect();
    assert_eq!(all_hits.len(), 1);
}

#[test]
fn search_unicode_normalization_cases() {
    // Turkish: çağrı vs ÇAĞRI
    assert_eq!(normalize_for_search("çağrı"), normalize_for_search("ÇAĞRI"));
    assert_eq!(normalize_for_search("çağrı"), "cagri");

    // Turkish: İstanbul vs istanbul vs İSTANBUL
    assert_eq!(
        normalize_for_search("İstanbul"),
        normalize_for_search("istanbul")
    );
    assert_eq!(
        normalize_for_search("İSTANBUL"),
        normalize_for_search("istanbul")
    );
    assert_eq!(normalize_for_search("İstanbul"), "istanbul");

    // Cyrillic: Привет vs привет vs ПРИВЕТ
    assert_eq!(
        normalize_for_search("Привет"),
        normalize_for_search("привет")
    );
    assert_eq!(
        normalize_for_search("ПРИВЕТ"),
        normalize_for_search("привет")
    );
    assert_eq!(normalize_for_search("Привет"), "привет");

    // Japanese: Kanji and Katakana preserved
    assert_eq!(normalize_for_search("3分29秒"), "3分29秒");
    assert_eq!(normalize_for_search("ヒトリエ"), "ヒトリエ");
    assert_eq!(normalize_for_search("夜に駆ける"), "夜に駆ける");

    // Diacritics in Latin
    assert_eq!(normalize_for_search("Après-Midi"), "apres-midi");
    assert_eq!(normalize_for_search("Canción"), "cancion");
}

#[test]
fn empty_scan_input_preserves_tracks_and_related_data() {
    let c = Connection::open_in_memory().unwrap();
    migrate(&c).unwrap();
    c.execute(
        "INSERT INTO tracks(path,title,file_modified,added_at,unreadable) VALUES('/storage/emulated/0/track.flac','Track',42,1,0)",
        [],
    )
    .unwrap();
    c.execute("INSERT INTO favorites(track_id,added_at) VALUES(1,1)", [])
        .unwrap();
    c.execute(
        "INSERT INTO play_stats(track_id,play_count,last_played) VALUES(1,4,9)",
        [],
    )
    .unwrap();
    remove_missing_tracks_with_mount_check(
        &c,
        &HashSet::new(),
        &HashSet::new(),
        &[scan_volume(Path::new("/storage/emulated/0"), true)],
        |_| true,
        |_| Err(ErrorKind::NotFound.into()),
        || Ok(()),
    )
    .unwrap();
    let counts: (i64, i64, i64) = c
        .query_row(
            "SELECT (SELECT count(*) FROM tracks),(SELECT count(*) FROM favorites),(SELECT count(*) FROM play_stats)",
            [],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .unwrap();
    assert_eq!(counts, (1, 1, 1));
}

#[test]
fn scanner_accepts_supported_audio_extensions() {
    assert!(is_audio(Path::new("song.FLAC")));
    assert!(is_audio(Path::new("song.m4a")));
    assert!(!is_audio(Path::new("corrupt.txt")));
}

#[test]
fn test_should_count_play_rule() {
    // Track 120s: 50% = 60s, min(30s, 60s) = 30s
    assert!(!should_count_play(29_999, Some(120_000)));
    assert!(should_count_play(30_000, Some(120_000)));
    assert!(should_count_play(45_000, Some(120_000)));

    // Track 40s: 50% = 20s, min(30s, 20s) = 20s
    assert!(!should_count_play(19_999, Some(40_000)));
    assert!(should_count_play(20_000, Some(40_000)));
    assert!(should_count_play(25_000, Some(40_000)));

    // Track unknown or 0 duration: default 30s
    assert!(!should_count_play(29_999, None));
    assert!(should_count_play(30_000, None));
    assert!(!should_count_play(29_999, Some(0)));
    assert!(should_count_play(30_000, Some(0)));
}

#[test]
fn test_record_play_updates_stats() {
    let c = Connection::open_in_memory().unwrap();
    migrate(&c).unwrap();
    c.execute(
        "INSERT INTO tracks(id, path, title, file_modified, added_at, unreadable) VALUES(1, 'song.flac', 'Song', 1, 1, 0)",
        [],
    )
    .unwrap();

    // Initially no play stats
    let (play_count_initial, last_played_initial): (i64, Option<i64>) = c
        .query_row(
            "SELECT COALESCE(p.play_count, 0), p.last_played FROM tracks t LEFT JOIN play_stats p ON p.track_id = t.id WHERE t.id = 1",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    assert_eq!(play_count_initial, 0);
    assert_eq!(last_played_initial, None);

    // Record 1 play
    c.execute(
        "INSERT INTO play_stats(track_id, play_count, last_played) VALUES(1, 1, 100)
         ON CONFLICT(track_id) DO UPDATE SET play_count = play_count + 1, last_played = excluded.last_played",
        [],
    )
    .unwrap();

    let (play_count1, last_played1): (i64, Option<i64>) = c
        .query_row(
            "SELECT play_count, last_played FROM play_stats WHERE track_id = 1",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    assert_eq!(play_count1, 1);
    assert_eq!(last_played1, Some(100));

    // Record 2nd play
    c.execute(
        "INSERT INTO play_stats(track_id, play_count, last_played) VALUES(1, 1, 200)
         ON CONFLICT(track_id) DO UPDATE SET play_count = play_count + 1, last_played = excluded.last_played",
        [],
    )
    .unwrap();

    let (play_count2, last_played2): (i64, Option<i64>) = c
        .query_row(
            "SELECT play_count, last_played FROM play_stats WHERE track_id = 1",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    assert_eq!(play_count2, 2);
    assert_eq!(last_played2, Some(200));
}

#[test]
fn parse_year_handles_iso_and_invalid() {
    assert_eq!(parse_year_str("2024"), Some(2024));
    assert_eq!(parse_year_str("2024-05-12"), Some(2024));
    assert_eq!(parse_year_str("  1999/01/01 "), Some(1999));
    assert_eq!(parse_year_str("abcd"), None);
    assert_eq!(parse_year_str("99"), None);
}

#[test]
fn incremental_scan_skips_unchanged_reindexes_modified_and_hides_deleted() {
    let root = std::env::temp_dir().join(format!("lirvelo_inc_scan_{}", now()));
    let covers = root.join("covers");
    std::fs::create_dir_all(&covers).unwrap();
    let f1 = root.join("alpha.flac");
    let f2 = root.join("beta.mp3");
    std::fs::write(&f1, b"dummy audio 1").unwrap();
    std::fs::write(&f2, b"dummy audio 2").unwrap();

    let conn = Connection::open_in_memory().unwrap();
    migrate(&conn).unwrap();

    let items1 = vec![
        MediaPath {
            path: f1.to_string_lossy().to_string(),
            file_modified: 1000,
        },
        MediaPath {
            path: f2.to_string_lossy().to_string(),
            file_modified: 2000,
        },
    ];

    let volumes = [scan_volume(&root, true)];
    let stats1 =
        run_incremental_scan(&conn, &covers, items1.clone(), &volumes, |_| Ok(())).unwrap();
    assert_eq!(stats1.indexed, 2);
    assert_eq!(stats1.skipped, 0);

    // Second scan with identical mtime & size must skip both without parsing.
    let stats2 = run_incremental_scan(&conn, &covers, items1, &volumes, |_| Ok(())).unwrap();
    assert_eq!(stats2.indexed, 0);
    assert_eq!(stats2.skipped, 2);

    // Modify file size of f1 and delete f2 -> f1 re-indexed, f2 hidden from library.
    std::fs::write(&f1, b"dummy audio 1 updated content longer").unwrap();
    std::fs::remove_file(&f2).unwrap();
    let items3 = vec![MediaPath {
        path: f1.to_string_lossy().to_string(),
        file_modified: 1000, // same mtime, different size
    }];
    let stats3 = run_incremental_scan(&conn, &covers, items3, &volumes, |_| Ok(())).unwrap();
    assert_eq!(stats3.indexed, 1);
    assert_eq!(stats3.skipped, 0);

    let remaining_count: i64 = conn
        .query_row("SELECT COUNT(*) FROM tracks WHERE unavailable=0", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(remaining_count, 1);

    let _ = std::fs::remove_dir_all(&root);
}

#[test]
fn cover_cache_deduplicates_identical_bytes_in_memory() {
    let root = std::env::temp_dir().join(format!("lirvelo_cover_dedup_{}", now()));
    std::fs::create_dir_all(&root).unwrap();

    // Build a valid tiny 2x2 PNG in memory.
    let img = image::RgbImage::from_pixel(2, 2, image::Rgb([125, 211, 252]));
    let mut png_bytes = Vec::new();
    {
        let mut cursor = std::io::Cursor::new(&mut png_bytes);
        image::DynamicImage::ImageRgb8(img)
            .write_to(&mut cursor, image::ImageFormat::Png)
            .unwrap();
    }

    let cache = CoverScanCache::default();
    let p1 = cache_cover_dedup(&png_bytes, &root, Some(&cache)).unwrap();
    let p2 = cache_cover_dedup(&png_bytes, &root, Some(&cache)).unwrap();
    assert_eq!(p1, p2);
    assert_eq!(cache.cover_count(), 1);

    let _ = std::fs::remove_dir_all(&root);
}

#[test]
fn p11_coverless_folder_is_scanned_only_once_per_scan_with_negative_cache() {
    let root = std::env::temp_dir().join(format!(
        "lirvelo_p11_neg_cache_{}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    let album_dir = root.join("NoCoverAlbum");
    let covers = root.join("covers");
    std::fs::create_dir_all(&album_dir).unwrap();
    std::fs::create_dir_all(&covers).unwrap();

    let wav = test_wav();
    let mut inputs = Vec::new();
    for i in 0..20 {
        let p = album_dir.join(format!("track_{i:02}.wav"));
        std::fs::write(&p, &wav).unwrap();
        inputs.push(MediaPath {
            path: p.to_string_lossy().to_string(),
            file_modified: 1000 + i,
        });
    }

    // Direct cache test verifies negative caching (None) results in exactly 1 dir scan.
    let cache = CoverScanCache::default();
    for item in &inputs {
        let res = find_sidecar_cover_bytes(Path::new(&item.path), Some(&cache));
        assert!(res.is_none());
    }
    assert_eq!(cache.dir_scan_count(), 1);

    // Full incremental scan test verifies parallel workers also share the negative cache.
    let conn = Connection::open_in_memory().unwrap();
    migrate(&conn).unwrap();
    // Other tests scan their own folders concurrently in the same process.
    *TRACKED_DIR_READS.lock().unwrap() = Some((album_dir, 0));
    let stats = run_incremental_scan(&conn, &covers, inputs, &[], |_| Ok(())).unwrap();
    let (_, reads) = TRACKED_DIR_READS.lock().unwrap().take().unwrap();
    assert_eq!(stats.indexed, 20);
    assert_eq!(reads, 1);

    let _ = std::fs::remove_dir_all(&root);
}

fn build_png_chunk(tag: &[u8; 4], data: &[u8]) -> Vec<u8> {
    let mut crc: u32 = 0xFFFF_FFFF;
    for b in tag.iter().chain(data.iter()) {
        crc ^= u32::from(*b);
        for _ in 0..8 {
            crc = if crc & 1 != 0 {
                (crc >> 1) ^ 0xEDB8_8320
            } else {
                crc >> 1
            };
        }
    }
    crc ^= 0xFFFF_FFFF;

    let mut out = Vec::with_capacity(12 + data.len());
    out.extend_from_slice(&(data.len() as u32).to_be_bytes());
    out.extend_from_slice(tag);
    out.extend_from_slice(data);
    out.extend_from_slice(&crc.to_be_bytes());
    out
}

fn build_synthetic_png_header(width: u32, height: u32) -> Vec<u8> {
    let mut png = Vec::new();
    png.extend_from_slice(&[137, 80, 78, 71, 13, 10, 26, 10]);
    let mut ihdr = Vec::with_capacity(13);
    ihdr.extend_from_slice(&width.to_be_bytes());
    ihdr.extend_from_slice(&height.to_be_bytes());
    ihdr.extend_from_slice(&[8, 6, 0, 0, 0]); // 8-bit RGBA
    png.extend_from_slice(&build_png_chunk(b"IHDR", &ihdr));
    png.extend_from_slice(&build_png_chunk(b"IDAT", &[]));
    png.extend_from_slice(&build_png_chunk(b"IEND", &[]));
    png
}

#[test]
fn p12_oversized_cover_dimensions_rejected_and_concurrent_decodes_deduplicated() {
    let root = std::env::temp_dir().join(format!(
        "lirvelo_p12_bounds_{}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    std::fs::create_dir_all(&root).unwrap();

    let huge_png = build_synthetic_png_header(12_000, 12_000);
    match decode_cover_bounded(&huge_png) {
        BoundedDecodeResult::RejectedDimensions { width, height } => {
            assert_eq!((width, height), (12_000, 12_000));
        }
        _ => panic!("expected oversized PNG to be rejected by dimension check"),
    }
    let cache = CoverScanCache::default();
    assert!(cache_cover_dedup(&huge_png, &root, Some(&cache)).is_none());
    assert_eq!(std::fs::read_dir(&root).unwrap().count(), 0);

    // Concurrent calls for the same valid image must decode only once.
    let img = image::RgbImage::from_pixel(32, 32, image::Rgb([10, 200, 120]));
    let mut valid_png = Vec::new();
    {
        let mut cursor = std::io::Cursor::new(&mut valid_png);
        image::DynamicImage::ImageRgb8(img)
            .write_to(&mut cursor, image::ImageFormat::Png)
            .unwrap();
    }
    let dedup_cache = CoverScanCache::default();
    let results: Vec<Option<String>> = std::thread::scope(|s| {
        let handles: Vec<_> = (0..4)
            .map(|_| s.spawn(|| cache_cover_dedup(&valid_png, &root, Some(&dedup_cache))))
            .collect();
        handles.into_iter().map(|h| h.join().unwrap()).collect()
    });
    let first = results[0].clone().expect("cover should be cached");
    assert!(results.iter().all(|r| r.as_deref() == Some(first.as_str())));
    assert_eq!(dedup_cache.cover_decode_count(), 1);

    let _ = std::fs::remove_dir_all(&root);
}

#[test]
fn i02_browse_pages_return_exact_slices_and_playlist_occurrences() {
    let db = format!(
        "file:lirvelo_i02_browse_{}?mode=memory&cache=shared",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    );
    initialize_database(db.clone()).unwrap();
    let conn = get_connection(&db).unwrap();
    for i in 1..=120i64 {
        let title = format!("Track {i:03}");
        let artist = format!("Artist {:02}", (i % 10) + 1);
        let album = format!("Album {:02}", (i % 6) + 1);
        let (search, na, nalb) = track_search_fields(&title, Some(&artist), Some(&album), None);
        conn.execute(
            "INSERT INTO tracks(id, path, title, artist, album, file_modified, added_at, search_text, norm_artist, norm_album)
             VALUES (?1, ?2, ?3, ?4, ?5, 1, ?1, ?6, ?7, ?8)",
            params![i, format!("/music/{i:03}.flac"), title, artist, album, search, na, nalb],
        )
        .unwrap();
    }
    conn.execute("INSERT INTO favorites(track_id, added_at) VALUES (5, 100), (10, 200), (15, 300)", []).unwrap();
    conn.execute("INSERT INTO play_stats(track_id, play_count, last_played) VALUES (1, 1, 50), (2, 1, 90), (3, 1, 70)", []).unwrap();
    conn.execute("INSERT INTO playlists(id, name, created_at, updated_at) VALUES (7, 'DupMix', 1, 1)", []).unwrap();
    conn.execute(
        "INSERT INTO playlist_entries(playlist_id, position, track_id) VALUES (7, 0, 10), (7, 1, 20), (7, 2, 10), (7, 3, 10)",
        [],
    )
    .unwrap();
    drop(conn);

    let songs_page = browse_tracks_page(db.clone(), "songs".into(), String::new(), 5, 10, None).unwrap();
    assert_eq!(songs_page.iter().map(|r| r.id).collect::<Vec<_>>(), vec![11, 12, 13, 14, 15]);

    let fav_page = browse_tracks_page(db.clone(), "favorites".into(), String::new(), 2, 0, None).unwrap();
    assert_eq!(fav_page.iter().map(|r| r.id).collect::<Vec<_>>(), vec![15, 10]);

    let recent_page = browse_tracks_page(db.clone(), "recent".into(), String::new(), 2, 0, None).unwrap();
    assert_eq!(recent_page.iter().map(|r| r.id).collect::<Vec<_>>(), vec![2, 3]);

    // Paged playlist slice preserves exact 0-based occurrence of duplicate track 10.
    let pl_page = browse_tracks_page(db.clone(), "playlist".into(), "7".into(), 2, 2, None).unwrap();
    assert_eq!(pl_page.len(), 2);
    assert_eq!((pl_page[0].id, pl_page[0].occurrence), (10, 1));
    assert_eq!((pl_page[1].id, pl_page[1].occurrence), (10, 2));

    let albums = browse_groups_page(db.clone(), "albums".into(), 2, 1, None).unwrap();
    assert_eq!(albums, vec!["Album 02", "Album 03"]);

    let playlists = browse_playlists_page(db, 10, 0).unwrap();
    assert_eq!(playlists.len(), 1);
    assert_eq!(playlists[0].name, "DupMix");
}

#[test]
fn p10_browse_filter_policy_excludes_short_excluded_folder_and_duplicates() {
    let db = format!(
        "file:lirvelo_p10_filter_{}?mode=memory&cache=shared",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    );
    initialize_database(db.clone()).unwrap();
    let conn = get_connection(&db).unwrap();
    let rows = [
        (1i64, "/music/keep_flac.flac", "Echo", "BandA", "MainAlbum", 180_000i64, "FLAC", 50_000i64),
        (2, "/music/dup_mp3.mp3", "Echo", "BandA", "DupAlbum", 180_000, "MP3", 10_000),
        (3, "/music/short.mp3", "ShortClip", "ShortArtist", "ShortAlbum", 10_000, "MP3", 5_000),
        (4, "/excluded/voice.mp3", "VoiceNote", "ExcludedArtist", "ExcludedAlbum", 90_000, "MP3", 8_000),
        (5, "/music/other.flac", "Signal", "BandB", "OtherAlbum", 200_000, "FLAC", 60_000),
    ];
    for (id, path, title, artist, album, dur, fmt, size) in rows {
        let (search, na, nalb) = track_search_fields(title, Some(artist), Some(album), None);
        conn.execute(
            "INSERT INTO tracks(id, path, title, artist, album, duration_ms, format, file_size, file_modified, added_at, search_text, norm_artist, norm_album)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, 1, ?1, ?9, ?10, ?11)",
            params![id, path, title, artist, album, dur, fmt, size, search, na, nalb],
        )
        .unwrap();
    }
    conn.execute("INSERT INTO favorites(track_id, added_at) VALUES (1, 100), (2, 110), (3, 120), (4, 130)", []).unwrap();
    conn.execute("INSERT INTO play_stats(track_id, play_count, last_played) VALUES (1, 1, 100), (2, 1, 110), (3, 1, 120), (4, 1, 130)", []).unwrap();
    conn.execute("INSERT INTO playlists(id, name, created_at, updated_at) VALUES (1, 'Explicit', 1, 1)", []).unwrap();
    conn.execute("INSERT INTO playlist_entries(playlist_id, position, track_id) VALUES (1, 0, 3), (1, 1, 4)", []).unwrap();
    drop(conn);

    let policy = Some(BrowseFilterPolicy {
        min_duration_ms: 30_000,
        excluded_folders: vec!["/excluded".to_string()],
        hide_duplicates: true,
    });

    let songs = browse_tracks_page(db.clone(), "songs".into(), String::new(), 50, 0, policy.clone()).unwrap();
    assert_eq!(songs.iter().map(|r| r.id).collect::<Vec<_>>(), vec![1, 5]);

    let search = browse_tracks_page(db.clone(), "search".into(), "echo".into(), 50, 0, policy.clone()).unwrap();
    assert_eq!(search.iter().map(|r| r.id).collect::<Vec<_>>(), vec![1]);

    let favs = browse_tracks_page(db.clone(), "favorites".into(), String::new(), 50, 0, policy.clone()).unwrap();
    assert_eq!(favs.iter().map(|r| r.id).collect::<Vec<_>>(), vec![1]);

    let recent = browse_tracks_page(db.clone(), "recent".into(), String::new(), 50, 0, policy.clone()).unwrap();
    assert_eq!(recent.iter().map(|r| r.id).collect::<Vec<_>>(), vec![1]);

    let albums = browse_groups_page(db.clone(), "albums".into(), 50, 0, policy.clone()).unwrap();
    assert_eq!(albums, vec!["MainAlbum", "OtherAlbum"]);

    let artists = browse_groups_page(db.clone(), "artists".into(), 50, 0, policy.clone()).unwrap();
    assert_eq!(artists, vec!["BandA", "BandB"]);

    // Explicit playlists preserve user-curated entries even when filtered globally.
    let pl = browse_tracks_page(db, "playlist".into(), "1".into(), 50, 0, policy).unwrap();
    assert_eq!(pl.iter().map(|r| r.id).collect::<Vec<_>>(), vec![3, 4]);
}

#[test]
fn i03_find_track_by_path_matches_exact_and_windows_case_or_slash_variants() {
    let db = format!(
        "file:lirvelo_i03_path_{}?mode=memory&cache=shared",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    );
    initialize_database(db.clone()).unwrap();
    let conn = get_connection(&db).unwrap();
    conn.execute(
        "INSERT INTO tracks(id, path, title, file_modified, added_at, unavailable)
         VALUES (1, 'C:\\Music\\Album\\Track.mp3', 'WinTrack', 1, 1, 0),
                (2, 'C:\\Music\\Album\\Hidden.mp3', 'HiddenTrack', 1, 1, 1)",
        [],
    )
    .unwrap();
    drop(conn);

    let exact = find_track_by_path(db.clone(), r"C:\Music\Album\Track.mp3".into()).unwrap();
    assert_eq!(exact.as_ref().map(|t| t.id), Some(1));

    let slash = find_track_by_path(db.clone(), "C:/Music/Album/Track.mp3".into()).unwrap();
    assert_eq!(slash.as_ref().map(|t| t.id), Some(1));

    let case = find_track_by_path(db.clone(), r"c:\music\album\track.mp3".into()).unwrap();
    assert_eq!(case.as_ref().map(|t| t.id), Some(1));

    assert!(find_track_by_path(db.clone(), r"C:\Music\Album\Hidden.mp3".into()).unwrap().is_none());
    assert!(find_track_by_path(db, r"C:\Music\Missing.mp3".into()).unwrap().is_none());
}

fn test_wav() -> Vec<u8> {
    let num_samples: u32 = 4410;
    let data_size: u32 = num_samples * 2;
    let riff_size: u32 = 36 + data_size;
    let mut wav = Vec::with_capacity((44 + data_size) as usize);
    wav.extend_from_slice(b"RIFF");
    wav.extend_from_slice(&riff_size.to_le_bytes());
    wav.extend_from_slice(b"WAVE");
    wav.extend_from_slice(b"fmt ");
    wav.extend_from_slice(&16u32.to_le_bytes()); // PCM chunk size
    wav.extend_from_slice(&1u16.to_le_bytes()); // PCM format
    wav.extend_from_slice(&1u16.to_le_bytes()); // mono
    wav.extend_from_slice(&44100u32.to_le_bytes()); // sample rate
    wav.extend_from_slice(&(44100u32 * 2).to_le_bytes()); // byte rate
    wav.extend_from_slice(&2u16.to_le_bytes()); // block align
    wav.extend_from_slice(&16u16.to_le_bytes()); // bits per sample
    wav.extend_from_slice(b"data");
    wav.extend_from_slice(&data_size.to_le_bytes());
    wav.resize((44 + data_size) as usize, 0u8);
    wav
}

#[test]
fn v6_to_v7_migration_is_idempotent_and_scans_valid_wav_audio() {
    let root = std::env::temp_dir().join(format!("lirvelo_v6_v7_{}", now()));
    let covers = root.join("covers");
    std::fs::create_dir_all(&covers).unwrap();

    // Create a valid 0.1s 44.1kHz mono 16-bit PCM WAV with uppercase .WAV extension.
    let wav_path = root.join("Test_Tone.WAV");
    let wav = test_wav();
    std::fs::write(&wav_path, &wav).unwrap();

    // Simulate a legacy v6 database without file_size column.
    let conn = Connection::open_in_memory().unwrap();
    conn.execute_batch(
        "CREATE TABLE tracks (
            id INTEGER PRIMARY KEY,
            path TEXT NOT NULL UNIQUE,
            title TEXT NOT NULL,
            artist TEXT,
            album TEXT,
            album_artist TEXT,
            duration_ms INTEGER,
            track_no INTEGER,
            year INTEGER,
            format TEXT,
            bitrate INTEGER,
            sample_rate INTEGER,
            bit_depth INTEGER,
            channels INTEGER,
            cover_path TEXT,
            file_modified INTEGER NOT NULL,
            added_at INTEGER NOT NULL,
            unreadable INTEGER NOT NULL DEFAULT 0,
            search_text TEXT NOT NULL DEFAULT '',
            norm_artist TEXT NOT NULL DEFAULT '',
            norm_album TEXT NOT NULL DEFAULT '',
            replaygain_track_gain REAL,
            replaygain_album_gain REAL,
            replaygain_track_peak REAL
        );
        CREATE TABLE play_stats (track_id INTEGER PRIMARY KEY, play_count INTEGER NOT NULL DEFAULT 0, last_played INTEGER);
        PRAGMA user_version = 6;",
    )
    .unwrap();

    // Migrate v6 -> v7 and verify idempotency if re-run from version 6 with column present.
    migrate(&conn).unwrap();
    conn.pragma_update(None, "user_version", 6).unwrap();
    migrate(&conn).unwrap();
    let ver: i32 = conn
        .pragma_query_value(None, "user_version", |r| r.get(0))
        .unwrap();
    assert_eq!(ver, SCHEMA_VERSION);

    let stats = run_incremental_scan(
        &conn,
        &covers,
        vec![MediaPath {
            path: wav_path.to_string_lossy().to_string(),
            file_modified: 5555,
        }],
        &[],
        |_| Ok(()),
    )
    .unwrap();

    assert_eq!(stats.indexed, 1);
    assert_eq!(stats.unreadable, 0);

    let (format, dur, size): (Option<String>, Option<i64>, i64) = conn
        .query_row(
            "SELECT format, duration_ms, file_size FROM tracks LIMIT 1",
            [],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .unwrap();
    assert_eq!(format.as_deref(), Some("WAV"));
    assert!(dur.unwrap_or(0) > 0);
    assert_eq!(size, wav.len() as i64);

    let _ = std::fs::remove_dir_all(&root);
}

#[test]
fn cache_cover_dedup_resizes_rgba_png_to_max_512_jpeg() {
    let root = std::env::temp_dir().join(format!(
        "lirvelo_cover_test_{}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    std::fs::create_dir_all(&root).unwrap();

    // Build a synthetic 1024x1024 RGBA PNG image.
    let mut img = image::RgbaImage::new(1024, 1024);
    for (x, y, pixel) in img.enumerate_pixels_mut() {
        *pixel = image::Rgba([((x * 255) / 1024) as u8, ((y * 255) / 1024) as u8, 160, 255]);
    }
    let mut png_bytes = std::io::Cursor::new(Vec::new());
    image::DynamicImage::ImageRgba8(img)
        .write_to(&mut png_bytes, image::ImageFormat::Png)
        .unwrap();
    let raw_png = png_bytes.into_inner();

    let saved_path = cache_cover_dedup(&raw_png, &root, None).expect("cover should be saved");
    let saved_meta = std::fs::metadata(&saved_path).unwrap();
    assert!(saved_meta.len() > 0 && saved_meta.len() < 120 * 1024);

    let decoded = image::open(&saved_path).unwrap();
    assert!(decoded.width() <= 512 && decoded.height() <= 512);

    let _ = std::fs::remove_dir_all(&root);
}

#[test]
fn incremental_scan_discovers_sidecar_cover_and_regenerates_when_deleted() {
    let root = std::env::temp_dir().join(format!(
        "lirvelo_sidecar_regen_{}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    let album_dir = root.join("AlbumOne");
    let covers = root.join("covers");
    std::fs::create_dir_all(&album_dir).unwrap();
    std::fs::create_dir_all(&covers).unwrap();

    // Create a valid 0.1s WAV audio file + a sidecar cover.png in the same folder.
    let wav_path = album_dir.join("song.wav");
    let num_samples: u32 = 4410;
    let data_size: u32 = num_samples * 2;
    let riff_size: u32 = 36 + data_size;
    let mut wav = Vec::with_capacity((44 + data_size) as usize);
    wav.extend_from_slice(b"RIFF");
    wav.extend_from_slice(&riff_size.to_le_bytes());
    wav.extend_from_slice(b"WAVE");
    wav.extend_from_slice(b"fmt ");
    wav.extend_from_slice(&16u32.to_le_bytes());
    wav.extend_from_slice(&1u16.to_le_bytes());
    wav.extend_from_slice(&1u16.to_le_bytes());
    wav.extend_from_slice(&44100u32.to_le_bytes());
    wav.extend_from_slice(&88200u32.to_le_bytes());
    wav.extend_from_slice(&2u16.to_le_bytes());
    wav.extend_from_slice(&16u16.to_le_bytes());
    wav.extend_from_slice(b"data");
    wav.extend_from_slice(&data_size.to_le_bytes());
    wav.resize((44 + data_size) as usize, 0);
    std::fs::write(&wav_path, &wav).unwrap();

    let cover_png_path = album_dir.join("cover.png");
    let img = image::RgbImage::from_pixel(640, 640, image::Rgb([30, 140, 210]));
    img.save(&cover_png_path).unwrap();

    let conn = Connection::open_in_memory().unwrap();
    migrate(&conn).unwrap();

    let input = vec![MediaPath {
        path: wav_path.to_string_lossy().to_string(),
        file_modified: 9999,
    }];

    // Pass 1: discovers sidecar cover.png and caches resized JPEG.
    let stats1 = run_incremental_scan(&conn, &covers, input.clone(), &[], |_| Ok(())).unwrap();
    assert_eq!(stats1.indexed, 1);
    let cp1: Option<String> = conn
        .query_row("SELECT cover_path FROM tracks LIMIT 1", [], |r| r.get(0))
        .unwrap();
    let cp1 = cp1.expect("sidecar cover should be indexed");
    assert!(Path::new(&cp1).is_file());

    // Pass 2: unchanged file & intact cover -> skipped.
    let stats2 = run_incremental_scan(&conn, &covers, input.clone(), &[], |_| Ok(())).unwrap();
    assert_eq!(stats2.skipped, 1);
    assert_eq!(stats2.indexed, 0);

    // Pass 3: delete cached cover file -> incremental scan detects missing cover and regenerates it!
    std::fs::remove_file(&cp1).unwrap();
    assert!(!Path::new(&cp1).exists());
    let stats3 = run_incremental_scan(&conn, &covers, input, &[], |_| Ok(())).unwrap();
    assert_eq!(stats3.indexed, 1);
    assert_eq!(stats3.skipped, 0);
    assert!(Path::new(&cp1).is_file());
    assert!(std::fs::metadata(&cp1).unwrap().len() > 0);

    let _ = std::fs::remove_dir_all(&root);
}

#[test]
fn live_scan_emits_initial_and_intermediate_progress_before_finish() {
    let root = std::env::temp_dir().join(format!("lirvelo_live_progress_{}", now()));
    let covers = root.join("covers");
    std::fs::create_dir_all(&covers).unwrap();

    let mut items = Vec::new();
    for i in 0..8 {
        let p = root.join(format!("track_{i}.mp3"));
        std::fs::write(&p, b"not real mp3 data").unwrap();
        items.push(MediaPath {
            path: p.to_string_lossy().to_string(),
            file_modified: 1000 + i,
        });
    }

    let conn = Connection::open_in_memory().unwrap();
    migrate(&conn).unwrap();

    let mut events: Vec<ScanProgress> = Vec::new();
    let stats = run_incremental_scan(&conn, &covers, items, &[], |ev| {
        events.push(ev);
        Ok(())
    })
    .unwrap();

    assert_eq!(stats.total, 8);
    assert!(
        events.len() >= 3,
        "expected initial, intermediate, and final progress events"
    );
    assert!(!events[0].finished);
    assert_eq!(events[0].total_count, 8);
    assert!(
        events.iter().any(|e| !e.finished && e.scanned_count > 0),
        "expected live non-zero scanned_count before finished"
    );
    let last = events.last().unwrap();
    assert!(last.finished);
    assert_eq!(last.processed, 8);
    assert_eq!(last.scanned_count, 8);

    let _ = std::fs::remove_dir_all(&root);
}

#[test]
fn validate_safe_file_path_rejects_traversal_nul_and_wrong_ext() {
    assert!(validate_safe_file_path("../secret.json", Some("json")).is_err());
    assert!(validate_safe_file_path("/tmp/a/../../etc/passwd", None).is_err());
    assert!(validate_safe_file_path("/tmp/bad\0name.json", Some("json")).is_err());
    assert!(validate_safe_file_path("/tmp/backup.txt", Some("json")).is_err());
    assert!(validate_safe_file_path("/tmp/lirvelo_backup.json", Some("json")).is_ok());
}

#[allow(clippy::too_many_arguments)]
fn make_dedup_track(
    id: i64,
    path: &str,
    title: &str,
    artist: Option<&str>,
    duration_ms: Option<i64>,
    format: Option<&str>,
    bitrate: Option<i64>,
    file_size: Option<i64>,
    cover_path: Option<&str>,
) -> Track {
    Track {
        id,
        path: path.to_string(),
        title: title.to_string(),
        artist: artist.map(str::to_string),
        album: Some("Album".to_string()),
        album_artist: None,
        duration_ms,
        track_no: None,
        year: None,
        format: format.map(str::to_string),
        bitrate,
        sample_rate: None,
        bit_depth: None,
        channels: None,
        cover_path: cover_path.map(str::to_string),
        file_modified: 100,
        added_at: 100,
        play_count: 0,
        last_played: None,
        replaygain_track_gain: None,
        replaygain_album_gain: None,
        replaygain_track_peak: None,
        file_size,
    }
}

#[test]
fn deduplicate_tracks_tier1_tagged_prefers_lossless_then_size_cover_path() {
    let mp3_copy = make_dedup_track(
        1,
        "/music/Song.mp3",
        "Çağrı",
        Some("Duman"),
        Some(200_000),
        Some("MP3"),
        Some(320),
        Some(8_000_000),
        Some("/covers/a.jpg"),
    );
    let flac_copy = make_dedup_track(
        2,
        "/music/lossless/Song.flac",
        "cagri",
        Some("DUMAN"),
        Some(201_500), // within +/- 2s
        Some("FLAC"),
        Some(950),
        Some(28_000_000),
        None,
    );
    let different_duration = make_dedup_track(
        3,
        "/music/Song (Live).mp3",
        "Çağrı",
        Some("Duman"),
        Some(245_000), // > 2s diff -> NOT a duplicate
        Some("MP3"),
        Some(320),
        Some(9_000_000),
        None,
    );

    let result = deduplicate_tracks(vec![mp3_copy, flac_copy, different_duration]);
    assert_eq!(result.len(), 2);
    assert_eq!(result[0].id, 2, "FLAC must beat MP3");
    assert_eq!(result[1].id, 3, "Track with >2s duration diff must be kept");

    // Tie-breakers among same-tier lossy copies: size > cover > cleaner/shorter path
    let small = make_dedup_track(
        10,
        "/music/b.mp3",
        "Track X",
        Some("Artist X"),
        Some(180_000),
        Some("MP3"),
        Some(192),
        Some(4_000_000),
        Some("/c.jpg"),
    );
    let large_no_cover = make_dedup_track(
        11,
        "/music/b (1).mp3",
        "Track X",
        Some("Artist X"),
        Some(180_500),
        Some("MP3"),
        Some(320),
        Some(7_000_000),
        None,
    );
    let large_with_cover_dirty = make_dedup_track(
        12,
        "/music/b (1).mp3",
        "Track X",
        Some("Artist X"),
        Some(180_500),
        Some("MP3"),
        Some(320),
        Some(7_000_000),
        Some("/c.jpg"),
    );
    let large_with_cover_clean = make_dedup_track(
        13,
        "/music/b.mp3",
        "Track X",
        Some("Artist X"),
        Some(180_500),
        Some("MP3"),
        Some(320),
        Some(7_000_000),
        Some("/c.jpg"),
    );
    let tied = deduplicate_tracks(vec![
        small,
        large_no_cover,
        large_with_cover_dirty,
        large_with_cover_clean,
    ]);
    assert_eq!(tied.len(), 1);
    assert_eq!(tied[0].id, 13);
}

#[test]
fn deduplicate_tracks_tier2_untagged_matches_file_size_and_duration_seconds() {
    let untagged_copy_1 = make_dedup_track(
        20,
        "/downloads/audio_01 (1).wav",
        "audio_01 (1)",
        None,
        Some(125_400),
        Some("WAV"),
        None,
        Some(12_345_678),
        None,
    );
    let untagged_copy_2 = make_dedup_track(
        21,
        "/music/audio_01.wav",
        "audio_01",
        Some("Unknown Artist"),
        Some(125_900), // same duration_ms / 1000 == 125
        Some("WAV"),
        None,
        Some(12_345_678),
        None,
    );
    let untagged_different_size = make_dedup_track(
        22,
        "/music/audio_02.wav",
        "audio_02",
        None,
        Some(125_100),
        Some("WAV"),
        None,
        Some(9_999_999),
        None,
    );
    let zero_size_a = make_dedup_track(
        23,
        "/music/zero_a.mp3",
        "zero_a",
        None,
        Some(120_000),
        Some("MP3"),
        None,
        Some(0),
        None,
    );
    let zero_size_b = make_dedup_track(
        24,
        "/music/zero_b.mp3",
        "zero_b",
        None,
        Some(120_000),
        Some("MP3"),
        None,
        Some(0),
        None,
    );

    let result = deduplicate_tracks(vec![
        untagged_copy_1,
        untagged_copy_2,
        untagged_different_size,
        zero_size_a,
        zero_size_b,
    ]);
    assert_eq!(result.len(), 4);
    assert_eq!(
        result[0].id, 21,
        "cleaner path should win untagged Tier 2 match"
    );
    assert_eq!(result[1].id, 22);
    assert_eq!(result[2].id, 23);
    assert_eq!(result[3].id, 24);
}

#[test]
fn schema_v10_migrates_last_checked_at_and_selects_file_size() {
    let conn = Connection::open_in_memory().unwrap();
    // Simulate a v9 database without `lyrics.last_checked_at`
    conn.execute_batch(
        "CREATE TABLE tracks (
            id INTEGER PRIMARY KEY,
            path TEXT NOT NULL UNIQUE,
            title TEXT NOT NULL,
            artist TEXT,
            album TEXT,
            album_artist TEXT,
            duration_ms INTEGER,
            track_no INTEGER,
            year INTEGER,
            format TEXT,
            bitrate INTEGER,
            sample_rate INTEGER,
            bit_depth INTEGER,
            channels INTEGER,
            cover_path TEXT,
            file_modified INTEGER NOT NULL,
            file_size INTEGER NOT NULL DEFAULT 0,
            added_at INTEGER NOT NULL,
            unreadable INTEGER NOT NULL DEFAULT 0,
            search_text TEXT NOT NULL DEFAULT '',
            norm_artist TEXT NOT NULL DEFAULT '',
            norm_album TEXT NOT NULL DEFAULT '',
            replaygain_track_gain REAL,
            replaygain_album_gain REAL,
            replaygain_track_peak REAL
        );
        CREATE TABLE play_stats (track_id INTEGER PRIMARY KEY, play_count INTEGER NOT NULL DEFAULT 0, last_played INTEGER);
        CREATE TABLE lyrics (
            track_id INTEGER PRIMARY KEY,
            source TEXT NOT NULL,
            synced_lrc TEXT,
            plain TEXT,
            status TEXT NOT NULL,
            fetched_at INTEGER NOT NULL,
            last_attempt_at INTEGER NOT NULL
        );
        CREATE TABLE playlists (
            id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL,
            created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL
        );
        CREATE TABLE playlist_entries (
            playlist_id INTEGER REFERENCES playlists(id) ON DELETE CASCADE,
            position INTEGER NOT NULL,
            track_id INTEGER REFERENCES tracks(id) ON DELETE CASCADE,
            PRIMARY KEY (playlist_id, position)
        );
        INSERT INTO tracks(id,path,title,file_modified,file_size,added_at) VALUES (1,'/a.flac','A',1,424242,1);
        INSERT INTO lyrics(track_id,source,status,fetched_at,last_attempt_at) VALUES (1,'cascade','not_found',100,555);
        PRAGMA user_version = 9;",
    )
    .unwrap();

    migrate(&conn).unwrap();

    let version: i32 = conn
        .pragma_query_value(None, "user_version", |r| r.get(0))
        .unwrap();
    assert_eq!(version, SCHEMA_VERSION);

    let last_checked: i64 = conn
        .query_row(
            "SELECT last_checked_at FROM lyrics WHERE track_id = 1",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(last_checked, 555);

    let track: Track = conn
        .query_row(&format!("{TRACK_SELECT} WHERE t.id = 1"), [], map_track)
        .unwrap();
    assert_eq!(track.file_size, Some(424242));
}

#[test]
fn clear_playback_state_deletes_persisted_session_row() {
    let dir = std::env::temp_dir().join(format!(
        "lirvelo_clear_pb_{}",
        std::time::SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    std::fs::create_dir_all(&dir).unwrap();
    let db = dir.join("test.sqlite3").to_string_lossy().to_string();
    initialize_database(db.clone()).unwrap();

    save_playback_state(db.clone(), vec![10, 20, 30], 1, 45_000).unwrap();
    let loaded = load_playback_state(db.clone()).unwrap();
    assert!(loaded.is_some());

    clear_playback_state(db.clone()).unwrap();
    assert!(load_playback_state(db).unwrap().is_none());

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn remove_missing_tracks_preserves_unmounted_sd_volume_and_hides_mounted_missing() {
    let conn = Connection::open_in_memory().unwrap();
    conn.execute_batch("PRAGMA foreign_keys = ON").unwrap();
    migrate(&conn).unwrap();

    conn.execute(
        "INSERT INTO tracks(id, path, title, file_modified, added_at, unreadable) VALUES
         (1, '/storage/emulated/0/Music/keep.flac', 'Keep Internal', 1, 1, 0),
         (2, '/storage/emulated/0/Music/deleted.flac', 'Deleted Internal', 1, 1, 0),
         (3, '/storage/1234-5678/Music/sd_unmounted.flac', 'SD Unmounted', 1, 1, 0),
         (4, '/storage/ABCD-EF01/Music/sd_mounted_deleted.flac', 'SD Mounted Deleted', 1, 1, 0)",
        [],
    )
    .unwrap();
    conn.execute(
        "INSERT INTO playlists(id, name, created_at, updated_at) VALUES (1, 'Roadtrip', 1, 1)",
        [],
    )
    .unwrap();
    conn.execute(
        "INSERT INTO playlist_entries(playlist_id, position, track_id) VALUES (1, 0, 3), (1, 1, 4)",
        [],
    )
    .unwrap();

    let seen = HashSet::from(["/storage/emulated/0/Music/keep.flac".to_string()]);
    let volumes = [
        scan_volume(Path::new("/storage/emulated/0"), true),
        scan_volume(Path::new("/storage/1234-5678"), true),
        scan_volume(Path::new("/storage/ABCD-EF01"), true),
    ];
    remove_missing_tracks_with_mount_check(
        &conn,
        &seen,
        &HashSet::new(),
        &volumes,
        |root| root != Path::new("/storage/1234-5678"),
        |_| Err(ErrorKind::NotFound.into()),
        || Ok(()),
    )
    .unwrap();

    let remaining_ids: Vec<i64> = {
        let mut stmt = conn
            .prepare("SELECT id FROM tracks ORDER BY id ASC")
            .unwrap();
        stmt.query_map([], |r| r.get(0))
            .unwrap()
            .map(Result::unwrap)
            .collect()
    };
    assert_eq!(remaining_ids, vec![1, 2, 3, 4]);
    assert_eq!(
        conn.query_row("SELECT COUNT(*) FROM tracks WHERE unavailable=1", [], |r| r
            .get::<_, i64>(0))
            .unwrap(),
        3
    );
    assert_eq!(
        conn.query_row("SELECT unavailable FROM tracks WHERE id = 3", [], |row| row
            .get::<_, i64>(0))
            .unwrap(),
        1,
    );

    let playlist_track_ids: Vec<i64> = {
        let mut stmt = conn
            .prepare(
                "SELECT track_id FROM playlist_entries WHERE playlist_id = 1 ORDER BY position ASC",
            )
            .unwrap();
        stmt.query_map([], |r| r.get(0))
            .unwrap()
            .map(Result::unwrap)
            .collect()
    };
    assert_eq!(playlist_track_ids, vec![3, 4]);
}

#[test]
fn upsert_track_sql_preserves_custom_track_covers_and_updates_standard_covers() {
    let conn = Connection::open_in_memory().unwrap();
    migrate(&conn).unwrap();

    let insert_or_update = |path: &str, title: &str, cover: Option<&str>| {
        conn.query_row(
            UPSERT_TRACK_SQL,
            params![
                path,
                title,
                Option::<String>::None,
                Option::<String>::None,
                Option::<String>::None,
                180_000_i64,
                Option::<i64>::None,
                Option::<i64>::None,
                "flac",
                1000_i64,
                44100_i64,
                16_i64,
                2_i64,
                cover,
                1_i64,
                1024_i64,
                1_i64,
                0_i64,
                title.to_lowercase(),
                "",
                "",
                Option::<f64>::None,
                Option::<f64>::None,
                Option::<f64>::None,
                true,
            ],
            |_| Ok(()),
        )
        .unwrap();
    };

    // 1. POSIX custom cover under /track_covers/ must survive re-scan with different or NULL cover
    insert_or_update(
        "/music/custom_posix.flac",
        "Track A",
        Some("/data/user/0/com.lirvelo.app/files/track_covers/1.jpg"),
    );
    insert_or_update(
        "/music/custom_posix.flac",
        "Track A Updated",
        Some("/data/user/0/com.lirvelo.app/files/covers/embedded_hash.jpg"),
    );
    insert_or_update("/music/custom_posix.flac", "Track A Null", None);
    let posix_cover: Option<String> = conn
        .query_row(
            "SELECT cover_path FROM tracks WHERE path = '/music/custom_posix.flac'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(
        posix_cover.as_deref(),
        Some("/data/user/0/com.lirvelo.app/files/track_covers/1.jpg")
    );

    // 2. Windows-style custom cover under \track_covers\ must also survive re-scan
    insert_or_update(
        "C:\\Music\\custom_win.flac",
        "Track B",
        Some("C:\\Users\\Lirvelo\\track_covers\\2.jpg"),
    );
    insert_or_update(
        "C:\\Music\\custom_win.flac",
        "Track B Updated",
        Some("C:\\Users\\Lirvelo\\covers\\hash.jpg"),
    );
    let win_cover: Option<String> = conn
        .query_row(
            "SELECT cover_path FROM tracks WHERE path = 'C:\\Music\\custom_win.flac'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(
        win_cover.as_deref(),
        Some("C:\\Users\\Lirvelo\\track_covers\\2.jpg")
    );

    // 3. Standard cached cover or NULL should update normally on re-scan
    insert_or_update(
        "/music/standard.flac",
        "Track C",
        Some("/data/user/0/com.lirvelo.app/files/covers/old.jpg"),
    );
    insert_or_update(
        "/music/standard.flac",
        "Track C Updated",
        Some("/data/user/0/com.lirvelo.app/files/covers/new.jpg"),
    );
    let std_cover: Option<String> = conn
        .query_row(
            "SELECT cover_path FROM tracks WHERE path = '/music/standard.flac'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(
        std_cover.as_deref(),
        Some("/data/user/0/com.lirvelo.app/files/covers/new.jpg")
    );
}

#[test]
fn sqlite_shrink_memory_and_passive_checkpoint_are_fast_and_safe_under_concurrent_reads() {
    let dir = std::env::temp_dir().join(format!(
        "lirvelo_shrink_bench_{}_{}",
        std::process::id(),
        now()
    ));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let db_path = dir.join("shrink_bench.sqlite");
    let db_str = db_path.to_string_lossy().to_string();

    {
        let conn = get_connection(&db_str).unwrap();
        let tx = conn.unchecked_transaction().unwrap();
        for i in 0..5000 {
            tx.execute(
                "INSERT INTO tracks (path, title, artist, album, file_modified, file_size, added_at, search_text, norm_artist, norm_album)
                 VALUES (?1, ?2, ?3, ?4, 1, 1024, 1, ?5, 'artist', 'album')",
                params![
                    format!("/music/track_{i}.flac"),
                    format!("Track {i}"),
                    format!("Artist {}", i % 100),
                    format!("Album {}", i % 50),
                    format!("track {i} artist album")
                ],
            )
            .unwrap();
        }
        tx.commit().unwrap();
    }

    let stop = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
    let mut readers = Vec::new();
    for _ in 0..4 {
        let db_clone = db_str.clone();
        let stop_clone = stop.clone();
        readers.push(std::thread::spawn(move || {
            let conn = open_connection(&db_clone).unwrap();
            let mut count_sum = 0i64;
            while !stop_clone.load(Ordering::Relaxed) {
                let count: i64 = conn
                    .query_row("SELECT COUNT(*) FROM tracks", [], |r| r.get(0))
                    .unwrap();
                assert_eq!(count, 5000);
                count_sum += 1;
            }
            count_sum
        }));
    }

    let conn = open_connection(&db_str).unwrap();
    let mut samples_us = Vec::with_capacity(20);
    for _ in 0..20 {
        let start = Instant::now();
        let (busy, _log, _checkpointed) = run_sqlite_idle_maintenance(&conn, true).unwrap();
        assert_eq!(busy, 0);
        samples_us.push(start.elapsed().as_micros() as u64);
    }

    stop.store(true, Ordering::Relaxed);
    let total_reads: i64 = readers.into_iter().map(|h| h.join().unwrap()).sum();
    assert!(total_reads > 0);

    samples_us.sort_unstable();
    let median_us = samples_us[samples_us.len() / 2];
    let max_us = *samples_us.last().unwrap();
    eprintln!(
        "BENCH_2C_SQLITE_MAINT: samples=20 median_us={median_us} max_us={max_us} concurrent_reads={total_reads}"
    );
    assert!(max_us < 100_000, "idle maintenance took {max_us}us");
    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn count_available_tracks_excludes_unavailable_and_counts_available_rows() {
    let dir = std::env::temp_dir().join(format!(
        "lirvelo-count-avail-{}",
        std::time::SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    fs::create_dir_all(&dir).unwrap();
    let db_path = dir.join("lib.db");
    let db_str = db_path.to_string_lossy().to_string();
    initialize_database(db_str.clone()).unwrap();

    {
        let conn = get_connection(&db_str).unwrap();
        conn.execute(
            "INSERT INTO tracks (path, title, file_modified, file_size, added_at, unreadable, unavailable, search_text, norm_artist, norm_album)
             VALUES ('/a.flac', 'A', 1, 100, 1, 0, 0, 'a', '', '')",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO tracks (path, title, file_modified, file_size, added_at, unreadable, unavailable, search_text, norm_artist, norm_album)
             VALUES ('/b.flac', 'B', 1, 100, 1, 1, 0, 'b', '', '')",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO tracks (path, title, file_modified, file_size, added_at, unreadable, unavailable, search_text, norm_artist, norm_album)
             VALUES ('/c.flac', 'C', 1, 100, 1, 0, 1, 'c', '', '')",
            [],
        )
        .unwrap();
    }

    assert_eq!(count_available_tracks(db_str.clone()).unwrap(), 2);

    {
        let conn = get_connection(&db_str).unwrap();
        conn.execute("UPDATE tracks SET unavailable = 1", [])
            .unwrap();
    }
    assert_eq!(count_available_tracks(db_str).unwrap(), 0);
    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn empty_full_scan_marks_existing_tracks_unavailable() {
    let dir = std::env::temp_dir().join(format!(
        "lirvelo-empty-full-scan-{}",
        std::time::SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    fs::create_dir_all(&dir).unwrap();
    let db_path = dir.join("lib.db");
    let db_str = db_path.to_string_lossy().to_string();
    let covers_dir = dir.join("covers");
    initialize_database(db_str.clone()).unwrap();

    {
        let conn = get_connection(&db_str).unwrap();
        conn.execute(
            "INSERT INTO tracks (path, title, file_modified, file_size, added_at, unreadable, unavailable, search_text, norm_artist, norm_album)
             VALUES ('/storage/emulated/0/Music/gone.flac', 'Gone', 1, 100, 1, 0, 0, 'gone', '', '')",
            [],
        )
        .unwrap();
    }
    assert_eq!(count_available_tracks(db_str.clone()).unwrap(), 1);

    let conn = get_connection(&db_str).unwrap();
    let volumes = vec![ScanVolume {
        scope: "/storage/emulated/0".to_string(),
        completed: true,
    }];
    run_incremental_scan(&conn, &covers_dir, Vec::new(), &volumes, |_| Ok(())).unwrap();
    drop(conn);

    assert_eq!(count_available_tracks(db_str.clone()).unwrap(), 0);
    let conn = get_connection(&db_str).unwrap();
    let row_count: i64 = conn
        .query_row("SELECT COUNT(*) FROM tracks", [], |r| r.get(0))
        .unwrap();
    assert_eq!(row_count, 1);
    let _ = fs::remove_dir_all(&dir);
}

fn with_scan_fixture(name: &str, test: impl FnOnce(&Connection, &str, &Path, Vec<MediaPath>)) {
    let root = std::env::temp_dir().join(format!("lirvelo-chunk-{name}-{}", std::process::id()));
    fs::create_dir_all(&root).unwrap();
    let db = root.join("library.db").to_string_lossy().into_owned();
    let conn = get_connection(&db).unwrap();
    let wav = test_wav();
    let items = (0..625)
        .map(|index| {
            let path = root.join(format!("track-{index}.wav"));
            fs::write(&path, &wav).unwrap();
            scan_item(&path)
        })
        .collect();
    test(&conn, &db, &root, items);
    drop(conn);
    get_pool().lock().unwrap().remove(&db);
    get_migrated().lock().unwrap().remove(&db);
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn chunked_scan_commits_visible_batches_and_exact_available_count() {
    with_scan_fixture("complete", |conn, db, root, items| {
        let mut observed = Vec::new();
        let boundary = items[SCAN_CHUNK_SIZE - 1].path.clone();
        let stats = run_incremental_scan(conn, &root.join("covers"), items, &[], |event| {
            if event.current_path == boundary || event.finished {
                // A second pooled connection cannot see uncommitted writes.
                observed.push(count_available_tracks(db.to_owned())?);
            }
            Ok(())
        })
        .unwrap();
        assert!(observed.contains(&(SCAN_CHUNK_SIZE as u32)));
        assert_eq!(observed.last(), Some(&625));
        assert_eq!(
            (stats.total, stats.indexed, stats.unreadable),
            (625, 625, 0)
        );
        let counts: (i64, i64, i64) = conn
            .query_row(
                "SELECT COUNT(*), COUNT(DISTINCT path), SUM(unavailable) FROM tracks",
                [],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .unwrap();
        assert_eq!(counts, (625, 625, 0));
        assert_eq!(count_available_tracks(db.to_owned()).unwrap(), 625);
    });
}

fn seed_missing_track(conn: &Connection) {
    conn.execute(
        "INSERT INTO tracks(path,title,file_modified,added_at) VALUES ('old.wav','Existing',1,1)",
        [],
    )
    .unwrap();
}

fn assert_preserved(conn: &Connection, db: &str) {
    let row: (String, i64) = conn
        .query_row(
            "SELECT title, unavailable FROM tracks WHERE path='old.wav'",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .unwrap();
    assert_eq!(row, ("Existing".into(), 0));
    assert_eq!(
        count_available_tracks(db.to_owned()).unwrap(),
        SCAN_CHUNK_SIZE as u32 + 1
    );
}

#[test]
fn second_chunk_failure_rolls_back_only_that_chunk_and_skips_reconciliation() {
    with_scan_fixture("failure", |conn, db, root, items| {
        seed_missing_track(conn);
        conn.execute_batch("CREATE TEMP TRIGGER reject_track BEFORE INSERT ON tracks
            WHEN NEW.path LIKE '%track-550.wav' BEGIN SELECT RAISE(ABORT,'second chunk failed'); END;").unwrap();
        let mut finished = false;
        let error = run_incremental_scan(conn, &root.join("covers"), items, &[], |event| {
            finished |= event.finished;
            Ok(())
        })
        .unwrap_err();
        assert!(error.contains("second chunk failed"), "{error}");
        assert!(!finished);
        assert_preserved(conn, db);
    });
}

#[test]
fn cancelled_after_first_commit_preserves_existing_tracks() {
    with_scan_fixture("cancel", |conn, db, root, items| {
        seed_missing_track(conn);
        let boundary = items[SCAN_CHUNK_SIZE - 1].path.clone();
        let error = run_incremental_scan(conn, &root.join("covers"), items, &[], |event| {
            assert!(!event.finished);
            if event.current_path == boundary && count_available_tracks(db.to_owned())? > 1 {
                return Err("cancelled".into());
            }
            Ok(())
        })
        .unwrap_err();
        assert_eq!(error, "cancelled");
        assert_preserved(conn, db);
    });
}

#[test]
fn cancellation_at_reconciliation_rolls_back_unavailability_and_deletion() {
    let conn = Connection::open_in_memory().unwrap();
    migrate(&conn).unwrap();
    conn.execute_batch(
        "INSERT INTO tracks(path,title,file_modified,added_at) VALUES
        ('/music/deleted.wav','Missing',1,1), ('/offline/saved.wav','Saved',1,1);",
    )
    .unwrap();
    let error = remove_missing_tracks_with_mount_check(
        &conn,
        &HashSet::from(["/music/seen.wav".to_owned()]),
        &HashSet::new(),
        &[scan_volume(Path::new("/music"), true)],
        |_| true,
        |_| Err(ErrorKind::NotFound.into()),
        || {
            assert!(!conn.is_autocommit());
            let available: i64 = conn
                .query_row(
                    "SELECT COUNT(*) FROM tracks WHERE unavailable=0",
                    [],
                    |row| row.get(0),
                )
                .unwrap();
            assert_eq!(available, 0);
            Err("stream closed".into())
        },
    )
    .unwrap_err();
    assert_eq!(error, "stream closed");
    assert!(conn.is_autocommit());
    let available: i64 = conn
        .query_row(
            "SELECT COUNT(*) FROM tracks WHERE unavailable=0",
            [],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(available, 2);
}

#[test]
fn rename_and_move_keep_user_data() {
    let root = std::env::temp_dir().join(format!("lirvelo-move-{}", std::process::id()));
    let folder = root.join("other");
    fs::create_dir_all(&folder).unwrap();
    let conn = Connection::open_in_memory().unwrap();
    conn.execute_batch("PRAGMA foreign_keys=ON").unwrap();
    migrate(&conn).unwrap();
    let scan = |p: &Path| {
        run_incremental_scan(
            &conn,
            &root.join("covers"),
            vec![scan_item(p)],
            &[scan_volume(&root, true)],
            |_| Ok(()),
        )
        .unwrap()
    };
    let mut path = root.join("one.flac");
    fs::write(&path, b"unique move fixture").unwrap();
    scan(&path);
    conn.execute_batch("INSERT INTO playlists VALUES(1,'Roadtrip',1,1);
        INSERT INTO playlist_entries(playlist_id,position,track_id) VALUES(1,0,1);
        INSERT INTO favorites VALUES(1,4);
        INSERT INTO lyrics(track_id,source,plain,status,fetched_at,last_attempt_at) VALUES(1,'manual','custom','found',10,10);
        INSERT INTO play_stats VALUES(1,7,16);
        INSERT INTO track_metadata_overrides(track_id,cover_edited) VALUES(1,0);
        UPDATE tracks SET title='Edited';").unwrap();
    for next in [root.join("two.flac"), folder.join("two.flac")] {
        fs::rename(&path, &next).unwrap();
        scan(&next);
        assert_eq!(conn.query_row("SELECT count(*) FROM tracks t JOIN favorites f ON f.track_id=t.id
            JOIN playlist_entries p ON p.track_id=t.id JOIN lyrics l ON l.track_id=t.id JOIN play_stats s ON s.track_id=t.id
            JOIN track_metadata_overrides m ON m.track_id=t.id
            WHERE t.id=1 AND t.path=?1 AND t.unavailable=0 AND t.title='Edited' AND l.plain='custom' AND s.play_count=7",
            [scan_item(&next).path],|r| r.get::<_,i64>(0)).unwrap(),1);
        path = next;
    }
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn identical_surviving_legacy_copy_prevents_rename_match() {
    let root = std::env::temp_dir().join(format!("lirvelo-ambiguous-{}", std::process::id()));
    fs::create_dir_all(&root).unwrap();
    let conn = Connection::open_in_memory().unwrap();
    migrate(&conn).unwrap();
    let original = root.join("original.flac");
    let copy = root.join("copy.flac");
    let moved = root.join("moved.flac");
    fs::write(&original, b"same content").unwrap();
    fs::copy(&original, &copy).unwrap();
    let scan = |p: &Path| {
        run_incremental_scan(
            &conn,
            &root.join("covers"),
            vec![scan_item(p), scan_item(&copy)],
            &[scan_volume(&root, true)],
            |_| Ok(()),
        )
        .unwrap()
    };
    scan(&original);
    conn.execute("DELETE FROM scan_fingerprints WHERE track_id=2", [])
        .unwrap();
    fs::rename(&original, &moved).unwrap();
    scan(&moved);
    assert_eq!(
        conn.query_row(
            "SELECT unavailable FROM tracks WHERE id=1 AND path=?1",
            [scan_item(&original).path],
            |r| r.get::<_, i64>(0)
        )
        .unwrap(),
        1
    );
    fs::remove_dir_all(root).unwrap();
}
