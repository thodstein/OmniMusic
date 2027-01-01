//! Canonical OmniMusic domain contracts.
//!
//! Every type crossing the FFI boundary (flutter_rust_bridge / UniFFI) or the SQLite boundary is
//! defined here first. Provider-specific adapters map their wire formats into these types.

use std::collections::HashMap;

use serde::{Deserialize, Serialize};

pub mod public_keys;
pub mod stream_cache;
pub use public_keys::*;

/// Canonical media entity. It never contains a resolved audio stream URL: only stable metadata and
/// provider remote IDs (`source_hints`). The stream is resolved dynamically by `resolver`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CanonicalTrack {
    pub id: String,
    pub title: String,
    pub artists: Vec<String>,
    pub album: Option<String>,
    pub year: Option<u16>,
    pub track_number: Option<u16>,
    pub duration_ms: u64,
    pub isrc: Option<String>,
    pub is_explicit: bool,
    pub has_clean_version: bool,
    pub cover_url: Option<String>,
    pub local_cover_path: Option<String>,
    pub local_path: Option<String>,
    pub cache_status: CacheStatus,
    pub bitrate_kbps: Option<u32>,
    pub container: Option<String>,
    pub codec: Option<AudioCodec>,
    pub added_at_ms: i64,
    /// SourceId -> remote ID (for example `youtube` -> video id, `deezer` -> track id).
    pub source_hints: HashMap<String, String>,
    /// Virtual slice for tracks that live inside a single-image `.cue` sheet.
    pub cue: Option<CueSlice>,
}

impl CanonicalTrack {
    /// Creates a track with a fresh UUID v4 and current timestamp.
    pub fn new(title: impl Into<String>, artists: Vec<String>) -> Self {
        Self {
            id: uuid::Uuid::new_v4().to_string(),
            title: title.into(),
            artists,
            album: None,
            year: None,
            track_number: None,
            duration_ms: 0,
            isrc: None,
            is_explicit: false,
            has_clean_version: false,
            cover_url: None,
            local_cover_path: None,
            local_path: None,
            cache_status: CacheStatus::None,
            bitrate_kbps: None,
            container: None,
            codec: None,
            added_at_ms: now_ms(),
            source_hints: HashMap::new(),
            cue: None,
        }
    }

    /// Unique key used for cross-source deduplication.
    pub fn dedup_key(&self) -> String {
        let artists = self.artists.join("|").to_lowercase();
        format!(
            "{}::{}",
            normalize_for_match(&artists),
            normalize_for_match(&self.title)
        )
    }

    /// True when the entity is a virtual track carved out of a larger image by a CUE sheet.
    pub fn is_cue_track(&self) -> bool {
        self.cue.is_some()
    }
}

/// Current on-device availability of a canonical track.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum CacheStatus {
    #[default]
    None,
    Metadata,
    Cached,
    Downloaded,
}

/// Audio codecs supported by the OmniMusic pipeline.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AudioCodec {
    Flac,
    Alac,
    Wav,
    Opus,
    Aac,
    Mp3,
    Ogg,
}

impl AudioCodec {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Flac => "FLAC",
            Self::Alac => "ALAC",
            Self::Wav => "WAV",
            Self::Opus => "Opus",
            Self::Aac => "AAC",
            Self::Mp3 => "MP3",
            Self::Ogg => "OGG",
        }
    }

    pub fn is_lossless(self) -> bool {
        matches!(self, Self::Flac | Self::Alac | Self::Wav)
    }

    /// Maps a file extension (without dot) to a codec.
    pub fn from_extension(ext: &str) -> Option<Self> {
        match ext.to_ascii_lowercase().as_str() {
            "flac" => Some(Self::Flac),
            "alac" => Some(Self::Alac),
            "wav" => Some(Self::Wav),
            "opus" => Some(Self::Opus),
            "aac" | "m4a" => Some(Self::Aac),
            "mp3" => Some(Self::Mp3),
            "ogg" | "oga" => Some(Self::Ogg),
            _ => None,
        }
    }
}

