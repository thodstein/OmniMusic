//! Dart-facing facade generated through flutter_rust_bridge v2.
//!
//! This crate contains no business logic: every function delegates to the canonical crates
//! (`sources`, `resolver`, `network`, `vpn_engine`). Contracts live in `core_models`.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use accounts::{SpotifyClient, YtAccountClient};
use chords_provider as chords_core;
pub use core_models::{
    ArtistRelease, AudioCodec, AudioStreamResult, AuditIssueItem, AutoEqBand, AutoEqModel,
    AutoEqPreset, AutoEqProfile, CacheStatus, CanonicalTrack, CatalogSearchResponse, ChordDiagram,
    ChordSheet, ClockSync, CueSlice, DeepLinkInfo, DownloadOutcome, DownloadRequest,
    DownloadStatus, DspConfig, DuplicateGroup, EncryptedSnapshot, EndpointsUpdate, EqPreset,
    HealthItem, HealthReport, HealthState, IcyMetadataEvent, IcyStreamMetadata, ImportEntry,
    ImportMatch, ImportParseResult, ImportReport, LanPlaybackState, LibraryAuditReport,
    LocalScanReport, LyricsBundle, LyricsLine, LyricsPayload, PlaybackHistoryEvent, PodcastEpisode,
    PodcastFeed, PodcastShow, QualityProfile, RadioRecordingStatus, RadioStation, RegionRoute,
    ReleaseInfo, RouteClass, RouteDecision, ScanIssue, ServicePlaylistImport, StorageEntry,
    StorageReport, StreamRecordingConfig, SyncDocument, SyncKeyMaterial, SyncSession, TasteProfile,
    TimeRange, TrackFeatures, UpdateCheck, UpdateDownload, VocalMode, VpnMode, VpnNodeSummary,
    VpnState, VpnStatus, WaveConfig, WaveMood, WavePlan, WrappedItem, WrappedStats,
};
use deezer_full::{DeezerFullSource, DeezerSession};
use downloader as downloader_core;
use dsp as dsp_core;
use lyrics as lyrics_core;
use meta_aggregator::MetaAggregator;
use network::{EndpointsConfig, NetworkClient, SplitRouter};
use plugin_traits::{MusicSource, SourceError};
use radio_engine::{route_mode_for_station, RadioEngine};
use resolver::CascadeResolver;
use serde_json::Value;
use sources::{
    export_opml, export_playlist, export_radio_m3u, parse_deep_link, parse_import_input,
    parse_opml, scan_directory, AudiusSource, BandcampSource, JioSaavnSource, LosslessRelaySource,
    MonochromeConfig, MonochromeSource, MuzofondSource, OpenSubsonicSource, PodcastClient,
    QobuzCredentials, QobuzSource, SoundCloudSource, YoutubeVideoFallback, YtmSource,
};
use sync_engine as sync_core;
use trackers::{AcoustIdClient, LastFmClient, ListenBrainzClient, ScrobbleTrack};
use updater as updater_core;
use vpn_engine::{resolve_singbox_binary, validate_loopback_only_config, VpnEngine, VpnSettings};
use wave_engine as wave_core;

const EMBEDDED_ENDPOINTS: &str = include_str!("../../../../config/endpoints_override.json");
const USER_AGENT: &str = "OmniMusic/0.1 (Android/Windows; +https://github.com/thodstein/OmniMusic)";

// ---------------------------------------------------------------------------------------------
// flutter_rust_bridge mirrors for contracts defined in `core_models`.
// Change the source type first, then mirror it here and regenerate both bridges (cargo xtask codegen).
// ---------------------------------------------------------------------------------------------

#[flutter_rust_bridge::frb(mirror(CanonicalTrack))]
pub struct _CanonicalTrack {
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
    pub source_hints: HashMap<String, String>,
    pub cue: Option<CueSlice>,
}

#[flutter_rust_bridge::frb(mirror(CacheStatus))]
pub enum _CacheStatus {
    None,
    Metadata,
    Cached,
    Downloaded,
}

#[flutter_rust_bridge::frb(mirror(AudioCodec))]
pub enum _AudioCodec {
    Flac,
    Alac,
    Wav,
    Opus,
    Aac,
    Mp3,
    Ogg,
}

#[flutter_rust_bridge::frb(mirror(CueSlice))]
pub struct _CueSlice {
    pub cue_path: String,
    pub track_number: u16,
    pub index00_ms: u64,
    pub index01_ms: u64,
    pub end_ms: Option<u64>,
    pub file_name: String,
}

#[flutter_rust_bridge::frb(mirror(TimeRange))]
pub struct _TimeRange {
    pub start_ms: u64,
    pub end_ms: u64,
}

#[flutter_rust_bridge::frb(mirror(AudioStreamResult))]
pub struct _AudioStreamResult {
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
    pub headers: HashMap<String, String>,
    pub expires_at_ms: Option<i64>,
}

#[flutter_rust_bridge::frb(mirror(ScanIssue))]
pub struct _ScanIssue {
    pub path: String,
    pub message: String,
}

#[flutter_rust_bridge::frb(mirror(LocalScanReport))]
pub struct _LocalScanReport {
    pub root: String,
    pub audio_files: usize,
    pub cue_sheets: usize,
    pub tracks: Vec<CanonicalTrack>,
    pub issues: Vec<ScanIssue>,
}

#[flutter_rust_bridge::frb(mirror(VpnMode))]
pub enum _VpnMode {
    Auto,
    VpnOnly,
    DirectOnly,
}

#[flutter_rust_bridge::frb(mirror(RouteClass))]
pub enum _RouteClass {
    RfDirect,
    EuProxy,
    DirectGlobal,
}

#[flutter_rust_bridge::frb(mirror(RouteDecision))]
pub struct _RouteDecision {
    pub host: String,
    pub route_class: RouteClass,
    pub via_proxy: bool,
    pub reason: String,
}

#[flutter_rust_bridge::frb(mirror(VpnState))]
pub enum _VpnState {
    Stopped,
    Starting,
    Running,
    Error,
}

#[flutter_rust_bridge::frb(mirror(VpnStatus))]
pub struct _VpnStatus {
    pub state: VpnState,
    pub mode: VpnMode,
    pub proxy_host: String,
    pub proxy_port: u16,
    pub active_node: Option<String>,
    pub latency_ms: Option<u32>,
    pub node_count: usize,
    pub last_error: Option<String>,
}

#[flutter_rust_bridge::frb(mirror(VpnNodeSummary))]
pub struct _VpnNodeSummary {
    pub id: String,
    pub label: String,
    pub protocol: String,
    pub host: String,
    pub port: u16,
    pub latency_ms: Option<u32>,
}

#[flutter_rust_bridge::frb(mirror(CatalogSearchResponse))]
pub struct _CatalogSearchResponse {
    pub tracks: Vec<CanonicalTrack>,
    pub providers_ok: Vec<String>,
    pub provider_errors: Vec<String>,
}

#[flutter_rust_bridge::frb(mirror(ArtistRelease))]
pub struct _ArtistRelease {
    pub artist: String,
    pub title: String,
    pub album: Option<String>,
    pub release_date: Option<String>,
    pub cover_url: Option<String>,
    pub source_id: String,
    pub remote_id: String,
}

#[flutter_rust_bridge::frb(mirror(HealthState))]
pub enum _HealthState {
    Ok,
    Degraded,
    Blocked,
    Disabled,
    Error,
}

#[flutter_rust_bridge::frb(mirror(HealthItem))]
pub struct _HealthItem {
    pub service: String,
    pub state: HealthState,
    pub latency_ms: Option<u32>,
    pub detail: String,
    pub route: String,
}

#[flutter_rust_bridge::frb(mirror(HealthReport))]
pub struct _HealthReport {
    pub generated_at_ms: i64,
    pub items: Vec<HealthItem>,
    pub exported_log: String,
}

#[flutter_rust_bridge::frb(mirror(EqPreset))]
pub struct _EqPreset {
    pub id: String,
    pub name: String,
    pub bands_db: Vec<f32>,
    pub output_device_id: Option<String>,
    pub builtin: bool,
    pub updated_at_ms: i64,
}

#[flutter_rust_bridge::frb(mirror(AutoEqBand))]
pub struct _AutoEqBand {
    pub freq_hz: f32,
    pub gain_db: f32,
    pub q: f32,
    pub kind: String,
}

#[flutter_rust_bridge::frb(mirror(AutoEqModel))]
pub struct _AutoEqModel {
    pub model_id: String,
    pub name: String,
    pub path: String,
    pub source: String,
    pub rig: String,
}

#[flutter_rust_bridge::frb(mirror(AutoEqPreset))]
pub struct _AutoEqPreset {
    pub model_id: String,
    pub name: String,
    pub source: String,
    pub bands: Vec<AutoEqBand>,
}

#[flutter_rust_bridge::frb(mirror(AutoEqProfile))]
pub struct _AutoEqProfile {
    pub model_id: String,
    pub preamp_db: f32,
    pub bands: Vec<AutoEqBand>,
    pub raw: String,
}

#[flutter_rust_bridge::frb(mirror(DspConfig))]
pub struct _DspConfig {
    pub replay_gain_enabled: bool,
    pub target_lufs: f32,
    pub preamp_db: f32,
    pub eq_bands_db: Vec<f32>,
    pub auto_eq_model: Option<String>,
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
    pub spatial_width: Option<f32>,
    pub reverb_mix: Option<f32>,
}

#[flutter_rust_bridge::frb(mirror(DownloadStatus))]
pub enum _DownloadStatus {
    Pending,
    Downloading,
    Paused,
    Done,
    Failed,
    Cancelled,
}

#[flutter_rust_bridge::frb(mirror(DownloadRequest))]
pub struct _DownloadRequest {
    pub track: CanonicalTrack,
    pub output_directory: String,
    pub format: String,
    pub max_bitrate_kbps: Option<u32>,
    pub embed_cover: bool,
    pub save_lrc: bool,
    pub lrc_text: Option<String>,
    pub index: u32,
}

#[flutter_rust_bridge::frb(mirror(DownloadOutcome))]
pub struct _DownloadOutcome {
    pub output_path: String,
    pub bytes: u64,
    pub codec: AudioCodec,
    pub bitrate_kbps: u32,
    pub source_id: String,
    pub duration_ms: u64,
    pub indexed: bool,
}

#[flutter_rust_bridge::frb(mirror(LyricsLine))]
pub struct _LyricsLine {
    pub timestamp_ms: u64,
    pub text: String,
}

#[flutter_rust_bridge::frb(mirror(LyricsPayload))]
pub struct _LyricsPayload {
    pub provider: String,
    pub plain: Option<String>,
    pub synced: Vec<LyricsLine>,
    pub language: Option<String>,
}

#[flutter_rust_bridge::frb(mirror(LyricsBundle))]
pub struct _LyricsBundle {
    pub lyrics: Option<LyricsPayload>,
    pub translation: Option<LyricsPayload>,
    pub attempts: Vec<String>,
}

#[flutter_rust_bridge::frb(mirror(WaveMood))]
pub enum _WaveMood {
    Any,
    Energetic,
    Invigorating,
    Calm,
    Focus,
}

#[flutter_rust_bridge::frb(mirror(VocalMode))]
pub enum _VocalMode {
    Any,
    Instrumental,
    Russian,
    Foreign,
}

#[flutter_rust_bridge::frb(mirror(WaveConfig))]
pub struct _WaveConfig {
    pub mood: WaveMood,
    pub discovery_ratio: f32,
    pub vocal_mode: VocalMode,
    pub exclude_artists: Vec<String>,
    pub history_window_hours: u32,
}

#[flutter_rust_bridge::frb(mirror(TasteProfile))]
pub struct _TasteProfile {
    pub weights: HashMap<String, f64>,
    pub updated_at_ms: i64,
}

#[flutter_rust_bridge::frb(mirror(PlaybackHistoryEvent))]
pub struct _PlaybackHistoryEvent {
    pub track_id: String,
    pub started_at_ms: i64,
    pub ms_played: u64,
    pub completed: bool,
    pub skipped_early: bool,
    pub context: String,
}

#[flutter_rust_bridge::frb(mirror(WavePlan))]
pub struct _WavePlan {
    pub tracks: Vec<CanonicalTrack>,
    pub scores: Vec<f64>,
    pub reason: String,
}

#[flutter_rust_bridge::frb(mirror(WrappedItem))]
pub struct _WrappedItem {
    pub key: String,
    pub label: String,
    pub play_count: u32,
    pub total_ms: u64,
}

#[flutter_rust_bridge::frb(mirror(WrappedStats))]
pub struct _WrappedStats {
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

#[flutter_rust_bridge::frb(mirror(TrackFeatures))]
pub struct _TrackFeatures {
    pub bpm: Option<f32>,
    pub camelot: Option<String>,
    pub energy: Option<f32>,
}

#[flutter_rust_bridge::frb(mirror(RegionRoute))]
pub enum _RegionRoute {
    DirectRf,
    ProxyEu,
    Auto,
}

#[flutter_rust_bridge::frb(mirror(RadioStation))]
pub struct _RadioStation {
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

#[flutter_rust_bridge::frb(mirror(IcyMetadataEvent))]
pub struct _IcyMetadataEvent {
    pub raw_title: String,
    pub parsed_artist: Option<String>,
    pub parsed_track: Option<String>,
    pub timestamp_ms: i64,
}

#[flutter_rust_bridge::frb(mirror(PodcastShow))]
pub struct _PodcastShow {
    pub id: String,
    pub title: String,
    pub author: String,
    pub feed_url: String,
    pub artwork_url: Option<String>,
    pub description: String,
    pub episode_count: u32,
}

#[flutter_rust_bridge::frb(mirror(PodcastEpisode))]
pub struct _PodcastEpisode {
    pub id: String,
    pub show_title: String,
    pub title: String,
    pub description: String,
    pub audio_url: String,
    pub duration_ms: u64,
    pub published_at_ms: Option<i64>,
    pub artwork_url: Option<String>,
}

#[flutter_rust_bridge::frb(mirror(PodcastFeed))]
pub struct _PodcastFeed {
    pub show: PodcastShow,
    pub episodes: Vec<PodcastEpisode>,
}

#[flutter_rust_bridge::frb(mirror(StreamRecordingConfig))]
pub struct _StreamRecordingConfig {
    pub station_id: String,
    pub output_directory: String,
    pub split_by_track: bool,
}

#[flutter_rust_bridge::frb(mirror(IcyStreamMetadata))]
pub struct _IcyStreamMetadata {
    pub icy_name: Option<String>,
    pub icy_genre: Option<String>,
    pub icy_bitrate: Option<u32>,
    pub current_title: Option<String>,
}

#[flutter_rust_bridge::frb(mirror(RadioRecordingStatus))]
pub struct _RadioRecordingStatus {
    pub station_id: String,
    pub path: String,
    pub bytes: u64,
    pub active: bool,
}

#[flutter_rust_bridge::frb(mirror(ChordDiagram))]
pub struct _ChordDiagram {
    pub name: String,
    pub frets: Vec<i8>,
    pub base_fret: u8,
}

#[flutter_rust_bridge::frb(mirror(ChordSheet))]
pub struct _ChordSheet {
    pub title: String,
    pub artist: String,
    pub original_key: Option<String>,
    pub content: String,
    pub format: String,
    pub source: String,
    pub diagrams: Vec<ChordDiagram>,
}

#[flutter_rust_bridge::frb(mirror(ImportEntry))]
pub struct _ImportEntry {
    pub artist: String,
    pub title: String,
    pub album: Option<String>,
    pub duration_ms: Option<u64>,
    pub isrc: Option<String>,
    pub source_hint: Option<String>,
}

#[flutter_rust_bridge::frb(mirror(ImportParseResult))]
pub struct _ImportParseResult {
    pub source: String,
    pub playlist_name: Option<String>,
    pub entries: Vec<ImportEntry>,
}

#[flutter_rust_bridge::frb(mirror(ImportMatch))]
pub struct _ImportMatch {
    pub entry: ImportEntry,
    pub matched: Option<CanonicalTrack>,
    pub score: i32,
    pub attempted_sources: Vec<String>,
}

#[flutter_rust_bridge::frb(mirror(ImportReport))]
pub struct _ImportReport {
    pub source: String,
    pub playlist_name: Option<String>,
    pub total: u32,
    pub matched: u32,
    pub items: Vec<ImportMatch>,
    pub source_errors: Vec<String>,
}

#[flutter_rust_bridge::frb(mirror(DeepLinkInfo))]
pub struct _DeepLinkInfo {
    pub service: String,
    pub kind: String,
    pub id: String,
}

#[flutter_rust_bridge::frb(mirror(ServicePlaylistImport))]
pub struct _ServicePlaylistImport {
    pub service: String,
    pub kind: String,
    pub id: String,
    pub name: String,
    pub owner: Option<String>,
    pub description: Option<String>,
    pub cover_url: Option<String>,
    pub tracks: Vec<CanonicalTrack>,
}

#[flutter_rust_bridge::frb(mirror(StorageEntry))]
pub struct _StorageEntry {
    pub path: String,
    pub bytes: u64,
    pub modified_at_ms: i64,
    pub kind: String,
}

#[flutter_rust_bridge::frb(mirror(StorageReport))]
pub struct _StorageReport {
    pub root: String,
    pub cache_bytes: u64,
    pub downloads_bytes: u64,
    pub recordings_bytes: u64,
    pub covers_bytes: u64,
    pub db_bytes: u64,
    pub quota_bytes: u64,
    pub entries: Vec<StorageEntry>,
}

#[flutter_rust_bridge::frb(mirror(DuplicateGroup))]
pub struct _DuplicateGroup {
    pub key: String,
    pub track_ids: Vec<String>,
    pub reason: String,
}

#[flutter_rust_bridge::frb(mirror(AuditIssueItem))]
pub struct _AuditIssueItem {
    pub track_id: String,
    pub path: Option<String>,
    pub issue: String,
}

#[flutter_rust_bridge::frb(mirror(LibraryAuditReport))]
pub struct _LibraryAuditReport {
    pub total_tracks: u32,
    pub duplicates: Vec<DuplicateGroup>,
    pub issues: Vec<AuditIssueItem>,
}

#[flutter_rust_bridge::frb(mirror(ReleaseInfo))]
pub struct _ReleaseInfo {
    pub version: String,
    pub tag: String,
    pub changelog: String,
    pub android_url: Option<String>,
    pub android_sha256: Option<String>,
    pub windows_url: Option<String>,
    pub windows_sha256: Option<String>,
    pub published_at: Option<String>,
}

#[flutter_rust_bridge::frb(mirror(UpdateCheck))]
pub struct _UpdateCheck {
    pub current_version: String,
    pub latest: Option<ReleaseInfo>,
    pub update_available: bool,
    pub platform_asset_url: Option<String>,
    pub platform_sha256: Option<String>,
    pub detail: String,
}

#[flutter_rust_bridge::frb(mirror(UpdateDownload))]
pub struct _UpdateDownload {
    pub path: String,
    pub bytes: u64,
    pub sha256: String,
    pub verified: bool,
}

#[flutter_rust_bridge::frb(mirror(EndpointsUpdate))]
pub struct _EndpointsUpdate {
    pub saved_path: String,
    pub schema_version: u32,
    pub updated_at: String,
    pub bytes: usize,
}

#[flutter_rust_bridge::frb(mirror(SyncKeyMaterial))]
pub struct _SyncKeyMaterial {
    pub auth_hash_hex: String,
    pub encryption_key_hex: String,
}

#[flutter_rust_bridge::frb(mirror(EncryptedSnapshot))]
pub struct _EncryptedSnapshot {
    pub version: u32,
    pub nonce_hex: String,
    pub ciphertext_base64: String,
    pub created_at_ms: i64,
    pub device_id: String,
}

#[flutter_rust_bridge::frb(mirror(SyncDocument))]
pub struct _SyncDocument {
    pub collection: String,
    pub entity_id: String,
    pub payload_json: String,
    pub updated_at_ms: i64,
    pub deleted: bool,
}

#[flutter_rust_bridge::frb(mirror(SyncSession))]
pub struct _SyncSession {
    pub username: String,
    pub token: String,
    pub server_url: String,
    pub expires_at_ms: Option<i64>,
}

#[flutter_rust_bridge::frb(mirror(LanPlaybackState))]
pub struct _LanPlaybackState {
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

#[flutter_rust_bridge::frb(mirror(ClockSync))]
pub struct _ClockSync {
    pub rtt_ms: u64,
    pub offset_ms: i64,
    pub server_time_ms: i64,
}

// ---------------------------------------------------------------------------------------------
// Runtime state
// ---------------------------------------------------------------------------------------------

fn endpoints_lock() -> &'static std::sync::RwLock<EndpointsConfig> {
    static CONFIG: OnceLock<std::sync::RwLock<EndpointsConfig>> = OnceLock::new();
    CONFIG.get_or_init(|| {
        std::sync::RwLock::new(
            EndpointsConfig::from_json(EMBEDDED_ENDPOINTS)
                .expect("embedded endpoints_override.json is validated by tests"),
        )
    })
}

fn endpoints() -> EndpointsConfig {
    endpoints_lock()
        .read()
        .unwrap_or_else(|e| e.into_inner())
        .clone()
}

fn router() -> SplitRouter {
    SplitRouter::from_config(&endpoints())
}

fn vpn_slot() -> &'static Mutex<Option<Arc<VpnEngine>>> {
    static VPN: OnceLock<Mutex<Option<Arc<VpnEngine>>>> = OnceLock::new();
    VPN.get_or_init(|| Mutex::new(None))
}

fn network_client(mode: VpnMode, socks_port: Option<u16>) -> Result<NetworkClient, String> {
    let port = match (mode, socks_port) {
        (VpnMode::DirectOnly, _) | (_, None) => None,
        (_, Some(0)) => return Err("SOCKS port must not be 0".into()),
        (_, Some(port)) => Some(port),
    };
    NetworkClient::new(mode, port, router(), USER_AGENT).map_err(|e| e.to_string())
}

fn ytm_base_url() -> String {
    endpoints()
        .meta
        .get("ytm")
        .map(|g| g.base_url.clone())
        .unwrap_or_else(|| "https://music.youtube.com".to_string())
}

/// VPN settings derived from the hot-reloadable endpoints config so the sidecar split rules
/// match the Rust router (`SplitRouter`) instead of a stale compile-time snapshot.
fn vpn_settings() -> VpnSettings {
    let cfg = endpoints();
    VpnSettings {
        listen_host: cfg.vpn.listen_host,
        default_port: cfg.vpn.default_port,
        split: cfg.vpn.split_routing,
    }
}

fn ensure_vpn_engine(binary_path: Option<String>) -> Result<Arc<VpnEngine>, String> {
    let mut slot = vpn_slot().lock().unwrap_or_else(|e| e.into_inner());
    if let Some(path) = binary_path {
        let path = PathBuf::from(path);
        if !path.is_file() {
            return Err(format!("sing-box binary not found at {}", path.display()));
        }
        let engine = Arc::new(VpnEngine::new(path, vpn_settings()));
        *slot = Some(engine.clone());
        return Ok(engine);
    }
    if let Some(existing) = slot.as_ref() {
        return Ok(existing.clone());
    }
    let binary = resolve_singbox_binary().ok_or_else(|| {
        "sing-box binary not found: pass the platform path or bundle it with the app".to_string()
    })?;
    let engine = Arc::new(VpnEngine::new(binary, vpn_settings()));
    *slot = Some(engine.clone());
    Ok(engine)
}

fn crash_log_dir() -> &'static Mutex<Option<PathBuf>> {
    static DIR: OnceLock<Mutex<Option<PathBuf>>> = OnceLock::new();
    DIR.get_or_init(|| Mutex::new(None))
}

// ---------------------------------------------------------------------------------------------
// Runtime configuration for the optional authenticated sources (Deezer full, Qobuz, Monochrome).
// Secrets (ARL cookie, Qobuz token/app secret, Monochrome session) live only in process memory
// and are supplied by the client from secure storage; they never reach SQLite, logs or errors.
// ---------------------------------------------------------------------------------------------

use crate::accounts_state::AccountsRuntime;
use crate::sources_state::SourcesRuntime;

static SOURCES_RUNTIME: OnceLock<std::sync::RwLock<SourcesRuntime>> = OnceLock::new();

fn sources_runtime() -> &'static std::sync::RwLock<SourcesRuntime> {
    SOURCES_RUNTIME.get_or_init(|| std::sync::RwLock::new(SourcesRuntime::default()))
}

fn set_sources_runtime(mutate: impl FnOnce(&mut SourcesRuntime)) {
    let mut guard = sources_runtime().write().unwrap_or_else(|e| e.into_inner());
    mutate(&mut guard);
}

fn sources_runtime_snapshot() -> SourcesRuntime {
    sources_runtime()
        .read()
        .unwrap_or_else(|e| e.into_inner())
        .clone()
}

/// Drops loopback decryption routes registered for the previous Deezer session.
fn deezer_clear_decrypt_routes() {
    deezer_full::proxy::clear_decrypt_routes();
}

/// `audio.<path>` boolean toggle with the documented default `true`.
fn audio_enabled(cfg: &EndpointsConfig, path: &str) -> bool {
    cfg.audio
        .pointer(path)
        .and_then(Value::as_bool)
        .unwrap_or(true)
}

fn monochrome_error(message: String) -> String {
    if message.starts_with("Monochrome:") {
        message
    } else {
        format!("Monochrome: {message}")
    }
}

fn parse_qobuz_credentials(
    token: &str,
    email: &str,
    app_id: &str,
    app_secret: &str,
) -> Result<Option<QobuzCredentials>, String> {
    let token = token.trim();
    if token.is_empty() {
        let stray = [email.trim(), app_id.trim(), app_secret.trim()]
            .iter()
            .any(|value| !value.is_empty());
        if stray {
            return Err("Qobuz: укажите токен или выполните вход".into());
        }
        return Ok(None);
    }
    if token.len() > 512 {
        return Err("Qobuz: токен слишком длинный (максимум 512 символов)".into());
    }
    if token.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return Err("Qobuz: токен не должен содержать пробелы и управляющие символы".into());
    }
    let app_id = app_id.trim();
    if app_id.len() != 9 || !app_id.bytes().all(|b| b.is_ascii_digit()) {
        return Err("Qobuz: app_id должен состоять из 9 цифр".into());
    }
    let app_secret = app_secret.trim();
    if app_secret.len() != 32
        || !app_secret
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    {
        return Err(
            "Qobuz: app_secret должен состоять из 32 hex-символов в нижнем регистре".into(),
        );
    }
    let email = email.trim();
    Ok(Some(QobuzCredentials {
        token: token.to_string(),
        email: (!email.is_empty()).then(|| email.to_string()),
        app_id: app_id.to_string(),
        app_secret: app_secret.to_string(),
    }))
}

fn parse_monochrome_session(raw: &str) -> Result<Option<String>, String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Ok(None);
    }
    sources::monochrome::validate_monochrome_session(trimmed)
        .map(Some)
        .map_err(monochrome_error)
}

fn parse_monochrome_servers(raw_json: &str) -> Result<Vec<String>, String> {
    let trimmed = raw_json.trim();
    if trimmed.is_empty() {
        return Ok(Vec::new());
    }
    let value: Value = serde_json::from_str(trimmed).map_err(|e| {
        format!("Monochrome: список серверов должен быть JSON-массивом строк ({e})")
    })?;
    let Some(items) = value.as_array() else {
        return Err("Monochrome: список серверов должен быть JSON-массивом строк".into());
    };
    let mut servers = Vec::with_capacity(items.len());
    for item in items {
        let Some(server) = item.as_str() else {
            return Err("Monochrome: список серверов должен содержать только строки".into());
        };
        servers.push(server.to_string());
    }
    sources::monochrome::normalize_monochrome_servers(&servers).map_err(monochrome_error)
}

fn deezer_full_source(
    client: &NetworkClient,
    cfg: &EndpointsConfig,
    runtime: &SourcesRuntime,
) -> Option<DeezerFullSource> {
    if !audio_enabled(cfg, "/deezer/enabled") {
        return None;
    }
    runtime
        .deezer_session
        .clone()
        .map(|session| DeezerFullSource::new(client.clone(), session))
}

fn qobuz_source(
    client: &NetworkClient,
    cfg: &EndpointsConfig,
    runtime: &SourcesRuntime,
) -> Option<QobuzSource> {
    if !audio_enabled(cfg, "/qobuz/enabled") {
        return None;
    }
    runtime.qobuz.clone().map(|credentials| {
        QobuzSource::new(
            client.clone(),
            base_for(cfg, "qobuz", "https://www.qobuz.com"),
            credentials,
        )
    })
}

/// Monochrome streamer base: `audio.monochrome.base_url` wins over `meta.monochrome`.
fn monochrome_base(cfg: &EndpointsConfig) -> String {
    cfg.audio
        .pointer("/monochrome/base_url")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(|value| value.trim_end_matches('/').to_string())
        .unwrap_or_else(|| base_for(cfg, "monochrome", "https://tracks.monochrome.st"))
}

fn monochrome_source(
    client: &NetworkClient,
    cfg: &EndpointsConfig,
    runtime: &SourcesRuntime,
) -> Option<MonochromeSource> {
    if !audio_enabled(cfg, "/monochrome/enabled") {
        return None;
    }
    if runtime.monochrome_session.is_none() && runtime.monochrome_servers.is_empty() {
        return None;
    }
    // Custom relay servers may live on hosts unknown to the global split router (which would send
    // unknown foreign hosts through the proxy in Auto mode). Give Monochrome a scoped client that
    // routes those relay hosts DIRECT while keeping every other routing rule intact.
    let scoped = if runtime.monochrome_servers.is_empty() {
        client.clone()
    } else {
        client.with_extra_rf_suffixes(&runtime.monochrome_servers)
    };
    Some(MonochromeSource::new(
        scoped,
        MonochromeConfig {
            base_url: monochrome_base(cfg),
            session: runtime.monochrome_session.clone(),
            relay_servers: runtime.monochrome_servers.clone(),
        },
    ))
}

fn jiosaavn_source(client: &NetworkClient, cfg: &EndpointsConfig) -> Option<JioSaavnSource> {
    if !audio_enabled(cfg, "/jiosaavn/enabled") {
        return None;
    }
    Some(JioSaavnSource::with_base(
        client.clone(),
        base_for(cfg, "jiosaavn", "https://www.jiosaavn.com"),
    ))
}

// ---------------------------------------------------------------------------------------------
// Public API
// ---------------------------------------------------------------------------------------------

/// Returns the Rust core version string shown on the diagnostics screen.
#[flutter_rust_bridge::frb(sync)]
pub fn core_version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}

/// Installs a process-wide Rust panic hook that persists panic reports to `log_dir`.
/// The previous hook is chained afterwards. Returns the resolved log directory.
pub fn init_crash_guard(log_dir: String) -> Result<String, String> {
    let dir = PathBuf::from(&log_dir);
    std::fs::create_dir_all(&dir).map_err(|e| format!("cannot create crash log dir: {e}"))?;
    *crash_log_dir().lock().unwrap_or_else(|e| e.into_inner()) = Some(dir.clone());
    static INSTALLED: OnceLock<()> = OnceLock::new();
    if INSTALLED.set(()).is_ok() {
        let previous = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                let message = info
                    .payload()
                    .downcast_ref::<&str>()
                    .map(|s| (*s).to_string())
                    .or_else(|| info.payload().downcast_ref::<String>().cloned())
                    .unwrap_or_else(|| "non-string panic payload".to_string());
                let location = info
                    .location()
                    .map(|l| format!("{}:{}:{}", l.file(), l.line(), l.column()))
                    .unwrap_or_else(|| "unknown location".to_string());
                let thread = std::thread::current()
                    .name()
                    .unwrap_or("unnamed")
                    .to_string();
                let report = format!(
                    "OmniMusic Rust crash\nwhen_unix_ms: {}\nthread: {thread}\nlocation: {location}\nmessage: {message}\nbacktrace:\n{}\n",
                    core_models::now_ms(),
                    std::backtrace::Backtrace::force_capture()
                );
                let dir_opt = crash_log_dir()
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .clone();
                if let Some(dir) = dir_opt {
                    let _ = std::fs::create_dir_all(&dir);
                    let file = dir.join(format!("crash-{}-rust.log", core_models::now_ms()));
                    let _ = std::fs::write(file, report);
                }
            }));
            previous(info);
        }));
    }
    Ok(dir.to_string_lossy().to_string())
}

/// Lists crash log file names in `log_dir`, newest first.
pub fn list_crash_logs(log_dir: String) -> Vec<String> {
    let mut entries: Vec<_> = std::fs::read_dir(&log_dir)
        .into_iter()
        .flatten()
        .flatten()
        .filter(|e| e.file_type().map(|t| t.is_file()).unwrap_or(false))
        .filter_map(|e| e.file_name().into_string().ok())
        .filter(|name| name.starts_with("crash-") && name.ends_with(".log"))
        .collect();
    entries.sort();
    entries.reverse();
    entries
}

/// Reads one crash log (bounded to 64 KiB so the UI cannot freeze on a corrupted file).
pub fn read_crash_log(log_dir: String, file_name: String) -> Result<String, String> {
    if file_name.contains('/') || file_name.contains('\\') || file_name.contains("..") {
        return Err("invalid crash log file name".into());
    }
    let path = Path::new(&log_dir).join(&file_name);
    let bytes = std::fs::read(&path).map_err(|e| format!("cannot read crash log: {e}"))?;
    let truncated = &bytes[..bytes.len().min(64 * 1024)];
    Ok(String::from_utf8_lossy(truncated).into_owned())
}

/// Classifies a host/URL under a VPN mode using the hot-reloadable endpoints config.
#[flutter_rust_bridge::frb(sync)]
pub fn classify_route(host_or_url: String, mode: VpnMode) -> RouteDecision {
    router().decide(&host_or_url, mode)
}

/// Scans a local folder (including `.cue` sheets) and returns canonical tracks + per-file issues.
pub fn scan_local_library(root: String) -> Result<LocalScanReport, String> {
    let path = Path::new(&root);
    if !path.exists() {
        return Err(format!("folder does not exist: {root}"));
    }
    Ok(scan_directory(path))
}

/// Searches YouTube Music InnerTube anonymously. Pass `VpnMode::DirectOnly` when the proxy is off.
pub async fn ytm_search(
    query: String,
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    let client = network_client(mode, socks_port)?;
    let source = YtmSource::with_base_url(client, ytm_base_url());
    source
        .search_tracks(&query, limit.max(1) as usize)
        .await
        .map_err(|e| e.to_string())
}

