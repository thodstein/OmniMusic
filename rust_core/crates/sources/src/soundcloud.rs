//! Level 5 source: SoundCloud public API (keyless — discovers the public web client_id from the
//! SoundCloud web bundle, then uses the public v2 search/track/transcoding endpoints).

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use async_trait::async_trait;
use core_models::{
    now_ms, AudioCodec, AudioStreamResult, CanonicalTrack, QualityProfile, SearchFilter,
};
use network::NetworkClient;
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};
use plugin_traits::{MusicSource, SourceError};
use serde_json::Value;

const SC_WEB_BASE: &str = "https://soundcloud.com";
const SC_API_BASE: &str = "https://api-v2.soundcloud.com";
const BROWSER_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const SC_COOLDOWN_MS: u64 = 3 * 60 * 1000;

static SC_DOWN_UNTIL_MS: AtomicU64 = AtomicU64::new(0);

fn sc_egress_available() -> bool {
    (now_ms().max(0) as u64) >= SC_DOWN_UNTIL_MS.load(Ordering::Relaxed)
}

fn mark_sc_down() {
    SC_DOWN_UNTIL_MS.store(
        (now_ms().max(0) as u64).saturating_add(SC_COOLDOWN_MS),
        Ordering::Relaxed,
    );
}

fn mark_sc_ok() {
    SC_DOWN_UNTIL_MS.store(0, Ordering::Relaxed);
}

/// Clears the SoundCloud egress cooldown (used after VPN toggles or by diagnostics/tests).
pub fn reset_soundcloud_egress_cooldown() {
    mark_sc_ok();
}

fn sc_unreachable_error() -> SourceError {
    SourceError::Network(
        "SoundCloud недоступен напрямую (таймаут/блокировка сети) — используется резервный источник"
            .into(),
    )
}

const CLIENT_ID_TTL_MS: u64 = 30 * 60 * 1000;

#[derive(Debug, Clone)]
pub struct SoundCloudSource {
    network: NetworkClient,
    web_base: String,
    api_base: String,
    client_id: Arc<Mutex<Option<(String, i64)>>>,
}

fn api_headers() -> HashMap<String, String> {
    let mut headers = HashMap::new();
    headers.insert("User-Agent".into(), BROWSER_UA.into());
    headers.insert("Accept".into(), "application/json".into());
    headers.insert("Accept-Language".into(), "en-US,en;q=0.9".into());
    headers.insert("Referer".into(), "https://soundcloud.com/".into());
    headers
}

impl SoundCloudSource {
    pub fn new(network: NetworkClient) -> Self {
        Self {
            network,
            web_base: SC_WEB_BASE.into(),
            api_base: SC_API_BASE.into(),
            client_id: Arc::new(Mutex::new(None)),
        }
    }

    pub fn with_bases(
        network: NetworkClient,
        web_base: impl Into<String>,
        api_base: impl Into<String>,
    ) -> Self {
        Self {
            network,
            web_base: web_base.into().trim_end_matches('/').to_string(),
            api_base: api_base.into().trim_end_matches('/').to_string(),
            client_id: Arc::new(Mutex::new(None)),
        }
    }

    fn clear_client_id(&self) {
        *self.client_id.lock().unwrap_or_else(|e| e.into_inner()) = None;
    }

    pub async fn client_id(&self) -> Result<String, SourceError> {
        if let Some((id, stored_at)) = self
            .client_id
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
        {
            if now_ms().saturating_sub(stored_at) < CLIENT_ID_TTL_MS as i64 {
                return Ok(id);
            }
            self.clear_client_id();
        }
        if !sc_egress_available() {
            return Err(sc_unreachable_error());
        }
        let mut headers = HashMap::new();
        headers.insert("User-Agent".into(), BROWSER_UA.into());
        headers.insert("Accept-Language".into(), "en-US,en;q=0.9".into());
        let html = match self.network.get_text(&self.web_base, &headers).await {
            Ok(html) => {
                mark_sc_ok();
                html
            }
            Err(e) => {
                mark_sc_down();
                return Err(SourceError::Network(format!("soundcloud web: {e}")));
            }
        };
        let scripts = extract_script_urls(&html, &self.web_base);
        for script_url in scripts.into_iter().take(12) {
            if let Ok(js) = self.network.get_text(&script_url, &headers).await {
                if let Some(id) = extract_client_id(&js) {
                    *self.client_id.lock().unwrap_or_else(|e| e.into_inner()) =
                        Some((id.clone(), now_ms()));
                    mark_sc_ok();
                    return Ok(id);
                }
            }
        }
        Err(SourceError::Unsupported(
            "could not discover SoundCloud web client_id".into(),
        ))
    }