/// Millisecond range used for SponsorBlock segments and CUE slices.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct TimeRange {
    pub start_ms: u64,
    pub end_ms: u64,
}

/// Runtime result of the cascade resolver, ready for `media_kit` / `Mpv`.
/// This type is transient and must never be persisted in Drift/SQLite.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct AudioStreamResult {
    pub url_or_path: String,
    pub codec: AudioCodec,
    pub container: String,
    pub bitrate_kbps: u32,
    pub sample_rate_hz: u32,
    pub bit_depth: Option<u8>,
    pub replay_gain_db: Option<f32>,
    pub source_id: String,
    pub is_lossless: bool,
    pub sponsorblock_skip_ranges: Vec<TimeRange>,
    /// Required session headers (`User-Agent`, `Referer`, ...) — runtime only.
    pub headers: HashMap<String, String>,
    /// Epoch milliseconds after which the URL should be re-resolved, when known.
    pub expires_at_ms: Option<i64>,
}

impl AudioStreamResult {
    pub fn is_expired(&self, now_ms: i64) -> bool {
        self.expires_at_ms.is_some_and(|exp| now_ms >= exp)
    }
}

/// Quality preference passed to source adapters.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct QualityProfile {
    pub prefer_lossless: bool,
    pub max_bitrate_kbps: Option<u32>,
    pub allow_video_fallback: bool,
}

impl Default for QualityProfile {
    fn default() -> Self {
        Self {
            prefer_lossless: true,
            max_bitrate_kbps: None,
            allow_video_fallback: true,
        }
    }
}

/// Optional filters for catalog search.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct SearchFilter {
    pub limit: u32,
    pub include_explicit: bool,
    pub country: Option<String>,
}

/// High-level network routing mode selected by the user.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum VpnMode {
    /// Russian endpoints go DIRECT, EU/world endpoints go through the in-app SOCKS5 proxy.
    #[default]
    Auto,
    /// All proxied traffic uses the selected outbound.
    VpnOnly,
    /// No proxy at all.
    DirectOnly,
}

/// Classification of a host for split routing.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RouteClass {
    /// Russian services: direct, never through the VPN tunnel.
    RfDirect,
    /// EU/world services: through the in-app SOCKS5 proxy when enabled.
    EuProxy,
    /// Local / unknown hosts: direct by default (fail-closed for RF leaks is about known RF hosts).
    DirectGlobal,
}

/// Decision for one host/URL under a routing mode.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RouteDecision {
    pub host: String,
    pub route_class: RouteClass,
    pub via_proxy: bool,
    pub reason: String,
}

/// Runtime state of the in-app proxy.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum VpnState {
    #[default]
    Stopped,
    Starting,
    Running,
    Error,
}

/// Public VPN status shown in the app header.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct VpnStatus {
    pub state: VpnState,
    pub mode: VpnMode,
    pub proxy_host: String,
    pub proxy_port: u16,
    pub active_node: Option<String>,
    pub latency_ms: Option<u32>,
    pub node_count: usize,
    pub last_error: Option<String>,
}

/// UI-safe summary of a VPN node (raw share links / secrets stay in secure storage).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VpnNodeSummary {
    pub id: String,
    pub label: String,
    pub protocol: String,
    pub host: String,
    pub port: u16,
    pub latency_ms: Option<u32>,
}

/// Slice of a larger audio image described by a `.cue` sheet.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CueSlice {
    pub cue_path: String,
    pub track_number: u16,
    pub index00_ms: u64,
    pub index01_ms: u64,
    pub end_ms: Option<u64>,
    pub file_name: String,
}

/// Result of a local folder scan.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Default)]
pub struct LocalScanReport {
    pub root: String,
    pub audio_files: usize,
    pub cue_sheets: usize,
    pub tracks: Vec<CanonicalTrack>,
    pub issues: Vec<ScanIssue>,
}

/// Non-fatal scanner problem (unreadable file, malformed CUE, ...).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ScanIssue {
    pub path: String,
    pub message: String,
}

/// Wave mood selector (03/01 contract, extended with Invigorating for «Бодрое»).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum WaveMood {
    #[default]
    Any,
    Energetic,
    Invigorating,
    Calm,
    Focus,
}

