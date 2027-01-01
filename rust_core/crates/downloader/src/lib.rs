//! Download manager core: atomic streaming downloads, `lofty` tag/cover writing, `.lrc` sidecars,
//! Smart Pre-cache planning, Storage Manager quotas/LRU pruning, library audit and WAV ringtone
//! cutting (with waveform peaks). FLAC->Opus compression and non-WAV decoding use the built-in
//! Rust `transcode` crate (Symphonia + rubato + opus-pure, no external process required); an
//! installed `ffmpeg` is only used as an optional fallback for formats the built-in decoder
//! cannot handle.

use std::collections::{HashMap, HashSet};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, UNIX_EPOCH};

use core_models::{
    AudioCodec, AudioStreamResult, AuditIssueItem, CanonicalTrack, DownloadOutcome,
    DownloadRequest, DuplicateGroup, LibraryAuditReport, StorageEntry, StorageReport,
};
use lofty::config::WriteOptions;
use lofty::file::{AudioFile, TaggedFileExt};
use lofty::picture::{MimeType, Picture, PictureType};
use lofty::probe::Probe;
use lofty::tag::{Accessor, Tag, TagType};
use network::NetworkClient;

/// Error message returned when a cancellable download observes its cancel flag.
pub const DOWNLOAD_CANCELLED_ERROR: &str = "download cancelled";
const CANCEL_POLL_INTERVAL: Duration = Duration::from_millis(25);
const COPY_CHUNK_BYTES: usize = 64 * 1024;

fn cancelled_error() -> String {
    DOWNLOAD_CANCELLED_ERROR.to_string()
}

fn is_cancelled(cancel: &AtomicBool) -> bool {
    cancel.load(Ordering::SeqCst)
}

/// Resolves once `cancel` is set. Polled inside `tokio::select!` so an in-flight HTTP read,
/// stream-header request or local copy read cannot delay cancellation for longer than
/// [`CANCEL_POLL_INTERVAL`].
pub async fn wait_until_cancelled(cancel: &AtomicBool) {
    while !is_cancelled(cancel) {
        tokio::time::sleep(CANCEL_POLL_INTERVAL).await;
    }
}

#[derive(Debug, Clone)]
pub struct Downloader {
    network: NetworkClient,
}

impl Downloader {
    pub fn new(network: NetworkClient) -> Self {
        Self { network }
    }

    pub fn network(&self) -> &NetworkClient {
        &self.network
    }

    /// Downloads a resolved stream (HTTP or local file) and writes metadata/tags/.lrc.
    pub async fn download(
        &self,
        request: &DownloadRequest,
        stream: &AudioStreamResult,
    ) -> Result<DownloadOutcome, String> {
        self.download_cancellable(request, stream, Arc::new(AtomicBool::new(false)))
            .await
    }

    /// Same as [`Downloader::download`] but observes `cancel` between chunks and before writing
    /// each chunk. On cancellation (or stream failure) the partial `.part` file is removed and
    /// [`DOWNLOAD_CANCELLED_ERROR`] is returned; the final output path is only created by an
    /// atomic rename of a complete file.
    ///
    /// Cancellation is checked: on entry, while awaiting the stream-header response (raced via
    /// [`wait_until_cancelled`]), between every downloaded chunk (same race, so a stalled read
    /// cannot delay cancellation), between every local-file copy chunk and before the final
    /// atomic rename. Once the rename committed the final file the call returns success; a
    /// cancel flag set afterwards has no retroactive effect.
    pub async fn download_cancellable(
        &self,
        request: &DownloadRequest,
        stream: &AudioStreamResult,
        cancel: Arc<AtomicBool>,
    ) -> Result<DownloadOutcome, String> {
        if is_cancelled(&cancel) {
            return Err(cancelled_error());
        }
        if request.output_directory.trim().is_empty() {
            return Err("output_directory is empty".into());
        }
        let out_dir = PathBuf::from(&request.output_directory);
        tokio::fs::create_dir_all(&out_dir)
            .await
            .map_err(|e| format!("cannot create output directory: {e}"))?;
        let requested = request.format.trim().to_ascii_lowercase();
        let codec = stream.codec;
        let actual_label = codec.as_str();
        if !matches!(requested.as_str(), "" | "auto" | "original") {
            let matches_native = match requested.as_str() {
                "flac" => codec == AudioCodec::Flac,
                "opus" => codec == AudioCodec::Opus,
                "mp3" => codec == AudioCodec::Mp3,
                "aac" | "m4a" => codec == AudioCodec::Aac,
                "wav" => codec == AudioCodec::Wav,
                _ => false,
            };
            if !matches_native {
                return Err(format!(
                    "format '{requested}' differs from resolved stream codec {actual_label}; request the matching format or transcode separately"
                ));
            }
        }
        let ext = codec_extension(codec);
        let filename = build_filename(&request.track, ext, request.index);
        let final_path = unique_path(out_dir.join(filename));
        let part_path = final_path.with_extension(format!("{ext}.part"));
        let bytes = if stream.url_or_path.starts_with("http://")
            || stream.url_or_path.starts_with("https://")
        {
            self.stream_to_file(&stream.url_or_path, &stream.headers, &part_path, &cancel)
                .await?
        } else {
            let src = Path::new(&stream.url_or_path);
            if !src.is_file() {
                return Err(format!("local stream file not found: {}", src.display()));
            }
            self.copy_local_to_file(src, &part_path, &cancel).await?
        };
        if is_cancelled(&cancel) {
            let _ = tokio::fs::remove_file(&part_path).await;
            return Err(cancelled_error());
        }
        tokio::fs::rename(&part_path, &final_path)
            .await
            .map_err(|e| format!("cannot finalize download: {e}"))?;

        let mut indexed = false;
        if let Ok(()) = write_track_tags(&final_path, &request.track, None) {
            indexed = true;
        }
        if request.embed_cover {
            if let Some(cover_bytes) = self.fetch_cover(&request.track).await {
                if write_track_tags(&final_path, &request.track, Some(&cover_bytes)).is_ok() {
                    indexed = true;
                }
            }
        }
        if request.save_lrc {
            if let Some(lrc) = &request.lrc_text {
                let lrc_path = final_path.with_extension("lrc");
                tokio::fs::write(&lrc_path, lrc)
                    .await
                    .map_err(|e| format!("cannot write .lrc sidecar: {e}"))?;
            }
        }
        Ok(DownloadOutcome {
            output_path: final_path.to_string_lossy().to_string(),
            bytes,
            codec,
            bitrate_kbps: stream.bitrate_kbps,
            source_id: stream.source_id.clone(),
            duration_ms: request.track.duration_ms,
            indexed,
        })
    }

