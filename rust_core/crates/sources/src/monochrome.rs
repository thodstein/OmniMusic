//! Monochrome lossless FLAC source (streamer + optional relay servers).
//!
//! Provenance: port of the protocol implemented in `donors/YumaPlayer/flaccore` (commit
//! `690f932`), files `monochrome/MonochromeSource.kt`, `monochrome/MonochromeServers.kt`,
//! `monochrome/MonochromeSession.kt`, `monochrome/MonochromeSessionParser.kt` and
//! `monochrome/FlacStreamInfo.kt` (GPL-3.0; YumaPlayer by MuwMix, original Mochy-Music).
//! Only the wire protocol and validation rules were ported; Android/OkHttp/Kotlin
//! dependencies are intentionally absent and all HTTP goes through `network::NetworkClient`.
//! Session tokens are never logged or included in error strings.

use std::collections::HashMap;
use std::sync::OnceLock;
use std::time::Duration;

use async_trait::async_trait;
use core_models::{
    now_ms, AudioCodec, AudioStreamResult, CanonicalTrack, QualityProfile, SearchFilter,
};
use network::NetworkClient;
use percent_encoding::{utf8_percent_encode, AsciiSet, NON_ALPHANUMERIC};
use plugin_traits::{MusicSource, SourceError};
use regex::Regex;
use serde_json::Value;
use tokio::time::timeout;
use url::Url;

/// Default Monochrome streamer origin (donor `MonochromeServers.DefaultServer`).
pub const DEFAULT_MONOCHROME_STREAMER: &str = "https://tracks.monochrome.st";
const MAX_RELAY_SERVERS: usize = 10;
const GAPLESS_FLAC_BITRATE_KBPS: u32 = 1411;
const STREAM_EXPIRES_MS: i64 = 30 * 60 * 1000;
const PER_SERVER_TIMEOUT: Duration = Duration::from_secs(8);
const SESSION_REQUIRED_MESSAGE: &str =
    "Monochrome: нужна сессия (токен из браузера) или свой relay-сервер";
const BROWSER_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36";
const RELAY_CLIENT_HEADER: &str = "relay/2";
const RANGE_HEADER_VALUE: &str = "bytes=0-41";

const ENCODE_SET: &AsciiSet = &NON_ALPHANUMERIC
    .remove(b'-')
    .remove(b'_')
    .remove(b'.')
    .remove(b'~');

fn encode_component(value: &str) -> String {
    utf8_percent_encode(value, ENCODE_SET).to_string()
}

/// Monochrome configuration. `session` is the browser-obtained session token (transient secret);
/// `relay_servers` is the optional list of user relay origins.
#[derive(Clone)]
pub struct MonochromeConfig {
    pub base_url: String,
    pub session: Option<String>,
    pub relay_servers: Vec<String>,
}

impl std::fmt::Debug for MonochromeConfig {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("MonochromeConfig")
            .field("base_url", &self.base_url)
            .field("session", &self.session.as_ref().map(|_| "<redacted>"))
            .field("relay_servers", &self.relay_servers)
            .finish()
    }
}

impl MonochromeConfig {
    pub fn new(base_url: impl Into<String>) -> Self {
        Self {
            base_url: base_url.into().trim().trim_end_matches('/').to_string(),
            session: None,
            relay_servers: Vec::new(),
        }
    }

    pub fn with_session(mut self, session: impl Into<String>) -> Self {
        self.session = Some(session.into());
        self
    }

    pub fn with_relay_servers(mut self, relay_servers: Vec<String>) -> Self {
        self.relay_servers = relay_servers;
        self
    }

    pub fn is_configured(&self) -> bool {
        self.session
            .as_deref()
            .is_some_and(|session| !session.trim().is_empty())
            || self
                .relay_servers
                .iter()
                .any(|server| !server.trim().is_empty())
    }

