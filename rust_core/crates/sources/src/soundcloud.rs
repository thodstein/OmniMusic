//! Level 5 source: SoundCloud public API (keyless — discovers the public web client_id from the
//! SoundCloud web bundle, then uses the public v2 search/track/transcoding endpoints).

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};

use async_trait::async_trait;
use core_models::{
    now_ms, AudioCodec, AudioStreamResult, CanonicalTrack, QualityProfile, SearchFilter,
};
use network::NetworkClient;
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};
use plugin_traits::{MusicSource, SourceError};
use serde_json::Value;

const SC_WEB_BASE: &str = "https://soundcloud.com";
const SC_MOBILE_BASE: &str = "https://m.soundcloud.com";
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

/// Process-wide discovered `clientId` cache keyed by API base. Resolutions build a fresh
/// `SoundCloudSource` per cascade, so caching here avoids re-discovering the web client id on
/// every track play (RF egress needs two HTML fetches before SoundCloud can be queried).
fn client_id_cache() -> &'static Mutex<HashMap<String, (String, i64)>> {
    static CACHE: OnceLock<Mutex<HashMap<String, (String, i64)>>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

#[derive(Debug, Clone)]
pub struct SoundCloudSource {
    network: NetworkClient,
    web_base: String,
    /// Mobile web origin used as a fallback when the desktop site is unreachable (common on
    /// RF egress where `soundcloud.com` times out but `m.soundcloud.com` serves the inline
    /// `clientId` used by `api-v2.soundcloud.com`).
    mobile_base: String,
    api_base: String,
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
        Self::with_mobile_base(network, SC_WEB_BASE, SC_MOBILE_BASE, SC_API_BASE)
    }

    pub fn with_bases(
        network: NetworkClient,
        web_base: impl Into<String>,
        api_base: impl Into<String>,
    ) -> Self {
        Self::with_mobile_base(network, web_base, SC_MOBILE_BASE, api_base)
    }

    pub fn with_mobile_base(
        network: NetworkClient,
        web_base: impl Into<String>,
        mobile_base: impl Into<String>,
        api_base: impl Into<String>,
    ) -> Self {
        Self {
            network,
            web_base: web_base.into().trim_end_matches('/').to_string(),
            mobile_base: mobile_base.into().trim_end_matches('/').to_string(),
            api_base: api_base.into().trim_end_matches('/').to_string(),
        }
    }

    fn clear_client_id(&self) {
        client_id_cache()
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .remove(&self.api_base);
    }

    pub async fn client_id(&self) -> Result<String, SourceError> {
        let cached = client_id_cache()
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(&self.api_base)
            .cloned();
        if let Some((id, stored_at)) = cached {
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
        let mut last_error = String::from("mobile web unavailable");

        // 1. Mobile web first: one HTML fetch with `clientId` inline. RF egress often times out
        // on the desktop site (`soundcloud.com`) while `m.soundcloud.com` answers in ~1 s.
        if !self.mobile_base.is_empty() && self.mobile_base != self.web_base {
            match self.network.get_text(&self.mobile_base, &headers).await {
                Ok(html) => {
                    if let Some(id) = extract_client_id(&html) {
                        return Ok(self.remember_client_id(id));
                    }
                    let scripts = extract_script_urls(&html, &self.mobile_base);
                    for script_url in scripts.into_iter().take(8) {
                        if let Ok(js) = self.network.get_text(&script_url, &headers).await {
                            if let Some(id) = extract_client_id(&js) {
                                return Ok(self.remember_client_id(id));
                            }
                        }
                    }
                    last_error = String::from("mobile web payload had no clientId");
                }
                Err(e) => last_error = format!("soundcloud mobile web: {e}"),
            }
        }

        // 2. Desktop web bundle: `client_id` lives in one of the JS assets.
        match self.network.get_text(&self.web_base, &headers).await {
            Ok(html) => {
                if let Some(id) = extract_client_id(&html) {
                    return Ok(self.remember_client_id(id));
                }
                let scripts = extract_script_urls(&html, &self.web_base);
                for script_url in scripts.into_iter().take(12) {
                    if let Ok(js) = self.network.get_text(&script_url, &headers).await {
                        if let Some(id) = extract_client_id(&js) {
                            return Ok(self.remember_client_id(id));
                        }
                    }
                }
                last_error = format!("{last_error}; desktop web bundle had no client_id");
            }
            Err(e) => last_error = format!("{last_error}; soundcloud web: {e}"),
        }

        mark_sc_down();
        Err(SourceError::Network(format!(
            "could not discover SoundCloud web client_id: {last_error}"
        )))
    }

    fn remember_client_id(&self, id: String) -> String {
        client_id_cache()
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .insert(self.api_base.clone(), (id.clone(), now_ms()));
        mark_sc_ok();
        id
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
        // Refuse 30-second snippets up front (policy SNIP / snipped transcodings).
        if track_json.get("policy").and_then(Value::as_str) == Some("SNIP") {
            return Err(SourceError::Unsupported(
                "SoundCloud: трек доступен только как 30-секундный сниппет".into(),
            ));
        }
        if let Some(duration) = track_json.get("duration").and_then(Value::as_u64) {
            if duration > 0 && duration <= 35_000 {
                return Err(SourceError::Unsupported(
                    "SoundCloud: трек короче 35 секунд (сниппет)".into(),
                ));
            }
        }
        let transcoding = select_soundcloud_transcoding(&track_json)?;
        let client_id = self.client_id().await?;
        let sep = if transcoding.url.contains('?') {
            '&'
        } else {
            '?'
        };
        let stream_json = self
            .network
            .get_json_with_headers(
                &format!("{}{sep}client_id={client_id}", transcoding.url),
                &api_headers(),
            )
            .await
            .map_err(|e| SourceError::Network(e.to_string()))?;
        let url = stream_json
            .get("url")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .ok_or_else(|| SourceError::Parse("soundcloud transcoding returned no url".into()))?;
        // Label-restricted tracks can answer a transcoding request with a preview media URL even
        // when the listed transcoding was not marked as snipped. Never hand a 30-second preview to
        // the player: report unavailable so the cascade / Smart Replace picks another source.
        if is_soundcloud_preview_url(url) {
            return Err(SourceError::Unsupported(
                "SoundCloud: доступно только 30-секундное превью".into(),
            ));
        }
        let codec = if transcoding.protocol == SoundcloudProtocol::Hls {
            AudioCodec::Aac
        } else if transcoding.mime.contains("mpeg") || transcoding.mime.contains("mp3") {
            AudioCodec::Mp3
        } else if transcoding.mime.contains("opus") {
            AudioCodec::Opus
        } else if transcoding.mime.contains("aac") || transcoding.mime.contains("mp4") {
            AudioCodec::Aac
        } else {
            AudioCodec::Mp3
        };
        let cap = quality.max_bitrate_kbps.unwrap_or(u32::MAX);
        if transcoding.bitrate_kbps > cap {
            return Err(SourceError::Unsupported(format!(
                "soundcloud stream bitrate {} exceeds cap {cap}",
                transcoding.bitrate_kbps
            )));
        }
        let container = match transcoding.protocol {
            SoundcloudProtocol::Hls => "hls",
            SoundcloudProtocol::Progressive if codec == AudioCodec::Mp3 => "mp3",
            SoundcloudProtocol::Progressive => "audio",
        };
        Ok(AudioStreamResult {
            url_or_path: url.to_string(),
            codec,
            container: container.into(),
            bitrate_kbps: transcoding.bitrate_kbps,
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
            expires_at_ms: Some(soundcloud_stream_expiry_ms(url)),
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

/// Extracts a SoundCloud web client id from a JS bundle or inline mobile page payload.
/// Handles both `client_id:"..."` and the mobile site's camelCase `clientId":"..."` JSON.
pub fn extract_client_id(js: &str) -> Option<String> {
    for marker in [
        "client_id:\"",
        "client_id='",
        "\"client_id\":\"",
        "\"clientId\":\"",
        "clientId\":\"",
        "clientId:\"",
        "clientId:'",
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
        // Skip non-streamable entries and 30-second preview snippets (official SoundCloud
        // uploads sometimes expose only a 30 s clip on API v2).
        if item.get("streamable").and_then(Value::as_bool) == Some(false) {
            continue;
        }
        let duration_ms = item.get("duration").and_then(Value::as_u64).unwrap_or(0);
        if duration_ms > 0 && duration_ms <= 35_000 {
            continue;
        }
        let artist = item
            .pointer("/user/username")
            .and_then(Value::as_str)
            .unwrap_or("Unknown artist");
        let mut track = CanonicalTrack::new(title, vec![artist.to_string()]);
        track.duration_ms = duration_ms;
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

/// True when a SoundCloud transcoding/media URL points at a 30-second preview asset.
pub fn is_soundcloud_preview_url(url: &str) -> bool {
    let lower = url.to_ascii_lowercase();
    lower.contains("/preview/") || lower.contains("cf-preview-media")
}

/// Delivery protocol of a SoundCloud transcoding.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SoundcloudProtocol {
    /// Direct file download (MP3/HLS-less legacy tracks).
    Progressive,
    /// HLS playlist (`playlist.m3u8`) resolved through the media endpoint. Modern SoundCloud
    /// uploads only expose HLS transcodings.
    Hls,
}

/// Selected non-preview SoundCloud transcoding.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SoundcloudTranscoding {
    pub url: String,
    pub mime: String,
    pub bitrate_kbps: u32,
    pub protocol: SoundcloudProtocol,
}

/// Expiry of a resolved SoundCloud media URL (`expires=<epoch-seconds>`) or a 30-minute default.
pub fn soundcloud_stream_expiry_ms(url: &str) -> i64 {
    if let Ok(parsed) = url::Url::parse(url) {
        for (key, value) in parsed.query_pairs() {
            if key.eq_ignore_ascii_case("expires") || key.eq_ignore_ascii_case("exp") {
                if let Ok(secs) = value.parse::<i64>() {
                    if secs > 1_000_000_000 {
                        return secs.saturating_mul(1000);
                    }
                }
            }
        }
    }
    now_ms().saturating_add(30 * 60 * 1000)
}

/// Selects the best non-preview SoundCloud transcoding.
///
/// Preview (`/preview/`), snipped (`snipped: true`) and HLS-less entries are skipped so a
/// 30-second snippet can never be chosen. Progressive files are preferred when present; modern
/// uploads only offer HLS, which mpv/media_kit and ExoPlayer play natively.
pub fn select_soundcloud_transcoding(track: &Value) -> Result<SoundcloudTranscoding, SourceError> {
    let transcodings = track
        .pointer("/media/transcodings")
        .and_then(Value::as_array)
        .ok_or_else(|| SourceError::Parse("soundcloud track has no transcodings".into()))?;
    let mut best: Option<(i32, u32, SoundcloudTranscoding)> = None;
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
        let snipped = item.get("snipped").and_then(Value::as_bool) == Some(true);
        if url.is_empty() || snipped || is_soundcloud_preview_url(url) {
            continue;
        }
        let protocol = match protocol {
            "progressive" => SoundcloudProtocol::Progressive,
            "hls" => SoundcloudProtocol::Hls,
            _ => continue,
        };
        let preset = item.get("preset").and_then(Value::as_str).unwrap_or("");
        let bitrate_kbps = item
            .pointer("/format/bitrate")
            .and_then(Value::as_u64)
            .map(|bps| {
                if bps > 10_000 {
                    (bps / 1000) as u32
                } else {
                    bps as u32
                }
            })
            .unwrap_or_else(|| bitrate_from_preset(preset, mime));
        let rank = match protocol {
            SoundcloudProtocol::Progressive => 2,
            SoundcloudProtocol::Hls => 1,
        };
        let candidate = SoundcloudTranscoding {
            url: url.to_string(),
            mime: mime.to_string(),
            bitrate_kbps,
            protocol,
        };
        if best
            .as_ref()
            .map(|(r, b, _)| (rank, bitrate_kbps) > (*r, *b))
            .unwrap_or(true)
        {
            best = Some((rank, bitrate_kbps, candidate));
        }
    }
    best.map(|(_, _, transcoding)| transcoding).ok_or_else(|| {
        SourceError::Unsupported(
            "soundcloud track has no playable transcoding (preview-only or empty)".into(),
        )
    })
}

fn bitrate_from_preset(preset: &str, mime: &str) -> u32 {
    if preset.contains("160") {
        160
    } else if preset.contains("96") {
        96
    } else if preset.contains("mp3") || preset.contains("1_0") {
        128
    } else if preset.contains("aac") || preset.contains("abr") || mime.contains("opus") {
        160
    } else {
        128
    }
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
                    {"url": "https://api-v2.soundcloud.com/media/hls", "format": {"protocol": "hls", "mime_type": "audio/mp4"}},
                    {"url": "https://api-v2.soundcloud.com/media/prog", "format": {"protocol": "progressive", "mime_type": "audio/mpeg"}}
                ]
            }
        });
        let selected = select_soundcloud_transcoding(&track).unwrap();
        assert_eq!(selected.url, "https://api-v2.soundcloud.com/media/prog");
        assert_eq!(selected.mime, "audio/mpeg");
        assert_eq!(selected.bitrate_kbps, 128);
        assert_eq!(selected.protocol, SoundcloudProtocol::Progressive);
        assert!(select_soundcloud_transcoding(&json!({})).is_err());

        // Modern uploads expose only HLS transcodings; a 160 kbps AAC HLS entry must be selected.
        let hls_only = json!({
            "media": {
                "transcodings": [
                    {"url": "https://api-v2.soundcloud.com/media/t/aac_160k/hls", "preset": "aac_160k", "snipped": false, "format": {"protocol": "hls", "mime_type": "audio/mp4; codecs=\"mp4a.40.2\""}},
                    {"url": "https://api-v2.soundcloud.com/media/t/aac_96k/hls", "preset": "aac_96k", "snipped": false, "format": {"protocol": "hls", "mime_type": "audio/mp4; codecs=\"mp4a.40.2\""}}
                ]
            }
        });
        let selected = select_soundcloud_transcoding(&hls_only).unwrap();
        assert_eq!(selected.protocol, SoundcloudProtocol::Hls);
        assert_eq!(selected.bitrate_kbps, 160);
        assert!(selected.url.ends_with("/aac_160k/hls"));

        // `snipped: true` entries are 30-second previews even when their URL looks normal.
        let snipped = json!({
            "media": {
                "transcodings": [
                    {"url": "https://api-v2.soundcloud.com/media/t/stream/hls", "preset": "aac_160k", "snipped": true, "format": {"protocol": "hls", "mime_type": "audio/mp4"}}
                ]
            }
        });
        assert!(select_soundcloud_transcoding(&snipped).is_err());

        assert_eq!(
            soundcloud_stream_expiry_ms(
                "https://playback.media-streaming.soundcloud.cloud/x/playlist.m3u8?expires=1798816955&Policy=abc"
            ),
            1_798_816_955_000
        );
    }

    #[test]
    fn extracts_inline_mobile_client_id_and_rejects_preview_transcodings() {
        let mobile = r#"Qc={minified:{user:{clientId:"b1c2d3e4f5g6h7i8j9k0l1m2n3o4p5"}}}"#;
        assert_eq!(
            extract_client_id(mobile).as_deref(),
            Some("b1c2d3e4f5g6h7i8j9k0l1m2n3o4p5")
        );
        let mobile_json = r#"{"clientId":"KKzJxmw11tYpCs6T24P4uUYhqmjalG6M"}"#;
        assert_eq!(
            extract_client_id(mobile_json).as_deref(),
            Some("KKzJxmw11tYpCs6T24P4uUYhqmjalG6M")
        );
        assert!(is_soundcloud_preview_url(
            "https://api-v2.soundcloud.com/media/soundcloud:tracks:1/x/preview/progressive"
        ));
        assert!(is_soundcloud_preview_url(
            "https://cf-preview-media.sndcdn.com/preview/0/30/x.128.mp3"
        ));
        assert!(!is_soundcloud_preview_url(
            "https://cf-media.sndcdn.com/abc.128.mp3"
        ));

        let preview_only = json!({
            "media": {
                "transcodings": [
                    {"url": "https://api-v2.soundcloud.com/media/soundcloud:tracks:1/x/preview/progressive", "format": {"protocol": "progressive", "mime_type": "audio/mpeg"}}
                ]
            }
        });
        let err = select_soundcloud_transcoding(&preview_only).unwrap_err();
        assert!(err.to_string().contains("no playable transcoding"), "{err}");

        let with_preview = json!({
            "collection": [
                {"id": 1, "title": "Short clip", "duration": 30000, "streamable": true, "user": {"username": "A"}},
                {"id": 2, "title": "Blocked", "duration": 200000, "streamable": false, "user": {"username": "A"}},
                {"id": 3, "title": "Full song", "duration": 200000, "streamable": true, "user": {"username": "A"}}
            ]
        });
        let parsed = parse_soundcloud_search(&with_preview);
        assert_eq!(parsed.len(), 1);
        assert_eq!(parsed[0].title, "Full song");
        assert_eq!(parsed[0].source_hints["soundcloud"], "3");
    }
}
