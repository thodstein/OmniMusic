//! Level 4 of the audio cascade: YouTube video-to-audio fallback.
//!
//! Uses the anonymous InnerTube player/search endpoints (resolving non-music YouTube videos when
//! YTM misses) and enriches the stream with SponsorBlock `music_offtopic` / intro / outro ranges.

use async_trait::async_trait;
use core_models::{AudioStreamResult, CanonicalTrack, QualityProfile, SearchFilter};
use network::NetworkClient;
use plugin_traits::{MusicSource, SourceError};

use crate::sponsorblock::SponsorBlockClient;
use crate::ytm::{YtmSource, YTM_DEFAULT_BASE_URL};

#[derive(Debug, Clone)]
pub struct YoutubeVideoFallback {
    ytm: YtmSource,
    sponsorblock: Option<SponsorBlockClient>,
}

impl YoutubeVideoFallback {
    pub fn new(
        network: NetworkClient,
        ytm_base_url: impl Into<String>,
        sponsorblock_base_url: Option<String>,
        sponsorblock_categories: Vec<String>,
    ) -> Self {
        let ytm = YtmSource::with_base_url(network.clone(), ytm_base_url);
        let sponsorblock = sponsorblock_base_url
            .map(|base| SponsorBlockClient::new(network, base, sponsorblock_categories));
        Self { ytm, sponsorblock }
    }

    pub fn with_defaults(network: NetworkClient) -> Self {
        Self {
            ytm: YtmSource::with_base_url(network.clone(), YTM_DEFAULT_BASE_URL),
            sponsorblock: Some(SponsorBlockClient::with_defaults(network)),
        }
    }

    async fn enrich_sponsorblock(&self, video_id: &str, stream: &mut AudioStreamResult) {
        let Some(block) = &self.sponsorblock else {
            return;
        };
        match block.skip_ranges(video_id).await {
            Ok(ranges) => stream.sponsorblock_skip_ranges = ranges,
            Err(_) => {
                // SponsorBlock is best-effort; the stream itself stays playable without ranges.
            }
        }
    }
}

#[async_trait]
impl MusicSource for YoutubeVideoFallback {
    fn source_id(&self) -> &str {
        "youtube_video"
    }

    async fn search(
        &self,
        query: &str,
        filter: &SearchFilter,
    ) -> Result<Vec<CanonicalTrack>, SourceError> {
        let limit = if filter.limit == 0 {
            20
        } else {
            filter.limit as usize
        };
        // Appending "audio" biases regular YouTube uploads over music videos in fallback searches.
        self.ytm
            .search_tracks(&format!("{query} audio"), limit)
            .await
    }

    async fn resolve_stream(
        &self,
        track: &CanonicalTrack,
        quality: &QualityProfile,
    ) -> Result<AudioStreamResult, SourceError> {
        let mut last_error = None;
        if let Some(video_id) = track.source_hints.get("youtube") {
            match self.ytm.resolve_video(video_id, quality).await {
                Ok(mut stream) => {
                    self.enrich_sponsorblock(video_id, &mut stream).await;
                    stream.source_id = self.source_id().into();
                    return Ok(stream);
                }
                Err(err) => last_error = Some(err),
            }
        }
        // Fallback search across regular YouTube uploads for a matching video.
        let query = format!(
            "{} {}",
            track.artists.first().cloned().unwrap_or_default(),
            track.title
        );
        let mut candidates = self.ytm.search_tracks(query.trim(), 5).await.map_err(|e| {
            SourceError::Network(format!(
                "video fallback search failed: {e}; previous: {}",
                last_error
                    .as_ref()
                    .map(ToString::to_string)
                    .unwrap_or_default()
            ))
        })?;
        candidates.retain(|candidate| {
            let duration_ok = track.duration_ms == 0
                || candidate.duration_ms == 0
                || candidate.duration_ms.abs_diff(track.duration_ms) <= 15_000;
            !crate::is_parasite_title(&track.title, &candidate.title) && duration_ok
        });
        for candidate in candidates {
            if let Some(video_id) = candidate.source_hints.get("youtube") {
                if let Ok(mut stream) = self.ytm.resolve_video(video_id, quality).await {
                    self.enrich_sponsorblock(video_id, &mut stream).await;
                    stream.source_id = self.source_id().into();
                    return Ok(stream);
                }
            }
        }
        Err(last_error.unwrap_or(SourceError::NotFound))
    }
}
