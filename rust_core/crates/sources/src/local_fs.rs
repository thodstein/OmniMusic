//! Local library scanner with `.cue` support and lofty metadata parsing.

use std::collections::HashSet;
use std::path::{Path, PathBuf};

use core_models::{AudioCodec, CacheStatus, CanonicalTrack, CueSlice, LocalScanReport, ScanIssue};
use lofty::file::AudioFile;
use lofty::prelude::{Accessor, TaggedFileExt};
use lofty::probe::Probe;
use walkdir::WalkDir;

use crate::cue::{parse_cue, CueSheet};

const AUDIO_EXTENSIONS: &[&str] = &[
    "flac", "wav", "wave", "opus", "ogg", "oga", "mp3", "m4a", "aac", "alac", "ape", "aiff", "aif",
];

/// True when the extension belongs to a supported local audio container.
pub fn is_audio_path(path: &Path) -> bool {
    path.extension()
        .and_then(|e| e.to_str())
        .is_some_and(|ext| AUDIO_EXTENSIONS.contains(&ext.to_ascii_lowercase().as_str()))
}

fn is_cue_path(path: &Path) -> bool {
    path.extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| e.eq_ignore_ascii_case("cue"))
}

fn extension_lower(path: &Path) -> Option<String> {
    path.extension()
        .and_then(|e| e.to_str())
        .map(|e| e.to_ascii_lowercase())
}

fn container_of(path: &Path) -> Option<String> {
    extension_lower(path).map(|ext| match ext.as_str() {
        "wave" => "wav".to_string(),
        "oga" => "ogg".to_string(),
        "aif" => "aiff".to_string(),
        other => other.to_string(),
    })
}

fn codec_of(path: &Path) -> Option<AudioCodec> {
    extension_lower(path).and_then(|ext| match ext.as_str() {
        "m4a" => Some(AudioCodec::Aac),
        "aiff" | "aif" => Some(AudioCodec::Wav),
        other => AudioCodec::from_extension(other),
    })
}

#[derive(Debug, Clone, Default)]
pub(crate) struct AudioProbe {
    pub duration_ms: u64,
    pub bitrate_kbps: Option<u32>,
    pub title: Option<String>,
    pub artists: Vec<String>,
    pub album: Option<String>,
    pub year: Option<u16>,
    pub track_number: Option<u16>,
}

pub(crate) fn probe_audio(path: &Path) -> Result<AudioProbe, String> {
    let tagged = Probe::open(path)
        .map_err(|e| format!("cannot open {}: {e}", path.display()))?
        .guess_file_type()
        .map_err(|e| format!("cannot detect format for {}: {e}", path.display()))?
        .read()
        .map_err(|e| format!("cannot read tags for {}: {e}", path.display()))?;
    let props = tagged.properties();
    let mut probe = AudioProbe {
        duration_ms: props.duration().as_millis().min(u64::MAX as u128) as u64,
        bitrate_kbps: props
            .audio_bitrate()
            .or_else(|| props.overall_bitrate())
            .map(|b| b / 1000),
        ..Default::default()
    };
    if let Some(tag) = tagged.primary_tag().or_else(|| tagged.first_tag()) {
        probe.title = tag.title().map(|t| t.into_owned());
        let artists: Vec<String> = tag
            .get_strings(&lofty::tag::ItemKey::TrackArtist)
            .map(|s| s.to_string())
            .filter(|s| !s.trim().is_empty())
            .collect();
        probe.artists = if artists.is_empty() {
            tag.artist()
                .map(|a| a.into_owned())
                .filter(|a| !a.trim().is_empty())
                .into_iter()
                .collect()
        } else {
            artists
        };
        probe.album = tag
            .album()
            .map(|a| a.into_owned())
            .filter(|a| !a.trim().is_empty());
        probe.year = tag.year().and_then(|y| u16::try_from(y).ok());
        probe.track_number = tag.track().and_then(|t| u16::try_from(t).ok());
    }
    Ok(probe)
}