    /// Validates and normalizes the base URL, session token (when present) and relay servers.
    pub fn normalized(self) -> Result<Self, String> {
        let base_url = normalize_server(&self.base_url).ok_or_else(|| {
            "Monochrome: неверный base_url (нужен http(s) URL с непустым хостом)".to_string()
        })?;
        let session = match self.session.as_deref().map(str::trim) {
            None | Some("") => None,
            Some(raw) => Some(validate_monochrome_session(raw)?),
        };
        let relay_servers = normalize_monochrome_servers(&self.relay_servers)?;
        Ok(Self {
            base_url,
            session,
            relay_servers,
        })
    }
}

fn normalize_server(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let with_scheme = if trimmed.contains("://") {
        trimmed.replace(' ', "%20")
    } else {
        format!("https://{}", trimmed.replace(' ', "%20"))
    };
    let parsed = Url::parse(&with_scheme).ok()?;
    if parsed.scheme() != "http" && parsed.scheme() != "https" {
        return None;
    }
    let host = parsed.host_str()?;
    if host.is_empty() {
        return None;
    }
    let origin = parsed.origin().ascii_serialization();
    if !origin.starts_with("http://") && !origin.starts_with("https://") {
        return None;
    }
    let path = parsed.path().trim_end_matches('/');
    Some(format!("{origin}{path}"))
}

/// Validates a Monochrome browser session token (`^[0-9]{10}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}$`).
/// Error messages never echo the token value.
pub fn validate_monochrome_session(raw: &str) -> Result<String, String> {
    static SESSION_RE: OnceLock<Regex> = OnceLock::new();
    let regex = SESSION_RE.get_or_init(|| {
        Regex::new(r"^[0-9]{10}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}$")
            .expect("valid monochrome session regex")
    });
    let trimmed = raw.trim();
    if regex.is_match(trimmed) {
        Ok(trimmed.to_string())
    } else {
        Err("Monochrome: неверный формат сессии (ожидается токен вида 10 цифр.XXXX.XXXX)".into())
    }
}

/// Normalizes relay server URLs to `origin + path` without a trailing slash, deduplicating them and
/// enforcing the limit of 10 servers. Mirrors the donor `MonochromeServers.linkParts` rule.
pub fn normalize_monochrome_servers(servers: &[String]) -> Result<Vec<String>, String> {
    if servers.is_empty() {
        return Ok(Vec::new());
    }
    let mut out: Vec<String> = Vec::new();
    for (index, raw) in servers.iter().enumerate() {
        let normalized = normalize_server(raw).ok_or_else(|| {
            format!("Monochrome: relay-сервер #{index} должен быть http(s) URL с непустым хостом")
        })?;
        if !out.contains(&normalized) {
            out.push(normalized);
        }
    }
    if out.len() > MAX_RELAY_SERVERS {
        return Err(format!(
            "Monochrome: можно указать не более {MAX_RELAY_SERVERS} relay-серверов"
        ));
    }
    Ok(out)
}

/// Parses FLAC STREAMINFO sample rate and bits-per-sample from a stream header.
/// Requires the `fLaC` magic and at least 16 bytes; shorter or foreign headers return `None`.
pub fn parse_flac_streaminfo(header: &[u8]) -> Option<(u32, u8)> {
    if header.len() < 16 || header.get(0..4) != Some(b"fLaC".as_slice()) {
        return None;
    }
    if header.len() < 22 {
        return Some((44_100, 16));
    }
    let sample_rate =
        (u32::from(header[18]) << 12) | (u32::from(header[19]) << 4) | (u32::from(header[20]) >> 4);
    let bits = (((u32::from(header[20]) & 0x01) << 4) | (u32::from(header[21]) >> 4)) + 1;
    if (8_000..=768_000).contains(&sample_rate) && (8..=32).contains(&bits) {
        Some((sample_rate, bits as u8))
    } else {
        Some((44_100, 16))
    }
}

