//! Minimal, real YouTube Music InnerTube client: anonymous WEB_REMIX search plus player resolution
//! across several public clients. No account, cookie or paid API key is required.
//!
//! If YouTube only returns ciphered `signatureCipher` formats (no direct `url`), resolution fails
//! with an explicit `Unsupported` error instead of returning a fake stream.

use std::collections::HashMap;
use std::time::Duration;

use async_trait::async_trait;
use core_models::{
    now_ms, AudioCodec, AudioStreamResult, CacheStatus, CanonicalTrack, QualityProfile,
    SearchFilter, TimeRange,
};
use network::{NetworkClient, NetworkError};
use plugin_traits::{MusicSource, SourceError};
use serde_json::{json, Value};

pub const YTM_DEFAULT_BASE_URL: &str = "https://music.youtube.com";
const PUBLIC_INNERTUBE_KEY: &str = "AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8"; // audit:allow-public-key (public InnerTube web key, not a secret)
const WEB_REMIX_VERSION: &str = "1.20241201.01.00";

/// Public InnerTube client used for search.
#[derive(Debug, Clone)]
pub struct YtmSource {
    network: NetworkClient,
    base_url: String,
}

impl YtmSource {
    pub fn new(network: NetworkClient) -> Self {
        Self {
            network,
            base_url: YTM_DEFAULT_BASE_URL.to_string(),
        }
    }

    pub fn with_base_url(network: NetworkClient, base_url: impl Into<String>) -> Self {
        Self {
            network,
            base_url: base_url.into().trim_end_matches('/').to_string(),
        }
    }

    pub fn base_url(&self) -> &str {
        &self.base_url
    }

    /// Runs an anonymous YouTube Music search and returns canonical tracks.
    pub async fn search_tracks(
        &self,
        query: &str,
        limit: usize,
    ) -> Result<Vec<CanonicalTrack>, SourceError> {
        let query = query.trim();
        if query.is_empty() {
            return Ok(Vec::new());
        }
        let url = format!(
            "{}/youtubei/v1/search?key={PUBLIC_INNERTUBE_KEY}&prettyPrint=false",
            self.base_url
        );
        let body = json!({
            "context": {"client": web_remix_context()},
            "query": query,
            "params": "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"
        });
        let user_agent = YtmSource::browser_user_agent();
        let value = post_inner_tube(&self.network, &url, &body, &user_agent).await?;
        if let Some(err) = value.get("error") {
            return Err(SourceError::Network(format!("InnerTube error: {err}")));
        }
        let mut tracks = parse_search_response(&value);
        tracks.truncate(limit.max(1));
        Ok(tracks)
    }

    /// Resolves an audio-only stream for a YouTube video id, trying several public clients.
    pub async fn resolve_video(
        &self,
        video_id: &str,
        quality: &QualityProfile,
    ) -> Result<AudioStreamResult, SourceError> {
        if video_id.trim().is_empty() {
            return Err(SourceError::Unsupported("empty YouTube video id".into()));
        }
        let url = format!(
            "{}/youtubei/v1/player?key={PUBLIC_INNERTUBE_KEY}&prettyPrint=false",
            self.base_url
        );
        let mut errors = Vec::new();
        for client in player_clients() {
            let body = json!({
                "context": {"client": client.context},
                "videoId": video_id,
                "contentCheckOk": true,
                "racyCheckOk": true
            });
            let response =
                match post_inner_tube(&self.network, &url, &body, &client.user_agent).await {
                    Ok(value) => value,
                    Err(err) => {
                        errors.push(format!("{}: {err}", client.name));
                        continue;
                    }
                };
            match parse_player_response(&response, &client.user_agent, quality) {
                Ok(mut stream) => {
                    stream.source_id = "youtube".into();
                    return Ok(stream);
                }
                Err(err) => errors.push(format!("{}: {err}", client.name)),
            }
        }
        Err(SourceError::Unsupported(format!(
            "no direct playable audio format returned by InnerTube ({})",
            errors.join("; ")
        )))
    }

    fn browser_user_agent() -> String {
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36".into()
    }
}

