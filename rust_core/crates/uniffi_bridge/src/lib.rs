//! UniFFI bridge for the native Android client (Kotlin + Jetpack Compose + Media3).
//! Mirrors the Flutter-facing `core_api` surface over the same Rust crates.

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};

use core_models::{
    AudioStreamResult, CanonicalTrack, LocalScanReport, QualityProfile, RouteDecision, VpnMode,
    VpnStatus,
};
use network::{EndpointsConfig, NetworkClient, SplitRouter};
use plugin_traits::MusicSource;
use resolver::CascadeResolver;
use sources::{LosslessRelaySource, SoundCloudSource, YoutubeVideoFallback, YtmSource};
use vpn_engine::{resolve_singbox_binary, validate_loopback_only_config, VpnEngine, VpnSettings};

uniffi::setup_scaffolding!();

const EMBEDDED_ENDPOINTS: &str = include_str!("../../../../config/endpoints_override.json");
const USER_AGENT: &str = "OmniMusic/0.1 (Android native; +https://github.com/thodstein/OmniMusic)";

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum BridgeError {
    // Field is called `detail` (not `message`) because Kotlin's Throwable already defines
    // `message`; UniFFI otherwise generates a conflicting override in Kotlin 2.4+.
    #[error("{detail}")]
    Failure { detail: String },
}