fn value_string(value: &Value, key: &str) -> Option<String> {
    let field = value.get(key)?;
    match field {
        Value::String(text) => {
            let trimmed = text.trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_string())
            }
        }
        Value::Number(number) => number
            .as_u64()
            .or_else(|| number.as_i64().and_then(|n| u64::try_from(n).ok()))
            .map(|n| n.to_string()),
        _ => None,
    }
}

fn duration_to_ms(value: Option<&Value>) -> u64 {
    let Some(field) = value else {
        return 0;
    };
    let raw = match field {
        Value::Number(number) => number
            .as_u64()
            .or_else(|| number.as_i64().and_then(|n| u64::try_from(n).ok()))
            .or_else(|| {
                number
                    .as_f64()
                    .filter(|f| f.is_finite() && *f >= 0.0)
                    .map(|f| f as u64)
            }),
        Value::String(text) => text.trim().parse::<u64>().ok(),
        _ => None,
    };
    match raw {
        Some(value) if value > 10_000 => value,
        Some(value) => value.saturating_mul(1000),
        None => 0,
    }
}

/// Parses a streamer `/search/tracks` payload (`tracks[]`).
pub fn parse_monochrome_search(value: &Value) -> Vec<CanonicalTrack> {
    let Some(tracks) = value.get("tracks").and_then(Value::as_array) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for item in tracks {
        if item.get("playable").and_then(Value::as_bool) == Some(false) {
            continue;
        }
        let Some(id) = value_string(item, "trackId").or_else(|| value_string(item, "id")) else {
            continue;
        };
        let Some(title) = value_string(item, "title") else {
            continue;
        };
        let mut artists: Vec<String> = item
            .get("artistNames")
            .and_then(Value::as_array)
            .map(|names| {
                names
                    .iter()
                    .filter_map(Value::as_str)
                    .map(|name| name.trim().to_string())
                    .filter(|name| !name.is_empty())
                    .collect()
            })
            .unwrap_or_default();
        if artists.is_empty() {
            artists.push("Unknown artist".into());
        }
        let mut track = CanonicalTrack::new(title, artists);
        track.album =
            value_string(item, "albumTitle").or_else(|| value_string(item, "releaseTitle"));
        track.duration_ms = duration_to_ms(item.get("duration"));
        track.isrc = value_string(item, "isrc");
        track.cover_url =
            value_string(item, "artwork").or_else(|| value_string(item, "artworkUrl"));
        track.is_explicit = item
            .get("explicit")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        track.source_hints.insert("monochrome".into(), id);
        out.push(track);
    }
    out
}

fn split_relay_artists(raw: &str) -> Vec<String> {
    let chars: Vec<char> = raw.chars().collect();
    let mut parts = Vec::new();
    let mut current = String::new();
    for (index, ch) in chars.iter().enumerate() {
        if *ch == '&' {
            let previous = index.checked_sub(1).and_then(|i| chars.get(i)).copied();
            let next = chars.get(index + 1).copied();
            if previous != Some(' ') && next != Some(' ') {
                parts.push(std::mem::take(&mut current));
                continue;
            }
        }
        current.push(*ch);
    }
    parts.push(current);
    parts
        .into_iter()
        .map(|part| part.trim().to_string())
        .filter(|part| !part.is_empty())
        .collect()
}

/// Parses a relay `/search` payload (`data[]`).
pub fn parse_monochrome_relay_search(value: &Value) -> Vec<CanonicalTrack> {
    let Some(rows) = value.get("data").and_then(Value::as_array) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for item in rows {
        let Some(id) = value_string(item, "id") else {
            continue;
        };
        let Some(title) = value_string(item, "title") else {
            continue;
        };
        let raw_artist = item.get("artist").and_then(Value::as_str).unwrap_or("");
        let mut artists = split_relay_artists(raw_artist);
        if artists.is_empty() {
            artists.push("Unknown artist".into());
        }
        let mut track = CanonicalTrack::new(title, artists);
        track.album = value_string(item, "album");
        track.duration_ms = duration_to_ms(item.get("duration"));
        track.isrc = value_string(item, "isrc");
        track.source_hints.insert("monochrome".into(), id);
        out.push(track);
    }
    out
}