fn cue_title_from_image(image: &Path) -> String {
    image
        .file_stem()
        .and_then(|s| s.to_str())
        .map(ToOwned::to_owned)
        .unwrap_or_else(|| "Audio image".to_string())
}

fn normalize_key(path: &Path) -> String {
    let resolved = path.canonicalize().unwrap_or_else(|_| path.to_path_buf());
    let text = resolved.to_string_lossy().replace('\\', "/");
    if cfg!(windows) {
        text.to_ascii_lowercase()
    } else {
        text
    }
}

/// Recursively scans `root` for audio files and CUE sheets. Errors are reported per file and never
/// abort the whole scan.
pub fn scan_directory(root: &Path) -> LocalScanReport {
    let mut report = LocalScanReport {
        root: root.to_string_lossy().to_string(),
        ..Default::default()
    };
    if !root.is_dir() {
        report.issues.push(ScanIssue {
            path: report.root.clone(),
            message: "scan root is not a directory".into(),
        });
        return report;
    }

    let mut cue_files: Vec<PathBuf> = Vec::new();
    let mut audio_files: Vec<PathBuf> = Vec::new();
    for entry in WalkDir::new(root)
        .follow_links(false)
        .into_iter()
        .filter_entry(|e| {
            e.depth() == 0
                || !e
                    .file_name()
                    .to_str()
                    .is_some_and(|n| n.starts_with('.') || n == "node_modules" || n == "target")
        })
    {
        match entry {
            Ok(entry) if entry.file_type().is_file() => {
                let path = entry.into_path();
                if is_cue_path(&path) {
                    cue_files.push(path);
                } else if is_audio_path(&path) {
                    audio_files.push(path);
                }
            }
            Ok(_) => {}
            Err(err) => report.issues.push(ScanIssue {
                path: err
                    .path()
                    .map(|p| p.to_string_lossy().to_string())
                    .unwrap_or_default(),
                message: err.to_string(),
            }),
        }
    }
    cue_files.sort();
    audio_files.sort();
    report.audio_files = audio_files.len();

    let mut consumed_audio: HashSet<String> = HashSet::new();

    for cue_path in &cue_files {
        let text = match std::fs::read_to_string(cue_path) {
            Ok(text) => text,
            Err(err) => {
                report.issues.push(ScanIssue {
                    path: cue_path.to_string_lossy().to_string(),
                    message: format!("cannot read CUE sheet: {err}"),
                });
                continue;
            }
        };
        let sheet = match parse_cue(&text) {
            Ok(sheet) => sheet,
            Err(err) => {
                report.issues.push(ScanIssue {
                    path: cue_path.to_string_lossy().to_string(),
                    message: format!("invalid CUE sheet: {err}"),
                });
                continue;
            }
        };
        report.cue_sheets += 1;
        let cue_dir = cue_path.parent().unwrap_or(root);
        expand_cue_sheet(cue_path, cue_dir, &sheet, &mut report, &mut consumed_audio);
    }

    for path in &audio_files {
        if consumed_audio.contains(&normalize_key(path)) {
            continue;
        }
        match standalone_track(path) {
            Ok(track) => report.tracks.push(track),
            Err(message) => report.issues.push(ScanIssue {
                path: path.to_string_lossy().to_string(),
                message,
            }),
        }
    }

    report
}

fn standalone_track(path: &Path) -> Result<CanonicalTrack, String> {
    let probe = probe_audio(path)?;
    let title = probe.title.unwrap_or_else(|| {
        path.file_stem()
            .and_then(|s| s.to_str())
            .map(ToOwned::to_owned)
            .unwrap_or_else(|| "Untitled".to_string())
    });
    let mut track = CanonicalTrack::new(title, probe.artists);
    track.album = probe.album;
    track.year = probe.year;
    track.track_number = probe.track_number;
    track.duration_ms = probe.duration_ms;
    track.local_path = Some(path.to_string_lossy().to_string());
    track.cache_status = CacheStatus::Downloaded;
    track.bitrate_kbps = probe.bitrate_kbps;
    track.container = container_of(path);
    track.codec = codec_of(path);
    track.source_hints.insert(
        "local".into(),
        path.file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_else(|| normalize_key(path)),
    );
    Ok(track)
}

