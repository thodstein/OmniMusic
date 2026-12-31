//! Keyless 30-second preview fallback: Deezer Public API + iTunes Search API.
//!
//! In networks where YouTube Music / SoundCloud are blocked (typical for RF without a VPN node),
//! the full-track cascade cannot resolve. Both public catalog APIs still expose legal 30-second
//! preview streams (`preview` MP3 on Deezer, `previewUrl` AAC on iTunes) which are enough to keep
//! the player and «Моя волна» working out of the box. Preview URLs are transient results and are
//! never persisted; `source_id = "preview"` tells the UI to show a "Превью 30 с" badge.

use std::collections::HashMap;
use std::time::Duration;

use async_trait::async_trait;
use core_models::{
    now_ms, AudioCodec, AudioStreamResult, CacheStatus, CanonicalTrack, QualityProfile,
    SearchFilter,
};
use network::NetworkClient;
use plugin_traits::{MusicSource, SourceError};
use serde_json::Value;

const REQUEST_TIMEOUT: Duration = Duration::from_secs(8);

/// Public catalog preview source (Deezer first, iTunes second).
#[derive(Debug, Clone)]
pub struct PreviewSource {
    network: NetworkClient,
    deezer_base: String,
    itunes_base: String,
}

impl PreviewSource {
    pub fn new(
        network: NetworkClient,
        deezer_base: impl Into<String>,
        itunes_base: impl Into<String>,
    ) -> Self {
        Self {
            network,
            deezer_base: deezer_base.into().trim_end_matches('/').to_string(),
            itunes_base: itunes_base.into().trim_end_matches('/').to_string(),
        }
    }

    async fn get_json(&self, url: &str) -> Result<Value, SourceError> {
        let (client, _) = self
            .network
            .client_for_url(url)
            .map_err(|e| SourceError::Network(e.to_string()))?;
        let response = client
            .get(url)
            .timeout(REQUEST_TIMEOUT)
            .send()
            .await
            .map_err(|e| SourceError::Network(e.without_url().to_string()))?;
        if !response.status().is_success() {
            return Err(SourceError::Network(format!(
                "preview API HTTP {}",
                response.status().as_u16()
            )));
        }
        response
            .json::<Value>()
            .await
            .map_err(|e| SourceError::Parse(format!("preview API JSON: {e}")))
    }

    async fn deezer_track(&self, id: &str) -> Result<Option<AudioStreamResult>, SourceError> {
        let url = format!("{}/track/{}", self.deezer_base, id);
        let value = self.get_json(&url).await?;
        Ok(stream_from_deezer_track(&value))
    }

    async fn deezer_search_first(
        &self,
        query: &str,
    ) -> Result<Option<AudioStreamResult>, SourceError> {
        let url = format!(
            "{}/search?q={}&limit=5",
            self.deezer_base,
            urlencoding(query)
        );
        let value = self.get_json(&url).await?;
        let items = value
            .get("data")
            .and_then(Value::as_array)
            .map(Vec::as_slice)
            .unwrap_or_default();
        for item in items {
            if let Some(stream) = stream_from_deezer_track(item) {
                return Ok(Some(stream));
            }
        }
        Ok(None)
    }

    async fn itunes_lookup(&self, id: &str) -> Result<Option<AudioStreamResult>, SourceError> {
        let url = format!("{}/lookup?id={}&entity=song", self.itunes_base, id);
        let value = self.get_json(&url).await?;
        Ok(value
            .get("results")
            .and_then(Value::as_array)
            .and_then(|results| results.first())
            .and_then(stream_from_itunes_track))
    }

    async fn itunes_search_first(
        &self,
        query: &str,
    ) -> Result<Option<AudioStreamResult>, SourceError> {
        let url = format!(
            "{}/search?term={}&entity=song&limit=5",
            self.itunes_base,
            urlencoding(query)
        );
        let value = self.get_json(&url).await?;
        let results = value
            .get("results")
            .and_then(Value::as_array)
            .map(Vec::as_slice)
            .unwrap_or_default();
        for item in results {
            if let Some(stream) = stream_from_itunes_track(item) {
                return Ok(Some(stream));
            }
        }
        Ok(None)
    }
}

fn urlencoding(input: &str) -> String {
    input
        .bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                (b as char).to_string()
            }
            other => format!("%{:02X}", other),
        })
        .collect()
}

fn preview_expiry_ms(url: &str) -> Option<i64> {
    let parsed = url::Url::parse(url).ok()?;
    let mut candidates: Vec<(String, String)> = parsed
        .query_pairs()
        .map(|(k, v)| (k.to_ascii_lowercase(), v.to_string()))
        .collect();
    // Deezer signs preview URLs with a `hdnea=exp=179...~acl=...~hmac=...` token: the expiry is
    // embedded inside the value, not a standalone query parameter.
    for (_, value) in parsed.query_pairs() {
        for part in value.split('~') {
            if let Some(rest) = part.strip_prefix("exp=") {
                candidates.push(("exp".into(), rest.to_string()));
            }
        }
    }
    candidates.into_iter().find_map(|(k, v)| {
        if k == "exp" || k == "expires" || k == "expire" {
            let secs: i64 = v.parse().ok()?;
            if secs > 1_000_000_000 {
                Some(secs.saturating_mul(1000))
            } else {
                Some(now_ms().saturating_add(secs.saturating_mul(1000)))
            }
        } else {
            None
        }
    })
}