/// Vocal / language filter for «Моя волна».
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum VocalMode {
    #[default]
    Any,
    Instrumental,
    Russian,
    Foreign,
}

/// Parameters of the infinite recommendation stream.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WaveConfig {
    pub mood: WaveMood,
    pub discovery_ratio: f32,
    pub vocal_mode: VocalMode,
    pub exclude_artists: Vec<String>,
    pub history_window_hours: u32,
}

impl Default for WaveConfig {
    fn default() -> Self {
        Self {
            mood: WaveMood::Any,
            discovery_ratio: 0.3,
            vocal_mode: VocalMode::Any,
            exclude_artists: Vec::new(),
            history_window_hours: 72,
        }
    }
}

/// Local taste profile weights keyed by entity type and key.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, Default)]
pub struct TasteProfile {
    pub weights: HashMap<String, f64>,
    pub updated_at_ms: i64,
}

/// One playback event for local history / taste engine.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PlaybackHistoryEvent {
    pub track_id: String,
    pub started_at_ms: i64,
    pub ms_played: u64,
    pub completed: bool,
    pub skipped_early: bool,
    pub context: String,
}

/// Synchronized lyrics line.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LyricsLine {
    pub timestamp_ms: u64,
    pub text: String,
}

/// Lyrics payload returned by a lyrics provider.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LyricsPayload {
    pub provider: String,
    pub plain: Option<String>,
    pub synced: Vec<LyricsLine>,
    pub language: Option<String>,
}

/// Radio station routing policy (04 contract).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum RegionRoute {
    #[serde(rename = "DirectRF")]
    DirectRf,
    #[serde(rename = "ProxyEU")]
    ProxyEu,
    #[default]
    Auto,
}

/// Radio station entry (04 contract). `stream_url` is the documented radio exception.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RadioStation {
    pub id: String,
    pub name: String,
    pub stream_url: String,
    pub homepage: Option<String>,
    pub favicon_url: Option<String>,
    pub country_code: String,
    pub tags: Vec<String>,
    pub codec: String,
    pub bitrate_kbps: u32,
    pub region_route: RegionRoute,
    pub is_custom: bool,
}

/// Podcast show found via the public iTunes Search API or an RSS/Atom feed.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PodcastShow {
    pub id: String,
    pub title: String,
    pub author: String,
    pub feed_url: String,
    pub artwork_url: Option<String>,
    pub description: String,
    pub episode_count: u32,
}

/// Podcast episode parsed from a show feed. `audio_url` is a transient feed enclosure; it is
/// never persisted to SQLite (same policy as track stream URLs).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PodcastEpisode {
    pub id: String,
    pub show_title: String,
    pub title: String,
    pub description: String,
    pub audio_url: String,
    pub duration_ms: u64,
    pub published_at_ms: Option<i64>,
    pub artwork_url: Option<String>,
}

/// Parsed podcast feed: show metadata plus its episodes (newest first).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PodcastFeed {
    pub show: PodcastShow,
    pub episodes: Vec<PodcastEpisode>,
}

/// ICY metadata event parsed from a live radio stream.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct IcyMetadataEvent {
    pub raw_title: String,
    pub parsed_artist: Option<String>,
    pub parsed_track: Option<String>,
    pub timestamp_ms: i64,
}

/// Recording configuration for a live radio stream.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct StreamRecordingConfig {
    pub station_id: String,
    pub output_directory: String,
    pub split_by_track: bool,
}

