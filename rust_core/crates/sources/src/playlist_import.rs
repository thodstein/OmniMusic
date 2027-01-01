//! All-service playlist importer: M3U/M3U8, CSV, JSON, plain "Artist - Title" text and deep-link
//! parsers for Spotify, Yandex Music, VK, Zvuk, Apple Music, YouTube Music, SoundCloud, Deezer.

use core_models::{CanonicalTrack, ImportEntry, ImportParseResult, RadioStation};
use serde_json::Value;

/// Exports a playlist to M3U8, JSON or CSV (safe for re-import; never embeds stream URLs).
pub fn export_playlist(
    name: &str,
    tracks: &[CanonicalTrack],
    format: &str,
) -> Result<String, String> {
    match format.trim().to_ascii_lowercase().as_str() {
        "m3u" | "m3u8" => Ok(export_m3u(name, tracks)),
        "json" => Ok(export_json(name, tracks)),
        "csv" => Ok(export_csv(tracks)),
        other => Err(format!("unsupported playlist export format: {other}")),
    }
}

pub fn export_m3u(name: &str, tracks: &[CanonicalTrack]) -> String {
    let mut out = String::from("#EXTM3U\n");
    if !name.trim().is_empty() {
        out.push_str(&format!("#PLAYLIST:{}\n", single_line(name)));
    }
    for track in tracks {
        let seconds: i64 = if track.duration_ms > 0 {
            (track.duration_ms / 1000) as i64
        } else {
            -1
        };
        let artist = track.artists.join(", ");
        let display = if artist.is_empty() {
            single_line(&track.title)
        } else {
            format!("{} - {}", single_line(&artist), single_line(&track.title))
        };
        out.push_str(&format!("#EXTINF:{seconds},{display}\n"));
        if let Some(album) = track
            .album
            .as_deref()
            .filter(|album| !album.trim().is_empty())
        {
            out.push_str(&format!("#EXTALB:{}\n", single_line(album)));
        }
        let location = match track
            .local_path
            .as_deref()
            .filter(|path| !path.trim().is_empty())
        {
            Some(path) => path.to_string(),
            None => format!("omnimusic://track/{}", track.id),
        };
        out.push_str(&location);
        out.push('\n');
    }
    out
}

pub fn export_json(name: &str, tracks: &[CanonicalTrack]) -> String {
    let entries: Vec<Value> = tracks
        .iter()
        .map(|track| {
            serde_json::json!({
                "id": track.id,
                "title": track.title,
                "artist": track.artists.join(", "),
                "artists": track.artists,
                "album": track.album,
                "duration_ms": track.duration_ms,
                "isrc": track.isrc,
                "youtube": track.source_hints.get("youtube"),
            })
        })
        .collect();
    serde_json::to_string_pretty(&serde_json::json!({
        "schema_version": 1,
        "name": name,
        "tracks": entries
    }))
    .unwrap_or_else(|_| "{}".into())
}

pub fn export_csv(tracks: &[CanonicalTrack]) -> String {
    let mut out = String::from("artist,title,album,duration_ms,isrc\n");
    for track in tracks {
        out.push_str(&format!(
            "{},{},{},{},{}\n",
            csv_cell(&track.artists.join(", ")),
            csv_cell(&track.title),
            csv_cell(track.album.as_deref().unwrap_or("")),
            track.duration_ms,
            csv_cell(track.isrc.as_deref().unwrap_or("")),
        ));
    }
    out
}

fn csv_cell(value: &str) -> String {
    if value.contains([',', '"', '\n', '\r', ';']) {
        format!("\"{}\"", value.replace('"', "\"\""))
    } else {
        value.to_string()
    }
}