fn expand_cue_sheet(
    cue_path: &Path,
    cue_dir: &Path,
    sheet: &CueSheet,
    report: &mut LocalScanReport,
    consumed_audio: &mut HashSet<String>,
) {
    let cue_path_str = cue_path.to_string_lossy().to_string();
    for file in &sheet.files {
        let image_path = cue_dir.join(&file.file_name);
        let exists = image_path.is_file();
        if !exists {
            report.issues.push(ScanIssue {
                path: cue_path_str.clone(),
                message: format!("CUE references missing audio image {}", file.file_name),
            });
            continue;
        }
        consumed_audio.insert(normalize_key(&image_path));

        let probe = match probe_audio(&image_path) {
            Ok(probe) => Some(probe),
            Err(message) => {
                report.issues.push(ScanIssue {
                    path: image_path.to_string_lossy().to_string(),
                    message: format!("metadata unavailable for CUE image: {message}"),
                });
                None
            }
        };
        let image_duration_ms = probe.as_ref().map(|p| p.duration_ms).unwrap_or(0);
        let codec = codec_of(&image_path);
        let container = container_of(&image_path);

        for track in &file.tracks {
            let start = track.index01_ms;
            let end = match track.end_ms {
                Some(end) => Some(end),
                None if image_duration_ms > start => Some(image_duration_ms),
                None => None,
            };
            let Some(end) = end else {
                report.issues.push(ScanIssue {
                    path: cue_path_str.clone(),
                    message: format!(
                        "track {:02} has unknown end (image duration is unavailable)",
                        track.number
                    ),
                });
                continue;
            };
            if end <= start {
                report.issues.push(ScanIssue {
                    path: cue_path_str.clone(),
                    message: format!(
                        "track {:02} has non-positive duration (start {} ms, end {} ms)",
                        track.number, start, end
                    ),
                });
                continue;
            }
            let artists = track
                .performer
                .clone()
                .or_else(|| sheet.performer.clone())
                .into_iter()
                .collect();
            let title = track
                .title
                .clone()
                .unwrap_or_else(|| format!("Track {:02}", track.number));
            let mut canonical = CanonicalTrack::new(title, artists);
            canonical.album = sheet.album.clone();
            canonical.year = sheet.year;
            canonical.track_number = Some(track.number);
            canonical.duration_ms = end - start;
            canonical.local_path = Some(image_path.to_string_lossy().to_string());
            canonical.cache_status = CacheStatus::Downloaded;
            canonical.bitrate_kbps = probe.as_ref().and_then(|p| p.bitrate_kbps);
            canonical.container = container.clone();
            canonical.codec = codec;
            canonical.source_hints.insert(
                "local".into(),
                image_path
                    .file_name()
                    .map(|n| n.to_string_lossy().to_string())
                    .unwrap_or_else(|| cue_title_from_image(&image_path)),
            );
            canonical.cue = Some(CueSlice {
                cue_path: cue_path_str.clone(),
                track_number: track.number,
                index00_ms: track.index00_ms.unwrap_or(start),
                index01_ms: start,
                end_ms: Some(end),
                file_name: file.file_name.clone(),
            });
            report.tracks.push(canonical);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn non_directory_root_is_reported() {
        let report = scan_directory(Path::new("definitely-not-a-directory-omnimusic"));
        assert!(report.tracks.is_empty());
        assert_eq!(report.issues.len(), 1);
    }

    fn write_silence_wav(path: &Path, seconds: u32) {
        let sample_rate: u32 = 8_000;
        let data_len = seconds * sample_rate * 2; // 16-bit mono PCM
        let mut bytes = Vec::with_capacity(44 + data_len as usize);
        bytes.extend_from_slice(b"RIFF");
        bytes.extend_from_slice(&(36 + data_len).to_le_bytes());
        bytes.extend_from_slice(b"WAVEfmt ");
        bytes.extend_from_slice(&16u32.to_le_bytes());
        bytes.extend_from_slice(&1u16.to_le_bytes());
        bytes.extend_from_slice(&1u16.to_le_bytes());
        bytes.extend_from_slice(&sample_rate.to_le_bytes());
        bytes.extend_from_slice(&(sample_rate * 2).to_le_bytes());
        bytes.extend_from_slice(&2u16.to_le_bytes());
        bytes.extend_from_slice(&16u16.to_le_bytes());
        bytes.extend_from_slice(b"data");
        bytes.extend_from_slice(&data_len.to_le_bytes());
        bytes.resize(44 + data_len as usize, 0);
        std::fs::write(path, bytes).unwrap();
    }

    #[test]
    fn scans_cue_virtual_tracks_and_skips_image_as_standalone() {
        let dir = tempfile::tempdir().unwrap();
        let image = dir.path().join("album.wav");
        write_silence_wav(&image, 220);
        let cue = r#"PERFORMER "Artist"
TITLE "Album"
FILE "album.wav" WAVE
  TRACK 01 AUDIO
    TITLE "First"
    INDEX 01 00:00:00
  TRACK 02 AUDIO
    TITLE "Second"
    INDEX 01 02:00:00
  TRACK 03 AUDIO
    TITLE "Third"
    INDEX 01 03:30:00
"#;
        std::fs::write(dir.path().join("album.cue"), cue).unwrap();
        let report = scan_directory(dir.path());
        assert_eq!(report.cue_sheets, 1);
        assert_eq!(report.audio_files, 1);
        assert_eq!(report.tracks.len(), 3);
        assert_eq!(report.tracks[0].title, "First");
        assert_eq!(report.tracks[0].artists, vec!["Artist".to_string()]);
        assert_eq!(report.tracks[0].album.as_deref(), Some("Album"));
        assert_eq!(report.tracks[0].duration_ms, 120_000);
        assert_eq!(report.tracks[1].duration_ms, 90_000);
        assert_eq!(report.tracks[2].duration_ms, 10_000);
        assert!(report.tracks[2].cue.is_some());
        assert_eq!(report.tracks[2].cue.as_ref().unwrap().end_ms, Some(220_000));
        assert!(!report.tracks.iter().any(|t| t.title == "album"));
        assert!(report.issues.is_empty(), "{:?}", report.issues);
    }

    #[test]
    fn missing_cue_image_is_reported_and_does_not_emit_tracks() {
        let dir = tempfile::tempdir().unwrap();
        let cue = "FILE \"missing.flac\" WAVE\nTRACK 01 AUDIO\nTITLE X\nINDEX 01 00:00:00\n";
        std::fs::write(dir.path().join("missing.cue"), cue).unwrap();
        let report = scan_directory(dir.path());
        assert_eq!(report.cue_sheets, 1);
        assert!(report.tracks.is_empty());
        assert_eq!(report.issues.len(), 1);
    }

    #[test]
    fn malformed_cue_and_audio_are_reported_without_abort() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("broken.cue"), "TRACK 01 AUDIO\n").unwrap();
        std::fs::write(dir.path().join("broken.mp3"), b"garbage").unwrap();
        let report = scan_directory(dir.path());
        assert_eq!(report.cue_sheets, 0);
        assert!(report.tracks.is_empty());
        assert_eq!(report.issues.len(), 2);
    }

    #[test]
    fn extension_helpers() {
        assert!(is_audio_path(Path::new("a.FLAC")));
        assert!(is_audio_path(Path::new("a.ape")));
        assert!(!is_audio_path(Path::new("a.txt")));
        assert_eq!(codec_of(Path::new("a.m4a")), Some(AudioCodec::Aac));
        assert_eq!(container_of(Path::new("a.oga")), Some("ogg".into()));
        assert_eq!(codec_of(Path::new("a.ape")), None);
    }
}