/// Current epoch timestamp in milliseconds.
pub fn now_ms() -> i64 {
    use std::time::{SystemTime, UNIX_EPOCH};
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

/// Lowercases and strips common decoration for fuzzy `Artist + Title` matching.
pub fn normalize_for_match(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut depth = 0usize;
    for ch in input.chars() {
        match ch {
            '(' | '[' | '{' => depth += 1,
            ')' | ']' | '}' => depth = depth.saturating_sub(1),
            _ if depth == 0 => {
                if ch.is_alphanumeric() {
                    out.extend(ch.to_lowercase());
                } else if !out.ends_with(' ') && !out.is_empty() {
                    out.push(' ');
                }
            }
            _ => {}
        }
    }
    // Strip decorations left without brackets.
    let mut cleaned = out.trim().to_string();
    for token in [
        "remastered",
        "remaster",
        "explicit",
        "clean",
        "single",
        "radio edit",
        "official audio",
        "official video",
        "lyrics",
        "lyric video",
        "hd",
        "hq",
    ] {
        cleaned = cleaned.replace(&format!(" {token}"), "");
        if cleaned == token {
            cleaned.clear();
        }
    }
    cleaned.trim().to_string()
}

#[cfg(test)]
#[allow(clippy::items_after_test_module)]
mod tests {
    use super::*;

    #[test]
    fn canonical_track_roundtrip_has_no_stream_url_field() {
        let mut t = CanonicalTrack::new("Around the World", vec!["Daft Punk".into()]);
        t.album = Some("Homework".into());
        t.duration_ms = 429_000;
        t.source_hints
            .insert("youtube".into(), "K0HSD_i2DvA".into());
        let json = serde_json::to_string(&t).unwrap();
        assert!(!json.contains("stream_url"));
        assert!(!json.contains("http://"));
        let back: CanonicalTrack = serde_json::from_str(&json).unwrap();
        assert_eq!(t, back);
    }

    #[test]
    fn normalize_strips_decorations_and_brackets() {
        assert_eq!(
            normalize_for_match("Daft Punk - Around The World (Official Audio) [Remastered]"),
            "daft punk around the world"
        );
        assert_eq!(normalize_for_match("Song (Explicit)"), "song");
    }

    #[test]
    fn codec_lossless_flags() {
        assert!(AudioCodec::Flac.is_lossless());
        assert!(!AudioCodec::Opus.is_lossless());
        assert_eq!(AudioCodec::from_extension("FLAC"), Some(AudioCodec::Flac));
        assert_eq!(AudioCodec::from_extension("m4a"), Some(AudioCodec::Aac));
    }

    #[test]
    fn stream_expiry_check() {
        let mut s = AudioStreamResult {
            url_or_path: "https://example.invalid/stream".into(),
            codec: AudioCodec::Opus,
            container: "webm".into(),
            bitrate_kbps: 160,
            sample_rate_hz: 48_000,
            bit_depth: None,
            replay_gain_db: None,
            source_id: "youtube".into(),
            is_lossless: false,
            sponsorblock_skip_ranges: vec![],
            headers: HashMap::new(),
            expires_at_ms: Some(1_000),
        };
        assert!(s.is_expired(1_000));
        s.expires_at_ms = None;
        assert!(!s.is_expired(i64::MAX));
    }

    #[test]
    fn radio_fallback_deserializes_variants() {
        let r: RegionRoute = serde_json::from_str("\"DirectRF\"").unwrap();
        assert_eq!(r, RegionRoute::DirectRf);
        let r: RegionRoute = serde_json::from_str("\"ProxyEU\"").unwrap();
        assert_eq!(r, RegionRoute::ProxyEu);
    }
}

// ---------------------------------------------------------------------------------------------
// Sprint 2-7 domain contracts (shared by core_api FRB and uniffi_bridge).
// ---------------------------------------------------------------------------------------------

/// Health state of one remote/local service in the diagnostics screen.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum HealthState {
    Ok,
    Degraded,
    Blocked,
    Disabled,
    Error,
}

/// One service probe result.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HealthItem {
    pub service: String,
    pub state: HealthState,
    pub latency_ms: Option<u32>,
    pub detail: String,
    pub route: String,
}

/// Aggregated diagnostics report with a sanitized export body.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HealthReport {
    pub generated_at_ms: i64,
    pub items: Vec<HealthItem>,
    pub exported_log: String,
}

/// 10-band equalizer preset. `bands_db` has 10 gains in dB [-15, +15] for
/// 31, 62, 125, 250, 500, 1k, 2k, 4k, 8k, 16k Hz.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct EqPreset {
    pub id: String,
    pub name: String,
    pub bands_db: Vec<f32>,
    pub output_device_id: Option<String>,
    pub builtin: bool,
    pub updated_at_ms: i64,
}

