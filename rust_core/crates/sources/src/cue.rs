//! CUE-sheet parser for single-image FLAC/WAV/APE albums and DJ sets.

use std::fmt;

/// Parsed CUE sheet with one or more referenced image files.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct CueSheet {
    pub album: Option<String>,
    pub performer: Option<String>,
    pub year: Option<u16>,
    pub files: Vec<CueFile>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CueFile {
    pub file_name: String,
    pub tracks: Vec<CueTrack>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CueTrack {
    pub number: u16,
    pub title: Option<String>,
    pub performer: Option<String>,
    pub index00_ms: Option<u64>,
    pub index01_ms: u64,
    /// End timestamp within the image, derived from the next track's INDEX 00/01.
    pub end_ms: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CueError {
    TrackWithoutFile(usize),
    MissingIndex01 { track: u16, line: usize },
    InvalidTrackNumber { value: String, line: usize },
    InvalidTime { value: String, line: usize },
    InvalidIndex { value: String, line: usize },
    InvalidPortable { line: usize },
    NoTracks,
}

impl fmt::Display for CueError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::TrackWithoutFile(line) => write!(f, "line {line}: TRACK appears before FILE"),
            Self::MissingIndex01 { track, line } => {
                write!(f, "line {line}: TRACK {track:02} has no INDEX 01")
            }
            Self::InvalidTrackNumber { value, line } => {
                write!(f, "line {line}: invalid TRACK number {value:?}")
            }
            Self::InvalidTime { value, line } => {
                write!(f, "line {line}: invalid time {value:?} (expected mm:ss:ff)")
            }
            Self::InvalidIndex { value, line } => {
                write!(f, "line {line}: invalid INDEX number {value:?}")
            }
            Self::InvalidPortable { line } => {
                write!(
                    f,
                    "line {line}: unsupported non-audio TRACK or malformed directive"
                )
            }
            Self::NoTracks => write!(f, "CUE sheet contains no tracks"),
        }
    }
}

impl std::error::Error for CueError {}