fn bridge_err(message: impl Into<String>) -> BridgeError {
    BridgeError::Failure {
        detail: message.into(),
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct NativeTrack {
    pub id: String,
    pub title: String,
    pub artists: Vec<String>,
    pub album: Option<String>,
    pub duration_ms: u64,
    pub isrc: Option<String>,
    pub is_explicit: bool,
    pub cover_url: Option<String>,
    pub local_path: Option<String>,
    pub youtube_id: Option<String>,
    pub cue_start_ms: Option<u64>,
    pub cue_end_ms: Option<u64>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct NativeScanIssue {
    pub path: String,
    pub message: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct NativeScanReport {
    pub root: String,
    pub audio_files: u32,
    pub cue_sheets: u32,
    pub tracks: Vec<NativeTrack>,
    pub issues: Vec<NativeScanIssue>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct NativeStreamResult {
    pub url_or_path: String,
    pub codec: String,
    pub container: String,
    pub bitrate_kbps: u32,
    pub sample_rate_hz: u32,
    pub source_id: String,
    pub is_lossless: bool,
    pub expires_at_ms: Option<i64>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct NativeRouteDecision {
    pub host: String,
    pub route_class: String,
    pub via_proxy: bool,
    pub reason: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct NativeVpnStatus {
    pub state: String,
    pub mode: String,
    pub proxy_host: String,
    pub proxy_port: u16,
    pub active_node: Option<String>,
    pub latency_ms: Option<u32>,
    pub node_count: u32,
    pub last_error: Option<String>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct NativeVpnNode {
    pub id: String,
    pub label: String,
    pub protocol: String,
    pub host: String,
    pub port: u16,
    pub latency_ms: Option<u32>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct NativeCatalogResult {
    pub tracks: Vec<NativeTrack>,
    pub providers_ok: Vec<String>,
    pub provider_errors: Vec<String>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct NativeAutoEqModel {
    pub model_id: String,
    pub name: String,
    pub source: String,
    pub rig: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct NativeRadioStation {
    pub id: String,
    pub name: String,
    pub stream_url: String,
    pub country_code: String,
    pub codec: String,
    pub bitrate_kbps: u32,
    pub region_route: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct NativeWavePlan {
    pub tracks: Vec<NativeTrack>,
    pub reason: String,
}

#[derive(uniffi::Object)]
pub struct NativeCore;

impl Default for NativeCore {
    fn default() -> Self {
        Self::new()
    }
}

#[uniffi::export]
impl NativeCore {
    #[uniffi::constructor]
    pub fn new() -> Self {
        Self
    }

    pub fn core_version(&self) -> String {
        env!("CARGO_PKG_VERSION").to_string()
    }

    pub fn scan_local_library(&self, root: String) -> Result<NativeScanReport, BridgeError> {
        let path = Path::new(&root);
        if !path.exists() {
            return Err(bridge_err(format!("folder does not exist: {root}")));
        }
        Ok(map_scan_report(sources::scan_directory(path)))
    }

    pub fn search_ytm(
        &self,
        query: String,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<Vec<NativeTrack>, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let source = YtmSource::with_base_url(client, ytm_base_url());
        let tracks = block_on(source.search_tracks(&query, limit.max(1) as usize))
            .map_err(|e| bridge_err(e.to_string()))?;
        Ok(tracks.into_iter().map(map_track).collect())
    }

    pub fn resolve_ytm(
        &self,
        video_id: String,
        mode: String,
        socks_port: Option<u16>,
        max_bitrate_kbps: Option<u32>,
    ) -> Result<NativeStreamResult, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let source = YtmSource::with_base_url(client, ytm_base_url());
        let quality = QualityProfile {
            prefer_lossless: true,
            max_bitrate_kbps,
            allow_video_fallback: true,
        };
        let stream = block_on(source.resolve_video(&video_id, &quality))
            .map_err(|e| bridge_err(e.to_string()))?;
        Ok(map_stream(stream))
    }

    pub fn classify_route(&self, host_or_url: String, mode: String) -> NativeRouteDecision {
        let mode = parse_mode(&mode).unwrap_or(VpnMode::Auto);
        let decision = router().decide(&host_or_url, mode);
        map_route(decision)
    }

    pub fn vpn_validate_config(&self, json_config: String) -> Result<(), BridgeError> {
        let value: serde_json::Value = serde_json::from_str(&json_config)
            .map_err(|e| bridge_err(format!("invalid JSON: {e}")))?;
        validate_loopback_only_config(&value).map_err(|e| bridge_err(e.to_string()))
    }

    pub fn vpn_initialize(&self, binary_path: String) -> Result<NativeVpnStatus, BridgeError> {
        ensure_engine(Some(binary_path)).map(|e| map_vpn_status(&e.status()))
    }

    pub fn vpn_start(
        &self,
        mode: String,
        port: u16,
        node_payload: Option<String>,
    ) -> Result<NativeVpnStatus, BridgeError> {
        let mode = parse_mode(&mode)?;
        let engine = ensure_engine(None)?;
        let status = block_on(engine.start(mode, port, node_payload.as_deref()))
            .map_err(|e| bridge_err(e.to_string()))?;
        Ok(map_vpn_status(&status))
    }

    pub fn vpn_stop(&self) -> Result<NativeVpnStatus, BridgeError> {
        let engine = ensure_engine(None)?;
        let status = block_on(engine.stop()).map_err(|e| bridge_err(e.to_string()))?;
        Ok(map_vpn_status(&status))
    }

    pub fn vpn_status(&self) -> NativeVpnStatus {
        let guard = vpn_slot().lock().unwrap_or_else(|e| e.into_inner());
        let status = guard
            .as_ref()
            .map(|engine| engine.status())
            .unwrap_or_else(default_vpn_status);
        map_vpn_status(&status)
    }

    pub fn vpn_set_nodes(&self, payload: String) -> Result<Vec<NativeVpnNode>, BridgeError> {
        let engine = ensure_engine(None)?;
        let nodes = engine
            .set_nodes(&payload)
            .map_err(|e| bridge_err(e.to_string()))?;
        Ok(nodes.into_iter().map(map_node).collect())
    }

    pub fn vpn_refresh_nodes(
        &self,
        subscription_url: String,
    ) -> Result<Vec<NativeVpnNode>, BridgeError> {
        let engine = ensure_engine(None)?;
        let nodes = block_on(engine.refresh_nodes(&subscription_url))
            .map_err(|e| bridge_err(e.to_string()))?;
        Ok(nodes.into_iter().map(map_node).collect())
    }

    pub fn vpn_select_fastest_node(&self) -> Result<Option<NativeVpnNode>, BridgeError> {
        let engine = ensure_engine(None)?;
        let node = engine
            .select_fastest_node()
            .map_err(|e| bridge_err(e.to_string()))?;
        Ok(node.map(map_node))
    }

    /// Aggregated keyless catalog search (Deezer + iTunes + MusicBrainz + YTM).
    pub fn search_catalog(
        &self,
        query: String,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<NativeCatalogResult, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let cfg = endpoints();
        let aggregator = meta_aggregator::MetaAggregator::new(client, cfg);
        let result = block_on(aggregator.search(&query, limit));
        Ok(NativeCatalogResult {
            tracks: result.tracks.into_iter().map(map_track).collect(),
            providers_ok: result.providers_ok,
            provider_errors: result.provider_errors,
        })
    }

    /// Resolves a canonical track through the audio cascade (relays, YTM, video fallback,
    /// SoundCloud, Bandcamp) with Smart Replace.
    #[allow(clippy::too_many_arguments)]
    pub fn resolve_catalog_track(
        &self,
        title: String,
        artists: Vec<String>,
        album: Option<String>,
        duration_ms: u64,
        isrc: Option<String>,
        youtube_id: Option<String>,
        mode: String,
        socks_port: Option<u16>,
        max_bitrate_kbps: Option<u32>,
    ) -> Result<NativeStreamResult, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let cfg = endpoints();
        let ytm_base = ytm_base_url();
        let mut cascade_sources: Vec<Arc<dyn MusicSource>> = Vec::new();
        for relay in sources::parse_relay_endpoints(cfg) {
            cascade_sources.push(Arc::new(LosslessRelaySource::new(client.clone(), relay)));
        }
        cascade_sources.push(Arc::new(YtmSource::with_base_url(
            client.clone(),
            ytm_base.clone(),
        )));
        let sb_base = cfg
            .meta
            .get("sponsorblock")
            .map(|g| g.base_url.clone())
            .filter(|s| !s.is_empty());
        cascade_sources.push(Arc::new(YoutubeVideoFallback::new(
            client.clone(),
            ytm_base,
            sb_base,
            vec!["music_offtopic".into(), "intro".into(), "outro".into()],
        )));
        cascade_sources.push(Arc::new(SoundCloudSource::new(client.clone())));
        let bc = cfg
            .audio
            .pointer("/ru_sources/bandcamp/base_url")
            .and_then(serde_json::Value::as_str)
            .unwrap_or("https://bandcamp.com");
        cascade_sources.push(Arc::new(sources::BandcampSource::new(client, bc)));
        let cascade = CascadeResolver::new(cascade_sources);
        let mut track = CanonicalTrack::new(title, artists);
        track.album = album;
        track.duration_ms = duration_ms;
        track.isrc = isrc;
        if let Some(id) = youtube_id.filter(|s| !s.trim().is_empty()) {
            track.source_hints.insert("youtube".into(), id);
        }
        let quality = QualityProfile {
            prefer_lossless: true,
            max_bitrate_kbps,
            allow_video_fallback: true,
        };
        let resolved = block_on(cascade.resolve_with_smart_replace(&track, &quality))
            .map_err(|e| bridge_err(e.to_string()))?;
        Ok(map_stream(resolved.stream))
    }

    /// Searches the bundled AutoEQ 5000+ model index.
    pub fn autoeq_search(&self, query: String, limit: u32) -> Vec<NativeAutoEqModel> {
        dsp::search_autoeq(&query, limit.max(1) as usize)
            .into_iter()
            .map(|m| NativeAutoEqModel {
                model_id: m.model_id,
                name: m.name,
                source: m.source,
                rig: m.rig,
            })
            .collect()
    }

    /// Builds libmpv audio filter string from a JSON-serialized DspConfig.
    pub fn build_dsp_filter(&self, config_json: String) -> Result<String, BridgeError> {
        let config: core_models::DspConfig =
            serde_json::from_str(&config_json).map_err(|e| bridge_err(e.to_string()))?;
        Ok(dsp::build_mpv_audio_filter(&config))
    }

    /// Searches Radio Browser live catalog through SRV/mirror rotation.
    pub fn search_radio(
        &self,
        query: String,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<Vec<NativeRadioStation>, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let cfg = endpoints();
        let engine = radio_engine::RadioEngine::new(client, cfg);
        let stations = block_on(engine.search_stations(&query, None, None, limit))
            .map_err(|e| bridge_err(e.to_string()))?;
        Ok(stations.into_iter().map(map_radio_station).collect())
    }

    /// Fetches lyrics via LRCLIB -> NetEase -> YTM and returns JSON of core LyricsBundle.
    #[allow(clippy::too_many_arguments)]
    pub fn fetch_lyrics(
        &self,
        title: String,
        artists: Vec<String>,
        album: Option<String>,
        duration_ms: u64,
        youtube_id: Option<String>,
        translate_to: Option<String>,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let cfg = endpoints().clone();
        let cascade = lyrics::LyricsCascade::from_config(client, &cfg);
        let mut track = CanonicalTrack::new(title, artists);
        track.album = album;
        track.duration_ms = duration_ms;
        if let Some(id) = youtube_id.filter(|s| !s.trim().is_empty()) {
            track.source_hints.insert("youtube".into(), id);
        }
        let bundle = block_on(cascade.fetch(&track, translate_to.as_deref()));
        serde_json::to_string(&bundle).map_err(|e| bridge_err(e.to_string()))
    }

    // ---- Sprint 2-7 native parity ---------------------------------------------------------

    /// Default DSP configuration serialized as JSON (consumed by the native client).
    pub fn dsp_default_config_json(&self) -> String {
        serde_json::to_string(&core_models::DspConfig::default())
            .unwrap_or_else(|_| "{}".to_string())
    }

    /// Builds mpv key=value properties from a JSON-serialized DSP configuration.
    pub fn dsp_build_properties_json(
        &self,
        config_json: String,
    ) -> Result<Vec<String>, BridgeError> {
        let config: core_models::DspConfig =
            serde_json::from_str(&config_json).map_err(|e| bridge_err(e.to_string()))?;
        Ok(dsp::build_mpv_property_list(&config))
    }

    /// Parses a downloaded AutoEQ ParametricEQ.txt profile into JSON.
    pub fn autoeq_parse_profile_json(
        &self,
        model_id: String,
        text: String,
    ) -> Result<String, BridgeError> {
        let profile = dsp::parse_autoeq_profile(&model_id, &text);
        serde_json::to_string(&profile).map_err(|e| bridge_err(e.to_string()))
    }

    /// Fetches an AutoEQ ParametricEQ.txt profile through the active route.
    pub fn autoeq_fetch_profile_json(
        &self,
        model_id: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let url = dsp::autoeq_profile_url(&model_id);
        let text = block_on(client.get_text(&url, &std::collections::HashMap::new()))
            .map_err(|e| bridge_err(e.to_string()))?;
        let profile = dsp::parse_autoeq_profile(&model_id, &text);
        serde_json::to_string(&profile).map_err(|e| bridge_err(e.to_string()))
    }

    /// Lyrics Search through LRCLIB (finds tracks by a line of lyrics).
    pub fn lyrics_search(
        &self,
        query: String,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<Vec<NativeTrack>, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let source =
            lyrics::LrclibSearchSource::new(client, base_for("lrclib", "https://lrclib.net"));
        let filter = core_models::SearchFilter {
            limit: limit.max(1),
            include_explicit: true,
            country: None,
        };
        let tracks =
            block_on(source.search(&query, &filter)).map_err(|e| bridge_err(e.to_string()))?;
        Ok(tracks.into_iter().map(map_track).collect())
    }

    /// Parses LRC text into synchronized lines serialized as JSON.
    pub fn lyrics_parse_lrc_json(&self, text: String) -> String {
        serde_json::to_string(&lyrics::parse_lrc(&text)).unwrap_or_else(|_| "[]".to_string())
    }

    /// Generates an offline "My Wave" plan from scanned local tracks and preference ids.
    pub fn wave_generate_local(
        &self,
        tracks: Vec<NativeTrack>,
        favorite_ids: Vec<String>,
        recent_ids: Vec<String>,
        discovery_ratio: Option<f32>,
    ) -> Result<NativeWavePlan, BridgeError> {
        let candidates: Vec<CanonicalTrack> = tracks.into_iter().map(native_to_canonical).collect();
        let now = core_models::now_ms();
        let mut profile = core_models::TasteProfile {
            weights: std::collections::HashMap::new(),
            updated_at_ms: now,
        };
        for id in &favorite_ids {
            wave_engine::add_taste_weight(&mut profile, &format!("track:{id}"), 2.5, now);
        }
        for id in &recent_ids {
            wave_engine::add_taste_weight(&mut profile, &format!("track:{id}"), 0.5, now);
        }
        for track in &candidates {
            if favorite_ids.iter().any(|id| id == &track.id) {
                for artist in &track.artists {
                    wave_engine::add_taste_weight(
                        &mut profile,
                        &format!("artist:{}", artist.to_lowercase()),
                        1.5,
                        now,
                    );
                }
            }
        }
        let mut config = core_models::WaveConfig::default();
        if let Some(ratio) = discovery_ratio {
            config.discovery_ratio = ratio.clamp(0.0, 1.0);
        }
        let mut history = Vec::new();
        for (index, id) in recent_ids.iter().enumerate() {
            history.push(core_models::PlaybackHistoryEvent {
                track_id: id.clone(),
                started_at_ms: now.saturating_sub((index as i64 + 1) * 60_000),
                ms_played: 60_000,
                completed: false,
                skipped_early: false,
                context: "native".into(),
            });
        }
        let plan = wave_engine::generate_wave(&config, &candidates, &profile, &history, &[], now);
        Ok(NativeWavePlan {
            tracks: plan.tracks.into_iter().map(map_track).collect(),
            reason: plan.reason,
        })
    }

    /// Resolves a playlist URL (`.m3u/.pls/.xspf`) to its final stream URL.
    pub fn radio_resolve_playlist(
        &self,
        url: String,
        region_route: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let route = parse_region_route(&region_route)?;
        let mode = radio_engine::route_mode_for_station(route, parse_mode(&mode)?);
        let client = make_client(mode, socks_port)?;
        let engine = radio_engine::RadioEngine::new(client, endpoints());
        block_on(engine.resolve_playlist_url(&url)).map_err(|e| bridge_err(e.to_string()))
    }

    /// Parses raw ICY metadata headers/body into a JSON event.
    pub fn radio_parse_icy_json(&self, raw: String, station_name: Option<String>) -> String {
        let event = radio_engine::parse_icy_metadata_with_station(&raw, station_name.as_deref());
        serde_json::to_string(&event).unwrap_or_else(|_| "{}".to_string())
    }

    /// Parses an m3u/pls/xspf playlist body into its final stream URL.
    pub fn radio_parse_playlist(
        &self,
        content: String,
        base_url: Option<String>,
    ) -> Result<String, BridgeError> {
        radio_engine::parse_playlist(&content, base_url.as_deref())
            .map_err(|e| bridge_err(e.to_string()))
    }

    /// Starts recording a radio stream without re-encoding. Returns immediately; poll status.
    #[allow(clippy::too_many_arguments)]
    pub fn radio_recording_start(
        &self,
        station_id: String,
        output_directory: String,
        stream_url: String,
        station_name: Option<String>,
        region_route: String,
        mode: String,
        socks_port: Option<u16>,
        split_by_track: bool,
    ) -> Result<(), BridgeError> {
        let route = parse_region_route(&region_route)?;
        let mode = radio_engine::route_mode_for_station(route, parse_mode(&mode)?);
        let client = make_client(mode, socks_port)?;
        let engine = Arc::new(radio_engine::RadioEngine::new(client, endpoints()));
        let config = core_models::StreamRecordingConfig {
            station_id: station_id.clone(),
            output_directory,
            split_by_track,
        };
        block_on(engine.start_recording(config, stream_url, station_name))
            .map_err(|e| bridge_err(e.to_string()))?;
        recording_engines()
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .insert(station_id, engine);
        Ok(())
    }

    /// Stops an active radio recording and returns the output path.
    pub fn radio_recording_stop(&self, station_id: String) -> Result<String, BridgeError> {
        let engine = recording_engines()
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .remove(&station_id)
            .ok_or_else(|| bridge_err(format!("no active recording for {station_id}")))?;
        engine
            .stop_recording(&station_id)
            .map_err(|e| bridge_err(e.to_string()))
    }

    /// Current recording status serialized as JSON (`null` when idle).
    pub fn radio_recording_status_json(&self, station_id: String) -> String {
        let engines = recording_engines()
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let status = engines
            .get(&station_id)
            .and_then(|engine| engine.recording_status(&station_id));
        serde_json::to_string(&status).unwrap_or_else(|_| "null".to_string())
    }

    /// Resolves a catalog query and downloads the first match into `output_directory`.
    #[allow(clippy::too_many_arguments)]
    pub fn download_catalog_track(
        &self,
        title: String,
        artists: Vec<String>,
        album: Option<String>,
        duration_ms: u64,
        youtube_id: Option<String>,
        output_directory: String,
        format: String,
        max_bitrate_kbps: Option<u32>,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let cfg = endpoints();
        let normalized_format = format.trim().to_ascii_lowercase();
        let allow_video = !matches!(normalized_format.as_str(), "opus" | "mp3" | "aac" | "m4a");
        let cascade = build_cascade(client.clone(), cfg, allow_video);
        let mut track = CanonicalTrack::new(title, artists);
        track.album = album;
        track.duration_ms = duration_ms;
        if let Some(id) = youtube_id.filter(|s| !s.trim().is_empty()) {
            track.source_hints.insert("youtube".into(), id);
        }
        let quality = QualityProfile {
            prefer_lossless: matches!(normalized_format.as_str(), "" | "auto" | "flac"),
            max_bitrate_kbps,
            allow_video_fallback: allow_video,
        };
        let resolved = block_on(cascade.resolve_with_smart_replace(&track, &quality))
            .map_err(|e| bridge_err(e.to_string()))?;
        let request = core_models::DownloadRequest {
            track,
            output_directory,
            format: normalized_format,
            max_bitrate_kbps,
            embed_cover: true,
            save_lrc: true,
            lrc_text: None,
            index: 0,
        };
        let downloader = downloader::Downloader::new(client);
        let outcome = block_on(downloader.download(&request, &resolved.stream))
            .map_err(|e| bridge_err(e.to_string()))?;
        serde_json::to_string(&outcome).map_err(|e| bridge_err(e.to_string()))
    }

    /// Scans download/cache/recording directories under `root` and returns JSON storage report.
    pub fn storage_scan_json(&self, root: String, quota_bytes: u64) -> String {
        let report = downloader::scan_storage(Path::new(&root), quota_bytes);
        serde_json::to_string(&report).unwrap_or_else(|_| "{}".to_string())
    }

    /// Removes least-recently-used files above the quota and returns removed paths.
    pub fn storage_prune_lru(&self, root: String, quota_bytes: u64) -> Vec<String> {
        downloader::prune_lru(Path::new(&root), quota_bytes)
    }

    /// Fetches an AmDm chord sheet via search and returns JSON.
    pub fn chords_fetch_amdm_json(
        &self,
        query: String,
        base_url: Option<String>,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let base = base_url
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| base_for("chords", "https://amdm.ru"));
        let sheet = block_on(chords_provider::fetch_amdm(&client, &base, &query))
            .map_err(|e| bridge_err(e.to_string()))?;
        serde_json::to_string(&sheet).map_err(|e| bridge_err(e.to_string()))
    }

    /// Parses plain chord text into JSON.
    pub fn chords_parse_json(&self, input: String, source: String) -> String {
        let sheet = chords_provider::parse_chord_sheet(&input, &source);
        serde_json::to_string(&sheet).unwrap_or_else(|_| "{}".to_string())
    }

    /// Transposes a JSON chord sheet by semitones.
    pub fn chords_transpose_json(
        &self,
        sheet_json: String,
        semitones: i32,
    ) -> Result<String, BridgeError> {
        let sheet: core_models::ChordSheet =
            serde_json::from_str(&sheet_json).map_err(|e| bridge_err(e.to_string()))?;
        let transposed = chords_provider::transpose_sheet(&sheet, semitones);
        serde_json::to_string(&transposed).map_err(|e| bridge_err(e.to_string()))
    }

    /// Parses pasted playlist text into a JSON import parse result.
    pub fn import_parse_json(&self, input: String, source_hint: Option<String>) -> String {
        let parsed = sources::parse_import_input(&input, source_hint.as_deref());
        serde_json::to_string(&parsed).unwrap_or_else(|_| "{}".to_string())
    }

    /// Parses a public music deep link into JSON metadata.
    pub fn deep_link_parse_json(&self, url: String) -> Option<String> {
        let link = sources::parse_deep_link(&url)?;
        let value = serde_json::json!({
            "service": link.service,
            "kind": link.kind,
            "id": link.id,
        });
        serde_json::to_string(&value).ok()
    }

    /// Argon2id + AES-256-GCM backup encryption (returns envelope JSON).
    pub fn backup_encrypt(
        &self,
        password: String,
        plaintext: String,
    ) -> Result<String, BridgeError> {
        sync_engine::encrypt_backup(&password, plaintext.as_bytes())
            .map_err(|e| bridge_err(e.to_string()))
    }

    /// Decrypts an OmniMusic backup envelope JSON.
    pub fn backup_decrypt(
        &self,
        password: String,
        envelope_json: String,
    ) -> Result<String, BridgeError> {
        let bytes = sync_engine::decrypt_backup(&password, &envelope_json)
            .map_err(|e| bridge_err(e.to_string()))?;
        String::from_utf8(bytes).map_err(|e| bridge_err(e.to_string()))
    }

    /// Checks for updates through `latest.json` or GitHub Releases and returns JSON.
    pub fn updater_check_json(
        &self,
        repo: String,
        manifest_url: Option<String>,
        current_version: String,
        platform: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let manifest = manifest_url
            .filter(|s| !s.trim().is_empty())
            .or_else(|| extra_str("updater", "manifest_url"));
        let mut manifest_error = String::new();
        if let Some(url) = manifest {
            match block_on(updater::check_from_manifest(
                &client,
                &url,
                &current_version,
                &platform,
            )) {
                Ok(check) => {
                    return serde_json::to_string(&check).map_err(|e| bridge_err(e.to_string()));
                }
                Err(err) => manifest_error = err,
            }
        }
        let check = block_on(updater::check_github_release(
            &client,
            &repo,
            &current_version,
            &platform,
        ))
        .map_err(|e| {
            bridge_err(if manifest_error.is_empty() {
                e
            } else {
                format!("manifest: {manifest_error}; github: {e}")
            })
        })?;
        serde_json::to_string(&check).map_err(|e| bridge_err(e.to_string()))
    }
}

fn base_for(group: &str, fallback: &str) -> String {
    endpoints()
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
        .trim_end_matches('/')
        .to_string()
}

fn extra_str(group: &str, key: &str) -> Option<String> {
    endpoints()
        .meta
        .get(group)
        .and_then(|g| g.extra.get(key))
        .and_then(serde_json::Value::as_str)
        .map(ToOwned::to_owned)
}

fn parse_region_route(raw: &str) -> Result<core_models::RegionRoute, BridgeError> {
    match raw.trim().to_ascii_lowercase().as_str() {
        "directrf" | "direct_rf" | "direct-rf" => Ok(core_models::RegionRoute::DirectRf),
        "proxyeu" | "proxy_eu" | "proxy-eu" => Ok(core_models::RegionRoute::ProxyEu),
        "auto" | "" => Ok(core_models::RegionRoute::Auto),
        other => Err(bridge_err(format!("unknown region route: {other}"))),
    }
}

fn native_to_canonical(track: NativeTrack) -> CanonicalTrack {
    let mut canonical = CanonicalTrack::new(track.title, track.artists);
    canonical.id = track.id;
    canonical.album = track.album;
    canonical.duration_ms = track.duration_ms;
    canonical.isrc = track.isrc;
    canonical.is_explicit = track.is_explicit;
    canonical.cover_url = track.cover_url;
    canonical.local_path = track.local_path;
    if let Some(id) = track.youtube_id.filter(|s| !s.trim().is_empty()) {
        canonical.source_hints.insert("youtube".into(), id);
    }
    if track.cue_start_ms.is_some() || track.cue_end_ms.is_some() {
        canonical.cue = Some(core_models::CueSlice {
            cue_path: String::new(),
            track_number: 0,
            index00_ms: 0,
            index01_ms: track.cue_start_ms.unwrap_or(0),
            end_ms: track.cue_end_ms,
            file_name: String::new(),
        });
    }
    canonical
}

fn build_cascade(
    client: NetworkClient,
    cfg: &EndpointsConfig,
    allow_video: bool,
) -> CascadeResolver {
    let mut cascade_sources: Vec<Arc<dyn MusicSource>> = Vec::new();
    for relay in sources::parse_relay_endpoints(cfg) {
        cascade_sources.push(Arc::new(LosslessRelaySource::new(client.clone(), relay)));
    }
    let ytm_base = base_for("ytm", "https://music.youtube.com");
    cascade_sources.push(Arc::new(YtmSource::with_base_url(
        client.clone(),
        ytm_base.clone(),
    )));
    if allow_video {
        let video_enabled = cfg
            .audio
            .pointer("/yt_video_fallback/enabled")
            .and_then(serde_json::Value::as_bool)
            .unwrap_or(true);
        if video_enabled {
            let sb_base = cfg
                .meta
                .get("sponsorblock")
                .map(|g| g.base_url.clone())
                .filter(|s| !s.is_empty());
            cascade_sources.push(Arc::new(YoutubeVideoFallback::new(
                client.clone(),
                ytm_base,
                sb_base,
                vec!["music_offtopic".into(), "intro".into(), "outro".into()],
            )));
        }
    }
    cascade_sources.push(Arc::new(SoundCloudSource::new(client.clone())));
    let bc = cfg
        .audio
        .pointer("/ru_sources/bandcamp/base_url")
        .and_then(serde_json::Value::as_str)
        .unwrap_or("https://bandcamp.com");
    cascade_sources.push(Arc::new(sources::BandcampSource::new(client, bc)));
    CascadeResolver::new(cascade_sources)
}

fn recording_engines(
) -> &'static Mutex<std::collections::HashMap<String, Arc<radio_engine::RadioEngine>>> {
    static ENGINES: OnceLock<
        Mutex<std::collections::HashMap<String, Arc<radio_engine::RadioEngine>>>,
    > = OnceLock::new();
    ENGINES.get_or_init(|| Mutex::new(std::collections::HashMap::new()))
}

fn runtime() -> &'static tokio::runtime::Runtime {
    static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RT.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("omnimusic-uniffi")
            .enable_all()
            .build()
            .expect("create UniFFI tokio runtime")
    })
}

fn block_on<F: std::future::Future>(future: F) -> F::Output {
    runtime().block_on(future)
}

fn endpoints() -> &'static EndpointsConfig {
    static CONFIG: OnceLock<EndpointsConfig> = OnceLock::new();
    CONFIG.get_or_init(|| {
        EndpointsConfig::from_json(EMBEDDED_ENDPOINTS)
            .expect("embedded endpoints_override.json is valid")
    })
}

fn router() -> SplitRouter {
    SplitRouter::from_config(endpoints())
}

fn ytm_base_url() -> String {
    endpoints()
        .meta
        .get("ytm")
        .map(|g| g.base_url.clone())
        .unwrap_or_else(|| "https://music.youtube.com".to_string())
}

fn make_client(mode: VpnMode, socks_port: Option<u16>) -> Result<NetworkClient, BridgeError> {
    let port = match (mode, socks_port) {
        (VpnMode::DirectOnly, _) | (_, None) => None,
        (_, Some(0)) => return Err(bridge_err("SOCKS port must not be 0")),
        (_, Some(p)) => Some(p),
    };
    NetworkClient::new(mode, port, router(), USER_AGENT).map_err(|e| bridge_err(e.to_string()))
}

fn parse_mode(mode: &str) -> Result<VpnMode, BridgeError> {
    match mode.trim().to_ascii_lowercase().as_str() {
        "auto" => Ok(VpnMode::Auto),
        "vpn_only" | "vpnonly" | "vpn-only" => Ok(VpnMode::VpnOnly),
        "direct_only" | "directonly" | "direct-only" => Ok(VpnMode::DirectOnly),
        other => Err(bridge_err(format!("unknown VPN mode: {other}"))),
    }
}

fn mode_str(mode: VpnMode) -> &'static str {
    match mode {
        VpnMode::Auto => "auto",
        VpnMode::VpnOnly => "vpn_only",
        VpnMode::DirectOnly => "direct_only",
    }
}

fn vpn_slot() -> &'static Mutex<Option<Arc<VpnEngine>>> {
    static VPN: OnceLock<Mutex<Option<Arc<VpnEngine>>>> = OnceLock::new();
    VPN.get_or_init(|| Mutex::new(None))
}

fn ensure_engine(binary_path: Option<String>) -> Result<Arc<VpnEngine>, BridgeError> {
    let mut slot = vpn_slot().lock().unwrap_or_else(|e| e.into_inner());
    if let Some(path) = binary_path {
        let path = PathBuf::from(path);
        if !path.is_file() {
            return Err(bridge_err(format!(
                "sing-box binary not found at {}",
                path.display()
            )));
        }
        let engine = Arc::new(VpnEngine::new(path, VpnSettings::default()));
        *slot = Some(engine.clone());
        return Ok(engine);
    }
    if let Some(existing) = slot.as_ref() {
        return Ok(existing.clone());
    }
    let binary = resolve_singbox_binary()
        .ok_or_else(|| bridge_err("sing-box binary not found; call vpnInitialize first"))?;
    let engine = Arc::new(VpnEngine::new(binary, VpnSettings::default()));
    *slot = Some(engine.clone());
    Ok(engine)
}

fn default_vpn_status() -> VpnStatus {
    VpnStatus {
        state: core_models::VpnState::Stopped,
        mode: VpnMode::Auto,
        proxy_host: "127.0.0.1".into(),
        proxy_port: 0,
        active_node: None,
        latency_ms: None,
        node_count: 0,
        last_error: None,
    }
}

fn map_track(t: CanonicalTrack) -> NativeTrack {
    let youtube_id = t.source_hints.get("youtube").cloned();
    let (cue_start_ms, cue_end_ms) = t
        .cue
        .as_ref()
        .map(|c| (Some(c.index01_ms), c.end_ms))
        .unwrap_or((None, None));
    NativeTrack {
        id: t.id,
        title: t.title,
        artists: t.artists,
        album: t.album,
        duration_ms: t.duration_ms,
        isrc: t.isrc,
        is_explicit: t.is_explicit,
        cover_url: t.cover_url,
        local_path: t.local_path,
        youtube_id,
        cue_start_ms,
        cue_end_ms,
    }
}

fn map_scan_report(r: LocalScanReport) -> NativeScanReport {
    NativeScanReport {
        root: r.root,
        audio_files: r.audio_files as u32,
        cue_sheets: r.cue_sheets as u32,
        tracks: r.tracks.into_iter().map(map_track).collect(),
        issues: r
            .issues
            .into_iter()
            .map(|i| NativeScanIssue {
                path: i.path,
                message: i.message,
            })
            .collect(),
    }
}

fn map_stream(s: AudioStreamResult) -> NativeStreamResult {
    NativeStreamResult {
        url_or_path: s.url_or_path,
        codec: s.codec.as_str().to_string(),
        container: s.container,
        bitrate_kbps: s.bitrate_kbps,
        sample_rate_hz: s.sample_rate_hz,
        source_id: s.source_id,
        is_lossless: s.is_lossless,
        expires_at_ms: s.expires_at_ms,
    }
}

fn map_route(d: RouteDecision) -> NativeRouteDecision {
    NativeRouteDecision {
        host: d.host,
        route_class: match d.route_class {
            core_models::RouteClass::RfDirect => "rf_direct",
            core_models::RouteClass::EuProxy => "eu_proxy",
            core_models::RouteClass::DirectGlobal => "direct_global",
        }
        .to_string(),
        via_proxy: d.via_proxy,
        reason: d.reason,
    }
}

fn map_vpn_status(s: &VpnStatus) -> NativeVpnStatus {
    NativeVpnStatus {
        state: match s.state {
            core_models::VpnState::Stopped => "stopped",
            core_models::VpnState::Starting => "starting",
            core_models::VpnState::Running => "running",
            core_models::VpnState::Error => "error",
        }
        .to_string(),
        mode: mode_str(s.mode).to_string(),
        proxy_host: s.proxy_host.clone(),
        proxy_port: s.proxy_port,
        active_node: s.active_node.clone(),
        latency_ms: s.latency_ms,
        node_count: s.node_count as u32,
        last_error: s.last_error.clone(),
    }
}

fn map_radio_station(s: core_models::RadioStation) -> NativeRadioStation {
    NativeRadioStation {
        id: s.id,
        name: s.name,
        stream_url: s.stream_url,
        country_code: s.country_code,
        codec: s.codec,
        bitrate_kbps: s.bitrate_kbps,
        region_route: match s.region_route {
            core_models::RegionRoute::DirectRf => "DirectRF",
            core_models::RegionRoute::ProxyEu => "ProxyEU",
            core_models::RegionRoute::Auto => "Auto",
        }
        .to_string(),
    }
}

fn map_node(n: core_models::VpnNodeSummary) -> NativeVpnNode {
    NativeVpnNode {
        id: n.id,
        label: n.label,
        protocol: n.protocol,
        host: n.host,
        port: n.port,
        latency_ms: n.latency_ms,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn native_bridge_maps_version_and_routes() {
        let core = NativeCore::new();
        assert_eq!(core.core_version(), env!("CARGO_PKG_VERSION"));
        let d = core.classify_route("https://music.youtube.com".into(), "auto".into());
        assert_eq!(d.route_class, "eu_proxy");
        assert!(d.via_proxy);
        let rf = core.classify_route("https://vk.com".into(), "auto".into());
        assert_eq!(rf.route_class, "rf_direct");
        assert!(!rf.via_proxy);
    }

    #[test]
    fn native_bridge_rejects_bad_mode_and_cwd() {
        let core = NativeCore::new();
        assert!(core
            .search_ytm("x".into(), 1, "bogus".into(), None)
            .is_err());
        assert!(core
            .scan_local_library("definitely-missing-dir".into())
            .is_err());
        assert!(core
            .vpn_validate_config(
                r#"{"inbounds":[{"type":"tun","tag":"t"}],"outbounds":[{"type":"direct","tag":"direct"}]}"#
                    .into()
            )
            .is_err());
    }

    #[test]
    fn native_scan_maps_tracks() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("not_audio.txt"), b"x").unwrap();
        let core = NativeCore::new();
        let report = core
            .scan_local_library(dir.path().to_string_lossy().to_string())
            .unwrap();
        assert_eq!(report.audio_files, 0);
        assert!(report.tracks.is_empty());
    }
}