#[async_trait]
impl MusicSource for YtmSource {
    fn source_id(&self) -> &str {
        "youtube"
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
        let mut tracks = self.search_tracks(query, limit).await?;
        if !filter.include_explicit {
            // Explicit flag is unknown for anonymous search hits; nothing is filtered out here.
        }
        Ok(std::mem::take(&mut tracks))
    }

    async fn resolve_stream(
        &self,
        track: &CanonicalTrack,
        quality: &QualityProfile,
    ) -> Result<AudioStreamResult, SourceError> {
        let video_id = track
            .source_hints
            .get("youtube")
            .ok_or_else(|| SourceError::Unsupported("track has no youtube source hint".into()))?;
        self.resolve_video(video_id, quality).await
    }
}

fn web_remix_context() -> Value {
    json!({
        "clientName": "WEB_REMIX",
        "clientVersion": WEB_REMIX_VERSION,
        "hl": "en",
        "gl": "US",
        "browserName": "Chrome",
        "browserVersion": "131.0.0.0",
        "osName": "Windows",
        "osVersion": "10.0",
        "platform": "DESKTOP"
    })
}

struct PlayerClient {
    name: &'static str,
    context: Value,
    user_agent: String,
}

fn player_clients() -> Vec<PlayerClient> {
    let ios_ua = "com.google.ios.youtube/19.45.4 (iPhone16,2; U; CPU iOS 18_1_0 like Mac OS X;)";
    let vr_ua = "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip";
    vec![
        PlayerClient {
            name: "ANDROID_VR",
            context: json!({
                "clientName": "ANDROID_VR",
                "clientVersion": "1.60.19",
                "deviceMake": "Oculus",
                "deviceModel": "Quest 3",
                "androidSdkVersion": 32,
                "osName": "Android",
                "osVersion": "12L",
                "hl": "en",
                "gl": "US",
                "userAgent": vr_ua
            }),
            user_agent: vr_ua.into(),
        },
        PlayerClient {
            name: "IOS",
            context: json!({
                "clientName": "IOS",
                "clientVersion": "19.45.4",
                "deviceMake": "Apple",
                "deviceModel": "iPhone16,2",
                "osName": "iPhone",
                "osVersion": "18.1.0.22B83",
                "hl": "en",
                "gl": "US",
                "userAgent": ios_ua
            }),
            user_agent: ios_ua.into(),
        },
        PlayerClient {
            name: "WEB_REMIX",
            context: web_remix_context(),
            user_agent: YtmSource::browser_user_agent(),
        },
        PlayerClient {
            name: "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
            context: json!({
                "clientName": "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
                "clientVersion": "2.0",
                "hl": "en",
                "gl": "US"
            }),
            user_agent: YtmSource::browser_user_agent(),
        },
    ]
}

async fn post_inner_tube(
    network: &NetworkClient,
    url: &str,
    body: &Value,
    user_agent: &str,
) -> Result<Value, SourceError> {
    let (client, _decision) = network
        .client_for_url(url)
        .map_err(|e| SourceError::Network(e.to_string()))?;
    let response = client
        .post(url)
        .header(reqwest::header::USER_AGENT, user_agent)
        .header(reqwest::header::ORIGIN, "https://music.youtube.com")
        .header(reqwest::header::REFERER, "https://music.youtube.com/")
        .timeout(Duration::from_secs(15))
        .json(body)
        .send()
        .await
        .map_err(|e| SourceError::Network(e.to_string()))?;
    let status = response.status();
    if !status.is_success() {
        return Err(SourceError::Network(format!(
            "InnerTube HTTP {} from {}",
            status.as_u16(),
            url.split('?').next().unwrap_or(url)
        )));
    }
    response
        .json::<Value>()
        .await
        .map_err(|e| SourceError::Parse(format!("InnerTube JSON: {e}")))
}

/// Parses YTM search/album responses. Handles `musicResponsiveListItemRenderer` and `videoRenderer`.
pub fn parse_search_response(value: &Value) -> Vec<CanonicalTrack> {
    let mut tracks = Vec::new();
    let mut seen_video_ids = std::collections::HashSet::new();
    collect_tracks(value, &mut tracks, &mut seen_video_ids);
    tracks
}