/// Parses a CUE sheet. `REM` comments other than `DATE` are ignored.
pub fn parse_cue(text: &str) -> Result<CueSheet, CueError> {
    let mut sheet = CueSheet::default();
    let mut current_file: Option<usize> = None;
    let mut current_track: Option<CueTrack> = None;
    let mut current_has_index01 = false;
    let mut current_track_line = 0usize;

    for (idx, raw_line) in text.lines().enumerate() {
        let line_no = idx + 1;
        let line = raw_line.trim().trim_start_matches('\u{feff}');
        if line.is_empty() || line == "REM" {
            continue;
        }
        let mut parts = line.splitn(2, char::is_whitespace);
        let keyword = parts.next().unwrap_or_default().to_ascii_uppercase();
        let rest = parts.next().unwrap_or_default().trim();

        match keyword.as_str() {
            "REM" => {
                let mut rem = rest.splitn(2, char::is_whitespace);
                let key = rem.next().unwrap_or_default().to_ascii_uppercase();
                let value = rem.next().unwrap_or_default().trim();
                if key == "DATE" || key == "YEAR" {
                    let digits: String = value.chars().take_while(|c| c.is_ascii_digit()).collect();
                    if let Ok(year) = digits.parse::<u16>() {
                        if sheet.year.is_none() && (1000..=9999).contains(&year) {
                            sheet.year = Some(year);
                        }
                    }
                }
            }
            "FILE" => {
                flush_track(
                    &mut sheet,
                    current_file,
                    &mut current_track,
                    &mut current_has_index01,
                    current_track_line,
                )?;
                let (name, _kind) = split_file_directive(rest);
                if name.is_empty() {
                    return Err(CueError::InvalidPortable { line: line_no });
                }
                sheet.files.push(CueFile {
                    file_name: name,
                    tracks: Vec::new(),
                });
                current_file = Some(sheet.files.len() - 1);
            }
            "TRACK" => {
                flush_track(
                    &mut sheet,
                    current_file,
                    &mut current_track,
                    &mut current_has_index01,
                    current_track_line,
                )?;
                if current_file.is_none() {
                    return Err(CueError::TrackWithoutFile(line_no));
                }
                let mut tokens = rest.split_whitespace();
                let number_raw = tokens.next().unwrap_or_default();
                let kind = tokens.next().unwrap_or("AUDIO").to_ascii_uppercase();
                if kind != "AUDIO" {
                    return Err(CueError::InvalidPortable { line: line_no });
                }
                let number = number_raw
                    .parse::<u16>()
                    .ok()
                    .filter(|n| (1..=99).contains(n))
                    .ok_or_else(|| CueError::InvalidTrackNumber {
                        value: number_raw.to_string(),
                        line: line_no,
                    })?;
                current_track = Some(CueTrack {
                    number,
                    title: None,
                    performer: None,
                    index00_ms: None,
                    index01_ms: 0,
                    end_ms: None,
                });
                current_has_index01 = false;
                current_track_line = line_no;
            }
            "TITLE" => {
                let value = unquote(rest);
                if let Some(track) = current_track.as_mut() {
                    track.title = Some(value);
                } else {
                    sheet.album = Some(value);
                }
            }
            "PERFORMER" => {
                let value = unquote(rest);
                if let Some(track) = current_track.as_mut() {
                    track.performer = Some(value);
                } else {
                    sheet.performer = Some(value);
                }
            }
            "SONGWRITER" => {}
            "INDEX" => {
                let mut tokens = rest.split_whitespace();
                let index_raw = tokens.next().unwrap_or_default();
                let time_raw = tokens.next().unwrap_or_default();
                let index = index_raw
                    .parse::<u8>()
                    .map_err(|_| CueError::InvalidIndex {
                        value: index_raw.to_string(),
                        line: line_no,
                    })?;
                let ms = parse_cue_time(time_raw).ok_or_else(|| CueError::InvalidTime {
                    value: time_raw.to_string(),
                    line: line_no,
                })?;
                let track = current_track
                    .as_mut()
                    .ok_or(CueError::InvalidPortable { line: line_no })?;
                match index {
                    0 => track.index00_ms = Some(ms),
                    1 => {
                        track.index01_ms = ms;
                        current_has_index01 = true;
                    }
                    _ => {}
                }
            }
            "PREGAP" | "POSTGAP" | "FLAGS" | "ISRC" | "CATALOG" | "CDTEXTFILE" => {}
            _ => {}
        }
    }
    flush_track(
        &mut sheet,
        current_file,
        &mut current_track,
        &mut current_has_index01,
        current_track_line,
    )?;

    // Compute per-file end boundaries from the next track's INDEX 00/01.
    let mut total_tracks = 0usize;
    for file_idx in 0..sheet.files.len() {
        let len = sheet.files[file_idx].tracks.len();
        for i in 0..len {
            let next_start = sheet.files[file_idx]
                .tracks
                .get(i + 1)
                .map(|next| next.index00_ms.unwrap_or(next.index01_ms));
            sheet.files[file_idx].tracks[i].end_ms = next_start;
            total_tracks += 1;
        }
    }
    if total_tracks == 0 {
        return Err(CueError::NoTracks);
    }
    Ok(sheet)
}

fn flush_track(
    sheet: &mut CueSheet,
    current_file: Option<usize>,
    current_track: &mut Option<CueTrack>,
    has_index01: &mut bool,
    track_line: usize,
) -> Result<(), CueError> {
    if let Some(track) = current_track.take() {
        if !*has_index01 {
            return Err(CueError::MissingIndex01 {
                track: track.number,
                line: track_line,
            });
        }
        *has_index01 = false;
        if let Some(file_idx) = current_file {
            sheet.files[file_idx].tracks.push(track);
        }
    }
    Ok(())
}

fn split_file_directive(rest: &str) -> (String, String) {
    let rest = rest.trim();
    if let Some(stripped) = rest.strip_prefix('"') {
        if let Some(end) = stripped.find('"') {
            let name = stripped[..end].to_string();
            let kind = stripped[end + 1..].trim().to_string();
            return (name, kind);
        }
        return (stripped.to_string(), String::new());
    }
    let mut parts = rest.splitn(2, char::is_whitespace);
    let name = parts.next().unwrap_or_default().to_string();
    let kind = parts.next().unwrap_or_default().trim().to_string();
    (name, kind)
}

fn unquote(input: &str) -> String {
    let trimmed = input.trim();
    if trimmed.len() >= 2 && trimmed.starts_with('"') && trimmed.ends_with('"') {
        trimmed[1..trimmed.len() - 1].replace("\\\"", "\"")
    } else {
        trimmed.to_string()
    }
}

/// Parses CUE timecode `mm:ss:ff` (75 frames per second) into milliseconds.
pub fn parse_cue_time(value: &str) -> Option<u64> {
    let mut parts = value.split(':');
    let minutes: u64 = parts.next()?.trim().parse().ok()?;
    let seconds: u64 = parts.next()?.trim().parse().ok()?;
    let frames: u64 = parts.next()?.trim().parse().ok()?;
    if parts.next().is_some() || seconds >= 60 || frames >= 75 {
        return None;
    }
    Some((minutes * 60 + seconds) * 1000 + frames * 1000 / 75)
}