    async fn stream_to_file(
        &self,
        url: &str,
        headers: &HashMap<String, String>,
        path: &Path,
        cancel: &AtomicBool,
    ) -> Result<u64, String> {
        if is_cancelled(cancel) {
            return Err(cancelled_error());
        }
        // `wait_until_cancelled` is polled alongside the header request, so a server that never
        // answers headers cannot block cancellation.
        let mut response = tokio::select! {
            biased;
            _ = wait_until_cancelled(cancel) => return Err(cancelled_error()),
            response = self.network.get_stream_with_headers(url, headers) => {
                response.map_err(|e| e.to_string())?
            }
        };
        if is_cancelled(cancel) {
            return Err(cancelled_error());
        }
        let mut file = tokio::fs::File::create(path)
            .await
            .map_err(|e| format!("cannot create {}: {e}", path.display()))?;
        let mut total = 0u64;
        let copy_result: Result<(), String> = async {
            loop {
                if is_cancelled(cancel) {
                    return Err(cancelled_error());
                }
                let next_chunk = tokio::select! {
                    biased;
                    _ = wait_until_cancelled(cancel) => return Err(cancelled_error()),
                    chunk = response.chunk() => chunk.map_err(|e| format!("download error: {e}"))?,
                };
                let Some(chunk) = next_chunk else {
                    break;
                };
                if is_cancelled(cancel) {
                    return Err(cancelled_error());
                }
                tokio::io::AsyncWriteExt::write_all(&mut file, &chunk)
                    .await
                    .map_err(|e| format!("write error: {e}"))?;
                total += chunk.len() as u64;
            }
            tokio::io::AsyncWriteExt::flush(&mut file)
                .await
                .map_err(|e| format!("flush error: {e}"))?;
            Ok(())
        }
        .await;
        if let Err(error) = copy_result {
            drop(file);
            let _ = tokio::fs::remove_file(path).await;
            return Err(error);
        }
        if total == 0 {
            drop(file);
            let _ = tokio::fs::remove_file(path).await;
            return Err("downloaded stream was empty".into());
        }
        Ok(total)
    }

    /// Copies a local source file to `path` in [`COPY_CHUNK_BYTES`] chunks, checking `cancel`
    /// before every chunk and racing each read against [`wait_until_cancelled`]. The partial file
    /// is removed on cancellation or failure.
    async fn copy_local_to_file(
        &self,
        src: &Path,
        path: &Path,
        cancel: &AtomicBool,
    ) -> Result<u64, String> {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        if is_cancelled(cancel) {
            return Err(cancelled_error());
        }
        let mut reader = tokio::fs::File::open(src)
            .await
            .map_err(|e| format!("cannot open local stream: {e}"))?;
        let mut writer = tokio::fs::File::create(path)
            .await
            .map_err(|e| format!("cannot create {}: {e}", path.display()))?;
        let mut buffer = vec![0u8; COPY_CHUNK_BYTES];
        let mut total = 0u64;
        let copy_result: Result<(), String> = async {
            loop {
                if is_cancelled(cancel) {
                    return Err(cancelled_error());
                }
                let read = tokio::select! {
                    biased;
                    _ = wait_until_cancelled(cancel) => return Err(cancelled_error()),
                    read = reader.read(&mut buffer) => {
                        read.map_err(|e| format!("local stream read error: {e}"))?
                    }
                };
                if read == 0 {
                    break;
                }
                if is_cancelled(cancel) {
                    return Err(cancelled_error());
                }
                writer
                    .write_all(&buffer[..read])
                    .await
                    .map_err(|e| format!("write error: {e}"))?;
                total += read as u64;
            }
            writer
                .flush()
                .await
                .map_err(|e| format!("flush error: {e}"))?;
            Ok(())
        }
        .await;
        if let Err(error) = copy_result {
            drop(writer);
            let _ = tokio::fs::remove_file(path).await;
            return Err(error);
        }
        Ok(total)
    }

    async fn fetch_cover(&self, track: &CanonicalTrack) -> Option<Vec<u8>> {
        if let Some(path) = &track.local_cover_path {
            if let Ok(bytes) = tokio::fs::read(path).await {
                if bytes.len() <= 8 * 1024 * 1024 {
                    return Some(bytes);
                }
            }
        }
        let url = track.cover_url.as_deref()?;
        let response = self.network.get(url).await.ok()?;
        let bytes = response.bytes().await.ok()?;
        if bytes.is_empty() || bytes.len() > 8 * 1024 * 1024 {
            None
        } else {
            Some(bytes.to_vec())
        }
    }
}

pub fn codec_extension(codec: AudioCodec) -> &'static str {
    match codec {
        AudioCodec::Flac => "flac",
        AudioCodec::Alac => "m4a",
        AudioCodec::Wav => "wav",
        AudioCodec::Opus => "opus",
        AudioCodec::Aac => "m4a",
        AudioCodec::Mp3 => "mp3",
        AudioCodec::Ogg => "ogg",
    }
}

pub fn sanitize_filename(input: &str) -> String {
    let replaced: String = input
        .chars()
        .map(|c| match c {
            '<' | '>' | ':' | '"' | '/' | '\\' | '|' | '?' | '*' => '_',
            c if c.is_control() => '_',
            c => c,
        })
        .collect();
    let trimmed = replaced.trim().trim_end_matches('.').trim();
    if trimmed.is_empty() {
        "track".into()
    } else {
        trimmed.chars().take(120).collect()
    }
}

fn build_filename(track: &CanonicalTrack, ext: &str, index: u32) -> String {
    let artist = track
        .artists
        .first()
        .map(|s| sanitize_filename(s))
        .unwrap_or_else(|| "Unknown artist".into());
    let title = sanitize_filename(&track.title);
    let prefix = if index > 0 {
        format!("{:02} - ", index)
    } else {
        String::new()
    };
    format!("{prefix}{artist} - {title}.{ext}")
}

fn unique_path(path: PathBuf) -> PathBuf {
    if !path.exists() {
        return path;
    }
    let stem = path
        .file_stem()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_else(|| "track".into());
    let ext = path
        .extension()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_default();
    let parent = path.parent().unwrap_or_else(|| Path::new("."));
    for i in 2..10_000u32 {
        let candidate = parent.join(format!("{stem} ({i}).{ext}"));
        if !candidate.exists() {
            return candidate;
        }
    }
    path
}

/// Writes canonical tags and optional cover art to an audio file using `lofty`.
pub fn write_track_tags(
    path: &Path,
    track: &CanonicalTrack,
    cover_bytes: Option<&[u8]>,
) -> Result<(), String> {
    let mut tagged = Probe::open(path)
        .map_err(|e| format!("cannot open audio for tagging: {e}"))?
        .guess_file_type()
        .map_err(|e| format!("cannot detect audio format: {e}"))?
        .read()
        .map_err(|e| format!("cannot parse audio tags: {e}"))?;
    if tagged.primary_tag_mut().is_none() {
        let tag_type = tag_type_for_path(path);
        tagged.insert_tag(Tag::new(tag_type));
    }
    let tag = tagged
        .primary_tag_mut()
        .ok_or_else(|| "audio format does not support tags".to_string())?;
    tag.set_title(track.title.clone());
    tag.set_artist(track.artists.join(", "));
    if let Some(album) = &track.album {
        tag.set_album(album.clone());
    }
    if let Some(year) = track.year {
        tag.set_year(year as u32);
    }
    if let Some(number) = track.track_number {
        tag.set_track(number as u32);
    }
    if let Some(isrc) = &track.isrc {
        tag.insert_text(lofty::tag::ItemKey::Isrc, isrc.clone());
    }
    if let Some(bytes) = cover_bytes {
        let mime = if bytes.starts_with(&[0xFF, 0xD8]) {
            MimeType::Jpeg
        } else if bytes.starts_with(&[0x89, 0x50, 0x4E, 0x47]) {
            MimeType::Png
        } else {
            MimeType::Jpeg
        };
        tag.remove_picture_type(PictureType::CoverFront);
        tag.push_picture(Picture::new_unchecked(
            PictureType::CoverFront,
            Some(mime),
            Some("Cover".into()),
            bytes.to_vec(),
        ));
    }
    tagged
        .save_to_path(path, WriteOptions::default())
        .map_err(|e| format!("cannot save tags: {e}"))?;
    Ok(())
}

fn tag_type_for_path(path: &Path) -> TagType {
    match path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or_default()
        .to_ascii_lowercase()
        .as_str()
    {
        "mp3" => TagType::Id3v2,
        "m4a" | "mp4" | "aac" => TagType::Mp4Ilst,
        "wav" | "aiff" | "aif" => TagType::Id3v2,
        _ => TagType::VorbisComments,
    }
}