fn streamer_headers() -> HashMap<String, String> {
    let mut headers = streamer_headers_without_range();
    headers.insert("Range".into(), RANGE_HEADER_VALUE.into());
    headers
}

fn streamer_headers_without_range() -> HashMap<String, String> {
    let mut headers = HashMap::new();
    headers.insert("Accept".into(), "application/json".into());
    headers.insert("User-Agent".into(), BROWSER_UA.into());
    headers
}

fn relay_headers() -> HashMap<String, String> {
    let mut headers = relay_headers_without_range();
    headers.insert("Range".into(), RANGE_HEADER_VALUE.into());
    headers
}

fn relay_headers_without_range() -> HashMap<String, String> {
    let mut headers = streamer_headers_without_range();
    headers.insert("X-Relay-Client".into(), RELAY_CLIENT_HEADER.into());
    headers
}

async fn read_head_bytes(
    mut response: reqwest::Response,
    max_bytes: usize,
) -> Result<Vec<u8>, SourceError> {
    let mut out = Vec::with_capacity(max_bytes);
    while out.len() < max_bytes {
        match response.chunk().await {
            Ok(Some(chunk)) => {
                let remaining = max_bytes - out.len();
                let take = remaining.min(chunk.len());
                out.extend_from_slice(&chunk[..take]);
            }
            Ok(None) => break,
            Err(_) => {
                return Err(SourceError::Network(
                    "Monochrome: не удалось прочитать начало потока".into(),
                ))
            }
        }
    }
    Ok(out)
}

fn build_flac_result(
    url: String,
    headers: HashMap<String, String>,
    sample_rate_hz: u32,
    bit_depth: u8,
) -> AudioStreamResult {
    AudioStreamResult {
        url_or_path: url,
        codec: AudioCodec::Flac,
        container: "flac".into(),
        bitrate_kbps: GAPLESS_FLAC_BITRATE_KBPS,
        sample_rate_hz,
        bit_depth: Some(bit_depth),
        replay_gain_db: None,
        source_id: "monochrome".into(),
        is_lossless: true,
        sponsorblock_skip_ranges: Vec::new(),
        headers,
        expires_at_ms: Some(now_ms().saturating_add(STREAM_EXPIRES_MS)),
    }
}

#[derive(Clone)]
pub struct MonochromeSource {
    network: NetworkClient,
    config: MonochromeConfig,
}

impl std::fmt::Debug for MonochromeSource {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("MonochromeSource")
            .field("network", &self.network)
            .field("config", &self.config)
            .finish()
    }
}

impl MonochromeSource {
    pub fn new(network: NetworkClient, config: MonochromeConfig) -> Self {
        let mut normalized = config;
        normalized.base_url = normalize_server(&normalized.base_url)
            .unwrap_or_else(|| DEFAULT_MONOCHROME_STREAMER.to_string());
        normalized.session = normalized
            .session
            .map(|session| session.trim().to_string())
            .filter(|session| !session.is_empty());
        let mut relays: Vec<String> = Vec::new();
        for raw in &normalized.relay_servers {
            if let Some(server) = normalize_server(raw) {
                if !relays.contains(&server) && relays.len() < MAX_RELAY_SERVERS {
                    relays.push(server);
                }
            }
        }
        normalized.relay_servers = relays;
        Self {
            network,
            config: normalized,
        }
    }

    async fn try_streamer(&self, id: &str) -> Result<Option<AudioStreamResult>, SourceError> {
        let mut url = format!("{}/track/{}", self.config.base_url, id);
        if let Some(session) = self.config.session.as_deref() {
            url = format!("{url}?s={}", encode_component(session));
        }
        let response = match self
            .network
            .get_with_headers(&url, &streamer_headers())
            .await
        {
            Ok(response) => response,
            Err(_) => return Ok(None),
        };
        let head = read_head_bytes(response, 64).await?;
        let Some((sample_rate_hz, bit_depth)) = parse_flac_streaminfo(&head) else {
            return Ok(None);
        };
        let mut headers = HashMap::new();
        headers.insert("User-Agent".into(), BROWSER_UA.into());
        Ok(Some(build_flac_result(
            url,
            headers,
            sample_rate_hz,
            bit_depth,
        )))
    }

