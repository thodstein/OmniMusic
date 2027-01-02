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
use sources::{
    export_opml, export_playlist, export_radio_m3u, parse_opml, PodcastClient, YtmSource,
};
use trackers::{LastFmClient, ListenBrainzClient, ScrobbleTrack};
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

#[derive(Debug, Clone, uniffi::Record, serde::Serialize)]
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
    /// Source identifiers from the Rust cascade (for example `youtube`, `deezer`, `qobuz`,
    /// `monochrome`, `jiosaavn`). Never contains stream URLs.
    pub source_hints: std::collections::HashMap<String, String>,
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
    /// HTTP request headers required by the stream host (for example the InnerTube client
    /// User-Agent bound to the signed `googlevideo` URL). Never logged or persisted.
    pub headers: std::collections::HashMap<String, String>,
    /// SponsorBlock non-music segments to skip during playback (may be empty).
    pub sponsorblock_skip_ranges: Vec<NativeTimeRange>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct NativeTimeRange {
    pub start_ms: u64,
    pub end_ms: u64,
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
        let scope = format!("{mode:?}:{socks_port:?}");
        let cache_key = sources::ytm::ytm_cache_key(&video_id, max_bitrate_kbps, &scope);
        if let Some(hit) = core_models::stream_cache::get(&cache_key) {
            return Ok(map_stream(hit));
        }
        let client = make_client(mode, socks_port)?;
        let source = YtmSource::with_base_url(client, ytm_base_url());
        let quality = QualityProfile {
            prefer_lossless: true,
            max_bitrate_kbps,
            allow_video_fallback: true,
        };
        let stream = block_on(source.resolve_video(&video_id, &quality))
            .map_err(|e| bridge_err(e.to_string()))?;
        core_models::stream_cache::put(cache_key, &stream);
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
        // A VPN node changes the egress IP: retry sources that were cooling down after a block.
        sources::ytm::reset_ytm_egress_cooldown();
        sources::soundcloud::reset_soundcloud_egress_cooldown();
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

    /// Aggregated catalog search through the shared core cascade (Deezer/iTunes/MusicBrainz,
    /// configured full-track sources and YTM) with deduplication, ranking and result limit.
    pub fn search_catalog(
        &self,
        query: String,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<NativeCatalogResult, BridgeError> {
        let mode = parse_mode(&mode)?;
        let response = block_on(core_api::api::catalog_search(
            query, limit, mode, socks_port, true,
        ))
        .map_err(bridge_err)?;
        Ok(NativeCatalogResult {
            tracks: response.tracks.into_iter().map(map_track).collect(),
            providers_ok: response.providers_ok,
            provider_errors: response.provider_errors,
        })
    }

    /// Resolves a canonical track through the shared audio cascade (configured full-track
    /// sources, relays, YTM, video fallback, SoundCloud, Bandcamp, JioSaavn, preview).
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
        source_hints: std::collections::HashMap<String, String>,
    ) -> Result<NativeStreamResult, BridgeError> {
        let mode = parse_mode(&mode)?;
        let mut track = CanonicalTrack::new(title, artists);
        track.album = album;
        track.duration_ms = duration_ms;
        track.isrc = isrc;
        for (key, value) in source_hints {
            let key = key.trim();
            let value = value.trim();
            if !key.is_empty() && !value.is_empty() && !value.contains("://") {
                track
                    .source_hints
                    .insert(key.to_string(), value.to_string());
            }
        }
        if let Some(id) = youtube_id.filter(|s| !s.trim().is_empty()) {
            track
                .source_hints
                .insert("youtube".into(), id.trim().to_string());
        }
        let stream = block_on(core_api::api::resolve_track(
            track,
            mode,
            socks_port,
            true,
            max_bitrate_kbps,
            true,
        ))
        .map_err(bridge_err)?;
        Ok(map_stream(stream))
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

    // ---- Trackers / podcasts / export (0.2.0) ---------------------------------------------
    /// JSON catalog of embedded public application keys (Last.fm, AcoustID, InnerTube).
    pub fn public_keys_json(&self) -> String {
        core_models::public_keys::public_keys_json()
    }

    #[allow(clippy::too_many_arguments)]
    pub fn lastfm_auth(
        &self,
        api_key: String,
        api_secret: String,
        username: String,
        password: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let lastfm = lastfm_client(client, &api_key, &api_secret);
        block_on(lastfm.auth_mobile_session(&username, &password))
            .map_err(|e| bridge_err(e.to_string()))
    }

    #[allow(clippy::too_many_arguments)]
    pub fn lastfm_now_playing(
        &self,
        api_key: String,
        api_secret: String,
        session_key: String,
        artist: String,
        title: String,
        album: Option<String>,
        duration_ms: u64,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<(), BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let track = ScrobbleTrack::new(artist, title)
            .with_album(album)
            .with_duration_ms(Some(duration_ms));
        block_on(
            lastfm_client(client, &api_key, &api_secret).update_now_playing(&session_key, &track),
        )
        .map_err(|e| bridge_err(e.to_string()))
    }

    #[allow(clippy::too_many_arguments)]
    pub fn lastfm_scrobble(
        &self,
        api_key: String,
        api_secret: String,
        session_key: String,
        artist: String,
        title: String,
        album: Option<String>,
        timestamp: i64,
        duration_ms: u64,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<(), BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let track = ScrobbleTrack::new(artist, title)
            .with_album(album)
            .with_duration_ms(Some(duration_ms));
        block_on(lastfm_client(client, &api_key, &api_secret).scrobble(
            &session_key,
            &track,
            timestamp,
        ))
        .map_err(|e| bridge_err(e.to_string()))
    }

    #[allow(clippy::too_many_arguments)]
    pub fn lastfm_love(
        &self,
        api_key: String,
        api_secret: String,
        session_key: String,
        artist: String,
        title: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<(), BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        block_on(lastfm_client(client, &api_key, &api_secret).love(&session_key, &artist, &title))
            .map_err(|e| bridge_err(e.to_string()))
    }

    #[allow(clippy::too_many_arguments)]
    pub fn lastfm_similar_json(
        &self,
        api_key: String,
        api_secret: String,
        artist: String,
        title: String,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let tracks = block_on(
            lastfm_client(client, &api_key, &api_secret).similar_tracks(&artist, &title, limit),
        )
        .map_err(|e| bridge_err(e.to_string()))?;
        let native: Vec<NativeTrack> = tracks.into_iter().map(map_track).collect();
        serde_json::to_string(&native).map_err(|e| bridge_err(e.to_string()))
    }

    pub fn listenbrainz_validate_token(
        &self,
        token: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        block_on(
            ListenBrainzClient::new(client, token)
                .with_base_url(base_for(
                    "listenbrainz",
                    trackers::LISTENBRAINZ_DEFAULT_BASE_URL,
                ))
                .validate_token(),
        )
        .map_err(|e| bridge_err(e.to_string()))
    }

    #[allow(clippy::too_many_arguments)]
    pub fn listenbrainz_playing_now(
        &self,
        token: String,
        artist: String,
        title: String,
        album: Option<String>,
        duration_ms: u64,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<(), BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let track = ScrobbleTrack::new(artist, title)
            .with_album(album)
            .with_duration_ms(Some(duration_ms));
        block_on(
            ListenBrainzClient::new(client, token)
                .with_base_url(base_for(
                    "listenbrainz",
                    trackers::LISTENBRAINZ_DEFAULT_BASE_URL,
                ))
                .playing_now(&track),
        )
        .map_err(|e| bridge_err(e.to_string()))
    }

    #[allow(clippy::too_many_arguments)]
    pub fn listenbrainz_scrobble(
        &self,
        token: String,
        artist: String,
        title: String,
        album: Option<String>,
        timestamp: i64,
        duration_ms: u64,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<(), BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let track = ScrobbleTrack::new(artist, title)
            .with_album(album)
            .with_duration_ms(Some(duration_ms));
        block_on(
            ListenBrainzClient::new(client, token)
                .with_base_url(base_for(
                    "listenbrainz",
                    trackers::LISTENBRAINZ_DEFAULT_BASE_URL,
                ))
                .scrobble(&track, timestamp),
        )
        .map_err(|e| bridge_err(e.to_string()))
    }

    /// Podcast search JSON (`Vec<PodcastShow>`).
    pub fn podcast_search_json(
        &self,
        query: String,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let shows = block_on(
            PodcastClient::new(client)
                .with_itunes_base(base_for("itunes", "https://itunes.apple.com"))
                .search(&query, limit),
        )
        .map_err(|e| bridge_err(e.to_string()))?;
        serde_json::to_string(&shows).map_err(|e| bridge_err(e.to_string()))
    }

    /// Podcast feed JSON (`PodcastFeed`; episode enclosure URLs are transient).
    pub fn podcast_fetch_feed_json(
        &self,
        feed_url: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let feed = block_on(PodcastClient::new(client).fetch_feed(&feed_url))
            .map_err(|e| bridge_err(e.to_string()))?;
        serde_json::to_string(&feed).map_err(|e| bridge_err(e.to_string()))
    }

    /// Exports playlist JSON (`Vec<CanonicalTrack>` serialized) to m3u8/json/csv.
    pub fn playlist_export(
        &self,
        name: String,
        tracks_json: String,
        format: String,
    ) -> Result<String, BridgeError> {
        let tracks: Vec<CanonicalTrack> =
            serde_json::from_str(&tracks_json).map_err(|e| bridge_err(e.to_string()))?;
        export_playlist(&name, &tracks, &format).map_err(bridge_err)
    }

    /// Exports radio stations JSON (`Vec<RadioStation>`) as M3U.
    pub fn radio_export_m3u(&self, stations_json: String) -> Result<String, BridgeError> {
        let stations: Vec<core_models::RadioStation> =
            serde_json::from_str(&stations_json).map_err(|e| bridge_err(e.to_string()))?;
        Ok(export_radio_m3u(&stations))
    }

    /// Applies scrobbling metadata regex rules, returning `{"artist","title"}` JSON.
    pub fn scrobble_clean_metadata(
        &self,
        artist: String,
        title: String,
        rules_json: String,
    ) -> Result<String, BridgeError> {
        let cleaned = trackers::clean_scrobble_metadata(&artist, &title, &rules_json)
            .map_err(|e| bridge_err(e.to_string()))?;
        serde_json::to_string(&cleaned).map_err(|e| bridge_err(e.to_string()))
    }

    /// Submits pending ListenBrainz listens (`listen_type=import`), returns count.
    pub fn listenbrainz_submit_batch_json(
        &self,
        token: String,
        listens_json: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<u32, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let items: Vec<serde_json::Value> = serde_json::from_str(&listens_json)
            .map_err(|e| bridge_err(format!("listens JSON: {e}")))?;
        let mut entries = Vec::new();
        for item in items {
            let artist = item
                .get("artist")
                .and_then(serde_json::Value::as_str)
                .ok_or_else(|| bridge_err("listen entry is missing artist"))?;
            let title = item
                .get("title")
                .and_then(serde_json::Value::as_str)
                .ok_or_else(|| bridge_err("listen entry is missing title"))?;
            let album = item
                .get("album")
                .and_then(serde_json::Value::as_str)
                .map(ToOwned::to_owned);
            let timestamp = item
                .get("timestamp")
                .and_then(serde_json::Value::as_i64)
                .unwrap_or(0);
            let duration_ms = item
                .get("duration_ms")
                .and_then(serde_json::Value::as_u64)
                .unwrap_or(0);
            entries.push((
                ScrobbleTrack::new(artist, title)
                    .with_album(album)
                    .with_duration_ms(Some(duration_ms)),
                timestamp,
            ));
        }
        let count = entries.len() as u32;
        block_on(
            ListenBrainzClient::new(client, token)
                .with_base_url(base_for(
                    "listenbrainz",
                    trackers::LISTENBRAINZ_DEFAULT_BASE_URL,
                ))
                .submit_batch(&entries),
        )
        .map_err(|e| bridge_err(e.to_string()))?;
        Ok(count)
    }

    /// Downloads a podcast episode enclosure to `dest_path`, returns bytes written.
    pub fn podcast_download_episode(
        &self,
        audio_url: String,
        dest_path: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<u64, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        block_on(PodcastClient::new(client).download_episode(&audio_url, &dest_path))
            .map_err(|e| bridge_err(e.to_string()))
    }

    /// Parses OPML into `Vec<PodcastShow>` JSON.
    pub fn podcast_parse_opml_json(&self, xml: String) -> Result<String, BridgeError> {
        serde_json::to_string(&parse_opml(&xml)).map_err(|e| bridge_err(e.to_string()))
    }

    /// Exports podcast shows JSON (`Vec<PodcastShow>`) as OPML.
    pub fn podcast_export_opml(&self, shows_json: String) -> Result<String, BridgeError> {
        let shows: Vec<core_models::PodcastShow> =
            serde_json::from_str(&shows_json).map_err(|e| bridge_err(e.to_string()))?;
        Ok(export_opml(&shows))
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

    /// Downloads a catalog track through the shared cascade (including configured full-track
    /// sources) into `output_directory` and returns the `DownloadOutcome` JSON.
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
        source_hints: std::collections::HashMap<String, String>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let normalized_format = format.trim().to_ascii_lowercase();
        let mut track = CanonicalTrack::new(title, artists);
        track.album = album;
        track.duration_ms = duration_ms;
        for (key, value) in source_hints {
            let key = key.trim();
            let value = value.trim();
            if !key.is_empty() && !value.is_empty() && !value.contains("://") {
                track
                    .source_hints
                    .insert(key.to_string(), value.to_string());
            }
        }
        if let Some(id) = youtube_id.filter(|s| !s.trim().is_empty()) {
            track
                .source_hints
                .insert("youtube".into(), id.trim().to_string());
        }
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
        let outcome = block_on(core_api::api::download_track(request, mode, socks_port))
            .map_err(bridge_err)?;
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

    // ---- Sprint 5-7 follow-up: analysis, FFT, tags, QR, radio fingerprint, sync, LAN, -------
    // ---- OpenSubsonic, updater download/endpoints (JSON-string boundary for simple Kotlin) ----

    /// Decodes audio (WAV natively, others via ffmpeg) and returns TrackFeatures JSON.
    pub fn analyze_track_file_json(&self, path: String) -> Result<String, BridgeError> {
        let (samples, rate) = downloader::decode_audio_mono(Path::new(&path), Some(22_050 * 180))
            .map_err(bridge_err)?;
        let features = wave_engine::analyze_samples(&samples, rate);
        serde_json::to_string(&features).map_err(|e| bridge_err(e.to_string()))
    }

    /// Returns normalized FFT bands at `position_ms` for the given audio file.
    pub fn spectrum_frame(
        &self,
        path: String,
        position_ms: u64,
        window_ms: u32,
        bands: u32,
    ) -> Result<Vec<f32>, BridgeError> {
        let (samples, rate) = downloader::decode_audio_mono(Path::new(&path), Some(22_050 * 600))
            .map_err(bridge_err)?;
        let rate = rate.max(1);
        let window = ((window_ms.clamp(10, 5000) as u64) * rate as u64 / 1000).max(64) as usize;
        let start = ((position_ms * rate as u64 / 1000) as usize).min(samples.len());
        let end = (start + window).min(samples.len());
        let mut slice = if start < end {
            samples[start..end].to_vec()
        } else {
            vec![0.0; window.min(2048)]
        };
        if slice.len() < window {
            slice.resize(window.min(4096), 0.0);
        }
        Ok(dsp::spectrum_bands(&slice, rate, bands.max(1) as usize))
    }

    pub fn tags_read_json(&self, path: String) -> Result<String, BridgeError> {
        downloader::read_track_tags_json(Path::new(&path)).map_err(bridge_err)
    }

    pub fn tags_write_json(
        &self,
        path: String,
        tags_json: String,
        cover_path: Option<String>,
    ) -> Result<String, BridgeError> {
        let cover = cover_path
            .filter(|p| !p.trim().is_empty())
            .map(PathBuf::from);
        downloader::edit_track_tags_json(Path::new(&path), &tags_json, cover.as_deref())
            .map_err(bridge_err)
    }

    pub fn qr_encode_json(&self, text: String) -> Result<String, BridgeError> {
        if text.trim().is_empty() {
            return Err(bridge_err("QR payload is empty"));
        }
        let code = qrcode::QrCode::new(text.as_bytes())
            .map_err(|e| bridge_err(format!("QR encode failed: {e}")))?;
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

    pub fn qr_decode_gray(
        &self,
        gray: Vec<u8>,
        width: u32,
        height: u32,
    ) -> Result<String, BridgeError> {
        let (w, h) = (width as usize, height as usize);
        if w == 0 || h == 0 || gray.len() < w * h {
            return Err(bridge_err("invalid grayscale image buffer"));
        }
        let mut image = rqrr::PreparedImage::prepare_from_greyscale(w, h, |x, y| gray[y * w + x]);
        for grid in image.detect_grids() {
            if let Ok((_meta, content)) = grid.decode() {
                return Ok(content);
            }
        }
        Err(bridge_err("QR code not found in image"))
    }

    pub fn radio_fpcalc_json(&self, path: String) -> Result<String, BridgeError> {
        if !Path::new(&path).is_file() {
            return Err(bridge_err(format!("recording not found: {path}")));
        }
        let fpcalc = which_binary("fpcalc")
            .ok_or_else(|| bridge_err("fpcalc (Chromaprint) is not installed"))?;
        let output = std::process::Command::new(fpcalc)
            .args(["-json"])
            .arg(&path)
            .output()
            .map_err(|e| bridge_err(format!("failed to run fpcalc: {e}")))?;
        if !output.status.success() {
            return Err(bridge_err(format!(
                "fpcalc failed: {}",
                String::from_utf8_lossy(&output.stderr).trim()
            )));
        }
        let (fingerprint, duration) =
            radio_engine::parse_fpcalc_output(&String::from_utf8_lossy(&output.stdout))
                .map_err(bridge_err)?;
        Ok(serde_json::json!({"fingerprint": fingerprint, "duration": duration}).to_string())
    }

    pub fn acoustid_lookup_json(
        &self,
        fingerprint: String,
        duration_s: u32,
        client_key: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let client_key = core_models::public_keys::resolve_acoustid(&client_key);
        if fingerprint.trim().is_empty() || duration_s == 0 {
            return Err(bridge_err("fingerprint and positive duration are required"));
        }
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let url = reqwest_url_with_params(
            "https://api.acoustid.org/v2/lookup",
            &[
                ("client", client_key.trim()),
                ("duration", &duration_s.to_string()),
                ("meta", "recordings releasegroups"),
                ("fingerprint", fingerprint.trim()),
            ],
        )?;
        let value = block_on(client.get_json(&url))
            .map_err(|e| bridge_err(format!("AcoustID request failed: {e}")))?;
        let matches =
            radio_engine::parse_acoustid_response(&value.to_string()).map_err(bridge_err)?;
        serde_json::to_string(&matches).map_err(|e| bridge_err(e.to_string()))
    }

    /// Discovers LAN peers (HTTP-less discovery responder).
    pub fn lan_discover(&self, timeout_ms: u64, port: u16) -> Vec<String> {
        block_on(sync_engine::lan_discover_with_loopback(timeout_ms, port))
    }

    pub fn sync_derive_keys_json(
        &self,
        username: String,
        password: String,
    ) -> Result<String, BridgeError> {
        let keys = sync_engine::derive_key_material(&username, &password).map_err(bridge_err)?;
        serde_json::to_string(&keys).map_err(|e| bridge_err(e.to_string()))
    }

    pub fn sync_encrypt_snapshot_json(
        &self,
        key_hex: String,
        documents_json: String,
        device_id: String,
    ) -> Result<String, BridgeError> {
        let docs: Vec<core_models::SyncDocument> =
            serde_json::from_str(&documents_json).map_err(|e| bridge_err(e.to_string()))?;
        let snapshot =
            sync_engine::encrypt_snapshot(&key_hex, &docs, &device_id).map_err(bridge_err)?;
        serde_json::to_string(&snapshot).map_err(|e| bridge_err(e.to_string()))
    }

    pub fn sync_decrypt_snapshot_json(
        &self,
        key_hex: String,
        snapshot_json: String,
    ) -> Result<String, BridgeError> {
        let snapshot: core_models::EncryptedSnapshot =
            serde_json::from_str(&snapshot_json).map_err(|e| bridge_err(e.to_string()))?;
        let docs = sync_engine::decrypt_snapshot(&key_hex, &snapshot).map_err(bridge_err)?;
        serde_json::to_string(&docs).map_err(|e| bridge_err(e.to_string()))
    }

    pub fn sync_merge_documents_json(
        &self,
        local_json: String,
        remote_json: String,
    ) -> Result<String, BridgeError> {
        let local: Vec<core_models::SyncDocument> =
            serde_json::from_str(&local_json).map_err(|e| bridge_err(e.to_string()))?;
        let remote: Vec<core_models::SyncDocument> =
            serde_json::from_str(&remote_json).map_err(|e| bridge_err(e.to_string()))?;
        let merged = sync_engine::merge_documents(&local, &remote);
        serde_json::to_string(&merged).map_err(|e| bridge_err(e.to_string()))
    }

    pub fn sync_register(
        &self,
        server_url: String,
        username: String,
        password: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<(), BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let keys = sync_engine::derive_key_material(&username, &password).map_err(bridge_err)?;
        let sync = sync_engine::SyncClient::new(client, server_url);
        block_on(sync.register(&username, &keys.auth_hash_hex)).map_err(bridge_err)
    }

    pub fn sync_login_json(
        &self,
        server_url: String,
        username: String,
        password: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let sync = sync_engine::SyncClient::new(client, server_url);
        let session = block_on(sync.login(&username, &password)).map_err(bridge_err)?;
        serde_json::to_string(&session).map_err(|e| bridge_err(e.to_string()))
    }

    pub fn sync_push_json(
        &self,
        session_json: String,
        snapshot_json: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<(), BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let session: core_models::SyncSession =
            serde_json::from_str(&session_json).map_err(|e| bridge_err(e.to_string()))?;
        let snapshot: core_models::EncryptedSnapshot =
            serde_json::from_str(&snapshot_json).map_err(|e| bridge_err(e.to_string()))?;
        let sync = sync_engine::SyncClient::new(client, session.server_url.clone());
        block_on(sync.push(&session, &snapshot)).map_err(bridge_err)
    }

    pub fn sync_pull_json(
        &self,
        session_json: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<Option<String>, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let session: core_models::SyncSession =
            serde_json::from_str(&session_json).map_err(|e| bridge_err(e.to_string()))?;
        let sync = sync_engine::SyncClient::new(client, session.server_url.clone());
        match block_on(sync.pull(&session)).map_err(bridge_err)? {
            Some(snapshot) => Ok(Some(
                serde_json::to_string(&snapshot).map_err(|e| bridge_err(e.to_string()))?,
            )),
            None => Ok(None),
        }
    }

    pub fn sync_logout_json(
        &self,
        session_json: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<(), BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let session: core_models::SyncSession =
            serde_json::from_str(&session_json).map_err(|e| bridge_err(e.to_string()))?;
        let sync = sync_engine::SyncClient::new(client, session.server_url.clone());
        block_on(sync.logout(&session)).map_err(bridge_err)
    }

    // ---- TLS-pinned sync (system / pinned / self_signed SPKI pin) --------------------------

    /// Registers a sync account over HTTPS with optional SPKI certificate pinning.
    #[allow(clippy::too_many_arguments)]
    pub fn sync_register_tls(
        &self,
        server_url: String,
        username: String,
        password: String,
        tls_mode: Option<String>,
        tls_pin_sha256: Option<String>,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<(), BridgeError> {
        let mode = parse_mode(&mode)?;
        let keys = sync_engine::derive_key_material(&username, &password).map_err(bridge_err)?;
        let sync = make_sync_client(mode, socks_port, server_url, tls_mode, tls_pin_sha256)?;
        block_on(sync.register(&username, &keys.auth_hash_hex)).map_err(bridge_err)
    }

    /// Logs in over HTTPS verifying the TLS pin before any credential is sent.
    #[allow(clippy::too_many_arguments)]
    pub fn sync_login_json_tls(
        &self,
        server_url: String,
        username: String,
        password: String,
        tls_mode: Option<String>,
        tls_pin_sha256: Option<String>,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let sync = make_sync_client(mode, socks_port, server_url, tls_mode, tls_pin_sha256)?;
        let session = block_on(sync.login(&username, &password)).map_err(bridge_err)?;
        serde_json::to_string(&session).map_err(|e| bridge_err(e.to_string()))
    }

    /// Pushes an encrypted snapshot over HTTPS with optional SPKI certificate pinning.
    pub fn sync_push_json_tls(
        &self,
        session_json: String,
        snapshot_json: String,
        tls_mode: Option<String>,
        tls_pin_sha256: Option<String>,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<(), BridgeError> {
        let mode = parse_mode(&mode)?;
        let session: core_models::SyncSession =
            serde_json::from_str(&session_json).map_err(|e| bridge_err(e.to_string()))?;
        let snapshot: core_models::EncryptedSnapshot =
            serde_json::from_str(&snapshot_json).map_err(|e| bridge_err(e.to_string()))?;
        let sync = make_sync_client(
            mode,
            socks_port,
            session.server_url.clone(),
            tls_mode,
            tls_pin_sha256,
        )?;
        block_on(sync.push(&session, &snapshot)).map_err(bridge_err)
    }

    /// Pulls the latest encrypted snapshot over HTTPS with optional SPKI certificate pinning.
    pub fn sync_pull_json_tls(
        &self,
        session_json: String,
        tls_mode: Option<String>,
        tls_pin_sha256: Option<String>,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<Option<String>, BridgeError> {
        let mode = parse_mode(&mode)?;
        let session: core_models::SyncSession =
            serde_json::from_str(&session_json).map_err(|e| bridge_err(e.to_string()))?;
        let sync = make_sync_client(
            mode,
            socks_port,
            session.server_url.clone(),
            tls_mode,
            tls_pin_sha256,
        )?;
        match block_on(sync.pull(&session)).map_err(bridge_err)? {
            Some(snapshot) => Ok(Some(
                serde_json::to_string(&snapshot).map_err(|e| bridge_err(e.to_string()))?,
            )),
            None => Ok(None),
        }
    }

    /// Logs out over HTTPS with optional SPKI certificate pinning.
    pub fn sync_logout_json_tls(
        &self,
        session_json: String,
        tls_mode: Option<String>,
        tls_pin_sha256: Option<String>,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<(), BridgeError> {
        let mode = parse_mode(&mode)?;
        let session: core_models::SyncSession =
            serde_json::from_str(&session_json).map_err(|e| bridge_err(e.to_string()))?;
        let sync = make_sync_client(
            mode,
            socks_port,
            session.server_url.clone(),
            tls_mode,
            tls_pin_sha256,
        )?;
        block_on(sync.logout(&session)).map_err(bridge_err)
    }

    /// Performs a TLS handshake against the sync server with the configured mode/pin and returns
    /// the peer certificate JSON (`spki_sha256_hex`, subject, issuer, validity) or `"none"` for
    /// plain HTTP / system TLS.
    pub fn sync_probe_tls(
        &self,
        server_url: String,
        tls_mode: Option<String>,
        tls_pin_sha256: Option<String>,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let sync = make_sync_client(mode, socks_port, server_url, tls_mode, tls_pin_sha256)?;
        match block_on(sync.probe_server_tls()).map_err(bridge_err)? {
            Some(info) => serde_json::to_string(&info).map_err(|e| bridge_err(e.to_string())),
            None => Ok("none".to_string()),
        }
    }

    /// Computes the lowercase hex SHA-256 SPKI fingerprint of a PEM-encoded X.509 certificate.
    pub fn sync_spki_fingerprint_pem(&self, pem: String) -> Result<String, BridgeError> {
        sync_engine::spki_sha256_hex_from_pem(&pem).map_err(bridge_err)
    }

    // ---- Authenticated LAN Handoff / Jam (HMAC pairing + optional TLS) ---------------------

    /// Generates a LAN pairing payload JSON `{peerId, lanToken, certFingerprint?}`.
    pub fn lan_pairing_generate(&self) -> Result<String, BridgeError> {
        sync_engine::LanPairing::generate()
            .and_then(|pairing| pairing.to_json())
            .map_err(bridge_err)
    }

    /// Parses and normalizes a pairing payload JSON.
    pub fn lan_pairing_parse(&self, pairing_json: String) -> Result<String, BridgeError> {
        sync_engine::LanPairing::from_json(&pairing_json)
            .and_then(|pairing| pairing.normalized()?.to_json())
            .map_err(bridge_err)
    }

    /// Starts the LAN/Handoff server with HMAC pairing auth and optional TLS. Returns JSON
    /// `{addr, pairing}` (the pairing carries the certificate fingerprint when TLS is enabled).
    ///
    /// With `bind_lan` the server binds `0.0.0.0` and `addr` advertises the first routable LAN
    /// IPv4 address (falling back to `127.0.0.1` when no LAN interface is available); without
    /// it the server binds loopback and `addr` is `127.0.0.1:<port>`.
    pub fn lan_server_start_authenticated(
        &self,
        port: u16,
        initial_json: String,
        pairing_json: Option<String>,
        bind_lan: bool,
        use_tls: bool,
    ) -> Result<String, BridgeError> {
        let initial: core_models::LanPlaybackState = serde_json::from_str(&initial_json)
            .map_err(|e| bridge_err(format!("invalid LAN state JSON: {e}")))?;
        let pairing = match pairing_json.filter(|s| !s.trim().is_empty()) {
            Some(json) => sync_engine::LanPairing::from_json(&json).map_err(bridge_err)?,
            None => sync_engine::LanPairing::generate().map_err(bridge_err)?,
        };
        let bind_ip: std::net::IpAddr = if bind_lan {
            std::net::Ipv4Addr::UNSPECIFIED.into()
        } else {
            std::net::Ipv4Addr::LOCALHOST.into()
        };
        let mut config = sync_engine::LanServerConfig::with_pairing(bind_ip, port, pairing)
            .map_err(bridge_err)?
            .with_mdns(bind_lan);
        if use_tls {
            let identity = sync_engine::LanTlsIdentity::generate(&[]).map_err(bridge_err)?;
            config = config.with_tls(identity);
        }
        // Hold the slot lock across stop-old -> start-new -> store so concurrent start/stop
        // calls are serialized and a stop can never report `false` while a new server is
        // still being published afterwards.
        let mut slot = lan_server_slot().lock().unwrap_or_else(|e| e.into_inner());
        if let Some(old) = slot.take() {
            old.stop();
        }
        let server = start_lan_server_with_retry(config, initial)?;
        let actual_port = server.local_addr().port();
        let addr = if bind_lan {
            match discover_local_lan_ipv4() {
                Some(host) => format!("{host}:{actual_port}"),
                None => server.connect_addr().to_string(),
            }
        } else {
            server.connect_addr().to_string()
        };
        let pairing_json = server
            .pairing()
            .and_then(|p| p.to_json().ok())
            .unwrap_or_default();
        *slot = Some(server);
        serde_json::to_string(&serde_json::json!({"addr": addr, "pairing": pairing_json}))
            .map_err(|e| bridge_err(e.to_string()))
    }

    /// Stops the running LAN server; returns `false` when no server was active.
    pub fn lan_server_stop(&self) -> bool {
        let mut slot = lan_server_slot().lock().unwrap_or_else(|e| e.into_inner());
        match slot.take() {
            Some(server) => {
                server.stop();
                true
            }
            None => false,
        }
    }

    /// Current pairing JSON of the running LAN server (includes the TLS fingerprint when on).
    pub fn lan_server_pairing(&self) -> Option<String> {
        let slot = lan_server_slot().lock().unwrap_or_else(|e| e.into_inner());
        slot.as_ref()
            .and_then(|server| server.pairing())
            .and_then(|pairing| pairing.to_json().ok())
    }

    /// Updates the state served by the running LAN server (errors when the server is stopped).
    pub fn lan_server_set_state_json(&self, state_json: String) -> Result<(), BridgeError> {
        let state: core_models::LanPlaybackState = serde_json::from_str(&state_json)
            .map_err(|e| bridge_err(format!("invalid LAN state JSON: {e}")))?;
        let slot = lan_server_slot().lock().unwrap_or_else(|e| e.into_inner());
        let server = slot
            .as_ref()
            .ok_or_else(|| bridge_err("LAN server is not running"))?;
        server.set_state(state);
        Ok(())
    }

    /// Fetches the playback state from a paired LAN peer (returns the state JSON).
    pub fn lan_client_get_state_json(
        &self,
        addr: String,
        pairing_json: String,
    ) -> Result<String, BridgeError> {
        let client = lan_client_for(&pairing_json)?;
        let state = block_on(client.get_state(&addr)).map_err(bridge_err)?;
        serde_json::to_string(&state).map_err(|e| bridge_err(e.to_string()))
    }

    /// Pushes playback state to a paired LAN peer and returns the accepted state JSON
    /// (last-write-wins: an older `updated_at_ms` keeps the peer's state).
    pub fn lan_client_set_state_json(
        &self,
        addr: String,
        state_json: String,
        pairing_json: String,
    ) -> Result<String, BridgeError> {
        let state: core_models::LanPlaybackState = serde_json::from_str(&state_json)
            .map_err(|e| bridge_err(format!("invalid LAN state JSON: {e}")))?;
        let client = lan_client_for(&pairing_json)?;
        let accepted = block_on(client.set_state(&addr, &state)).map_err(bridge_err)?;
        serde_json::to_string(&accepted).map_err(|e| bridge_err(e.to_string()))
    }

    /// NTP-style clock sample to a paired LAN peer (returns `{rtt_ms, offset_ms, server_time_ms}`).
    pub fn lan_client_ping_json(
        &self,
        addr: String,
        pairing_json: String,
    ) -> Result<String, BridgeError> {
        let client = lan_client_for(&pairing_json)?;
        let clock = block_on(client.ping(&addr)).map_err(bridge_err)?;
        serde_json::to_string(&clock).map_err(|e| bridge_err(e.to_string()))
    }

    #[allow(clippy::too_many_arguments)]
    pub fn opensubsonic_search_json(
        &self,
        base_url: String,
        username: String,
        password: String,
        query: String,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let source = sources::OpenSubsonicSource::new(client, base_url, username, password);
        let filter = core_models::SearchFilter {
            limit,
            include_explicit: true,
            country: None,
        };
        let tracks =
            block_on(source.search(&query, &filter)).map_err(|e| bridge_err(e.to_string()))?;
        serde_json::to_string(&tracks).map_err(|e| bridge_err(e.to_string()))
    }

    pub fn opensubsonic_album_json(
        &self,
        base_url: String,
        username: String,
        password: String,
        album_id: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let source = sources::OpenSubsonicSource::new(client, base_url, username, password);
        let tracks =
            block_on(source.fetch_album(&album_id)).map_err(|e| bridge_err(e.to_string()))?;
        serde_json::to_string(&tracks).map_err(|e| bridge_err(e.to_string()))
    }

    pub fn storage_compress_flac(
        &self,
        source_path: String,
        output_dir: String,
    ) -> Result<String, BridgeError> {
        downloader::compress_flac_to_opus(Path::new(&source_path), Path::new(&output_dir))
            .map(|p| p.to_string_lossy().to_string())
            .map_err(bridge_err)
    }

    pub fn library_audit_json(&self, tracks_json: String) -> Result<String, BridgeError> {
        let tracks: Vec<CanonicalTrack> =
            serde_json::from_str(&tracks_json).map_err(|e| bridge_err(e.to_string()))?;
        let report = downloader::audit_library(&tracks);
        serde_json::to_string(&report).map_err(|e| bridge_err(e.to_string()))
    }

    pub fn ringtone_waveform(&self, path: String, points: u32) -> Result<Vec<f32>, BridgeError> {
        downloader::waveform_peaks(Path::new(&path), points.max(1) as usize).map_err(bridge_err)
    }

    pub fn ringtone_cut_wav(
        &self,
        source_path: String,
        output_path: String,
        start_ms: u64,
        end_ms: u64,
        fade_in_ms: u64,
        fade_out_ms: u64,
    ) -> Result<u64, BridgeError> {
        downloader::cut_wav_ringtone(
            Path::new(&source_path),
            Path::new(&output_path),
            start_ms,
            end_ms,
            fade_in_ms,
            fade_out_ms,
        )
        .map_err(bridge_err)
    }

    pub fn import_match_json(
        &self,
        parsed_json: String,
        mode: String,
        socks_port: Option<u16>,
        limit: u32,
    ) -> Result<String, BridgeError> {
        let parsed: core_models::ImportParseResult =
            serde_json::from_str(&parsed_json).map_err(|e| bridge_err(e.to_string()))?;
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let cfg = endpoints();
        let aggregator = meta_aggregator::MetaAggregator::new(client, cfg);
        let entries: Vec<_> = parsed
            .entries
            .into_iter()
            .take(limit.max(1) as usize * 100)
            .collect();
        let mut items = Vec::new();
        let mut matched_count = 0u32;
        let mut source_errors: Vec<String> = Vec::new();
        for entry in &entries {
            let query = format!("{} {}", entry.artist, entry.title);
            let search = block_on(aggregator.search(query.trim(), 8));
            for err in &search.provider_errors {
                if !source_errors.contains(err) {
                    source_errors.push(err.clone());
                }
            }
            let target = {
                let mut t = CanonicalTrack::new(
                    entry.title.clone(),
                    if entry.artist.trim().is_empty() {
                        vec!["Unknown artist".into()]
                    } else {
                        vec![entry.artist.clone()]
                    },
                );
                t.album = entry.album.clone();
                t.duration_ms = entry.duration_ms.unwrap_or(0);
                t.isrc = entry.isrc.clone();
                t
            };
            let ranked = resolver::rank_smart_replace(&target, &search.tracks);
            let (matched, score) = ranked
                .first()
                .map(|(t, s)| (Some((*t).clone()), *s))
                .unwrap_or((None, 0));
            let accepted = matched.filter(|_| score >= 40);
            if accepted.is_some() {
                matched_count += 1;
            }
            items.push(core_models::ImportMatch {
                entry: entry.clone(),
                matched: accepted,
                score,
                attempted_sources: search.providers_ok,
            });
        }
        let report = core_models::ImportReport {
            source: parsed.source,
            playlist_name: parsed.playlist_name,
            total: entries.len() as u32,
            matched: matched_count,
            items,
            source_errors,
        };
        serde_json::to_string(&report).map_err(|e| bridge_err(e.to_string()))
    }

    pub fn updater_download_json(
        &self,
        url: String,
        expected_sha256: String,
        dest_path: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let client = make_client(mode, socks_port)?;
        let result = block_on(updater::download_update(
            &client,
            &url,
            &expected_sha256,
            &dest_path,
        ))
        .map_err(bridge_err)?;
        serde_json::to_string(&result).map_err(|e| bridge_err(e.to_string()))
    }

    pub fn updater_prepare_windows(
        &self,
        zip_path: String,
        install_dir: String,
        script_path: String,
    ) -> Result<String, BridgeError> {
        updater::prepare_windows_update(&zip_path, &install_dir, &script_path).map_err(bridge_err)
    }

    pub fn vpn_fetch_subscription(&self, subscription_url: String) -> Result<String, BridgeError> {
        let parsed = reqwest::Url::parse(subscription_url.trim())
            .map_err(|_| bridge_err("invalid subscription URL"))?;
        if !matches!(parsed.scheme(), "http" | "https") {
            return Err(bridge_err("subscription URL must use http or https"));
        }
        let client = reqwest::Client::builder()
            .user_agent(USER_AGENT)
            .timeout(std::time::Duration::from_secs(20))
            .build()
            .map_err(|e| bridge_err(format!("cannot build HTTP client: {e}")))?;
        block_on(async move {
            let response = client
                .get(parsed)
                .send()
                .await
                .map_err(|e| format!("subscription request failed: {}", e.without_url()))?;
            if !response.status().is_success() {
                return Err(format!(
                    "subscription URL returned HTTP {}",
                    response.status()
                ));
            }
            if let Some(len) = response.content_length() {
                if len > 2 * 1024 * 1024 {
                    return Err("subscription body exceeds 2 MiB limit".into());
                }
            }
            let bytes = response
                .bytes()
                .await
                .map_err(|e| format!("subscription body failed: {}", e.without_url()))?;
            if bytes.len() > 2 * 1024 * 1024 {
                return Err("subscription body exceeds 2 MiB limit".into());
            }
            String::from_utf8(bytes.to_vec())
                .map_err(|_| "subscription body is not valid UTF-8".to_string())
        })
        .map_err(bridge_err)
    }

    // ---- Built-in full-track sources (Deezer ARL, Qobuz, Monochrome, JioSaavn) -------------

    /// Pushes stored source credentials/session/servers into the Rust registry and returns the
    /// resulting status JSON (cascade order, login flags, relays count).
    #[allow(clippy::too_many_arguments)]
    pub fn sources_configure(
        &self,
        qobuz_token: String,
        qobuz_email: String,
        qobuz_app_id: String,
        qobuz_app_secret: String,
        monochrome_session: String,
        monochrome_servers_json: String,
        deezer_arl: String,
    ) -> Result<String, BridgeError> {
        block_on(core_api::api::sources_configure(
            qobuz_token,
            qobuz_email,
            qobuz_app_id,
            qobuz_app_secret,
            monochrome_session,
            monochrome_servers_json,
            deezer_arl,
        ))
        .map_err(bridge_err)
    }

    /// Serialized status of all built-in sources.
    pub fn sources_status_json(&self) -> String {
        core_api::api::sources_status_json()
    }

    /// Validates a Deezer ARL cookie and returns the account JSON (`name`, `offer`, ...).
    pub fn deezer_login(
        &self,
        arl: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::deezer_login(arl, mode, socks_port)).map_err(bridge_err)
    }

    /// Drops the active Deezer session and returns the updated status JSON.
    pub fn deezer_logout(&self) -> String {
        core_api::api::deezer_logout()
    }

    /// Logs into Qobuz with email/password and returns credentials JSON
    /// `{token, email, app_id, app_secret}`.
    pub fn qobuz_login(
        &self,
        email: String,
        password: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::qobuz_login(
            email, password, mode, socks_port,
        ))
        .map_err(bridge_err)
    }

    /// Validates a Qobuz user token and returns credentials JSON
    /// `{token, email, app_id, app_secret}`.
    pub fn qobuz_login_token(
        &self,
        token: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::qobuz_login_token(token, mode, socks_port)).map_err(bridge_err)
    }

    /// Drops the active Qobuz session and returns the updated status JSON.
    pub fn qobuz_logout(&self) -> String {
        core_api::api::qobuz_logout()
    }

    /// Personalized Deezer Flow tracks serialized as `Vec<NativeTrack>` JSON.
    pub fn deezer_flow_tracks_json(
        &self,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let tracks = block_on(core_api::api::deezer_flow_tracks(limit, mode, socks_port))
            .map_err(bridge_err)?;
        let native: Vec<NativeTrack> = tracks.into_iter().map(map_track).collect();
        serde_json::to_string(&native).map_err(|e| bridge_err(e.to_string()))
    }

    /// Charts shelf tracks serialized as `Vec<NativeTrack>` JSON.
    pub fn catalog_charts_json(
        &self,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let tracks =
            block_on(core_api::api::catalog_charts(mode, socks_port)).map_err(bridge_err)?;
        tracks_json(tracks)
    }

    // ---- 1.0.0: extended Deezer, accounts, charts providers, RSS, service import, microphone ----

    /// Deezer Flow tuners as JSON (`[{"id","title"}]`).
    pub fn deezer_flow_tuners_json(
        &self,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::deezer_flow_tuners_json(mode, socks_port)).map_err(bridge_err)
    }

    /// Deezer Flow tracks for an optional tuner id as `Vec<NativeTrack>` JSON.
    pub fn deezer_flow_tracks_with_tuner_json(
        &self,
        limit: u32,
        tuner: Option<String>,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let tracks = block_on(core_api::api::deezer_flow_tracks_with_tuner(
            limit, tuner, mode, socks_port,
        ))
        .map_err(bridge_err)?;
        tracks_json(tracks)
    }

    /// Signed-in Deezer favorite tracks as `Vec<NativeTrack>` JSON.
    pub fn deezer_fetch_favorites_json(
        &self,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let tracks = block_on(core_api::api::deezer_fetch_favorites(
            limit, mode, socks_port,
        ))
        .map_err(bridge_err)?;
        tracks_json(tracks)
    }

    /// Signed-in Deezer playlists as JSON (`[{"id","title",...}]`).
    pub fn deezer_fetch_playlists_json(
        &self,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::deezer_fetch_playlists_json(mode, socks_port)).map_err(bridge_err)
    }

    /// Tracks of one Deezer playlist as `Vec<NativeTrack>` JSON.
    pub fn deezer_fetch_playlist_tracks_json(
        &self,
        playlist_id: String,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let tracks = block_on(core_api::api::deezer_fetch_playlist_tracks(
            playlist_id,
            limit,
            mode,
            socks_port,
        ))
        .map_err(bridge_err)?;
        tracks_json(tracks)
    }

    /// Adds or removes a Deezer track from the user's favorites.
    pub fn deezer_set_favorite(
        &self,
        track_id: String,
        liked: bool,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<(), BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::deezer_set_favorite(
            track_id, liked, mode, socks_port,
        ))
        .map_err(bridge_err)
    }

    /// Creates a Deezer playlist from optional track ids and returns the new playlist id.
    pub fn deezer_create_playlist(
        &self,
        title: String,
        track_ids: Vec<String>,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::deezer_create_playlist(
            title, track_ids, mode, socks_port,
        ))
        .map_err(bridge_err)
    }

    /// Adds tracks to an existing Deezer playlist.
    pub fn deezer_add_to_playlist(
        &self,
        playlist_id: String,
        track_ids: Vec<String>,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<(), BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::deezer_add_to_playlist(
            playlist_id,
            track_ids,
            mode,
            socks_port,
        ))
        .map_err(bridge_err)
    }

    /// Removes tracks from an existing Deezer playlist.
    pub fn deezer_remove_from_playlist(
        &self,
        playlist_id: String,
        track_ids: Vec<String>,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<(), BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::deezer_remove_from_playlist(
            playlist_id,
            track_ids,
            mode,
            socks_port,
        ))
        .map_err(bridge_err)
    }

    /// Reports one listen of a Deezer track.
    pub fn deezer_log_listen(
        &self,
        track_id: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<(), BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::deezer_log_listen(track_id, mode, socks_port)).map_err(bridge_err)
    }

    /// Stores validated Spotify/YouTube credentials without network I/O; returns status JSON.
    pub fn accounts_configure(
        &self,
        spotify_sp_dc: String,
        spotify_sp_key: String,
        youtube_cookie: String,
    ) -> Result<String, BridgeError> {
        block_on(core_api::api::accounts_configure(
            spotify_sp_dc,
            spotify_sp_key,
            youtube_cookie,
        ))
        .map_err(bridge_err)
    }

    /// Account status JSON (`spotify` / `youtube`: configured, profile, error).
    pub fn accounts_status_json(&self) -> String {
        core_api::api::accounts_status_json()
    }

    /// Logs in to Spotify with the web cookie pair and returns the profile JSON.
    pub fn spotify_login(
        &self,
        sp_dc: String,
        sp_key: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::spotify_login(
            sp_dc, sp_key, mode, socks_port,
        ))
        .map_err(bridge_err)
    }

    /// Clears the Spotify session and returns the account status JSON.
    pub fn spotify_logout(&self) -> String {
        core_api::api::spotify_logout()
    }

    /// Signed-in Spotify profile JSON.
    pub fn spotify_profile(
        &self,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::spotify_profile(mode, socks_port)).map_err(bridge_err)
    }

    /// Spotify saved tracks as `Vec<NativeTrack>` JSON.
    pub fn spotify_saved_tracks_json(
        &self,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let tracks = block_on(core_api::api::spotify_saved_tracks(limit, mode, socks_port))
            .map_err(bridge_err)?;
        tracks_json(tracks)
    }

    /// Spotify playlists as JSON (`[{"id","name",...}]`).
    pub fn spotify_playlists_json(
        &self,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::spotify_playlists_json(
            limit, mode, socks_port,
        ))
        .map_err(bridge_err)
    }

    /// Tracks of one Spotify playlist as `Vec<NativeTrack>` JSON.
    pub fn spotify_playlist_tracks_json(
        &self,
        playlist_id: String,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let tracks = block_on(core_api::api::spotify_playlist_tracks(
            playlist_id,
            limit,
            mode,
            socks_port,
        ))
        .map_err(bridge_err)?;
        tracks_json(tracks)
    }

    /// Spotify recommendations for seed tracks/artists as `Vec<NativeTrack>` JSON.
    #[allow(clippy::too_many_arguments)]
    pub fn spotify_recommendations_json(
        &self,
        seed_tracks: Vec<String>,
        seed_artists: Vec<String>,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let tracks = block_on(core_api::api::spotify_recommendations(
            seed_tracks,
            seed_artists,
            limit,
            mode,
            socks_port,
        ))
        .map_err(bridge_err)?;
        tracks_json(tracks)
    }

    /// Spotify Canvas video URL for a track id, when the track has one.
    pub fn spotify_canvas_url(
        &self,
        track_id: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<Option<String>, BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::spotify_canvas_url(
            track_id, mode, socks_port,
        ))
        .map_err(bridge_err)
    }

    /// Spotify color-lyrics payload (`{synced, sync_type, language, lines}`) serialized as JSON.
    pub fn spotify_lyrics_json(
        &self,
        track_id: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<Option<String>, BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::spotify_lyrics_json(
            track_id, mode, socks_port,
        ))
        .map_err(bridge_err)
    }

    /// Adds or removes a track from the Spotify "Liked Songs" library.
    pub fn spotify_set_saved(
        &self,
        track_id: String,
        saved: bool,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<(), BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::spotify_set_saved(
            track_id, saved, mode, socks_port,
        ))
        .map_err(bridge_err)
    }

    /// Validates and stores a YouTube cookie header (requires SAPISID) and returns profile JSON.
    pub fn youtube_login(
        &self,
        cookie: String,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::youtube_login(cookie, mode, socks_port)).map_err(bridge_err)
    }

    /// Clears the YouTube session and returns the account status JSON.
    pub fn youtube_logout(&self) -> String {
        core_api::api::youtube_logout()
    }

    /// Signed-in YouTube profile JSON.
    pub fn youtube_profile(
        &self,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::youtube_profile(mode, socks_port)).map_err(bridge_err)
    }

    /// YouTube liked songs as `Vec<NativeTrack>` JSON.
    pub fn youtube_liked_songs_json(
        &self,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let tracks = block_on(core_api::api::youtube_liked_songs(limit, mode, socks_port))
            .map_err(bridge_err)?;
        tracks_json(tracks)
    }

    /// YouTube playlists as JSON (`[{"id","title",...}]`).
    pub fn youtube_playlists_json(
        &self,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::youtube_playlists_json(
            limit, mode, socks_port,
        ))
        .map_err(bridge_err)
    }

    /// Tracks of one YouTube playlist as `Vec<NativeTrack>` JSON.
    pub fn youtube_playlist_tracks_json(
        &self,
        playlist_id: String,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let tracks = block_on(core_api::api::youtube_playlist_tracks(
            playlist_id,
            limit,
            mode,
            socks_port,
        ))
        .map_err(bridge_err)?;
        tracks_json(tracks)
    }

    /// YouTube listening history as `Vec<NativeTrack>` JSON.
    pub fn youtube_history_json(
        &self,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let tracks = block_on(core_api::api::youtube_history(limit, mode, socks_port))
            .map_err(bridge_err)?;
        tracks_json(tracks)
    }

    /// Likes or unlikes a YouTube video.
    pub fn youtube_set_liked(
        &self,
        video_id: String,
        liked: bool,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<(), BridgeError> {
        let mode = parse_mode(&mode)?;
        block_on(core_api::api::youtube_set_liked(
            video_id, liked, mode, socks_port,
        ))
        .map_err(bridge_err)
    }

    /// Latest uploads of a YouTube channel (`@handle`, channel URL or `UC...`) as JSON.
    pub fn youtube_rss_fetch_json(
        &self,
        input: String,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let tracks = block_on(core_api::api::youtube_rss_fetch(
            input, limit, mode, socks_port,
        ))
        .map_err(bridge_err)?;
        tracks_json(tracks)
    }

    /// Imports a public playlist link from Spotify/Apple Music/Deezer/Tidal/Amazon Music.
    pub fn import_service_playlist_json(
        &self,
        input: String,
        limit: u32,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let imported = block_on(core_api::api::import_service_playlist(
            input, limit, mode, socks_port,
        ))
        .map_err(bridge_err)?;
        serde_json::to_string(&imported).map_err(|e| bridge_err(e.to_string()))
    }

    /// Detects a supported streaming service link without network I/O.
    pub fn detect_service_link_json(&self, input: String) -> Option<String> {
        core_api::api::detect_service_link_json(input)
    }

    /// Charts for an explicit provider (`"deezer"` or `"apple"`), as `Vec<NativeTrack>` JSON.
    pub fn catalog_charts_provider_json(
        &self,
        provider: String,
        country: Option<String>,
        mode: String,
        socks_port: Option<u16>,
    ) -> Result<String, BridgeError> {
        let mode = parse_mode(&mode)?;
        let tracks = block_on(core_api::api::catalog_charts_provider(
            provider, country, mode, socks_port,
        ))
        .map_err(bridge_err)?;
        tracks_json(tracks)
    }

    /// Chromaprint fingerprint of mono 16-bit PCM captured from the microphone.
    pub fn mic_fingerprint_pcm_json(
        &self,
        pcm_le_bytes: Vec<u8>,
        sample_rate: u32,
    ) -> Result<String, BridgeError> {
        block_on(core_api::api::mic_fingerprint_pcm_json(
            pcm_le_bytes,
            sample_rate,
        ))
        .map_err(bridge_err)
    }
}