fn collect_tracks(
    value: &Value,
    tracks: &mut Vec<CanonicalTrack>,
    seen: &mut std::collections::HashSet<String>,
) {
    match value {
        Value::Object(map) => {
            if let Some(renderer) = map.get("musicResponsiveListItemRenderer") {
                if let Some(track) = parse_music_responsive_item(renderer) {
                    if let Some(vid) = track.source_hints.get("youtube") {
                        if seen.insert(vid.clone()) {
                            tracks.push(track);
                        }
                    }
                }
            }
            if let Some(renderer) = map.get("videoRenderer") {
                if let Some(track) = parse_video_renderer(renderer) {
                    if let Some(vid) = track.source_hints.get("youtube") {
                        if seen.insert(vid.clone()) {
                            tracks.push(track);
                        }
                    }
                }
            }
            for child in map.values() {
                collect_tracks(child, tracks, seen);
            }
        }
        Value::Array(items) => {
            for item in items {
                collect_tracks(item, tracks, seen);
            }
        }
        _ => {}
    }
}

fn text_of(node: &Value) -> String {
    if let Some(s) = node.as_str() {
        return s.to_string();
    }
    if let Some(runs) = node.get("runs").and_then(Value::as_array) {
        return runs
            .iter()
            .filter_map(|r| r.get("text").and_then(Value::as_str))
            .collect::<String>();
    }
    if let Some(s) = node.get("simpleText").and_then(Value::as_str) {
        return s.to_string();
    }
    if let Some(content) = node.get("content").and_then(Value::as_str) {
        return content.to_string();
    }
    String::new()
}

fn flex_column_text(renderer: &Value, index: usize) -> String {
    renderer
        .get("flexColumns")
        .and_then(Value::as_array)
        .and_then(|cols| cols.get(index))
        .and_then(|col| col.get("musicResponsiveListItemFlexColumnRenderer"))
        .map(|r| text_of(&r["text"]))
        .unwrap_or_default()
        .trim()
        .to_string()
}

fn fixed_column_text(renderer: &Value) -> String {
    renderer
        .get("fixedColumns")
        .and_then(Value::as_array)
        .map(|cols| {
            cols.iter()
                .filter_map(|col| col.get("musicResponsiveListItemFixedColumnRenderer"))
                .map(|r| text_of(&r["text"]))
                .collect::<Vec<_>>()
                .join(" ")
        })
        .unwrap_or_default()
}

fn find_video_id(value: &Value) -> Option<String> {
    match value {
        Value::Object(map) => {
            if let Some(id) = map
                .get("playlistItemData")
                .and_then(|p| p.get("videoId"))
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
            {
                return Some(id.to_string());
            }
            if let Some(id) = map
                .get("watchEndpoint")
                .and_then(|w| w.get("videoId"))
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
            {
                return Some(id.to_string());
            }
            if let Some(id) = map
                .get("videoId")
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
            {
                return Some(id.to_string());
            }
            for child in map.values() {
                if let Some(found) = find_video_id(child) {
                    return Some(found);
                }
            }
            None
        }
        Value::Array(items) => items.iter().find_map(find_video_id),
        _ => None,
    }
}

fn find_thumbnail_url(value: &Value) -> Option<String> {
    let thumbnails = value
        .get("thumbnail")
        .and_then(|t| t.get("musicThumbnailRenderer"))
        .and_then(|m| m.get("thumbnail"))
        .and_then(|t| t.get("thumbnails"))
        .or_else(|| value.get("thumbnail").and_then(|t| t.get("thumbnails")))
        .and_then(Value::as_array)?;
    thumbnails
        .iter()
        .rev()
        .find_map(|t| t.get("url").and_then(Value::as_str).map(ToOwned::to_owned))
}

fn parse_duration_text(text: &str) -> Option<u64> {
    let text = text.trim();
    if text.is_empty() || !text.contains(':') {
        return None;
    }
    let mut total = 0u64;
    let mut parts = 0;
    for part in text.split(':') {
        let value: u64 = part.trim().parse().ok()?;
        total = total.checked_mul(60)?.checked_add(value)?;
        parts += 1;
    }
    (2..=3).contains(&parts).then_some(total * 1000)
}

fn is_noise_part(part: &str) -> bool {
    let lower = part.to_ascii_lowercase();
    matches!(
        lower.as_str(),
        "song" | "video" | "album" | "single" | "ep" | "music video" | "live" | "library"
    ) || (part.len() == 4 && part.chars().all(|c| c.is_ascii_digit()))
}