/// Formats milliseconds as `mm:ss:ff` for diagnostics.
pub fn format_cue_time(ms: u64) -> String {
    let total_seconds = ms / 1000;
    let minutes = total_seconds / 60;
    let seconds = total_seconds % 60;
    let frames = ((ms % 1000) * 75 / 1000).min(74);
    format!("{minutes:02}:{seconds:02}:{frames:02}")
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = r#"REM GENRE "French House"
REM DATE 2001
PERFORMER "Daft Punk"
TITLE "Discovery"
FILE "Discovery.flac" WAVE
  TRACK 01 AUDIO
    TITLE "One More Time"
    PERFORMER "Daft Punk"
    INDEX 01 00:00:00
  TRACK 02 AUDIO
    TITLE "Aerodynamic"
    INDEX 00 04:59:00
    INDEX 01 05:00:00
  TRACK 03 AUDIO
    TITLE "Digital Love"
    INDEX 01 10:20:40
"#;

    #[test]
    fn parses_album_metadata_and_tracks() {
        let sheet = parse_cue(SAMPLE).unwrap();
        assert_eq!(sheet.album.as_deref(), Some("Discovery"));
        assert_eq!(sheet.performer.as_deref(), Some("Daft Punk"));
        assert_eq!(sheet.year, Some(2001));
        assert_eq!(sheet.files.len(), 1);
        let tracks = &sheet.files[0].tracks;
        assert_eq!(tracks.len(), 3);
        assert_eq!(tracks[0].number, 1);
        assert_eq!(tracks[0].index01_ms, 0);
        assert_eq!(tracks[0].end_ms, Some(299_000)); // ends at next INDEX 00
        assert_eq!(tracks[1].index00_ms, Some(299_000));
        assert_eq!(tracks[1].index01_ms, 300_000);
        assert_eq!(tracks[2].index01_ms, (10 * 60 + 20) * 1000 + 40 * 1000 / 75);
        assert_eq!(tracks[2].end_ms, None);
        assert_eq!(tracks[0].performer.as_deref(), Some("Daft Punk"));
        assert!(tracks[1].performer.is_none() && tracks[2].performer.is_none());
    }

    #[test]
    fn parses_multiple_files_and_unquoted_titles() {
        let cue = "TITLE Album\nFILE sideA.flac WAVE\nTRACK 01 AUDIO\nTITLE First\nINDEX 01 00:00:00\nFILE sideB.flac WAVE\nTRACK 02 AUDIO\nTITLE Second\nINDEX 01 01:00:00\n";
        let sheet = parse_cue(cue).unwrap();
        assert_eq!(sheet.files.len(), 2);
        assert_eq!(sheet.files[0].tracks[0].title.as_deref(), Some("First"));
        assert_eq!(sheet.files[1].tracks[0].number, 2);
        assert_eq!(sheet.files[1].file_name, "sideB.flac");
    }

    #[test]
    fn timecode_validation() {
        assert_eq!(parse_cue_time("01:02:74"), Some(62_986));
        assert_eq!(parse_cue_time("1:60:00"), None);
        assert_eq!(parse_cue_time("1:00:75"), None);
        assert_eq!(format_cue_time(62_000), "01:02:00");
    }

    #[test]
    fn invalid_cues_are_rejected() {
        assert_eq!(parse_cue("").unwrap_err(), CueError::NoTracks);
        let no_file = "TRACK 01 AUDIO\nTITLE X\nINDEX 01 00:00:00\n";
        assert!(matches!(
            parse_cue(no_file),
            Err(CueError::TrackWithoutFile(1))
        ));
        let missing_index = "FILE x.flac WAVE\nTRACK 01 AUDIO\nTITLE X\n";
        assert!(matches!(
            parse_cue(missing_index),
            Err(CueError::MissingIndex01 { .. })
        ));
        let bad_time = "FILE x.flac WAVE\nTRACK 01 AUDIO\nINDEX 01 00:99:00\n";
        assert!(matches!(
            parse_cue(bad_time),
            Err(CueError::InvalidTime { .. })
        ));
        let data_track = "FILE x.bin BINARY\nTRACK 01 MODE1/2352\n";
        assert!(parse_cue(data_track).is_err());
    }
}
