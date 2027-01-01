//! `MusicSource` adapter that resolves existing Deezer hints into full-length
//! streams (local decryption proxy URL for encrypted CDN media).

use std::collections::HashMap;

use async_trait::async_trait;
use core_models::{AudioCodec, AudioStreamResult, CanonicalTrack, QualityProfile, SearchFilter};
use network::NetworkClient;
use plugin_traits::{MusicSource, SourceError};

use crate::client::{prepare_stream_with_endpoints_cap, track_id_of, DeezerEndpoints};
pub use crate::client::{DeezerAccountInfo, DeezerSession, DeezerStreamPlan};
use crate::proxy::register_decrypt_route;

/// Deezer full-length streaming source backed by an ARL session.
#[derive(Clone)]
pub struct DeezerFullSource {
    network: NetworkClient,
    session: DeezerSession,
    endpoints: DeezerEndpoints,
}

impl DeezerFullSource {
    /// Builds the source with production Deezer endpoints.
    pub fn new(network: NetworkClient, session: DeezerSession) -> Self {
        Self {
            network,
            session,
            endpoints: DeezerEndpoints::default(),
        }
    }

    /// Builds the source with explicit endpoints (used by local mock tests).
    pub fn with_endpoints(
        network: NetworkClient,
        session: DeezerSession,
        endpoints: DeezerEndpoints,
    ) -> Self {
        Self {
            network,
            session,
            endpoints,
        }
    }

    /// Resolves the track's full-length CDN stream plan (or its 30-second
    /// preview fallback when Deezer refuses full media).
    pub async fn prepare_stream(
        &self,
        track_id: &str,
        prefer_lossless: bool,
    ) -> Result<DeezerStreamPlan, String> {
        self.prepare_stream_with_cap(track_id, prefer_lossless, None)
            .await
    }

    /// Like [`Self::prepare_stream`], with an optional maximum bitrate (kbps)
    /// that prevents requesting any Deezer media tier above the cap.
    pub async fn prepare_stream_with_cap(
        &self,
        track_id: &str,
        prefer_lossless: bool,
        max_bitrate_kbps: Option<u32>,
    ) -> Result<DeezerStreamPlan, String> {
        prepare_stream_with_endpoints_cap(
            &self.network,
            &self.session,
            track_id,
            prefer_lossless,
            max_bitrate_kbps,
            &self.endpoints,
        )
        .await
    }

    /// Returns a playable URL: a loopback decrypting proxy URL for encrypted
    /// media, or the CDN URL itself for plain (preview) streams.
    pub fn media_url_for(&self, plan: &DeezerStreamPlan) -> Result<String, String> {
        register_decrypt_route(self.network.clone(), plan)
    }
}

#[async_trait]
impl MusicSource for DeezerFullSource {
    fn source_id(&self) -> &str {
        "deezer"
    }

    async fn search(
        &self,
        _query: &str,
        _filter: &SearchFilter,
    ) -> Result<Vec<CanonicalTrack>, SourceError> {
        Err(SourceError::Unsupported(
            "deezer full source resolves existing deezer hints".into(),
        ))
    }

    async fn resolve_stream(
        &self,
        track: &CanonicalTrack,
        quality: &QualityProfile,
    ) -> Result<AudioStreamResult, SourceError> {
        let raw_id = track
            .source_hints
            .get("deezer")
            .or_else(|| track.source_hints.get("deezer_full"))
            .ok_or_else(|| {
                SourceError::Unsupported(
                    "Deezer: трек не содержит deezer id (source_hints.deezer)".into(),
                )
            })?;
        let track_id = track_id_of(raw_id);
        if track_id.is_empty() {
            return Err(SourceError::Unsupported(
                "Deezer: некорректный deezer id в source_hints".into(),
            ));
        }

        if let Some(cap) = quality.max_bitrate_kbps {
            if cap < 64 {
                return Err(SourceError::Unsupported(format!(
                    "Deezer: нет доступного формата потока в пределах лимита битрейта ({cap} кбит/с)"
                )));
            }
        }

        let plan = self
            .prepare_stream_with_cap(&track_id, quality.prefer_lossless, quality.max_bitrate_kbps)
            .await
            .map_err(SourceError::Network)?;
        if plan.preview {
            return Err(SourceError::Unsupported(
                "Deezer: доступен только 30-сек превью (нужна подписка или другой трек)".into(),
            ));
        }

        let url = self.media_url_for(&plan).map_err(SourceError::Network)?;
        let upper = plan.format.to_ascii_uppercase();
        let is_flac = upper.contains("FLAC");
        let codec = if is_flac {
            AudioCodec::Flac
        } else {
            AudioCodec::Mp3
        };
        let container = if is_flac { "flac" } else { "mp3" }.to_string();
        let bitrate_kbps = if is_flac {
            1411
        } else if upper.contains("320") {
            320
        } else if upper.contains("128") {
            128
        } else if upper.contains("64") {
            64
        } else {
            96
        };
        let bit_depth = if is_flac { Some(16) } else { None };
        let replay_gain_db = if plan.gain_db.is_finite() && plan.gain_db != 0.0 {
            Some(plan.gain_db as f32)
        } else {
            None
        };

        Ok(AudioStreamResult {
            url_or_path: url,
            codec,
            container,
            bitrate_kbps,
            sample_rate_hz: 44100,
            bit_depth,
            replay_gain_db,
            source_id: "deezer".to_string(),
            is_lossless: is_flac,
            sponsorblock_skip_ranges: Vec::new(),
            headers: HashMap::new(),
            expires_at_ms: Some(core_models::now_ms().saturating_add(30 * 60 * 1000)),
        })
    }
}