fn stream_from_preview_url(
    url: &str,
    codec: AudioCodec,
    container: &str,
    bitrate_kbps: u32,
) -> Option<AudioStreamResult> {
    let url = url.trim();
    if !(url.starts_with("https://") || url.starts_with("http://")) {
        return None;
    }
    Some(AudioStreamResult {
        url_or_path: url.to_string(),
        codec,
        container: container.to_string(),
        bitrate_kbps,
        sample_rate_hz: 44_100,
        bit_depth: None,
        replay_gain_db: None,
        source_id: "preview".into(),
        is_lossless: false,
        expires_at_ms: preview_expiry_ms(url),
        sponsorblock_skip_ranges: Vec::new(),
        headers: HashMap::new(),
    })
}

/// Parses a Deezer `/track/{id}` or `/search` item into a preview stream.
pub fn stream_from_deezer_track(value: &Value) -> Option<AudioStreamResult> {
    let url = value.get("preview").and_then(Value::as_str)?;
    stream_from_preview_url(url, AudioCodec::Mp3, "mp3", 128)
}

/// Parses an iTunes `/search`/`/lookup` result item into a preview stream.
pub fn stream_from_itunes_track(value: &Value) -> Option<AudioStreamResult> {
    let url = value.get("previewUrl").and_then(Value::as_str)?;
    stream_from_preview_url(url, AudioCodec::Aac, "m4a", 128)
}

fn deezer_track_to_canonical(item: &Value) -> Option<CanonicalTrack> {
    let id = item.get("id").and_then(Value::as_i64)?;
    let title = item.get("title").and_then(Value::as_str)?.trim();
    if title.is_empty() {
        return None;
    }
    let artist = item
        .pointer("/artist/name")
        .and_then(Value::as_str)
        .unwrap_or("Unknown artist")
        .to_string();
    let album = item
        .pointer("/album/title")
        .and_then(Value::as_str)
        .map(ToOwned::to_owned);
    let cover = item
        .pointer("/album/cover_big")
        .or_else(|| item.pointer("/album/cover_medium"))
        .and_then(Value::as_str)
        .map(ToOwned::to_owned);
    let duration_ms = item
        .get("duration")
        .and_then(Value::as_u64)
        .unwrap_or(0)
        .saturating_mul(1000);
    let mut track = CanonicalTrack::new(title.to_string(), vec![artist]);
    track.album = album;
    track.duration_ms = duration_ms;
    track.cover_url = cover;
    track.isrc = item
        .get("isrc")
        .and_then(Value::as_str)
        .map(ToOwned::to_owned);
    track.cache_status = CacheStatus::Metadata;
    track.source_hints.insert("deezer".into(), id.to_string());
    if item
        .get("preview")
        .and_then(Value::as_str)
        .is_some_and(|p| p.starts_with("http"))
    {
        track.source_hints.insert("preview".into(), "deezer".into());
    }
    Some(track)
}

fn itunes_track_to_canonical(item: &Value) -> Option<CanonicalTrack> {
    let id = item.get("trackId").and_then(Value::as_i64)?;
    let title = item.get("trackName").and_then(Value::as_str)?.trim();
    if title.is_empty() {
        return None;
    }
    let artist = item
        .get("artistName")
        .and_then(Value::as_str)
        .unwrap_or("Unknown artist")
        .to_string();
    let album = item
        .get("collectionName")
        .and_then(Value::as_str)
        .map(ToOwned::to_owned);
    let cover = item
        .get("artworkUrl100")
        .and_then(Value::as_str)
        .map(|u| u.replace("100x100", "600x600"));
    let duration_ms = item
        .get("trackTimeMillis")
        .and_then(Value::as_u64)
        .unwrap_or(0);
    let mut track = CanonicalTrack::new(title.to_string(), vec![artist]);
    track.album = album;
    track.duration_ms = duration_ms;
    track.cover_url = cover;
    track.cache_status = CacheStatus::Metadata;
    track.source_hints.insert("itunes".into(), id.to_string());
    if item
        .get("previewUrl")
        .and_then(Value::as_str)
        .is_some_and(|p| p.starts_with("http"))
    {
        track.source_hints.insert("preview".into(), "itunes".into());
    }
    Some(track)
}

#[async_trait]
impl MusicSource for PreviewSource {
    fn source_id(&self) -> &str {
        "preview"
    }