/// Resolves a direct audio stream for a YouTube video id via InnerTube.
pub async fn ytm_resolve(
    video_id: String,
    mode: VpnMode,
    socks_port: Option<u16>,
    max_bitrate_kbps: Option<u32>,
) -> Result<AudioStreamResult, String> {
    let scope = format!("{mode:?}:{socks_port:?}");
    let cache_key = sources::ytm::ytm_cache_key(&video_id, max_bitrate_kbps, &scope);
    if let Some(hit) = core_models::stream_cache::get(&cache_key) {
        return Ok(hit);
    }
    let client = network_client(mode, socks_port)?;
    let source = YtmSource::with_base_url(client, ytm_base_url());
    let quality = QualityProfile {
        prefer_lossless: true,
        max_bitrate_kbps,
        allow_video_fallback: true,
    };
    let stream = source
        .resolve_video(&video_id, &quality)
        .await
        .map_err(|e| e.to_string())?;
    core_models::stream_cache::put(cache_key, &stream);
    Ok(stream)
}

// ---------------------------------------------------------------------------------------------
// Trackers / scrobbling (Last.fm + ListenBrainz), podcasts/RSS and playlist export (0.2.0).
// Credentials are passed per call from secure storage and never persisted in the core.
// ---------------------------------------------------------------------------------------------

fn endpoint_base(group: &str, fallback: &str) -> String {
    current_config()
        .meta
        .get(group)
        .map(|g| {
            if !g.base_url.is_empty() {
                g.base_url.clone()
            } else {
                g.mirrors
                    .first()
                    .cloned()
                    .unwrap_or_else(|| fallback.to_string())
            }
        })
        .unwrap_or_else(|| fallback.to_string())
}

fn lastfm_base_url() -> String {
    endpoint_base("lastfm", trackers::LASTFM_DEFAULT_BASE_URL)
}

fn listenbrainz_base_url() -> String {
    endpoint_base("listenbrainz", trackers::LISTENBRAINZ_DEFAULT_BASE_URL)
}

/// Builds a Last.fm client; empty user keys fall back to the embedded public application pair.
fn lastfm_client(client: network::NetworkClient, api_key: &str, api_secret: &str) -> LastFmClient {
    let (key, secret) = core_models::public_keys::resolve_lastfm(api_key, api_secret);
    LastFmClient::new(client, key, secret).with_base_url(lastfm_base_url())
}

/// JSON catalog of embedded public application keys (Last.fm, AcoustID, InnerTube) used by the
/// clients to prefill Settings. Contains no user secrets.
#[flutter_rust_bridge::frb(sync)]
pub fn public_api_keys_json() -> String {
    core_models::public_keys::public_keys_json()
}

#[allow(clippy::too_many_arguments)]
pub async fn lastfm_auth(
    api_key: String,
    api_secret: String,
    username: String,
    password: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let client = network_client(mode, socks_port)?;
    lastfm_client(client, &api_key, &api_secret)
        .auth_mobile_session(&username, &password)
        .await
        .map_err(|e| e.to_string())
}

#[allow(clippy::too_many_arguments)]
pub async fn lastfm_now_playing(
    api_key: String,
    api_secret: String,
    session_key: String,
    artist: String,
    title: String,
    album: Option<String>,
    duration_ms: u64,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let client = network_client(mode, socks_port)?;
    let track = ScrobbleTrack::new(artist, title)
        .with_album(album)
        .with_duration_ms(Some(duration_ms));
    lastfm_client(client, &api_key, &api_secret)
        .update_now_playing(&session_key, &track)
        .await
        .map_err(|e| e.to_string())
}

#[allow(clippy::too_many_arguments)]
pub async fn lastfm_scrobble(
    api_key: String,
    api_secret: String,
    session_key: String,
    artist: String,
    title: String,
    album: Option<String>,
    timestamp: i64,
    duration_ms: u64,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let client = network_client(mode, socks_port)?;
    let track = ScrobbleTrack::new(artist, title)
        .with_album(album)
        .with_duration_ms(Some(duration_ms));
    lastfm_client(client, &api_key, &api_secret)
        .scrobble(&session_key, &track, timestamp)
        .await
        .map_err(|e| e.to_string())
}

pub async fn lastfm_love(
    api_key: String,
    api_secret: String,
    session_key: String,
    artist: String,
    title: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let client = network_client(mode, socks_port)?;
    lastfm_client(client, &api_key, &api_secret)
        .love(&session_key, &artist, &title)
        .await
        .map_err(|e| e.to_string())
}

pub async fn lastfm_similar_tracks(
    api_key: String,
    api_secret: String,
    artist: String,
    title: String,
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    let client = network_client(mode, socks_port)?;
    lastfm_client(client, &api_key, &api_secret)
        .similar_tracks(&artist, &title, limit)
        .await
        .map_err(|e| e.to_string())
}

pub async fn listenbrainz_validate_token(
    token: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let client = network_client(mode, socks_port)?;
    ListenBrainzClient::new(client, token)
        .with_base_url(listenbrainz_base_url())
        .validate_token()
        .await
        .map_err(|e| e.to_string())
}

/// Last.fm web-auth step 1: requests a short-lived request token.
pub async fn lastfm_auth_token(
    api_key: String,
    api_secret: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let client = network_client(mode, socks_port)?;
    lastfm_client(client, &api_key, &api_secret)
        .auth_token()
        .await
        .map_err(|e| e.to_string())
}

/// Last.fm web-auth step 2: URL the user opens in a browser to authorize the token.
#[flutter_rust_bridge::frb(sync)]
pub fn lastfm_auth_url(api_key: String, token: String) -> String {
    trackers::lastfm_auth_url(&api_key, &token)
}

/// Last.fm web-auth step 3: exchanges the authorized token for a session key.
/// Returns JSON `{"key":"...","name":"..."}`.
pub async fn lastfm_auth_session(
    api_key: String,
    api_secret: String,
    token: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let client = network_client(mode, socks_port)?;
    let session = lastfm_client(client, &api_key, &api_secret)
        .auth_session(&token)
        .await
        .map_err(|e| e.to_string())?;
    Ok(serde_json::json!({"key": session.key, "name": session.name}).to_string())
}

/// Last.fm password fallback (`auth.getMobileSession`).
pub async fn lastfm_mobile_session(
    api_key: String,
    api_secret: String,
    username: String,
    password: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let client = network_client(mode, socks_port)?;
    lastfm_client(client, &api_key, &api_secret)
        .auth_mobile_session(&username, &password)
        .await
        .map_err(|e| e.to_string())
}

/// Validates a ListenBrainz user token and returns JSON
/// `{"valid":true,"user_name":"...","message":null}`.
pub async fn listenbrainz_validate_token_info(
    token: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let client = network_client(mode, socks_port)?;
    let info = ListenBrainzClient::new(client, token)
        .with_base_url(listenbrainz_base_url())
        .validate_token_info()
        .await
        .map_err(|e| e.to_string())?;
    serde_json::to_string(&info).map_err(|e| e.to_string())
}

/// AcoustID lookup with an explicit personal user key (`user=<key>`); error 21 is mapped
/// to a clear message by the tracker client.
#[allow(clippy::too_many_arguments)]
pub async fn acoustid_lookup_json_with_user_key(
    fingerprint: String,
    duration_s: u32,
    client_key: String,
    user_key: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    if fingerprint.trim().is_empty() || duration_s == 0 {
        return Err("fingerprint and positive duration are required".into());
    }
    let client = network_client(mode, socks_port)?;
    let lookup = AcoustIdClient::new(client, client_key);
    let value = if user_key.trim().is_empty() {
        lookup
            .acoustid_lookup(&fingerprint, duration_s, None)
            .await
            .map_err(|e| e.to_string())?
    } else {
        lookup
            .acoustid_lookup_with_user_key(&fingerprint, duration_s, &user_key)
            .await
            .map_err(|e| e.to_string())?
    };
    let matches = radio_engine::parse_acoustid_response(&value.to_string())?;
    serde_json::to_string(&matches).map_err(|e| e.to_string())
}

#[allow(clippy::too_many_arguments)]
pub async fn listenbrainz_playing_now(
    token: String,
    artist: String,
    title: String,
    album: Option<String>,
    duration_ms: u64,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let client = network_client(mode, socks_port)?;
    let track = ScrobbleTrack::new(artist, title)
        .with_album(album)
        .with_duration_ms(Some(duration_ms));
    ListenBrainzClient::new(client, token)
        .with_base_url(listenbrainz_base_url())
        .playing_now(&track)
        .await
        .map_err(|e| e.to_string())
}

#[allow(clippy::too_many_arguments)]
pub async fn listenbrainz_scrobble(
    token: String,
    artist: String,
    title: String,
    album: Option<String>,
    timestamp: i64,
    duration_ms: u64,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let client = network_client(mode, socks_port)?;
    let track = ScrobbleTrack::new(artist, title)
        .with_album(album)
        .with_duration_ms(Some(duration_ms));
    ListenBrainzClient::new(client, token)
        .with_base_url(listenbrainz_base_url())
        .scrobble(&track, timestamp)
        .await
        .map_err(|e| e.to_string())
}

/// Searches podcasts via the public iTunes Search API.
pub async fn podcast_search(
    query: String,
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<PodcastShow>, String> {
    let client = network_client(mode, socks_port)?;
    PodcastClient::new(client)
        .with_itunes_base(endpoint_base("itunes", "https://itunes.apple.com"))
        .search(&query, limit)
        .await
        .map_err(|e| e.to_string())
}

/// Applies user regex rules to scrobbling metadata and returns `{"artist","title"}` JSON.
pub fn scrobble_clean_metadata(
    artist: String,
    title: String,
    rules_json: String,
) -> Result<String, String> {
    let cleaned = trackers::clean_scrobble_metadata(&artist, &title, &rules_json)
        .map_err(|e| e.to_string())?;
    serde_json::to_string(&cleaned).map_err(|e| e.to_string())
}

/// Submits a batch of listens to ListenBrainz (`listen_type=import`); returns count.
pub async fn listenbrainz_submit_batch(
    token: String,
    listens_json: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<u32, String> {
    let items: Vec<Value> =
        serde_json::from_str(&listens_json).map_err(|e| format!("listens JSON: {e}"))?;
    let mut entries: Vec<(ScrobbleTrack, i64)> = Vec::new();
    for item in items {
        let artist = item
            .get("artist")
            .and_then(Value::as_str)
            .ok_or_else(|| "listen entry is missing artist".to_string())?;
        let title = item
            .get("title")
            .and_then(Value::as_str)
            .ok_or_else(|| "listen entry is missing title".to_string())?;
        let album = item
            .get("album")
            .and_then(Value::as_str)
            .map(ToOwned::to_owned);
        let timestamp = item.get("timestamp").and_then(Value::as_i64).unwrap_or(0);
        let duration_ms = item.get("duration_ms").and_then(Value::as_u64).unwrap_or(0);
        entries.push((
            ScrobbleTrack::new(artist, title)
                .with_album(album)
                .with_duration_ms(Some(duration_ms)),
            timestamp,
        ));
    }
    let count = entries.len() as u32;
    let client = network_client(mode, socks_port)?;
    ListenBrainzClient::new(client, token)
        .with_base_url(listenbrainz_base_url())
        .submit_batch(&entries)
        .await
        .map_err(|e| e.to_string())?;
    Ok(count)
}

/// Downloads a podcast episode enclosure to `dest_path` using the active route.
pub async fn podcast_download_episode(
    audio_url: String,
    dest_path: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<u64, String> {
    let client = network_client(mode, socks_port)?;
    PodcastClient::new(client)
        .download_episode(&audio_url, &dest_path)
        .await
        .map_err(|e| e.to_string())
}

/// Exports podcasts as OPML 2.0.
#[flutter_rust_bridge::frb(sync)]
pub fn podcast_export_opml(shows: Vec<PodcastShow>) -> String {
    export_opml(&shows)
}

/// Parses OPML outlines into podcast subscriptions.
#[flutter_rust_bridge::frb(sync)]
pub fn podcast_parse_opml(xml: String) -> Vec<PodcastShow> {
    parse_opml(&xml)
}

/// Exports radio stations as M3U (radio stream URLs are the documented exception).
#[flutter_rust_bridge::frb(sync)]
pub fn radio_export_m3u(stations: Vec<RadioStation>) -> String {
    export_radio_m3u(&stations)
}

/// Fetches and parses an RSS/Atom podcast feed (episode enclosure URLs are transient).
pub async fn podcast_fetch_feed(
    feed_url: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<PodcastFeed, String> {
    let client = network_client(mode, socks_port)?;
    PodcastClient::new(client)
        .fetch_feed(&feed_url)
        .await
        .map_err(|e| e.to_string())
}

/// Exports a playlist to `m3u8`, `json` or `csv` (safe for re-import; no stream URLs).
pub fn playlist_export(
    name: String,
    tracks: Vec<CanonicalTrack>,
    format: String,
) -> Result<String, String> {
    export_playlist(&name, &tracks, &format)
}

/// Returns a platform path to the pinned sing-box binary if discoverable (env/bundle/third_party).
#[flutter_rust_bridge::frb(sync)]
pub fn vpn_resolve_binary() -> Option<String> {
    resolve_singbox_binary().map(|p| p.to_string_lossy().to_string())
}

/// Initializes the VPN engine. On Android pass the native library path
/// (`<nativeLibraryDir>/libsingbox.so`); on Windows pass `None` to use bundled discovery.
pub fn vpn_initialize(binary_path: Option<String>) -> Result<VpnStatus, String> {
    let engine = ensure_vpn_engine(binary_path)?;
    Ok(engine.status())
}

/// Configures the writable directory for the sing-box config/log (required on Android, where
/// the process has no writable system temp directory). Must be called before `vpn_start`.
#[flutter_rust_bridge::frb(sync)]
pub fn vpn_set_temp_dir(path: Option<String>) {
    match path.map(|p| p.trim().to_string()).filter(|p| !p.is_empty()) {
        Some(dir) => std::env::set_var("OMNIMUSIC_TEMP_DIR", dir),
        None => std::env::remove_var("OMNIMUSIC_TEMP_DIR"),
    }
}

/// Starts the local in-app SOCKS5 proxy on 127.0.0.1:`port`.
/// `node_payload` (share links or sing-box JSON) is secret material passed from secure storage.
pub async fn vpn_start(
    mode: VpnMode,
    port: u16,
    node_payload: Option<String>,
) -> Result<VpnStatus, String> {
    let engine = ensure_vpn_engine(None)?;
    // A VPN node changes the egress IP: retry sources that were cooling down after a block.
    sources::ytm::reset_ytm_egress_cooldown();
    sources::soundcloud::reset_soundcloud_egress_cooldown();
    engine
        .start(mode, port, node_payload.as_deref())
        .await
        .map_err(|e| e.to_string())
}

/// Stops the in-app proxy and wipes its temporary config.
pub async fn vpn_stop() -> Result<VpnStatus, String> {
    let engine = ensure_vpn_engine(None)?;
    engine.stop().await.map_err(|e| e.to_string())
}

/// Read-only Clash API diagnostics (sing-box loopback controller): version, traffic totals,
/// active connections and proxy groups. Fails clearly when the proxy is not running.
pub async fn vpn_clash_snapshot() -> Result<String, String> {
    let engine = ensure_vpn_engine(None)?;
    engine
        .clash_snapshot_json()
        .await
        .map_err(|e| e.to_string())
}

/// Read-only Clash API delay test for a proxy group (`GET /proxies/<name>/delay`).
pub async fn vpn_clash_proxy_delay(
    proxy_name: String,
    test_url: String,
    timeout_ms: u64,
) -> Result<String, String> {
    let engine = ensure_vpn_engine(None)?;
    engine
        .clash_proxy_delay_json(&proxy_name, &test_url, timeout_ms)
        .await
        .map_err(|e| e.to_string())
}

/// Current proxy status. Safe to call before initialization.
#[flutter_rust_bridge::frb(sync)]
pub fn vpn_status() -> VpnStatus {
    let guard = vpn_slot().lock().unwrap_or_else(|e| e.into_inner());
    guard
        .as_ref()
        .map(|engine| engine.status())
        .unwrap_or_else(|| VpnStatus {
            state: VpnState::Stopped,
            mode: VpnMode::Auto,
            proxy_host: "127.0.0.1".into(),
            proxy_port: 0,
            active_node: None,
            latency_ms: None,
            node_count: 0,
            last_error: None,
        })
}

/// Replaces the in-memory node list from share links or sing-box JSON.
pub fn vpn_set_nodes(payload: String) -> Result<Vec<VpnNodeSummary>, String> {
    let engine = ensure_vpn_engine(None)?;
    engine.set_nodes(&payload).map_err(|e| e.to_string())
}

/// Lists the in-memory nodes (no secrets are returned).
#[flutter_rust_bridge::frb(sync)]
pub fn vpn_nodes() -> Vec<VpnNodeSummary> {
    let guard = vpn_slot().lock().unwrap_or_else(|e| e.into_inner());
    guard
        .as_ref()
        .map(|engine| engine.nodes())
        .unwrap_or_default()
}

/// Downloads a subscription URL and replaces the node list.
pub async fn vpn_refresh_nodes(subscription_url: String) -> Result<Vec<VpnNodeSummary>, String> {
    let engine = ensure_vpn_engine(None)?;
    engine
        .refresh_nodes(&subscription_url)
        .await
        .map_err(|e| e.to_string())
}

/// Downloads a subscription payload so Dart can persist it in secure storage before refreshing.
/// The payload contains node credentials and must never be written to SQLite or logs.
pub async fn vpn_fetch_subscription(subscription_url: String) -> Result<String, String> {
    let client = reqwest::Client::builder()
        .user_agent(USER_AGENT)
        .timeout(std::time::Duration::from_secs(20))
        .build()
        .map_err(|e| format!("cannot build HTTP client: {e}"))?;
    let response = client
        .get(&subscription_url)
        .send()
        .await
        .map_err(|e| format!("subscription request failed: {e}"))?;
    if !response.status().is_success() {
        return Err(format!(
            "subscription URL returned HTTP {}",
            response.status().as_u16()
        ));
    }
    let text = response
        .text()
        .await
        .map_err(|e| format!("cannot read subscription body: {e}"))?;
    if text.len() > 2_000_000 {
        return Err("subscription payload is larger than 2 MB".into());
    }
    if text.trim().is_empty() {
        return Err("subscription payload is empty".into());
    }
    Ok(text)
}

/// Measures TCP latency of all nodes and selects the fastest reachable one.
pub fn vpn_select_fastest_node() -> Result<Option<VpnNodeSummary>, String> {
    let engine = ensure_vpn_engine(None)?;
    engine.select_fastest_node().map_err(|e| e.to_string())
}

/// Validates that a sing-box JSON config only uses a loopback mixed/socks/http inbound.
#[flutter_rust_bridge::frb(sync)]
pub fn vpn_validate_config(json_config: String) -> Result<(), String> {
    let value: serde_json::Value =
        serde_json::from_str(&json_config).map_err(|e| format!("invalid JSON: {e}"))?;
    validate_loopback_only_config(&value).map_err(|e| e.to_string())
}

// ---------------------------------------------------------------------------------------------
// Configurable lossless / account sources (Deezer full, Qobuz, Monochrome, JioSaavn).
// ---------------------------------------------------------------------------------------------

const CASCADE_ORDER: [&str; 12] = [
    "relays",
    "deezer",
    "qobuz",
    "monochrome",
    "ytm",
    "yt_video",
    "soundcloud",
    "bandcamp",
    "jiosaavn",
    "muzofond",
    "audius",
    "preview",
];

/// Validates and stores the runtime configuration for Qobuz, Monochrome and Deezer (pure
/// validation, no network). Invalid input leaves the previous runtime untouched. Returns the
/// same JSON as [`sources_status_json`].
#[flutter_rust_bridge::frb]
#[allow(clippy::too_many_arguments)]
pub async fn sources_configure(
    qobuz_token: String,
    qobuz_email: String,
    qobuz_app_id: String,
    qobuz_app_secret: String,
    monochrome_session: String,
    monochrome_servers_json: String,
    deezer_arl: String,
) -> Result<String, String> {
    let qobuz =
        parse_qobuz_credentials(&qobuz_token, &qobuz_email, &qobuz_app_id, &qobuz_app_secret)?;
    let monochrome_session = parse_monochrome_session(&monochrome_session)?;
    let monochrome_servers = parse_monochrome_servers(&monochrome_servers_json)?;
    let arl = deezer_arl.trim();
    let deezer_arl = (!arl.is_empty()).then(|| arl.to_string());
    let mut deezer_session_changed = false;
    set_sources_runtime(|runtime| {
        runtime.qobuz = qobuz;
        runtime.monochrome_session = monochrome_session;
        runtime.monochrome_servers = monochrome_servers;
        match &deezer_arl {
            None => {
                deezer_session_changed = runtime.deezer_arl.is_some()
                    || runtime.deezer_session.is_some()
                    || runtime.deezer_account.is_some();
                runtime.deezer_arl = None;
                runtime.deezer_session = None;
                runtime.deezer_account = None;
                runtime.deezer_error = None;
            }
            Some(arl) => {
                // A changed ARL invalidates the old login (the user must call `deezer_login`).
                // Keeping the same ARL preserves the active session and account.
                if runtime.deezer_arl.as_deref() != Some(arl.as_str()) {
                    deezer_session_changed = true;
                    runtime.deezer_arl = Some(arl.clone());
                    runtime.deezer_session = None;
                    runtime.deezer_account = None;
                    runtime.deezer_error = None;
                }
            }
        }
    });
    // Resolved stream URLs are bound to the previous account/credentials: drop them so the next
    // playback resolves through the newly configured sources.
    core_models::stream_cache::clear();
    if deezer_session_changed {
        deezer_clear_decrypt_routes();
    }
    Ok(sources_status_json())
}

/// Current configuration state of the configurable sources as JSON. Never fails.
#[flutter_rust_bridge::frb(sync)]
pub fn sources_status_json() -> String {
    let cfg = endpoints();
    let runtime = sources_runtime_snapshot();
    let monochrome_session_configured = runtime.monochrome_session.is_some();
    let monochrome_configured =
        monochrome_session_configured || !runtime.monochrome_servers.is_empty();
    let (deezer_name, deezer_offer, deezer_premium) = match runtime.deezer_account.as_ref() {
        Some(account) => (
            Some(account.name.clone()),
            Some(account.offer.clone()),
            account.premium,
        ),
        None => (None, None, false),
    };
    let (qobuz_email, qobuz_configured) = match runtime.qobuz.as_ref() {
        Some(credentials) => (credentials.email.clone(), true),
        None => (None, false),
    };
    let value = serde_json::json!({
        "cascade_order": CASCADE_ORDER.to_vec(),
        "deezer": {
            "enabled": audio_enabled(&cfg, "/deezer/enabled"),
            "logged_in": runtime.deezer_session.is_some(),
            "name": deezer_name,
            "offer": deezer_offer,
            "premium": deezer_premium,
            "error": runtime.deezer_error.clone(),
        },
        "qobuz": {
            "enabled": audio_enabled(&cfg, "/qobuz/enabled"),
            "configured": qobuz_configured,
            "email": qobuz_email,
        },
        "monochrome": {
            "enabled": audio_enabled(&cfg, "/monochrome/enabled"),
            "configured": monochrome_configured,
            "session_configured": monochrome_session_configured,
            "servers": runtime.monochrome_servers.clone(),
            "base_url": monochrome_base(&cfg),
        },
        "jiosaavn": {
            "enabled": audio_enabled(&cfg, "/jiosaavn/enabled"),
            "base_url": base_for(&cfg, "jiosaavn", "https://www.jiosaavn.com"),
        },
        "muzofond": {
            "enabled": audio_enabled(&cfg, "/muzofond/enabled"),
            "base_url": base_for(&cfg, "muzofond", "https://muzofond.fm"),
        },
        "audius": {
            "enabled": audio_enabled(&cfg, "/audius/enabled"),
            "base_url": base_for(&cfg, "audius", "https://api.audius.co"),
        },
        "soundcloud": { "enabled": audio_enabled(&cfg, "/ru_sources/soundcloud/enabled") },
        "bandcamp": { "enabled": audio_enabled(&cfg, "/ru_sources/bandcamp/enabled") },
        "relays": { "count": sources::parse_relay_endpoints(&cfg).len() },
        "preview": { "enabled": audio_enabled(&cfg, "/preview_fallback/enabled") },
    });
    serde_json::to_string(&value).unwrap_or_else(|_| "{}".to_string())
}

/// Logs in to Deezer with an ARL cookie, stores the session and returns the account JSON
/// (`{user_id,name,offer,can_hq,can_hifi,premium,logged_in}`).
#[flutter_rust_bridge::frb]
pub async fn deezer_login(
    arl: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let arl = arl.trim().to_string();
    if arl.is_empty() {
        return Err("Deezer: скопируйте cookie arl с deezer.com и вставьте его".into());
    }
    let client = network_client(mode, socks_port)?;
    match deezer_full::deezer_login(&client, &arl).await {
        Ok((session, account)) => {
            let json = serde_json::to_string(&account)
                .map_err(|e| format!("Deezer: не удалось сериализовать аккаунт ({e})"))?;
            set_sources_runtime(|runtime| {
                runtime.deezer_arl = Some(arl);
                runtime.deezer_session = Some(session);
                runtime.deezer_account = Some(account);
                runtime.deezer_error = None;
            });
            core_models::stream_cache::clear();
            deezer_clear_decrypt_routes();
            Ok(json)
        }
        Err(message) => {
            set_sources_runtime(|runtime| {
                runtime.deezer_session = None;
                runtime.deezer_account = None;
                runtime.deezer_error = Some(message.clone());
            });
            // The session is gone, so streams resolved for it must not be reused.
            core_models::stream_cache::clear();
            deezer_clear_decrypt_routes();
            Err(message)
        }
    }
}

/// Clears the Deezer ARL, session and stored error; returns [`sources_status_json`].
#[flutter_rust_bridge::frb(sync)]
pub fn deezer_logout() -> String {
    set_sources_runtime(|runtime| {
        runtime.deezer_arl = None;
        runtime.deezer_session = None;
        runtime.deezer_account = None;
        runtime.deezer_error = None;
    });
    core_models::stream_cache::clear();
    deezer_clear_decrypt_routes();
    sources_status_json()
}

fn qobuz_credentials_json(credentials: &QobuzCredentials) -> Result<String, String> {
    serde_json::to_string(&serde_json::json!({
        "token": credentials.token,
        "email": credentials.email,
        "app_id": credentials.app_id,
        "app_secret": credentials.app_secret,
    }))
    .map_err(|e| format!("Qobuz: не удалось сериализовать учетные данные ({e})"))
}

/// Logs in to Qobuz with email + password, stores the credentials and returns their JSON
/// (`{"token","email","app_id","app_secret"}`). A failed login keeps existing credentials.
#[flutter_rust_bridge::frb]
pub async fn qobuz_login(
    email: String,
    password: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let client = network_client(mode, socks_port)?;
    let cfg = endpoints();
    let api_base = base_for(&cfg, "qobuz", "https://www.qobuz.com");
    let credentials = sources::qobuz::qobuz_login_with_password(
        &client,
        &api_base,
        sources::qobuz::QOBUZ_WEB_BASE,
        email.trim(),
        &password,
    )
    .await
    .map_err(|e| e.to_string())?;
    let response = qobuz_credentials_json(&credentials)?;
    set_sources_runtime(|runtime| runtime.qobuz = Some(credentials));
    core_models::stream_cache::clear();
    Ok(response)
}

/// Validates a pasted Qobuz user token, stores the credentials and returns their JSON.
#[flutter_rust_bridge::frb]
pub async fn qobuz_login_token(
    token: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let client = network_client(mode, socks_port)?;
    let cfg = endpoints();
    let api_base = base_for(&cfg, "qobuz", "https://www.qobuz.com");
    let credentials = sources::qobuz::qobuz_login_with_token(
        &client,
        &api_base,
        sources::qobuz::QOBUZ_WEB_BASE,
        token.trim(),
    )
    .await
    .map_err(|e| e.to_string())?;
    let response = qobuz_credentials_json(&credentials)?;
    set_sources_runtime(|runtime| runtime.qobuz = Some(credentials));
    core_models::stream_cache::clear();
    Ok(response)
}

/// Clears the stored Qobuz credentials; returns [`sources_status_json`].
#[flutter_rust_bridge::frb(sync)]
pub fn qobuz_logout() -> String {
    set_sources_runtime(|runtime| runtime.qobuz = None);
    core_models::stream_cache::clear();
    sources_status_json()
}

/// Returns the stored Deezer session or a clear login error.
fn stored_deezer_session() -> Result<DeezerSession, String> {
    sources_runtime()
        .read()
        .unwrap_or_else(|e| e.into_inner())
        .deezer_session
        .clone()
        .ok_or_else(|| "Deezer: войдите в аккаунт в настройках источников".to_string())
}

/// `limit` clamp shared by library/account listings (`1..=1000`).
fn library_limit(limit: u32) -> usize {
    const MAX_LIBRARY_LIMIT: u32 = 1000;
    limit.clamp(1, MAX_LIBRARY_LIMIT) as usize
}

/// Fetches the stored Deezer Flow radio tracks (`limit` is clamped to 1..=50).
#[flutter_rust_bridge::frb]
pub async fn deezer_flow_tracks(
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    let session = stored_deezer_session()?;
    let client = network_client(mode, socks_port)?;
    deezer_full::deezer_flow_tracks(&client, &session, limit.clamp(1, 50) as usize).await
}

/// Deezer Flow tuners as JSON (`[{"id","title"}]`) for the Wave/Flow tuner picker.
#[flutter_rust_bridge::frb]
pub async fn deezer_flow_tuners_json(
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let session = stored_deezer_session()?;
    let client = network_client(mode, socks_port)?;
    let tuners = deezer_full::deezer_flow_tuners(&client, &session).await?;
    serde_json::to_string(&tuners)
        .map_err(|e| format!("Deezer: не удалось сериализовать тюнеры ({e})"))
}

/// Fetches Deezer Flow tracks for an optional tuner id (`limit` is clamped to 1..=50).
#[flutter_rust_bridge::frb]
pub async fn deezer_flow_tracks_with_tuner(
    limit: u32,
    tuner: Option<String>,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    let session = stored_deezer_session()?;
    let client = network_client(mode, socks_port)?;
    let tuner = tuner
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty());
    deezer_full::deezer_flow_tracks_with_tuner(
        &client,
        &session,
        tuner,
        limit.clamp(1, 50) as usize,
    )
    .await
}

/// Fetches the signed-in Deezer user's favorite tracks.
#[flutter_rust_bridge::frb]
pub async fn deezer_fetch_favorites(
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    let session = stored_deezer_session()?;
    let client = network_client(mode, socks_port)?;
    deezer_full::deezer_fetch_favorites(&client, &session, library_limit(limit)).await
}

/// Fetches the signed-in Deezer user's playlists as a JSON array (`DeezerPlaylistInfo`).
#[flutter_rust_bridge::frb]
pub async fn deezer_fetch_playlists_json(
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let session = stored_deezer_session()?;
    let client = network_client(mode, socks_port)?;
    let playlists = deezer_full::deezer_fetch_playlists(&client, &session).await?;
    serde_json::to_string(&playlists)
        .map_err(|e| format!("Deezer: не удалось сериализовать плейлисты ({e})"))
}

/// Fetches the tracks of one Deezer playlist.
#[flutter_rust_bridge::frb]
pub async fn deezer_fetch_playlist_tracks(
    playlist_id: String,
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    let session = stored_deezer_session()?;
    let client = network_client(mode, socks_port)?;
    deezer_full::deezer_fetch_playlist_tracks(
        &client,
        &session,
        playlist_id.trim(),
        library_limit(limit),
    )
    .await
}

/// Adds or removes a Deezer track from the user's favorites.
#[flutter_rust_bridge::frb]
pub async fn deezer_set_favorite(
    track_id: String,
    liked: bool,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let session = stored_deezer_session()?;
    let client = network_client(mode, socks_port)?;
    deezer_full::deezer_set_favorite(&client, &session, track_id.trim(), liked).await
}

/// Creates a Deezer playlist from optional track ids and returns the new playlist id.
#[flutter_rust_bridge::frb]
pub async fn deezer_create_playlist(
    title: String,
    track_ids: Vec<String>,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let session = stored_deezer_session()?;
    let client = network_client(mode, socks_port)?;
    deezer_full::deezer_create_playlist(&client, &session, title.trim(), &track_ids).await
}

/// Adds tracks to an existing Deezer playlist.
#[flutter_rust_bridge::frb]
pub async fn deezer_add_to_playlist(
    playlist_id: String,
    track_ids: Vec<String>,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let session = stored_deezer_session()?;
    let client = network_client(mode, socks_port)?;
    deezer_full::deezer_add_to_playlist(&client, &session, playlist_id.trim(), &track_ids).await
}

/// Removes tracks from an existing Deezer playlist.
#[flutter_rust_bridge::frb]
pub async fn deezer_remove_from_playlist(
    playlist_id: String,
    track_ids: Vec<String>,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let session = stored_deezer_session()?;
    let client = network_client(mode, socks_port)?;
    deezer_full::deezer_remove_from_playlist(&client, &session, playlist_id.trim(), &track_ids)
        .await
}

/// Reports one listen of a Deezer track (playback history/logging).
#[flutter_rust_bridge::frb]
pub async fn deezer_log_listen(
    track_id: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let session = stored_deezer_session()?;
    let client = network_client(mode, socks_port)?;
    deezer_full::deezer_log_listen(&client, &session, track_id.trim()).await
}

/// Parses a Deezer `/chart/0/tracks` response into canonical tracks (hint `deezer`).
#[cfg(test)]
fn parse_deezer_chart(value: &Value) -> Vec<CanonicalTrack> {
    let Some(items) = value.get("data").and_then(Value::as_array) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for item in items {
        let Some(title) = item
            .get("title")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|title| !title.is_empty())
        else {
            continue;
        };
        let id = item
            .get("id")
            .and_then(|id| {
                id.as_u64()
                    .map(|n| n.to_string())
                    .or_else(|| id.as_str().map(|s| s.trim().to_string()))
            })
            .filter(|id| !id.is_empty() && id.chars().all(|c| c.is_ascii_digit()));
        let Some(id) = id else {
            continue;
        };
        let artist = item
            .pointer("/artist/name")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|name| !name.is_empty())
            .unwrap_or("Unknown artist");
        let mut track = CanonicalTrack::new(title, vec![artist.to_string()]);
        track.album = item
            .pointer("/album/title")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|album| !album.is_empty())
            .map(ToOwned::to_owned);
        track.cover_url = ["cover_xl", "cover_big", "cover"].iter().find_map(|key| {
            item.pointer(&format!("/album/{key}"))
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|url| !url.is_empty())
                .map(ToOwned::to_owned)
        });
        track.duration_ms = item
            .get("duration")
            .and_then(Value::as_u64)
            .map(|seconds| seconds.saturating_mul(1000))
            .unwrap_or(0);
        track.is_explicit = item
            .get("explicit_lyrics")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        track.cache_status = core_models::CacheStatus::Metadata;
        track.source_hints.insert("deezer".into(), id);
        out.push(track);
    }
    out
}