fn parse_music_responsive_item(renderer: &Value) -> Option<CanonicalTrack> {
    let title = flex_column_text(renderer, 0);
    if title.is_empty() {
        return None;
    }
    let video_id = find_video_id(renderer)?;
    let secondary = flex_column_text(renderer, 1);
    let fixed = fixed_column_text(renderer);

    let mut duration_ms = 0u64;
    let mut artists: Vec<String> = Vec::new();
    let mut album: Option<String> = None;

    let mut parts: Vec<String> = secondary
        .split(['•', '·'])
        .map(|p| p.trim().to_string())
        .filter(|p| !p.is_empty())
        .collect();
    if let Some(last) = parts.last() {
        if let Some(ms) = parse_duration_text(last) {
            duration_ms = ms;
            parts.pop();
        }
    }
    if duration_ms == 0 {
        if let Some(ms) = parse_duration_text(&fixed) {
            duration_ms = ms;
        }
    }
    parts.retain(|p| !is_noise_part(p));
    if let Some(first) = parts.first() {
        artists = first
            .split(", ")
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .collect();
    }
    if let Some(second) = parts.get(1) {
        if !second.eq_ignore_ascii_case("song") {
            album = Some(second.clone());
        }
    }

    let mut track = CanonicalTrack::new(title, artists);
    track.album = album;
    track.duration_ms = duration_ms;
    track.cover_url = find_thumbnail_url(renderer);
    track.cache_status = CacheStatus::Metadata;
    track.source_hints.insert("youtube".into(), video_id);
    Some(track)
}

fn parse_video_renderer(renderer: &Value) -> Option<CanonicalTrack> {
    let video_id = renderer.get("videoId").and_then(Value::as_str)?;
    let title = text_of(&renderer["title"]);
    if title.is_empty() {
        return None;
    }
    let artists: Vec<String> = renderer
        .get("ownerText")
        .or_else(|| renderer.get("longBylineText"))
        .map(text_of)
        .into_iter()
        .filter(|s| !s.is_empty())
        .collect();
    let duration_ms = renderer
        .get("lengthText")
        .map(text_of)
        .and_then(|t| parse_duration_text(&t))
        .unwrap_or(0);
    let mut track = CanonicalTrack::new(title, artists);
    track.duration_ms = duration_ms;
    track.cache_status = CacheStatus::Metadata;
    track.cover_url = renderer
        .get("thumbnail")
        .and_then(|t| t.get("thumbnails"))
        .and_then(Value::as_array)
        .and_then(|arr| arr.last())
        .and_then(|t| t.get("url"))
        .and_then(Value::as_str)
        .map(ToOwned::to_owned);
    track
        .source_hints
        .insert("youtube".into(), video_id.to_string());
    Some(track)
}