fn single_line(value: &str) -> String {
    value.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Exports saved radio stations as M3U (radio stream URLs are the documented exception).
pub fn export_radio_m3u(stations: &[RadioStation]) -> String {
    let mut out = String::from("#EXTM3U\n");
    for station in stations {
        let name = single_line(&station.name);
        out.push_str(&format!(
            "#EXTINF:-1,{}{}\n{}\n",
            name,
            if station.country_code.is_empty() || station.country_code == "XX" {
                String::new()
            } else {
                format!(" [{}]", single_line(&station.country_code))
            },
            station.stream_url.trim()
        ));
    }
    out
}

/// Auto-detects the playlist format and parses entries.
pub fn parse_import_input(input: &str, source_hint: Option<&str>) -> ImportParseResult {
    let trimmed = input.trim().trim_start_matches('\u{feff}');
    let lower = trimmed.to_ascii_lowercase();
    if trimmed.is_empty() {
        return ImportParseResult {
            source: source_hint.unwrap_or("empty").into(),
            playlist_name: None,
            entries: Vec::new(),
        };
    }
    if lower.contains("#extm3u") || lower.lines().any(|l| l.trim_start().starts_with("#EXTINF")) {
        return parse_m3u(trimmed, source_hint.unwrap_or("m3u"));
    }
    if trimmed.starts_with('{') || trimmed.starts_with('[') {
        if let Ok(value) = serde_json::from_str::<Value>(trimmed) {
            return parse_json_import(&value, source_hint.unwrap_or("json"));
        }
    }
    if looks_like_csv(trimmed) {
        return parse_csv(trimmed, source_hint.unwrap_or("csv"));
    }
    parse_plain_text(trimmed, source_hint.unwrap_or("text"))
}

fn looks_like_csv(input: &str) -> bool {
    let first = input.lines().next().unwrap_or("").to_ascii_lowercase();
    (first.contains("artist")
        && first.contains("title")
        && (first.contains(',') || first.contains(';')))
        || (input.lines().count() > 1
            && input.lines().all(|l| l.matches(',').count() >= 1)
            && input.lines().take(3).any(|l| l.contains(',')))
}

/// Parses M3U/M3U8 entries using `#EXTINF:<seconds>,<artist> - <title>` metadata when present.
pub fn parse_m3u(input: &str, source: &str) -> ImportParseResult {
    let mut entries = Vec::new();
    let mut pending: Option<ImportEntry> = None;
    for line in input.lines() {
        let line = line.trim();
        if let Some(info) = line.strip_prefix("#EXTINF:") {
            let body = info.split_once(',').map(|x| x.1).unwrap_or("").trim();
            let duration_s = info
                .split(',')
                .next()
                .and_then(|d| d.trim().parse::<f64>().ok())
                .filter(|d| *d > 0.0);
            let (artist, title) = split_artist_title(body);
            pending = Some(ImportEntry {
                artist,
                title,
                album: None,
                duration_ms: duration_s.map(|s| (s * 1000.0) as u64),
                isrc: None,
                source_hint: None,
            });
        } else if !line.is_empty() && !line.starts_with('#') {
            if let Some(mut entry) = pending.take() {
                // Keep only the path tail, never a full URL (import hints are non-persistent anyway).
                entry.source_hint = Some(path_tail_hint(line));
                entries.push(entry);
            } else {
                let name = line
                    .rsplit('/')
                    .next()
                    .unwrap_or(line)
                    .trim_end_matches(".mp3")
                    .trim_end_matches(".flac");
                let (artist, title) = split_artist_title(name);
                entries.push(ImportEntry {
                    artist,
                    title,
                    album: None,
                    duration_ms: None,
                    isrc: None,
                    source_hint: Some(path_tail_hint(line)),
                });
            }
        }
    }
    ImportParseResult {
        source: source.into(),
        playlist_name: None,
        entries,
    }
}

fn path_tail_hint(line: &str) -> String {
    line.rsplit('/').next().unwrap_or(line).to_string()
}

fn split_artist_title(raw: &str) -> (String, String) {
    let cleaned = raw.trim();
    if let Some((artist, title)) = cleaned.split_once(" - ") {
        (artist.trim().to_string(), title.trim().to_string())
    } else {
        (String::new(), cleaned.to_string())
    }
}

/// Parses CSV with optional header (`artist,title,album,duration_ms,isrc`) or `Artist,Title`.
pub fn parse_csv(input: &str, source: &str) -> ImportParseResult {
    let rows = input.lines().map(parse_csv_line).collect::<Vec<_>>();
    if rows.is_empty() {
        return ImportParseResult {
            source: source.into(),
            playlist_name: None,
            entries: Vec::new(),
        };
    }
    let header = rows[0]
        .iter()
        .map(|h| h.trim().to_ascii_lowercase())
        .collect::<Vec<_>>();
    let has_header = header.iter().any(|h| {
        matches!(
            h.as_str(),
            "artist" | "title" | "track" | "song" | "album" | "isrc" | "duration" | "duration_ms"
        )
    });
    let col = |name: &str| header.iter().position(|h| h == name);
    let artist_col = col("artist").or_else(|| col("artists"));
    let title_col = col("title")
        .or_else(|| col("track"))
        .or_else(|| col("song"));
    let album_col = col("album");
    let dur_ms_col = col("duration_ms");
    let dur_sec_col = col("duration");
    let isrc_col = col("isrc");
    let data_rows = if has_header { &rows[1..] } else { &rows[..] };
    let mut entries = Vec::new();
    for row in data_rows {
        if row.iter().all(|c| c.trim().is_empty()) {
            continue;
        }
        let (artist, title) = if let (Some(ac), Some(tc)) = (artist_col, title_col) {
            (
                row.get(ac).cloned().unwrap_or_default().trim().to_string(),
                row.get(tc).cloned().unwrap_or_default().trim().to_string(),
            )
        } else if row.len() >= 2 {
            (row[0].trim().to_string(), row[1].trim().to_string())
        } else {
            let (a, t) = split_artist_title(&row[0]);
            (a, t)
        };
        if title.is_empty() {
            continue;
        }
        let duration_ms = if let Some(c) = dur_ms_col {
            row.get(c)
                .and_then(|v| v.trim().parse::<f64>().ok())
                .map(|d| d as u64)
        } else {
            dur_sec_col
                .and_then(|c| row.get(c))
                .and_then(|v| v.trim().parse::<f64>().ok())
                .map(|d| (d * 1000.0) as u64)
        };
        entries.push(ImportEntry {
            artist,
            title,
            album: album_col
                .and_then(|c| row.get(c))
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty()),
            duration_ms,
            isrc: isrc_col
                .and_then(|c| row.get(c))
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty()),
            source_hint: None,
        });
    }
    ImportParseResult {
        source: source.into(),
        playlist_name: None,
        entries,
    }
}