const CHARTS_LIMIT: u32 = 30;

/// Fetches the current chart for `provider` (`"deezer"` or `"apple"`). Apple Music accepts an
/// optional two-letter storefront `country` (defaults to `us`). Returns up to 30 tracks.
#[flutter_rust_bridge::frb]
pub async fn catalog_charts_provider(
    provider: String,
    country: Option<String>,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    let parsed = sources::charts::ChartProvider::from_str(&provider).ok_or_else(|| {
        format!(
            "Чарты: неизвестный провайдер \"{}\" (доступны \"deezer\" и \"apple\")",
            provider.trim()
        )
    })?;
    let client = network_client(mode, socks_port)?;
    let country = country
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty());
    let mut tracks = sources::charts::fetch_charts(&client, parsed, country, CHARTS_LIMIT).await?;
    // Apple RSS charts carry only title/artist/artwork. Enrich them through the public iTunes
    // lookup so every chart card shows album, duration, year and ISRC (best effort: a failed
    // lookup never breaks the chart).
    if parsed == sources::charts::ChartProvider::AppleMusic && !tracks.is_empty() {
        let cfg = current_config();
        let ids: Vec<String> = tracks
            .iter()
            .filter_map(|track| track.source_hints.get("apple").cloned())
            .filter(|id| !id.is_empty() && id.bytes().all(|byte| byte.is_ascii_digit()))
            .take(100)
            .collect();
        if !ids.is_empty() {
            let storefront = country
                .map(|value| value.to_ascii_lowercase())
                .unwrap_or_else(|| "us".to_string());
            let base = base_for(&cfg, "itunes", "https://itunes.apple.com");
            let url = format!(
                "{base}/lookup?id={}&entity=song&country={storefront}",
                ids.join(",")
            );
            let mut headers = HashMap::new();
            headers.insert("Accept".to_string(), "application/json".to_string());
            if let Ok(lookup) = client.get_json_with_headers(&url, &headers).await {
                sources::charts::merge_itunes_lookup(&mut tracks, &lookup);
            }
        }
    }
    Ok(tracks)
}

/// Deezer global top-30 tracks chart for the Discover screen.
#[flutter_rust_bridge::frb]
pub async fn catalog_charts(
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    catalog_charts_provider("deezer".into(), None, mode, socks_port).await
}

// ---------------------------------------------------------------------------------------------
// Streaming accounts (Spotify web token pair, YouTube SAPISID cookie)
// ---------------------------------------------------------------------------------------------

const MAX_ACCOUNT_SECRET_LEN: usize = 4096;

static ACCOUNTS_RUNTIME: OnceLock<std::sync::RwLock<AccountsRuntime>> = OnceLock::new();

fn accounts_runtime() -> &'static std::sync::RwLock<AccountsRuntime> {
    ACCOUNTS_RUNTIME.get_or_init(|| std::sync::RwLock::new(AccountsRuntime::default()))
}

fn set_accounts_runtime(mutate: impl FnOnce(&mut AccountsRuntime)) {
    let mut guard = accounts_runtime()
        .write()
        .unwrap_or_else(|e| e.into_inner());
    mutate(&mut guard);
}

fn accounts_runtime_snapshot() -> AccountsRuntime {
    accounts_runtime()
        .read()
        .unwrap_or_else(|e| e.into_inner())
        .clone()
}

/// Validates an opaque account secret (cookie value / key): trims it, rejects control characters,
/// whitespace and values longer than 4096 chars. Empty input yields `None`.
fn validate_account_secret(raw: &str, label: &str) -> Result<Option<String>, String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Ok(None);
    }
    if trimmed.len() > MAX_ACCOUNT_SECRET_LEN {
        return Err(format!(
            "{label}: значение слишком длинное (максимум {MAX_ACCOUNT_SECRET_LEN} символов)"
        ));
    }
    if trimmed.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return Err(format!(
            "{label}: значение не должно содержать пробелы и управляющие символы"
        ));
    }
    Ok(Some(trimmed.to_string()))
}

fn youtube_error(message: String) -> String {
    if message.starts_with("YouTube:") {
        message
    } else {
        format!("YouTube: {message}")
    }
}

/// Validates and stores Spotify (`sp_dc`, optional `sp_key`) and YouTube (cookie header)
/// credentials without any network I/O. Changing credentials clears the cached profile/error for
/// that provider. Returns the same JSON as [`accounts_status_json`].
#[flutter_rust_bridge::frb]
pub async fn accounts_configure(
    spotify_sp_dc: String,
    spotify_sp_key: String,
    youtube_cookie: String,
) -> Result<String, String> {
    let sp_dc = validate_account_secret(&spotify_sp_dc, "Spotify sp_dc")?;
    let sp_key = validate_account_secret(&spotify_sp_key, "Spotify sp_key")?;
    // Without `sp_dc` the Spotify account is cleared; a stray `sp_key` is discarded with it.
    let sp_key = if sp_dc.is_none() { None } else { sp_key };
    let cookie_input = youtube_cookie.trim();
    let youtube_cookie = if cookie_input.is_empty() {
        None
    } else {
        Some(accounts::validate_cookie(cookie_input).map_err(youtube_error)?)
    };
    let mut spotify_changed = false;
    set_accounts_runtime(|runtime| {
        spotify_changed = runtime.spotify_sp_dc != sp_dc || runtime.spotify_sp_key != sp_key;
        if spotify_changed {
            runtime.spotify_sp_dc = sp_dc;
            runtime.spotify_sp_key = sp_key;
            runtime.spotify_profile = None;
            runtime.spotify_error = None;
        }
        let youtube_changed = runtime.youtube_cookie != youtube_cookie;
        if youtube_changed {
            runtime.youtube_cookie = youtube_cookie;
            runtime.yt_profile = None;
            runtime.yt_error = None;
        }
    });
    if spotify_changed {
        // Changed or cleared Spotify credentials must never reuse a cached TOTP secret or access
        // token of the previous cookie pair.
        accounts::clear_spotify_auth_cache();
    }
    Ok(accounts_status_json())
}

/// Account configuration status as JSON. Never fails.
#[flutter_rust_bridge::frb(sync)]
pub fn accounts_status_json() -> String {
    let runtime = accounts_runtime_snapshot();
    let (spotify_display_name, spotify_user_id) = match runtime.spotify_profile.as_ref() {
        Some(profile) => (profile.display_name.clone(), Some(profile.id.clone())),
        None => (None, None),
    };
    let (yt_name, yt_photo_url) = match runtime.yt_profile.as_ref() {
        Some(profile) => (Some(profile.name.clone()), profile.photo_url.clone()),
        None => (None, None),
    };
    let value = serde_json::json!({
        "spotify": {
            "configured": runtime.spotify_sp_dc.is_some(),
            "display_name": spotify_display_name,
            "user_id": spotify_user_id,
            "error": runtime.spotify_error.clone(),
        },
        "youtube": {
            "configured": runtime.youtube_cookie.is_some(),
            "name": yt_name,
            "photo_url": yt_photo_url,
            "error": runtime.yt_error.clone(),
        },
    });
    serde_json::to_string(&value).unwrap_or_else(|_| "{}".to_string())
}

fn stored_spotify_credentials() -> Result<(String, Option<String>), String> {
    let runtime = accounts_runtime_snapshot();
    let Some(sp_dc) = runtime.spotify_sp_dc else {
        return Err("Spotify: войдите в аккаунт".to_string());
    };
    Ok((sp_dc, runtime.spotify_sp_key))
}

fn stored_youtube_cookie() -> Result<String, String> {
    accounts_runtime_snapshot()
        .youtube_cookie
        .ok_or_else(|| "YouTube: войдите в аккаунт".to_string())
}

fn record_spotify_result<T>(result: Result<T, String>) -> Result<T, String> {
    match result {
        Ok(value) => {
            set_accounts_runtime(|runtime| runtime.spotify_error = None);
            Ok(value)
        }
        Err(message) => {
            set_accounts_runtime(|runtime| runtime.spotify_error = Some(message.clone()));
            Err(message)
        }
    }
}

fn record_youtube_result<T>(result: Result<T, String>) -> Result<T, String> {
    match result {
        Ok(value) => {
            set_accounts_runtime(|runtime| runtime.yt_error = None);
            Ok(value)
        }
        Err(message) => {
            let message = youtube_error(message);
            set_accounts_runtime(|runtime| runtime.yt_error = Some(message.clone()));
            Err(message)
        }
    }
}

/// Logs in to Spotify with the web-player cookie pair (`sp_dc`, optional `sp_key`), verifies the
/// token via the profile endpoint, stores credentials/profile and returns the profile JSON.
#[flutter_rust_bridge::frb]
pub async fn spotify_login(
    sp_dc: String,
    sp_key: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let sp_dc = validate_account_secret(&sp_dc, "Spotify sp_dc")?
        .ok_or_else(|| "Spotify: укажите sp_dc cookie".to_string())?;
    let sp_key = validate_account_secret(&sp_key, "Spotify sp_key")?;
    // A different cookie pair than the stored one must not inherit the cached TOTP secret or
    // access token of the previous account.
    let stored = accounts_runtime_snapshot();
    let credentials_changed =
        stored.spotify_sp_dc.as_deref() != Some(sp_dc.as_str()) || stored.spotify_sp_key != sp_key;
    if credentials_changed {
        accounts::clear_spotify_auth_cache();
    }
    let network = network_client(mode, socks_port)?;
    let client = SpotifyClient::new(network, &sp_dc, sp_key.as_deref()).await;
    match client.profile().await {
        Ok(profile) => {
            let json = serde_json::to_string(&profile)
                .map_err(|e| format!("Spotify: не удалось сериализовать профиль ({e})"))?;
            set_accounts_runtime(|runtime| {
                runtime.spotify_sp_dc = Some(sp_dc);
                runtime.spotify_sp_key = sp_key;
                runtime.spotify_profile = Some(profile);
                runtime.spotify_error = None;
            });
            Ok(json)
        }
        Err(message) => {
            set_accounts_runtime(|runtime| runtime.spotify_error = Some(message.clone()));
            Err(message)
        }
    }
}

/// Clears stored Spotify credentials, cached profile and error; returns [`accounts_status_json`].
#[flutter_rust_bridge::frb(sync)]
pub fn spotify_logout() -> String {
    set_accounts_runtime(|runtime| {
        runtime.spotify_sp_dc = None;
        runtime.spotify_sp_key = None;
        runtime.spotify_profile = None;
        runtime.spotify_error = None;
    });
    // Logging out drops the process-wide Spotify TOTP/token cache as well.
    accounts::clear_spotify_auth_cache();
    accounts_status_json()
}

/// Fetches (and caches in the runtime) the signed-in Spotify profile as JSON.
#[flutter_rust_bridge::frb]
pub async fn spotify_profile(mode: VpnMode, socks_port: Option<u16>) -> Result<String, String> {
    let (sp_dc, sp_key) = stored_spotify_credentials()?;
    let result = async {
        let network = network_client(mode, socks_port)?;
        let client = SpotifyClient::new(network, &sp_dc, sp_key.as_deref()).await;
        let profile = client.profile().await?;
        let json = serde_json::to_string(&profile)
            .map_err(|e| format!("Spotify: не удалось сериализовать профиль ({e})"))?;
        set_accounts_runtime(|runtime| runtime.spotify_profile = Some(profile));
        Ok(json)
    }
    .await;
    record_spotify_result(result)
}

/// Fetches the signed-in Spotify user's saved ("Liked Songs") tracks.
#[flutter_rust_bridge::frb]
pub async fn spotify_saved_tracks(
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    let (sp_dc, sp_key) = stored_spotify_credentials()?;
    let result = async {
        let network = network_client(mode, socks_port)?;
        let client = SpotifyClient::new(network, &sp_dc, sp_key.as_deref()).await;
        client.saved_tracks(library_limit(limit)).await
    }
    .await;
    record_spotify_result(result)
}

/// Fetches the signed-in Spotify user's playlists as a JSON array (`SpotifyPlaylistInfo`).
#[flutter_rust_bridge::frb]
pub async fn spotify_playlists_json(
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let (sp_dc, sp_key) = stored_spotify_credentials()?;
    let result = async {
        let network = network_client(mode, socks_port)?;
        let client = SpotifyClient::new(network, &sp_dc, sp_key.as_deref()).await;
        let playlists = client.playlists(library_limit(limit)).await?;
        serde_json::to_string(&playlists)
            .map_err(|e| format!("Spotify: не удалось сериализовать плейлисты ({e})"))
    }
    .await;
    record_spotify_result(result)
}

/// Fetches the tracks of one Spotify playlist (id, URI or URL).
#[flutter_rust_bridge::frb]
pub async fn spotify_playlist_tracks(
    playlist_id: String,
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    let (sp_dc, sp_key) = stored_spotify_credentials()?;
    let result = async {
        let network = network_client(mode, socks_port)?;
        let client = SpotifyClient::new(network, &sp_dc, sp_key.as_deref()).await;
        client
            .playlist_tracks(playlist_id.trim(), library_limit(limit))
            .await
    }
    .await;
    record_spotify_result(result)
}

/// Track recommendations from seed track/artist ids (at least one seed required).
#[flutter_rust_bridge::frb]
pub async fn spotify_recommendations(
    seed_tracks: Vec<String>,
    seed_artists: Vec<String>,
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    let (sp_dc, sp_key) = stored_spotify_credentials()?;
    let result = async {
        let network = network_client(mode, socks_port)?;
        let client = SpotifyClient::new(network, &sp_dc, sp_key.as_deref()).await;
        client
            .recommendations(&seed_tracks, &seed_artists, library_limit(limit))
            .await
    }
    .await;
    record_spotify_result(result)
}

