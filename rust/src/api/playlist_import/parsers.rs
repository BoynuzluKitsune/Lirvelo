use quick_xml::events::Event;
use quick_xml::Reader;
use serde::Deserialize;
use std::fs::File;
use std::io::{BufRead, BufReader, Read};
use std::path::Path;

pub(crate) const MAX_PLAYLIST_FILE_BYTES: u64 = 10 * 1024 * 1024;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ImportedTrackEntry {
    pub title: String,
    pub artist: String,
    pub album: Option<String>,
    pub duration_ms: Option<i64>,
    pub source_path: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ParsedPlaylist {
    pub name: String,
    pub format: String,
    pub entries: Vec<ImportedTrackEntry>,
    pub warnings: Vec<String>,
}

pub(crate) fn parse_playlist_file(path: &Path) -> Result<ParsedPlaylist, String> {
    let meta = std::fs::metadata(path).map_err(|e| format!("Failed to stat playlist file: {e}"))?;
    if meta.len() > MAX_PLAYLIST_FILE_BYTES {
        return Err(format!(
            "Playlist file exceeds 10 MiB limit ({} bytes)",
            meta.len()
        ));
    }

    let default_name = path
        .file_stem()
        .and_then(|s| s.to_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("Imported Playlist")
        .to_string();

    let ext = path
        .extension()
        .and_then(|s| s.to_str())
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_default();

    let file = File::open(path).map_err(|e| format!("Failed to open playlist file: {e}"))?;
    let limited = file.take(MAX_PLAYLIST_FILE_BYTES + 1);

    match ext.as_str() {
        "csv" => parse_csv_reader(limited, default_name),
        "m3u" | "m3u8" => parse_m3u_reader(BufReader::new(limited), default_name, ext),
        "xspf" => parse_xspf_reader(BufReader::new(limited), default_name),
        "jspf" => parse_jspf_reader(limited, default_name),
        _ => Err(format!("Unsupported playlist format: .{ext}")),
    }
}

/// Strips optional UTF-8 BOM (`0xEF 0xBB 0xBF`) from the start of a reader.
struct BomStripper<R: Read> {
    inner: R,
    checked: bool,
    pending: [u8; 3],
    pending_len: usize,
    pending_pos: usize,
}

impl<R: Read> BomStripper<R> {
    fn new(inner: R) -> Self {
        Self {
            inner,
            checked: false,
            pending: [0; 3],
            pending_len: 0,
            pending_pos: 0,
        }
    }
}

impl<R: Read> Read for BomStripper<R> {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        if !self.checked {
            self.checked = true;
            let mut n = 0;
            while n < 3 {
                let read = self.inner.read(&mut self.pending[n..])?;
                if read == 0 {
                    break;
                }
                n += read;
            }
            if n == 3 && self.pending == [0xEF, 0xBB, 0xBF] {
                self.pending_len = 0;
            } else {
                self.pending_len = n;
            }
        }

        if self.pending_pos < self.pending_len {
            let avail = self.pending_len - self.pending_pos;
            let to_copy = avail.min(buf.len());
            buf[..to_copy]
                .copy_from_slice(&self.pending[self.pending_pos..self.pending_pos + to_copy]);
            self.pending_pos += to_copy;
            return Ok(to_copy);
        }

        self.inner.read(buf)
    }
}

pub(crate) fn parse_csv_reader<R: Read>(
    reader: R,
    default_name: String,
) -> Result<ParsedPlaylist, String> {
    let mut csv_reader = csv::ReaderBuilder::new()
        .flexible(true)
        .from_reader(BomStripper::new(reader));

    let headers = csv_reader
        .byte_headers()
        .map_err(|e| format!("Failed to read CSV headers: {e}"))?
        .clone();

    let mut title_idx = None;
    let mut artist_idx = None;
    let mut album_idx = None;
    let mut duration_idx = None;

    for (i, raw) in headers.iter().enumerate() {
        let h = String::from_utf8_lossy(raw).trim().to_ascii_lowercase();
        match h.as_str() {
            "track name" | "title" | "track" | "name" => {
                if title_idx.is_none() {
                    title_idx = Some(i);
                }
            }
            "artist name(s)" | "artist" | "artist name" | "artists" => {
                if artist_idx.is_none() {
                    artist_idx = Some(i);
                }
            }
            "album name" | "album" => {
                if album_idx.is_none() {
                    album_idx = Some(i);
                }
            }
            "duration (ms)" | "duration_ms" | "duration" if duration_idx.is_none() => {
                duration_idx = Some(i);
            }
            _ => {}
        }
    }

    if title_idx.is_none() {
        return Err("CSV missing required Title / Track Name column".to_string());
    }

    let mut entries = Vec::new();
    let mut warnings = Vec::new();
    let mut record = csv::ByteRecord::new();

    while csv_reader
        .read_byte_record(&mut record)
        .map_err(|e| format!("CSV parse error: {e}"))?
    {
        let title = title_idx
            .and_then(|i| record.get(i))
            .map(|b| String::from_utf8_lossy(b).trim().to_string())
            .unwrap_or_default();
        if title.is_empty() {
            continue;
        }

        let artist = artist_idx
            .and_then(|i| record.get(i))
            .map(|b| String::from_utf8_lossy(b).trim().to_string())
            .unwrap_or_default();

        let album = album_idx
            .and_then(|i| record.get(i))
            .map(|b| String::from_utf8_lossy(b).trim().to_string())
            .filter(|s| !s.is_empty());

        let duration_ms = duration_idx
            .and_then(|i| record.get(i))
            .and_then(|b| String::from_utf8_lossy(b).trim().parse::<i64>().ok())
            .filter(|&d| d > 0);

        entries.push(ImportedTrackEntry {
            title,
            artist,
            album,
            duration_ms,
            source_path: None,
        });
    }

    if entries.is_empty() {
        warnings.push("No track rows found in CSV".to_string());
    }

    Ok(ParsedPlaylist {
        name: default_name,
        format: "csv".to_string(),
        entries,
        warnings,
    })
}

pub(crate) fn parse_m3u_reader<R: BufRead>(
    mut reader: R,
    default_name: String,
    ext: String,
) -> Result<ParsedPlaylist, String> {
    let mut entries = Vec::new();
    let mut warnings = Vec::new();
    let mut line = String::new();
    let mut pending_extinf: Option<(Option<i64>, String, String)> = None;
    let mut playlist_name = default_name;

    loop {
        line.clear();
        let n = reader
            .read_line(&mut line)
            .map_err(|e| format!("Failed to read M3U line: {e}"))?;
        if n == 0 {
            break;
        }
        let trimmed = line.trim().trim_start_matches('\u{FEFF}');
        if trimmed.is_empty() {
            continue;
        }

        if let Some(rest) = trimmed.strip_prefix("#PLAYLIST:") {
            let name = rest.trim();
            if !name.is_empty() {
                playlist_name = name.to_string();
            }
            continue;
        }

        if let Some(rest) = trimmed.strip_prefix("#EXTINF:") {
            pending_extinf = Some(parse_extinf(rest));
            continue;
        }

        if trimmed.starts_with('#') {
            continue;
        }

        let (duration_ms, artist, title) = match pending_extinf.take() {
            Some((dur, art, tit)) if !tit.is_empty() => (dur, art, tit),
            Some((dur, _, _)) => {
                let fallback_title = Path::new(trimmed)
                    .file_stem()
                    .and_then(|s| s.to_str())
                    .unwrap_or(trimmed)
                    .to_string();
                (dur, String::new(), fallback_title)
            }
            None => {
                let fallback_title = Path::new(trimmed)
                    .file_stem()
                    .and_then(|s| s.to_str())
                    .unwrap_or(trimmed)
                    .to_string();
                (None, String::new(), fallback_title)
            }
        };

        entries.push(ImportedTrackEntry {
            title,
            artist,
            album: None,
            duration_ms,
            source_path: Some(trimmed.to_string()),
        });
    }

    if entries.is_empty() {
        warnings.push("No media entries found in M3U playlist".to_string());
    }

    Ok(ParsedPlaylist {
        name: playlist_name,
        format: ext,
        entries,
        warnings,
    })
}

fn parse_extinf(rest: &str) -> (Option<i64>, String, String) {
    let (dur_part, label_part) = match rest.split_once(',') {
        Some((d, l)) => (d.trim(), l.trim()),
        None => (rest.trim(), ""),
    };
    let duration_ms = dur_part
        .parse::<f64>()
        .ok()
        .filter(|&s| s > 0.0)
        .map(|s| (s * 1000.0).round() as i64);

    if let Some((artist, title)) = label_part.split_once(" - ") {
        (
            duration_ms,
            artist.trim().to_string(),
            title.trim().to_string(),
        )
    } else {
        (duration_ms, String::new(), label_part.to_string())
    }
}

pub(crate) fn parse_xspf_reader<R: BufRead>(
    reader: R,
    default_name: String,
) -> Result<ParsedPlaylist, String> {
    let mut xml = Reader::from_reader(reader);
    xml.config_mut().trim_text(true);

    let mut buf = Vec::with_capacity(4096);
    let mut playlist_name = default_name;
    let mut entries = Vec::new();
    let mut warnings = Vec::new();

    let mut in_track = false;
    let mut current_tag: Option<String> = None;
    let mut cur_title = String::new();
    let mut cur_artist = String::new();
    let mut cur_album = String::new();
    let mut cur_duration: Option<i64> = None;
    let mut cur_location = String::new();

    loop {
        buf.clear();
        match xml.read_event_into(&mut buf) {
            Ok(Event::Start(e)) => {
                let name = String::from_utf8_lossy(e.local_name().as_ref()).to_ascii_lowercase();
                if name == "track" {
                    in_track = true;
                    cur_title.clear();
                    cur_artist.clear();
                    cur_album.clear();
                    cur_duration = None;
                    cur_location.clear();
                } else {
                    current_tag = Some(name);
                }
            }
            Ok(Event::Text(e)) => {
                if let Some(tag) = current_tag.as_deref() {
                    let text = e
                        .unescape()
                        .map(|c| c.into_owned())
                        .unwrap_or_else(|_| String::from_utf8_lossy(e.as_ref()).into_owned());
                    if in_track {
                        match tag {
                            "title" => cur_title.push_str(&text),
                            "creator" => cur_artist.push_str(&text),
                            "album" => cur_album.push_str(&text),
                            "duration" => {
                                cur_duration = text.trim().parse::<i64>().ok().filter(|&d| d > 0);
                            }
                            "location" => cur_location.push_str(&text),
                            _ => {}
                        }
                    } else if tag == "title" && !text.trim().is_empty() {
                        playlist_name = text.trim().to_string();
                    }
                }
            }
            Ok(Event::End(e)) => {
                let name = String::from_utf8_lossy(e.local_name().as_ref()).to_ascii_lowercase();
                if name == "track" && in_track {
                    in_track = false;
                    let title = cur_title.trim().to_string();
                    let source_path =
                        (!cur_location.trim().is_empty()).then(|| cur_location.trim().to_string());
                    if !title.is_empty() || source_path.is_some() {
                        let resolved_title = if title.is_empty() {
                            source_path
                                .as_deref()
                                .and_then(|p| Path::new(p).file_stem()?.to_str())
                                .unwrap_or("Unknown")
                                .to_string()
                        } else {
                            title
                        };
                        entries.push(ImportedTrackEntry {
                            title: resolved_title,
                            artist: cur_artist.trim().to_string(),
                            album: (!cur_album.trim().is_empty())
                                .then(|| cur_album.trim().to_string()),
                            duration_ms: cur_duration,
                            source_path,
                        });
                    }
                }
                current_tag = None;
            }
            Ok(Event::Eof) => break,
            Err(e) => return Err(format!("XSPF XML parse error: {e}")),
            _ => {}
        }
    }

    if entries.is_empty() {
        warnings.push("No tracks found in XSPF playlist".to_string());
    }

    Ok(ParsedPlaylist {
        name: playlist_name,
        format: "xspf".to_string(),
        entries,
        warnings,
    })
}

#[derive(Deserialize)]
struct JspfRoot {
    playlist: JspfPlaylist,
}

#[derive(Deserialize)]
struct JspfPlaylist {
    title: Option<String>,
    #[serde(default)]
    track: Vec<JspfTrack>,
}

#[derive(Deserialize)]
struct JspfTrack {
    title: Option<String>,
    creator: Option<String>,
    album: Option<String>,
    duration: Option<i64>,
    location: Option<serde_json::Value>,
}

pub(crate) fn parse_jspf_reader<R: Read>(
    reader: R,
    default_name: String,
) -> Result<ParsedPlaylist, String> {
    let root: JspfRoot =
        serde_json::from_reader(reader).map_err(|e| format!("JSPF JSON parse error: {e}"))?;

    let name = root
        .playlist
        .title
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or(default_name);

    let mut entries = Vec::with_capacity(root.playlist.track.len());
    for t in root.playlist.track {
        let title = t.title.unwrap_or_default().trim().to_string();
        if title.is_empty() {
            continue;
        }
        let source_path = match t.location {
            Some(serde_json::Value::String(s)) if !s.trim().is_empty() => {
                Some(s.trim().to_string())
            }
            Some(serde_json::Value::Array(arr)) => arr
                .into_iter()
                .find_map(|v| v.as_str().map(|s| s.trim().to_string()))
                .filter(|s| !s.is_empty()),
            _ => None,
        };
        entries.push(ImportedTrackEntry {
            title,
            artist: t.creator.unwrap_or_default().trim().to_string(),
            album: t
                .album
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty()),
            duration_ms: t.duration.filter(|&d| d > 0),
            source_path,
        });
    }

    let mut warnings = Vec::new();
    if entries.is_empty() {
        warnings.push("No tracks found in JSPF playlist".to_string());
    }

    Ok(ParsedPlaylist {
        name,
        format: "jspf".to_string(),
        entries,
        warnings,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    #[test]
    fn csv_parses_exportify_with_utf8_bom_and_quoted_commas() {
        let mut raw = vec![0xEF, 0xBB, 0xBF];
        raw.extend_from_slice(
            b"Track Name,Artist Name(s),Album Name,Duration (ms)\n\"Hello, World\",\"Artist A, Artist B\",\"Album, Vol. 1\",215000\n",
        );
        let parsed = parse_csv_reader(&raw[..], "Test".to_string()).unwrap();
        assert_eq!(parsed.entries.len(), 1);
        assert_eq!(parsed.entries[0].title, "Hello, World");
        assert_eq!(parsed.entries[0].artist, "Artist A, Artist B");
        assert_eq!(parsed.entries[0].album.as_deref(), Some("Album, Vol. 1"));
        assert_eq!(parsed.entries[0].duration_ms, Some(215000));
    }

    #[test]
    fn csv_rejects_files_over_10_mib() {
        let dir = std::env::temp_dir();
        let path = dir.join("lirvelo_oversize_test.csv");
        {
            let mut f = File::create(&path).unwrap();
            f.set_len(MAX_PLAYLIST_FILE_BYTES + 1).unwrap();
            f.flush().unwrap();
        }
        let err = parse_playlist_file(&path).unwrap_err();
        let _ = std::fs::remove_file(&path);
        assert!(err.contains("10 MiB"));
    }

    #[test]
    fn m3u8_parses_extinf_and_bare_paths() {
        let data = "#EXTM3U\n#PLAYLIST:Roadtrip\n#EXTINF:180,Daft Punk - Harder Better Faster\n/music/daft.flac\n/music/bare_song.mp3\n";
        let parsed =
            parse_m3u_reader(data.as_bytes(), "Fallback".to_string(), "m3u8".to_string()).unwrap();
        assert_eq!(parsed.name, "Roadtrip");
        assert_eq!(parsed.entries.len(), 2);
        assert_eq!(parsed.entries[0].artist, "Daft Punk");
        assert_eq!(parsed.entries[0].title, "Harder Better Faster");
        assert_eq!(parsed.entries[0].duration_ms, Some(180_000));
        assert_eq!(parsed.entries[1].title, "bare_song");
        assert_eq!(
            parsed.entries[1].source_path.as_deref(),
            Some("/music/bare_song.mp3")
        );
    }

    #[test]
    fn xspf_parses_stax_streams() {
        let xml = r#"<?xml version="1.0" encoding="UTF-8"?>
<playlist version="1" xmlns="http://xspf.org/ns/0/">
  <title>Chill Mix</title>
  <trackList>
    <track>
      <title>Nuvole Bianche</title>
      <creator>Ludovico Einaudi</creator>
      <album>Una Mattina</album>
      <duration>357000</duration>
      <location>file:///music/nuvole.flac</location>
    </track>
  </trackList>
</playlist>"#;
        let parsed = parse_xspf_reader(xml.as_bytes(), "Fallback".to_string()).unwrap();
        assert_eq!(parsed.name, "Chill Mix");
        assert_eq!(parsed.entries.len(), 1);
        assert_eq!(parsed.entries[0].title, "Nuvole Bianche");
        assert_eq!(parsed.entries[0].artist, "Ludovico Einaudi");
        assert_eq!(parsed.entries[0].duration_ms, Some(357000));
    }

    #[test]
    fn jspf_parses_json_schema() {
        let json = r#"{
  "playlist": {
    "title": "JSPF Mix",
    "track": [
      {
        "title": "Midnight City",
        "creator": "M83",
        "album": "Hurry Up, We're Dreaming",
        "duration": 243000,
        "location": ["/music/m83.mp3"]
      }
    ]
  }
}"#;
        let parsed = parse_jspf_reader(json.as_bytes(), "Fallback".to_string()).unwrap();
        assert_eq!(parsed.name, "JSPF Mix");
        assert_eq!(parsed.entries.len(), 1);
        assert_eq!(parsed.entries[0].title, "Midnight City");
        assert_eq!(parsed.entries[0].artist, "M83");
        assert_eq!(
            parsed.entries[0].source_path.as_deref(),
            Some("/music/m83.mp3")
        );
    }
}