/// Selects the next `lookahead` tracks in the queue for Smart Pre-cache.
pub fn plan_precache(
    queue: &[CanonicalTrack],
    current_index: usize,
    lookahead: usize,
) -> Vec<CanonicalTrack> {
    if queue.is_empty() {
        return Vec::new();
    }
    let start = current_index.saturating_add(1);
    queue
        .iter()
        .cycle()
        .skip(start)
        .take(lookahead.min(queue.len()))
        .cloned()
        .collect()
}

/// Maps UI quota presets (5/10/20 GiB, unlimited) to bytes.
pub fn quota_bytes_for_preset(gib: u32) -> u64 {
    if gib == 0 {
        0
    } else {
        gib as u64 * 1024 * 1024 * 1024
    }
}

/// Scans storage directories and categorizes audio/cache artifacts.
pub fn scan_storage(root: &Path, quota_bytes: u64) -> StorageReport {
    let mut report = StorageReport {
        root: root.to_string_lossy().to_string(),
        cache_bytes: 0,
        downloads_bytes: 0,
        recordings_bytes: 0,
        covers_bytes: 0,
        db_bytes: 0,
        quota_bytes,
        entries: Vec::new(),
    };
    if !root.exists() {
        return report;
    }
    for entry in walkdir::WalkDir::new(root).into_iter().flatten() {
        if !entry.file_type().is_file() {
            continue;
        }
        let path = entry.path();
        let Ok(meta) = entry.metadata() else { continue };
        let bytes = meta.len();
        let path_lower = path.to_string_lossy().to_ascii_lowercase();
        let ext = path
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or_default()
            .to_ascii_lowercase();
        let kind = if path_lower.ends_with("-wal")
            || path_lower.ends_with("-shm")
            || ext == "sqlite"
            || path_lower.contains("\\backups\\")
            || path_lower.contains("/backups/")
        {
            "db"
        } else if path_lower.contains("record")
            && matches!(ext.as_str(), "mp3" | "aac" | "ogg" | "flac")
        {
            "recordings"
        } else if path_lower.contains("cover") || path_lower.contains("artwork") {
            "covers"
        } else if path_lower.contains("cache") {
            "cache"
        } else if path_lower.contains("download") || path_lower.contains("offline") {
            "downloads"
        } else {
            "cache"
        };
        match kind {
            "db" => report.db_bytes += bytes,
            "recordings" => report.recordings_bytes += bytes,
            "covers" => report.covers_bytes += bytes,
            "downloads" => report.downloads_bytes += bytes,
            _ => report.cache_bytes += bytes,
        }
        report.entries.push(StorageEntry {
            path: path.to_string_lossy().to_string(),
            bytes,
            modified_at_ms: meta
                .modified()
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map(|d| d.as_millis() as i64)
                .unwrap_or(0),
            kind: kind.into(),
        });
    }
    report
        .entries
        .sort_by_key(|a| std::cmp::Reverse(a.modified_at_ms));
    report
}

/// LRU eviction of cache/download/recording/covers entries until total fits `quota_bytes`.
/// Database files are never deleted. Returns removed paths.
pub fn prune_lru(root: &Path, quota_bytes: u64) -> Vec<String> {
    if quota_bytes == 0 {
        return Vec::new();
    }
    let report = scan_storage(root, quota_bytes);
    let total =
        report.cache_bytes + report.downloads_bytes + report.recordings_bytes + report.covers_bytes;
    if total <= quota_bytes {
        return Vec::new();
    }
    let mut removable: Vec<&StorageEntry> =
        report.entries.iter().filter(|e| e.kind != "db").collect();
    removable.sort_by_key(|e| e.modified_at_ms);
    let mut over = total - quota_bytes;
    let mut removed = Vec::new();
    for entry in removable {
        if over == 0 {
            break;
        }
        if std::fs::remove_file(&entry.path).is_ok() {
            over = over.saturating_sub(entry.bytes);
            removed.push(entry.path.clone());
        }
    }
    removed
}

/// Transcodes FLAC (or any other supported input) to Opus 256 kbps using the built-in Rust
/// transcoder; `ffmpeg` is not required.
pub fn compress_flac_to_opus(flac_path: &Path, out_dir: &Path) -> Result<PathBuf, String> {
    if !flac_path.is_file() {
        return Err("FLAC file not found".into());
    }
    std::fs::create_dir_all(out_dir).map_err(|e| e.to_string())?;
    let stem = flac_path
        .file_stem()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_else(|| "track".into());
    let out = out_dir.join(format!("{stem}.opus"));
    transcode::compress_flac_to_opus(flac_path, &out, 256, None)?;
    Ok(out)
}

