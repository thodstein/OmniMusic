//! Provider contracts for OmniMusic. Adapters are statically linked Rust implementations; Dart never
//! calls external APIs directly. All traits are object-safe.

use async_trait::async_trait;
use core_models::{
    AudioStreamResult, CanonicalTrack, IcyMetadataEvent, LyricsPayload, PlaybackHistoryEvent,
    QualityProfile, RadioStation, SearchFilter, VpnMode, VpnNodeSummary, VpnStatus,
};

/// Errors returned by catalog and stream sources.
#[derive(Debug, thiserror::Error)]
pub enum SourceError {
    #[error("network error: {0}")]
    Network(String),
    #[error("parsing error: {0}")]
    Parse(String),
    #[error("source is unsupported for this operation: {0}")]
    Unsupported(String),
    #[error("no matching stream found")]
    NotFound,
    #[error("stream URL expired and must be re-resolved")]
    Expired,
    #[error("proxy is required for this route but is not running")]
    ProxyUnavailable,
}

/// Contract for metadata + audio stream providers (YTM, lossless relays, SoundCloud, ...).
#[async_trait]
pub trait MusicSource: Send + Sync {
    fn source_id(&self) -> &str;

    async fn search(
        &self,
        query: &str,
        filter: &SearchFilter,
    ) -> Result<Vec<CanonicalTrack>, SourceError>;

    async fn resolve_stream(
        &self,
        track: &CanonicalTrack,
        quality: &QualityProfile,
    ) -> Result<AudioStreamResult, SourceError>;

    async fn fetch_album(&self, album_id: &str) -> Result<Vec<CanonicalTrack>, SourceError> {
        let _ = album_id;
        Err(SourceError::Unsupported(format!(
            "{} does not implement fetch_album",
            self.source_id()
        )))
    }

    async fn fetch_artist(&self, artist_id: &str) -> Result<Vec<CanonicalTrack>, SourceError> {
        let _ = artist_id;
        Err(SourceError::Unsupported(format!(
            "{} does not implement fetch_artist",
            self.source_id()
        )))
    }
}

/// Discovery provider (similar tracks, genre radios).
#[async_trait]
pub trait MetadataSource: Send + Sync {
    fn provider_id(&self) -> &str;

    async fn fetch_similar_tracks(
        &self,
        track: &CanonicalTrack,
        limit: usize,
    ) -> Result<Vec<CanonicalTrack>, SourceError>;

    async fn fetch_genre_radios(&self, genre: &str) -> Result<Vec<CanonicalTrack>, SourceError>;
}

/// Lyrics provider (LRCLIB, NetEase, YTM).
#[async_trait]
pub trait LyricsProvider: Send + Sync {
    fn provider_id(&self) -> &str;

    async fn fetch_lyrics(
        &self,
        track: &CanonicalTrack,
    ) -> Result<Option<LyricsPayload>, SourceError>;
}

/// Local playback tracker / scrobbler.
#[async_trait]
pub trait TrackerProvider: Send + Sync {
    fn provider_id(&self) -> &str;

    async fn record_playback(&self, event: &PlaybackHistoryEvent) -> Result<(), SourceError>;

    async fn scrobble(&self, track: &CanonicalTrack, timestamp_ms: i64) -> Result<(), SourceError>;
}

/// Radio module error (contract from 04_ТЗ_Модуль_Радио).
#[derive(Debug, thiserror::Error)]
pub enum RadioError {
    #[error("Network failure: {0}")]
    Network(String),
    #[error("Parsing error: {0}")]
    Parse(String),
    #[error("IO error: {0}")]
    Io(#[from] std::io::Error),
    #[error("DNS SRV resolve failure")]
    DnsResolveFailed,
}

/// Radio provider contract (04_ТЗ_Модуль_Радио).
#[async_trait]
pub trait RadioProvider: Send + Sync {
    async fn search_stations(
        &self,
        query: &str,
        tag: Option<&str>,
        country: Option<&str>,
    ) -> Result<Vec<RadioStation>, RadioError>;

    async fn resolve_playlist_url(&self, input_url: &str) -> Result<String, RadioError>;

    async fn load_fallback_catalog(
        &self,
        json_content: &str,
    ) -> Result<Vec<RadioStation>, RadioError>;

    /// Stops an active recording started via `RadioEngine::start_recording` and returns the
    /// path of the recorded file(s). `StreamRecordingConfig` is accepted by
    /// `RadioEngine::start_recording` directly because it needs the resolved stream URL.
    async fn stop_stream_recording(&self, station_id: &str) -> Result<String, RadioError>;

    fn parse_icy_metadata(&self, raw_metadata: &str) -> IcyMetadataEvent;
}

/// VPN engine error.
#[derive(Debug, thiserror::Error)]
pub enum VpnError {
    #[error("invalid VPN configuration: {0}")]
    InvalidConfig(String),
    #[error("VPN process error: {0}")]
    Process(String),
    #[error("VPN network error: {0}")]
    Network(String),
    #[error("VPN is not running")]
    NotRunning,
    #[error("IO error: {0}")]
    Io(#[from] std::io::Error),
}

/// In-app proxy lifecycle contract.
#[async_trait]
pub trait VpnProvider: Send + Sync {
    async fn start(
        &self,
        mode: VpnMode,
        port: u16,
        config_override: Option<&str>,
    ) -> Result<VpnStatus, VpnError>;

    async fn stop(&self) -> Result<VpnStatus, VpnError>;

    fn status(&self) -> VpnStatus;

    async fn refresh_nodes(&self, subscription_url: &str) -> Result<Vec<VpnNodeSummary>, VpnError>;

    async fn select_fastest_node(&self) -> Result<Option<VpnNodeSummary>, VpnError>;
}

/// Compile-time proof that the traits stay object-safe for the resolver/service registries.
#[cfg(test)]
mod tests {
    use super::*;

    fn _assert_object_safe(
        _: Option<Box<dyn MusicSource>>,
        _: Option<Box<dyn MetadataSource>>,
        _: Option<Box<dyn LyricsProvider>>,
        _: Option<Box<dyn TrackerProvider>>,
        _: Option<Box<dyn RadioProvider>>,
        _: Option<Box<dyn VpnProvider>>,
    ) {
    }
}