    async fn try_relay(
        &self,
        relay: &str,
        id: &str,
    ) -> Result<Option<AudioStreamResult>, SourceError> {
        let url = format!("{relay}/s/{}?q=flac", encode_component(id));
        let response = match self.network.get_with_headers(&url, &relay_headers()).await {
            Ok(response) => response,
            Err(_) => return Ok(None),
        };
        let stream_link = response
            .headers()
            .get("X-Relay-Stream")
            .and_then(|value| value.to_str().ok())
            .map(str::trim)
            .filter(|link| !link.is_empty())
            .map(ToOwned::to_owned);
        let Some(stream_link) = stream_link else {
            return Ok(None);
        };
        let relay_base = relay.trim_end_matches('/');
        if !stream_link.starts_with(&format!("{relay_base}/")) {
            return Ok(None);
        }
        let head = read_head_bytes(response, 64).await?;
        let Some((sample_rate_hz, bit_depth)) = parse_flac_streaminfo(&head) else {
            return Ok(None);
        };
        let mut headers = HashMap::new();
        headers.insert("User-Agent".into(), BROWSER_UA.into());
        headers.insert("X-Relay-Client".into(), RELAY_CLIENT_HEADER.into());
        Ok(Some(build_flac_result(
            stream_link,
            headers,
            sample_rate_hz,
            bit_depth,
        )))
    }

    async fn search_streamer(
        &self,
        query: &str,
        limit: u32,
    ) -> Result<Vec<CanonicalTrack>, SourceError> {
        let url = format!(
            "{}/search/tracks?q={}&limit={limit}",
            self.config.base_url,
            encode_component(query)
        );
        let value = self
            .network
            .get_json_with_headers(&url, &streamer_headers_without_range())
            .await
            .map_err(|err| SourceError::Network(format!("Monochrome: {err}")))?;
        Ok(parse_monochrome_search(&value))
    }

    async fn search_relay(
        &self,
        relay: &str,
        query: &str,
        limit: u32,
    ) -> Result<Vec<CanonicalTrack>, SourceError> {
        let url = format!("{relay}/search?q={}&n={limit}", encode_component(query));
        let value = self
            .network
            .get_json_with_headers(&url, &relay_headers_without_range())
            .await
            .map_err(|err| SourceError::Network(format!("Monochrome: {err}")))?;
        Ok(parse_monochrome_relay_search(&value))
    }
}

#[async_trait]
impl MusicSource for MonochromeSource {
    fn source_id(&self) -> &str {
        "monochrome"
    }

    async fn search(
        &self,
        query: &str,
        filter: &SearchFilter,
    ) -> Result<Vec<CanonicalTrack>, SourceError> {
        let trimmed = query.trim();
        if trimmed.is_empty() {
            return Ok(Vec::new());
        }
        let limit = if filter.limit == 0 { 8 } else { filter.limit };
        let mut last_error: Option<SourceError> = None;
        let mut any_ok_empty = false;

        match timeout(PER_SERVER_TIMEOUT, self.search_streamer(trimmed, limit)).await {
            Ok(Ok(mut tracks)) if !tracks.is_empty() => {
                tracks.truncate(limit as usize);
                return Ok(tracks);
            }
            Ok(Ok(_)) => any_ok_empty = true,
            Ok(Err(err)) => last_error = Some(err),
            Err(_) => {
                last_error = Some(SourceError::Network(
                    "Monochrome: таймаут streamer-сервера".into(),
                ))
            }
        }

        for relay in &self.config.relay_servers {
            match timeout(PER_SERVER_TIMEOUT, self.search_relay(relay, trimmed, limit)).await {
                Ok(Ok(mut tracks)) if !tracks.is_empty() => {
                    tracks.truncate(limit as usize);
                    return Ok(tracks);
                }
                Ok(Ok(_)) => any_ok_empty = true,
                Ok(Err(err)) => {
                    if last_error.is_none() {
                        last_error = Some(err);
                    }
                }
                Err(_) => {
                    if last_error.is_none() {
                        last_error = Some(SourceError::Network(
                            "Monochrome: таймаут relay-сервера".into(),
                        ));
                    }
                }
            }
        }

        if any_ok_empty {
            Ok(Vec::new())
        } else {
            Err(last_error
                .unwrap_or_else(|| SourceError::Network("Monochrome: поиск недоступен".into())))
        }
    }