fn find_in_path(binary: &str) -> Option<PathBuf> {
    let path_var = std::env::var_os("PATH")?;
    for dir in std::env::split_paths(&path_var) {
        let candidate = dir.join(format!("{binary}{}", std::env::consts::EXE_SUFFIX));
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    None
}

/// Audits local tracks for duplicates, missing files, zero-size files and missing metadata.
pub fn audit_library(tracks: &[CanonicalTrack]) -> LibraryAuditReport {
    let mut by_key: HashMap<String, Vec<String>> = HashMap::new();
    let mut by_isrc: HashMap<String, Vec<String>> = HashMap::new();
    let mut issues = Vec::new();
    for track in tracks {
        by_key
            .entry(track.dedup_key())
            .or_default()
            .push(track.id.clone());
        if let Some(isrc) = track.isrc.as_ref().filter(|s| !s.is_empty()) {
            by_isrc
                .entry(isrc.to_uppercase())
                .or_default()
                .push(track.id.clone());
        }
        if let Some(path) = &track.local_path {
            let p = Path::new(path);
            if !p.is_file() {
                issues.push(AuditIssueItem {
                    track_id: track.id.clone(),
                    path: Some(path.clone()),
                    issue: "missing_file".into(),
                });
            } else if std::fs::metadata(p).map(|m| m.len() == 0).unwrap_or(false) {
                issues.push(AuditIssueItem {
                    track_id: track.id.clone(),
                    path: Some(path.clone()),
                    issue: "zero_size_file".into(),
                });
            }
        }
        if track.title.trim().is_empty() || track.artists.is_empty() {
            issues.push(AuditIssueItem {
                track_id: track.id.clone(),
                path: track.local_path.clone(),
                issue: "missing_metadata".into(),
            });
        }
        if track.cover_url.is_none() && track.local_cover_path.is_none() {
            issues.push(AuditIssueItem {
                track_id: track.id.clone(),
                path: track.local_path.clone(),
                issue: "missing_cover".into(),
            });
        }
    }
    let mut duplicates = Vec::new();
    let mut seen_ids: HashSet<String> = HashSet::new();
    for (key, ids) in by_key {
        if ids.len() > 1 {
            for id in &ids {
                seen_ids.insert(id.clone());
            }
            duplicates.push(DuplicateGroup {
                key,
                track_ids: ids,
                reason: "same artist+title".into(),
            });
        }
    }
    for (isrc, ids) in by_isrc {
        if ids.len() > 1 {
            duplicates.push(DuplicateGroup {
                key: isrc,
                track_ids: ids,
                reason: "same ISRC".into(),
            });
        }
    }
    LibraryAuditReport {
        total_tracks: tracks.len() as u32,
        duplicates,
        issues,
    }
}

// ---------------------------------------------------------------------------------------------
// WAV ringtone cutter + waveform peaks (pure Rust PCM16/PCM24/PCM32/float32 support).
// ---------------------------------------------------------------------------------------------

fn parse_wav(data: &[u8]) -> Result<WavInfo, String> {
    if data.len() < 44 || &data[0..4] != b"RIFF" || &data[8..12] != b"WAVE" {
        return Err("not a RIFF/WAVE file".into());
    }
    let mut pos = 12usize;
    let mut fmt: Option<(u16, u16, u32, u16)> = None;
    let mut data_range: Option<(usize, usize)> = None;
    while pos + 8 <= data.len() {
        let id = &data[pos..pos + 4];
        let size = u32::from_le_bytes([data[pos + 4], data[pos + 5], data[pos + 6], data[pos + 7]])
            as usize;
        let body = pos + 8;
        if id == b"fmt " && body + 16 <= data.len() {
            let format = u16::from_le_bytes([data[body], data[body + 1]]);
            let channels = u16::from_le_bytes([data[body + 2], data[body + 3]]);
            let sample_rate = u32::from_le_bytes([
                data[body + 4],
                data[body + 5],
                data[body + 6],
                data[body + 7],
            ]);
            let bits = u16::from_le_bytes([data[body + 14], data[body + 15]]);
            fmt = Some((format, channels, sample_rate, bits));
        } else if id == b"data" {
            let end = (body + size).min(data.len());
            data_range = Some((body, end));
        }
        pos = body + size + (size % 2);
    }
    let (format, channels, sample_rate, bits) =
        fmt.ok_or_else(|| "WAV fmt chunk missing".to_string())?;
    let (start, end) = data_range.ok_or_else(|| "WAV data chunk missing".to_string())?;
    if channels == 0 || sample_rate == 0 || ![16u16, 24, 32].contains(&bits) {
        return Err("unsupported WAV format (only PCM 16/24/32-bit is supported)".into());
    }
    if format != 1 && format != 3 && format != 0xFFFE {
        return Err(format!("unsupported WAV format tag {format}"));
    }
    Ok(WavInfo {
        channels,
        sample_rate,
        bits,
        format,
        data_start: start,
        data_end: end,
    })
}

#[derive(Debug, Clone)]
struct WavInfo {
    channels: u16,
    sample_rate: u32,
    bits: u16,
    format: u16,
    data_start: usize,
    data_end: usize,
}

impl WavInfo {
    fn bytes_per_sample(&self) -> usize {
        (self.bits / 8) as usize
    }
    fn frame_bytes(&self) -> usize {
        self.bytes_per_sample() * self.channels as usize
    }
    fn duration_ms(&self, data_len: usize) -> u64 {
        let frames = data_len / self.frame_bytes().max(1);
        frames as u64 * 1000 / self.sample_rate.max(1) as u64
    }
}

fn sample_to_f32(bytes: &[u8], bits: u16, format: u16) -> f32 {
    match (bits, format) {
        (16, 1) => i16::from_le_bytes([bytes[0], bytes[1]]) as f32 / 32768.0,
        (24, 1) => {
            let v = i32::from_le_bytes([0, bytes[0], bytes[1], bytes[2]]) >> 8;
            v as f32 / 8_388_608.0
        }
        (32, 3) => f32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]),
        (32, _) => {
            i32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]) as f32 / 2_147_483_648.0
        }
        _ => 0.0,
    }
}

fn f32_to_sample(value: f32, bits: u16, format: u16) -> Vec<u8> {
    let clamped = value.clamp(-1.0, 1.0);
    match (bits, format) {
        (16, 1) => {
            let v = (clamped * 32767.0).round() as i16;
            v.to_le_bytes().to_vec()
        }
        (24, 1) => {
            let v = (clamped * 8_388_607.0).round() as i32;
            let b = v.to_le_bytes();
            vec![b[0], b[1], b[2]]
        }
        (32, 3) => clamped.to_le_bytes().to_vec(),
        (32, _) => {
            let v = (clamped * 2_147_483_647.0).round() as i32;
            v.to_le_bytes().to_vec()
        }
        _ => Vec::new(),
    }
}

/// Decodes a PCM WAV file to mono `f32` samples (channel average) and returns `(samples, rate)`.
pub fn decode_wav_mono(path: &Path) -> Result<(Vec<f32>, u32), String> {
    let data = std::fs::read(path).map_err(|e| e.to_string())?;
    let info = parse_wav(&data)?;
    let bps = info.bytes_per_sample();
    let channels = info.channels as usize;
    let frame = info.frame_bytes();
    let frames = (info.data_end - info.data_start) / frame;
    let mut out = Vec::with_capacity(frames);
    for i in 0..frames {
        let base = info.data_start + i * frame;
        let mut sum = 0.0f32;
        for ch in 0..channels {
            let s = base + ch * bps;
            sum += sample_to_f32(&data[s..s + bps], info.bits, info.format);
        }
        out.push(sum / channels as f32);
    }
    Ok((out, info.sample_rate))
}

/// Resolves an `ffmpeg` executable in `PATH`. Retained for UI availability status; neither
/// FLAC->Opus compression nor audio decoding requires `ffmpeg` anymore.
pub fn find_ffmpeg() -> Option<PathBuf> {
    find_in_path("ffmpeg")
}

/// Decodes any supported audio file to mono 22.05 kHz `f32` samples. WAV files use the native
/// PCM parser, all other formats (FLAC, MP3, AAC, Ogg Vorbis, Ogg Opus, ...) are decoded
/// in-process by the built-in Symphonia/opus-pure decoder. An installed `ffmpeg` is tried only
/// as an optional fallback when the built-in decoder does not support a format.
pub fn decode_audio_mono(
    path: &Path,
    max_samples: Option<usize>,
) -> Result<(Vec<f32>, u32), String> {
    if !path.is_file() {
        return Err(format!("audio file not found: {}", path.display()));
    }
    let is_wav = path
        .extension()
        .and_then(|e| e.to_str())
        .map(|e| e.eq_ignore_ascii_case("wav"))
        .unwrap_or(false);
    if is_wav {
        let (mut samples, rate) = decode_wav_mono(path)?;
        if let Some(max) = max_samples {
            // `max_samples` is expressed at the 22.05 kHz decode reference rate; scale to the
            // WAV's native sample rate so duration limits are consistent across formats.
            let max_seconds = max as f64 / 22_050.0;
            let max_at_rate = (max_seconds * rate as f64).round() as usize;
            if samples.len() > max_at_rate {
                samples.truncate(max_at_rate);
            }
        }
        return Ok((samples, rate));
    }
    match transcode::decode_to_mono_at_rate(path, 22_050, max_samples) {
        Ok(result) => Ok(result),
        Err(builtin_err) => {
            let Some(ffmpeg) = find_ffmpeg() else {
                return Err(format!(
                    "failed to decode {} with the built-in decoder ({builtin_err}); ffmpeg is not installed",
                    path.display()
                ));
            };
            decode_audio_mono_ffmpeg(&ffmpeg, path, max_samples).map_err(|ffmpeg_err| {
                format!(
                    "built-in decode failed ({builtin_err}); ffmpeg fallback failed ({ffmpeg_err})"
                )
            })
        }
    }
}

fn decode_audio_mono_ffmpeg(
    ffmpeg: &Path,
    path: &Path,
    max_samples: Option<usize>,
) -> Result<(Vec<f32>, u32), String> {
    let mut cmd = std::process::Command::new(ffmpeg);
    cmd.args(["-v", "error", "-i"]).arg(path);
    if let Some(max) = max_samples {
        // Limit decode duration so long FLAC/MP3 files do not exhaust memory.
        let seconds = (max as f64 / 22_050.0).max(0.1);
        cmd.args(["-t", &format!("{seconds:.3}")]);
    }
    let output = cmd
        .args(["-f", "f32le", "-ac", "1", "-ar", "22050", "-"])
        .output()
        .map_err(|e| format!("failed to run ffmpeg: {e}"))?;
    if !output.status.success() {
        return Err(format!(
            "ffmpeg decode failed: {}",
            String::from_utf8_lossy(&output.stderr).trim()
        ));
    }
    let mut samples: Vec<f32> = output
        .stdout
        .as_chunks::<4>()
        .0
        .iter()
        .map(|b| f32::from_le_bytes(*b))
        .collect();
    if let Some(max) = max_samples {
        if samples.len() > max {
            samples.truncate(max);
        }
    }
    Ok((samples, 22050))
}