fn parse_csv_line(line: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut current = String::new();
    let mut in_quotes = false;
    let mut chars = line.chars().peekable();
    while let Some(ch) = chars.next() {
        match ch {
            '"' => {
                if in_quotes && chars.peek() == Some(&'"') {
                    current.push('"');
                    chars.next();
                } else {
                    in_quotes = !in_quotes;
                }
            }
            ',' | ';' | '\t' if !in_quotes => {
                out.push(std::mem::take(&mut current));
            }
            _ => current.push(ch),
        }
    }
    out.push(current);
    out
}

/// Parses common playlist JSON shapes (own export, Spotify/YouTube-like arrays, text-only).
pub fn parse_json_import(value: &Value, source: &str) -> ImportParseResult {
    let playlist_name = value
        .get("name")
        .or_else(|| value.get("title"))
        .or_else(|| value.get("playlistName"))
        .and_then(Value::as_str)
        .map(ToOwned::to_owned);
    let items = value
        .get("tracks")
        .or_else(|| value.get("items"))
        .or_else(|| value.get("songs"))
        .or_else(|| value.get("entries"))
        .and_then(Value::as_array)
        .or_else(|| value.as_array());
    let mut entries = Vec::new();
    if let Some(items) = items {
        for item in items {
            let track = item.get("track").unwrap_or(item);
            let title = track
                .get("title")
                .or_else(|| track.get("name"))
                .or_else(|| track.get("trackName"))
                .and_then(Value::as_str)
                .unwrap_or_default()
                .trim()
                .to_string();
            if title.is_empty() {
                // Plain string array entries like "Artist - Title".
                if let Some(line) = item.as_str() {
                    let (artist, title) = split_artist_title(line);
                    if !title.is_empty() {
                        entries.push(ImportEntry {
                            artist,
                            title,
                            album: None,
                            duration_ms: None,
                            isrc: None,
                            source_hint: None,
                        });
                    }
                }
                continue;
            }
            let artist = track
                .get("artist")
                .or_else(|| track.get("artistName"))
                .and_then(Value::as_str)
                .map(ToOwned::to_owned)
                .or_else(|| {
                    track.get("artists").and_then(Value::as_array).map(|arr| {
                        arr.iter()
                            .filter_map(|a| {
                                a.as_str().map(ToOwned::to_owned).or_else(|| {
                                    a.get("name").and_then(Value::as_str).map(ToOwned::to_owned)
                                })
                            })
                            .collect::<Vec<_>>()
                            .join(", ")
                    })
                })
                .unwrap_or_default();
            let duration_ms = track
                .get("duration_ms")
                .and_then(Value::as_u64)
                .or_else(|| {
                    track
                        .get("duration")
                        .and_then(Value::as_f64)
                        .map(|d| (d * 1000.0) as u64)
                });
            entries.push(ImportEntry {
                artist,
                title,
                album: track
                    .get("album")
                    .and_then(|a| a.as_str().or_else(|| a.get("name").and_then(Value::as_str)))
                    .map(ToOwned::to_owned),
                duration_ms,
                isrc: track
                    .get("isrc")
                    .and_then(Value::as_str)
                    .map(ToOwned::to_owned),
                source_hint: track
                    .get("id")
                    .or_else(|| track.get("source_hint"))
                    .and_then(|v| v.as_str())
                    .map(ToOwned::to_owned),
            });
        }
    }
    ImportParseResult {
        source: source.into(),
        playlist_name,
        entries,
    }
}