/// Parametric AutoEQ preset (bands are arbitrary `(hz, gain_db, q)` triples).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct AutoEqBand {
    pub freq_hz: f32,
    pub gain_db: f32,
    pub q: f32,
    /// AutoEQ filter type: `PK` (peaking), `LSC` (low shelf) or `HSC` (high shelf).
    #[serde(default)]
    pub kind: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct AutoEqPreset {
    pub model_id: String,
    pub name: String,
    pub source: String,
    pub bands: Vec<AutoEqBand>,
}

/// Complete client-side DSP configuration. Applied through libmpv `af` filters and/or Media3.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DspConfig {
    pub replay_gain_enabled: bool,
    pub target_lufs: f32,
    pub preamp_db: f32,
    pub eq_bands_db: Vec<f32>,
    pub auto_eq_model: Option<String>,
    #[serde(default)]
    pub auto_eq_bands: Vec<AutoEqBand>,
    pub drc_enabled: bool,
    pub drc_threshold_db: f32,
    pub drc_ratio: f32,
    pub skip_silence_enabled: bool,
    pub silence_threshold_db: f32,
    pub vocal_remover_enabled: bool,
    pub mono_downmix: bool,
    pub balance: f32,
    pub micro_fade_ms: u32,
    pub crossfade_ms: u32,
    pub gapless: bool,
    pub speed: f32,
    pub pitch_semitones: f32,
    pub ab_loop: Option<TimeRange>,
    pub output_device_id: Option<String>,
    pub bit_perfect: bool,
    pub usb_dac_direct: bool,
    /// Stereo widening / spatial effect 0.0..=1.0 (`None`/0 = off).
    #[serde(default)]
    pub spatial_width: Option<f32>,
    /// Reverb mix 0.0..=1.0 (`None`/0 = off).
    #[serde(default)]
    pub reverb_mix: Option<f32>,
}

impl Default for DspConfig {
    fn default() -> Self {
        Self {
            replay_gain_enabled: false,
            target_lufs: -14.0,
            preamp_db: 0.0,
            eq_bands_db: vec![0.0; 10],
            auto_eq_model: None,
            auto_eq_bands: Vec::new(),
            drc_enabled: false,
            drc_threshold_db: -18.0,
            drc_ratio: 3.0,
            skip_silence_enabled: false,
            silence_threshold_db: -45.0,
            vocal_remover_enabled: false,
            mono_downmix: false,
            balance: 0.0,
            micro_fade_ms: 150,
            crossfade_ms: 0,
            gapless: true,
            speed: 1.0,
            pitch_semitones: 0.0,
            ab_loop: None,
            output_device_id: None,
            bit_perfect: false,
            usb_dac_direct: false,
            spatial_width: None,
            reverb_mix: None,
        }
    }
}

/// Download queue entry persisted by the client.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DownloadStatus {
    Pending,
    Downloading,
    Paused,
    Done,
    Failed,
    Cancelled,
}

/// Request to resolve and store one track offline.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DownloadRequest {
    pub track: CanonicalTrack,
    pub output_directory: String,
    /// `auto`, `flac`, `opus` or `mp3`.
    pub format: String,
    pub max_bitrate_kbps: Option<u32>,
    pub embed_cover: bool,
    pub save_lrc: bool,
    pub lrc_text: Option<String>,
    pub index: u32,
}

/// Result of a completed download.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DownloadOutcome {
    pub output_path: String,
    pub bytes: u64,
    pub codec: AudioCodec,
    pub bitrate_kbps: u32,
    pub source_id: String,
    pub duration_ms: u64,
    pub indexed: bool,
}

/// Lyrics cascade result.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LyricsBundle {
    pub lyrics: Option<LyricsPayload>,
    pub translation: Option<LyricsPayload>,
    pub attempts: Vec<String>,
}