    async fn api_get(&self, path: &str) -> Result<Value, SourceError> {
        if !sc_egress_available() {
            return Err(sc_unreachable_error());
        }
        let headers = api_headers();
        let sep = if path.contains('?') { '&' } else { '?' };
        for attempt in 0..2 {
            let client_id = self.client_id().await?;
            let url = format!("{}{path}{sep}client_id={client_id}", self.api_base);
            match self.network.get_json_with_headers(&url, &headers).await {
                Ok(value) => {
                    mark_sc_ok();
                    return Ok(value);
                }
                Err(network::NetworkError::HttpStatus(code, host))
                    if (code == 401 || code == 403) && attempt == 0 =>
                {
                    // Expired/rotated web client_id: rediscover once.
                    self.clear_client_id();
                    let _ = &host;
                    continue;
                }
                Err(e) => {
                    if matches!(e, network::NetworkError::Request(_)) {
                        mark_sc_down();
                    }
                    return Err(SourceError::Network(e.to_string()));
                }
            }
        }
        Err(SourceError::Unsupported(
            "SoundCloud API rejected the discovered client_id (401/403)".into(),
        ))
    }
}

#[async_trait]
impl MusicSource for SoundCloudSource {
    fn source_id(&self) -> &str {
        "soundcloud"
    }

    async fn search(
        &self,
        query: &str,
        filter: &SearchFilter,
    ) -> Result<Vec<CanonicalTrack>, SourceError> {
        if query.trim().is_empty() {
            return Ok(Vec::new());
        }
        let limit = if filter.limit == 0 {
            20
        } else {
            filter.limit.min(100)
        };
        let path = format!(
            "/search/tracks?q={}&limit={limit}&offset=0&linked_partitioning=0",
            utf8_percent_encode(query.trim(), NON_ALPHANUMERIC)
        );
        let value = self.api_get(&path).await?;
        Ok(parse_soundcloud_search(&value))
    }

    async fn resolve_stream(
        &self,
        track: &CanonicalTrack,
        quality: &QualityProfile,
    ) -> Result<AudioStreamResult, SourceError> {
        let id = track
            .source_hints
            .get("soundcloud")
            .ok_or_else(|| SourceError::Unsupported("track has no soundcloud hint".into()))?;
        let track_json = self.api_get(&format!("/tracks/{id}")).await?;
        let (transcoding_url, mime, bitrate) = select_progressive_transcoding(&track_json)?;
        let client_id = self.client_id().await?;
        let sep = if transcoding_url.contains('?') {
            '&'
        } else {
            '?'
        };
        let stream_json = self
            .network
            .get_json_with_headers(
                &format!("{transcoding_url}{sep}client_id={client_id}"),
                &api_headers(),
            )
            .await
            .map_err(|e| SourceError::Network(e.to_string()))?;
        let url = stream_json
            .get("url")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .ok_or_else(|| SourceError::Parse("soundcloud transcoding returned no url".into()))?;
        let codec = if mime.contains("mpeg") || mime.contains("mp3") {
            AudioCodec::Mp3
        } else if mime.contains("opus") {
            AudioCodec::Opus
        } else if mime.contains("aac") || mime.contains("mp4") {
            AudioCodec::Aac
        } else {
            AudioCodec::Mp3
        };
        let cap = quality.max_bitrate_kbps.unwrap_or(u32::MAX);
        if bitrate > cap {
            return Err(SourceError::Unsupported(format!(
                "soundcloud stream bitrate {bitrate} exceeds cap {cap}"
            )));
        }
        Ok(AudioStreamResult {
            url_or_path: url.to_string(),
            codec,
            container: if codec == AudioCodec::Mp3 {
                "mp3".into()
            } else {
                "audio".into()
            },
            bitrate_kbps: bitrate,
            sample_rate_hz: 44_100,
            bit_depth: None,
            replay_gain_db: None,
            source_id: "soundcloud".into(),
            is_lossless: false,
            sponsorblock_skip_ranges: vec![],
            headers: HashMap::from([
                ("User-Agent".to_string(), BROWSER_UA.to_string()),
                ("Accept".to_string(), "*/*".to_string()),
            ]),
            expires_at_ms: Some(now_ms().saturating_add(30 * 60 * 1000)),
        })
    }
}