    async fn resolve_stream(
        &self,
        track: &CanonicalTrack,
        _quality: &QualityProfile,
    ) -> Result<AudioStreamResult, SourceError> {
        let id = track
            .source_hints
            .get("monochrome")
            .map(String::as_str)
            .map(str::trim)
            .filter(|id| !id.is_empty())
            .ok_or_else(|| SourceError::Unsupported("Monochrome: трек без monochrome-id".into()))?
            .to_string();

        let has_session = self.config.session.is_some();
        let has_relays = !self.config.relay_servers.is_empty();
        if !has_session && !has_relays {
            return Err(SourceError::Unsupported(SESSION_REQUIRED_MESSAGE.into()));
        }

        let mut last_error: Option<SourceError> = None;
        if has_session {
            match timeout(PER_SERVER_TIMEOUT, self.try_streamer(&id)).await {
                Ok(Ok(Some(stream))) => return Ok(stream),
                Ok(Ok(None)) => {}
                Ok(Err(err)) => last_error = Some(err),
                Err(_) => {
                    last_error = Some(SourceError::Network(
                        "Monochrome: таймаут streamer-сервера".into(),
                    ))
                }
            }
        }

        for relay in &self.config.relay_servers {
            match timeout(PER_SERVER_TIMEOUT, self.try_relay(relay, &id)).await {
                Ok(Ok(Some(stream))) => return Ok(stream),
                Ok(Ok(None)) => {}
                Ok(Err(err)) => {
                    if last_error.is_none() {
                        last_error = Some(err);
                    }
                }
                Err(_) => {
                    if last_error.is_none() {
                        last_error = Some(SourceError::Network(
                            "Monochrome: таймаут relay-сервера".into(),
                        ));
                    }
                }
            }
        }

        Err(last_error.unwrap_or_else(|| {
            SourceError::Network("Monochrome: не удалось получить FLAC-поток".into())
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const SEARCH_FIXTURE: &str = include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/tests/fixtures/monochrome/search.json"
    ));
    const RELAY_SEARCH_FIXTURE: &str = include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/tests/fixtures/monochrome/relay_search.json"
    ));
    const FLAC_44100_16: &[u8] = include_bytes!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/tests/fixtures/monochrome/flac_44100_16.bin"
    ));
    const FLAC_96000_24: &[u8] = include_bytes!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/tests/fixtures/monochrome/flac_96000_24.bin"
    ));

    #[test]
    fn session_validation_accepts_token_shape_and_rejects_garbage() {
        let valid = "1700000000.abcdefgh_ABC-123.abcdefgh";
        assert_eq!(validate_monochrome_session(valid).unwrap(), valid);
        assert_eq!(
            validate_monochrome_session("  1700000000.abcdefgh.abcdefgh  ").unwrap(),
            "1700000000.abcdefgh.abcdefgh"
        );
        for bad in [
            "",
            "170000000.abcdefgh.abcdefgh",
            "1700000000.abc.abcdefgh",
            "1700000000.abcdefgh.abc",
            "1700000000.abcdefgh.abc$efgh",
            "1700000000.abcdefgh.abcdefgh extra",
        ] {
            let err = validate_monochrome_session(bad).unwrap_err();
            assert!(err.contains("сессии"), "{err}");
            assert!(
                !err.contains("abcdefgh"),
                "session must not leak into error: {err}"
            );
        }
    }

    #[test]
    fn server_normalization_dedupes_and_validates() {
        assert!(normalize_monochrome_servers(&[]).unwrap().is_empty());
        let servers = vec![
            "https://relay.example/".to_string(),
            "https://relay.example".to_string(),
            "http://127.0.0.1:9000/api/?x=1#frag".to_string(),
            " relay2.example/base ".to_string(),
        ];
        assert_eq!(
            normalize_monochrome_servers(&servers).unwrap(),
            vec![
                "https://relay.example".to_string(),
                "http://127.0.0.1:9000/api".to_string(),
                "https://relay2.example/base".to_string(),
            ]
        );
        let bad = vec![
            "https://ok.example".to_string(),
            "ftp://bad.example".to_string(),
        ];
        let err = normalize_monochrome_servers(&bad).unwrap_err();
        assert!(err.contains("#1"), "{err}");
        let too_many: Vec<String> = (0..11)
            .map(|i| format!("https://relay{i}.example"))
            .collect();
        assert!(normalize_monochrome_servers(&too_many).is_err());
    }

    #[test]
    fn config_normalization_and_is_configured() {
        let cfg = MonochromeConfig::new("https://tracks.monochrome.st/");
        assert!(!cfg.is_configured());
        let cfg = cfg
            .with_session(" 1700000000.abcdefgh.abcdefgh ")
            .with_relay_servers(vec!["https://relay.example/".into()]);
        assert!(cfg.is_configured());
        let normalized = cfg.normalized().unwrap();
        assert_eq!(normalized.base_url, "https://tracks.monochrome.st");
        assert_eq!(
            normalized.session.as_deref(),
            Some("1700000000.abcdefgh.abcdefgh")
        );
        assert_eq!(normalized.relay_servers, vec!["https://relay.example"]);

        let bad_session =
            MonochromeConfig::new("https://tracks.monochrome.st").with_session("broken-token");
        assert!(bad_session.normalized().is_err());

        let empty_base = MonochromeConfig::new("   ");
        assert!(empty_base.normalized().is_err());
    }

    #[test]
    fn config_debug_redacts_session_and_keeps_public_fields() {
        let cfg = MonochromeConfig::new("https://tracks.monochrome.st")
            .with_session("1700000000.secretsecret.aaaabbbb")
            .with_relay_servers(vec!["https://relay.example".into()]);
        let rendered = format!("{cfg:?}");
        assert!(rendered.contains("MonochromeConfig"));
        assert!(rendered.contains("https://tracks.monochrome.st"));
        assert!(rendered.contains("https://relay.example"));
        assert!(rendered.contains("<redacted>"));
        assert!(!rendered.contains("secretsecret"));
        assert!(!rendered.contains("1700000000"));
    }

    #[test]
    fn flac_streaminfo_parses_fixture_headers() {
        assert_eq!(parse_flac_streaminfo(FLAC_44100_16), Some((44_100, 16)));
        assert_eq!(parse_flac_streaminfo(FLAC_96000_24), Some((96_000, 24)));
        let mut bad_magic = FLAC_44100_16.to_vec();
        bad_magic[0] = b'X';
        assert_eq!(parse_flac_streaminfo(&bad_magic), None);
        assert_eq!(parse_flac_streaminfo(b"fLaC"), None);
        assert_eq!(parse_flac_streaminfo(&FLAC_44100_16[..15]), None);
        assert_eq!(
            parse_flac_streaminfo(&FLAC_44100_16[..16]),
            Some((44_100, 16))
        );
        let mut invalid_range = FLAC_44100_16.to_vec();
        invalid_range[18] = 0xFF;
        invalid_range[19] = 0xFF;
        invalid_range[20] = 0xF0;
        assert_eq!(parse_flac_streaminfo(&invalid_range), Some((44_100, 16)));
    }

    #[test]
    fn streamer_search_fixture_parses() {
        let value: Value = serde_json::from_str(SEARCH_FIXTURE).unwrap();
        let tracks = parse_monochrome_search(&value);
        assert_eq!(tracks.len(), 2);
        let first = &tracks[0];
        assert_eq!(first.title, "Around the World");
        assert_eq!(first.artists, vec!["Daft Punk"]);
        assert_eq!(first.duration_ms, 429_533);
        assert_eq!(first.isrc.as_deref(), Some("GBDUW0600009"));
        assert_eq!(
            first.cover_url.as_deref(),
            Some("https://apiv2.monochrome.st/default/proxy/mi/155143793526444032-1A01.jpg")
        );
        assert_eq!(
            first.source_hints.get("monochrome").map(String::as_str),
            Some("155143832910958592")
        );
        assert_eq!(
            tracks[1].title,
            "Around the World / Harder, Better, Faster, Stronger"
        );
        assert_eq!(tracks[1].duration_ms, 342_626);
    }

    #[test]
    fn streamer_search_skips_unplayable_and_handles_seconds_and_albums() {
        let value = json!({
            "tracks": [
                {"trackId": "t1", "title": "Playable", "artistNames": ["A", "B"], "duration": 200, "albumTitle": "Album"},
                {"trackId": "t2", "title": "Blocked", "playable": false, "artistNames": ["A"], "duration": 100},
                {"id": "t3", "title": "Fallback id", "releaseTitle": "Release", "duration": 10050}
            ]
        });
        let tracks = parse_monochrome_search(&value);
        assert_eq!(tracks.len(), 2);
        assert_eq!(tracks[0].artists, vec!["A", "B"]);
        assert_eq!(tracks[0].duration_ms, 200_000);
        assert_eq!(tracks[0].album.as_deref(), Some("Album"));
        assert_eq!(tracks[1].source_hints["monochrome"], "t3");
        assert_eq!(tracks[1].album.as_deref(), Some("Release"));
        assert_eq!(tracks[1].duration_ms, 10_050);
    }

    #[test]
    fn relay_search_fixture_parses_and_splits_artists() {
        let value: Value = serde_json::from_str(RELAY_SEARCH_FIXTURE).unwrap();
        let tracks = parse_monochrome_relay_search(&value);
        assert_eq!(tracks.len(), 2);
        assert_eq!(tracks[0].title, "Around the World");
        assert_eq!(tracks[0].artists, vec!["Daft Punk"]);
        assert_eq!(tracks[0].album.as_deref(), Some("Homework"));
        assert_eq!(tracks[0].duration_ms, 429_000);
        assert_eq!(tracks[0].isrc.as_deref(), Some("GBDUW0600009"));
        assert_eq!(tracks[0].source_hints["monochrome"], "relay-1");
        assert_eq!(tracks[1].artists, vec!["AC", "DC & Friends"]);
        assert_eq!(tracks[1].album, None);
        assert_eq!(tracks[1].duration_ms, 429_000);
    }

    #[test]
    fn relay_artist_split_rules() {
        assert_eq!(split_relay_artists("AC&DC"), vec!["AC", "DC"]);
        assert_eq!(split_relay_artists("A & B"), vec!["A & B"]);
        assert_eq!(split_relay_artists("A&B & C&D"), vec!["A", "B & C", "D"]);
        assert_eq!(split_relay_artists("  &  "), vec!["&"]);
        assert_eq!(split_relay_artists("   "), Vec::<String>::new());
    }

    #[test]
    fn empty_and_degraded_payloads_return_empty() {
        assert!(parse_monochrome_search(&json!({})).is_empty());
        assert!(parse_monochrome_search(&json!({"tracks": "bad"})).is_empty());
        assert!(parse_monochrome_relay_search(&json!({"data": []})).is_empty());
        assert!(parse_monochrome_relay_search(&json!([])).is_empty());
    }
}