/// Parses `Artist - Title` plain text lines.
pub fn parse_plain_text(input: &str, source: &str) -> ImportParseResult {
    let entries = input
        .lines()
        .filter_map(|line| {
            let line = line.trim();
            if line.is_empty() || line.starts_with('#') {
                return None;
            }
            let (artist, title) = split_artist_title(line);
            if title.is_empty() {
                return None;
            }
            Some(ImportEntry {
                artist,
                title,
                album: None,
                duration_ms: None,
                isrc: None,
                source_hint: None,
            })
        })
        .collect();
    ImportParseResult {
        source: source.into(),
        playlist_name: None,
        entries,
    }
}

/// Recognizes public deep links from supported services.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeepLink {
    pub service: String,
    pub kind: String,
    pub id: String,
}

pub fn parse_deep_link(url: &str) -> Option<DeepLink> {
    let lower = url.trim().to_ascii_lowercase();
    let host = lower
        .split("://")
        .nth(1)
        .unwrap_or(&lower)
        .split('/')
        .next()
        .unwrap_or("");
    let path = lower
        .split("://")
        .nth(1)
        .and_then(|r| r.split_once('/').map(|(_, p)| p))
        .unwrap_or("");
    let clean_id = |raw: &str| -> String {
        raw.split(['?', '#', '&'])
            .next()
            .unwrap_or(raw)
            .trim_matches('/')
            .to_string()
    };
    if host.ends_with("spotify.com") {
        if let Some(rest) = path.strip_prefix("track/") {
            return Some(DeepLink {
                service: "spotify".into(),
                kind: "track".into(),
                id: clean_id(rest),
            });
        }
        if let Some((kind, rest)) = path.split_once('/') {
            if matches!(kind, "playlist" | "album" | "artist") {
                return Some(DeepLink {
                    service: "spotify".into(),
                    kind: kind.into(),
                    id: clean_id(rest),
                });
            }
        }
    }
    if host.contains("music.youtube.com") || host.contains("youtube.com") || host == "youtu.be" {
        if let Some(v) = query_param(url, "v") {
            return Some(DeepLink {
                service: "youtube".into(),
                kind: "track".into(),
                id: v,
            });
        }
        if let Some(list) = query_param(url, "list") {
            return Some(DeepLink {
                service: "youtube".into(),
                kind: "playlist".into(),
                id: list,
            });
        }
        if host == "youtu.be" {
            let id = clean_id(path);
            if !id.is_empty() {
                return Some(DeepLink {
                    service: "youtube".into(),
                    kind: "track".into(),
                    id,
                });
            }
        }
    }
    if host.contains("music.yandex") || host.contains("yandex.ru") {
        let yandex_path = path
            .strip_prefix("music/")
            .or_else(|| path.strip_prefix("music"))
            .unwrap_or(path);
        if let Some((kind, rest)) = yandex_path.split_once('/') {
            if matches!(kind, "track" | "album" | "playlist" | "artist") {
                return Some(DeepLink {
                    service: "yandex".into(),
                    kind: kind.into(),
                    id: clean_id(rest),
                });
            }
        }
    }
    if host.ends_with("vk.com") || host.ends_with("vk.ru") {
        if let Some(rest) = path.strip_prefix("audio") {
            let id = rest
                .trim_start_matches('/')
                .split('?')
                .next()
                .unwrap_or("")
                .to_string();
            if !id.is_empty() {
                return Some(DeepLink {
                    service: "vk".into(),
                    kind: if id.contains("playlist") {
                        "playlist"
                    } else {
                        "track"
                    }
                    .into(),
                    id,
                });
            }
        }
        if let Some(rest) = path.strip_prefix("music/playlist/") {
            return Some(DeepLink {
                service: "vk".into(),
                kind: "playlist".into(),
                id: clean_id(rest),
            });
        }
    }
    if host.ends_with("music.apple.com") {
        let parts: Vec<&str> = path.split('/').filter(|p| !p.is_empty()).collect();
        if let Some(kind_idx) = parts
            .iter()
            .position(|p| matches!(*p, "song" | "album" | "playlist"))
        {
            if let Some(id) = parts.get(kind_idx + 1) {
                return Some(DeepLink {
                    service: "apple".into(),
                    kind: parts[kind_idx].into(),
                    id: clean_id(id),
                });
            }
        }
    }
    if host.ends_with("soundcloud.com") {
        let parts: Vec<&str> = path.split('/').filter(|p| !p.is_empty()).collect();
        if let Some(sets_idx) = parts.iter().position(|p| *p == "sets") {
            if let Some(id) = parts.get(sets_idx + 1) {
                return Some(DeepLink {
                    service: "soundcloud".into(),
                    kind: "playlist".into(),
                    id: clean_id(id),
                });
            }
        } else if parts.len() == 2 {
            return Some(DeepLink {
                service: "soundcloud".into(),
                kind: "track".into(),
                id: format!("{}/{}", parts[0], clean_id(parts[1])),
            });
        }
    }
    if host.ends_with("deezer.com") {
        if let Some((kind, rest)) = path.split_once('/') {
            if matches!(kind, "track" | "album" | "playlist" | "artist") {
                return Some(DeepLink {
                    service: "deezer".into(),
                    kind: kind.into(),
                    id: clean_id(rest),
                });
            }
        }
    }
    if host.ends_with("zvuk.com") {
        if let Some((kind, rest)) = path.split_once('/') {
            if matches!(kind, "track" | "release" | "playlist") {
                return Some(DeepLink {
                    service: "zvuk".into(),
                    kind: kind.into(),
                    id: clean_id(rest),
                });
            }
        }
    }
    if let Some(link) = crate::service_import::detect_service_link(url) {
        if link.kind != "redirect" {
            let service = match link.service {
                crate::service_import::ImportService::Spotify => "spotify",
                crate::service_import::ImportService::AppleMusic => "apple",
                crate::service_import::ImportService::Deezer => "deezer",
                crate::service_import::ImportService::Tidal => "tidal",
                crate::service_import::ImportService::AmazonMusic => "amazon",
            };
            return Some(DeepLink {
                service: service.into(),
                kind: link.kind,
                id: link.id,
            });
        }
    }
    None
}