/// «Моя волна» ranking result.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WavePlan {
    pub tracks: Vec<CanonicalTrack>,
    pub scores: Vec<f64>,
    pub reason: String,
}

/// One entry in Local Wrapped top lists.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WrappedItem {
    pub key: String,
    pub label: String,
    pub play_count: u32,
    pub total_ms: u64,
}

/// Local Wrapped statistics for a period.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WrappedStats {
    pub period_start_ms: i64,
    pub period_end_ms: i64,
    pub total_ms: u64,
    pub play_count: u32,
    pub top_tracks: Vec<WrappedItem>,
    pub top_artists: Vec<WrappedItem>,
    pub top_albums: Vec<WrappedItem>,
    pub hourly_heatmap: Vec<u32>,
    pub daily_counts: Vec<u32>,
}

/// Chord/tab sheet (ChordPro-ish plain text plus parsed diagrams).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChordDiagram {
    pub name: String,
    /// Six strings (low E -> high E), -1 = muted, 0 = open, 1..24 = fret.
    pub frets: Vec<i8>,
    pub base_fret: u8,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChordSheet {
    pub title: String,
    pub artist: String,
    pub original_key: Option<String>,
    pub content: String,
    pub format: String,
    pub source: String,
    pub diagrams: Vec<ChordDiagram>,
}

/// Parsed playlist import entry.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ImportEntry {
    pub artist: String,
    pub title: String,
    pub album: Option<String>,
    pub duration_ms: Option<u64>,
    pub isrc: Option<String>,
    pub source_hint: Option<String>,
}

/// Playlist import parser result.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ImportParseResult {
    pub source: String,
    pub playlist_name: Option<String>,
    pub entries: Vec<ImportEntry>,
}

/// Result of matching imported entries against catalog sources.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ImportMatch {
    pub entry: ImportEntry,
    pub matched: Option<CanonicalTrack>,
    pub score: i32,
    pub attempted_sources: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ImportReport {
    pub source: String,
    pub playlist_name: Option<String>,
    pub total: u32,
    pub matched: u32,
    pub items: Vec<ImportMatch>,
    pub source_errors: Vec<String>,
}

/// Storage quota/usage report.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct StorageEntry {
    pub path: String,
    pub bytes: u64,
    pub modified_at_ms: i64,
    pub kind: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct StorageReport {
    pub root: String,
    pub cache_bytes: u64,
    pub downloads_bytes: u64,
    pub recordings_bytes: u64,
    pub covers_bytes: u64,
    pub db_bytes: u64,
    pub quota_bytes: u64,
    pub entries: Vec<StorageEntry>,
}

/// Local library audit result.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DuplicateGroup {
    pub key: String,
    pub track_ids: Vec<String>,
    pub reason: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AuditIssueItem {
    pub track_id: String,
    pub path: Option<String>,
    pub issue: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LibraryAuditReport {
    pub total_tracks: u32,
    pub duplicates: Vec<DuplicateGroup>,
    pub issues: Vec<AuditIssueItem>,
}

/// Release manifest entry parsed from `latest.json` or GitHub Releases API.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReleaseInfo {
    pub version: String,
    pub tag: String,
    pub changelog: String,
    pub android_url: Option<String>,
    pub android_sha256: Option<String>,
    pub windows_url: Option<String>,
    pub windows_sha256: Option<String>,
    pub published_at: Option<String>,
}

/// Result of checking for a newer app version.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UpdateCheck {
    pub current_version: String,
    pub latest: Option<ReleaseInfo>,
    pub update_available: bool,
    pub platform_asset_url: Option<String>,
    pub platform_sha256: Option<String>,
    pub detail: String,
}

/// Result of downloading and verifying an update package.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UpdateDownload {
    pub path: String,
    pub bytes: u64,
    pub sha256: String,
    pub verified: bool,
}

/// Result of hot-reloading `endpoints_override.json` from a remote URL.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EndpointsUpdate {
    pub saved_path: String,
    pub schema_version: u32,
    pub updated_at: String,
    pub bytes: usize,
}