/// Parses a `/youtubei/v1/player` response and picks the best direct audio-only format.
pub fn parse_player_response(
    response: &Value,
    user_agent: &str,
    quality: &QualityProfile,
) -> Result<AudioStreamResult, SourceError> {
    let status = response
        .get("playabilityStatus")
        .and_then(|p| p.get("status"))
        .and_then(Value::as_str)
        .unwrap_or("UNKNOWN");
    if status != "OK" {
        let reason = response
            .get("playabilityStatus")
            .and_then(|p| p.get("reason"))
            .and_then(Value::as_str)
            .unwrap_or("no reason provided");
        return Err(SourceError::Unsupported(format!(
            "playabilityStatus={status}: {reason}"
        )));
    }

    let mut formats: Vec<&Value> = Vec::new();
    if let Some(list) = response
        .get("streamingData")
        .and_then(|s| s.get("adaptiveFormats"))
        .and_then(Value::as_array)
    {
        formats.extend(list.iter());
    }
    if let Some(list) = response
        .get("streamingData")
        .and_then(|s| s.get("formats"))
        .and_then(Value::as_array)
    {
        formats.extend(list.iter());
    }

    let mut candidates: Vec<AudioStreamResult> = Vec::new();
    for format in formats {
        let mime = format.get("mimeType").and_then(Value::as_str).unwrap_or("");
        if !mime.starts_with("audio/") {
            continue;
        }
        let Some(url) = format
            .get("url")
            .and_then(Value::as_str)
            .filter(|u| u.starts_with("http"))
        else {
            continue;
        };
        let codec = if mime.contains("opus") {
            AudioCodec::Opus
        } else if mime.contains("mp4") || mime.contains("aac") {
            AudioCodec::Aac
        } else if mime.contains("flac") {
            AudioCodec::Flac
        } else {
            continue;
        };
        let container = if mime.contains("webm") {
            "webm"
        } else if mime.contains("mp4") {
            "mp4"
        } else if mime.contains("ogg") {
            "ogg"
        } else {
            "audio"
        };
        let bitrate_bps = format
            .get("bitrate")
            .and_then(Value::as_u64)
            .or_else(|| format.get("averageBitrate").and_then(Value::as_u64))
            .unwrap_or(0);
        let bitrate_kbps = (bitrate_bps / 1000).min(u32::MAX as u64) as u32;
        let sample_rate_hz = format
            .get("sampleRate")
            .and_then(|s| {
                s.as_str()
                    .and_then(|x| x.parse::<u32>().ok())
                    .or_else(|| s.as_u64().map(|x| x as u32))
            })
            .unwrap_or(48_000);
        let expires_at_ms = url
            .parse::<url::Url>()
            .ok()
            .and_then(|u| {
                u.query_pairs()
                    .find(|(k, _)| k == "expire")
                    .and_then(|(_, v)| v.parse::<i64>().ok())
            })
            .map(|secs| secs.saturating_mul(1000))
            .or_else(|| Some(now_ms().saturating_add(5 * 60 * 60 * 1000)));
        let mut headers = HashMap::new();
        headers.insert("User-Agent".into(), user_agent.to_string());
        candidates.push(AudioStreamResult {
            url_or_path: url.to_string(),
            codec,
            container: container.into(),
            bitrate_kbps,
            sample_rate_hz,
            bit_depth: None,
            replay_gain_db: None,
            source_id: "youtube".into(),
            is_lossless: codec.is_lossless(),
            sponsorblock_skip_ranges: Vec::<TimeRange>::new(),
            headers,
            expires_at_ms,
        });
    }

    if candidates.is_empty() {
        return Err(SourceError::Unsupported(
            "streamingData has no direct audio URL (formats may be ciphered or require a PO token)"
                .into(),
        ));
    }

    // QualityProfile: cap bitrate when requested, prefer lossless (FLAC) then higher bitrate.
    if let Some(cap) = quality.max_bitrate_kbps {
        let capped: Vec<AudioStreamResult> = candidates
            .iter()
            .filter(|c| c.bitrate_kbps <= cap)
            .cloned()
            .collect();
        if !capped.is_empty() {
            candidates = capped;
        }
    }
    candidates.sort_by_key(|c| {
        let lossless_rank = if c.is_lossless { 1 } else { 0 };
        let codec_rank = match c.codec {
            AudioCodec::Flac => 3,
            AudioCodec::Opus => 2,
            AudioCodec::Aac => 1,
            _ => 0,
        };
        (lossless_rank, codec_rank, c.bitrate_kbps)
    });
    Ok(candidates.pop().expect("non-empty candidates"))
}