fn query_param(url: &str, key: &str) -> Option<String> {
    let query = url.split_once('?')?.1.split('#').next()?;
    for pair in query.split('&') {
        if let Some((k, v)) = pair.split_once('=') {
            if k.eq_ignore_ascii_case(key) && !v.is_empty() {
                return Some(v.to_string());
            }
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn parses_m3u_csv_json_and_text() {
        let m3u = "#EXTM3U\n#EXTINF:320,Daft Punk - One More Time\nhttp://stream.example/one.mp3\n#EXTINF:200,Artist - Title\nhttps://stream.example/two.flac\n";
        let result = parse_import_input(m3u, None);
        assert_eq!(result.source, "m3u");
        assert_eq!(result.entries.len(), 2);
        assert_eq!(result.entries[0].artist, "Daft Punk");
        assert_eq!(result.entries[0].title, "One More Time");
        assert_eq!(result.entries[0].duration_ms, Some(320_000));
        assert!(!result.entries[0]
            .source_hint
            .as_ref()
            .unwrap()
            .contains("://"));

        let csv = "artist,title,album,duration_ms,isrc\nQueen,Bohemian Rhapsody,A Night at the Opera,355000,GBUM71029604\n";
        let csv_result = parse_import_input(csv, None);
        assert_eq!(csv_result.source, "csv");
        assert_eq!(csv_result.entries[0].title, "Bohemian Rhapsody");
        assert_eq!(csv_result.entries[0].duration_ms, Some(355_000));
        assert_eq!(csv_result.entries[0].isrc.as_deref(), Some("GBUM71029604"));

        let json_input = json!({
            "name": "My Mix",
            "tracks": [
                {"title": "Song A", "artist": "X", "duration_ms": 180000},
                {"track": {"name": "Song B", "artists": [{"name": "Y"}]}},
                "Z - Song C"
            ]
        })
        .to_string();
        let json_result = parse_import_input(&json_input, None);
        assert_eq!(json_result.playlist_name.as_deref(), Some("My Mix"));
        assert_eq!(json_result.entries.len(), 3);
        assert_eq!(json_result.entries[1].artist, "Y");
        assert_eq!(json_result.entries[2].title, "Song C");

        let text = "Artist One - Track One\nArtist Two - Track Two\n";
        let text_result = parse_import_input(text, None);
        assert_eq!(text_result.entries.len(), 2);
        assert_eq!(text_result.entries[1].artist, "Artist Two");
    }

    #[test]
    fn parses_deep_links_for_supported_services() {
        let spotify =
            parse_deep_link("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC?si=abc")
                .unwrap();
        assert_eq!(spotify.service, "spotify");
        assert_eq!(spotify.kind, "track");
        assert_eq!(spotify.id, "4ulu6hmcjmi75m1a2tkuqc");
        let yt =
            parse_deep_link("https://music.youtube.com/watch?v=dQw4w9WgXcQ&list=RDAMVM").unwrap();
        assert_eq!(yt.service, "youtube");
        assert_eq!(yt.id, "dQw4w9WgXcQ");
        let playlist = parse_deep_link("https://music.youtube.com/playlist?list=PL123").unwrap();
        assert_eq!(playlist.kind, "playlist");
        assert_eq!(playlist.id, "PL123");
        let yandex = parse_deep_link("https://music.yandex.ru/album/12345/track/67890").unwrap();
        assert_eq!(yandex.service, "yandex");
        assert_eq!(yandex.kind, "album");
        let apple = parse_deep_link("https://music.apple.com/us/playlist/name/pl.abc123").unwrap();
        assert_eq!(apple.service, "apple");
        assert_eq!(apple.kind, "playlist");
        let sc = parse_deep_link("https://soundcloud.com/artist/sets/summer-mix").unwrap();
        assert_eq!(sc.service, "soundcloud");
        assert_eq!(sc.kind, "playlist");
        assert_eq!(sc.id, "summer-mix");
        assert_eq!(
            parse_deep_link("https://example.com/track/1").map(|d| d.service),
            None
        );
        let tidal = parse_deep_link(
            "https://listen.tidal.com/playlist/72d9ce98-87ae-4eea-b470-b72b2f543db0",
        )
        .unwrap();
        assert_eq!(tidal.service, "tidal");
        assert_eq!(tidal.kind, "playlist");
        assert_eq!(tidal.id, "72d9ce98-87ae-4eea-b470-b72b2f543db0");
        let amazon = parse_deep_link("https://music.amazon.com/albums/B0025ZS3YS").unwrap();
        assert_eq!(amazon.service, "amazon");
        assert_eq!(amazon.kind, "album");
        assert_eq!(amazon.id, "B0025ZS3YS");
    }

    fn export_fixture() -> Vec<CanonicalTrack> {
        let mut one = CanonicalTrack::new("One, \"More\" Time", vec!["Daft Punk".into()]);
        one.album = Some("Discovery".into());
        one.duration_ms = 320_000;
        one.isrc = Some("GBDUW0000059".into());
        one.local_path = Some(r"C:\Music\Discovery\01.mp3".into());
        one.source_hints.insert("youtube".into(), "abc123".into());
        let mut two = CanonicalTrack::new("Around The World", vec!["Daft Punk".into()]);
        two.duration_ms = 429_000;
        vec![one, two]
    }

    #[test]
    fn exports_m3u_and_round_trips_through_importer() {
        let tracks = export_fixture();
        let m3u = export_playlist("Discovery Mix", &tracks, "m3u8").unwrap();
        assert!(m3u.starts_with("#EXTM3U\n#PLAYLIST:Discovery Mix\n"));
        assert!(m3u.contains("#EXTINF:320,Daft Punk - One, \"More\" Time\n"));
        assert!(m3u.contains("#EXTALB:Discovery\n"));
        assert!(m3u.contains(r"C:\Music\Discovery\01.mp3"));
        assert!(m3u.contains("omnimusic://track/"));
        assert!(!m3u.contains("http://") && !m3u.contains("https://"));

        let parsed = parse_import_input(&m3u, Some("m3u"));
        assert_eq!(parsed.entries.len(), 2);
        assert_eq!(parsed.entries[0].artist, "Daft Punk");
        assert_eq!(parsed.entries[0].title, "One, \"More\" Time");
        assert_eq!(parsed.entries[0].duration_ms, Some(320_000));
        assert_eq!(parsed.entries[1].title, "Around The World");
    }

    #[test]
    fn exports_json_and_round_trips_through_importer() {
        let tracks = export_fixture();
        let json_text = export_playlist("Discovery Mix", &tracks, "json").unwrap();
        let value: Value = serde_json::from_str(&json_text).unwrap();
        assert_eq!(value["name"], "Discovery Mix");
        assert_eq!(value["tracks"][0]["youtube"], "abc123");
        let parsed = parse_import_input(&json_text, None);
        assert_eq!(parsed.entries.len(), 2);
        assert_eq!(parsed.entries[0].title, "One, \"More\" Time");
        assert_eq!(parsed.entries[0].artist, "Daft Punk");
        assert_eq!(parsed.entries[0].isrc.as_deref(), Some("GBDUW0000059"));
        assert_eq!(parsed.entries[1].duration_ms, Some(429_000));
    }

    #[test]
    fn exports_csv_with_escaping_and_round_trips() {
        let tracks = export_fixture();
        let csv = export_playlist("x", &tracks, "csv").unwrap();
        assert!(csv.starts_with("artist,title,album,duration_ms,isrc\n"));
        assert!(csv.contains("Daft Punk,\"One, \"\"More\"\" Time\",Discovery,320000,GBDUW0000059"));
        let parsed = parse_import_input(&csv, Some("csv"));
        assert_eq!(parsed.entries.len(), 2);
        assert_eq!(parsed.entries[0].title, "One, \"More\" Time");
        assert_eq!(parsed.entries[0].album.as_deref(), Some("Discovery"));
    }

    #[test]
    fn unknown_export_format_is_rejected() {
        let err = export_playlist("x", &export_fixture(), "xspf").unwrap_err();
        assert!(err.contains("unsupported"));
    }

    #[test]
    fn exports_radio_stations_m3u() {
        let stations = vec![RadioStation {
            id: "s1".into(),
            name: "Radio  One".into(),
            stream_url: "https://radio.example.org/stream.mp3".into(),
            homepage: None,
            favicon_url: None,
            country_code: "RU".into(),
            tags: vec![],
            codec: "MP3".into(),
            bitrate_kbps: 128,
            region_route: core_models::RegionRoute::Auto,
            is_custom: false,
        }];
        let m3u = export_radio_m3u(&stations);
        assert!(m3u.starts_with("#EXTM3U\n"));
        assert!(m3u.contains("#EXTINF:-1,Radio One [RU]\nhttps://radio.example.org/stream.mp3\n"));
    }
}