/// Reads title/artist/album/cover metadata from an audio file as JSON.
pub fn read_track_tags_json(path: &Path) -> Result<String, String> {
    if !path.is_file() {
        return Err(format!("audio file not found: {}", path.display()));
    }
    let tagged = Probe::open(path)
        .map_err(|e| format!("cannot open audio file: {e}"))?
        .read()
        .map_err(|e| format!("cannot read audio metadata: {e}"))?;
    let tag = tagged.primary_tag().or_else(|| tagged.first_tag());
    let mut map = serde_json::Map::new();
    if let Some(tag) = tag {
        let get_text = |key: lofty::tag::ItemKey| -> Option<String> {
            tag.get_string(&key).map(|s| s.to_string())
        };
        let mut set = |name: &str, value: Option<String>| {
            if let Some(v) = value {
                map.insert(name.into(), serde_json::Value::String(v));
            }
        };
        set("title", tag.title().map(|v| v.to_string()));
        set("artist", tag.artist().map(|v| v.to_string()));
        set("album", tag.album().map(|v| v.to_string()));
        set("album_artist", get_text(lofty::tag::ItemKey::AlbumArtist));
        set("isrc", get_text(lofty::tag::ItemKey::Isrc));
        if let Some(year) = tag.year() {
            map.insert("year".into(), serde_json::Value::from(year));
        }
        if let Some(track) = tag.track() {
            map.insert("track_number".into(), serde_json::Value::from(track));
        }
        let genres: Vec<String> = tag
            .get_strings(&lofty::tag::ItemKey::Genre)
            .map(|g| g.to_string())
            .collect();
        map.insert(
            "genres".into(),
            serde_json::Value::Array(genres.into_iter().map(serde_json::Value::String).collect()),
        );
        map.insert(
            "picture_count".into(),
            serde_json::Value::from(tag.picture_count()),
        );
    } else {
        map.insert("picture_count".into(), serde_json::Value::from(0));
    }
    map.insert(
        "path".into(),
        serde_json::Value::String(path.to_string_lossy().to_string()),
    );
    Ok(serde_json::Value::Object(map).to_string())
}

/// Edits title/artist/album/album_artist/year/track_number/isrc and optionally replaces the cover
/// of an existing audio file in place. Fields omitted from `tags_json` stay unchanged; an empty
/// string clears that field. Returns the updated tag snapshot as JSON.
pub fn edit_track_tags_json(
    path: &Path,
    tags_json: &str,
    cover_path: Option<&Path>,
) -> Result<String, String> {
    if !path.is_file() {
        return Err(format!("audio file not found: {}", path.display()));
    }
    let edit: serde_json::Value =
        serde_json::from_str(tags_json).map_err(|e| format!("invalid tags JSON: {e}"))?;
    if !edit.is_object() {
        return Err("tags JSON must be an object".into());
    }
    let mut tagged = Probe::open(path)
        .map_err(|e| format!("cannot open audio file: {e}"))?
        .read()
        .map_err(|e| format!("cannot read audio metadata: {e}"))?;
    if tagged.primary_tag_mut().is_none() {
        let tag_type = tag_type_for_path(path);
        tagged.insert_tag(Tag::new(tag_type));
    }
    let tag = tagged
        .primary_tag_mut()
        .ok_or_else(|| "audio format does not support tags".to_string())?;
    let text = |key: &str| -> Option<String> {
        edit.get(key).map(|v| {
            if v.is_null() {
                String::new()
            } else {
                v.as_str().unwrap_or_default().trim().to_string()
            }
        })
    };
    if let Some(value) = text("title") {
        if value.is_empty() {
            tag.remove_key(&lofty::tag::ItemKey::TrackTitle);
        } else {
            tag.set_title(value);
        }
    }
    if let Some(value) = text("artist") {
        if value.is_empty() {
            tag.remove_key(&lofty::tag::ItemKey::TrackArtist);
        } else {
            tag.set_artist(value);
        }
    }
    if let Some(value) = text("album") {
        if value.is_empty() {
            tag.remove_key(&lofty::tag::ItemKey::AlbumTitle);
        } else {
            tag.set_album(value);
        }
    }
    if let Some(value) = text("album_artist") {
        if value.is_empty() {
            tag.remove_key(&lofty::tag::ItemKey::AlbumArtist);
        } else {
            tag.insert_text(lofty::tag::ItemKey::AlbumArtist, value);
        }
    }
    if let Some(value) = text("isrc") {
        if value.is_empty() {
            tag.remove_key(&lofty::tag::ItemKey::Isrc);
        } else {
            tag.insert_text(lofty::tag::ItemKey::Isrc, value);
        }
    }
    if let Some(value) = edit.get("year").and_then(|v| v.as_u64()) {
        tag.set_year(value.min(u32::MAX as u64) as u32);
    }
    if let Some(value) = edit.get("track_number").and_then(|v| v.as_u64()) {
        tag.set_track(value.min(u32::MAX as u64) as u32);
    }
    if let Some(genres) = edit.get("genres").and_then(|v| v.as_array()) {
        tag.remove_key(&lofty::tag::ItemKey::Genre);
        for genre in genres.iter().filter_map(|v| v.as_str()) {
            if !genre.trim().is_empty() {
                tag.insert_text(lofty::tag::ItemKey::Genre, genre.trim().to_string());
            }
        }
    }
    if let Some(cover) = cover_path {
        let bytes = std::fs::read(cover)
            .map_err(|e| format!("cannot read cover file {}: {e}", cover.display()))?;
        if !bytes.is_empty() {
            let mime = if bytes.starts_with(&[0xFF, 0xD8]) {
                MimeType::Jpeg
            } else if bytes.starts_with(&[0x89, 0x50, 0x4E, 0x47]) {
                MimeType::Png
            } else {
                return Err("cover must be a JPEG or PNG image".into());
            };
            tag.remove_picture_type(PictureType::CoverFront);
            tag.push_picture(Picture::new_unchecked(
                PictureType::CoverFront,
                Some(mime),
                Some("Cover".into()),
                bytes,
            ));
        }
    }
    tagged
        .save_to_path(path, WriteOptions::default())
        .map_err(|e| format!("cannot save tags: {e}"))?;
    read_track_tags_json(path)
}

/// Returns WAV duration in milliseconds.
pub fn wav_duration_ms(path: &Path) -> Result<u64, String> {
    let data = std::fs::read(path).map_err(|e| e.to_string())?;
    let info = parse_wav(&data)?;
    Ok(info.duration_ms(info.data_end - info.data_start))
}