/// Extracts JS bundle URLs from the SoundCloud web HTML.
pub fn extract_script_urls(html: &str, base: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut rest = html;
    while let Some(idx) = rest.find("<script") {
        let after = &rest[idx..];
        let Some(tag_end) = after.find('>') else {
            break;
        };
        let tag = &after[..tag_end];
        if let Some(src_idx) = tag.find("src=\"") {
            let src_rest = &tag[src_idx + 5..];
            if let Some(end) = src_rest.find('"') {
                let src = &src_rest[..end];
                let url = if src.starts_with("http://") || src.starts_with("https://") {
                    src.to_string()
                } else if src.starts_with("//") {
                    format!("https:{src}")
                } else if src.starts_with('/') {
                    format!("{}{src}", base.trim_end_matches('/'))
                } else {
                    src.to_string()
                };
                if !out.contains(&url) {
                    out.push(url);
                }
            }
        }
        rest = &after[tag_end..];
    }
    out
}

/// Extracts `client_id:"..."` from a SoundCloud JS bundle.
pub fn extract_client_id(js: &str) -> Option<String> {
    for marker in [
        "client_id:\"",
        "client_id='",
        "client_id:\"",
        "\"client_id\":\"",
    ] {
        if let Some(idx) = js.find(marker) {
            let start = idx + marker.len();
            let rest = &js[start..];
            let quote = if marker.ends_with('\'') { '\'' } else { '"' };
            let end = rest.find(quote)?;
            let candidate = &rest[..end];
            if candidate.len() >= 16 && candidate.chars().all(|c| c.is_ascii_alphanumeric()) {
                return Some(candidate.to_string());
            }
        }
    }
    None
}

/// Parses SoundCloud v2 `/search/tracks` response.
pub fn parse_soundcloud_search(value: &Value) -> Vec<CanonicalTrack> {
    let Some(items) = value.get("collection").and_then(Value::as_array) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for item in items {
        let Some(title) = item.get("title").and_then(Value::as_str) else {
            continue;
        };
        let artist = item
            .pointer("/user/username")
            .and_then(Value::as_str)
            .unwrap_or("Unknown artist");
        let mut track = CanonicalTrack::new(title, vec![artist.to_string()]);
        track.duration_ms = item.get("duration").and_then(Value::as_u64).unwrap_or(0);
        track.cover_url = item
            .get("artwork_url")
            .and_then(Value::as_str)
            .map(|s| s.replace("-large", "-t500x500"));
        track.album = item
            .get("genre")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned);
        if let Some(id) = item.get("id").and_then(Value::as_u64) {
            track
                .source_hints
                .insert("soundcloud".into(), id.to_string());
        }
        out.push(track);
    }
    out
}