/// Zero-knowledge sync: derived key material never leaves the device.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SyncKeyMaterial {
    /// Hex-encoded Argon2id auth hash sent to the sync server (never the password).
    pub auth_hash_hex: String,
    /// Hex-encoded 32-byte master key for XChaCha20-Poly1305 (store only in secure storage).
    pub encryption_key_hex: String,
}

/// Encrypted sync snapshot transport envelope.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EncryptedSnapshot {
    pub version: u32,
    pub nonce_hex: String,
    pub ciphertext_base64: String,
    pub created_at_ms: i64,
    pub device_id: String,
}

/// One LWW document in a sync snapshot.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SyncDocument {
    pub collection: String,
    pub entity_id: String,
    pub payload_json: String,
    pub updated_at_ms: i64,
    pub deleted: bool,
}

/// Login/session result from the self-hosted sync server.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SyncSession {
    pub username: String,
    pub token: String,
    pub server_url: String,
    pub expires_at_ms: Option<i64>,
}

/// LAN playback session state (Handoff / Connect / Jam).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct LanPlaybackState {
    pub track_id: Option<String>,
    pub track: Option<CanonicalTrack>,
    pub position_ms: u64,
    pub is_playing: bool,
    pub volume: f32,
    pub queue: Vec<CanonicalTrack>,
    pub updated_at_ms: i64,
    pub host_name: String,
    pub jam_mode: bool,
}

/// Track BPM/Camelot/energy features for Harmonic Automix.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct TrackFeatures {
    pub bpm: Option<f32>,
    pub camelot: Option<String>,
    pub energy: Option<f32>,
}

/// Parsed network metadata from a live ICY stream.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct IcyStreamMetadata {
    pub icy_name: Option<String>,
    pub icy_genre: Option<String>,
    pub icy_bitrate: Option<u32>,
    pub current_title: Option<String>,
}

/// Active recording status.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RadioRecordingStatus {
    pub station_id: String,
    pub path: String,
    pub bytes: u64,
    pub active: bool,
}

/// Smart alarm runtime description.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AlarmEntry {
    pub id: String,
    pub label: String,
    pub hour: u8,
    pub minute: u8,
    pub days_mask: u8,
    pub source_type: String,
    pub source_ref: Option<String>,
    pub fade_seconds: u32,
    pub enabled: bool,
    pub last_fired_date: Option<String>,
}

/// Aggregated result of the meta-catalog contour (Deezer, iTunes, MusicBrainz, YTM).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CatalogSearchResponse {
    pub tracks: Vec<CanonicalTrack>,
    pub providers_ok: Vec<String>,
    pub provider_errors: Vec<String>,
}

/// New release discovered for a tracked artist (Release Radar).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ArtistRelease {
    pub artist: String,
    pub title: String,
    pub album: Option<String>,
    pub release_date: Option<String>,
    pub cover_url: Option<String>,
    pub source_id: String,
    pub remote_id: String,
}

/// One searchable AutoEQ profile from the bundled 5000+ model index.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AutoEqModel {
    pub model_id: String,
    pub name: String,
    pub path: String,
    pub source: String,
    pub rig: String,
}

/// Preamp + parametric bands parsed from AutoEQ ParametricEQ.txt.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct AutoEqProfile {
    pub model_id: String,
    pub preamp_db: f32,
    pub bands: Vec<AutoEqBand>,
    pub raw: String,
}

/// Parsed deep link from a streaming service URL.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeepLinkInfo {
    pub service: String,
    pub kind: String,
    pub id: String,
}

/// Normalized result of importing a public playlist, album or track from an external service
/// (`spotify`, `apple_music`, `deezer`, `tidal` or `amazon_music`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ServicePlaylistImport {
    pub service: String,
    pub kind: String,
    pub id: String,
    pub name: String,
    pub owner: Option<String>,
    pub description: Option<String>,
    pub cover_url: Option<String>,
    pub tracks: Vec<CanonicalTrack>,
}

/// LAN clock sync sample for Jam drift compensation.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ClockSync {
    pub rtt_ms: u64,
    pub offset_ms: i64,
    pub server_time_ms: i64,
}