/// Computes normalized peak amplitudes (0..1) for `points` buckets of a WAV file.
pub fn waveform_peaks(path: &Path, points: usize) -> Result<Vec<f32>, String> {
    let data = std::fs::read(path).map_err(|e| e.to_string())?;
    let info = parse_wav(&data)?;
    let points = points.clamp(1, 4096);
    let frame = info.frame_bytes();
    let total_frames = (info.data_end - info.data_start) / frame;
    if total_frames == 0 {
        return Ok(vec![0.0; points]);
    }
    let mut peaks = vec![0f32; points];
    for i in 0..total_frames {
        let bucket = i * points / total_frames;
        let frame_start = info.data_start + i * frame;
        for ch in 0..info.channels as usize {
            let s = frame_start + ch * info.bytes_per_sample();
            let v = sample_to_f32(
                &data[s..s + info.bytes_per_sample()],
                info.bits,
                info.format,
            )
            .abs();
            if v > peaks[bucket] {
                peaks[bucket] = v.min(1.0);
            }
        }
    }
    Ok(peaks)
}

/// Cuts `[start_ms, end_ms)` from a WAV file with linear fade-in/out and writes a new WAV atomically.
pub fn cut_wav_ringtone(
    source: &Path,
    output: &Path,
    start_ms: u64,
    end_ms: u64,
    fade_in_ms: u64,
    fade_out_ms: u64,
) -> Result<u64, String> {
    let data = std::fs::read(source).map_err(|e| e.to_string())?;
    let info = parse_wav(&data)?;
    let frame = info.frame_bytes();
    let total_frames = (info.data_end - info.data_start) / frame;
    if end_ms <= start_ms {
        return Err("end_ms must be greater than start_ms".into());
    }
    let start_frame = ((start_ms * info.sample_rate as u64 / 1000) as usize).min(total_frames);
    let end_frame = ((end_ms * info.sample_rate as u64 / 1000) as usize).min(total_frames);
    if end_frame <= start_frame {
        return Err("selected range is outside the WAV duration".into());
    }
    let frames = end_frame - start_frame;
    let fade_in_frames = (fade_in_ms * info.sample_rate as u64 / 1000) as usize;
    let fade_out_frames = (fade_out_ms * info.sample_rate as u64 / 1000) as usize;
    let bps = info.bytes_per_sample();
    let mut pcm = Vec::with_capacity(frames * frame);
    for i in 0..frames {
        let mut gain = 1f32;
        if fade_in_frames > 0 && i < fade_in_frames {
            gain *= i as f32 / fade_in_frames as f32;
        }
        if fade_out_frames > 0 && i + fade_out_frames > frames {
            gain *= (frames - i) as f32 / fade_out_frames as f32;
        }
        let src_frame = info.data_start + (start_frame + i) * frame;
        for ch in 0..info.channels as usize {
            let s = src_frame + ch * bps;
            let sample = sample_to_f32(&data[s..s + bps], info.bits, info.format) * gain;
            pcm.extend_from_slice(&f32_to_sample(sample, info.bits, info.format));
        }
    }
    let data_size = pcm.len() as u32;
    let mut out = Vec::with_capacity(44 + pcm.len());
    out.extend_from_slice(b"RIFF");
    out.extend_from_slice(&(36 + data_size).to_le_bytes());
    out.extend_from_slice(b"WAVEfmt ");
    out.extend_from_slice(&16u32.to_le_bytes());
    out.extend_from_slice(&info.format.to_le_bytes());
    out.extend_from_slice(&info.channels.to_le_bytes());
    out.extend_from_slice(&info.sample_rate.to_le_bytes());
    let byte_rate = info.sample_rate * info.channels as u32 * info.bits as u32 / 8;
    out.extend_from_slice(&byte_rate.to_le_bytes());
    out.extend_from_slice(&(info.channels * info.bits / 8).to_le_bytes());
    out.extend_from_slice(&info.bits.to_le_bytes());
    out.extend_from_slice(b"data");
    out.extend_from_slice(&data_size.to_le_bytes());
    out.extend_from_slice(&pcm);
    if let Some(parent) = output.parent() {
        std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    let tmp = output.with_extension("wav.part");
    let mut f = std::fs::File::create(&tmp).map_err(|e| e.to_string())?;
    f.write_all(&out).map_err(|e| e.to_string())?;
    f.flush().map_err(|e| e.to_string())?;
    std::fs::rename(&tmp, output).map_err(|e| e.to_string())?;
    Ok((frames as u64 * 1000) / info.sample_rate.max(1) as u64)
}

/// Builds a tiny PCM16 stereo WAV (used by tests and ringtone-export smoke checks).
pub fn write_test_tone_wav(path: &Path, duration_ms: u32, freq_hz: f32) -> Result<(), String> {
    let sample_rate = 44_100u32;
    let samples = (sample_rate as u64 * duration_ms as u64 / 1000) as usize;
    let mut pcm = Vec::with_capacity(samples * 4);
    for i in 0..samples {
        let t = i as f32 / sample_rate as f32;
        let v = ((t * freq_hz * std::f32::consts::TAU).sin() * 0.5 * 32767.0) as i16;
        pcm.extend_from_slice(&v.to_le_bytes());
        pcm.extend_from_slice(&v.to_le_bytes());
    }
    let data_size = pcm.len() as u32;
    let mut out = Vec::with_capacity(44 + pcm.len());
    out.extend_from_slice(b"RIFF");
    out.extend_from_slice(&(36 + data_size).to_le_bytes());
    out.extend_from_slice(b"WAVEfmt ");
    out.extend_from_slice(&16u32.to_le_bytes());
    out.extend_from_slice(&1u16.to_le_bytes());
    out.extend_from_slice(&2u16.to_le_bytes());
    out.extend_from_slice(&sample_rate.to_le_bytes());
    out.extend_from_slice(&(sample_rate * 4).to_le_bytes());
    out.extend_from_slice(&4u16.to_le_bytes());
    out.extend_from_slice(&16u16.to_le_bytes());
    out.extend_from_slice(b"data");
    out.extend_from_slice(&data_size.to_le_bytes());
    out.extend_from_slice(&pcm);
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    let mut f = std::fs::File::create(path).map_err(|e| e.to_string())?;
    f.write_all(&out).map_err(|e| e.to_string())?;
    Ok(())
}

/// Writes a tiny minimal WAV fixture to test tag writing and download logic.
pub fn write_silence_wav(path: &Path, duration_ms: u32) -> Result<(), String> {
    write_test_tone_wav(path, duration_ms, 440.0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use core_models::{CacheStatus, TimeRange};
    use std::collections::HashMap;

    fn track(title: &str, artist: &str) -> CanonicalTrack {
        let mut t = CanonicalTrack::new(title, vec![artist.into()]);
        t.album = Some("Album".into());
        t.year = Some(2020);
        t.track_number = Some(3);
        t.isrc = Some("USRC17607839".into());
        t
    }

    fn stream(url: &str, codec: AudioCodec, lossless: bool) -> AudioStreamResult {
        AudioStreamResult {
            url_or_path: url.into(),
            codec,
            container: "audio".into(),
            bitrate_kbps: 1411,
            sample_rate_hz: 44_100,
            bit_depth: Some(16),
            replay_gain_db: None,
            source_id: "test".into(),
            is_lossless: lossless,
            sponsorblock_skip_ranges: Vec::<TimeRange>::new(),
            headers: HashMap::new(),
            expires_at_ms: None,
        }
    }

    #[test]
    fn filename_sanitization_and_unique_paths() {
        assert_eq!(
            sanitize_filename("AC/DC: Back? <In> Black"),
            "AC_DC_ Back_ _In_ Black"
        );
        let dir = tempfile::tempdir().unwrap();
        let t = track("Song", "Artist");
        let name = build_filename(&t, "flac", 2);
        assert_eq!(name, "02 - Artist - Song.flac");
        let first = unique_path(dir.path().join(&name));
        std::fs::write(&first, b"x").unwrap();
        let second = unique_path(dir.path().join(&name));
        assert_ne!(first, second);
        assert!(second.to_string_lossy().contains("(2)"));
    }

    #[test]
    fn precache_plan_and_quota_preset() {
        let q = vec![track("A", "X"), track("B", "X"), track("C", "X")];
        let plan = plan_precache(&q, 0, 2);
        assert_eq!(plan.len(), 2);
        assert_eq!(plan[0].title, "B");
        assert_eq!(plan[1].title, "C");
        let wrap = plan_precache(&q, 2, 2);
        assert_eq!(wrap[0].title, "A");
        assert_eq!(quota_bytes_for_preset(5), 5 * 1024 * 1024 * 1024);
        assert_eq!(quota_bytes_for_preset(0), 0);
    }

    #[test]
    fn storage_scan_and_lru_pruning_never_deletes_db() {
        let dir = tempfile::tempdir().unwrap();
        let cache = dir.path().join("cache");
        let db = dir.path().join("db");
        std::fs::create_dir_all(&cache).unwrap();
        std::fs::create_dir_all(&db).unwrap();
        let old = cache.join("old.mp3");
        let new = cache.join("new.mp3");
        let db_file = db.join("omnimusic.sqlite");
        std::fs::write(&old, vec![0u8; 600]).unwrap();
        std::thread::sleep(std::time::Duration::from_millis(15));
        std::fs::write(&new, vec![0u8; 600]).unwrap();
        std::fs::write(&db_file, vec![0u8; 600]).unwrap();
        let report = scan_storage(dir.path(), 700);
        assert_eq!(report.cache_bytes, 1200);
        assert_eq!(report.db_bytes, 600);
        assert_eq!(report.entries.len(), 3);
        let removed = prune_lru(dir.path(), 700);
        assert_eq!(removed.len(), 1);
        assert!(db_file.exists());
        assert!(!old.exists() || !new.exists());
    }

    #[test]
    fn audit_library_finds_duplicates_missing_files_and_missing_cover() {
        let dir = tempfile::tempdir().unwrap();
        let ok_file = dir.path().join("ok.flac");
        std::fs::write(&ok_file, b"fLaC").unwrap();
        let mut a = track("Song", "Artist");
        a.id = "a".into();
        a.local_path = Some(ok_file.to_string_lossy().to_string());
        let mut b = track("Song (Remastered)", "Artist");
        b.id = "b".into();
        b.local_path = Some(
            dir.path()
                .join("missing.flac")
                .to_string_lossy()
                .to_string(),
        );
        b.isrc = a.isrc.clone();
        let report = audit_library(&[a, b]);
        assert_eq!(report.total_tracks, 2);
        assert!(!report.duplicates.is_empty());
        assert!(report.issues.iter().any(|i| i.issue == "missing_file"));
        assert!(
            report
                .issues
                .iter()
                .filter(|i| i.issue == "missing_cover")
                .count()
                == 2
        );
    }

    #[test]
    fn wav_waveform_and_ringtone_cut_work() {
        let dir = tempfile::tempdir().unwrap();
        let src = dir.path().join("tone.wav");
        write_test_tone_wav(&src, 1000, 440.0).unwrap();
        assert_eq!(wav_duration_ms(&src).unwrap(), 1000);
        let peaks = waveform_peaks(&src, 10).unwrap();
        assert_eq!(peaks.len(), 10);
        assert!(peaks.iter().all(|p| *p > 0.3 && *p <= 1.0));
        let out = dir.path().join("cut.wav");
        let ms = cut_wav_ringtone(&src, &out, 100, 600, 50, 50).unwrap();
        assert_eq!(ms, 500);
        let cut_peaks = waveform_peaks(&out, 10).unwrap();
        assert!(cut_peaks[0] < cut_peaks[5]);
        assert!(cut_wav_ringtone(&src, &out, 500, 100, 0, 0).is_err());
    }

    #[test]
    fn write_tags_updates_wav_id3_and_embed_cover() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("tag.wav");
        write_silence_wav(&path, 200).unwrap();
        let t = track("Tagged Song", "Tagged Artist");
        let png = vec![0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4];
        write_track_tags(&path, &t, Some(&png)).unwrap();
        let tagged = Probe::open(&path).unwrap().read().unwrap();
        let tag = tagged.primary_tag().expect("primary tag");
        assert_eq!(tag.title().as_deref(), Some("Tagged Song"));
        assert_eq!(tag.artist().as_deref(), Some("Tagged Artist"));
        assert_eq!(tag.album().as_deref(), Some("Album"));
        assert_eq!(tag.year(), Some(2020));
        assert_eq!(tag.track(), Some(3));
        assert_eq!(tag.picture_count(), 1);
    }

    #[tokio::test]
    async fn download_streams_http_to_atomic_file_with_lrc_sidecar() {
        use tokio::io::AsyncWriteExt;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            let (mut socket, _) = listener.accept().await.unwrap();
            let mut buf = [0u8; 1024];
            let _ = tokio::io::AsyncReadExt::read(&mut socket, &mut buf).await;
            let body = b"ID3fake-audio-payload";
            let response = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            socket.write_all(response.as_bytes()).await.unwrap();
            socket.write_all(body).await.unwrap();
        });
        let client = NetworkClient::new(
            core_models::VpnMode::DirectOnly,
            None,
            network::SplitRouter::default(),
            "OmniMusic/test",
        )
        .unwrap();
        let downloader = Downloader::new(client);
        std::fs::create_dir_all(std::env::temp_dir()).ok();
        let out_dir = tempfile::tempdir().unwrap();
        let mut req_track = track("HTTP Song", "HTTP Artist");
        req_track.cache_status = CacheStatus::Metadata;
        let request = DownloadRequest {
            track: req_track,
            output_directory: out_dir.path().to_string_lossy().to_string(),
            format: "auto".into(),
            max_bitrate_kbps: None,
            embed_cover: false,
            save_lrc: true,
            lrc_text: Some("[00:01.00]Hello".into()),
            index: 1,
        };
        let url = format!("http://{addr}/stream.mp3");
        let st = stream(&url, AudioCodec::Mp3, false);
        let outcome = downloader.download(&request, &st).await.unwrap();
        assert_eq!(outcome.bytes, 21);
        assert!(Path::new(&outcome.output_path).is_file());
        assert!(Path::new(&outcome.output_path)
            .with_extension("lrc")
            .is_file());
        let leftover_part = std::fs::read_dir(out_dir.path())
            .unwrap()
            .flatten()
            .any(|e| e.file_name().to_string_lossy().ends_with(".part"));
        assert!(!leftover_part);
        server.await.unwrap();
    }

    async fn spawn_slow_http_server(
        total_bytes: usize,
        chunk: usize,
        delay: Duration,
    ) -> (tokio::task::JoinHandle<()>, String) {
        use tokio::io::AsyncWriteExt;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let url = format!("http://{addr}/slow.mp3");
        let handle = tokio::spawn(async move {
            let Ok((mut socket, _)) = listener.accept().await else {
                return;
            };
            let mut buf = [0u8; 1024];
            let _ = tokio::io::AsyncReadExt::read(&mut socket, &mut buf).await;
            let response = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {total_bytes}\r\nConnection: close\r\n\r\n"
            );
            if socket.write_all(response.as_bytes()).await.is_err() {
                return;
            }
            let payload = vec![b'a'; chunk];
            let mut written = 0usize;
            while written < total_bytes {
                let next = chunk.min(total_bytes - written);
                if socket.write_all(&payload[..next]).await.is_err() {
                    return;
                }
                if socket.flush().await.is_err() {
                    return;
                }
                written += next;
                if written < total_bytes {
                    tokio::time::sleep(delay).await;
                }
            }
        });
        (handle, url)
    }

    fn http_request(track: CanonicalTrack) -> DownloadRequest {
        DownloadRequest {
            track,
            output_directory: String::new(),
            format: "auto".into(),
            max_bitrate_kbps: None,
            embed_cover: false,
            save_lrc: false,
            lrc_text: None,
            index: 0,
        }
    }

    #[tokio::test]
    async fn cancellable_download_aborts_mid_stream_and_removes_partial_file() {
        let (server, url) = spawn_slow_http_server(64 * 1024, 512, Duration::from_millis(40)).await;
        let client = NetworkClient::new(
            core_models::VpnMode::DirectOnly,
            None,
            network::SplitRouter::default(),
            "OmniMusic/test",
        )
        .unwrap();
        let downloader = Downloader::new(client);
        let out_dir = tempfile::tempdir().unwrap();
        let mut req_track = track("Cancel Song", "Cancel Artist");
        req_track.cache_status = CacheStatus::Metadata;
        let mut request = http_request(req_track);
        request.output_directory = out_dir.path().to_string_lossy().to_string();

        let cancel = Arc::new(AtomicBool::new(false));
        let cancel_flag = cancel.clone();
        let trigger = tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(140)).await;
            cancel_flag.store(true, Ordering::SeqCst);
        });
        let result = tokio::time::timeout(
            Duration::from_secs(5),
            downloader.download_cancellable(
                &request,
                &stream(&url, AudioCodec::Mp3, false),
                cancel,
            ),
        )
        .await
        .expect("cancellation must settle promptly");
        trigger.await.unwrap();
        let error = result.expect_err("cancelled download must fail");
        assert!(error.contains("cancelled"), "unexpected error: {error}");
        let leftover: Vec<String> = std::fs::read_dir(out_dir.path())
            .unwrap()
            .flatten()
            .map(|entry| entry.file_name().to_string_lossy().to_string())
            .collect();
        assert!(
            leftover.is_empty(),
            "partial files must be cleaned up: {leftover:?}"
        );
        server.abort();
        let _ = server.await;
    }

    #[tokio::test]
    async fn cancellable_download_succeeds_when_flag_is_never_set() {
        let (server, url) = spawn_slow_http_server(2048, 1024, Duration::from_millis(5)).await;
        let client = NetworkClient::new(
            core_models::VpnMode::DirectOnly,
            None,
            network::SplitRouter::default(),
            "OmniMusic/test",
        )
        .unwrap();
        let downloader = Downloader::new(client);
        let out_dir = tempfile::tempdir().unwrap();
        let mut req_track = track("Normal Song", "Normal Artist");
        req_track.cache_status = CacheStatus::Metadata;
        let mut request = http_request(req_track);
        request.output_directory = out_dir.path().to_string_lossy().to_string();
        let outcome = downloader
            .download_cancellable(
                &request,
                &stream(&url, AudioCodec::Mp3, false),
                Arc::new(AtomicBool::new(false)),
            )
            .await
            .expect("normal download must succeed");
        assert_eq!(outcome.bytes, 2048);
        assert!(Path::new(&outcome.output_path).is_file());
        let leftover_part = std::fs::read_dir(out_dir.path())
            .unwrap()
            .flatten()
            .any(|entry| entry.file_name().to_string_lossy().ends_with(".part"));
        assert!(!leftover_part);
        server.abort();
        let _ = server.await;
    }

    #[tokio::test]
    async fn local_copy_observes_cancel_flag_and_cleans_partial_file() {
        let client = NetworkClient::new(
            core_models::VpnMode::DirectOnly,
            None,
            network::SplitRouter::default(),
            "OmniMusic/test",
        )
        .unwrap();
        let downloader = Downloader::new(client);
        let dir = tempfile::tempdir().unwrap();
        let src = dir.path().join("source.bin");
        std::fs::write(&src, vec![b'x'; 300 * 1024]).unwrap();
        let dst = dir.path().join("copy.bin.part");
        let cancelled = AtomicBool::new(true);
        let error = downloader
            .copy_local_to_file(&src, &dst, &cancelled)
            .await
            .expect_err("cancel flag must abort the local copy");
        assert_eq!(error, DOWNLOAD_CANCELLED_ERROR);
        assert!(!dst.exists(), "partial file must be cleaned up");
        let active = AtomicBool::new(false);
        let bytes = downloader
            .copy_local_to_file(&src, &dst, &active)
            .await
            .unwrap();
        assert_eq!(bytes, 300 * 1024);
        assert_eq!(std::fs::metadata(&dst).unwrap().len(), 300 * 1024);
    }

    #[test]
    fn format_mismatch_is_rejected_explicitly() {
        let client = NetworkClient::new(
            core_models::VpnMode::DirectOnly,
            None,
            network::SplitRouter::default(),
            "OmniMusic/test",
        )
        .unwrap();
        let downloader = Downloader::new(client);
        let request = DownloadRequest {
            track: track("Song", "Artist"),
            output_directory: std::env::temp_dir().to_string_lossy().to_string(),
            format: "flac".into(),
            max_bitrate_kbps: None,
            embed_cover: false,
            save_lrc: false,
            lrc_text: None,
            index: 0,
        };
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let err = runtime
            .block_on(downloader.download(
                &request,
                &stream("https://example.invalid/a.mp3", AudioCodec::Mp3, false),
            ))
            .unwrap_err();
        assert!(err.contains("differs from resolved stream codec"));
    }

    #[test]
    fn compress_flac_to_opus_works_without_ffmpeg() {
        let dir = tempfile::tempdir().unwrap();
        let wav = dir.path().join("tone.wav");
        write_test_tone_wav(&wav, 1000, 440.0).unwrap();
        let out_dir = dir.path().join("compressed");
        let out = compress_flac_to_opus(&wav, &out_dir).unwrap();
        assert_eq!(out.file_name().and_then(|n| n.to_str()), Some("tone.opus"));
        let bytes = std::fs::read(&out).unwrap();
        assert_eq!(&bytes[..4], b"OggS");
        assert!(bytes.windows(8).any(|w| w == b"OpusHead"));
        assert!(bytes.windows(8).any(|w| w == b"OpusTags"));
        let decoded = transcode::decode_to_pcm(&out).unwrap();
        assert_eq!(decoded.sample_rate, 48_000);
        assert_eq!(decoded.channels, 2);
        assert!(
            decoded.duration_ms().abs_diff(1000) <= 60,
            "duration {}",
            decoded.duration_ms()
        );
        let leftover_part = std::fs::read_dir(&out_dir)
            .unwrap()
            .flatten()
            .any(|e| e.file_name().to_string_lossy().ends_with(".part"));
        assert!(!leftover_part);
        assert!(compress_flac_to_opus(&dir.path().join("missing.flac"), &out_dir).is_err());
    }

    #[test]
    fn decode_audio_mono_decodes_opus_in_process_and_honors_max_samples() {
        let dir = tempfile::tempdir().unwrap();
        let wav = dir.path().join("src.wav");
        write_test_tone_wav(&wav, 1000, 440.0).unwrap();
        let opus = compress_flac_to_opus(&wav, dir.path()).unwrap();
        let (samples, rate) = decode_audio_mono(&opus, None).unwrap();
        assert_eq!(rate, 22_050);
        assert!(
            (21_500..=22_600).contains(&samples.len()),
            "decoded mono len {}",
            samples.len()
        );
        assert!(samples.iter().any(|s| s.abs() > 0.1));
        let (limited, limited_rate) = decode_audio_mono(&opus, Some(4410)).unwrap();
        assert_eq!(limited_rate, 22_050);
        assert_eq!(limited.len(), 4410);
        assert!(decode_audio_mono(&dir.path().join("nope.mp3"), None).is_err());
    }
}