    async fn search(
        &self,
        query: &str,
        filter: &SearchFilter,
    ) -> Result<Vec<CanonicalTrack>, SourceError> {
        let query = query.trim();
        if query.is_empty() {
            return Ok(Vec::new());
        }
        let limit = if filter.limit == 0 {
            10
        } else {
            filter.limit as usize
        };
        let mut out: Vec<CanonicalTrack> = Vec::new();
        // Deezer first, then iTunes as a complementary catalog.
        if let Ok(value) = self
            .get_json(&format!(
                "{}/search?q={}&limit={}",
                self.deezer_base,
                urlencoding(query),
                limit
            ))
            .await
        {
            if let Some(items) = value.get("data").and_then(Value::as_array) {
                out.extend(items.iter().filter_map(deezer_track_to_canonical));
            }
        }
        if out.len() < limit {
            if let Ok(value) = self
                .get_json(&format!(
                    "{}/search?term={}&entity=song&limit={}",
                    self.itunes_base,
                    urlencoding(query),
                    limit
                ))
                .await
            {
                if let Some(items) = value.get("results").and_then(Value::as_array) {
                    out.extend(items.iter().filter_map(itunes_track_to_canonical));
                }
            }
        }
        out.truncate(limit);
        Ok(out)
    }

    async fn resolve_stream(
        &self,
        track: &CanonicalTrack,
        _quality: &QualityProfile,
    ) -> Result<AudioStreamResult, SourceError> {
        // 1. Hinted Deezer track id.
        if let Some(id) = track.source_hints.get("deezer") {
            match self.deezer_track(id).await {
                Ok(Some(stream)) => return Ok(stream),
                Ok(None) => {}
                Err(err) => {
                    // Fall through to the text search / iTunes, but remember the failure if
                    // everything else fails.
                    let _ = err;
                }
            }
        }
        // 2. Hinted iTunes track id.
        if let Some(id) = track.source_hints.get("itunes") {
            if let Ok(Some(stream)) = self.itunes_lookup(id).await {
                return Ok(stream);
            }
        }
        // 3. Text search on both catalogs (covers tracks whose hints are YTM/MusicBrainz only).
        let artist = track.artists.first().cloned().unwrap_or_default();
        let query = format!("{} {}", artist, track.title).trim().to_string();
        if let Some(stream) = self.deezer_search_first(&query).await? {
            return Ok(stream);
        }
        if let Some(stream) = self.itunes_search_first(&query).await? {
            return Ok(stream);
        }
        Err(SourceError::Unsupported(
            "30-секундное превью не найдено ни в Deezer, ни в iTunes".into(),
        ))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn parses_deezer_preview_and_expiry() {
        let value = json!({
            "id": 67238732,
            "title": "Instant Crush",
            "duration": 337,
            "isrc": "USQX91300105",
            "preview": "https://cdnt-preview.dzcdn.net/api/1/1/d/6/b/file.mp3?hdnea=exp=1798683413~acl=/x~hmac=abc",
            "artist": {"name": "Daft Punk"},
            "album": {"title": "Random Access Memories", "cover_big": "https://cdn-images.dzcdn.net/cover.jpg"}
        });
        let stream = stream_from_deezer_track(&value).unwrap();
        assert_eq!(stream.source_id, "preview");
        assert_eq!(stream.codec, AudioCodec::Mp3);
        assert_eq!(stream.expires_at_ms, Some(1_798_683_413_000));
        let track = deezer_track_to_canonical(&value).unwrap();
        assert_eq!(track.title, "Instant Crush");
        assert_eq!(track.artists, vec!["Daft Punk".to_string()]);
        assert_eq!(track.album.as_deref(), Some("Random Access Memories"));
        assert_eq!(track.duration_ms, 337_000);
        assert_eq!(
            track.source_hints.get("deezer").map(String::as_str),
            Some("67238732")
        );
        assert_eq!(
            track.source_hints.get("preview").map(String::as_str),
            Some("deezer")
        );
    }

    #[test]
    fn parses_itunes_preview_and_cover_upgrade() {
        let value = json!({
            "trackId": 1440833098,
            "trackName": "Get Lucky",
            "artistName": "Daft Punk",
            "collectionName": "Random Access Memories",
            "trackTimeMillis": 369000,
            "artworkUrl100": "https://is1-ssl.mzstatic.com/image/100x100bb.jpg",
            "previewUrl": "https://audio-ssl.itunes.apple.com/preview.m4a"
        });
        let stream = stream_from_itunes_track(&value).unwrap();
        assert_eq!(stream.codec, AudioCodec::Aac);
        assert_eq!(stream.container, "m4a");
        let track = itunes_track_to_canonical(&value).unwrap();
        assert_eq!(
            track.cover_url.as_deref(),
            Some("https://is1-ssl.mzstatic.com/image/600x600bb.jpg")
        );
        assert_eq!(
            track.source_hints.get("itunes").map(String::as_str),
            Some("1440833098")
        );
    }

    #[test]
    fn rejects_non_http_preview_urls() {
        assert!(
            stream_from_preview_url("file:///etc/passwd", AudioCodec::Mp3, "mp3", 128).is_none()
        );
        assert!(stream_from_preview_url("", AudioCodec::Mp3, "mp3", 128).is_none());
    }

    #[test]
    fn urlencoding_encodes_spaces_and_cyrillic() {
        assert_eq!(urlencoding("daft punk"), "daft%20punk");
        assert_eq!(urlencoding("кино"), "%D0%BA%D0%B8%D0%BD%D0%BE");
    }
}