fn tracks_json(tracks: Vec<CanonicalTrack>) -> Result<String, BridgeError> {
    let native: Vec<NativeTrack> = tracks.into_iter().map(map_track).collect();
    serde_json::to_string(&native).map_err(|e| bridge_err(e.to_string()))
}

fn which_binary(name: &str) -> Option<PathBuf> {
    let path_var = std::env::var_os("PATH")?;
    for dir in std::env::split_paths(&path_var) {
        let candidate = dir.join(format!("{name}{}", std::env::consts::EXE_SUFFIX));
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    None
}

fn reqwest_url_with_params(base: &str, params: &[(&str, &str)]) -> Result<String, BridgeError> {
    let mut url = reqwest::Url::parse(base).map_err(|e| bridge_err(e.to_string()))?;
    url.query_pairs_mut().extend_pairs(params.iter().copied());
    Ok(url.to_string())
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
    canonical.source_hints = track.source_hints;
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

/// Maps the Kotlin-facing TLS mode string (`system` / `pinned` / `self_signed`) to a sync client
/// TLS config; pinned modes require a 64-hex SHA-256 SPKI fingerprint.
fn sync_tls_config(
    tls_mode: Option<String>,
    tls_pin_sha256: Option<String>,
) -> Result<sync_engine::SyncTlsConfig, BridgeError> {
    let mode = tls_mode.unwrap_or_default();
    let pin = tls_pin_sha256.unwrap_or_default();
    match mode.trim().to_ascii_lowercase().as_str() {
        "" | "system" => Ok(sync_engine::SyncTlsConfig::system()),
        "pinned" => sync_engine::SyncTlsConfig::pinned(pin).map_err(bridge_err),
        "self_signed" | "self-signed" => {
            sync_engine::SyncTlsConfig::self_signed(pin).map_err(bridge_err)
        }
        other => Err(bridge_err(format!(
            "unsupported TLS mode '{other}' (expected system|pinned|self_signed)"
        ))),
    }
}

fn make_sync_client(
    mode: VpnMode,
    socks_port: Option<u16>,
    server_url: String,
    tls_mode: Option<String>,
    tls_pin_sha256: Option<String>,
) -> Result<sync_engine::SyncClient, BridgeError> {
    let client = make_client(mode, socks_port)?;
    let tls = sync_tls_config(tls_mode, tls_pin_sha256)?;
    sync_engine::SyncClient::with_tls(client, server_url, tls).map_err(bridge_err)
}

fn lan_server_slot() -> &'static Mutex<Option<sync_engine::LanServer>> {
    static SERVER: OnceLock<Mutex<Option<sync_engine::LanServer>>> = OnceLock::new();
    SERVER.get_or_init(|| Mutex::new(None))
}

/// Selects the first routable LAN IPv4 address from interface candidates.
///
/// Loopback (`127.0.0.0/8`), unspecified (`0.0.0.0`), link-local (`169.254.0.0/16`),
/// multicast/broadcast, invalid strings and IPv6 addresses are ignored. Returns `None` when no
/// usable LAN IPv4 candidate exists so callers can fall back to `127.0.0.1`.
pub fn advertised_lan_host(candidates: &[String]) -> Option<String> {
    candidates.iter().find_map(|candidate| {
        let ip: std::net::Ipv4Addr = candidate.trim().parse().ok()?;
        let usable = !ip.is_loopback()
            && !ip.is_unspecified()
            && !ip.is_link_local()
            && !ip.is_multicast()
            && !ip.is_broadcast();
        usable.then(|| ip.to_string())
    })
}

/// Starts the LAN server, retrying briefly when the previous server's listener is still being
/// torn down asynchronously by the runtime after `stop()` aborted its accept task.
fn start_lan_server_with_retry(
    config: sync_engine::LanServerConfig,
    initial: core_models::LanPlaybackState,
) -> Result<sync_engine::LanServer, BridgeError> {
    const BIND_RETRY_ATTEMPTS: usize = 30;
    const BIND_RETRY_DELAY: std::time::Duration = std::time::Duration::from_millis(5);
    let mut last_err = String::new();
    for attempt in 0..BIND_RETRY_ATTEMPTS {
        match block_on(sync_engine::LanServer::start_with_config(
            config.clone(),
            initial.clone(),
        )) {
            Ok(server) => return Ok(server),
            Err(err) => {
                let retryable = err.contains("LAN bind failed");
                last_err = err;
                if !retryable || attempt + 1 == BIND_RETRY_ATTEMPTS {
                    break;
                }
                std::thread::sleep(BIND_RETRY_DELAY);
            }
        }
    }
    Err(bridge_err(last_err))
}

/// Discovers the local IPv4 address used for the default route.
///
/// A UDP socket connected to a TEST-NET-1 address only performs a route lookup (no packet is
/// sent) and reports the source address of the outbound interface.
fn discover_local_lan_ipv4() -> Option<String> {
    let socket = std::net::UdpSocket::bind((std::net::Ipv4Addr::UNSPECIFIED, 0)).ok()?;
    socket
        .connect((std::net::Ipv4Addr::new(192, 0, 2, 1), 9))
        .ok()?;
    let ip = socket.local_addr().ok()?.ip().to_string();
    advertised_lan_host(&[ip])
}

fn lan_client_for(pairing_json: &str) -> Result<sync_engine::LanClient, BridgeError> {
    let pairing = sync_engine::LanPairing::from_json(pairing_json).map_err(bridge_err)?;
    sync_engine::LanClient::new(pairing).map_err(bridge_err)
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

fn lastfm_client(client: network::NetworkClient, api_key: &str, api_secret: &str) -> LastFmClient {
    let (key, secret) = core_models::public_keys::resolve_lastfm(api_key, api_secret);
    LastFmClient::new(client, key, secret)
        .with_base_url(base_for("lastfm", trackers::LASTFM_DEFAULT_BASE_URL))
}

fn vpn_settings() -> VpnSettings {
    let cfg = endpoints();
    VpnSettings {
        listen_host: cfg.vpn.listen_host.clone(),
        default_port: cfg.vpn.default_port,
        split: cfg.vpn.split_routing.clone(),
    }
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
        let engine = Arc::new(VpnEngine::new(path, vpn_settings()));
        *slot = Some(engine.clone());
        return Ok(engine);
    }
    if let Some(existing) = slot.as_ref() {
        return Ok(existing.clone());
    }
    let binary = resolve_singbox_binary()
        .ok_or_else(|| bridge_err("sing-box binary not found; call vpnInitialize first"))?;
    let engine = Arc::new(VpnEngine::new(binary, vpn_settings()));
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
        source_hints: t.source_hints,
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
        headers: s.headers,
        sponsorblock_skip_ranges: s
            .sponsorblock_skip_ranges
            .into_iter()
            .map(|range| NativeTimeRange {
                start_ms: range.start_ms,
                end_ms: range.end_ms,
            })
            .collect(),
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
    fn map_stream_preserves_headers_expiry_and_skip_ranges() {
        let mut headers = std::collections::HashMap::new();
        headers.insert("User-Agent".to_string(), "InnerTube-client-ua".to_string());
        let mapped = map_stream(AudioStreamResult {
            url_or_path: "https://rr1---sn.googlevideo.com/videoplayback".into(), // audit:allow-fixture-url
            codec: core_models::AudioCodec::Opus,
            container: "webm".into(),
            bitrate_kbps: 160,
            sample_rate_hz: 48_000,
            bit_depth: None,
            replay_gain_db: None,
            source_id: "youtube".into(),
            is_lossless: false,
            expires_at_ms: Some(1_800_000_000_000),
            sponsorblock_skip_ranges: vec![core_models::TimeRange {
                start_ms: 1_000,
                end_ms: 2_500,
            }],
            headers,
        });
        assert_eq!(mapped.expires_at_ms, Some(1_800_000_000_000));
        assert_eq!(
            mapped.headers.get("User-Agent").map(String::as_str),
            Some("InnerTube-client-ua")
        );
        assert_eq!(mapped.sponsorblock_skip_ranges.len(), 1);
        assert_eq!(mapped.sponsorblock_skip_ranges[0].start_ms, 1_000);
        assert_eq!(mapped.sponsorblock_skip_ranges[0].end_ms, 2_500);
    }

    #[test]
    fn native_bridge_exposes_embedded_public_keys() {
        let core = NativeCore::new();
        let value: serde_json::Value = serde_json::from_str(&core.public_keys_json()).unwrap();
        assert_eq!(value["lastfm"]["api_key"].as_str().unwrap().len(), 32);
        assert!(!value["acoustid"]["application_key"]
            .as_str()
            .unwrap()
            .is_empty());
    }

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

    #[test]
    fn sync_tls_config_normalizes_modes_and_requires_valid_pin() {
        let system = sync_tls_config(None, None).unwrap();
        assert_eq!(system.mode, sync_engine::TlsMode::System);
        assert!(system.pin_sha256.is_none());
        let pinned = sync_tls_config(Some("Pinned".into()), Some("AB".repeat(32))).unwrap();
        assert_eq!(pinned.mode, sync_engine::TlsMode::Pinned);
        assert_eq!(pinned.pin_sha256.as_deref(), Some("ab".repeat(32).as_str()));
        let self_signed =
            sync_tls_config(Some("self-signed".into()), Some("cd".repeat(32))).unwrap();
        assert_eq!(self_signed.mode, sync_engine::TlsMode::SelfSigned);
        assert!(sync_tls_config(Some("pinned".into()), None).is_err());
        assert!(sync_tls_config(Some("self_signed".into()), Some("not-hex".into())).is_err());
        assert!(sync_tls_config(Some("bogus".into()), None).is_err());
    }

    #[test]
    fn sync_probe_tls_returns_none_for_http_and_rejects_unknown_mode() {
        let core = NativeCore::new();
        let http = core
            .sync_probe_tls(
                "http://127.0.0.1:8787".into(),
                Some("pinned".into()),
                Some("ab".repeat(32)),
                "direct_only".into(),
                None,
            )
            .unwrap();
        assert_eq!(http, "none");
        assert!(core
            .sync_probe_tls(
                "https://sync.example.test".into(),
                Some("bogus".into()),
                None,
                "direct_only".into(),
                None,
            )
            .is_err());
        assert!(core
            .sync_login_json_tls(
                "https://sync.example.test".into(),
                "alice".into(),
                "hunter2".into(),
                Some("pinned".into()),
                None,
                "direct_only".into(),
                None,
            )
            .is_err());
    }

    #[test]
    fn sync_spki_fingerprint_pem_matches_generated_identity() {
        let identity = sync_engine::generate_self_signed_identity(&[]).unwrap();
        let core = NativeCore::new();
        let pem_fp = core
            .sync_spki_fingerprint_pem(identity.cert_pem.clone())
            .unwrap();
        assert_eq!(pem_fp, identity.spki_sha256_hex);
        assert_eq!(pem_fp.len(), 64);
        assert!(core.sync_spki_fingerprint_pem("not a pem".into()).is_err());
    }

    #[test]
    fn lan_pairing_roundtrip_through_bridge() {
        let core = NativeCore::new();
        let raw = core.lan_pairing_generate().unwrap();
        let parsed: serde_json::Value = serde_json::from_str(&raw).unwrap();
        assert_eq!(parsed["lanToken"].as_str().unwrap().len(), 64);
        assert!(parsed["peerId"].as_str().unwrap().starts_with("omnimusic-"));
        assert!(parsed.get("certFingerprint").is_none());
        let normalized = core.lan_pairing_parse(raw.clone()).unwrap();
        assert_eq!(normalized, raw);
        assert!(core
            .lan_pairing_parse("{\"peerId\":\"a\",\"lanToken\":\"short\"}".into())
            .is_err());
    }

    fn lan_initial_state() -> String {
        let mut track = core_models::CanonicalTrack::new("Song", vec!["Artist".into()]);
        track.id = "t1".into();
        let state = core_models::LanPlaybackState {
            track_id: Some("t1".into()),
            track: Some(track.clone()),
            position_ms: 10_000,
            is_playing: true,
            volume: 0.8,
            queue: vec![track],
            updated_at_ms: core_models::now_ms(),
            host_name: "Test Android".into(),
            jam_mode: false,
        };
        serde_json::to_string(&state).unwrap()
    }

    /// Mirrors `buildLanPlaybackStateJson` in the native Android client (NativeSyncCodec.kt).
    #[test]
    fn android_lan_state_fixture_deserializes_into_core_model() {
        let fixture = r#"{
            "track_id": "android:1a2b3c",
            "track": {
                "id": "android:1a2b3c",
                "title": "Song",
                "artists": ["Artist A", "Artist B"],
                "album": null,
                "year": null,
                "track_number": null,
                "duration_ms": 0,
                "isrc": null,
                "is_explicit": false,
                "has_clean_version": false,
                "cover_url": null,
                "local_cover_path": null,
                "local_path": null,
                "cache_status": "none",
                "bitrate_kbps": null,
                "container": null,
                "codec": null,
                "added_at_ms": 1790000000000,
                "source_hints": {},
                "cue": null
            },
            "position_ms": 42000,
            "is_playing": true,
            "volume": 1.0,
            "queue": [],
            "updated_at_ms": 1790000000000,
            "host_name": "Pixel",
            "jam_mode": false
        }"#;
        let state: core_models::LanPlaybackState = serde_json::from_str(fixture).unwrap();
        assert_eq!(state.track_id.as_deref(), Some("android:1a2b3c"));
        assert_eq!(state.position_ms, 42_000);
        assert!(state.is_playing);
        assert_eq!(state.volume, 1.0);
        assert_eq!(state.host_name, "Pixel");
        let track = state.track.as_ref().unwrap();
        assert_eq!(track.title, "Song");
        assert_eq!(
            track.artists,
            vec!["Artist A".to_string(), "Artist B".to_string()]
        );
        assert_eq!(track.cache_status, core_models::CacheStatus::None);
    }

    /// The LAN server slot is process-global, so tests that start/stop it must not overlap.
    fn lan_test_lock() -> std::sync::MutexGuard<'static, ()> {
        static LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());
        LOCK.lock().unwrap_or_else(|e| e.into_inner())
    }

    #[test]
    fn lan_authenticated_server_roundtrip_over_plain_and_tls() {
        let _lan_guard = lan_test_lock();
        let core = NativeCore::new();
        for use_tls in [false, true] {
            let initial = lan_initial_state();
            let started = core
                .lan_server_start_authenticated(0, initial.clone(), None, false, use_tls)
                .unwrap();
            let value: serde_json::Value = serde_json::from_str(&started).unwrap();
            let addr = value["addr"].as_str().unwrap().to_string();
            let pairing = value["pairing"].as_str().unwrap().to_string();
            assert!(addr.starts_with("127.0.0.1:"), "addr={addr}");

            let parsed: serde_json::Value = serde_json::from_str(&pairing).unwrap();
            assert_eq!(parsed["lanToken"].as_str().unwrap().len(), 64);
            assert_eq!(
                parsed.get("certFingerprint").is_some(),
                use_tls,
                "use_tls={use_tls} pairing={pairing}"
            );

            let ping: serde_json::Value = serde_json::from_str(
                &core
                    .lan_client_ping_json(addr.clone(), pairing.clone())
                    .unwrap(),
            )
            .unwrap();
            assert!(ping["server_time_ms"].as_i64().unwrap() > 0);
            assert!(ping["rtt_ms"].as_u64().is_some());
            assert!(ping["offset_ms"].as_i64().is_some());

            let state: serde_json::Value = serde_json::from_str(
                &core
                    .lan_client_get_state_json(addr.clone(), pairing.clone())
                    .unwrap(),
            )
            .unwrap();
            assert_eq!(state["track_id"].as_str(), Some("t1"));
            assert_eq!(state["position_ms"].as_u64(), Some(10_000));

            // Pushing a newer state wins under LWW.
            let mut next: serde_json::Value = serde_json::from_str(&initial).unwrap();
            next["position_ms"] = serde_json::json!(42_000);
            next["updated_at_ms"] = serde_json::json!(core_models::now_ms() + 5_000);
            let accepted: serde_json::Value = serde_json::from_str(
                &core
                    .lan_client_set_state_json(addr.clone(), next.to_string(), pairing.clone())
                    .unwrap(),
            )
            .unwrap();
            assert_eq!(accepted["position_ms"].as_u64(), Some(42_000));

            // The running server exposes the same pairing for the UI.
            assert_eq!(core.lan_server_pairing().as_deref(), Some(pairing.as_str()));

            // A wrong token is rejected with 401 semantics and no state leak.
            let mut wrong_pairing: serde_json::Value = serde_json::from_str(&pairing).unwrap();
            wrong_pairing["lanToken"] = serde_json::json!("ff".repeat(32));
            let error = core
                .lan_client_get_state_json(addr.clone(), wrong_pairing.to_string())
                .unwrap_err();
            assert!(error.to_string().contains("401"), "{error}");
        }
        assert!(core.lan_server_stop());
        assert!(!core.lan_server_stop());
        assert!(core.lan_server_pairing().is_none());
        assert!(core.lan_server_set_state_json(lan_initial_state()).is_err());
    }

    #[test]
    fn advertised_lan_host_filters_non_lan_candidates_and_picks_first_ipv4() {
        assert_eq!(crate::advertised_lan_host(&[]), None);
        let only_loopback_and_invalid = vec![
            "127.0.0.1".to_string(),
            "127.10.20.30".to_string(),
            "0.0.0.0".to_string(),
            "::1".to_string(),
            "fe80::1".to_string(),
            "169.254.10.2".to_string(),
            "not-an-ip".to_string(),
            "".to_string(),
            "224.0.0.251".to_string(),
            "255.255.255.255".to_string(),
        ];
        assert_eq!(crate::advertised_lan_host(&only_loopback_and_invalid), None);

        let candidates = vec![
            "127.0.0.1".to_string(),
            "0.0.0.0".to_string(),
            "fe80::1".to_string(),
            "not-an-ip".to_string(),
            " 192.168.1.42 ".to_string(),
            "10.0.0.7".to_string(),
        ];
        assert_eq!(
            crate::advertised_lan_host(&candidates).as_deref(),
            Some("192.168.1.42")
        );
        let ipv6_only = vec!["::1".to_string(), "fe80::abcd".to_string()];
        assert_eq!(crate::advertised_lan_host(&ipv6_only), None);
    }

    #[test]
    fn lan_authenticated_server_advertises_lan_addr_when_bound_to_lan() {
        let _lan_guard = lan_test_lock();
        let core = NativeCore::new();
        let initial = lan_initial_state();
        let started = core
            .lan_server_start_authenticated(0, initial, None, true, false)
            .unwrap();
        let value: serde_json::Value = serde_json::from_str(&started).unwrap();
        let addr = value["addr"].as_str().unwrap().to_string();
        let (host, port_text) = addr.rsplit_once(':').expect("addr must be host:port");
        let port: u16 = port_text.parse().expect("addr must carry a numeric port");
        assert!(port > 0);
        if host != "127.0.0.1" {
            // Advertised hosts must be routable LAN IPv4 addresses (never loopback/unspecified).
            assert_eq!(
                crate::advertised_lan_host(&[host.to_string()]).as_deref(),
                Some(host)
            );
        }
        let pairing = value["pairing"].as_str().unwrap().to_string();

        // A 0.0.0.0 bind is always reachable through loopback on the same port.
        let loopback_addr = format!("127.0.0.1:{port}");
        let ping: serde_json::Value = serde_json::from_str(
            &core
                .lan_client_ping_json(loopback_addr, pairing.clone())
                .unwrap(),
        )
        .unwrap();
        assert!(ping["server_time_ms"].as_i64().unwrap() > 0);

        assert!(core.lan_server_stop());
        assert!(core.lan_server_pairing().is_none());
    }

    #[test]
    fn lan_server_restart_reuses_fixed_port_without_leaking() {
        let _lan_guard = lan_test_lock();
        let core = NativeCore::new();
        let initial = lan_initial_state();
        // Reserve an ephemeral port and release it so the server can bind it.
        let port = {
            let listener = std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap();
            listener.local_addr().unwrap().port()
        };
        for round in 0..5 {
            let started = core
                .lan_server_start_authenticated(port, initial.clone(), None, false, false)
                .unwrap_or_else(|e| panic!("round {round} restart failed: {e}"));
            let value: serde_json::Value = serde_json::from_str(&started).unwrap();
            let addr = value["addr"].as_str().unwrap().to_string();
            assert_eq!(addr, format!("127.0.0.1:{port}"));
            let pairing = value["pairing"].as_str().unwrap().to_string();
            let ping: serde_json::Value =
                serde_json::from_str(&core.lan_client_ping_json(addr, pairing).unwrap()).unwrap();
            assert!(ping["server_time_ms"].as_i64().unwrap() > 0);
        }
        assert!(core.lan_server_stop());
        assert!(!core.lan_server_stop());
        // After the final stop the port is released (the runtime drops the listener promptly).
        let mut bound = None;
        for _ in 0..100 {
            match std::net::TcpListener::bind(("127.0.0.1", port)) {
                Ok(listener) => {
                    bound = Some(listener);
                    break;
                }
                Err(_) => std::thread::sleep(std::time::Duration::from_millis(5)),
            }
        }
        let listener = bound.expect("stopped LAN server must release its TCP port");
        drop(listener);
    }

    #[test]
    fn lan_server_start_and_stop_are_serialized_across_threads() {
        let _lan_guard = lan_test_lock();
        let core = NativeCore::new();
        let initial = lan_initial_state();
        for _ in 0..25 {
            while core.lan_server_stop() {}
            let barrier = std::sync::Barrier::new(2);
            let (start_ok, stop_result) = std::thread::scope(|scope| {
                let start_handle = scope.spawn(|| {
                    barrier.wait();
                    core.lan_server_start_authenticated(0, initial.clone(), None, false, false)
                });
                let stop_handle = scope.spawn(|| {
                    barrier.wait();
                    core.lan_server_stop()
                });
                (
                    start_handle.join().unwrap().is_ok(),
                    stop_handle.join().unwrap(),
                )
            });
            assert!(start_ok, "loopback start must succeed on port 0");
            let running = core.lan_server_pairing().is_some();
            // Either stop linearized before the start (returns false, server stays) or after
            // it (returns true and the started server is gone).
            assert_eq!(running, !stop_result);
            assert_eq!(
                core.lan_server_set_state_json(initial.clone()).is_ok(),
                running
            );
            assert_eq!(core.lan_server_stop(), running);
            assert!(!core.lan_server_stop());
            assert!(core.lan_server_pairing().is_none());
        }
    }

    /// The source registry is process-global, so tests that mutate it must not overlap.
    fn sources_test_lock() -> std::sync::MutexGuard<'static, ()> {
        static LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());
        LOCK.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn reset_sources(core: &NativeCore) {
        let _ = core.sources_configure(
            String::new(),
            String::new(),
            String::new(),
            String::new(),
            String::new(),
            "[]".to_string(),
            String::new(),
        );
        let _ = core.deezer_logout();
        let _ = core.qobuz_logout();
    }

    /// Serializes source-registry tests and resets the global registry before and after.
    struct SourcesTestGuard {
        _lock: std::sync::MutexGuard<'static, ()>,
        core: NativeCore,
    }

    impl SourcesTestGuard {
        fn new() -> Self {
            let lock = sources_test_lock();
            let core = NativeCore::new();
            reset_sources(&core);
            Self { _lock: lock, core }
        }
    }

    impl Drop for SourcesTestGuard {
        fn drop(&mut self) {
            reset_sources(&self.core);
        }
    }

    fn assert_status_payload(raw: &str) {
        let value: serde_json::Value =
            serde_json::from_str(raw).unwrap_or_else(|e| panic!("status must be JSON: {e}: {raw}"));
        let cascade = value["cascade_order"]
            .as_array()
            .unwrap_or_else(|| panic!("cascade_order must be an array: {raw}"));
        assert!(
            !cascade.is_empty(),
            "cascade_order must not be empty: {raw}"
        );
        assert_eq!(
            cascade.last().and_then(serde_json::Value::as_str),
            Some("preview"),
            "preview must be the last cascade stage: {raw}"
        );
        for key in [
            "deezer",
            "qobuz",
            "monochrome",
            "jiosaavn",
            "soundcloud",
            "bandcamp",
            "relays",
            "preview",
        ] {
            assert!(value.get(key).is_some(), "status is missing '{key}': {raw}");
        }
        assert!(value["deezer"]["logged_in"].is_boolean(), "{raw}");
        assert!(value["qobuz"]["configured"].is_boolean(), "{raw}");
        assert!(value["monochrome"]["configured"].is_boolean(), "{raw}");
        assert!(value["monochrome"]["servers"].is_array(), "{raw}");
        assert!(value["relays"]["count"].is_number(), "{raw}");
        // 30-second previews are disabled by default: only full-length streams are allowed.
        assert_eq!(value["preview"]["enabled"].as_bool(), Some(false), "{raw}");
    }

    #[test]
    fn sources_configure_and_status_expose_cascade_order_with_preview_last() {
        let guard = SourcesTestGuard::new();
        let core = &guard.core;
        assert_status_payload(&core.sources_status_json());
        let configured = core
            .sources_configure(
                String::new(),
                String::new(),
                String::new(),
                String::new(),
                String::new(),
                "[]".to_string(),
                String::new(),
            )
            .unwrap();
        assert_status_payload(&configured);
    }

    #[test]
    fn sources_configure_rejects_malformed_monochrome_servers() {
        let guard = SourcesTestGuard::new();
        let core = &guard.core;
        assert!(core
            .sources_configure(
                String::new(),
                String::new(),
                String::new(),
                String::new(),
                String::new(),
                "not-json".to_string(),
                String::new(),
            )
            .is_err());
        // A rejected configuration must leave the registry in a valid, readable state.
        assert_status_payload(&core.sources_status_json());
    }

    #[test]
    fn sources_logout_returns_status_payload_and_rejects_invalid_inputs_without_network() {
        let guard = SourcesTestGuard::new();
        let core = &guard.core;
        assert_status_payload(&core.deezer_logout());
        assert_status_payload(&core.qobuz_logout());

        assert!(core.deezer_login("x".into(), "bogus".into(), None).is_err());
        assert!(core
            .deezer_login(String::new(), "direct_only".into(), None)
            .is_err());
        assert!(core
            .qobuz_login(String::new(), String::new(), "direct_only".into(), None,)
            .is_err());
        assert!(core
            .qobuz_login_token(String::new(), "direct_only".into(), None)
            .is_err());
        assert!(core
            .deezer_flow_tracks_json(10, "bogus".into(), None)
            .is_err());
        assert!(core.catalog_charts_json("bogus".into(), None).is_err());
    }

    #[test]
    fn native_track_mapping_preserves_source_hints() {
        let mut track = CanonicalTrack::new("Song", vec!["Artist".into()]);
        track.source_hints.insert("deezer".into(), "12345".into());
        track.source_hints.insert("qobuz".into(), "67890".into());
        track.source_hints.insert("youtube".into(), "vid123".into());
        let mapped = map_track(track);
        assert_eq!(mapped.youtube_id.as_deref(), Some("vid123"));
        assert_eq!(
            mapped.source_hints.get("deezer").map(String::as_str),
            Some("12345")
        );
        assert_eq!(
            mapped.source_hints.get("qobuz").map(String::as_str),
            Some("67890")
        );
        assert_eq!(
            mapped.source_hints.get("youtube").map(String::as_str),
            Some("vid123")
        );
        let value = serde_json::to_value(&mapped).unwrap();
        assert_eq!(value["source_hints"]["deezer"], "12345");
    }

    #[test]
    fn resolve_and_download_reject_invalid_mode_with_source_hints() {
        let core = NativeCore::new();
        let mut hints = std::collections::HashMap::new();
        hints.insert("deezer".to_string(), "12345".to_string());
        hints.insert("youtube".to_string(), "vid123".to_string());
        assert!(core
            .resolve_catalog_track(
                "Song".into(),
                vec!["Artist".into()],
                None,
                0,
                None,
                None,
                "bogus".into(),
                None,
                None,
                hints.clone(),
            )
            .is_err());
        assert!(core
            .download_catalog_track(
                "Song".into(),
                vec!["Artist".into()],
                None,
                0,
                None,
                "missing-dir".into(),
                "auto".into(),
                None,
                "bogus".into(),
                None,
                hints,
            )
            .is_err());
    }
}