/// Selects a progressive transcoding URL (`audio/mpeg`, `audio/ogg; codecs=opus` or AAC).
pub fn select_progressive_transcoding(track: &Value) -> Result<(String, String, u32), SourceError> {
    let transcodings = track
        .pointer("/media/transcodings")
        .and_then(Value::as_array)
        .ok_or_else(|| SourceError::Parse("soundcloud track has no transcodings".into()))?;
    let mut best: Option<(i32, String, String, u32)> = None;
    for item in transcodings {
        let protocol = item
            .pointer("/format/protocol")
            .and_then(Value::as_str)
            .unwrap_or_default();
        let url = item.get("url").and_then(Value::as_str).unwrap_or_default();
        let mime = item
            .pointer("/format/mime_type")
            .and_then(Value::as_str)
            .unwrap_or("audio/mpeg");
        if protocol != "progressive" || url.is_empty() {
            continue;
        }
        let bitrate = item
            .pointer("/format/bitrate")
            .and_then(Value::as_u64)
            .map(|bps| {
                if bps > 10_000 {
                    (bps / 1000) as u32
                } else {
                    bps as u32
                }
            })
            .unwrap_or_else(|| {
                let preset = item
                    .get("preset")
                    .and_then(Value::as_str)
                    .unwrap_or_default();
                if preset.contains("1_0") || preset.contains("mp3") {
                    128
                } else if mime.contains("opus") {
                    160
                } else if mime.contains("aac") || mime.contains("mp4") {
                    256
                } else {
                    128
                }
            });
        let rank = if mime.contains("mpeg") || mime.contains("mp3") {
            3
        } else if mime.contains("aac") || mime.contains("mp4") || mime.contains("opus") {
            2
        } else {
            1
        };
        let candidate = (rank, url.to_string(), mime.to_string(), bitrate);
        if best
            .as_ref()
            .map(|(r, _, _, b)| (rank, bitrate) > (*r, *b))
            .unwrap_or(true)
        {
            best = Some(candidate);
        }
    }
    if let Some((_, url, mime, bitrate)) = best {
        return Ok((url, mime, bitrate));
    }
    Err(SourceError::Unsupported(
        "soundcloud track has no progressive transcoding".into(),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn extracts_script_urls_and_client_id_from_web_bundles() {
        let html = r#"<html><head><script crossorigin src="https://a-v2.sndcdn.com/assets/0-abc.js"></script><script src="/assets/1.js"></script></head></html>"#;
        let urls = extract_script_urls(html, "https://soundcloud.com");
        assert_eq!(urls.len(), 2);
        assert!(urls[0].starts_with("https://a-v2.sndcdn.com/"));
        let js =
            r#"var x={};!function(){var e={client_id:"a1b2c3d4e5f6g7h8i9j0k1l2m3n4o5p6"};}();"#;
        assert_eq!(
            extract_client_id(js).as_deref(),
            Some("a1b2c3d4e5f6g7h8i9j0k1l2m3n4o5p6")
        );
        assert!(extract_client_id("client_id:\"short\"").is_none());
    }

    #[test]
    fn parses_search_and_selects_progressive_transcoding() {
        let search = json!({
            "collection": [{
                "id": 12345,
                "title": "Daft Punk - Around The World (Remix)",
                "duration": 412000,
                "genre": "Electronic",
                "artwork_url": "https://i1.sndcdn.com/artworks-1-large.jpg",
                "user": {"username": "Some Producer"}
            }]
        });
        let tracks = parse_soundcloud_search(&search);
        assert_eq!(tracks.len(), 1);
        assert_eq!(tracks[0].source_hints["soundcloud"], "12345");
        assert!(tracks[0]
            .cover_url
            .as_ref()
            .unwrap()
            .ends_with("-t500x500.jpg"));

        let track = json!({
            "media": {
                "transcodings": [
                    {"url": "https://api-v2.soundcloud.com/media/hls", "format": {"protocol": "hls", "mime_type": "audio/mpeg"}},
                    {"url": "https://api-v2.soundcloud.com/media/prog", "format": {"protocol": "progressive", "mime_type": "audio/mpeg"}}
                ]
            }
        });
        let (url, mime, bitrate) = select_progressive_transcoding(&track).unwrap();
        assert_eq!(url, "https://api-v2.soundcloud.com/media/prog");
        assert_eq!(mime, "audio/mpeg");
        assert_eq!(bitrate, 128);
        assert!(select_progressive_transcoding(&json!({})).is_err());
    }
}