/// Maps a network error to a source error string helper (used by tests).
pub fn describe_network_error(err: &NetworkError) -> String {
    err.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    const SEARCH_FIXTURE: &str = include_str!("../tests/fixtures/ytm_search_response.json");
    const ALBUM_FIXTURE: &str = include_str!("../tests/fixtures/ytm_album_response.json");
    const PLAYER_FIXTURE: &str = include_str!("../tests/fixtures/ytm_player_response.json");
    const PLAYER_CIPHERED: &str = include_str!("../tests/fixtures/ytm_player_ciphered.json");

    #[test]
    fn parses_search_fixture_with_artists_album_and_duration() {
        let value: Value = serde_json::from_str(SEARCH_FIXTURE).unwrap();
        let tracks = parse_search_response(&value);
        assert_eq!(tracks.len(), 2);
        assert_eq!(tracks[0].title, "Around The World");
        assert_eq!(tracks[0].artists, vec!["Daft Punk".to_string()]);
        assert_eq!(tracks[0].album.as_deref(), Some("Homework"));
        assert_eq!(tracks[0].duration_ms, 429_000);
        assert_eq!(
            tracks[0].source_hints.get("youtube").map(String::as_str),
            Some("K0HSD_i2DvA")
        );
        assert!(tracks[0]
            .cover_url
            .as_deref()
            .unwrap()
            .starts_with("https://"));
        assert_eq!(tracks[1].title, "One More Time");
        assert_eq!(tracks[1].artists, vec!["Daft Punk".to_string()]);
        assert_eq!(tracks[1].duration_ms, 320_000);
    }

    #[test]
    fn parses_real_album_fixture_excerpt_without_artist_column() {
        let value: Value = serde_json::from_str(ALBUM_FIXTURE).unwrap();
        let tracks = parse_search_response(&value);
        assert_eq!(tracks.len(), 2);
        assert_eq!(tracks[0].title, "For Whom The Bell Tolls");
        assert_eq!(tracks[0].duration_ms, 128_000);
        assert_eq!(
            tracks[0].source_hints.get("youtube").map(String::as_str),
            Some("3y28Xw7rjmM")
        );
        assert!(tracks[0].artists.is_empty());
        assert_eq!(tracks[1].title, "Immortal");
        assert_eq!(tracks[1].duration_ms, 202_000);
    }

    #[test]
    fn player_fixture_picks_highest_bitrate_opus_stream() {
        let value: Value = serde_json::from_str(PLAYER_FIXTURE).unwrap();
        let stream =
            parse_player_response(&value, "OmniMusic/test", &QualityProfile::default()).unwrap();
        assert_eq!(stream.codec, AudioCodec::Opus);
        assert_eq!(stream.bitrate_kbps, 160);
        assert_eq!(stream.container, "webm");
        assert_eq!(stream.source_id, "youtube");
        assert!(!stream.is_lossless);
        assert!(stream.url_or_path.starts_with("https://"));
        assert_eq!(stream.expires_at_ms, Some(2_000_000_000_000));
        assert_eq!(
            stream.headers.get("User-Agent").map(String::as_str),
            Some("OmniMusic/test")
        );
    }

    #[test]
    fn bitrate_cap_is_applied() {
        let value: Value = serde_json::from_str(PLAYER_FIXTURE).unwrap();
        let quality = QualityProfile {
            prefer_lossless: false,
            max_bitrate_kbps: Some(130),
            allow_video_fallback: true,
        };
        let stream = parse_player_response(&value, "UA", &quality).unwrap();
        assert_eq!(stream.codec, AudioCodec::Aac);
        assert!(stream.bitrate_kbps <= 130);
    }

    #[test]
    fn ciphered_only_response_returns_explicit_error() {
        let value: Value = serde_json::from_str(PLAYER_CIPHERED).unwrap();
        let err = parse_player_response(&value, "UA", &QualityProfile::default()).unwrap_err();
        assert!(matches!(err, SourceError::Unsupported(_)));
        assert!(err.to_string().contains("no direct audio URL"));
    }

    #[test]
    fn non_ok_playability_is_reported() {
        let value = json!({"playabilityStatus": {"status": "LOGIN_REQUIRED", "reason": "Sign in"}});
        let err = parse_player_response(&value, "UA", &QualityProfile::default()).unwrap_err();
        assert!(err.to_string().contains("LOGIN_REQUIRED"));
    }

    #[test]
    fn duration_parser_handles_hours_and_rejects_noise() {
        assert_eq!(parse_duration_text("1:02:03"), Some(3_723_000));
        assert_eq!(parse_duration_text("4:29"), Some(269_000));
        assert_eq!(parse_duration_text("Live"), None);
        assert_eq!(parse_duration_text("7:09"), Some(429_000));
    }

    #[tokio::test]
    async fn empty_query_does_not_hit_network() {
        let router = network::SplitRouter::default();
        let client = NetworkClient::new(
            core_models::VpnMode::DirectOnly,
            None,
            router,
            "OmniMusic/test",
        )
        .unwrap();
        let source = YtmSource::new(client);
        let tracks = source.search_tracks("   ", 5).await.unwrap();
        assert!(tracks.is_empty());
    }
}