/// Canvas (looping video) URL for a Spotify track, when one exists.
#[flutter_rust_bridge::frb]
pub async fn spotify_canvas_url(
    track_id: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Option<String>, String> {
    let (sp_dc, sp_key) = stored_spotify_credentials()?;
    let result = async {
        let network = network_client(mode, socks_port)?;
        let client = SpotifyClient::new(network, &sp_dc, sp_key.as_deref()).await;
        client.canvas_url(track_id.trim()).await
    }
    .await;
    record_spotify_result(result)
}

/// Spotify color-lyrics for a track as JSON (`{synced,sync_type,language,lines:[...]}`), when
/// available.
#[flutter_rust_bridge::frb]
pub async fn spotify_lyrics_json(
    track_id: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Option<String>, String> {
    let (sp_dc, sp_key) = stored_spotify_credentials()?;
    let result = async {
        let network = network_client(mode, socks_port)?;
        let client = SpotifyClient::new(network, &sp_dc, sp_key.as_deref()).await;
        match client.lyrics(track_id.trim()).await? {
            Some(lyrics) => serde_json::to_string(&lyrics)
                .map(Some)
                .map_err(|e| format!("Spotify: не удалось сериализовать текст ({e})")),
            None => Ok(None),
        }
    }
    .await;
    record_spotify_result(result)
}

/// Adds or removes a track from the signed-in Spotify user's saved tracks.
#[flutter_rust_bridge::frb]
pub async fn spotify_set_saved(
    track_id: String,
    saved: bool,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let (sp_dc, sp_key) = stored_spotify_credentials()?;
    let result = async {
        let network = network_client(mode, socks_port)?;
        let client = SpotifyClient::new(network, &sp_dc, sp_key.as_deref()).await;
        client.set_saved(track_id.trim(), saved).await
    }
    .await;
    record_spotify_result(result)
}

/// Logs in to YouTube Music with a browser cookie header (`Cookie:` prefix optional) containing
/// `SAPISID` or `__Secure-3PAPISID`, verifies it via the account profile, stores cookie/profile
/// and returns the profile JSON (`{name,photo_url}`).
#[flutter_rust_bridge::frb]
pub async fn youtube_login(
    cookie: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let trimmed = cookie.trim();
    if trimmed.is_empty() {
        return Err("YouTube: вставьте cookie из браузера".into());
    }
    let normalized = accounts::validate_cookie(trimmed).map_err(youtube_error)?;
    let network = network_client(mode, socks_port)?;
    let client = YtAccountClient::new(network, &normalized).map_err(youtube_error)?;
    match client.profile().await {
        Ok(profile) => {
            let json = serde_json::to_string(&profile)
                .map_err(|e| format!("YouTube: не удалось сериализовать профиль ({e})"))?;
            set_accounts_runtime(|runtime| {
                runtime.youtube_cookie = Some(normalized);
                runtime.yt_profile = Some(profile);
                runtime.yt_error = None;
            });
            Ok(json)
        }
        Err(message) => {
            let message = youtube_error(message);
            set_accounts_runtime(|runtime| runtime.yt_error = Some(message.clone()));
            Err(message)
        }
    }
}

/// Clears the stored YouTube cookie, cached profile and error; returns [`accounts_status_json`].
#[flutter_rust_bridge::frb(sync)]
pub fn youtube_logout() -> String {
    set_accounts_runtime(|runtime| {
        runtime.youtube_cookie = None;
        runtime.yt_profile = None;
        runtime.yt_error = None;
    });
    accounts_status_json()
}

/// Fetches (and caches in the runtime) the signed-in YouTube profile as JSON.
#[flutter_rust_bridge::frb]
pub async fn youtube_profile(mode: VpnMode, socks_port: Option<u16>) -> Result<String, String> {
    let cookie = stored_youtube_cookie()?;
    let result = async {
        let network = network_client(mode, socks_port)?;
        let client = YtAccountClient::new(network, &cookie).map_err(youtube_error)?;
        let profile = client.profile().await?;
        let json = serde_json::to_string(&profile)
            .map_err(|e| format!("YouTube: не удалось сериализовать профиль ({e})"))?;
        set_accounts_runtime(|runtime| runtime.yt_profile = Some(profile));
        Ok(json)
    }
    .await;
    record_youtube_result(result)
}

/// Fetches the signed-in YouTube account's liked songs.
#[flutter_rust_bridge::frb]
pub async fn youtube_liked_songs(
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    let cookie = stored_youtube_cookie()?;
    let result = async {
        let network = network_client(mode, socks_port)?;
        let client = YtAccountClient::new(network, &cookie).map_err(youtube_error)?;
        client.liked_songs(library_limit(limit)).await
    }
    .await;
    record_youtube_result(result)
}

/// Fetches the signed-in YouTube account's playlists as a JSON array (`YtPlaylistInfo`).
#[flutter_rust_bridge::frb]
pub async fn youtube_playlists_json(
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let cookie = stored_youtube_cookie()?;
    let result = async {
        let network = network_client(mode, socks_port)?;
        let client = YtAccountClient::new(network, &cookie).map_err(youtube_error)?;
        let playlists = client.playlists(library_limit(limit)).await?;
        serde_json::to_string(&playlists)
            .map_err(|e| format!("YouTube: не удалось сериализовать плейлисты ({e})"))
    }
    .await;
    record_youtube_result(result)
}

/// Fetches the tracks of one YouTube Music playlist (`VL` prefix is optional).
#[flutter_rust_bridge::frb]
pub async fn youtube_playlist_tracks(
    playlist_id: String,
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    let cookie = stored_youtube_cookie()?;
    let result = async {
        let network = network_client(mode, socks_port)?;
        let client = YtAccountClient::new(network, &cookie).map_err(youtube_error)?;
        client
            .playlist_tracks(playlist_id.trim(), library_limit(limit))
            .await
    }
    .await;
    record_youtube_result(result)
}

/// Fetches the signed-in YouTube account's recently played history.
#[flutter_rust_bridge::frb]
pub async fn youtube_history(
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    let cookie = stored_youtube_cookie()?;
    let result = async {
        let network = network_client(mode, socks_port)?;
        let client = YtAccountClient::new(network, &cookie).map_err(youtube_error)?;
        client.history(library_limit(limit)).await
    }
    .await;
    record_youtube_result(result)
}

/// Likes or unlikes a YouTube video for the signed-in account.
#[flutter_rust_bridge::frb]
pub async fn youtube_set_liked(
    video_id: String,
    liked: bool,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let cookie = stored_youtube_cookie()?;
    let result = async {
        let network = network_client(mode, socks_port)?;
        let client = YtAccountClient::new(network, &cookie).map_err(youtube_error)?;
        client.set_liked(video_id.trim(), liked).await
    }
    .await;
    record_youtube_result(result)
}

// ---------------------------------------------------------------------------------------------
// YouTube channel RSS + external service playlist import
// ---------------------------------------------------------------------------------------------

/// Fetches the latest uploads of a YouTube channel (id, URL, `@handle`, `/c/` or `/user/` link)
/// through its public Atom feed. Returns up to 50 entries.
#[flutter_rust_bridge::frb]
pub async fn youtube_rss_fetch(
    input: String,
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    let client = network_client(mode, socks_port)?;
    let (_channel, tracks) = sources::fetch_youtube_channel(&client, &input, limit.clamp(1, 50))
        .await
        .map_err(|e| format!("YouTube RSS: {e}"))?;
    Ok(tracks)
}

/// Imports a public playlist/album/track link from Spotify, Apple Music, Deezer, Tidal or Amazon
/// Music into a normalized [`ServicePlaylistImport`].
#[flutter_rust_bridge::frb]
pub async fn import_service_playlist(
    input: String,
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<ServicePlaylistImport, String> {
    let trimmed = input.trim();
    if trimmed.is_empty() {
        return Err("Импорт: вставьте ссылку на плейлист или трек".into());
    }
    let client = network_client(mode, socks_port)?;
    let imported = sources::service_import::import_service_playlist(&client, trimmed, limit)
        .await
        .map_err(|e| format!("Импорт: {e}"))?;
    Ok(ServicePlaylistImport {
        service: imported.service.as_str().to_string(),
        kind: imported.kind,
        id: imported.id,
        name: imported.name,
        owner: imported.owner,
        description: imported.description,
        cover_url: imported.cover_url,
        tracks: imported.tracks,
    })
}

/// Detects a supported service link synchronously (no network). Returns JSON
/// `{"service","kind","id","storefront"}` or `None` for unsupported input.
#[flutter_rust_bridge::frb(sync)]
pub fn detect_service_link_json(input: String) -> Option<String> {
    let link = sources::service_import::detect_service_link(&input)?;
    serde_json::to_string(&link).ok()
}

// ---------------------------------------------------------------------------------------------
// Sprint 2-7 API: catalog, cascade, DSP, downloads, lyrics, wave, radio, chords, sync, updater
// ---------------------------------------------------------------------------------------------

fn current_config() -> EndpointsConfig {
    endpoints()
}

fn base_for(cfg: &EndpointsConfig, group: &str, fallback: &str) -> String {
    cfg.meta
        .get(group)
        .map(|g| {
            if !g.base_url.is_empty() {
                g.base_url.clone()
            } else {
                g.mirrors
                    .first()
                    .cloned()
                    .unwrap_or_else(|| fallback.to_string())
            }
        })
        .unwrap_or_else(|| fallback.to_string())
        .trim_end_matches('/')
        .to_string()
}

fn extra_str(cfg: &EndpointsConfig, group: &str, key: &str) -> Option<String> {
    cfg.meta
        .get(group)
        .and_then(|g| g.extra.get(key))
        .and_then(|v| v.as_str())
        .map(ToOwned::to_owned)
}

fn build_cascade_scoped(
    client: NetworkClient,
    cfg: &EndpointsConfig,
    allow_video: bool,
    cache_scope: String,
) -> CascadeResolver {
    let runtime = sources_runtime_snapshot();
    build_cascade_with_sources(client, cfg, allow_video, cache_scope, &runtime)
}

/// Builds the resolution cascade for an explicit runtime snapshot (testable without touching the
/// process-wide runtime). Order: configured lossless relays -> Deezer full -> Qobuz ->
/// Monochrome -> YTM -> YouTube video fallback -> SoundCloud -> Bandcamp -> JioSaavn -> preview.
fn build_cascade_with_sources(
    client: NetworkClient,
    cfg: &EndpointsConfig,
    allow_video: bool,
    cache_scope: String,
    runtime: &SourcesRuntime,
) -> CascadeResolver {
    let mut sources: Vec<Arc<dyn MusicSource>> = Vec::new();
    for relay in sources::parse_relay_endpoints(cfg) {
        sources.push(Arc::new(LosslessRelaySource::new(client.clone(), relay)));
    }
    // Account / lossless sources configured at runtime come before the keyless providers.
    if let Some(source) = deezer_full_source(&client, cfg, runtime) {
        sources.push(Arc::new(source));
    }
    if let Some(source) = qobuz_source(&client, cfg, runtime) {
        sources.push(Arc::new(source));
    }
    if let Some(source) = monochrome_source(&client, cfg, runtime) {
        sources.push(Arc::new(source));
    }
    let ytm_base = base_for(cfg, "ytm", "https://music.youtube.com");
    let ytm_settings = sources::ytm::YtmSettings::from_endpoints_config(cfg);
    sources.push(Arc::new(sources::ytm::CachingYtmSource::new(
        YtmSource::with_settings(client.clone(), ytm_base.clone(), ytm_settings),
        cache_scope,
    )));
    if allow_video {
        let video_enabled = cfg
            .audio
            .pointer("/yt_video_fallback/enabled")
            .and_then(serde_json::Value::as_bool)
            .unwrap_or(true);
        if video_enabled {
            let categories = cfg
                .audio
                .pointer("/yt_video_fallback/sponsorblock_categories")
                .and_then(serde_json::Value::as_array)
                .map(|arr| {
                    arr.iter()
                        .filter_map(|v| v.as_str().map(ToOwned::to_owned))
                        .collect::<Vec<_>>()
                })
                .filter(|v| !v.is_empty())
                .unwrap_or_else(|| vec!["music_offtopic".into(), "intro".into(), "outro".into()]);
            let sb_base = cfg
                .meta
                .get("sponsorblock")
                .map(|g| g.base_url.clone())
                .filter(|s| !s.is_empty());
            sources.push(Arc::new(YoutubeVideoFallback::new(
                client.clone(),
                ytm_base,
                sb_base,
                categories,
            )));
        }
    }
    let sc_enabled = cfg
        .audio
        .pointer("/ru_sources/soundcloud/enabled")
        .and_then(serde_json::Value::as_bool)
        .unwrap_or(true);
    if sc_enabled {
        let web = cfg
            .audio
            .pointer("/ru_sources/soundcloud/base_url")
            .and_then(serde_json::Value::as_str)
            .unwrap_or("https://soundcloud.com");
        let mobile = cfg
            .audio
            .pointer("/ru_sources/soundcloud/mobile_base_url")
            .and_then(serde_json::Value::as_str)
            .unwrap_or("https://m.soundcloud.com");
        let api = cfg
            .audio
            .pointer("/ru_sources/soundcloud/api_base_url")
            .and_then(serde_json::Value::as_str)
            .unwrap_or("https://api-v2.soundcloud.com");
        sources.push(Arc::new(SoundCloudSource::with_mobile_base(
            client.clone(),
            web,
            mobile,
            api,
        )));
    }
    let bc_enabled = cfg
        .audio
        .pointer("/ru_sources/bandcamp/enabled")
        .and_then(serde_json::Value::as_bool)
        .unwrap_or(true);
    if bc_enabled {
        let bc = cfg
            .audio
            .pointer("/ru_sources/bandcamp/base_url")
            .and_then(serde_json::Value::as_str)
            .unwrap_or("https://bandcamp.com");
        sources.push(Arc::new(BandcampSource::new(client.clone(), bc)));
    }
    if let Some(source) = jiosaavn_source(&client, cfg) {
        sources.push(Arc::new(source));
    }
    // Keyless full-length MP3 catalog that streams directly from an RF-friendly CDN. Smart
    // Replace uses it to turn Deezer/iTunes metadata cards into playable full tracks.
    if audio_enabled(cfg, "/muzofond/enabled") {
        let base = base_for(cfg, "muzofond", "https://muzofond.fm");
        sources.push(Arc::new(MuzofondSource::new(client.clone(), base)));
    }
    // Keyless decentralized catalogue (Audius): artist-uploaded full MP3 tracks with strict
    // artist/title/duration matching. Sits below the mainstream catalogues, above previews.
    if audio_enabled(cfg, "/audius/enabled") {
        let base = base_for(cfg, "audius", "https://api.audius.co");
        sources.push(Arc::new(AudiusSource::new(client.clone(), base)));
    }
    // Keyless 30-second previews (Deezer/iTunes) are the LAST resort: full-track sources
    // (lossless relays, Deezer, Qobuz, Monochrome, YTM, video fallback, SoundCloud, Bandcamp,
    // JioSaavn) are tried first.
    if audio_enabled(cfg, "/preview_fallback/enabled") {
        let deezer = base_for(cfg, "deezer", "https://api.deezer.com");
        let itunes = base_for(cfg, "itunes", "https://itunes.apple.com");
        sources.push(Arc::new(sources::PreviewSource::new(
            client, deezer, itunes,
        )));
    }
    CascadeResolver::new(sources)
}

const EXTRA_SEARCH_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(4);
const EXTRA_SOURCE_COOLDOWN_MS: i64 = 60_000;

#[derive(Clone)]
struct ExtraSourceHealth {
    down_until_ms: i64,
    last_error: String,
}

fn extra_source_health() -> &'static Mutex<HashMap<&'static str, ExtraSourceHealth>> {
    static HEALTH: OnceLock<Mutex<HashMap<&'static str, ExtraSourceHealth>>> = OnceLock::new();
    HEALTH.get_or_init(|| Mutex::new(HashMap::new()))
}

/// True when the extra source is not cooling down after a recent network failure.
fn extra_source_available(name: &str, now_ms: i64) -> bool {
    extra_source_health()
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .get(name)
        .is_none_or(|health| now_ms >= health.down_until_ms)
}

/// Concise error line returned instead of a network call while a source is cooling down.
fn extra_source_cooldown_message(name: &str, now_ms: i64) -> Option<String> {
    let guard = extra_source_health()
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    let health = guard.get(name)?;
    if now_ms < health.down_until_ms {
        Some(format!(
            "cooldown: источник временно отключён после ошибки ({})",
            health.last_error
        ))
    } else {
        None
    }
}

fn mark_extra_source_down(name: &'static str, now_ms: i64, error: &str) {
    extra_source_health()
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .insert(
            name,
            ExtraSourceHealth {
                down_until_ms: now_ms.saturating_add(EXTRA_SOURCE_COOLDOWN_MS),
                last_error: error.to_string(),
            },
        );
}

fn mark_extra_source_up(name: &str) {
    extra_source_health()
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .remove(name);
}

/// Runs the configured extra sources (JioSaavn, Monochrome, Qobuz) concurrently with a hard
/// per-source timeout. Sources that recently failed with a network/proxy error or timeout are
/// skipped until their cooldown expires, so one unreachable provider does not add latency to
/// every search. Results are sorted by provider so the response order is deterministic.
async fn search_extra_sources(
    client: &NetworkClient,
    cfg: &EndpointsConfig,
    runtime: &SourcesRuntime,
    query: &str,
    limit: u32,
) -> Vec<(String, Result<Vec<CanonicalTrack>, String>)> {
    let mut sources: Vec<(&'static str, Arc<dyn MusicSource>)> = Vec::new();
    if let Some(source) = jiosaavn_source(client, cfg) {
        sources.push(("jiosaavn", Arc::new(source)));
    }
    if let Some(source) = monochrome_source(client, cfg, runtime) {
        sources.push(("monochrome", Arc::new(source)));
    }
    if let Some(source) = qobuz_source(client, cfg, runtime) {
        sources.push(("qobuz", Arc::new(source)));
    }
    let filter = core_models::SearchFilter {
        limit,
        include_explicit: true,
        country: None,
    };
    let now = core_models::now_ms();
    let mut results: Vec<(String, Result<Vec<CanonicalTrack>, String>)> = Vec::new();
    let mut tasks = tokio::task::JoinSet::new();
    for (provider, source) in sources {
        if !extra_source_available(provider, now) {
            let message = extra_source_cooldown_message(provider, now)
                .unwrap_or_else(|| "cooldown: источник временно отключён после ошибки".to_string());
            results.push((provider.to_string(), Err(message)));
            continue;
        }
        let query = query.to_string();
        let filter = filter.clone();
        tasks.spawn(async move {
            let outcome =
                match tokio::time::timeout(EXTRA_SEARCH_TIMEOUT, source.search(&query, &filter))
                    .await
                {
                    Ok(Ok(tracks)) => Ok(tracks),
                    Ok(Err(err)) => {
                        let retryable =
                            matches!(err, SourceError::Network(_) | SourceError::ProxyUnavailable);
                        Err((err.to_string(), retryable))
                    }
                    Err(_) => Err((
                        format!("поиск не ответил за {} с", EXTRA_SEARCH_TIMEOUT.as_secs()),
                        true,
                    )),
                };
            (provider, outcome)
        });
    }
    while let Some(joined) = tasks.join_next().await {
        match joined {
            Ok((provider, Ok(tracks))) => {
                mark_extra_source_up(provider);
                results.push((provider.to_string(), Ok(tracks)));
            }
            Ok((provider, Err((message, retryable)))) => {
                if retryable {
                    mark_extra_source_down(provider, core_models::now_ms(), &message);
                }
                results.push((provider.to_string(), Err(message)));
            }
            Err(err) => results.push((
                "sources".to_string(),
                Err(format!("ошибка задачи поиска: {err}")),
            )),
        }
    }
    results.sort_by(|a, b| a.0.cmp(&b.0));
    results
}

/// Relevance score of a catalog hit for a free-text `artist title` query.
///
/// Rewards an exact artist+title split of the query (e.g. "Adele" / "Hello" or "The Weeknd" /
/// "Blinding Lights") far above partial token hits, so pads/covers/bootlegs like "Adele Harm — "
/// never outrank the original just because they contain the query words.
fn catalog_relevance_score(query: &str, track: &CanonicalTrack) -> i32 {
    let query_norm = core_models::normalize_for_match(query);
    let tokens: Vec<&str> = query_norm.split_whitespace().collect();
    if tokens.is_empty() {
        return 0;
    }
    let artist_norm = core_models::normalize_for_match(&track.artists.join(" "));
    let title_norm = core_models::normalize_for_match(&track.title);
    let raw_title = track.title.trim().to_lowercase();
    let raw_artist = track.artists.join(" ").trim().to_lowercase();
    let mut best = 0i32;
    if tokens.len() >= 2 {
        for split in 1..tokens.len() {
            let left = tokens[..split].join(" ");
            let right = tokens[split..].join(" ");
            let artist_exact = artist_norm == left;
            let title_exact = title_norm == right;
            let title_prefix = title_norm.starts_with(&format!("{right} "))
                || title_norm == right
                || title_norm.contains(&format!(" {right}"));
            // Exact undecorated "Artist - Title" gets the highest score: an `(Live)` / `(Remix)`
            // variant must rank below the studio original.
            let raw_exact = raw_artist == left && raw_title == right;
            let score = if raw_exact {
                110
            } else if artist_exact && title_exact {
                100
            } else if artist_exact && title_prefix {
                78
            } else if title_exact && !artist_norm.is_empty() {
                62
            } else if artist_exact {
                45
            } else if title_exact {
                35
            } else if artist_norm.starts_with(&format!("{left} ")) && title_norm.contains(&right) {
                // Artist starts with the query's artist part and the title matches: e.g.
                // query "Кино Группа крови" vs artist "Кино" is exact, but this also covers
                // artist variants like "The Weeknd & Daft Punk".
                55
            } else {
                0
            };
            best = best.max(score);
        }
    } else {
        let only = tokens[0];
        if artist_norm == only {
            best = 60;
        } else if title_norm == only {
            best = 45;
        }
    }
    // An artist-name query ("Daft Punk", "Кино") must prefer that artist's songs over a cover
    // that merely happens to be titled like the query.
    if artist_norm == query_norm {
        best = best.max(95);
    }
    if title_norm == query_norm {
        best = best.max(80);
    }
    if best == 0 {
        // Fallback: token overlap between the query and artist+title tokens.
        let combined = format!("{artist_norm} {title_norm}");
        let haystack: std::collections::BTreeSet<&str> = combined.split_whitespace().collect();
        let matched = tokens.iter().filter(|t| haystack.contains(**t)).count();
        best = (matched as i32) * 8;
    }
    // Exact full-query containment keeps an additional small edge for contiguous titles.
    if artist_norm.contains(&query_norm) || title_norm.contains(&query_norm) {
        best += 6;
    }
    // Studio originals outrank live/remix/bootleg variants unless the user explicitly asked
    // for that variant.
    if has_unrequested_variant_marker(&track.title, query) {
        best -= 25;
    }
    best
}

/// True when the title carries a variant marker (live/remix/cover/...) the query did not ask for.
fn has_unrequested_variant_marker(title: &str, query: &str) -> bool {
    const MARKERS: &[&str] = &[
        "live",
        "remix",
        "acoustic",
        "instrumental",
        "karaoke",
        "cover",
        "demo",
        "bootleg",
        "slowed",
        "tribute",
        "reverb",
        "unplugged",
    ];
    let title_lower = title.to_ascii_lowercase();
    let query_lower = query.to_ascii_lowercase();
    MARKERS.iter().any(|marker| {
        let in_title = if marker.is_ascii() {
            title_lower
                .split(|c: char| !c.is_ascii_alphanumeric())
                .any(|token| token == *marker)
        } else {
            title_lower.contains(marker)
        };
        let in_query = if marker.is_ascii() {
            query_lower
                .split(|c: char| !c.is_ascii_alphanumeric())
                .any(|token| token == *marker)
        } else {
            query_lower.contains(marker)
        };
        in_title && !in_query
    })
}

/// Merges aggregator and extra-source hits: deduplicates (merging source hints), drops parasite
/// titles unless the query itself mentions the marker, ranks closer matches first and truncates
/// to `limit.clamp(1, 100)`.
fn merge_catalog_tracks(
    base_tracks: Vec<CanonicalTrack>,
    extra_tracks: Vec<CanonicalTrack>,
    query: &str,
    limit: u32,
) -> Vec<CanonicalTrack> {
    let trimmed = query.trim();
    let mut tracks = base_tracks;
    tracks.extend(extra_tracks);
    let mut tracks = resolver::deduplicate_tracks(tracks);
    tracks.retain(|t| !sources::is_parasite_title(trimmed, &t.title));
    let mut scored: Vec<(i32, usize, CanonicalTrack)> = tracks
        .into_iter()
        .enumerate()
        .map(|(index, track)| (catalog_relevance_score(trimmed, &track), index, track))
        .collect();
    // Stable: higher relevance first, provider order breaks ties.
    scored.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
    let mut tracks: Vec<CanonicalTrack> = scored.into_iter().map(|(_, _, t)| t).collect();
    tracks.truncate(limit.clamp(1, 100) as usize);
    tracks
}

/// Aggregated catalog search: keyless aggregator (Deezer + iTunes + MusicBrainz + optional YTM)
/// plus enabled JioSaavn / Monochrome / Qobuz sources, deduplicated with merged source hints.
/// The aggregator and the extra sources run concurrently; each extra source has its own 4 s
/// budget and a cooldown after network failures so an unreachable provider cannot stall queries.
pub async fn catalog_search(
    query: String,
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
    include_ytm: bool,
) -> Result<CatalogSearchResponse, String> {
    let client = network_client(mode, socks_port)?;
    let cfg = current_config();
    let aggregator = MetaAggregator::new(client.clone(), &cfg).with_ytm(include_ytm);
    let result_limit = limit.clamp(1, 100);
    let runtime = sources_runtime_snapshot();
    let extras = async {
        if query.trim().is_empty() {
            return Vec::new();
        }
        search_extra_sources(&client, &cfg, &runtime, query.trim(), result_limit).await
    };
    let (mut response, extra_results) = tokio::join!(aggregator.search(&query, limit), extras);
    let mut extra_tracks = Vec::new();
    for (provider, result) in extra_results {
        match result {
            Ok(tracks) => {
                response.providers_ok.push(provider);
                extra_tracks.extend(tracks);
            }
            Err(message) => response
                .provider_errors
                .push(format!("{provider}: {message}")),
        }
    }
    response.tracks = merge_catalog_tracks(response.tracks, extra_tracks, &query, result_limit);
    Ok(response)
}

/// Release Radar / discography helper: Deezer artist albums.
pub async fn catalog_artist_releases(
    artist: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<ArtistRelease>, String> {
    let client = network_client(mode, socks_port)?;
    let cfg = current_config();
    MetaAggregator::new(client, &cfg)
        .artist_releases(&artist)
        .await
}

/// Verifies that a resolved remote stream URL actually answers an HTTP Range request. Guards the
/// cascade against signed URLs that return 403/410 (bound to another egress or expired) so it can
/// fall through to the next source (e.g. keyless previews) instead of handing a dead URL to mpv.
struct HttpStreamValidator {
    client: NetworkClient,
}

/// Rejects obvious HTML/JSON bot-check payloads masquerading as an audio stream.
fn looks_like_playable_prefix(bytes: &[u8]) -> bool {
    let Some(first) = bytes.iter().find(|byte| !byte.is_ascii_whitespace()) else {
        return false;
    };
    !matches!(first, b'<' | b'{' | b'[')
}

/// Full stream size from the `clen` query parameter that googlevideo URLs carry. `None` for
/// sources without it (MP3/FLAC CDNs, HLS playlists, mirrors).
fn stream_expected_bytes(url: &str) -> Option<u64> {
    let (_, query) = url.split_once('?')?;
    let query = query.split('#').next().unwrap_or(query);
    for part in query.split('&') {
        if let Some(value) = part.strip_prefix("clen=") {
            if let Ok(size) = value.trim().parse::<u64>() {
                if size >= 2 {
                    return Some(size);
                }
            }
        }
    }
    None
}

fn stream_range_request(
    client: &reqwest::Client,
    url: &str,
    stream: &AudioStreamResult,
    range: &str,
) -> reqwest::RequestBuilder {
    let mut request = client
        .get(url)
        .header("Range", range)
        .timeout(std::time::Duration::from_secs(6));
    for (name, value) in &stream.headers {
        request = request.header(name.as_str(), value.as_str());
    }
    request
}

impl resolver::StreamValidator for HttpStreamValidator {
    fn validate<'a>(&'a self, stream: &'a AudioStreamResult) -> resolver::BoxFuture<'a, bool> {
        Box::pin(async move {
            let url = stream.url_or_path.as_str();
            if !(url.starts_with("http://") || url.starts_with("https://")) {
                return true;
            }
            let Ok((client, _)) = self.client.streaming_client_for_url(url) else {
                return false;
            };
            let prefix_request = stream_range_request(&client, url, stream, "bytes=0-1023");
            // Whole-file check: when the URL declares its exact size (`clen`), a Range request
            // for the last two bytes must answer 206. A truncated/snippet stream or a captive
            // rewrite fails here instead of being handed to mpv.
            let tail_request = stream_expected_bytes(url).map(|size| {
                stream_range_request(
                    &client,
                    url,
                    stream,
                    &format!("bytes={}-{}", size - 2, size - 1),
                )
            });
            let (prefix, tail_ok) = tokio::join!(prefix_request.send(), async {
                match tail_request {
                    Some(request) => matches!(
                        request.send().await,
                        Ok(response) if response.status() == reqwest::StatusCode::PARTIAL_CONTENT
                    ),
                    None => true,
                }
            });
            if !tail_ok {
                return false;
            }
            match prefix {
                Ok(mut response) => {
                    if !response.status().is_success() {
                        return false;
                    }
                    let content_type = response
                        .headers()
                        .get(reqwest::header::CONTENT_TYPE)
                        .and_then(|value| value.to_str().ok())
                        .unwrap_or("")
                        .to_ascii_lowercase();
                    // Blocked egresses and bot-check pages often answer 200 text/html or JSON;
                    // mpv would fail on them, so treat those as rejected URLs and fall through.
                    if content_type.starts_with("text/html")
                        || content_type.starts_with("application/json")
                        || content_type.starts_with("text/plain")
                    {
                        return false;
                    }
                    // Some blocked endpoints send a 200 HTML/JSON body with a generic content
                    // type; inspect the first chunk so a bot-check page is never handed to mpv.
                    match response.chunk().await {
                        Ok(Some(chunk)) => looks_like_playable_prefix(&chunk),
                        Ok(None) => false,
                        Err(_) => false,
                    }
                }
                Err(_) => false,
            }
        })
    }
}

/// Resolves a canonical track through the full 6-level cascade with Smart Replace.
pub async fn resolve_track(
    track: CanonicalTrack,
    mode: VpnMode,
    socks_port: Option<u16>,
    prefer_lossless: bool,
    max_bitrate_kbps: Option<u32>,
    allow_video_fallback: bool,
) -> Result<AudioStreamResult, String> {
    let cache_key = format!(
        "cascade:{}:{}:{}:{prefer_lossless}:{max_bitrate_kbps:?}:{allow_video_fallback}:{mode:?}:{socks_port:?}",
        track.artists.first().cloned().unwrap_or_default(),
        track.title,
        track
            .source_hints
            .get("youtube")
            .cloned()
            .unwrap_or_else(|| track.id.clone()),
    );
    if let Some(hit) = core_models::stream_cache::get(&cache_key) {
        return Ok(hit);
    }
    let client = network_client(mode, socks_port)?;
    let cfg = current_config();
    let scope = format!("{mode:?}:{socks_port:?}");
    let validator = HttpStreamValidator {
        client: client.clone(),
    };
    let cascade = build_cascade_scoped(client, &cfg, allow_video_fallback, scope);
    let quality = QualityProfile {
        prefer_lossless,
        max_bitrate_kbps,
        allow_video_fallback,
    };
    let resolved = cascade
        .resolve_with_smart_replace_validated(&track, &quality, Some(&validator))
        .await
        .map_err(|e| e.to_string())?;
    core_models::stream_cache::put(cache_key, &resolved.stream);
    Ok(resolved.stream)
}

// ---- DSP / AutoEQ -------------------------------------------------------------------------

/// Default DSP configuration for the client.
#[flutter_rust_bridge::frb(sync)]
pub fn dsp_default_config() -> DspConfig {
    DspConfig::default()
}

/// Builds the libmpv `af` filter chain for the given DSP configuration.
#[flutter_rust_bridge::frb(sync)]
pub fn dsp_build_filter(config: DspConfig) -> String {
    dsp_core::build_mpv_audio_filter(&config)
}

/// Builds mpv `key=value` properties (speed, pitch correction, gapless, af, exclusive output).
#[flutter_rust_bridge::frb(sync)]
pub fn dsp_build_properties(config: DspConfig) -> Vec<String> {
    dsp_core::build_mpv_property_list(&config)
}

#[flutter_rust_bridge::frb(sync)]
pub fn dsp_loudness_gain(source_lufs: f32, target_lufs: f32, true_peak_db: Option<f32>) -> f32 {
    dsp_core::loudness_gain_db(source_lufs, target_lufs, true_peak_db)
}

#[flutter_rust_bridge::frb(sync)]
pub fn dsp_quality_label(
    codec: Option<String>,
    bitrate_kbps: Option<u32>,
    sample_rate_hz: Option<u32>,
    bit_depth: Option<u8>,
) -> String {
    dsp_core::quality_label(codec.as_deref(), bitrate_kbps, sample_rate_hz, bit_depth)
}

/// Searches the bundled AutoEQ catalog (5000+ models).
#[flutter_rust_bridge::frb(sync)]
pub fn autoeq_search(query: String, limit: u32) -> Vec<AutoEqModel> {
    dsp_core::search_autoeq(&query, limit.max(1) as usize)
}

/// Parses an AutoEQ ParametricEQ.txt body.
#[flutter_rust_bridge::frb(sync)]
pub fn autoeq_parse_profile(model_id: String, text: String) -> AutoEqProfile {
    dsp_core::parse_autoeq_profile(&model_id, &text)
}

/// Fetches a model's ParametricEQ.txt from the AutoEQ repository (through the active route).
pub async fn autoeq_fetch_profile(
    model_id: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<AutoEqProfile, String> {
    let url = dsp_core::autoeq_profile_url(&model_id);
    let client = network_client(mode, socks_port)?;
    let text = client
        .get_text(&url, &HashMap::new())
        .await
        .map_err(|e| e.to_string())?;
    Ok(dsp_core::parse_autoeq_profile(&model_id, &text))
}

// ---- Lyrics --------------------------------------------------------------------------------

/// Fetches lyrics via LRCLIB -> NetEase -> YTM cascade with optional translation.
pub async fn lyrics_fetch(
    track: CanonicalTrack,
    translate_to: Option<String>,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<LyricsBundle, String> {
    let client = network_client(mode, socks_port)?;
    let cfg = current_config();
    let cascade = lyrics_core::LyricsCascade::from_config(client, &cfg);
    Ok(cascade.fetch(&track, translate_to.as_deref()).await)
}

/// Lyrics Search: finds tracks by a line of lyrics through LRCLIB.
pub async fn lyrics_search(
    query: String,
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    let client = network_client(mode, socks_port)?;
    let cfg = current_config();
    let source = lyrics_core::LrclibSearchSource::new(
        client,
        base_for(&cfg, "lrclib", "https://lrclib.net"),
    );
    let filter = core_models::SearchFilter {
        limit: limit.max(1),
        include_explicit: true,
        country: None,
    };
    source
        .search(&query, &filter)
        .await
        .map_err(|e| e.to_string())
}

#[flutter_rust_bridge::frb(sync)]
pub fn lyrics_parse_lrc(text: String) -> Vec<LyricsLine> {
    lyrics_core::parse_lrc(&text)
}

/// Parses TTML / YRC / LRC / plain lyrics into rich word-level lines (JSON).
#[flutter_rust_bridge::frb(sync)]
pub fn lyrics_parse_rich(text: String) -> Result<String, String> {
    serde_json::to_string(&lyrics_core::parse_rich_lyrics(&text))
        .map_err(|e| format!("lyrics rich JSON: {e}"))
}

/// Looks for a word-level lyrics sidecar next to a local audio file (`.ttml`, `.yrc` then
/// `.lrc`) and returns rich lines JSON, or `None` when no sidecar exists.
#[flutter_rust_bridge::frb(sync)]
pub fn lyrics_load_sidecar(audio_path: String) -> Result<Option<String>, String> {
    let path = Path::new(&audio_path);
    if audio_path.trim().is_empty() {
        return Ok(None);
    }
    for ext in ["ttml", "yrc", "lrc"] {
        let candidate = path.with_extension(ext);
        if candidate.is_file() {
            let text = std::fs::read_to_string(&candidate)
                .map_err(|e| format!("read lyrics sidecar {}: {e}", candidate.display()))?;
            let rich = lyrics_core::parse_rich_lyrics(&text);
            let json =
                serde_json::to_string(&rich).map_err(|e| format!("lyrics sidecar JSON: {e}"))?;
            return Ok(Some(json));
        }
    }
    Ok(None)
}

/// Shifts rich line/word timestamps by `offset_ms` (positive delays, negative advances).
#[flutter_rust_bridge::frb(sync)]
pub fn lyrics_apply_offset(rich_json: String, offset_ms: i64) -> Result<String, String> {
    let rich: lyrics_core::LyricsRich =
        serde_json::from_str(&rich_json).map_err(|e| format!("invalid rich lyrics JSON: {e}"))?;
    let shifted = lyrics_core::apply_lyrics_offset(&rich.lines, offset_ms);
    serde_json::to_string(&shifted).map_err(|e| format!("lyrics offset JSON: {e}"))
}

/// Returns the active line index for `position_ms` in rich lyrics JSON, or `-1` when none.
#[flutter_rust_bridge::frb(sync)]
pub fn lyrics_active_line(rich_json: String, position_ms: u64) -> i32 {
    serde_json::from_str::<Vec<lyrics_core::LyricsRichLine>>(&rich_json)
        .ok()
        .and_then(|lines| lyrics_core::active_line_at(&lines, position_ms))
        .map(|idx| idx as i32)
        .unwrap_or(-1)
}

/// Romanizes Cyrillic, Japanese kana and Chinese text for the romanized lyrics view.
#[flutter_rust_bridge::frb(sync)]
pub fn lyrics_romanize(text: String) -> String {
    lyrics_core::romanize_text(&text)
}

/// Opt-in AI translation of lyrics lines through an OpenAI-compatible chat completions endpoint
/// (cloud or local model). Keeps line breaks one-to-one so synced lines stay aligned.
pub async fn lyrics_translate_ai(
    text: String,
    target_lang: String,
    endpoint_url: String,
    api_key: String,
    model: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return Ok(String::new());
    }
    let endpoint = endpoint_url.trim().to_string();
    let parsed =
        reqwest::Url::parse(&endpoint).map_err(|e| format!("invalid AI endpoint URL: {e}"))?;
    let scheme = parsed.scheme().to_ascii_lowercase();
    let is_loopback = parsed
        .host_str()
        .map(|h| matches!(h, "localhost" | "127.0.0.1" | "::1"))
        .unwrap_or(false);
    if scheme != "https" && !(scheme == "http" && is_loopback) {
        return Err(
            "AI endpoint must use https:// (http:// is allowed only for loopback local models)"
                .into(),
        );
    }
    let lang = target_lang.trim().to_string();
    if lang.is_empty() || lang.len() > 16 {
        return Err("target language is invalid".into());
    }
    let model = if model.trim().is_empty() {
        "gpt-4o-mini".to_string()
    } else {
        model.trim().to_string()
    };
    // Keep each source line as its own line; ask for a strict one-to-one translation.
    let source = trimmed.chars().take(12_000).collect::<String>();
    let body = serde_json::json!({
        "model": model,
        "temperature": 0.2,
        "messages": [
            {
                "role": "system",
                "content": format!(
                    "You translate song lyrics to language code '{}'. Translate every line separately, keep the exact same number of lines and line breaks, do not add notes, explanations or romanization. Output only the translated lyrics.",
                    lang
                )
            },
            { "role": "user", "content": source }
        ]
    });
    let client = network_client(mode, socks_port)?;
    let mut headers = HashMap::new();
    headers.insert("Content-Type".to_string(), "application/json".to_string());
    if !api_key.trim().is_empty() {
        headers.insert(
            "Authorization".to_string(),
            format!("Bearer {}", api_key.trim()),
        );
    }
    let response = client
        .post_json_headers(&endpoint, &body, &headers)
        .await
        .map_err(|e| format!("AI translation request failed: {e}"))?;
    let content = response
        .pointer("/choices/0/message/content")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .ok_or_else(|| "AI translation response has no choices[0].message.content".to_string())?;
    Ok(content.to_string())
}

// ---- My Wave / Wrapped / Smart Playlists ---------------------------------------------------

#[flutter_rust_bridge::frb(sync)]
pub fn wave_generate(
    config: WaveConfig,
    candidates: Vec<CanonicalTrack>,
    profile: TasteProfile,
    history: Vec<PlaybackHistoryEvent>,
    banned_keys: Vec<String>,
    now_ms: Option<i64>,
) -> WavePlan {
    wave_core::generate_wave(
        &config,
        &candidates,
        &profile,
        &history,
        &banned_keys,
        now_ms.unwrap_or_else(core_models::now_ms),
    )
}

#[flutter_rust_bridge::frb(sync)]
pub fn wave_apply_event(
    profile: TasteProfile,
    event: PlaybackHistoryEvent,
    duration_ms: u64,
    artist: Option<String>,
) -> TasteProfile {
    let mut next = profile;
    wave_core::apply_playback_event(&mut next, &event, duration_ms, artist.as_deref());
    next
}

#[flutter_rust_bridge::frb(sync)]
pub fn wave_add_weight(
    profile: TasteProfile,
    key: String,
    delta: f64,
    now_ms: Option<i64>,
) -> TasteProfile {
    let mut next = profile;
    wave_core::add_taste_weight(
        &mut next,
        &key,
        delta,
        now_ms.unwrap_or_else(core_models::now_ms),
    );
    next
}

#[flutter_rust_bridge::frb(sync)]
pub fn wrapped_stats(
    events: Vec<PlaybackHistoryEvent>,
    tracks: Vec<CanonicalTrack>,
    period_start_ms: i64,
    period_end_ms: i64,
) -> WrappedStats {
    wave_core::wrapped_stats(&events, &tracks, period_start_ms, period_end_ms)
}

#[flutter_rust_bridge::frb(sync)]
pub fn smart_playlist_filter(
    tracks: Vec<CanonicalTrack>,
    rules_json: String,
    features: Vec<TrackFeatures>,
    feature_ids: Vec<String>,
    history: Vec<PlaybackHistoryEvent>,
    now_ms: Option<i64>,
) -> Vec<CanonicalTrack> {
    wave_core::filter_smart_playlist(
        &tracks,
        &rules_json,
        &features,
        &feature_ids,
        &history,
        now_ms.unwrap_or_else(core_models::now_ms),
    )
}

#[flutter_rust_bridge::frb(sync)]
pub fn camelot_from_key(key: String) -> Option<String> {
    wave_core::camelot_from_key(&key)
}

#[flutter_rust_bridge::frb(sync)]
pub fn track_features(bpm: Option<f32>, key: Option<String>, energy: Option<f32>) -> TrackFeatures {
    TrackFeatures {
        bpm,
        camelot: key.as_deref().and_then(wave_core::camelot_from_key),
        energy,
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn harmonic_automix(
    tracks: Vec<CanonicalTrack>,
    features: Vec<TrackFeatures>,
    feature_ids: Vec<String>,
) -> Vec<CanonicalTrack> {
    wave_core::harmonic_automix_order(&tracks, &features, &feature_ids)
}

// ---- Radio ---------------------------------------------------------------------------------

pub async fn radio_search(
    query: String,
    tag: Option<String>,
    country: Option<String>,
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<RadioStation>, String> {
    let client = network_client(mode, socks_port)?;
    let cfg = current_config();
    let engine = RadioEngine::new(client, &cfg);
    engine
        .search_stations(&query, tag.as_deref(), country.as_deref(), limit)
        .await
        .map_err(|e| e.to_string())
}

pub async fn radio_resolve_playlist(
    url: String,
    region_route: RegionRoute,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let effective_mode = route_mode_for_station(region_route, mode);
    let client = network_client(effective_mode, socks_port)?;
    let cfg = current_config();
    let engine = RadioEngine::new(client, &cfg);
    engine
        .resolve_playlist_url(&url)
        .await
        .map_err(|e| e.to_string())
}

#[flutter_rust_bridge::frb(sync)]
pub fn radio_parse_icy(raw: String, station_name: Option<String>) -> IcyMetadataEvent {
    radio_engine::parse_icy_metadata_with_station(&raw, station_name.as_deref())
}

#[flutter_rust_bridge::frb(sync)]
pub fn radio_parse_fallback_catalog(json: String) -> Result<Vec<RadioStation>, String> {
    radio_engine::parse_fallback_catalog(&json).map_err(|e| e.to_string())
}

#[flutter_rust_bridge::frb(sync)]
pub fn radio_parse_playlist(content: String, base_url: Option<String>) -> Result<String, String> {
    radio_engine::parse_playlist(&content, base_url.as_deref()).map_err(|e| e.to_string())
}

fn recording_engines() -> &'static Mutex<HashMap<String, Arc<RadioEngine>>> {
    static ENGINES: OnceLock<Mutex<HashMap<String, Arc<RadioEngine>>>> = OnceLock::new();
    ENGINES.get_or_init(|| Mutex::new(HashMap::new()))
}

pub async fn radio_recording_start(
    config: StreamRecordingConfig,
    stream_url: String,
    station_name: Option<String>,
    region_route: RegionRoute,
    mode: VpnMode,
    socks_port: Option<u16>,
    split_by_track: bool,
) -> Result<(), String> {
    let effective_mode = route_mode_for_station(region_route, mode);
    let client = network_client(effective_mode, socks_port)?;
    let cfg = current_config();
    let engine = Arc::new(RadioEngine::new(client, &cfg));
    let mut rec_config = config.clone();
    rec_config.split_by_track = split_by_track;
    engine
        .start_recording(rec_config, stream_url, station_name)
        .await
        .map_err(|e| e.to_string())?;
    recording_engines()
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .insert(config.station_id, engine);
    Ok(())
}

#[flutter_rust_bridge::frb(sync)]
pub fn radio_recording_stop(station_id: String) -> Result<String, String> {
    let engine = recording_engines()
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .remove(&station_id)
        .ok_or_else(|| format!("no active recording for {station_id}"))?;
    engine
        .stop_recording(&station_id)
        .map_err(|e| e.to_string())
}

#[flutter_rust_bridge::frb(sync)]
pub fn radio_recording_status(station_id: String) -> Option<RadioRecordingStatus> {
    let engines = recording_engines()
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    engines
        .get(&station_id)
        .and_then(|engine| engine.recording_status(&station_id))
}

// ---- Downloads / Storage / Library Audit / Ringtones ---------------------------------------

/// In-flight cancellable downloads keyed by an explicit caller-supplied cancellation key (never
/// by track id: a Smart Pre-cache download and a queued download of the same track are
/// independent and must not cancel each other).
static DOWNLOAD_CANCELS: OnceLock<Mutex<HashMap<String, Arc<AtomicBool>>>> = OnceLock::new();

fn download_cancel_registry() -> &'static Mutex<HashMap<String, Arc<AtomicBool>>> {
    DOWNLOAD_CANCELS.get_or_init(|| Mutex::new(HashMap::new()))
}

/// Removes the cancellation entry registered by `download_track_cancellable` when the call exits
/// (success, error, cancellation or panic). The entry is only removed when it still points at
/// this call's flag, so a newer call registered under the same key is never dropped.
struct DownloadCancelGuard {
    cancel_key: String,
    flag: Arc<AtomicBool>,
}

impl Drop for DownloadCancelGuard {
    fn drop(&mut self) {
        let mut registry = download_cancel_registry()
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if registry
            .get(&self.cancel_key)
            .is_some_and(|flag| Arc::ptr_eq(flag, &self.flag))
        {
            registry.remove(&self.cancel_key);
        }
    }
}

/// Sets the cancel flag registered under `cancel_key` and removes it from the active registry.
/// Safe to call when no download is registered under that key (no-op).
#[flutter_rust_bridge::frb(sync)]
pub fn download_cancel(cancel_key: String) {
    let key = cancel_key.trim().to_string();
    if key.is_empty() {
        return;
    }
    let flag = {
        let mut registry = download_cancel_registry()
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        registry.remove(&key)
    };
    if let Some(flag) = flag {
        flag.store(true, Ordering::SeqCst);
    }
}

/// Returns whether a cancellable download is currently registered under `cancel_key`.
#[flutter_rust_bridge::frb(sync)]
pub fn download_is_active(cancel_key: String) -> bool {
    let key = cancel_key.trim();
    if key.is_empty() {
        return false;
    }
    download_cancel_registry()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .contains_key(key)
}

/// Resolves the stream through the source cascade and streams it to disk while observing
/// `cancel`. Cancellation is also raced against the cascade resolution so a slow/hanging
/// provider lookup cannot delay an abort.
async fn run_download(
    request: DownloadRequest,
    mode: VpnMode,
    socks_port: Option<u16>,
    cancel: Arc<AtomicBool>,
) -> Result<DownloadOutcome, String> {
    if cancel.load(Ordering::SeqCst) {
        return Err(downloader_core::DOWNLOAD_CANCELLED_ERROR.to_string());
    }
    let client = network_client(mode, socks_port)?;
    let cfg = current_config();
    let format = request.format.to_ascii_lowercase();
    let prefer_lossless = matches!(format.as_str(), "" | "auto" | "flac");
    let allow_video = !matches!(format.as_str(), "opus" | "mp3" | "aac" | "m4a");
    let scope = format!("{mode:?}:{socks_port:?}");
    let validator = HttpStreamValidator {
        client: client.clone(),
    };
    let cascade = build_cascade_scoped(client.clone(), &cfg, allow_video, scope);
    let quality = QualityProfile {
        prefer_lossless,
        max_bitrate_kbps: request.max_bitrate_kbps,
        allow_video_fallback: allow_video,
    };
    let resolved = tokio::select! {
        biased;
        _ = downloader_core::wait_until_cancelled(cancel.as_ref()) => {
            return Err(downloader_core::DOWNLOAD_CANCELLED_ERROR.to_string());
        }
        resolved = cascade.resolve_with_smart_replace_validated(
            &request.track,
            &quality,
            Some(&validator),
        ) => resolved.map_err(|e| e.to_string())?,
    };
    if cancel.load(Ordering::SeqCst) {
        return Err(downloader_core::DOWNLOAD_CANCELLED_ERROR.to_string());
    }
    // Never persist a 30-second catalog preview as a downloaded track: if previews were enabled
    // manually for debugging, fail explicitly instead of saving a truncated file.
    if resolved.stream.source_id == "preview" {
        return Err(
            "Загрузка недоступна: найдено только 30-секундное превью, полная версия не найдена"
                .into(),
        );
    }
    let downloader = downloader_core::Downloader::new(client);
    downloader
        .download_cancellable(&request, &resolved.stream, cancel)
        .await
}

/// Downloads a track without registering for cancellation (Smart Pre-cache, legacy callers).
/// The call can never be cancelled through [`download_cancel`] and never occupies a
/// cancellation key, so it cannot be affected by (or affect) queued cancellable downloads.
pub async fn download_track(
    request: DownloadRequest,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<DownloadOutcome, String> {
    run_download(request, mode, socks_port, Arc::new(AtomicBool::new(false))).await
}

/// Downloads a track registered for cancellation under `cancel_key` (caller-supplied, non-empty,
/// unique among active downloads). [`download_cancel`] with the same key aborts this call only;
/// other concurrent downloads — even of the same track id under a different key — are unaffected.
/// Returns [`downloader_core::DOWNLOAD_CANCELLED_ERROR`] when cancelled before the atomic rename
/// committed the final file; once the call returns success the file is complete and persisted.
#[flutter_rust_bridge::frb]
pub async fn download_track_cancellable(
    request: DownloadRequest,
    mode: VpnMode,
    socks_port: Option<u16>,
    cancel_key: String,
) -> Result<DownloadOutcome, String> {
    let key = cancel_key.trim().to_string();
    if key.is_empty() {
        return Err("cancel_key must not be empty".into());
    }
    let cancel = Arc::new(AtomicBool::new(false));
    {
        let mut registry = download_cancel_registry()
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if registry.contains_key(&key) {
            return Err(format!("cancel_key '{key}' is already active"));
        }
        registry.insert(key.clone(), cancel.clone());
    }
    let _cancel_guard = DownloadCancelGuard {
        cancel_key: key,
        flag: cancel.clone(),
    };
    run_download(request, mode, socks_port, cancel).await
}

pub async fn opensubsonic_search(
    base_url: String,
    username: String,
    password: String,
    query: String,
    limit: u32,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    let client = network_client(mode, socks_port)?;
    let source = OpenSubsonicSource::new(client, base_url, username, password);
    let filter = core_models::SearchFilter {
        limit: limit.max(1),
        include_explicit: true,
        country: None,
    };
    source
        .search(&query, &filter)
        .await
        .map_err(|e| e.to_string())
}

pub async fn opensubsonic_album(
    base_url: String,
    username: String,
    password: String,
    album_id: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Vec<CanonicalTrack>, String> {
    let client = network_client(mode, socks_port)?;
    let source = OpenSubsonicSource::new(client, base_url, username, password);
    source
        .fetch_album(&album_id)
        .await
        .map_err(|e| e.to_string())
}

pub async fn opensubsonic_resolve(
    track: CanonicalTrack,
    base_url: String,
    username: String,
    password: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<AudioStreamResult, String> {
    let client = network_client(mode, socks_port)?;
    let source = OpenSubsonicSource::new(client, base_url, username, password);
    source
        .resolve_stream(&track, &QualityProfile::default())
        .await
        .map_err(|e| e.to_string())
}

#[flutter_rust_bridge::frb(sync)]
pub fn plan_precache(
    queue: Vec<CanonicalTrack>,
    current_index: u32,
    lookahead: u32,
) -> Vec<CanonicalTrack> {
    downloader_core::plan_precache(&queue, current_index as usize, lookahead as usize)
}

#[flutter_rust_bridge::frb(sync)]
pub fn storage_scan(root: String, quota_bytes: u64) -> StorageReport {
    downloader_core::scan_storage(Path::new(&root), quota_bytes)
}

#[flutter_rust_bridge::frb(sync)]
pub fn storage_prune_lru(root: String, quota_bytes: u64) -> Vec<String> {
    downloader_core::prune_lru(Path::new(&root), quota_bytes)
}

#[flutter_rust_bridge::frb(sync)]
pub fn storage_compress_flac(source_path: String, output_dir: String) -> Result<String, String> {
    downloader_core::compress_flac_to_opus(Path::new(&source_path), Path::new(&output_dir))
        .map(|p| p.to_string_lossy().to_string())
}

#[flutter_rust_bridge::frb(sync)]
pub fn library_audit(tracks: Vec<CanonicalTrack>) -> LibraryAuditReport {
    downloader_core::audit_library(&tracks)
}

#[flutter_rust_bridge::frb(sync)]
pub fn ringtone_waveform(path: String, points: u32) -> Result<Vec<f32>, String> {
    downloader_core::waveform_peaks(Path::new(&path), points.max(1) as usize)
}

#[flutter_rust_bridge::frb(sync)]
pub fn ringtone_cut_wav(
    source_path: String,
    output_path: String,
    start_ms: u64,
    end_ms: u64,
    fade_in_ms: u64,
    fade_out_ms: u64,
) -> Result<u64, String> {
    downloader_core::cut_wav_ringtone(
        Path::new(&source_path),
        Path::new(&output_path),
        start_ms,
        end_ms,
        fade_in_ms,
        fade_out_ms,
    )
}

// ---- Chords / Tabs -------------------------------------------------------------------------

#[flutter_rust_bridge::frb(sync)]
pub fn chords_parse(input: String, source: String) -> ChordSheet {
    chords_core::parse_chord_sheet(&input, &source)
}

#[flutter_rust_bridge::frb(sync)]
pub fn chords_transpose(sheet: ChordSheet, semitones: i32) -> ChordSheet {
    chords_core::transpose_sheet(&sheet, semitones)
}

pub async fn chords_fetch_amdm(
    query: String,
    base_url: Option<String>,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<ChordSheet, String> {
    let client = network_client(mode, socks_port)?;
    let cfg = current_config();
    let base = base_url
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| base_for(&cfg, "chords", "https://amdm.ru"));
    chords_core::fetch_amdm(&client, &base, &query).await
}

// ---- Import / Deep Links -------------------------------------------------------------------

#[flutter_rust_bridge::frb(sync)]
pub fn import_parse(input: String, source_hint: Option<String>) -> ImportParseResult {
    parse_import_input(&input, source_hint.as_deref())
}

#[flutter_rust_bridge::frb(sync)]
pub fn deep_link_parse(url: String) -> Option<DeepLinkInfo> {
    parse_deep_link(&url).map(|d| DeepLinkInfo {
        service: d.service,
        kind: d.kind,
        id: d.id,
    })
}

/// Resolves a public deep link into import entries using keyless oEmbed / Deezer public API.
pub async fn import_resolve_deep_link(
    url: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<ImportParseResult, String> {
    let Some(link) = parse_deep_link(&url) else {
        return Err("unsupported or unrecognized deep link".into());
    };
    let client = network_client(mode, socks_port)?;
    let source = format!("deeplink:{}:{}:{}", link.service, link.kind, link.id);
    if link.kind != "track" {
        return Ok(ImportParseResult {
            source,
            playlist_name: Some(format!("{} {}", link.service, link.kind)),
            entries: Vec::new(),
        });
    }
    let mut entry = ImportEntry {
        artist: String::new(),
        title: String::new(),
        album: None,
        duration_ms: None,
        isrc: None,
        source_hint: Some(format!("{}:{}", link.service, link.id)),
    };
    match link.service.as_str() {
        "youtube" => {
            let oembed = format!(
                "https://www.youtube.com/oembed?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3D{}&format=json",
                link.id
            );
            let value = client.get_json(&oembed).await.map_err(|e| e.to_string())?;
            entry.title = value
                .get("title")
                .and_then(serde_json::Value::as_str)
                .unwrap_or_default()
                .to_string();
            entry.artist = value
                .get("author_name")
                .and_then(serde_json::Value::as_str)
                .unwrap_or_default()
                .to_string();
        }
        "spotify" => {
            let oembed = format!(
                "https://open.spotify.com/oembed?url=https%3A%2F%2Fopen.spotify.com%2Ftrack%2F{}",
                link.id
            );
            let value = client.get_json(&oembed).await.map_err(|e| e.to_string())?;
            entry.title = value
                .get("title")
                .and_then(serde_json::Value::as_str)
                .unwrap_or_default()
                .to_string();
        }
        "deezer" => {
            let value = client
                .get_json(&format!("https://api.deezer.com/track/{}", link.id))
                .await
                .map_err(|e| e.to_string())?;
            entry.title = value
                .get("title")
                .and_then(serde_json::Value::as_str)
                .unwrap_or_default()
                .to_string();
            entry.artist = value
                .pointer("/artist/name")
                .and_then(serde_json::Value::as_str)
                .unwrap_or_default()
                .to_string();
            entry.album = value
                .pointer("/album/title")
                .and_then(serde_json::Value::as_str)
                .map(ToOwned::to_owned);
            entry.duration_ms = value
                .get("duration")
                .and_then(serde_json::Value::as_u64)
                .map(|s| s * 1000);
        }
        "soundcloud" => {
            let oembed = format!(
                "https://soundcloud.com/oembed?format=json&url=https%3A%2F%2Fsoundcloud.com%2F{}",
                link.id
            );
            let value = client.get_json(&oembed).await.map_err(|e| e.to_string())?;
            entry.title = value
                .get("title")
                .and_then(serde_json::Value::as_str)
                .unwrap_or_default()
                .to_string();
            entry.artist = value
                .get("author_name")
                .and_then(serde_json::Value::as_str)
                .unwrap_or_default()
                .to_string();
        }
        _ => {
            return Err(format!(
                "{} track links require catalog search by title/artist (no keyless public API)",
                link.service
            ));
        }
    }
    if entry.title.trim().is_empty() {
        return Err("deep link metadata did not contain a title".into());
    }
    Ok(ImportParseResult {
        source,
        playlist_name: None,
        entries: vec![entry],
    })
}

/// Matches imported entries against the meta-catalog and Smart Replace ranking.
pub async fn import_match_entries(
    parsed: ImportParseResult,
    mode: VpnMode,
    socks_port: Option<u16>,
    limit: u32,
) -> Result<ImportReport, String> {
    let client = network_client(mode, socks_port)?;
    let cfg = current_config();
    let aggregator = MetaAggregator::new(client, &cfg);
    let entries = parsed
        .entries
        .into_iter()
        .take(limit.max(1) as usize * 100)
        .collect::<Vec<_>>();
    let mut items = Vec::new();
    let mut matched_count = 0u32;
    let mut source_errors: Vec<String> = Vec::new();
    for entry in &entries {
        let mut direct_hint_track: Option<CanonicalTrack> = None;
        if let Some(hint) = &entry.source_hint {
            if let Some((service, id)) = hint.split_once(':') {
                if service == "youtube" {
                    let mut t =
                        CanonicalTrack::new(entry.title.clone(), vec![entry.artist.clone()]);
                    t.source_hints.insert("youtube".into(), id.to_string());
                    direct_hint_track = Some(t);
                }
            }
        }
        let query = format!("{} {}", entry.artist, entry.title);
        let search = aggregator.search(query.trim(), 8).await;
        for err in &search.provider_errors {
            if !source_errors.contains(err) {
                source_errors.push(err.clone());
            }
        }
        let mut candidates = search.tracks;
        if let Some(direct) = direct_hint_track {
            candidates.insert(0, direct);
        }
        let target = CanonicalTrack::new(
            entry.title.clone(),
            if entry.artist.trim().is_empty() {
                vec!["Unknown artist".into()]
            } else {
                vec![entry.artist.clone()]
            },
        );
        let mut target = target;
        target.album = entry.album.clone();
        target.duration_ms = entry.duration_ms.unwrap_or(0);
        target.isrc = entry.isrc.clone();
        let ranked = resolver::rank_smart_replace(&target, &candidates);
        let (matched, score) = ranked
            .first()
            .map(|(t, s)| (Some((*t).clone()), *s))
            .unwrap_or((None, 0));
        let accepted = matched.filter(|_| score >= 40);
        if accepted.is_some() {
            matched_count += 1;
        }
        items.push(ImportMatch {
            entry: entry.clone(),
            matched: accepted,
            score,
            attempted_sources: search.providers_ok,
        });
    }
    Ok(ImportReport {
        source: parsed.source,
        playlist_name: parsed.playlist_name,
        total: entries.len() as u32,
        matched: matched_count,
        items,
        source_errors,
    })
}

// ---- Diagnostics / Health ------------------------------------------------------------------

fn sanitize_diagnostics_text(text: &str) -> String {
    text.split_whitespace()
        .map(|token| {
            let trimmed = token.trim_matches(|c: char| matches!(c, ',' | ';' | ')' | '('));
            let parts: Vec<&str> = trimmed.split('.').collect();
            let ipv4 = parts.len() == 4
                && parts.iter().all(|p| {
                    !p.is_empty() && p.len() <= 3 && p.chars().all(|c| c.is_ascii_digit())
                });
            if ipv4 || trimmed.contains("://") || trimmed.contains('@') {
                token.replace(trimmed, "[redacted]")
            } else {
                token.to_string()
            }
        })
        .collect::<Vec<_>>()
        .join(" ")
}

async fn timed_probe<F>(service: &str, route: &str, timeout_ms: u64, fut: F) -> HealthItem
where
    F: std::future::Future<Output = Result<String, String>>,
{
    let started = std::time::Instant::now();
    match tokio::time::timeout(std::time::Duration::from_millis(timeout_ms.max(500)), fut).await {
        Ok(Ok(detail)) => HealthItem {
            service: service.to_string(),
            state: HealthState::Ok,
            latency_ms: Some(started.elapsed().as_millis().min(u32::MAX as u128) as u32),
            detail,
            route: route.to_string(),
        },
        Ok(Err(err)) => HealthItem {
            service: service.to_string(),
            state: if err.to_ascii_lowercase().contains("proxy") {
                HealthState::Blocked
            } else {
                HealthState::Error
            },
            latency_ms: Some(started.elapsed().as_millis().min(u32::MAX as u128) as u32),
            detail: err,
            route: route.to_string(),
        },
        Err(_) => HealthItem {
            service: service.to_string(),
            state: HealthState::Blocked,
            latency_ms: Some(timeout_ms.min(u32::MAX as u64) as u32),
            detail: "request timed out".into(),
            route: route.to_string(),
        },
    }
}

/// Live health probes for all sources with latency and a sanitized export report.
pub async fn health_check_all(
    mode: VpnMode,
    socks_port: Option<u16>,
    timeout_ms: u32,
) -> HealthReport {
    let cfg = current_config();
    let client = match network_client(mode, socks_port) {
        Ok(c) => c,
        Err(err) => {
            let item = HealthItem {
                service: "network".into(),
                state: HealthState::Error,
                latency_ms: None,
                detail: err,
                route: "direct".into(),
            };
            let report = HealthReport {
                generated_at_ms: core_models::now_ms(),
                exported_log: format!("OmniMusic diagnostics\nnetwork error: {}", item.detail),
                items: vec![item],
            };
            return report;
        }
    };
    let timeout = timeout_ms.max(1000) as u64;
    let vpn = vpn_status();
    let vpn_route = format!("127.0.0.1:{}", vpn.proxy_port);
    let vpn_item = HealthItem {
        service: "vpn".into(),
        state: match vpn.state {
            VpnState::Running => HealthState::Ok,
            VpnState::Starting => HealthState::Degraded,
            VpnState::Error => HealthState::Error,
            VpnState::Stopped => HealthState::Disabled,
        },
        latency_ms: vpn.latency_ms,
        detail: format!(
            "state={:?}, mode={:?}, nodes={}, proxy=127.0.0.1:{}",
            vpn.state, vpn.mode, vpn.node_count, vpn.proxy_port
        ),
        route: vpn_route,
    };

    let deezer_url = "https://api.deezer.com/search?q=daft%20punk&limit=1";
    let itunes_url = "https://itunes.apple.com/search?term=daft%20punk&entity=song&limit=1";
    let mb_url = "https://musicbrainz.org/ws/2/recording?query=daft%20punk&fmt=json&limit=1";
    let lrclib_url = "https://lrclib.net/api/get?artist_name=Daft%20Punk&track_name=One%20More%20Time&album_name=Discovery&duration=320";

    let q1 = async {
        let value = client
            .get_json(deezer_url)
            .await
            .map_err(|e| e.to_string())?;
        Ok(format!(
            "tracks: {}",
            value
                .get("data")
                .and_then(|d| d.as_array())
                .map(|a| a.len())
                .unwrap_or(0)
        ))
    };
    let q2 = async {
        let value = client
            .get_json(itunes_url)
            .await
            .map_err(|e| e.to_string())?;
        Ok(format!(
            "results: {}",
            value
                .get("resultCount")
                .and_then(|d| d.as_u64())
                .unwrap_or(0)
        ))
    };
    let q3 = async {
        let value = client.get_json(mb_url).await.map_err(|e| e.to_string())?;
        Ok(format!(
            "recordings: {}",
            value
                .get("recordings")
                .and_then(|d| d.as_array())
                .map(|a| a.len())
                .unwrap_or(0)
        ))
    };
    let q4 = async {
        let value = client
            .get_json(lrclib_url)
            .await
            .map_err(|e| e.to_string())?;
        Ok(format!(
            "syncedLyrics: {}",
            value
                .get("syncedLyrics")
                .and_then(|v| v.as_str())
                .is_some_and(|s| !s.is_empty())
        ))
    };
    let q5 = async {
        let source = YtmSource::with_base_url(
            client.clone(),
            base_for(&cfg, "ytm", "https://music.youtube.com"),
        );
        let tracks = source
            .search_tracks("daft punk", 1)
            .await
            .map_err(|e| e.to_string())?;
        Ok(format!("tracks: {}", tracks.len()))
    };
    let q6 = async {
        let browser = radio_engine::RadioBrowserClient::new(client.clone(), &cfg);
        let stations = browser
            .search("record", None, Some("RU"), 1)
            .await
            .map_err(|e| e.to_string())?;
        Ok(format!("stations: {}", stations.len()))
    };
    let q7 = async {
        let block = sources::SponsorBlockClient::new(
            client.clone(),
            base_for(&cfg, "sponsorblock", "https://sponsor.ajay.app"),
            vec!["music_offtopic".into()],
        );
        let ranges = block.skip_ranges("dQw4w9WgXcQ").await?;
        Ok(format!("segments: {}", ranges.len()))
    };
    let q8 = async {
        let source = SoundCloudSource::new(client.clone());
        let filter = core_models::SearchFilter {
            limit: 1,
            include_explicit: true,
            country: None,
        };
        let tracks = source
            .search("daft punk", &filter)
            .await
            .map_err(|e| e.to_string())?;
        Ok(format!("tracks: {}", tracks.len()))
    };
    let q9 = async {
        let source = BandcampSource::new(client.clone(), "https://bandcamp.com");
        let filter = core_models::SearchFilter {
            limit: 1,
            include_explicit: true,
            country: None,
        };
        let tracks = source
            .search("daft punk", &filter)
            .await
            .map_err(|e| e.to_string())?;
        Ok(format!("tracks: {}", tracks.len()))
    };

    let (deezer, itunes, mb, lrclib, ytm, radio, sb, sc, bc) = tokio::join!(
        timed_probe("deezer", "eu_proxy", timeout, q1),
        timed_probe("itunes", "eu_proxy", timeout, q2),
        timed_probe("musicbrainz", "eu_proxy", timeout, q3),
        timed_probe("lrclib", "eu_proxy", timeout, q4),
        timed_probe("ytm", "eu_proxy", timeout, q5),
        timed_probe("radio_browser", "eu_proxy", timeout, q6),
        timed_probe("sponsorblock", "eu_proxy", timeout, q7),
        timed_probe("soundcloud", "eu_proxy", timeout, q8),
        timed_probe("bandcamp", "eu_proxy", timeout, q9),
    );
    let mut items = vec![vpn_item];
    let relay_endpoints = sources::parse_relay_endpoints(&cfg);
    if relay_endpoints.is_empty() {
        items.push(HealthItem {
            service: "lossless_relays".into(),
            state: HealthState::Disabled,
            latency_ms: None,
            detail: "no lossless relays configured in audio.lossless_relays".into(),
            route: "eu_proxy".into(),
        });
    } else {
        for relay in relay_endpoints {
            let item = timed_probe(&format!("relay_{}", relay.id), "eu_proxy", timeout, {
                let c = client.clone();
                let r = relay.clone();
                async move {
                    let source = LosslessRelaySource::new(c, r);
                    let filter = core_models::SearchFilter {
                        limit: 1,
                        include_explicit: true,
                        country: None,
                    };
                    let tracks = source
                        .search("test", &filter)
                        .await
                        .map_err(|e| e.to_string())?;
                    Ok(format!("tracks: {}", tracks.len()))
                }
            })
            .await;
            items.push(item);
        }
    }
    items.extend([deezer, itunes, mb, lrclib, ytm, radio, sb, sc, bc]);
    let generated_at_ms = core_models::now_ms();
    let mut log = format!("OmniMusic diagnostics report\ngenerated_at_ms: {generated_at_ms}\n");
    for item in &items {
        log.push_str(&format!(
            "{} | {:?} | {} ms | route={} | {}\n",
            item.service,
            item.state,
            item.latency_ms
                .map(|v| v.to_string())
                .unwrap_or_else(|| "-".into()),
            item.route,
            item.detail
        ));
    }
    HealthReport {
        generated_at_ms,
        items,
        exported_log: sanitize_diagnostics_text(&log),
    }
}

// ---- Sync / Backup / LAN -------------------------------------------------------------------

#[flutter_rust_bridge::frb(sync)]
pub fn sync_derive_keys(username: String, password: String) -> Result<SyncKeyMaterial, String> {
    sync_core::derive_key_material(&username, &password)
}

#[flutter_rust_bridge::frb(sync)]
pub fn sync_encrypt_snapshot(
    key_hex: String,
    documents: Vec<SyncDocument>,
    device_id: String,
) -> Result<EncryptedSnapshot, String> {
    sync_core::encrypt_snapshot(&key_hex, &documents, &device_id)
}

#[flutter_rust_bridge::frb(sync)]
pub fn sync_decrypt_snapshot(
    key_hex: String,
    snapshot: EncryptedSnapshot,
) -> Result<Vec<SyncDocument>, String> {
    sync_core::decrypt_snapshot(&key_hex, &snapshot)
}

#[flutter_rust_bridge::frb(sync)]
pub fn sync_merge_documents(
    local: Vec<SyncDocument>,
    remote: Vec<SyncDocument>,
) -> Vec<SyncDocument> {
    sync_core::merge_documents(&local, &remote)
}

pub async fn sync_register(
    server_url: String,
    username: String,
    password: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let material = sync_core::derive_key_material(&username, &password)?;
    let client = sync_core::SyncClient::new(network_client(mode, socks_port)?, server_url);
    client.register(&username, &material.auth_hash_hex).await
}

pub async fn sync_login(
    server_url: String,
    username: String,
    password: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<SyncSession, String> {
    let client = sync_core::SyncClient::new(network_client(mode, socks_port)?, server_url);
    client.login(&username, &password).await
}

pub async fn sync_push(
    session: SyncSession,
    snapshot: EncryptedSnapshot,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let client = sync_core::SyncClient::new(
        network_client(mode, socks_port)?,
        session.server_url.clone(),
    );
    client.push(&session, &snapshot).await
}

pub async fn sync_pull(
    session: SyncSession,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Option<EncryptedSnapshot>, String> {
    let client = sync_core::SyncClient::new(
        network_client(mode, socks_port)?,
        session.server_url.clone(),
    );
    client.pull(&session).await
}

pub async fn sync_logout(
    session: SyncSession,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let client = sync_core::SyncClient::new(
        network_client(mode, socks_port)?,
        session.server_url.clone(),
    );
    client.logout(&session).await
}

fn sync_tls_config(
    tls_mode: Option<String>,
    tls_pin_sha256: Option<String>,
) -> Result<sync_core::SyncTlsConfig, String> {
    let mode = tls_mode.unwrap_or_default();
    let pin = tls_pin_sha256.unwrap_or_default();
    match mode.trim().to_ascii_lowercase().as_str() {
        "" | "system" => Ok(sync_core::SyncTlsConfig::system()),
        "pinned" => sync_core::SyncTlsConfig::pinned(pin),
        "self_signed" | "self-signed" => sync_core::SyncTlsConfig::self_signed(pin),
        other => Err(format!(
            "unsupported TLS mode '{other}' (expected system|pinned|self_signed)"
        )),
    }
}

/// Registers a sync account over HTTPS with optional SPKI pinning.
pub async fn sync_register_tls(
    server_url: String,
    username: String,
    password: String,
    tls_mode: Option<String>,
    tls_pin_sha256: Option<String>,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let material = sync_core::derive_key_material(&username, &password)?;
    let client = sync_core::SyncClient::with_tls(
        network_client(mode, socks_port)?,
        server_url,
        sync_tls_config(tls_mode, tls_pin_sha256)?,
    )?;
    client.register(&username, &material.auth_hash_hex).await
}

/// Logs in over HTTPS verifying the TLS pin before sending credentials.
pub async fn sync_login_tls(
    server_url: String,
    username: String,
    password: String,
    tls_mode: Option<String>,
    tls_pin_sha256: Option<String>,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<SyncSession, String> {
    let client = sync_core::SyncClient::with_tls(
        network_client(mode, socks_port)?,
        server_url,
        sync_tls_config(tls_mode, tls_pin_sha256)?,
    )?;
    client.login(&username, &password).await
}

pub async fn sync_push_tls(
    session: SyncSession,
    snapshot: EncryptedSnapshot,
    tls_mode: Option<String>,
    tls_pin_sha256: Option<String>,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let client = sync_core::SyncClient::with_tls(
        network_client(mode, socks_port)?,
        session.server_url.clone(),
        sync_tls_config(tls_mode, tls_pin_sha256)?,
    )?;
    client.push(&session, &snapshot).await
}

pub async fn sync_pull_tls(
    session: SyncSession,
    tls_mode: Option<String>,
    tls_pin_sha256: Option<String>,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<Option<EncryptedSnapshot>, String> {
    let client = sync_core::SyncClient::with_tls(
        network_client(mode, socks_port)?,
        session.server_url.clone(),
        sync_tls_config(tls_mode, tls_pin_sha256)?,
    )?;
    client.pull(&session).await
}

pub async fn sync_logout_tls(
    session: SyncSession,
    tls_mode: Option<String>,
    tls_pin_sha256: Option<String>,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let client = sync_core::SyncClient::with_tls(
        network_client(mode, socks_port)?,
        session.server_url.clone(),
        sync_tls_config(tls_mode, tls_pin_sha256)?,
    )?;
    client.logout(&session).await
}

/// Performs a TLS handshake against the sync server with the configured mode/pin and returns
/// the peer certificate JSON (`spki_sha256_hex`, subject, issuer, validity) or `"none"` for
/// plain HTTP or system mode.
pub async fn sync_probe_tls(
    server_url: String,
    tls_mode: Option<String>,
    tls_pin_sha256: Option<String>,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let client = sync_core::SyncClient::with_tls(
        network_client(mode, socks_port)?,
        server_url,
        sync_tls_config(tls_mode, tls_pin_sha256)?,
    )?;
    match client.probe_server_tls().await? {
        Some(info) => serde_json::to_string(&info).map_err(|e| e.to_string()),
        None => Ok("none".into()),
    }
}

pub async fn sync_webdav_put(
    url: String,
    username: String,
    password: String,
    snapshot: EncryptedSnapshot,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let store =
        sync_core::WebDavStore::new(network_client(mode, socks_port)?, url, &username, &password);
    store.put_snapshot(&snapshot).await
}

pub async fn sync_webdav_get(
    url: String,
    username: String,
    password: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<EncryptedSnapshot, String> {
    let store =
        sync_core::WebDavStore::new(network_client(mode, socks_port)?, url, &username, &password);
    store.get_snapshot().await
}

pub async fn sync_github_get(
    token: String,
    repo: String,
    path: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<EncryptedSnapshot, String> {
    let store =
        sync_core::GitHubStore::new(network_client(mode, socks_port)?, token, repo, path, None);
    Ok(store.get_snapshot().await?.0)
}

#[allow(clippy::too_many_arguments)]
pub async fn sync_github_put(
    token: String,
    repo: String,
    path: String,
    snapshot: EncryptedSnapshot,
    sha: Option<String>,
    message: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let store =
        sync_core::GitHubStore::new(network_client(mode, socks_port)?, token, repo, path, None);
    store
        .put_snapshot(&snapshot, sha.as_deref(), &message)
        .await
}

#[flutter_rust_bridge::frb(sync)]
pub fn backup_encrypt(password: String, plaintext: String) -> Result<String, String> {
    sync_core::encrypt_backup(&password, plaintext.as_bytes())
}

#[flutter_rust_bridge::frb(sync)]
pub fn backup_decrypt(password: String, envelope_json: String) -> Result<String, String> {
    let bytes = sync_core::decrypt_backup(&password, &envelope_json)?;
    String::from_utf8(bytes).map_err(|e| format!("backup is not UTF-8: {e}"))
}

fn lan_server_slot() -> &'static Mutex<Option<sync_core::LanServer>> {
    static SERVER: OnceLock<Mutex<Option<sync_core::LanServer>>> = OnceLock::new();
    SERVER.get_or_init(|| Mutex::new(None))
}

pub async fn lan_server_start(port: u16, initial: LanPlaybackState) -> Result<String, String> {
    {
        let mut slot = lan_server_slot().lock().unwrap_or_else(|e| e.into_inner());
        if let Some(old) = slot.take() {
            old.stop();
        }
    }
    let server = sync_core::LanServer::start(port, initial).await?;
    let addr = server.connect_addr().to_string();
    *lan_server_slot().lock().unwrap_or_else(|e| e.into_inner()) = Some(server);
    Ok(addr)
}

#[flutter_rust_bridge::frb(sync)]
pub fn lan_server_stop() -> bool {
    let mut slot = lan_server_slot().lock().unwrap_or_else(|e| e.into_inner());
    if let Some(server) = slot.take() {
        server.stop();
        true
    } else {
        false
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn lan_server_get_state() -> Option<LanPlaybackState> {
    let slot = lan_server_slot().lock().unwrap_or_else(|e| e.into_inner());
    slot.as_ref().map(|s| s.state())
}

#[flutter_rust_bridge::frb(sync)]
pub fn lan_server_set_state(state: LanPlaybackState) -> Result<(), String> {
    let slot = lan_server_slot().lock().unwrap_or_else(|e| e.into_inner());
    let server = slot
        .as_ref()
        .ok_or_else(|| "LAN server is not running".to_string())?;
    server.set_state(state);
    Ok(())
}

pub async fn lan_client_get_state(addr: String) -> Result<LanPlaybackState, String> {
    sync_core::lan_get_state(&addr).await
}

pub async fn lan_client_set_state(
    addr: String,
    state: LanPlaybackState,
) -> Result<LanPlaybackState, String> {
    sync_core::lan_set_state(&addr, &state).await
}

pub async fn lan_client_ping(addr: String) -> Result<ClockSync, String> {
    sync_core::lan_ping(&addr).await
}

/// Generates a LAN pairing payload JSON `{peerId, lanToken, certFingerprint?}`.
#[flutter_rust_bridge::frb(sync)]
pub fn lan_pairing_generate() -> Result<String, String> {
    sync_core::LanPairing::generate()?.to_json()
}

/// Parses and normalizes a pairing payload JSON.
#[flutter_rust_bridge::frb(sync)]
pub fn lan_pairing_parse(pairing_json: String) -> Result<String, String> {
    sync_core::LanPairing::from_json(&pairing_json)?
        .normalized()?
        .to_json()
}

/// Starts the internet-facing LAN/Handoff server with HMAC pairing auth and optional TLS.
/// Returns JSON `{addr, pairing}` (pairing includes the certificate fingerprint when TLS is on).
pub async fn lan_server_start_authenticated(
    port: u16,
    initial: LanPlaybackState,
    pairing_json: Option<String>,
    bind_lan: bool,
    use_tls: bool,
) -> Result<String, String> {
    {
        let mut slot = lan_server_slot().lock().unwrap_or_else(|e| e.into_inner());
        if let Some(old) = slot.take() {
            old.stop();
        }
    }
    let pairing = match pairing_json.filter(|s| !s.trim().is_empty()) {
        Some(json) => sync_core::LanPairing::from_json(&json)?,
        None => sync_core::LanPairing::generate()?,
    };
    let bind_ip: std::net::IpAddr = if bind_lan {
        std::net::Ipv4Addr::UNSPECIFIED.into()
    } else {
        std::net::Ipv4Addr::LOCALHOST.into()
    };
    let mut config =
        sync_core::LanServerConfig::with_pairing(bind_ip, port, pairing)?.with_mdns(bind_lan);
    if use_tls {
        let identity = sync_core::LanTlsIdentity::generate(&[])?;
        config = config.with_tls(identity);
    }
    let server = sync_core::LanServer::start_with_config(config, initial).await?;
    let addr = server.connect_addr().to_string();
    let pairing_json = server
        .pairing()
        .and_then(|p| p.to_json().ok())
        .unwrap_or_default();
    *lan_server_slot().lock().unwrap_or_else(|e| e.into_inner()) = Some(server);
    Ok(serde_json::json!({"addr": addr, "pairing": pairing_json}).to_string())
}

#[flutter_rust_bridge::frb(sync)]
pub fn lan_server_pairing() -> Option<String> {
    let slot = lan_server_slot().lock().unwrap_or_else(|e| e.into_inner());
    slot.as_ref()
        .and_then(|server| server.pairing())
        .and_then(|pairing| pairing.to_json().ok())
}

fn lan_client_for(pairing_json: &str) -> Result<sync_core::LanClient, String> {
    let pairing = sync_core::LanPairing::from_json(pairing_json)?;
    sync_core::LanClient::new(pairing)
}

pub async fn lan_client_get_state_auth(
    addr: String,
    pairing_json: String,
) -> Result<LanPlaybackState, String> {
    lan_client_for(&pairing_json)?.get_state(&addr).await
}

pub async fn lan_client_set_state_auth(
    addr: String,
    state: LanPlaybackState,
    pairing_json: String,
) -> Result<LanPlaybackState, String> {
    lan_client_for(&pairing_json)?
        .set_state(&addr, &state)
        .await
}

pub async fn lan_client_ping_auth(addr: String, pairing_json: String) -> Result<ClockSync, String> {
    lan_client_for(&pairing_json)?.ping(&addr).await
}

/// Serialized YTM diagnostics (client health, mirrors, cooldown counters) for Diagnostics UI.
#[flutter_rust_bridge::frb(sync)]
pub fn ytm_diagnostics_json() -> String {
    serde_json::to_string(&sources::ytm::ytm_diagnostics()).unwrap_or_else(|_| "{}".to_string())
}

/// Resets YTM client/mirror counters and cooldowns.
#[flutter_rust_bridge::frb(sync)]
pub fn reset_ytm_diagnostics() {
    sources::ytm::reset_ytm_diagnostics();
}

// ---- Updater / Endpoints hot reload --------------------------------------------------------

pub async fn updater_check(
    repo: String,
    manifest_url: Option<String>,
    current_version: String,
    platform: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<UpdateCheck, String> {
    let client = network_client(mode, socks_port)?;
    let cfg = current_config();
    let manifest = manifest_url
        .filter(|s| !s.trim().is_empty())
        .or_else(|| extra_str(&cfg, "updater", "manifest_url"));
    let mut manifest_error = String::new();
    if let Some(url) = manifest {
        match updater_core::check_from_manifest(&client, &url, &current_version, &platform).await {
            Ok(check) => return Ok(check),
            Err(err) => manifest_error = err,
        }
    }
    updater_core::check_github_release(&client, &repo, &current_version, &platform)
        .await
        .map_err(|e| {
            if manifest_error.is_empty() {
                e
            } else {
                format!("manifest: {manifest_error}; github: {e}")
            }
        })
}

pub async fn updater_download(
    url: String,
    expected_sha256: String,
    dest_path: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<UpdateDownload, String> {
    let client = network_client(mode, socks_port)?;
    updater_core::download_update(&client, &url, &expected_sha256, &dest_path).await
}

#[flutter_rust_bridge::frb(sync)]
pub fn updater_prepare_windows(
    zip_path: String,
    install_dir: String,
    script_path: String,
) -> Result<String, String> {
    updater_core::prepare_windows_update(&zip_path, &install_dir, &script_path)
}

#[flutter_rust_bridge::frb(sync)]
pub fn updater_launch_windows_script(script_path: String) -> Result<(), String> {
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        let script = Path::new(&script_path);
        if !script.is_file() {
            return Err(format!("update script not found: {script_path}"));
        }
        std::process::Command::new("powershell.exe")
            .args([
                "-NoProfile",
                "-ExecutionPolicy",
                "Bypass",
                "-File",
                &script_path,
            ])
            .creation_flags(CREATE_NO_WINDOW)
            .spawn()
            .map_err(|e| format!("cannot launch update script: {e}"))?;
        Ok(())
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = script_path;
        Err("Windows update script can only be launched on Windows".into())
    }
}

pub async fn updater_refresh_endpoints(
    url: Option<String>,
    dest_path: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<EndpointsUpdate, String> {
    let client = network_client(mode, socks_port)?;
    let cfg = current_config();
    let url = url
        .filter(|s| !s.trim().is_empty())
        .or_else(|| extra_str(&cfg, "updater", "endpoints_raw_url"))
        .ok_or_else(|| "updater.endpoints_raw_url is not configured".to_string())?;
    let update = updater_core::refresh_endpoints_override(&client, &url, &dest_path).await?;
    let raw = std::fs::read_to_string(&dest_path).map_err(|e| e.to_string())?;
    let parsed = EndpointsConfig::from_json(&raw).map_err(|e| e.to_string())?;
    *endpoints_lock().write().unwrap_or_else(|e| e.into_inner()) = parsed;
    Ok(update)
}

#[flutter_rust_bridge::frb(sync)]
pub fn endpoints_reload_file(path: String) -> Result<EndpointsUpdate, String> {
    let raw = std::fs::read_to_string(&path).map_err(|e| e.to_string())?;
    let parsed = EndpointsConfig::from_json(&raw).map_err(|e| e.to_string())?;
    let update = EndpointsUpdate {
        saved_path: path,
        schema_version: parsed.schema_version,
        updated_at: parsed.updated_at.clone(),
        bytes: raw.len(),
    };
    *endpoints_lock().write().unwrap_or_else(|e| e.into_inner()) = parsed;
    Ok(update)
}

#[flutter_rust_bridge::frb(sync)]
pub fn endpoints_current_json() -> String {
    serde_json::to_string_pretty(&current_config())
        .unwrap_or_else(|_| EMBEDDED_ENDPOINTS.to_string())
}

// ---- Sprint 5-7 follow-up tools: analysis / FFT / tags / QR / LAN discovery / AcoustID ------

#[flutter_rust_bridge::frb(sync)]
pub fn ffmpeg_available() -> bool {
    downloader_core::find_ffmpeg().is_some()
}

#[flutter_rust_bridge::frb(sync)]
pub fn ffmpeg_path() -> Option<String> {
    downloader_core::find_ffmpeg().map(|p| p.to_string_lossy().to_string())
}

/// Decodes audio to mono PCM (`WAV` natively, other formats via ffmpeg) and computes
/// BPM/Camelot/energy features for `track_features`.
pub fn analyze_track_file(path: String) -> Result<TrackFeatures, String> {
    let (samples, rate) = downloader_core::decode_audio_mono(Path::new(&path), Some(22_050 * 180))?;
    if samples.len() < 512 {
        return Err("audio is too short to analyze".into());
    }
    Ok(wave_core::analyze_samples(&samples, rate))
}

/// Small bounded LRU of decoded mono PCM for the visualizer (2–3 tracks). The mutex is only held
/// for lookups/inserts, never during decoding, so a track switch does not stall the UI or a
/// concurrent `spectrum_frame` call for the previous track.
struct SpectrumPcmEntry {
    path: String,
    modified_ms: Option<u128>,
    samples: Arc<Vec<f32>>,
    rate: u32,
}

struct SpectrumPcmCache {
    entries: Vec<SpectrumPcmEntry>,
    capacity: usize,
}

impl SpectrumPcmCache {
    const CAPACITY: usize = 3;

    fn new() -> Self {
        Self {
            entries: Vec::with_capacity(Self::CAPACITY),
            capacity: Self::CAPACITY,
        }
    }

    fn get(&mut self, path: &str, modified_ms: Option<u128>) -> Option<(Arc<Vec<f32>>, u32)> {
        let index = self
            .entries
            .iter()
            .position(|entry| entry.path == path && entry.modified_ms == modified_ms)?;
        let entry = self.entries.remove(index);
        let result = (entry.samples.clone(), entry.rate);
        self.entries.insert(0, entry);
        Some(result)
    }

    fn insert(&mut self, entry: SpectrumPcmEntry) {
        if let Some(index) = self.entries.iter().position(|item| item.path == entry.path) {
            self.entries.remove(index);
        }
        self.entries.insert(0, entry);
        self.entries.truncate(self.capacity);
    }

    fn clear(&mut self) {
        self.entries.clear();
    }
}

fn spectrum_cache() -> &'static Mutex<SpectrumPcmCache> {
    static CACHE: OnceLock<Mutex<SpectrumPcmCache>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(SpectrumPcmCache::new()))
}

/// Clears the visualizer PCM cache (called on memory pressure from the UI layer).
#[flutter_rust_bridge::frb(sync)]
pub fn spectrum_clear_cache() {
    let mut cache = spectrum_cache().lock().unwrap_or_else(|e| e.into_inner());
    cache.clear();
}

fn file_modified_ms(path: &Path) -> Option<u128> {
    std::fs::metadata(path)
        .ok()
        .and_then(|meta| meta.modified().ok())
        .and_then(|time| time.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|duration| duration.as_millis())
}

/// Decodes audio (cached in a 3-track LRU per path) and returns a normalized log-band spectrum at
/// `position_ms`. Decoding happens outside the cache lock; samples are capped to 180 seconds.
pub fn spectrum_frame(
    path: String,
    position_ms: u64,
    window_ms: u32,
    bands: u32,
) -> Result<Vec<f32>, String> {
    if !Path::new(&path).is_file() {
        return Err(format!("audio file not found: {path}"));
    }
    let modified_ms = file_modified_ms(Path::new(&path));
    let cached = {
        let mut cache = spectrum_cache().lock().unwrap_or_else(|e| e.into_inner());
        cache.get(&path, modified_ms)
    };
    let (samples, rate) = match cached {
        Some(hit) => hit,
        None => {
            let (decoded, rate) =
                downloader_core::decode_audio_mono(Path::new(&path), Some(22_050 * 180))?;
            let samples = Arc::new(decoded);
            let mut cache = spectrum_cache().lock().unwrap_or_else(|e| e.into_inner());
            cache.insert(SpectrumPcmEntry {
                path: path.clone(),
                modified_ms,
                samples: samples.clone(),
                rate,
            });
            (samples, rate)
        }
    };
    let rate = rate.max(1);
    let window = ((window_ms.clamp(10, 5000) as u64) * rate as u64 / 1000).max(64) as usize;
    let start_ms = position_ms.min(3_600_000);
    let start = ((start_ms.saturating_mul(rate as u64) / 1000) as usize).min(samples.len());
    let end = (start + window).min(samples.len());
    let mut slice = if start < end {
        samples[start..end].to_vec()
    } else {
        vec![0.0; window.min(2048)]
    };
    if slice.len() < window {
        slice.resize(window.min(4096), 0.0);
    }
    Ok(dsp_core::spectrum_bands(
        &slice,
        rate,
        bands.max(1) as usize,
    ))
}

pub fn tags_read_json(path: String) -> Result<String, String> {
    downloader_core::read_track_tags_json(Path::new(&path))
}

pub fn tags_write_json(
    path: String,
    tags_json: String,
    cover_path: Option<String>,
) -> Result<String, String> {
    let cover = cover_path
        .filter(|p| !p.trim().is_empty())
        .map(PathBuf::from);
    downloader_core::edit_track_tags_json(Path::new(&path), &tags_json, cover.as_deref())
}

/// Encodes text into a QR matrix JSON `{"size": N, "modules": [0|1, ...]}` (row-major).
#[flutter_rust_bridge::frb(sync)]
pub fn qr_encode_json(text: String) -> Result<String, String> {
    if text.trim().is_empty() {
        return Err("QR payload is empty".into());
    }
    let code =
        qrcode::QrCode::new(text.as_bytes()).map_err(|e| format!("QR encode failed: {e}"))?;
    let size = code.width();
    let modules: Vec<u8> = code
        .to_colors()
        .into_iter()
        .map(|c| {
            if matches!(c, qrcode::Color::Dark) {
                1
            } else {
                0
            }
        })
        .collect();
    Ok(serde_json::json!({"size": size, "modules": modules}).to_string())
}

/// Decodes a QR code from a raw 8-bit grayscale image (`width * height` bytes).
#[flutter_rust_bridge::frb(sync)]
pub fn qr_decode_gray(gray: Vec<u8>, width: u32, height: u32) -> Result<String, String> {
    let (w, h) = (width as usize, height as usize);
    if w == 0 || h == 0 || gray.len() < w * h {
        return Err("invalid grayscale image buffer".into());
    }
    let mut image = rqrr::PreparedImage::prepare_from_greyscale(w, h, |x, y| gray[y * w + x]);
    let grids = image.detect_grids();
    for grid in grids {
        if let Ok((_meta, content)) = grid.decode() {
            return Ok(content);
        }
    }
    Err("QR code not found in image".into())
}

/// Discovers LAN peers (UDP discovery protocol of the LAN/Handoff server).
pub async fn lan_discover_hosts(timeout_ms: u64, port: u16) -> Vec<String> {
    sync_core::lan_discover_with_loopback(timeout_ms, port).await
}

/// Computes the built-in Chromaprint fingerprint (no `fpcalc` binary) and returns
/// `{"fingerprint":"...","duration":N}`. Kept under the historical command name for API
/// compatibility.
pub fn radio_fpcalc_json(path: String) -> Result<String, String> {
    if !Path::new(&path).is_file() {
        return Err(format!("recording not found: {path}"));
    }
    radio_engine::fingerprint_file_json(Path::new(&path))
}

/// Computes the built-in Chromaprint fingerprint from mono 16-bit little-endian PCM captured
/// from the microphone (no `fpcalc` binary) and returns `{"fingerprint":"...","duration_s":N}`.
/// Rejects empty/odd-length buffers, unsupported sample rates and buffers over 60 seconds.
#[flutter_rust_bridge::frb]
pub async fn mic_fingerprint_pcm_json(
    pcm_le_bytes: Vec<u8>,
    sample_rate: u32,
) -> Result<String, String> {
    if pcm_le_bytes.is_empty() {
        return Err("микрофон: пустая запись".to_string());
    }
    if pcm_le_bytes.len() % 2 != 0 {
        return Err("микрофон: некорректный PCM-буфер (нечётная длина)".to_string());
    }
    if !(8_000..=192_000).contains(&sample_rate) {
        return Err(format!(
            "микрофон: неподдерживаемая частота дискретизации {sample_rate}"
        ));
    }
    let samples: Vec<i16> = pcm_le_bytes
        .chunks_exact(2)
        .map(|chunk| i16::from_le_bytes([chunk[0], chunk[1]]))
        .collect();
    let seconds = samples.len() as f64 / f64::from(sample_rate);
    if seconds < 1.0 {
        return Err("микрофон: запись слишком короткая (нужно не менее 1 секунды)".to_string());
    }
    if seconds > 60.5 {
        return Err("микрофон: запись слишком длинная (максимум 60 секунд)".to_string());
    }
    let fingerprint = radio_engine::fingerprint_pcm_i16(&samples, sample_rate)?;
    Ok(serde_json::json!({
        "fingerprint": fingerprint,
        "duration_s": seconds.round().max(1.0) as u32,
    })
    .to_string())
}

/// Looks up a Chromaprint fingerprint on AcoustID. Requires a real AcoustID application API key;
/// an optional personal user key is sent as `user=<key>` (error 21 mapped to a clear message).
pub async fn acoustid_lookup_json(
    fingerprint: String,
    duration_s: u32,
    client_key: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    acoustid_lookup_json_with_user_key(
        fingerprint,
        duration_s,
        client_key,
        String::new(),
        mode,
        socks_port,
    )
    .await
}

// ---- Sandboxed JS plugins -----------------------------------------------------------------

static PLUGIN_MANAGER: OnceLock<Mutex<Option<Arc<plugins::PluginManager>>>> = OnceLock::new();

fn plugin_slot() -> &'static Mutex<Option<Arc<plugins::PluginManager>>> {
    PLUGIN_MANAGER.get_or_init(|| Mutex::new(None))
}

fn plugin_manager() -> Result<Arc<plugins::PluginManager>, String> {
    let slot = plugin_slot().lock().unwrap_or_else(|e| e.into_inner());
    slot.clone()
        .ok_or_else(|| "plugins are not configured (call plugins_configure first)".to_string())
}

/// Configures the plugin manager rooted at `data_dir` with trusted ed25519 publisher keys
/// (`[{"id":"publisher","public_key_hex":"..."}]`) and host networking for `omni.fetch`.
#[flutter_rust_bridge::frb(sync)]
pub fn plugins_configure(
    data_dir: String,
    trusted_keys_json: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<(), String> {
    let raw: Value = serde_json::from_str(trusted_keys_json.trim())
        .map_err(|e| format!("invalid trusted keys JSON: {e}"))?;
    let items = raw
        .as_array()
        .ok_or_else(|| "trusted keys must be a JSON array".to_string())?;
    let mut keys = Vec::new();
    for item in items {
        let id = item
            .get("id")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|id| !id.is_empty())
            .ok_or_else(|| "trusted key entry requires non-empty `id`".to_string())?;
        let public_key_hex = item
            .get("public_key_hex")
            .or_else(|| item.get("public_key"))
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|key| !key.is_empty())
            .ok_or_else(|| format!("trusted key `{id}` requires `public_key_hex`"))?;
        let key = plugins::TrustedKey::new(id, public_key_hex);
        key.verifying_key()
            .map_err(|e| format!("trusted key `{id}`: {e}"))?;
        keys.push(key);
    }
    let network = network_client(mode, socks_port)?;
    let manager = Arc::new(plugins::PluginManager::with_network_and_proxy(
        PathBuf::from(data_dir),
        keys,
        network,
        socks_port,
    ));
    *plugin_slot().lock().unwrap_or_else(|e| e.into_inner()) = Some(manager);
    Ok(())
}

/// Lists installed plugins (JSON array of `InstalledPlugin`).
#[flutter_rust_bridge::frb(sync)]
pub fn plugins_list() -> Result<String, String> {
    let manager = plugin_manager()?;
    let list = manager.list().map_err(|e| e.to_string())?;
    serde_json::to_string(&list).map_err(|e| e.to_string())
}

/// Installs a signed plugin directory (manifest signature is verified against trusted keys).
#[flutter_rust_bridge::frb(sync)]
pub fn plugins_install_dir(path: String) -> Result<String, String> {
    let manager = plugin_manager()?;
    let installed = manager
        .install_from_dir(Path::new(&path), None)
        .map_err(|e| e.to_string())?;
    serde_json::to_string(&installed).map_err(|e| e.to_string())
}

/// Installs or updates a plugin from a signed repository index (SHA-256 + ed25519 verified).
pub async fn plugins_install_repository(
    index_url: String,
    plugin_id: String,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let manager = plugin_manager()?;
    let network = network_client(mode, socks_port)?;
    manager.set_network_and_proxy(network.clone(), socks_port);
    let installed = manager
        .install_from_repository(index_url.trim(), plugin_id.trim(), &network)
        .await
        .map_err(|e| e.to_string())?;
    serde_json::to_string(&installed).map_err(|e| e.to_string())
}

/// Enables or disables an installed plugin and returns the updated `InstalledPlugin` JSON.
#[flutter_rust_bridge::frb(sync)]
pub fn plugins_set_enabled(id: String, enabled: bool) -> Result<String, String> {
    let manager = plugin_manager()?;
    let installed = manager
        .set_enabled(id.trim(), enabled)
        .map_err(|e| e.to_string())?;
    serde_json::to_string(&installed).map_err(|e| e.to_string())
}

/// Removes an installed plugin.
#[flutter_rust_bridge::frb(sync)]
pub fn plugins_remove(id: String) -> Result<(), String> {
    plugin_manager()?
        .remove(id.trim())
        .map_err(|e| e.to_string())
}

/// Executes a plugin operation (`source.search`, `source.resolve`, `lyrics.fetch`,
/// `chart.fetch`, `import.parse`) in the sandboxed runtime and returns validated JSON.
pub async fn plugins_call(
    id: String,
    operation: String,
    args_json: String,
) -> Result<String, String> {
    let manager = plugin_manager()?;
    tokio::task::spawn_blocking(move || {
        manager.call_operation(id.trim(), operation.trim(), &args_json)
    })
    .await
    .map_err(|e| format!("plugin task failed: {e}"))?
}

// ---- Cast / DLNA -------------------------------------------------------------------------

static CAST_MEDIA_SERVER: OnceLock<Mutex<Option<cast::LocalMediaServer>>> = OnceLock::new();

fn cast_media_slot() -> &'static Mutex<Option<cast::LocalMediaServer>> {
    CAST_MEDIA_SERVER.get_or_init(|| Mutex::new(None))
}

fn cast_http_client() -> Result<reqwest::Client, String> {
    // DIAL / DLNA devices live on the local LAN; `.no_proxy()` keeps this traffic off any
    // system/VPN proxy (split-routing proxy is for internet sources only).
    reqwest::Client::builder()
        .no_proxy()
        .timeout(std::time::Duration::from_secs(12))
        .connect_timeout(std::time::Duration::from_secs(5))
        .build()
        .map_err(|e| format!("cast HTTP client: {e}"))
}

/// Validates that a DIAL device location is an absolute `http(s)` URL with a non-empty host.
fn validate_dial_location(location_url: &str) -> Result<String, String> {
    let trimmed = location_url.trim();
    if trimmed.is_empty() {
        return Err("DIAL location URL is empty".into());
    }
    cast::dial_apps_url(trimmed)
        .map(|_| trimmed.to_string())
        .map_err(|e| format!("invalid DIAL location URL '{trimmed}': {e}"))
}

/// Discovers DLNA MediaRenderer / DIAL devices on the local network via SSDP (JSON array).
pub async fn cast_discover(timeout_ms: u64) -> String {
    let timeout = std::time::Duration::from_millis(timeout_ms.clamp(200, 10_000));
    let devices = cast::discover_devices(timeout).await;
    serde_json::to_string(&devices).unwrap_or_else(|_| "[]".to_string())
}

/// Fetches and parses a UPnP device description XML (`friendlyName`, services, control URLs).
pub async fn cast_device_info(location_url: String) -> Result<String, String> {
    let client = cast_http_client()?;
    let description = cast::fetch_device_description(&client, location_url.trim())
        .await
        .map_err(|e| e.to_string())?;
    serde_json::to_string(&description).map_err(|e| e.to_string())
}

/// Fetches the DIAL application list of a device from its SSDP `LOCATION` URL.
/// Returns a JSON array of application names (for example `["YouTube","Netflix"]`).
pub async fn cast_dial_apps(location_url: String) -> Result<String, String> {
    let location = validate_dial_location(&location_url)?;
    let client = cast_http_client()?;
    let apps = cast::fetch_dial_apps(&client, &location)
        .await
        .map_err(|e| e.to_string())?;
    let names: Vec<String> = apps.into_iter().map(|app| app.name).collect();
    serde_json::to_string(&names).map_err(|e| e.to_string())
}

/// Launches a DIAL application on a device (`POST <origin>/apps/<app>`).
/// `app` must be 1..=64 ASCII letters, digits, `-`, `_` or `.`; `payload` is optional.
/// Returns JSON `{"ok":true}` on a 2xx response.
pub async fn cast_dial_launch(
    location_url: String,
    app: String,
    payload: Option<String>,
) -> Result<String, String> {
    let name = app.trim();
    if name.is_empty()
        || name.len() > cast::DIAL_APP_NAME_MAX_LEN
        || !name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.'))
    {
        return Err(format!(
            "invalid DIAL app name '{app}': expected 1..={} ASCII letters, digits, '-', '_' or '.'",
            cast::DIAL_APP_NAME_MAX_LEN
        ));
    }
    let location = validate_dial_location(&location_url)?;
    let client = cast_http_client()?;
    let body = payload
        .as_deref()
        .map(str::trim)
        .filter(|text| !text.is_empty());
    cast::dial_launch(&client, &location, name, body)
        .await
        .map_err(|e| e.to_string())?;
    Ok("{\"ok\":true}".into())
}

/// Starts the local LAN media server used to feed audio to DLNA renderers. Returns JSON
/// `{port, token, base_url}`.
pub async fn cast_media_server_start(port: u16) -> Result<String, String> {
    let old = {
        let mut slot = cast_media_slot().lock().unwrap_or_else(|e| e.into_inner());
        slot.take()
    };
    if let Some(old) = old {
        let _ = old.stop().await;
    }
    let server = cast::LocalMediaServer::new(port)
        .start()
        .await
        .map_err(|e| e.to_string())?;
    let info = serde_json::json!({
        "port": server.port(),
        "token": server.token(),
        "base_url": server.base_url(),
    });
    *cast_media_slot().lock().unwrap_or_else(|e| e.into_inner()) = Some(server);
    Ok(info.to_string())
}

/// Registers a local file on the cast media server and returns its LAN URL.
pub async fn cast_media_server_add_file(name: String, path: String) -> Result<String, String> {
    let path_buf = PathBuf::from(&path);
    if !path_buf.is_file() {
        return Err(format!("cast file not found: {path}"));
    }
    let slot = cast_media_slot().lock().unwrap_or_else(|e| e.into_inner());
    let server = slot
        .as_ref()
        .ok_or_else(|| "cast media server is not running".to_string())?;
    server
        .add_file(&name, &path_buf)
        .map_err(|e| e.to_string())?;
    Ok(server.base_url_for(&name))
}

/// Registers a remote http(s) stream URL on the cast media server (proxied with Range) and
/// returns its LAN URL.
pub async fn cast_media_server_add_proxy(name: String, url: String) -> Result<String, String> {
    let slot = cast_media_slot().lock().unwrap_or_else(|e| e.into_inner());
    let server = slot
        .as_ref()
        .ok_or_else(|| "cast media server is not running".to_string())?;
    server
        .add_proxy(&name, url.trim())
        .map_err(|e| e.to_string())?;
    Ok(server.base_url_for(&name))
}

pub async fn cast_media_server_stop() -> bool {
    let server = {
        let mut slot = cast_media_slot().lock().unwrap_or_else(|e| e.into_inner());
        slot.take()
    };
    match server {
        Some(server) => {
            let _ = server.stop().await;
            true
        }
        None => false,
    }
}

/// Calls a DLNA AVTransport action on a renderer described by `location_url`.
/// `action`: `transport_info`, `play`, `pause`, `stop`, `seek` (`seconds`), `volume` (`set`),
/// `set_uri` (`uri`, optional `metadata`). Returns JSON result (`ok` or `TransportInfo`).
pub async fn cast_control(
    location_url: String,
    action: String,
    args_json: String,
) -> Result<String, String> {
    let args: Value = if args_json.trim().is_empty() {
        Value::Null
    } else {
        serde_json::from_str(&args_json).map_err(|e| format!("invalid cast args JSON: {e}"))?
    };
    let client = cast_http_client()?;
    let renderer = cast::DlnaRenderer::connect(location_url.trim(), client)
        .await
        .map_err(|e| e.to_string())?;
    match action.trim().to_ascii_lowercase().as_str() {
        "transport_info" | "transportinfo" | "status" => {
            let info = renderer
                .get_transport_info()
                .await
                .map_err(|e| e.to_string())?;
            serde_json::to_string(&info).map_err(|e| e.to_string())
        }
        "play" => {
            let speed = args.get("speed").and_then(Value::as_str).unwrap_or("1");
            renderer.play(speed).await.map_err(|e| e.to_string())?;
            Ok("{\"ok\":true}".into())
        }
        "pause" => {
            renderer.pause().await.map_err(|e| e.to_string())?;
            Ok("{\"ok\":true}".into())
        }
        "stop" => {
            renderer.stop().await.map_err(|e| e.to_string())?;
            Ok("{\"ok\":true}".into())
        }
        "seek" => {
            let seconds = args
                .get("seconds")
                .and_then(Value::as_u64)
                .ok_or_else(|| "cast seek requires numeric `seconds`".to_string())?;
            renderer
                .seek_abs_time(seconds)
                .await
                .map_err(|e| e.to_string())?;
            Ok("{\"ok\":true}".into())
        }
        "volume" => {
            let info = renderer.get_transport_info().await.ok();
            let _ = info;
            if let Some(volume) = args.get("set").and_then(Value::as_u64) {
                renderer
                    .set_volume(volume as u8)
                    .await
                    .map_err(|e| e.to_string())?;
                Ok("{\"ok\":true}".into())
            } else {
                let volume = renderer.get_volume().await.map_err(|e| e.to_string())?;
                Ok(serde_json::json!({"volume": volume}).to_string())
            }
        }
        "set_uri" | "seturi" => {
            let uri = args
                .get("uri")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|uri| !uri.is_empty())
                .ok_or_else(|| "cast set_uri requires `uri`".to_string())?;
            let metadata = args.get("metadata").and_then(Value::as_str);
            renderer
                .set_av_transport_uri(uri, metadata)
                .await
                .map_err(|e| e.to_string())?;
            Ok("{\"ok\":true}".into())
        }
        other => Err(format!("unsupported cast action: {other}")),
    }
}

// ---- Discord Rich Presence (opt-in) ------------------------------------------------------

static DISCORD_CLIENT: OnceLock<tokio::sync::Mutex<Option<Arc<discord_rpc::DiscordRpcClient>>>> =
    OnceLock::new();

fn discord_slot() -> &'static tokio::sync::Mutex<Option<Arc<discord_rpc::DiscordRpcClient>>> {
    DISCORD_CLIENT.get_or_init(|| tokio::sync::Mutex::new(None))
}

/// True when a local Discord IPC endpoint is currently reachable.
#[flutter_rust_bridge::frb(sync)]
pub fn discord_available() -> bool {
    discord_rpc::probe_discord_ipc()
}

/// Opt-in enable/disable for Discord Rich Presence. Creates the IPC client for `client_id`
/// (Application ID) and connects/disconnects the background worker.
pub async fn discord_configure(client_id: String, enabled: bool) -> Result<(), String> {
    let id = client_id.trim().to_string();
    if id.is_empty() {
        return Err("Discord application id is empty".into());
    }
    let mut slot = discord_slot().lock().await;
    if let Some(existing) = slot.as_ref() {
        existing.set_enabled(enabled).await;
        return Ok(());
    }
    if !enabled {
        return Ok(());
    }
    let client = Arc::new(discord_rpc::DiscordRpcClient::new(id));
    client.set_enabled(true).await;
    *slot = Some(client);
    Ok(())
}

/// Updates the Rich Presence from current playback metadata (title/artist/album/position) and
/// `art_url` (https only). No-op when Discord RPC is not configured.
pub async fn discord_update_playback(
    title: String,
    artist: String,
    album: String,
    position_ms: u64,
    duration_ms: u64,
    art_url: Option<String>,
    paused: bool,
) -> Result<(), String> {
    let slot = discord_slot().lock().await;
    let Some(client) = slot.as_ref() else {
        return Ok(());
    };
    let activity = discord_rpc::activity_from_playback(
        &title,
        &artist,
        &album,
        position_ms,
        duration_ms,
        art_url.as_deref(),
        paused,
    );
    client.update_activity(Some(activity)).await;
    Ok(())
}

/// Clears the activity while keeping the connection state (e.g. when playback stops).
pub async fn discord_clear_activity() -> Result<(), String> {
    let slot = discord_slot().lock().await;
    if let Some(client) = slot.as_ref() {
        client.update_activity(None).await;
    }
    Ok(())
}

/// Disables Discord RPC and shuts the background worker down.
pub async fn discord_shutdown() -> Result<(), String> {
    let client = {
        let mut slot = discord_slot().lock().await;
        slot.take()
    };
    if let Some(client) = client {
        client.set_enabled(false).await;
        client.shutdown().await;
    }
    Ok(())
}

// ---- MPD output server -------------------------------------------------------------------

struct CoreMpdBackend {
    state: Mutex<mpd::MpdState>,
    commands: Mutex<Vec<Value>>,
}

impl CoreMpdBackend {
    fn new(initial: mpd::MpdState) -> Self {
        Self {
            state: Mutex::new(initial),
            commands: Mutex::new(Vec::new()),
        }
    }

    fn with_state<R>(&self, f: impl FnOnce(&mut mpd::MpdState) -> R) -> R {
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        f(&mut state)
    }

    fn push(&self, value: Value) {
        let mut queue = self.commands.lock().unwrap_or_else(|e| e.into_inner());
        if queue.len() < 512 {
            queue.push(value);
        }
    }

    fn snapshot(&self) -> mpd::MpdState {
        self.state.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }

    fn track_index_by_id(state: &mpd::MpdState, id: u64) -> Option<usize> {
        state.queue.iter().position(|track| track.id == id)
    }
}

#[async_trait::async_trait]
impl mpd::MpdBackend for CoreMpdBackend {
    async fn state(&self) -> mpd::MpdState {
        self.snapshot()
    }

    async fn play_index(&self, index: Option<usize>) -> mpd::MpdResult<()> {
        self.with_state(|state| -> mpd::MpdResult<()> {
            if let Some(requested) = index {
                if requested >= state.queue.len() {
                    return Err(mpd::MpdError::NoSuchSong(format!("{requested}")));
                }
            }
            let target = match index {
                Some(index) => Some(index),
                None => state.current_index.or(if state.queue.is_empty() {
                    None
                } else {
                    Some(0)
                }),
            };
            state.current_index = target;
            state.state = if target.is_some() {
                mpd::PlaybackState::Play
            } else {
                mpd::PlaybackState::Stop
            };
            if target.is_some() {
                state.elapsed_s = 0.0;
            }
            Ok(())
        })?;
        self.push(serde_json::json!({"cmd": "play", "index": index}));
        Ok(())
    }

    async fn play_id(&self, id: u64) -> mpd::MpdResult<()> {
        let index = self
            .with_state(|state| Self::track_index_by_id(state, id))
            .ok_or_else(|| mpd::MpdError::NoSuchSong(format!("id {id}")))?;
        self.play_index(Some(index)).await?;
        self.push(serde_json::json!({"cmd": "play_id", "id": id}));
        Ok(())
    }

    async fn pause(&self, pause: Option<bool>) -> mpd::MpdResult<()> {
        self.with_state(|state| {
            let should_pause = pause.unwrap_or(matches!(state.state, mpd::PlaybackState::Play));
            state.state = if should_pause {
                mpd::PlaybackState::Pause
            } else {
                mpd::PlaybackState::Play
            };
        });
        self.push(serde_json::json!({"cmd": "pause", "value": pause}));
        Ok(())
    }

    async fn stop(&self) -> mpd::MpdResult<()> {
        self.with_state(|state| {
            state.state = mpd::PlaybackState::Stop;
            state.elapsed_s = 0.0;
        });
        self.push(serde_json::json!({"cmd": "stop"}));
        Ok(())
    }

    async fn next(&self) -> mpd::MpdResult<()> {
        self.push(serde_json::json!({"cmd": "next"}));
        Ok(())
    }

    async fn previous(&self) -> mpd::MpdResult<()> {
        self.push(serde_json::json!({"cmd": "previous"}));
        Ok(())
    }

    async fn seek(&self, index: usize, seconds: f64) -> mpd::MpdResult<()> {
        self.with_state(|state| {
            if index >= state.queue.len() {
                return Err(mpd::MpdError::NoSuchSong(format!("{index}")));
            }
            state.current_index = Some(index);
            state.elapsed_s = seconds.max(0.0);
            if matches!(state.state, mpd::PlaybackState::Stop) {
                state.state = mpd::PlaybackState::Play;
            }
            Ok(())
        })?;
        self.push(serde_json::json!({"cmd": "seek", "index": index, "seconds": seconds}));
        Ok(())
    }

    async fn seek_id(&self, id: u64, seconds: f64) -> mpd::MpdResult<()> {
        let index = self
            .with_state(|state| Self::track_index_by_id(state, id))
            .ok_or_else(|| mpd::MpdError::NoSuchSong(format!("id {id}")))?;
        self.seek(index, seconds).await
    }

    async fn set_volume(&self, volume: u8) -> mpd::MpdResult<()> {
        let volume = volume.min(100);
        self.with_state(|state| state.volume = volume);
        self.push(serde_json::json!({"cmd": "volume", "value": volume}));
        Ok(())
    }

    async fn set_flags(
        &self,
        repeat: bool,
        random: bool,
        single: bool,
        consume: bool,
    ) -> mpd::MpdResult<()> {
        self.with_state(|state| {
            state.repeat = repeat;
            state.random = random;
            state.single = single;
            state.consume = consume;
        });
        self.push(serde_json::json!({
            "cmd": "flags",
            "repeat": repeat,
            "random": random,
            "single": single,
            "consume": consume
        }));
        Ok(())
    }

    async fn shuffle(&self) -> mpd::MpdResult<()> {
        self.push(serde_json::json!({"cmd": "shuffle"}));
        Ok(())
    }

    async fn remove(&self, pos: usize) -> mpd::MpdResult<()> {
        self.with_state(|state| {
            if pos < state.queue.len() {
                state.queue.remove(pos);
                if let Some(current) = state.current_index {
                    if current == pos {
                        state.current_index = if state.queue.is_empty() {
                            None
                        } else {
                            Some(current.min(state.queue.len() - 1))
                        };
                    } else if current > pos {
                        state.current_index = Some(current - 1);
                    }
                }
            }
        });
        self.push(serde_json::json!({"cmd": "delete", "index": pos}));
        Ok(())
    }

    async fn remove_id(&self, id: u64) -> mpd::MpdResult<()> {
        let index = self
            .with_state(|state| Self::track_index_by_id(state, id))
            .ok_or_else(|| mpd::MpdError::NoSuchSong(format!("id {id}")))?;
        self.remove(index).await?;
        self.push(serde_json::json!({"cmd": "delete_id", "id": id}));
        Ok(())
    }

    async fn move_pos(&self, from: usize, to: usize) -> mpd::MpdResult<()> {
        self.with_state(|state| {
            if from < state.queue.len() {
                let item = state.queue.remove(from);
                let dest = to.min(state.queue.len());
                state.queue.insert(dest, item);
            }
        });
        self.push(serde_json::json!({"cmd": "move", "from": from, "to": to}));
        Ok(())
    }

    async fn swap(&self, a: usize, b: usize) -> mpd::MpdResult<()> {
        self.with_state(|state| {
            if a < state.queue.len() && b < state.queue.len() {
                state.queue.swap(a, b);
            }
        });
        self.push(serde_json::json!({"cmd": "swap", "a": a, "b": b}));
        Ok(())
    }

    async fn add(&self, uri: &str) -> mpd::MpdResult<Option<mpd::MpdTrack>> {
        self.push(serde_json::json!({"cmd": "add", "uri": uri}));
        Ok(None)
    }

    async fn clear(&self) -> mpd::MpdResult<()> {
        self.with_state(|state| {
            state.queue.clear();
            state.current_index = None;
            state.state = mpd::PlaybackState::Stop;
            state.elapsed_s = 0.0;
        });
        self.push(serde_json::json!({"cmd": "clear"}));
        Ok(())
    }

    async fn scan(&self) -> mpd::MpdResult<()> {
        self.push(serde_json::json!({"cmd": "update"}));
        Ok(())
    }
}

struct MpdRuntime {
    server: Arc<mpd::MpdServer>,
    backend: Arc<CoreMpdBackend>,
    task: tokio::task::JoinHandle<()>,
    port: u16,
}

static MPD_RUNTIME: OnceLock<Mutex<Option<MpdRuntime>>> = OnceLock::new();

fn mpd_slot() -> &'static Mutex<Option<MpdRuntime>> {
    MPD_RUNTIME.get_or_init(|| Mutex::new(None))
}

/// Starts the MPD server on loopback (`127.0.0.1:<port>`, port 0 = random). Returns JSON
/// `{port}` with the bound port.
pub async fn mpd_start(port: u16) -> Result<String, String> {
    mpd_stop();
    let backend = Arc::new(CoreMpdBackend::new(mpd::MpdState::default()));
    let server = Arc::new(
        mpd::MpdServer::bind("127.0.0.1", port, backend.clone())
            .await
            .map_err(|e| e.to_string())?,
    );
    let actual_port = server.local_addr().port();
    let run = Arc::clone(&server);
    let task = tokio::spawn(async move {
        let _ = run.run().await;
    });
    *mpd_slot().lock().unwrap_or_else(|e| e.into_inner()) = Some(MpdRuntime {
        server,
        backend,
        task,
        port: actual_port,
    });
    Ok(serde_json::json!({ "port": actual_port }).to_string())
}

/// Stops the MPD server (if running) and returns true when a server was stopped.
#[flutter_rust_bridge::frb(sync)]
pub fn mpd_stop() -> bool {
    let runtime = {
        let mut slot = mpd_slot().lock().unwrap_or_else(|e| e.into_inner());
        slot.take()
    };
    match runtime {
        Some(runtime) => {
            runtime.server.stop();
            runtime.task.abort();
            true
        }
        None => false,
    }
}

/// Returns JSON `{running, port}` for the MPD diagnostics/settings UI.
#[flutter_rust_bridge::frb(sync)]
pub fn mpd_status_json() -> String {
    let slot = mpd_slot().lock().unwrap_or_else(|e| e.into_inner());
    match slot.as_ref() {
        Some(runtime) => serde_json::json!({"running": true, "port": runtime.port}).to_string(),
        None => serde_json::json!({"running": false, "port": 0}).to_string(),
    }
}

/// Updates the state exposed to MPD clients (`MpdState` JSON). Errors on invalid JSON.
pub async fn mpd_update_state(state_json: String) -> Result<(), String> {
    let parsed: mpd::MpdState =
        serde_json::from_str(&state_json).map_err(|e| format!("invalid MPD state JSON: {e}"))?;
    let runtime = {
        let slot = mpd_slot().lock().unwrap_or_else(|e| e.into_inner());
        slot.as_ref()
            .map(|runtime| (runtime.server.clone(), runtime.backend.clone()))
    };
    let Some((server, backend)) = runtime else {
        return Ok(());
    };
    {
        let mut state = backend.state.lock().unwrap_or_else(|e| e.into_inner());
        *state = parsed;
    }
    server.notifier().notify(mpd::IdleSubsystem::Player);
    server.notifier().notify(mpd::IdleSubsystem::Playlist);
    server.notifier().notify(mpd::IdleSubsystem::Options);
    server.notifier().notify(mpd::IdleSubsystem::Mixer);
    Ok(())
}

/// Drains commands issued by MPD clients (JSON array) for the Flutter player controller.
#[flutter_rust_bridge::frb(sync)]
pub fn mpd_poll_commands() -> String {
    let slot = mpd_slot().lock().unwrap_or_else(|e| e.into_inner());
    let Some(runtime) = slot.as_ref() else {
        return "[]".to_string();
    };
    let drained: Vec<Value> = {
        let mut queue = runtime
            .backend
            .commands
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        std::mem::take(&mut *queue)
    };
    serde_json::to_string(&drained).unwrap_or_else(|_| "[]".to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn embedded_endpoints_and_route_classification_work() {
        let d = classify_route("https://music.youtube.com/watch?v=x".into(), VpnMode::Auto);
        assert_eq!(d.route_class, RouteClass::EuProxy);
        assert!(d.via_proxy);
        let rf = classify_route("https://vk.com/audio".into(), VpnMode::Auto);
        assert_eq!(rf.route_class, RouteClass::RfDirect);
        assert!(!rf.via_proxy);
    }

    #[test]
    fn stream_prefix_guard_rejects_bot_check_pages() {
        assert!(looks_like_playable_prefix(&[0x1A, 0x45, 0xDF, 0xA3]));
        assert!(looks_like_playable_prefix(b"ID3\x04\x00\x00"));
        assert!(looks_like_playable_prefix(b"  OggS\x00\x02"));
        assert!(!looks_like_playable_prefix(b"  <!DOCTYPE html>"));
        assert!(!looks_like_playable_prefix(b"{\"error\":\"blocked\"}"));
        assert!(!looks_like_playable_prefix(b"[{\"status\":403}]"));
        assert!(!looks_like_playable_prefix(b"   "));
        assert!(!looks_like_playable_prefix(b""));
    }

    #[test]
    fn crash_log_listing_and_path_traversal_guard() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("crash-2-rust.log"), "two").unwrap();
        std::fs::write(dir.path().join("crash-1-flutter.log"), "one").unwrap();
        std::fs::write(dir.path().join("notes.txt"), "ignore").unwrap();
        let dir_str = dir.path().to_string_lossy().to_string();
        let files = list_crash_logs(dir_str.clone());
        assert_eq!(files, vec!["crash-2-rust.log", "crash-1-flutter.log"]);
        assert_eq!(
            read_crash_log(dir_str.clone(), files[0].clone()).unwrap(),
            "two"
        );
        assert!(read_crash_log(dir_str, "../secret".into()).is_err());
    }

    #[test]
    fn vpn_validation_bridge_rejects_tun() {
        let tun = r#"{"inbounds":[{"type":"tun","tag":"t"}],"outbounds":[{"type":"direct","tag":"direct"}]}"#;
        assert!(vpn_validate_config(tun.into()).is_err());
        let ok = r#"{"inbounds":[{"type":"mixed","listen":"127.0.0.1","listen_port":1080}],"outbounds":[{"type":"direct","tag":"direct"}]}"#;
        assert!(vpn_validate_config(ok.into()).is_ok());
    }

    #[test]
    fn uninitialized_vpn_status_is_safe() {
        let status = vpn_status();
        assert_eq!(status.proxy_host, "127.0.0.1");
    }

    #[test]
    fn qr_encode_decode_roundtrip_works() {
        let payload = "omnimusic://pair?host=192.168.1.10&port=8765";
        let json = qr_encode_json(payload.into()).unwrap();
        let value: serde_json::Value = serde_json::from_str(&json).unwrap();
        let size = value["size"].as_u64().unwrap() as usize;
        let modules: Vec<u8> = value["modules"]
            .as_array()
            .unwrap()
            .iter()
            .map(|v| v.as_u64().unwrap() as u8)
            .collect();
        assert_eq!(modules.len(), size * size);
        let scale = 4usize;
        let border = 4usize;
        let dim = (size + border * 2) * scale;
        let mut gray = vec![255u8; dim * dim];
        for y in 0..size {
            for x in 0..size {
                if modules[y * size + x] == 1 {
                    for dy in 0..scale {
                        for dx in 0..scale {
                            let px = (border + x) * scale + dx;
                            let py = (border + y) * scale + dy;
                            gray[py * dim + px] = 0;
                        }
                    }
                }
            }
        }
        let decoded = qr_decode_gray(gray, dim as u32, dim as u32).unwrap();
        assert_eq!(decoded, payload);
        assert!(qr_encode_json("   ".into()).is_err());
        assert!(qr_decode_gray(vec![255; 16], 4, 4).is_err());
    }

    #[test]
    fn track_analysis_spectrum_and_tag_editing_work() {
        let dir = tempfile::tempdir().unwrap();
        let wav = dir.path().join("tone.wav");
        downloader_core::write_test_tone_wav(&wav, 1000, 440.0).unwrap();
        let features = analyze_track_file(wav.to_string_lossy().to_string()).unwrap();
        assert!(features.energy.unwrap_or(0.0) > 0.05);
        let bands = spectrum_frame(wav.to_string_lossy().to_string(), 200, 200, 16).unwrap();
        assert_eq!(bands.len(), 16);
        assert!(bands.iter().any(|v| *v > 0.0));

        let tags = tags_read_json(wav.to_string_lossy().to_string()).unwrap();
        let parsed: serde_json::Value = serde_json::from_str(&tags).unwrap();
        assert_eq!(
            parsed["path"].as_str(),
            Some(wav.to_string_lossy().as_ref())
        );
        let modified = tags_write_json(
            wav.to_string_lossy().to_string(),
            r#"{"title":"Edited","artist":"Tester","album":"QA","year":2026,"track_number":2}"#
                .into(),
            None,
        )
        .unwrap();
        let after: serde_json::Value = serde_json::from_str(&modified).unwrap();
        assert_eq!(after["title"], "Edited");
        assert_eq!(after["artist"], "Tester");
        assert_eq!(after["album"], "QA");
        assert_eq!(after["year"], 2026);
        assert_eq!(after["track_number"], 2);
        assert!(
            tags_read_json(dir.path().join("missing.wav").to_string_lossy().to_string()).is_err()
        );
    }

    #[test]
    fn embedded_public_keys_are_exposed_to_clients() {
        let value: serde_json::Value = serde_json::from_str(&public_api_keys_json()).unwrap();
        assert_eq!(value["schema_version"], 1);
        assert_eq!(value["lastfm"]["api_key"].as_str().unwrap().len(), 32);
        assert_eq!(value["lastfm"]["api_secret"].as_str().unwrap().len(), 32);
        assert!(!value["acoustid"]["application_key"]
            .as_str()
            .unwrap()
            .is_empty());
        assert!(value["innertube"]["public_web_key"]
            .as_str()
            .unwrap()
            .starts_with("AIza"));
    }

    #[test]
    fn stream_cache_reuses_resolved_urls_and_respects_expiry() {
        use core_models::stream_cache;
        let _guard = runtime_test_lock();
        let key = "unit-test:stream-cache".to_string();
        let stream = AudioStreamResult {
            url_or_path: "https://example.invalid/audio".into(),
            codec: AudioCodec::Aac,
            container: "mp4".into(),
            bitrate_kbps: 128,
            sample_rate_hz: 48_000,
            bit_depth: None,
            replay_gain_db: None,
            source_id: "youtube".into(),
            is_lossless: false,
            expires_at_ms: Some(core_models::now_ms() + 3_600_000),
            sponsorblock_skip_ranges: Vec::new(),
            headers: HashMap::from([("User-Agent".to_string(), "test-ua".to_string())]),
        };
        stream_cache::put(key.clone(), &stream);
        let hit = stream_cache::get(&key).expect("cached stream");
        assert_eq!(hit.url_or_path, stream.url_or_path);
        assert_eq!(
            hit.headers.get("User-Agent").map(String::as_str),
            Some("test-ua")
        );
    }

    /// Builds a track backed by a real local WAV file so downloads exercise the resolver and
    /// downloader without any network access.
    fn offline_download_track(dir: &Path, id: &str) -> CanonicalTrack {
        let source = dir.join(format!("{id}-source.wav"));
        // A multi-megabyte fixture (60 s stereo 16-bit = ~10.6 MB) keeps the chunked local copy
        // in flight long enough for the test to observe active cancel keys and cancel one call
        // deterministically; a tiny WAV can finish before the polling task is scheduled.
        downloader_core::write_test_tone_wav(&source, 60_000, 440.0).unwrap();
        let mut track = CanonicalTrack::new("Keyed Song", vec!["Tester".into()]);
        track.id = id.into();
        track.local_path = Some(source.to_string_lossy().to_string());
        track
    }

    fn offline_download_request(track: &CanonicalTrack, out_dir: &Path) -> DownloadRequest {
        DownloadRequest {
            track: track.clone(),
            output_directory: out_dir.to_string_lossy().to_string(),
            format: "auto".into(),
            max_bitrate_kbps: None,
            embed_cover: false,
            save_lrc: false,
            lrc_text: None,
            index: 0,
        }
    }

    /// Polls until every key in `keys` is registered under a real-time deadline.
    ///
    /// The download tests run on a multi-thread runtime with a multi-megabyte fixture, so the
    /// spawned downloads progress on worker threads while this poll sleeps 1 ms per iteration;
    /// a busy `yield_now` loop on a single-thread runtime could starve the spawned tasks (or
    /// miss a fast download entirely), which made this check flaky on fast CI runners.
    async fn wait_for_active(keys: &[&str]) {
        let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(30);
        loop {
            if keys.iter().all(|key| download_is_active((*key).into())) {
                return;
            }
            assert!(
                tokio::time::Instant::now() < deadline,
                "downloads were not registered under keys: {keys:?}"
            );
            tokio::time::sleep(std::time::Duration::from_millis(1)).await;
        }
    }

    fn assert_dir_empty(dir: &Path, context: &str) {
        let leftovers: Vec<String> = std::fs::read_dir(dir)
            .map(|entries| {
                entries
                    .flatten()
                    .map(|entry| entry.file_name().to_string_lossy().to_string())
                    .collect()
            })
            .unwrap_or_default();
        assert!(leftovers.is_empty(), "{context}: {leftovers:?}");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn cancellable_downloads_are_isolated_by_cancel_key_not_track_id() {
        let dir = tempfile::tempdir().unwrap();
        let track = offline_download_track(dir.path(), "shared-track");
        let out_a = dir.path().join("out-a");
        let out_b = dir.path().join("out-b");
        let task_a = tokio::spawn(download_track_cancellable(
            offline_download_request(&track, &out_a),
            VpnMode::DirectOnly,
            None,
            "key-a".into(),
        ));
        let task_b = tokio::spawn(download_track_cancellable(
            offline_download_request(&track, &out_b),
            VpnMode::DirectOnly,
            None,
            "key-b".into(),
        ));
        wait_for_active(&["key-a", "key-b"]).await;
        assert!(
            !download_is_active(track.id.clone()),
            "the track id must never be used as a cancel key"
        );
        download_cancel("key-a".into());
        assert!(!download_is_active("key-a".into()));
        assert!(
            download_is_active("key-b".into()),
            "cancelling one key must not remove another"
        );
        let result_a = task_a.await.unwrap();
        let result_b = task_b.await.unwrap();
        assert_eq!(
            result_a.expect_err("cancelled call must fail"),
            downloader_core::DOWNLOAD_CANCELLED_ERROR
        );
        let outcome_b = result_b.expect("same track id under another key must succeed");
        assert!(Path::new(&outcome_b.output_path).is_file());
        assert!(
            std::fs::metadata(&outcome_b.output_path).unwrap().len() > 0,
            "completed download must be a non-empty file"
        );
        assert!(outcome_b.bytes > 0);
        assert!(!download_is_active("key-a".into()));
        assert!(!download_is_active("key-b".into()));
        assert_dir_empty(&out_a, "cancelled download left files");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn plain_download_track_is_never_registered_or_cancelled() {
        let dir = tempfile::tempdir().unwrap();
        let track = offline_download_track(dir.path(), "plain-track");
        let out_plain = dir.path().join("out-plain");
        let out_keyed = dir.path().join("out-keyed");
        download_cancel(track.id.clone());
        let keyed = tokio::spawn(download_track_cancellable(
            offline_download_request(&track, &out_keyed),
            VpnMode::DirectOnly,
            None,
            "keyed:1".into(),
        ));
        let plain = tokio::spawn(download_track(
            offline_download_request(&track, &out_plain),
            VpnMode::DirectOnly,
            None,
        ));
        wait_for_active(&["keyed:1"]).await;
        assert!(
            !download_is_active(track.id.clone()),
            "plain download_track must not register a cancel key"
        );
        download_cancel(track.id.clone());
        assert!(
            download_is_active("keyed:1".into()),
            "arbitrary cancels must not disturb the active keyed download"
        );
        let plain_outcome = plain
            .await
            .unwrap()
            .expect("plain download must never be cancelled");
        assert!(Path::new(&plain_outcome.output_path).is_file());
        let keyed_outcome = keyed
            .await
            .unwrap()
            .expect("plain track-id cancels must not reach a keyed download");
        assert!(Path::new(&keyed_outcome.output_path).is_file());
        assert!(!download_is_active("keyed:1".into()));
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn cancel_keys_must_be_non_empty_unique_and_are_reusable_after_release() {
        let dir = tempfile::tempdir().unwrap();
        let track = offline_download_track(dir.path(), "key-rules");
        let out_one = dir.path().join("out-one");
        let out_two = dir.path().join("out-two");
        let empty = download_track_cancellable(
            offline_download_request(&track, &out_one),
            VpnMode::DirectOnly,
            None,
            "   ".into(),
        )
        .await
        .expect_err("empty key must be rejected");
        assert!(empty.contains("cancel_key"), "unexpected error: {empty}");

        let first = tokio::spawn(download_track_cancellable(
            offline_download_request(&track, &out_one),
            VpnMode::DirectOnly,
            None,
            "dup-key".into(),
        ));
        wait_for_active(&["dup-key"]).await;
        let duplicate = download_track_cancellable(
            offline_download_request(&track, &out_two),
            VpnMode::DirectOnly,
            None,
            "dup-key".into(),
        )
        .await
        .expect_err("duplicate active key must be rejected");
        assert!(
            duplicate.contains("already active"),
            "unexpected error: {duplicate}"
        );
        download_cancel("dup-key".into());
        assert_eq!(
            first
                .await
                .unwrap()
                .expect_err("cancelled first call must fail"),
            downloader_core::DOWNLOAD_CANCELLED_ERROR
        );
        assert!(
            !download_is_active("dup-key".into()),
            "the guard must release the key on exit"
        );
        let reused = download_track_cancellable(
            offline_download_request(&track, &out_two),
            VpnMode::DirectOnly,
            None,
            "dup-key".into(),
        )
        .await
        .expect("released key must be reusable");
        assert!(Path::new(&reused.output_path).is_file());
        assert!(!download_is_active("dup-key".into()));
    }

    #[tokio::test]
    async fn cast_dial_validates_location_urls_and_app_names() {
        for bad in [
            "",
            "   ",
            "ftp://192.168.1.20/desc.xml",
            "file:///tmp/desc.xml",
            "not a url",
            "http://",
            "https://",
        ] {
            let apps_error = cast_dial_apps(bad.into())
                .await
                .expect_err("invalid DIAL location must fail for apps");
            assert!(
                apps_error.contains("DIAL location"),
                "apps error for {bad:?}: {apps_error}"
            );
            let launch_error = cast_dial_launch(bad.into(), "YouTube".into(), None)
                .await
                .expect_err("invalid DIAL location must fail for launch");
            assert!(
                launch_error.contains("DIAL location"),
                "launch error for {bad:?}: {launch_error}"
            );
        }
        let name_error = cast_dial_launch(
            "http://192.168.1.20:8008/ssdp/device-desc.xml".into(),
            "../evil".into(),
            None,
        )
        .await
        .expect_err("unsafe DIAL app name must be rejected");
        assert!(
            name_error.contains("invalid DIAL app name"),
            "unexpected error: {name_error}"
        );
    }

    // ---- Configurable sources / charts ------------------------------------------------------

    const TEST_QOBUZ_APP_ID: &str = "123456789";
    const TEST_QOBUZ_SECRET: &str = "abcdef0123456789abcdef0123456789";
    const TEST_MONOCHROME_SESSION: &str = "1700000000.abcdefgh.abcdefgh";

    /// Serializes tests that read or mutate the process-wide source runtime.
    fn runtime_test_lock() -> std::sync::MutexGuard<'static, ()> {
        static LOCK: Mutex<()> = Mutex::new(());
        LOCK.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn block_on<F: std::future::Future>(future: F) -> F::Output {
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("test tokio runtime")
            .block_on(future)
    }

    fn reset_sources_runtime() {
        set_sources_runtime(|runtime| *runtime = SourcesRuntime::default());
    }

    use deezer_full::DeezerAccountInfo;

    fn test_deezer_session() -> DeezerSession {
        DeezerSession {
            arl: "arl-test".into(),
            sid: "sid-test".into(),
            api_token: "token-test".into(),
            user_id: "42".into(),
            license_token: "license-test".into(),
            user_name: "Tester".into(),
            offer: "premium".into(),
            can_hq: true,
            can_hifi: false,
        }
    }

    fn test_deezer_account() -> DeezerAccountInfo {
        DeezerAccountInfo {
            user_id: "42".into(),
            name: "Tester".into(),
            offer: "premium".into(),
            can_hq: true,
            can_hifi: false,
            premium: true,
            logged_in: true,
        }
    }

    fn test_network_client(mode: VpnMode, socks_port: Option<u16>) -> NetworkClient {
        let cfg = endpoints();
        NetworkClient::new(mode, socks_port, SplitRouter::from_config(&cfg), USER_AGENT)
            .expect("test network client")
    }

    fn cascade_source_ids(runtime: &SourcesRuntime, allow_video: bool) -> Vec<String> {
        let cfg = endpoints();
        let cascade = build_cascade_with_sources(
            test_network_client(VpnMode::DirectOnly, None),
            &cfg,
            allow_video,
            "test".into(),
            runtime,
        );
        cascade
            .sources()
            .iter()
            .map(|source| source.source_id().to_string())
            .collect()
    }

    #[test]
    fn deezer_chart_fixture_parses_tracks() {
        let value = serde_json::json!({
            "data": [
                {
                    "id": 3135556,
                    "title": "One More Time",
                    "artist": { "name": "Daft Punk" },
                    "album": {
                        "title": "Discovery",
                        "cover_xl": "https://cdn-images.deezer.com/images/cover/1000x1000.jpg",
                        "cover_big": "https://cdn-images.deezer.com/images/cover/500x500.jpg"
                    },
                    "duration": 320,
                    "explicit_lyrics": true
                },
                {
                    "id": "42",
                    "title": "Harder Better Faster",
                    "artist": { "name": "Daft Punk" },
                    "album": {
                        "title": "Discovery",
                        "cover": "https://cdn-images.deezer.com/images/cover/120.jpg"
                    },
                    "duration": 224,
                    "explicit_lyrics": false
                },
                { "id": 7, "artist": { "name": "No Title" } },
                "garbage",
                { "title": "No Id", "artist": { "name": "Daft Punk" } }
            ]
        });
        let tracks = parse_deezer_chart(&value);
        assert_eq!(tracks.len(), 2);
        assert_eq!(tracks[0].title, "One More Time");
        assert_eq!(tracks[0].artists, vec!["Daft Punk".to_string()]);
        assert_eq!(tracks[0].album.as_deref(), Some("Discovery"));
        assert_eq!(tracks[0].duration_ms, 320_000);
        assert!(tracks[0].is_explicit);
        assert_eq!(
            tracks[0].source_hints.get("deezer").map(String::as_str),
            Some("3135556")
        );
        assert!(tracks[0]
            .cover_url
            .as_deref()
            .is_some_and(|url| url.contains("1000x1000")));
        assert_eq!(
            tracks[1].source_hints.get("deezer").map(String::as_str),
            Some("42")
        );
        assert_eq!(tracks[1].duration_ms, 224_000);
        assert!(!tracks[1].is_explicit);
        assert_eq!(tracks[1].artists, vec!["Daft Punk".to_string()]);
        assert!(tracks[1]
            .cover_url
            .as_deref()
            .is_some_and(|url| url.ends_with("/120.jpg")));

        // Missing or malformed top-level shapes yield an empty list, never a panic.
        assert!(parse_deezer_chart(&serde_json::json!({})).is_empty());
        assert!(parse_deezer_chart(&serde_json::json!({"data": "oops"})).is_empty());
        assert!(parse_deezer_chart(&serde_json::json!(null)).is_empty());
    }

    #[test]
    fn sources_configure_validates_and_serializes_runtime_state() {
        let _guard = runtime_test_lock();
        reset_sources_runtime();

        // Default status shape and values.
        let status: Value = serde_json::from_str(&sources_status_json()).unwrap();
        assert_eq!(
            status["cascade_order"],
            serde_json::json!([
                "relays",
                "deezer",
                "qobuz",
                "monochrome",
                "ytm",
                "yt_video",
                "soundcloud",
                "bandcamp",
                "jiosaavn",
                "muzofond",
                "audius",
                "preview"
            ])
        );
        assert_eq!(
            status["deezer"],
            serde_json::json!({
                "enabled": true,
                "logged_in": false,
                "name": null,
                "offer": null,
                "premium": false,
                "error": null
            })
        );
        assert_eq!(
            status["qobuz"],
            serde_json::json!({"enabled": true, "configured": false, "email": null})
        );
        assert_eq!(
            status["monochrome"],
            serde_json::json!({
                "enabled": true,
                "configured": false,
                "session_configured": false,
                "servers": [],
                "base_url": "https://tracks.monochrome.st"
            })
        );
        assert_eq!(
            status["jiosaavn"],
            serde_json::json!({"enabled": true, "base_url": "https://www.jiosaavn.com"})
        );
        assert_eq!(status["soundcloud"], serde_json::json!({"enabled": true}));
        assert_eq!(status["bandcamp"], serde_json::json!({"enabled": true}));
        assert_eq!(status["relays"], serde_json::json!({"count": 0}));
        // 30-second previews are disabled by default: tracks resolve to full-length streams only.
        assert_eq!(status["preview"], serde_json::json!({"enabled": false}));

        // Invalid inputs are rejected with Russian messages and never mutate the runtime.
        let stray_creds = block_on(sources_configure(
            "".into(),
            "".into(),
            TEST_QOBUZ_APP_ID.into(),
            "".into(),
            "".into(),
            "".into(),
            "".into(),
        ))
        .unwrap_err();
        assert_eq!(stray_creds, "Qobuz: укажите токен или выполните вход");

        let bad_token = block_on(sources_configure(
            "bad token".into(),
            "user@example.com".into(),
            TEST_QOBUZ_APP_ID.into(),
            TEST_QOBUZ_SECRET.into(),
            "".into(),
            "".into(),
            "".into(),
        ))
        .unwrap_err();
        assert!(bad_token.starts_with("Qobuz: "), "{bad_token}");

        let bad_app_id = block_on(sources_configure(
            "token-value".into(),
            "".into(),
            "12345".into(),
            TEST_QOBUZ_SECRET.into(),
            "".into(),
            "".into(),
            "".into(),
        ))
        .unwrap_err();
        assert!(bad_app_id.starts_with("Qobuz: "), "{bad_app_id}");
        assert!(bad_app_id.contains("app_id"), "{bad_app_id}");

        let bad_secret = block_on(sources_configure(
            "token-value".into(),
            "".into(),
            TEST_QOBUZ_APP_ID.into(),
            "ABCDEF0123456789ABCDEF0123456789".into(),
            "".into(),
            "".into(),
            "".into(),
        ))
        .unwrap_err();
        assert!(bad_secret.starts_with("Qobuz: "), "{bad_secret}");
        assert!(bad_secret.contains("app_secret"), "{bad_secret}");

        let bad_session = block_on(sources_configure(
            "".into(),
            "".into(),
            "".into(),
            "".into(),
            "not-a-session".into(),
            "".into(),
            "".into(),
        ))
        .unwrap_err();
        assert!(bad_session.starts_with("Monochrome: "), "{bad_session}");
        assert!(
            !bad_session.starts_with("Monochrome: Monochrome:"),
            "{bad_session}"
        );

        let bad_json = block_on(sources_configure(
            "".into(),
            "".into(),
            "".into(),
            "".into(),
            "".into(),
            "{not json".into(),
            "".into(),
        ))
        .unwrap_err();
        assert!(bad_json.starts_with("Monochrome: "), "{bad_json}");

        let non_array = block_on(sources_configure(
            "".into(),
            "".into(),
            "".into(),
            "".into(),
            "".into(),
            r#"{"servers": []}"#.into(),
            "".into(),
        ))
        .unwrap_err();
        assert!(non_array.starts_with("Monochrome: "), "{non_array}");

        let non_string_item = block_on(sources_configure(
            "".into(),
            "".into(),
            "".into(),
            "".into(),
            "".into(),
            r#"["https://relay.example.org", 7]"#.into(),
            "".into(),
        ))
        .unwrap_err();
        assert!(
            non_string_item.starts_with("Monochrome: "),
            "{non_string_item}"
        );

        // A later invalid field must not let earlier valid fields apply partially.
        let partial = block_on(sources_configure(
            "token-value".into(),
            "user@example.com".into(),
            TEST_QOBUZ_APP_ID.into(),
            TEST_QOBUZ_SECRET.into(),
            "bad-session".into(),
            "".into(),
            "".into(),
        ))
        .unwrap_err();
        assert!(partial.starts_with("Monochrome: "), "{partial}");
        let after_partial: Value = serde_json::from_str(&sources_status_json()).unwrap();
        assert_eq!(after_partial["qobuz"]["configured"], false);

        // A valid configuration is normalized and reported.
        let configured = block_on(sources_configure(
            " token-value ".into(),
            " user@example.com ".into(),
            TEST_QOBUZ_APP_ID.into(),
            TEST_QOBUZ_SECRET.into(),
            format!(" {TEST_MONOCHROME_SESSION} "),
            r#"["https://relay.example.org/", "https://relay.example.org", "relay2.example.net"]"#
                .into(),
            " arl-cookie-value ".into(),
        ))
        .expect("valid sources configuration");
        let status: Value = serde_json::from_str(&configured).unwrap();
        assert_eq!(status["qobuz"]["configured"], true);
        assert_eq!(status["qobuz"]["email"], "user@example.com");
        assert_eq!(status["monochrome"]["session_configured"], true);
        assert_eq!(status["monochrome"]["configured"], true);
        assert_eq!(
            status["monochrome"]["servers"],
            serde_json::json!(["https://relay.example.org", "https://relay2.example.net"])
        );
        // Configured ARL alone does not log in: the user still has to call `deezer_login`.
        assert_eq!(status["deezer"]["logged_in"], false);
        assert_eq!(status["deezer"]["error"], Value::Null);
        assert_eq!(
            sources_runtime()
                .read()
                .unwrap_or_else(|e| e.into_inner())
                .deezer_arl
                .as_deref(),
            Some("arl-cookie-value")
        );

        // An injected session survives while the ARL is unchanged ("same keeps session").
        set_sources_runtime(|runtime| {
            runtime.deezer_session = Some(test_deezer_session());
            runtime.deezer_account = Some(test_deezer_account());
            runtime.deezer_error = Some("старая ошибка".into());
        });
        let same = block_on(sources_configure(
            "".into(),
            "".into(),
            "".into(),
            "".into(),
            TEST_MONOCHROME_SESSION.into(),
            r#"["https://relay.example.org"]"#.into(),
            "arl-cookie-value".into(),
        ))
        .unwrap();
        let same_status: Value = serde_json::from_str(&same).unwrap();
        assert_eq!(same_status["deezer"]["logged_in"], true);
        assert_eq!(same_status["deezer"]["name"], "Tester");
        assert_eq!(same_status["deezer"]["offer"], "premium");
        assert_eq!(same_status["deezer"]["premium"], true);
        assert_eq!(same_status["deezer"]["error"], "старая ошибка");
        // Empty Qobuz token with no stray app credentials clears stored Qobuz credentials.
        assert_eq!(same_status["qobuz"]["configured"], false);

        // A different ARL invalidates the stored session/account/error but keeps the new ARL.
        let changed = block_on(sources_configure(
            "".into(),
            "".into(),
            "".into(),
            "".into(),
            "".into(),
            "".into(),
            "arl-cookie-other".into(),
        ))
        .unwrap();
        let changed_status: Value = serde_json::from_str(&changed).unwrap();
        assert_eq!(changed_status["deezer"]["logged_in"], false);
        assert_eq!(changed_status["deezer"]["name"], Value::Null);
        assert_eq!(changed_status["deezer"]["offer"], Value::Null);
        assert_eq!(changed_status["deezer"]["premium"], false);
        assert_eq!(changed_status["deezer"]["error"], Value::Null);
        assert_eq!(changed_status["monochrome"]["configured"], false);
        assert_eq!(changed_status["monochrome"]["session_configured"], false);
        assert_eq!(
            sources_runtime()
                .read()
                .unwrap_or_else(|e| e.into_inner())
                .deezer_arl
                .as_deref(),
            Some("arl-cookie-other")
        );

        // An empty ARL clears everything Deezer-related.
        set_sources_runtime(|runtime| runtime.deezer_error = Some("ошибка входа".into()));
        let cleared = block_on(sources_configure(
            "".into(),
            "".into(),
            "".into(),
            "".into(),
            "".into(),
            "".into(),
            "   ".into(),
        ))
        .unwrap();
        let cleared_status: Value = serde_json::from_str(&cleared).unwrap();
        assert_eq!(cleared_status["deezer"]["error"], Value::Null);
        assert_eq!(cleared_status["deezer"]["logged_in"], false);
        assert_eq!(
            sources_runtime()
                .read()
                .unwrap_or_else(|e| e.into_inner())
                .deezer_arl,
            None
        );

        // Logout helpers clear state and return fresh status JSON.
        set_sources_runtime(|runtime| {
            runtime.qobuz = Some(QobuzCredentials {
                token: "token-value".into(),
                email: Some("user@example.com".into()),
                app_id: TEST_QOBUZ_APP_ID.into(),
                app_secret: TEST_QOBUZ_SECRET.into(),
            });
        });
        let qobuz_out: Value = serde_json::from_str(&qobuz_logout()).unwrap();
        assert_eq!(qobuz_out["qobuz"]["configured"], false);
        let deezer_out: Value = serde_json::from_str(&deezer_logout()).unwrap();
        assert_eq!(deezer_out["deezer"]["logged_in"], false);
    }

    #[test]
    fn deezer_flow_and_login_require_inputs_without_network() {
        let _guard = runtime_test_lock();
        reset_sources_runtime();
        let flow_err = block_on(deezer_flow_tracks(10, VpnMode::DirectOnly, None)).unwrap_err();
        assert_eq!(
            flow_err,
            "Deezer: войдите в аккаунт в настройках источников"
        );
        let login_err =
            block_on(deezer_login("   ".into(), VpnMode::DirectOnly, None)).unwrap_err();
        assert!(login_err.starts_with("Deezer: "), "{login_err}");
    }

    #[test]
    fn cascade_order_places_configured_sources_before_keyless_fallbacks() {
        // 30-second previews are disabled in the embedded config by default, so only full-track
        // sources participate in the cascade.
        let empty = SourcesRuntime::default();
        assert_eq!(
            cascade_source_ids(&empty, false),
            vec![
                "youtube",
                "soundcloud",
                "bandcamp",
                "jiosaavn",
                "muzofond",
                "audius"
            ]
        );
        assert_eq!(
            cascade_source_ids(&empty, true),
            vec![
                "youtube",
                "youtube_video",
                "soundcloud",
                "bandcamp",
                "jiosaavn",
                "muzofond",
                "audius"
            ]
        );

        let runtime = SourcesRuntime {
            deezer_session: Some(test_deezer_session()),
            qobuz: Some(QobuzCredentials {
                token: "token-value".into(),
                email: Some("user@example.com".into()),
                app_id: TEST_QOBUZ_APP_ID.into(),
                app_secret: TEST_QOBUZ_SECRET.into(),
            }),
            monochrome_session: Some(TEST_MONOCHROME_SESSION.into()),
            monochrome_servers: vec!["https://relay.example.org".into()],
            ..SourcesRuntime::default()
        };
        assert_eq!(
            cascade_source_ids(&runtime, false),
            vec![
                "deezer",
                "qobuz",
                "monochrome",
                "youtube",
                "soundcloud",
                "bandcamp",
                "jiosaavn",
                "muzofond",
                "audius"
            ]
        );
        assert_eq!(
            cascade_source_ids(&runtime, true),
            vec![
                "deezer",
                "qobuz",
                "monochrome",
                "youtube",
                "youtube_video",
                "soundcloud",
                "bandcamp",
                "jiosaavn",
                "muzofond",
                "audius"
            ]
        );

        // Relay servers alone also count as a configured Monochrome source.
        let relay_only = SourcesRuntime {
            monochrome_servers: vec!["https://relay.example.org".into()],
            ..SourcesRuntime::default()
        };
        assert_eq!(
            cascade_source_ids(&relay_only, false),
            vec![
                "monochrome",
                "youtube",
                "soundcloud",
                "bandcamp",
                "jiosaavn",
                "muzofond",
                "audius"
            ]
        );
    }

    #[test]
    fn monochrome_relay_hosts_are_routed_direct_by_scoped_client() {
        let auto = test_network_client(VpnMode::Auto, Some(10808));
        // Unknown foreign hosts need the proxy in Auto mode.
        let before = auto
            .client_for_url("https://relay.example.org/search")
            .unwrap()
            .1;
        assert!(before.via_proxy, "{before:?}");
        let scoped = auto.with_extra_rf_suffixes(&["https://relay.example.org".into()]);
        let after = scoped
            .client_for_url("https://relay.example.org/search")
            .unwrap()
            .1;
        assert_eq!(after.route_class, RouteClass::RfDirect);
        assert!(!after.via_proxy);
        assert!(scoped
            .router()
            .rf_suffixes()
            .contains(&"relay.example.org".to_string()));
        // Unrelated EU routes still go through the proxy.
        let ytm = scoped
            .client_for_url("https://music.youtube.com/watch")
            .unwrap()
            .1;
        assert!(ytm.via_proxy);
    }

    #[test]
    fn catalog_search_empty_query_skips_extra_sources() {
        let _guard = runtime_test_lock();
        reset_sources_runtime();
        // Configure every extra source to ensure empty queries still short-circuit offline.
        set_sources_runtime(|runtime| {
            runtime.qobuz = Some(QobuzCredentials {
                token: "token-value".into(),
                email: None,
                app_id: TEST_QOBUZ_APP_ID.into(),
                app_secret: TEST_QOBUZ_SECRET.into(),
            });
            runtime.monochrome_session = Some(TEST_MONOCHROME_SESSION.into());
        });
        let response = block_on(catalog_search(
            "   ".into(),
            10,
            VpnMode::DirectOnly,
            None,
            false,
        ))
        .expect("empty query must not fail");
        assert!(response.tracks.is_empty());
        assert!(
            response.providers_ok.is_empty(),
            "{:?}",
            response.providers_ok
        );
        assert!(
            response
                .provider_errors
                .iter()
                .any(|error| error.contains("empty query")),
            "{:?}",
            response.provider_errors
        );
    }

    fn test_cached_stream() -> AudioStreamResult {
        AudioStreamResult {
            url_or_path: "https://example.invalid/audio".into(),
            codec: AudioCodec::Aac,
            container: "mp4".into(),
            bitrate_kbps: 128,
            sample_rate_hz: 48_000,
            bit_depth: None,
            replay_gain_db: None,
            source_id: "deezer".into(),
            is_lossless: false,
            expires_at_ms: Some(core_models::now_ms() + 3_600_000),
            sponsorblock_skip_ranges: Vec::new(),
            headers: HashMap::new(),
        }
    }

    #[test]
    fn runtime_changes_invalidate_resolved_stream_cache() {
        use core_models::stream_cache;
        let _guard = runtime_test_lock();
        reset_sources_runtime();
        let stream = test_cached_stream();
        let key = "unit-test:source-cache";

        // sources_configure clears cached resolutions even when the new config is empty.
        stream_cache::put(key.to_string(), &stream);
        assert!(stream_cache::get(key).is_some());
        block_on(sources_configure(
            "".into(),
            "".into(),
            "".into(),
            "".into(),
            "".into(),
            "".into(),
            "".into(),
        ))
        .expect("empty configuration is valid");
        assert!(
            stream_cache::get(key).is_none(),
            "sources_configure must drop cached resolved streams"
        );

        // deezer_logout drops cached resolutions and decrypt routes.
        stream_cache::put(key.to_string(), &stream);
        let _ = deezer_logout();
        assert!(
            stream_cache::get(key).is_none(),
            "deezer_logout must drop cached resolved streams"
        );

        // qobuz_logout drops cached resolutions as well.
        stream_cache::put(key.to_string(), &stream);
        let _ = qobuz_logout();
        assert!(
            stream_cache::get(key).is_none(),
            "qobuz_logout must drop cached resolved streams"
        );
    }

    #[test]
    fn extra_source_cooldown_skips_repeated_failures_until_expiry() {
        let name = "unit-test-cooldown-source";
        mark_extra_source_up(name);
        assert!(extra_source_available(name, 1_000));
        assert!(extra_source_cooldown_message(name, 1_000).is_none());

        mark_extra_source_down(name, 1_000, "сетевая ошибка");
        assert!(!extra_source_available(name, 1_000));
        assert!(!extra_source_available(
            name,
            1_000 + EXTRA_SOURCE_COOLDOWN_MS - 1
        ));
        assert!(extra_source_available(
            name,
            1_000 + EXTRA_SOURCE_COOLDOWN_MS
        ));
        let message = extra_source_cooldown_message(name, 2_000).expect("cooldown message");
        assert!(message.contains("cooldown"), "{message}");
        assert!(message.contains("сетевая ошибка"), "{message}");
        assert!(extra_source_cooldown_message(name, 1_000 + EXTRA_SOURCE_COOLDOWN_MS).is_none());

        // A recovered source clears the cooldown immediately.
        mark_extra_source_up(name);
        assert!(extra_source_available(name, 1_000));
        assert!(extra_source_cooldown_message(name, 2_000).is_none());
    }

    #[test]
    fn merge_catalog_tracks_dedups_filters_sorts_and_truncates() {
        let mut deezer = CanonicalTrack::new("Around the World", vec!["Daft Punk".into()]);
        deezer
            .source_hints
            .insert("deezer".into(), "3135556".into());
        deezer.duration_ms = 429_000;
        let mut jiosaavn = CanonicalTrack::new("Around the World", vec!["Daft Punk".into()]);
        jiosaavn
            .source_hints
            .insert("jiosaavn".into(), "xyz".into());
        jiosaavn.cover_url = Some("https://example.invalid/cover.jpg".into());
        let karaoke = CanonicalTrack::new(
            "Around the World (Karaoke Version)",
            vec!["Daft Punk".into()],
        );
        let title_only = CanonicalTrack::new("Daft Punk Megamix", vec!["DJ Other".into()]);
        let no_match = CanonicalTrack::new("Homework", vec!["Someone Else".into()]);

        let merged = merge_catalog_tracks(
            vec![deezer.clone(), karaoke, no_match],
            vec![jiosaavn, title_only],
            "Daft Punk",
            10,
        );
        // Same title+artist from two providers collapses into one track with both hints.
        assert_eq!(
            merged.len(),
            3,
            "{:?}",
            merged.iter().map(|t| &t.title).collect::<Vec<_>>()
        );
        let around = merged
            .iter()
            .find(|t| t.title == "Around the World")
            .expect("deduped Deezer/JioSaavn track");
        assert_eq!(
            around.source_hints.get("deezer").map(String::as_str),
            Some("3135556")
        );
        assert_eq!(
            around.source_hints.get("jiosaavn").map(String::as_str),
            Some("xyz")
        );
        assert_eq!(
            around.cover_url.as_deref(),
            Some("https://example.invalid/cover.jpg")
        );
        assert_eq!(around.duration_ms, 429_000);
        // Parasite karaoke hit is dropped; exact-ish matches rank first.
        assert!(!merged.iter().any(|t| t.title.contains("Karaoke")));
        assert_eq!(merged[0].title, "Around the World");
        assert_eq!(merged[1].title, "Daft Punk Megamix");
        assert_eq!(merged[2].title, "Homework");

        // Truncation respects the limit and limit=0 clamps to one result.
        let limited = merge_catalog_tracks(vec![deezer.clone()], vec![], "Around the World", 1);
        assert_eq!(limited.len(), 1);
        let zero = merge_catalog_tracks(vec![deezer], vec![], "Around the World", 0);
        assert_eq!(zero.len(), 1);
    }

    #[test]
    fn catalog_ranking_prefers_exact_artist_title_matches() {
        let adele_wrong =
            CanonicalTrack::new("Between Hello and Goodbye", vec!["Adele Harm".into()]);
        let adele_right = CanonicalTrack::new("Hello", vec!["Adele".into()]);
        let adele_live = CanonicalTrack::new("Hello (Live)", vec!["Adele".into()]);
        // The two Adele entries dedupe into the cleaner studio title; the unrelated "Adele Harm"
        // track stays below despite sharing both query words.
        let ranked = merge_catalog_tracks(
            vec![adele_wrong, adele_live, adele_right],
            vec![],
            "Adele Hello",
            10,
        );
        assert_eq!(ranked.len(), 2);
        assert_eq!(ranked[0].title, "Hello");
        assert_eq!(ranked[0].artists, vec!["Adele".to_string()]);
        assert_eq!(ranked[1].artists, vec!["Adele Harm".to_string()]);

        let weeknd = CanonicalTrack::new("Blinding Lights", vec!["The Weeknd".into()]);
        let weeknd_remix =
            CanonicalTrack::new("Blinding Lights (Remix)", vec!["The Weeknd".into()]);
        let remix_other = CanonicalTrack::new("Blinding Lights", vec!["Someone Else".into()]);
        let ranked = merge_catalog_tracks(
            vec![remix_other, weeknd_remix, weeknd],
            vec![],
            "The Weeknd Blinding Lights",
            10,
        );
        assert_eq!(ranked.len(), 2);
        assert_eq!(ranked[0].artists, vec!["The Weeknd".to_string()]);
        assert_eq!(ranked[0].title, "Blinding Lights");
        assert_eq!(ranked[1].artists, vec!["Someone Else".to_string()]);

        let kino = CanonicalTrack::new("Группа крови", vec!["Кино".into()]);
        let kino_cover = CanonicalTrack::new("Группа крови", vec!["Паша Кореец".into()]);
        let ranked = merge_catalog_tracks(vec![kino_cover, kino], vec![], "Кино Группа крови", 10);
        assert_eq!(ranked[0].artists, vec!["Кино".to_string()]);

        let rammstein = CanonicalTrack::new("Du hast", vec!["Rammstein".into()]);
        let rammstein_tribute =
            CanonicalTrack::new("Du Hast", vec!["Diezel / RammsteinTribute".into()]);
        let ranked = merge_catalog_tracks(
            vec![rammstein_tribute, rammstein],
            vec![],
            "Rammstein Du hast",
            10,
        );
        assert_eq!(ranked[0].artists, vec!["Rammstein".to_string()]);

        // An artist-only query prefers the artist's own songs over a cover titled like the query.
        let daft_punk = CanonicalTrack::new("One More Time", vec!["Daft Punk".into()]);
        let pentatonix_cover = CanonicalTrack::new("Daft Punk", vec!["Pentatonix".into()]);
        let ranked =
            merge_catalog_tracks(vec![pentatonix_cover, daft_punk], vec![], "Daft Punk", 10);
        assert_eq!(ranked[0].artists, vec!["Daft Punk".to_string()]);
        assert_eq!(ranked[1].artists, vec!["Pentatonix".to_string()]);
        let mut kino_artist = CanonicalTrack::new("Группа крови", vec!["Кино".into()]);
        kino_artist.id = "kino-artist".into();
        let mut kino_title = CanonicalTrack::new("Кино", vec!["Другой".into()]);
        kino_title.id = "kino-title".into();
        let ranked = merge_catalog_tracks(vec![kino_title, kino_artist], vec![], "Кино", 10);
        assert_eq!(ranked[0].artists, vec!["Кино".to_string()]);

        // A live/bootleg variant must rank below the studio original for the same query.
        let linkin_live = CanonicalTrack::new(
            "In the End (Live Around the World)",
            vec!["Linkin Park".into()],
        );
        let linkin_studio = CanonicalTrack::new("In the End", vec!["Linkin Park".into()]);
        let ranked = merge_catalog_tracks(
            vec![linkin_live, linkin_studio],
            vec![],
            "Linkin Park In the End",
            10,
        );
        assert_eq!(ranked[0].title, "In the End");
        assert_eq!(ranked[0].artists, vec!["Linkin Park".to_string()]);
        // An explicit request for the live version is not penalised.
        assert!(!has_unrequested_variant_marker(
            "In the End (Live)",
            "Linkin Park In the End Live"
        ));
        assert!(has_unrequested_variant_marker(
            "In the End (Live)",
            "Linkin Park In the End"
        ));
    }

    // ---- Accounts, charts, RSS and service import -------------------------------------------

    fn reset_accounts_runtime() {
        set_accounts_runtime(|runtime| *runtime = AccountsRuntime::default());
    }

    #[test]
    fn accounts_configure_validates_and_serializes_runtime_state() {
        let _guard = runtime_test_lock();
        reset_accounts_runtime();

        let status: Value = serde_json::from_str(&accounts_status_json()).unwrap();
        assert_eq!(
            status,
            serde_json::json!({
                "spotify": {
                    "configured": false,
                    "display_name": null,
                    "user_id": null,
                    "error": null
                },
                "youtube": {
                    "configured": false,
                    "name": null,
                    "photo_url": null,
                    "error": null
                }
            })
        );

        // Spotify sp_dc rejects whitespace/control chars and overly long values.
        let bad_sp_dc =
            block_on(accounts_configure("bad dc".into(), "".into(), "".into())).unwrap_err();
        assert!(bad_sp_dc.contains("Spotify sp_dc"), "{bad_sp_dc}");
        let long_sp_dc =
            block_on(accounts_configure("a".repeat(4097), "".into(), "".into())).unwrap_err();
        assert!(long_sp_dc.contains("Spotify sp_dc"), "{long_sp_dc}");
        let bad_sp_key = block_on(accounts_configure(
            "sp-dc-value".into(),
            "bad key".into(),
            "".into(),
        ))
        .unwrap_err();
        assert!(bad_sp_key.contains("Spotify sp_key"), "{bad_sp_key}");

        // YouTube cookie must contain SAPISID/__Secure-3PAPISID and be a single line.
        let bad_cookie = block_on(accounts_configure(
            "".into(),
            "".into(),
            "PREF=tz=UTC".into(),
        ))
        .unwrap_err();
        assert!(bad_cookie.starts_with("YouTube: "), "{bad_cookie}");
        let multiline = block_on(accounts_configure(
            "".into(),
            "".into(),
            "SAPISID=abc\nPREF=x".into(),
        ))
        .unwrap_err();
        assert!(multiline.starts_with("YouTube: "), "{multiline}");

        // Failed validation leaves the runtime untouched.
        let after_errors: Value = serde_json::from_str(&accounts_status_json()).unwrap();
        assert_eq!(after_errors["spotify"]["configured"], false);
        assert_eq!(after_errors["youtube"]["configured"], false);

        // Valid input is normalized and stored.
        let configured = block_on(accounts_configure(
            " sp-dc-value ".into(),
            " sp-key-value ".into(),
            "Cookie: SAPISID=abc123; PREF=tz=UTC".into(),
        ))
        .expect("valid account configuration");
        let status: Value = serde_json::from_str(&configured).unwrap();
        assert_eq!(status["spotify"]["configured"], true);
        assert_eq!(status["spotify"]["error"], Value::Null);
        assert_eq!(status["youtube"]["configured"], true);
        assert_eq!(status["youtube"]["error"], Value::Null);
        let runtime = accounts_runtime_snapshot();
        assert_eq!(runtime.spotify_sp_dc.as_deref(), Some("sp-dc-value"));
        assert_eq!(runtime.spotify_sp_key.as_deref(), Some("sp-key-value"));
        assert_eq!(
            runtime.youtube_cookie.as_deref(),
            Some("SAPISID=abc123; PREF=tz=UTC")
        );

        // Same credentials keep a cached profile/error; changed credentials clear them.
        set_accounts_runtime(|runtime| {
            runtime.spotify_profile = Some(accounts::SpotifyProfile {
                id: "user-1".into(),
                display_name: Some("Tester".into()),
                email: Some("tester@example.com".into()),
                image_url: None,
            });
            runtime.spotify_error = Some("старая ошибка Spotify".into());
            runtime.yt_profile = Some(accounts::YtProfile {
                name: "YT Tester".into(),
                photo_url: Some("https://example.invalid/avatar.jpg".into()),
            });
            runtime.yt_error = Some("старая ошибка YouTube".into());
        });
        let same = block_on(accounts_configure(
            "sp-dc-value".into(),
            "sp-key-value".into(),
            "SAPISID=abc123; PREF=tz=UTC".into(),
        ))
        .unwrap();
        let same_status: Value = serde_json::from_str(&same).unwrap();
        assert_eq!(same_status["spotify"]["display_name"], "Tester");
        assert_eq!(same_status["spotify"]["user_id"], "user-1");
        assert_eq!(same_status["spotify"]["error"], "старая ошибка Spotify");
        assert_eq!(same_status["youtube"]["name"], "YT Tester");
        assert_eq!(
            same_status["youtube"]["photo_url"],
            "https://example.invalid/avatar.jpg"
        );
        assert_eq!(same_status["youtube"]["error"], "старая ошибка YouTube");

        let changed = block_on(accounts_configure(
            "sp-dc-other".into(),
            "".into(),
            "SAPISID=other456".into(),
        ))
        .unwrap();
        let changed_status: Value = serde_json::from_str(&changed).unwrap();
        assert_eq!(changed_status["spotify"]["configured"], true);
        assert_eq!(changed_status["spotify"]["display_name"], Value::Null);
        assert_eq!(changed_status["spotify"]["user_id"], Value::Null);
        assert_eq!(changed_status["spotify"]["error"], Value::Null);
        assert_eq!(changed_status["youtube"]["configured"], true);
        assert_eq!(changed_status["youtube"]["name"], Value::Null);
        assert_eq!(changed_status["youtube"]["photo_url"], Value::Null);
        assert_eq!(changed_status["youtube"]["error"], Value::Null);

        // Logout helpers clear state and return fresh status JSON.
        let spotify_out: Value = serde_json::from_str(&spotify_logout()).unwrap();
        assert_eq!(spotify_out["spotify"]["configured"], false);
        let youtube_out: Value = serde_json::from_str(&youtube_logout()).unwrap();
        assert_eq!(youtube_out["youtube"]["configured"], false);
        let cleared = block_on(accounts_configure("".into(), "".into(), "".into())).unwrap();
        let cleared_status: Value = serde_json::from_str(&cleared).unwrap();
        assert_eq!(cleared_status["spotify"]["configured"], false);
        assert_eq!(cleared_status["youtube"]["configured"], false);
        let runtime = accounts_runtime_snapshot();
        assert!(runtime.spotify_sp_dc.is_none());
        assert!(runtime.spotify_sp_key.is_none());
        assert!(runtime.youtube_cookie.is_none());
    }

    #[test]
    fn accounts_api_require_login_without_network() {
        let _guard = runtime_test_lock();
        reset_accounts_runtime();
        let spotify_error = "Spotify: войдите в аккаунт";
        let youtube_error = "YouTube: войдите в аккаунт";

        assert_eq!(
            block_on(spotify_profile(VpnMode::DirectOnly, None)).unwrap_err(),
            spotify_error
        );
        assert_eq!(
            block_on(spotify_saved_tracks(5, VpnMode::DirectOnly, None)).unwrap_err(),
            spotify_error
        );
        assert_eq!(
            block_on(spotify_playlists_json(5, VpnMode::DirectOnly, None)).unwrap_err(),
            spotify_error
        );
        assert_eq!(
            block_on(spotify_playlist_tracks(
                "abc".into(),
                5,
                VpnMode::DirectOnly,
                None
            ))
            .unwrap_err(),
            spotify_error
        );
        assert_eq!(
            block_on(spotify_recommendations(
                vec!["track".into()],
                vec![],
                5,
                VpnMode::DirectOnly,
                None
            ))
            .unwrap_err(),
            spotify_error
        );
        assert_eq!(
            block_on(spotify_canvas_url("t".into(), VpnMode::DirectOnly, None)).unwrap_err(),
            spotify_error
        );
        assert_eq!(
            block_on(spotify_lyrics_json("t".into(), VpnMode::DirectOnly, None)).unwrap_err(),
            spotify_error
        );
        assert_eq!(
            block_on(spotify_set_saved(
                "t".into(),
                true,
                VpnMode::DirectOnly,
                None
            ))
            .unwrap_err(),
            spotify_error
        );

        assert_eq!(
            block_on(youtube_profile(VpnMode::DirectOnly, None)).unwrap_err(),
            youtube_error
        );
        assert_eq!(
            block_on(youtube_liked_songs(5, VpnMode::DirectOnly, None)).unwrap_err(),
            youtube_error
        );
        assert_eq!(
            block_on(youtube_playlists_json(5, VpnMode::DirectOnly, None)).unwrap_err(),
            youtube_error
        );
        assert_eq!(
            block_on(youtube_playlist_tracks(
                "PL1".into(),
                5,
                VpnMode::DirectOnly,
                None
            ))
            .unwrap_err(),
            youtube_error
        );
        assert_eq!(
            block_on(youtube_history(5, VpnMode::DirectOnly, None)).unwrap_err(),
            youtube_error
        );
        assert_eq!(
            block_on(youtube_set_liked(
                "vid".into(),
                true,
                VpnMode::DirectOnly,
                None
            ))
            .unwrap_err(),
            youtube_error
        );

        // Calling account APIs without credentials must not pollute the status error fields.
        let status: Value = serde_json::from_str(&accounts_status_json()).unwrap();
        assert_eq!(status["spotify"]["error"], Value::Null);
        assert_eq!(status["youtube"]["error"], Value::Null);
    }

    #[test]
    fn detect_service_link_json_recognizes_supported_links() {
        let spotify: Value = serde_json::from_str(
            &detect_service_link_json(
                "https://open.spotify.com/playlist/37i9dQZF1DXbTxeAdrVG2l?si=abc".into(),
            )
            .expect("spotify link"),
        )
        .unwrap();
        assert_eq!(spotify["service"], "spotify");
        assert_eq!(spotify["kind"], "playlist");
        assert_eq!(spotify["id"], "37i9dQZF1DXbTxeAdrVG2l");
        assert_eq!(spotify["storefront"], Value::Null);

        let apple: Value = serde_json::from_str(
            &detect_service_link_json(
                "https://music.apple.com/gb/playlist/test/pl.f4d106fed2bd41149aaacabb233eb5eb"
                    .into(),
            )
            .expect("apple link"),
        )
        .unwrap();
        assert_eq!(apple["service"], "apple_music");
        assert_eq!(apple["kind"], "playlist");
        assert_eq!(apple["id"], "pl.f4d106fed2bd41149aaacabb233eb5eb");
        assert_eq!(apple["storefront"], "gb");

        let deezer: Value = serde_json::from_str(
            &detect_service_link_json("https://www.deezer.com/fr/playlist/3155776842".into())
                .expect("deezer link"),
        )
        .unwrap();
        assert_eq!(deezer["service"], "deezer");
        assert_eq!(deezer["kind"], "playlist");
        assert_eq!(deezer["id"], "3155776842");

        let tidal: Value = serde_json::from_str(
            &detect_service_link_json(
                "https://listen.tidal.com/playlist/72d9ce98-87ae-4eea-b470-b72b2f543db0".into(),
            )
            .expect("tidal link"),
        )
        .unwrap();
        assert_eq!(tidal["service"], "tidal");
        assert_eq!(tidal["kind"], "playlist");

        let amazon: Value = serde_json::from_str(
            &detect_service_link_json(
                "https://music.amazon.de/playlists/B0DH4YKZRJ?musicTerritory=US".into(),
            )
            .expect("amazon link"),
        )
        .unwrap();
        assert_eq!(amazon["service"], "amazon_music");
        assert_eq!(amazon["kind"], "playlist");
        assert_eq!(amazon["id"], "B0DH4YKZRJ");

        assert!(detect_service_link_json("https://example.com/playlist/123".into()).is_none());
        assert!(detect_service_link_json("   ".into()).is_none());
    }

    #[test]
    fn import_service_playlist_rejects_bad_input_and_serializes_contract() {
        let empty = block_on(import_service_playlist(
            "   ".into(),
            10,
            VpnMode::DirectOnly,
            None,
        ))
        .unwrap_err();
        assert!(empty.starts_with("Импорт: "), "{empty}");
        let unknown = block_on(import_service_playlist(
            "https://example.com/not-a-playlist".into(),
            10,
            VpnMode::DirectOnly,
            None,
        ))
        .unwrap_err();
        assert!(unknown.starts_with("Импорт: "), "{unknown}");

        let mut track = CanonicalTrack::new("One More Time", vec!["Daft Punk".into()]);
        track.source_hints.insert("deezer".into(), "3135556".into());
        let import = ServicePlaylistImport {
            service: "deezer".into(),
            kind: "playlist".into(),
            id: "3155776842".into(),
            name: "Discovery".into(),
            owner: Some("Daft Punk".into()),
            description: None,
            cover_url: Some("https://example.invalid/cover.jpg".into()),
            tracks: vec![track],
        };
        let value = serde_json::to_value(&import).unwrap();
        assert_eq!(value["service"], "deezer");
        assert_eq!(value["kind"], "playlist");
        assert_eq!(value["id"], "3155776842");
        assert_eq!(value["name"], "Discovery");
        assert_eq!(value["owner"], "Daft Punk");
        assert_eq!(value["description"], Value::Null);
        assert_eq!(value["cover_url"], "https://example.invalid/cover.jpg");
        assert_eq!(value["tracks"][0]["source_hints"]["deezer"], "3135556");
        let roundtrip: ServicePlaylistImport = serde_json::from_value(value).unwrap();
        assert_eq!(roundtrip, import);
    }

    #[test]
    fn catalog_charts_provider_rejects_unknown_provider() {
        let error = block_on(catalog_charts_provider(
            "napster".into(),
            None,
            VpnMode::DirectOnly,
            None,
        ))
        .unwrap_err();
        assert!(error.starts_with("Чарты:"), "{error}");
        assert!(error.contains("deezer"), "{error}");
        assert!(error.contains("apple"), "{error}");
    }

    #[test]
    fn deezer_extended_functions_require_login_without_network() {
        let _guard = runtime_test_lock();
        reset_sources_runtime();
        const EXPECTED: &str = "Deezer: войдите в аккаунт в настройках источников";
        assert_eq!(
            block_on(deezer_flow_tuners_json(VpnMode::DirectOnly, None)).unwrap_err(),
            EXPECTED
        );
        assert_eq!(
            block_on(deezer_flow_tracks_with_tuner(
                10,
                Some("tuner".into()),
                VpnMode::DirectOnly,
                None
            ))
            .unwrap_err(),
            EXPECTED
        );
        assert_eq!(
            block_on(deezer_fetch_favorites(10, VpnMode::DirectOnly, None)).unwrap_err(),
            EXPECTED
        );
        assert_eq!(
            block_on(deezer_fetch_playlists_json(VpnMode::DirectOnly, None)).unwrap_err(),
            EXPECTED
        );
        assert_eq!(
            block_on(deezer_fetch_playlist_tracks(
                "123".into(),
                10,
                VpnMode::DirectOnly,
                None
            ))
            .unwrap_err(),
            EXPECTED
        );
        assert_eq!(
            block_on(deezer_set_favorite(
                "1".into(),
                true,
                VpnMode::DirectOnly,
                None
            ))
            .unwrap_err(),
            EXPECTED
        );
        assert_eq!(
            block_on(deezer_create_playlist(
                "Title".into(),
                vec!["1".into()],
                VpnMode::DirectOnly,
                None
            ))
            .unwrap_err(),
            EXPECTED
        );
        assert_eq!(
            block_on(deezer_add_to_playlist(
                "1".into(),
                vec!["2".into()],
                VpnMode::DirectOnly,
                None
            ))
            .unwrap_err(),
            EXPECTED
        );
        assert_eq!(
            block_on(deezer_remove_from_playlist(
                "1".into(),
                vec!["2".into()],
                VpnMode::DirectOnly,
                None
            ))
            .unwrap_err(),
            EXPECTED
        );
        assert_eq!(
            block_on(deezer_log_listen("1".into(), VpnMode::DirectOnly, None)).unwrap_err(),
            EXPECTED
        );
    }

    #[test]
    fn account_and_import_endpoints_route_via_split_router() {
        let cfg = endpoints();
        let router = SplitRouter::from_config(&cfg);
        for (url, expected) in [
            ("https://api.spotify.com/v1/me", RouteClass::EuProxy),
            (
                "https://api-partner.spotify.com/pathfinder/v2/query",
                RouteClass::EuProxy,
            ),
            (
                "https://open.spotify.com/playlist/37i9dQZF1DXbTxeAdrVG2l",
                RouteClass::EuProxy,
            ),
            (
                "https://api.music.apple.com/v1/catalog/us/playlists/pl.1",
                RouteClass::RfDirect,
            ),
            (
                "https://rss.applemarketingtools.com/api/v2/us/music/most-played/30/songs.json",
                RouteClass::RfDirect,
            ),
            ("https://listen.tidal.com/playlist/1", RouteClass::EuProxy),
            ("https://tidal.com/browse/album/1", RouteClass::EuProxy),
            (
                "https://music.amazon.de/playlists/B0DH4YKZRJ",
                RouteClass::EuProxy,
            ),
            (
                "https://music.amazon.com/user-playlists/abc",
                RouteClass::EuProxy,
            ),
            ("https://pipe.deezer.com/api", RouteClass::EuProxy),
            ("https://auth.deezer.com/login", RouteClass::EuProxy),
            ("https://media.deezer.com/v1/get_url", RouteClass::EuProxy),
            (
                "https://music.youtube.com/youtubei/v1/browse",
                RouteClass::EuProxy,
            ),
        ] {
            let decision = router.decide(url, VpnMode::Auto);
            assert_eq!(decision.route_class, expected, "{url}");
            assert_eq!(decision.via_proxy, expected == RouteClass::EuProxy, "{url}");
        }
        for group in [
            "spotify",
            "apple_music",
            "apple_charts",
            "tidal",
            "amazon_music",
            "deezer_media",
        ] {
            assert!(cfg.meta.contains_key(group), "missing meta.{group}");
        }
        let manifest_dir = Path::new(env!("CARGO_MANIFEST_DIR"));
        let repo_root = manifest_dir.ancestors().nth(3).expect("repository root");
        let config_bytes = std::fs::read(repo_root.join("config/endpoints_override.json")).unwrap();
        let assets_bytes =
            std::fs::read(repo_root.join("app/assets/endpoints_override.json")).unwrap();
        assert_eq!(
            config_bytes, assets_bytes,
            "app/assets copy must match config/endpoints_override.json"
        );
    }

    #[test]
    fn mic_fingerprint_pcm_json_accepts_pcm_and_rejects_invalid_buffers() {
        let sample_rate = 44_100u32;
        // Chromaprint needs several seconds of signal to emit sub-fingerprints.
        let samples = 5 * sample_rate as usize;
        let mut pcm = Vec::with_capacity(samples * 2);
        for index in 0..samples {
            let t = index as f32 / sample_rate as f32;
            let value = ((2.0 * std::f32::consts::PI * 440.0 * t).sin() * 9_000.0
                + (2.0 * std::f32::consts::PI * 880.0 * t).sin() * 4_000.0
                + (t * 1_234.0 * std::f32::consts::TAU).sin() * 3_000.0)
                .clamp(-32_767.0, 32_767.0) as i16;
            pcm.extend_from_slice(&value.to_le_bytes());
        }
        let json =
            block_on(mic_fingerprint_pcm_json(pcm.clone(), sample_rate)).expect("fingerprint");
        let value: Value = serde_json::from_str(&json).unwrap();
        assert!(value["fingerprint"]
            .as_str()
            .is_some_and(|fingerprint| !fingerprint.is_empty()));
        assert_eq!(value["duration_s"], 5);

        assert!(block_on(mic_fingerprint_pcm_json(Vec::new(), sample_rate)).is_err());
        assert!(block_on(mic_fingerprint_pcm_json(vec![0, 1, 2], sample_rate)).is_err());
        assert!(block_on(mic_fingerprint_pcm_json(pcm[..2048].to_vec(), sample_rate)).is_err());
        assert!(block_on(mic_fingerprint_pcm_json(pcm, 1_000)).is_err());
    }

    #[test]
    fn stream_expected_bytes_reads_clen_only_from_query() {
        assert_eq!(
            stream_expected_bytes(
                "https://rr1.example.test/videoplayback?expire=1&clen=4567890&mime=audio%2Fwebm"
            ),
            Some(4_567_890)
        );
        assert_eq!(
            stream_expected_bytes("https://x.test/a.mp3?clen=2"),
            Some(2)
        );
        assert_eq!(stream_expected_bytes("https://x.test/a.mp3?clen=1"), None);
        assert_eq!(
            stream_expected_bytes("https://x.test/a.mp3?xclen=100"),
            None
        );
        assert_eq!(stream_expected_bytes("https://x.test/a.mp3"), None);
        assert_eq!(stream_expected_bytes("clen=100"), None);
        assert_eq!(stream_expected_bytes("not a url"), None);
    }
}
