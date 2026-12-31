//! Full internet-radio engine: Radio Browser API with DNS SRV mirror discovery, broadcast playlist
//! parsers (M3U/M3U8/PLS/XSPF), ICY metadata normalization, raw zero-transcode stream recording with
//! per-track splitting, exponential reconnect and Sleep-Timer fade helpers.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use async_trait::async_trait;
use core_models::{
    now_ms, IcyMetadataEvent, IcyStreamMetadata, RadioRecordingStatus, RadioStation, RegionRoute,
    StreamRecordingConfig,
};
use network::{EndpointsConfig, NetworkClient};
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};
use plugin_traits::{RadioError, RadioProvider};
use serde_json::Value;

fn encode(input: &str) -> String {
    utf8_percent_encode(input, NON_ALPHANUMERIC).to_string()
}

/// Resolves Radio Browser mirrors via `_api._tcp` (fallback `_http._tcp`) SRV records.
pub async fn resolve_radio_browser_srv(primary: &str, fallback: &str) -> Vec<String> {
    let lookup = |name: String| async move {
        tokio::task::spawn_blocking(move || {
            let resolver = hickory_resolver::Resolver::from_system_conf().ok()?;
            let lookup = resolver.srv_lookup(name).ok()?;
            let mut targets: Vec<(String, u16)> = lookup
                .iter()
                .map(|srv| {
                    (
                        srv.target().to_ascii().trim_end_matches('.').to_string(),
                        srv.port(),
                    )
                })
                .collect();
            targets.sort();
            targets.dedup();
            Some(targets)
        })
        .await
        .ok()
        .flatten()
        .unwrap_or_default()
    };
    let mut targets = lookup(primary.to_string()).await;
    if targets.is_empty() {
        targets = lookup(fallback.to_string()).await;
    }
    targets
        .into_iter()
        .filter(|(host, _)| !host.is_empty())
        .map(|(host, port)| {
            if port == 80 {
                format!("http://{host}")
            } else if port == 443 {
                format!("https://{host}")
            } else {
                format!("http://{host}:{port}")
            }
        })
        .collect()
}

/// Radio Browser client over dynamic SRV mirrors + configured fallback mirrors.
#[derive(Debug, Clone)]
pub struct RadioBrowserClient {
    network: NetworkClient,
    srv_primary: String,
    srv_fallback: String,
    static_mirrors: Vec<String>,
}

impl RadioBrowserClient {
    pub fn new(network: NetworkClient, config: &EndpointsConfig) -> Self {
        let (srv_primary, srv_fallback, static_mirrors) = config
            .meta
            .get("radio_browser")
            .map(|g| {
                let primary = g
                    .extra
                    .get("srv")
                    .and_then(Value::as_str)
                    .unwrap_or("_api._tcp.radio-browser.info")
                    .to_string();
                let fallback = g
                    .extra
                    .get("fallback_srv")
                    .and_then(Value::as_str)
                    .unwrap_or("_http._tcp.radio-browser.info")
                    .to_string();
                let mut mirrors = Vec::new();
                if !g.base_url.is_empty() {
                    mirrors.push(g.base_url.trim_end_matches('/').to_string());
                }
                for m in &g.mirrors {
                    let m = m.trim_end_matches('/').to_string();
                    if !m.is_empty() && !mirrors.contains(&m) {
                        mirrors.push(m);
                    }
                }
                (primary, fallback, mirrors)
            })
            .unwrap_or_else(|| {
                (
                    "_api._tcp.radio-browser.info".into(),
                    "_http._tcp.radio-browser.info".into(),
                    vec![
                        "https://all.api.radio-browser.info".into(),
                        "https://de1.api.radio-browser.info".into(),
                        "https://fi1.api.radio-browser.info".into(),
                    ],
                )
            });
        Self {
            network,
            srv_primary,
            srv_fallback,
            static_mirrors,
        }
    }

    pub async fn mirrors(&self) -> Vec<String> {
        let mut mirrors = resolve_radio_browser_srv(&self.srv_primary, &self.srv_fallback).await;
        for m in &self.static_mirrors {
            if !mirrors.contains(m) {
                mirrors.push(m.clone());
            }
        }
        mirrors
    }

    async fn get_json_mirrors(&self, path: &str) -> Result<Value, RadioError> {
        let mirrors = self.mirrors().await;
        if mirrors.is_empty() {
            return Err(RadioError::DnsResolveFailed);
        }
        let mut last = String::new();
        for base in mirrors {
            let url = format!("{base}{path}");
            match self.network.get_json(&url).await {
                Ok(value) => return Ok(value),
                Err(err) => last = err.to_string(),
            }
        }
        Err(RadioError::Network(last))
    }

    pub async fn search(
        &self,
        query: &str,
        tag: Option<&str>,
        country: Option<&str>,
        limit: u32,
    ) -> Result<Vec<RadioStation>, RadioError> {
        let mut path = format!(
            "/json/stations/search?limit={}&hidebroken=true&order=votes&reverse=true",
            limit.clamp(1, 500)
        );
        if !query.trim().is_empty() {
            path.push_str(&format!("&name={}", encode(query.trim())));
        }
        if let Some(tag) = tag.filter(|t| !t.trim().is_empty()) {
            path.push_str(&format!("&tag={}", encode(tag.trim())));
        }
        if let Some(country) = country.filter(|c| !c.trim().is_empty()) {
            path.push_str(&format!("&countrycode={}", encode(country.trim())));
        }
        let value = self.get_json_mirrors(&path).await?;
        Ok(parse_radio_browser_stations(&value))
    }
}

/// Parses Radio Browser JSON station array.
pub fn parse_radio_browser_stations(value: &Value) -> Vec<RadioStation> {
    let Some(items) = value.as_array() else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for item in items {
        let Some(name) = item.get("name").and_then(Value::as_str) else {
            continue;
        };
        let Some(uuid) = item
            .get("stationuuid")
            .or_else(|| item.get("id"))
            .and_then(Value::as_str)
        else {
            continue;
        };
        let stream_url = item
            .get("url_resolved")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .or_else(|| item.get("url").and_then(Value::as_str))
            .unwrap_or_default()
            .to_string();
        if !(stream_url.starts_with("http://") || stream_url.starts_with("https://")) {
            continue;
        }
        let country_code = item
            .get("countrycode")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_uppercase();
        let tags = item
            .get("tags")
            .and_then(Value::as_str)
            .map(|s| {
                s.split(',')
                    .map(|t| t.trim().to_lowercase())
                    .filter(|t| !t.is_empty())
                    .collect::<Vec<_>>()
            })
            .unwrap_or_default();
        out.push(RadioStation {
            id: uuid.to_string(),
            name: clean_text(name),
            stream_url,
            homepage: non_empty_str(item, "homepage"),
            favicon_url: non_empty_str(item, "favicon"),
            country_code: country_code.clone(),
            tags,
            codec: item
                .get("codec")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_uppercase(),
            bitrate_kbps: item.get("bitrate").and_then(Value::as_u64).unwrap_or(0) as u32,
            region_route: default_region_for_country(&country_code),
            is_custom: false,
        });
    }
    out
}

fn non_empty_str(item: &Value, key: &str) -> Option<String> {
    item.get(key)
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .map(ToOwned::to_owned)
}

fn default_region_for_country(country_code: &str) -> RegionRoute {
    if country_code.eq_ignore_ascii_case("RU") || country_code.eq_ignore_ascii_case("BY") {
        RegionRoute::DirectRf
    } else {
        RegionRoute::ProxyEu
    }
}

/// Parses the bundled `radio_stations_fallback.json`.
pub fn parse_fallback_catalog(json: &str) -> Result<Vec<RadioStation>, RadioError> {
    let value: Value =
        serde_json::from_str(json).map_err(|e| RadioError::Parse(format!("fallback JSON: {e}")))?;
    let arr = value
        .get("stations")
        .and_then(Value::as_array)
        .or_else(|| value.as_array())
        .ok_or_else(|| RadioError::Parse("fallback catalog has no stations array".into()))?;
    let mut out = Vec::new();
    for item in arr {
        let station: RadioStation = serde_json::from_value(item.clone())
            .map_err(|e| RadioError::Parse(format!("fallback station: {e}")))?;
        if station.stream_url.starts_with("http://") || station.stream_url.starts_with("https://") {
            out.push(station);
        }
    }
    Ok(out)
}

/// Extracts the final audio stream URL from an M3U/M3U8/PLS/XSPF broadcast playlist.
pub fn parse_playlist(content: &str, base_url: Option<&str>) -> Result<String, RadioError> {
    let trimmed = content.trim_start_matches('\u{feff}').trim();
    if trimmed.is_empty() {
        return Err(RadioError::Parse("empty radio playlist".into()));
    }
    let lower = trimmed.to_ascii_lowercase();
    let candidate = if lower.contains("<playlist") && lower.contains("<track") {
        parse_xspf(trimmed)?
    } else if lower.contains("[playlist]")
        || lower.contains("numberofentries")
        || lower.contains("file1=")
    {
        parse_pls(trimmed)?
    } else {
        parse_m3u(trimmed)?
    };
    Ok(resolve_relative_url(base_url, &candidate))
}

fn parse_m3u(content: &str) -> Result<String, RadioError> {
    for line in content.lines() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        // Direct URLs, protocol-relative URLs and relative paths are all valid M3U entries.
        if !line.contains(char::is_whitespace) {
            return Ok(line.to_string());
        }
    }
    Err(RadioError::Parse("m3u playlist has no stream URL".into()))
}

fn parse_pls(content: &str) -> Result<String, RadioError> {
    let mut entries: Vec<(u32, String)> = Vec::new();
    for line in content.lines() {
        let line = line.trim();
        let Some((key, value)) = line.split_once('=') else {
            continue;
        };
        let key_lower = key.trim().to_ascii_lowercase();
        if let Some(rest) = key_lower.strip_prefix("file") {
            if let Ok(index) = rest.parse::<u32>() {
                let value = value.trim();
                if value.starts_with("http://") || value.starts_with("https://") {
                    entries.push((index, value.to_string()));
                }
            }
        }
    }
    entries.sort_by_key(|(idx, _)| *idx);
    entries
        .into_iter()
        .next()
        .map(|(_, url)| url)
        .ok_or_else(|| RadioError::Parse("pls playlist has no FileN= URL".into()))
}

fn parse_xspf(content: &str) -> Result<String, RadioError> {
    let lower = content.to_ascii_lowercase();
    let mut search_from = 0usize;
    while let Some(rel) = lower[search_from..].find("<location") {
        let start = search_from + rel;
        let after = &content[start..];
        let Some(tag_end) = after.find('>') else {
            break;
        };
        let tag = &after[..tag_end];
        let text_start = start + tag_end + 1;
        let Some(close_rel) = lower[text_start..].find("</location>") else {
            break;
        };
        let raw = content[text_start..text_start + close_rel].trim();
        if raw.starts_with("http://") || raw.starts_with("https://") {
            return Ok(xml_unescape(raw));
        }
        let _ = tag;
        search_from = text_start + close_rel + 1;
    }
    Err(RadioError::Parse(
        "xspf playlist has no <location> URL".into(),
    ))
}

fn resolve_relative_url(base_url: Option<&str>, candidate: &str) -> String {
    if candidate.starts_with("http://") || candidate.starts_with("https://") {
        return candidate.to_string();
    }
    if let Some(base) = base_url {
        if let Ok(joined) = url::Url::parse(base).and_then(|b| b.join(candidate)) {
            return joined.to_string();
        }
    }
    candidate.to_string()
}

fn xml_unescape(input: &str) -> String {
    input
        .replace("&amp;", "&")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&apos;", "'")
}

/// Normalizes an ICY `StreamTitle` into artist/track: strips station names, FM frequencies and
/// advertising noise. `station_name` lets us remove the broadcast brand.
pub fn parse_icy_metadata_with_station(raw: &str, station_name: Option<&str>) -> IcyMetadataEvent {
    let cleaned = normalize_icy_title(raw, station_name);
    let (artist, track) = match cleaned.split_once(" - ") {
        Some((a, t)) if !a.trim().is_empty() && !t.trim().is_empty() => {
            (Some(a.trim().to_string()), Some(t.trim().to_string()))
        }
        _ => (
            None,
            if cleaned.is_empty() {
                None
            } else {
                Some(cleaned.clone())
            },
        ),
    };
    IcyMetadataEvent {
        raw_title: raw.to_string(),
        parsed_artist: artist,
        parsed_track: track,
        timestamp_ms: now_ms(),
    }
}

/// Generic ICY metadata parser (trait contract).
pub fn parse_icy_metadata(raw: &str) -> IcyMetadataEvent {
    parse_icy_metadata_with_station(raw, None)
}

fn normalize_icy_title(raw: &str, station_name: Option<&str>) -> String {
    let mut text = raw.replace(['\0', '\r', '\n'], " ");
    text = text.trim().to_string();
    if let Some(prefix) = text.strip_prefix("StreamTitle='") {
        text = prefix.trim_end_matches("';").trim().to_string();
    }
    if let Some(name) = station_name.filter(|n| !n.trim().is_empty()) {
        text = remove_case_insensitive(&text, name.trim());
        let tag = format!("[{}]", name.trim());
        text = remove_case_insensitive(&text, &tag);
        let suffix = format!(" - {}", name.trim());
        text = remove_case_insensitive(&text, &suffix);
    }
    // Strip bracketed advertising/quality markers and FM frequencies.
    text = remove_bracketed(&text, '[', ']');
    text = remove_bracketed(&text, '(', ')');
    let raw_tokens: Vec<&str> = text.split_whitespace().collect();
    let mut tokens: Vec<&str> = Vec::new();
    for (i, tok) in raw_tokens.iter().enumerate() {
        let lower = tok.to_ascii_lowercase();
        let is_fm = lower == "fm" || lower == "fm,";
        let next_is_fm = raw_tokens
            .get(i + 1)
            .is_some_and(|n| n.eq_ignore_ascii_case("fm") || n.eq_ignore_ascii_case("fm,"));
        let is_frequency = lower
            .trim_end_matches(',')
            .chars()
            .all(|c| c.is_ascii_digit() || c == '.')
            && lower.chars().any(|c| c.is_ascii_digit());
        if is_fm
            || (is_frequency && next_is_fm)
            || lower.contains("finest")
            || lower.contains("hit music")
        {
            continue;
        }
        tokens.push(tok);
    }
    let joined = tokens.join(" ");
    joined
        .trim_matches(|c: char| c == '-' || c == '|' || c.is_whitespace())
        .to_string()
}

fn remove_case_insensitive(haystack: &str, needle: &str) -> String {
    if needle.is_empty() {
        return haystack.to_string();
    }
    let lower_h = haystack.to_lowercase();
    let lower_n = needle.to_lowercase();
    if let Some(idx) = lower_h.find(&lower_n) {
        let mut out = String::new();
        out.push_str(&haystack[..idx]);
        out.push_str(&haystack[idx + needle.len()..]);
        out
    } else {
        haystack.to_string()
    }
}

fn remove_bracketed(text: &str, open: char, close: char) -> String {
    let mut out = String::new();
    let mut depth = 0usize;
    for ch in text.chars() {
        if ch == open {
            depth += 1;
        } else if ch == close && depth > 0 {
            depth -= 1;
        } else if depth == 0 {
            out.push(ch);
        }
    }
    out
}

fn clean_text(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Parses the response headers `icy-name`, `icy-genre`, `icy-br`.
pub fn parse_icy_headers(headers: &HashMap<String, String>) -> IcyStreamMetadata {
    let get = |key: &str| headers.get(key).cloned();
    IcyStreamMetadata {
        icy_name: get("icy-name"),
        icy_genre: get("icy-genre"),
        icy_bitrate: get("icy-br").and_then(|s| s.trim().parse().ok()),
        current_title: None,
    }
}

/// Sleep Timer: returns the gain factor [0..1] with logarithmic fade-out in the final `fade_ms`.
pub fn sleep_timer_gain(remaining_ms: u64, fade_ms: u64) -> f32 {
    if remaining_ms == 0 {
        return 0.0;
    }
    if fade_ms == 0 || remaining_ms >= fade_ms {
        return 1.0;
    }
    let t = remaining_ms as f32 / fade_ms as f32;
    (t * t).clamp(0.0, 1.0)
}

/// Exponential reconnect backoff sequence: 1s, 2s, 5s, then 10s maximum.
pub fn reconnect_delay(attempt: u32) -> Duration {
    match attempt {
        0 => Duration::from_secs(1),
        1 => Duration::from_secs(2),
        2 => Duration::from_secs(5),
        _ => Duration::from_secs(10),
    }
}

/// Clamps the configured radio preload buffer into the 3..15 second range.
pub fn clamp_buffer_seconds(seconds: u32) -> u32 {
    seconds.clamp(3, 15)
}

/// Route selected for a station under the current app VPN mode.
pub fn route_mode_for_station(
    route: RegionRoute,
    app_mode: core_models::VpnMode,
) -> core_models::VpnMode {
    match route {
        RegionRoute::DirectRf => core_models::VpnMode::DirectOnly,
        RegionRoute::ProxyEu => {
            if app_mode == core_models::VpnMode::DirectOnly {
                app_mode
            } else {
                core_models::VpnMode::VpnOnly
            }
        }
        RegionRoute::Auto => app_mode,
    }
}

/// Active recording descriptor managed by [`RadioEngine`].
#[derive(Debug, Clone)]
struct ActiveRecording {
    stop: Arc<AtomicBool>,
    path: Arc<Mutex<String>>,
    bytes: Arc<AtomicU64>,
}

/// Radio engine integrating catalog, playlist resolution and zero-loss recording.
#[derive(Debug, Clone)]
pub struct RadioEngine {
    network: NetworkClient,
    browser: RadioBrowserClient,
    recordings: Arc<Mutex<HashMap<String, ActiveRecording>>>,
}

impl RadioEngine {
    pub fn new(network: NetworkClient, config: &EndpointsConfig) -> Self {
        Self {
            browser: RadioBrowserClient::new(network.clone(), config),
            network,
            recordings: Arc::new(Mutex::new(HashMap::new())),
        }
    }

    pub fn browser(&self) -> &RadioBrowserClient {
        &self.browser
    }

    pub async fn search_stations(
        &self,
        query: &str,
        tag: Option<&str>,
        country: Option<&str>,
        limit: u32,
    ) -> Result<Vec<RadioStation>, RadioError> {
        self.browser.search(query, tag, country, limit).await
    }

    /// Fetches a playlist URL (or returns a direct stream URL) and extracts the final audio URL.
    pub async fn resolve_playlist_url(&self, input_url: &str) -> Result<String, RadioError> {
        let trimmed = input_url.trim();
        if !(trimmed.starts_with("http://") || trimmed.starts_with("https://")) {
            return Err(RadioError::Parse(
                "radio URL must start with http(s)://".into(),
            ));
        }
        let lower = trimmed.to_ascii_lowercase();
        let looks_direct = lower.ends_with(".aac")
            || lower.ends_with(".aacp")
            || lower.ends_with(".mp3")
            || lower.ends_with(".ogg")
            || lower.ends_with(".flac")
            || lower.ends_with(".m3u8") && !lower.contains("playlist");
        if looks_direct && !lower.ends_with(".m3u8") {
            return Ok(trimmed.to_string());
        }
        let mut current = trimmed.to_string();
        for _ in 0..3 {
            let content = self
                .network
                .get_text(&current, &HashMap::new())
                .await
                .map_err(|e| RadioError::Network(e.to_string()))?;
            let head = content.chars().take(512).collect::<String>();
            let seems_playlist = head.contains("#EXTM3U")
                || head.to_ascii_lowercase().contains("[playlist]")
                || head.to_ascii_lowercase().contains("<playlist")
                || head.contains("<location");
            if !seems_playlist {
                if head.trim_start().starts_with("http://")
                    || head.trim_start().starts_with("https://")
                {
                    let next = head.trim().lines().next().unwrap_or("").trim().to_string();
                    current = resolve_relative_url(Some(&current), &next);
                    continue;
                }
                // Binary stream (server did not expose playlist text): treat original as direct.
                return Ok(trimmed.to_string());
            }
            let next = parse_playlist(&content, Some(&current))?;
            if next == current {
                return Ok(next);
            }
            current = next;
        }
        Ok(current)
    }

    /// Starts raw byte dump of a radio stream (zero transcoding), optionally splitting by ICY title.
    pub async fn start_recording(
        &self,
        config: StreamRecordingConfig,
        stream_url: String,
        station_name: Option<String>,
    ) -> Result<(), RadioError> {
        if stream_url.trim().is_empty() {
            return Err(RadioError::Parse("empty stream URL".into()));
        }
        let mut map = self.recordings.lock().unwrap_or_else(|e| e.into_inner());
        if map.contains_key(&config.station_id) {
            return Err(RadioError::Network(
                "station is already being recorded".into(),
            ));
        }
        std::fs::create_dir_all(&config.output_directory)?;
        let ext = infer_stream_extension(&stream_url);
        let initial_path = PathBuf::from(&config.output_directory).join(format!(
            "{}-{}.{}",
            sanitize_file_stem(&config.station_id),
            now_ms(),
            ext
        ));
        let path_shared = Arc::new(Mutex::new(initial_path.to_string_lossy().to_string()));
        let stop = Arc::new(AtomicBool::new(false));
        let bytes = Arc::new(AtomicU64::new(0));
        let active = ActiveRecording {
            stop: stop.clone(),
            path: path_shared.clone(),
            bytes: bytes.clone(),
        };
        map.insert(config.station_id.clone(), active);
        drop(map);

        let network = self.network.clone();
        let station_id = config.station_id.clone();
        let output_dir = config.output_directory.clone();
        let split = config.split_by_track;
        tokio::spawn(async move {
            let mut attempt = 0u32;
            loop {
                if stop.load(Ordering::SeqCst) {
                    break;
                }
                match record_once(
                    &network,
                    &stream_url,
                    &path_shared,
                    &bytes,
                    &stop,
                    &output_dir,
                    &station_id,
                    station_name.as_deref(),
                    split,
                    ext,
                )
                .await
                {
                    Ok(()) => break,
                    Err(_) => {
                        if stop.load(Ordering::SeqCst) {
                            break;
                        }
                        tokio::time::sleep(reconnect_delay(attempt)).await;
                        attempt = attempt.saturating_add(1);
                    }
                }
            }
        });
        Ok(())
    }

    /// Stops recording and returns the last written file path.
    pub fn stop_recording(&self, station_id: &str) -> Result<String, RadioError> {
        let active = {
            let mut map = self.recordings.lock().unwrap_or_else(|e| e.into_inner());
            map.remove(station_id)
        };
        let active = active
            .ok_or_else(|| RadioError::Parse(format!("no active recording for {station_id}")))?;
        active.stop.store(true, Ordering::SeqCst);
        let path = active
            .path
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone();
        Ok(path)
    }

    pub fn recording_status(&self, station_id: &str) -> Option<RadioRecordingStatus> {
        let map = self.recordings.lock().unwrap_or_else(|e| e.into_inner());
        map.get(station_id).map(|active| RadioRecordingStatus {
            station_id: station_id.to_string(),
            path: active
                .path
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .clone(),
            bytes: active.bytes.load(Ordering::SeqCst),
            active: !active.stop.load(Ordering::SeqCst),
        })
    }
}

fn sanitize_file_stem(input: &str) -> String {
    let cleaned: String = input
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' || c == '_' {
                c
            } else {
                '_'
            }
        })
        .collect();
    if cleaned.is_empty() {
        "radio".into()
    } else {
        cleaned
    }
}

fn infer_stream_extension(url: &str) -> &'static str {
    let lower = url.to_ascii_lowercase();
    if lower.contains(".flac") {
        "flac"
    } else if lower.contains(".ogg") || lower.contains(".opus") {
        "ogg"
    } else if lower.contains(".aac") || lower.contains(".aacp") {
        "aac"
    } else {
        "mp3"
    }
}

/// Incremental demuxer for ICY streams (`Icy-MetaData: 1`): separates raw audio bytes from
/// metadata blocks while preserving zero-loss audio. Works across arbitrary network chunk borders.
pub struct IcyDemuxer {
    metaint: Option<usize>,
    audio_left: usize,
    awaiting_len: bool,
    meta_left: usize,
    meta_buf: Vec<u8>,
}

impl IcyDemuxer {
    pub fn new(metaint: Option<usize>) -> Self {
        let mt = metaint.filter(|n| *n > 0);
        Self {
            metaint: mt,
            audio_left: mt.unwrap_or(0),
            awaiting_len: false,
            meta_left: 0,
            meta_buf: Vec::new(),
        }
    }

    /// Feeds a network chunk; invokes `audio` for raw audio slices and `metadata` for complete
    /// metadata blocks (raw text, e.g. `StreamTitle='...';`).
    pub fn feed<A: FnMut(&[u8]), M: FnMut(&str)>(
        &mut self,
        chunk: &[u8],
        mut audio: A,
        mut metadata: M,
    ) {
        let mut pos = 0usize;
        while pos < chunk.len() {
            if self.meta_left > 0 {
                let take = self.meta_left.min(chunk.len() - pos);
                self.meta_buf.extend_from_slice(&chunk[pos..pos + take]);
                self.meta_left -= take;
                pos += take;
                if self.meta_left == 0 {
                    let raw = String::from_utf8_lossy(&self.meta_buf).into_owned();
                    self.meta_buf.clear();
                    metadata(&raw);
                    if let Some(mt) = self.metaint {
                        self.audio_left = mt;
                    }
                }
                continue;
            }
            if self.metaint.is_none() {
                audio(&chunk[pos..]);
                break;
            }
            if self.awaiting_len {
                let len = chunk[pos] as usize * 16;
                pos += 1;
                self.awaiting_len = false;
                if len == 0 {
                    self.audio_left = self.metaint.unwrap_or(1);
                } else {
                    self.meta_left = len;
                }
                continue;
            }
            let take = self.audio_left.min(chunk.len() - pos);
            if take > 0 {
                audio(&chunk[pos..pos + take]);
                pos += take;
                self.audio_left -= take;
            }
            if self.audio_left == 0 {
                self.awaiting_len = true;
            }
        }
    }
}

/// Extracts `StreamTitle` from a raw ICY metadata block.
pub fn extract_stream_title(raw: &str) -> Option<String> {
    let cleaned = raw.trim_matches(|c: char| c == '\0' || c.is_whitespace());
    let marker = "StreamTitle='";
    let start = cleaned.find(marker)? + marker.len();
    let rest = &cleaned[start..];
    let end = rest
        .find("';")
        .or_else(|| rest.find('\''))
        .unwrap_or(rest.len());
    let title = rest[..end].trim_matches('\0').trim().to_string();
    if title.is_empty() {
        None
    } else {
        Some(title)
    }
}

#[allow(clippy::too_many_arguments)]
async fn record_once(
    network: &NetworkClient,
    url: &str,
    path_shared: &Arc<Mutex<String>>,
    bytes_counter: &Arc<AtomicU64>,
    stop: &Arc<AtomicBool>,
    output_dir: &str,
    station_id: &str,
    station_name: Option<&str>,
    split: bool,
    initial_ext: &str,
) -> Result<(), RadioError> {
    let mut headers = HashMap::new();
    headers.insert("Icy-MetaData".into(), "1".into());
    let response = network
        .get_stream_with_headers(url, &headers)
        .await
        .map_err(|e| RadioError::Network(e.to_string()))?;
    let metaint = response
        .headers()
        .get("icy-metaint")
        .and_then(|v| v.to_str().ok())
        .and_then(|s| s.trim().parse::<usize>().ok())
        .filter(|n| *n > 0);
    let mut demuxer = IcyDemuxer::new(metaint);
    let mut current_path = path_shared
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .clone();
    let mut file = tokio::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(&current_path)
        .await?;
    let mut last_title = String::new();
    let mut response = response;
    loop {
        if stop.load(Ordering::SeqCst) {
            break;
        }
        match tokio::time::timeout(Duration::from_secs(20), response.chunk()).await {
            Err(_) => return Err(RadioError::Network("radio stream read timed out".into())),
            Ok(Err(err)) => return Err(RadioError::Network(err.to_string())),
            Ok(Ok(None)) => break,
            Ok(Ok(Some(chunk))) => {
                let mut audio_buf = Vec::with_capacity(chunk.len());
                let mut titles = Vec::new();
                demuxer.feed(
                    &chunk,
                    |audio| audio_buf.extend_from_slice(audio),
                    |meta| {
                        if let Some(title) = extract_stream_title(meta) {
                            titles.push(title);
                        }
                    },
                );
                if !audio_buf.is_empty() {
                    tokio::io::AsyncWriteExt::write_all(&mut file, &audio_buf).await?;
                    bytes_counter.fetch_add(audio_buf.len() as u64, Ordering::SeqCst);
                }
                for title in titles {
                    if title == last_title {
                        continue;
                    }
                    last_title = title.clone();
                    if split && !title.is_empty() {
                        tokio::io::AsyncWriteExt::flush(&mut file).await?;
                        let next = PathBuf::from(output_dir).join(format!(
                            "{}-{}-{}.{}",
                            sanitize_file_stem(station_id),
                            now_ms(),
                            sanitize_file_stem(&normalize_icy_title(&title, station_name)),
                            initial_ext
                        ));
                        file = tokio::fs::OpenOptions::new()
                            .create(true)
                            .append(true)
                            .open(&next)
                            .await?;
                        current_path = next.to_string_lossy().to_string();
                        *path_shared.lock().unwrap_or_else(|e| e.into_inner()) =
                            current_path.clone();
                    }
                }
            }
        }
    }
    tokio::io::AsyncWriteExt::flush(&mut file).await?;
    Ok(())
}

#[async_trait]
impl RadioProvider for RadioEngine {
    async fn search_stations(
        &self,
        query: &str,
        tag: Option<&str>,
        country: Option<&str>,
    ) -> Result<Vec<RadioStation>, RadioError> {
        self.search_stations(query, tag, country, 50).await
    }

    async fn resolve_playlist_url(&self, input_url: &str) -> Result<String, RadioError> {
        RadioEngine::resolve_playlist_url(self, input_url).await
    }

    async fn load_fallback_catalog(
        &self,
        json_content: &str,
    ) -> Result<Vec<RadioStation>, RadioError> {
        parse_fallback_catalog(json_content)
    }

    async fn start_stream_recording(
        &self,
        config: StreamRecordingConfig,
    ) -> Result<(), RadioError> {
        let _ = config;
        Err(RadioError::Parse(
            "radio_engine: use RadioEngine::start_recording(config, stream_url, station_name)"
                .into(),
        ))
    }

    async fn stop_stream_recording(&self, station_id: &str) -> Result<String, RadioError> {
        self.stop_recording(station_id)
    }

    fn parse_icy_metadata(&self, raw_metadata: &str) -> IcyMetadataEvent {
        parse_icy_metadata(raw_metadata)
    }
}

// ---------------------------------------------------------------------------------------------
// AcoustID / Chromaprint helpers. Fingerprints are computed in-process by the built-in
// `fingerprint` crate (pure-Rust Chromaprint port, no `fpcalc` binary required); lookups are
// real AcoustID API calls and fail explicitly when the application key is absent — no fake
// recognition. `parse_fpcalc_output` is kept for legacy external-tool callers.
// ---------------------------------------------------------------------------------------------

/// Computes a Chromaprint fingerprint in-process (no external `fpcalc` binary) and returns
/// `(compressed base64 fingerprint, rounded duration in seconds)`.
pub fn fingerprint_file(path: &std::path::Path) -> Result<(String, u32), String> {
    let result = fingerprint::fingerprint_file_with_meta(path)?;
    Ok((result.fingerprint, result.duration_s))
}

/// Computes a fingerprint in-process and returns the same JSON shape as `fpcalc -json`:
/// `{"fingerprint":"...","duration":N}` with duration in whole seconds.
pub fn fingerprint_file_json(path: &std::path::Path) -> Result<String, String> {
    let (fingerprint, duration) = fingerprint_file(path)?;
    Ok(serde_json::json!({"fingerprint": fingerprint, "duration": duration}).to_string())
}

/// Computes a Chromaprint fingerprint from mono 16-bit PCM samples.
pub fn fingerprint_pcm_i16(samples: &[i16], sample_rate: u32) -> Result<String, String> {
    fingerprint::fingerprint_pcm_i16(samples, sample_rate)
}

/// Compares two encoded Chromaprint fingerprints and returns a similarity score in `0.0..=1.0`.
pub fn fingerprint_similarity(first: &str, second: &str) -> Result<f32, String> {
    fingerprint::match_fingerprints(first, second).map(|result| result.similarity)
}

#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct AcoustIdMatch {
    pub recording_id: String,
    pub title: String,
    pub artists: Vec<String>,
    pub score: f32,
    pub release: Option<String>,
}

/// Parses `fpcalc` output in either `-json` form (`{"duration":..,"fingerprint":".."}`) or the
/// classic `DURATION=..\nFINGERPRINT=..` form.
pub fn parse_fpcalc_output(text: &str) -> Result<(String, u32), String> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return Err("fpcalc produced no output".into());
    }
    if trimmed.starts_with('{') {
        let value: Value =
            serde_json::from_str(trimmed).map_err(|e| format!("invalid fpcalc JSON: {e}"))?;
        let fingerprint = value
            .get("fingerprint")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .ok_or_else(|| "fpcalc JSON has no fingerprint".to_string())?;
        let duration = value
            .get("duration")
            .and_then(Value::as_f64)
            .unwrap_or(0.0)
            .round()
            .max(0.0) as u32;
        return Ok((fingerprint.to_string(), duration));
    }
    let mut duration = 0u32;
    let mut fingerprint: Option<String> = None;
    for line in trimmed.lines() {
        if let Some(rest) = line.strip_prefix("DURATION=") {
            duration = rest.trim().parse::<f64>().unwrap_or(0.0).round().max(0.0) as u32;
        } else if let Some(rest) = line.strip_prefix("FINGERPRINT=") {
            fingerprint = Some(rest.trim().to_string());
        }
    }
    let fingerprint = fingerprint
        .filter(|s| !s.is_empty())
        .ok_or_else(|| "fpcalc output has no FINGERPRINT line".to_string())?;
    Ok((fingerprint, duration))
}

/// Parses an AcoustID `/v2/lookup` response, keeping matches with recordings sorted by score.
pub fn parse_acoustid_response(json: &str) -> Result<Vec<AcoustIdMatch>, String> {
    let value: Value =
        serde_json::from_str(json).map_err(|e| format!("invalid AcoustID JSON: {e}"))?;
    if let Some(error) = value.get("error") {
        return Err(format!("AcoustID error: {}", error));
    }
    let mut matches = Vec::new();
    for result in value
        .get("results")
        .and_then(Value::as_array)
        .map(Vec::as_slice)
        .unwrap_or(&[])
    {
        let score = result.get("score").and_then(Value::as_f64).unwrap_or(0.0) as f32;
        for recording in result
            .get("recordings")
            .and_then(Value::as_array)
            .map(Vec::as_slice)
            .unwrap_or(&[])
        {
            let id = recording
                .get("id")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string();
            let title = recording
                .get("title")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string();
            if id.is_empty() || title.is_empty() {
                continue;
            }
            let artists: Vec<String> = recording
                .get("artists")
                .and_then(Value::as_array)
                .map(|items| {
                    items
                        .iter()
                        .filter_map(|a| a.get("name").and_then(Value::as_str))
                        .map(ToString::to_string)
                        .collect()
                })
                .unwrap_or_default();
            let release = recording
                .get("releases")
                .and_then(Value::as_array)
                .and_then(|r| r.first())
                .and_then(|r| r.get("title"))
                .and_then(Value::as_str)
                .map(ToString::to_string);
            matches.push(AcoustIdMatch {
                recording_id: id,
                title,
                artists,
                score,
                release,
            });
        }
    }
    matches.sort_by(|a, b| {
        b.score
            .partial_cmp(&a.score)
            .unwrap_or(std::cmp::Ordering::Equal)
    });
    Ok(matches)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_real_radio_browser_station_shape() {
        let payload = serde_json::json!([
            {
                "stationuuid": "96212f2a-0f2b-11e9-a80d-52543be04c81",
                "name": "Radio Record",
                "url": "https://radiorecord.hostingradio.ru/rr_main96.aacp",
                "url_resolved": "https://radiorecord.hostingradio.ru/rr_main96.aacp",
                "homepage": "https://www.radiorecord.ru",
                "favicon": "https://www.radiorecord.ru/favicon.ico",
                "tags": "dance,electronic",
                "countrycode": "RU",
                "codec": "AAC+",
                "bitrate": 96
            },
            {
                "stationuuid": "bad",
                "name": "No URL",
                "url": "ftp://unsupported"
            }
        ]);
        let stations = parse_radio_browser_stations(&payload);
        assert_eq!(stations.len(), 1);
        assert_eq!(stations[0].id, "96212f2a-0f2b-11e9-a80d-52543be04c81");
        assert_eq!(stations[0].region_route, RegionRoute::DirectRf);
        assert_eq!(stations[0].tags, vec!["dance", "electronic"]);
    }

    #[test]
    fn parses_m3u_pls_and_xspf_playlists() {
        let m3u = "#EXTM3U\n#EXTINF:-1,Radio\nhttps://stream.example/live.mp3\n";
        assert_eq!(
            parse_playlist(m3u, None).unwrap(),
            "https://stream.example/live.mp3"
        );
        let m3u_relative = "#EXTM3U\nstream/live.aac\n";
        assert_eq!(
            parse_playlist(m3u_relative, Some("https://host.example/list/radio.m3u")).unwrap(),
            "https://host.example/list/stream/live.aac"
        );
        let pls = "[playlist]\nFile2=https://stream.example/two.mp3\nFile1=https://stream.example/one.aac\nNumberOfEntries=2\n";
        assert_eq!(
            parse_playlist(pls, None).unwrap(),
            "https://stream.example/one.aac"
        );
        let xspf = r#"<?xml version="1.0"?><playlist version="1"><trackList><track><location>https://stream.example/x.ogg</location></track></trackList></playlist>"#;
        assert_eq!(
            parse_playlist(xspf, None).unwrap(),
            "https://stream.example/x.ogg"
        );
        assert!(parse_playlist("#EXTM3U\n", None).is_err());
        assert!(parse_playlist("[playlist]\nNumberOfEntries=0\n", None).is_err());
    }

    #[test]
    fn parses_fallback_catalog_asset() {
        let json = include_str!("../../../../assets/radio_stations_fallback.json");
        let stations = parse_fallback_catalog(json).unwrap();
        assert_eq!(stations.len(), 12);
        assert!(stations.iter().any(|s| s.name.contains("Radio Record")));
        assert!(stations.iter().any(|s| s.codec == "FLAC"));
    }

    #[test]
    fn normalizes_icy_metadata_and_splits_artist_title() {
        let event = parse_icy_metadata_with_station(
            "Radio Record - Daft Punk - Around The World [Radio Record] 100.5 FM",
            Some("Radio Record"),
        );
        assert_eq!(event.parsed_artist.as_deref(), Some("Daft Punk"));
        assert_eq!(event.parsed_track.as_deref(), Some("Around The World"));
        let plain = parse_icy_metadata("  Artist   -   Title  ");
        assert_eq!(plain.parsed_artist.as_deref(), Some("Artist"));
        assert_eq!(plain.parsed_track.as_deref(), Some("Title"));
        let junk = parse_icy_metadata("Station slogan only");
        assert!(junk.parsed_artist.is_none());
        assert_eq!(junk.parsed_track.as_deref(), Some("Station slogan only"));
    }

    #[test]
    fn parses_icy_headers_and_backoff_and_sleep_fade() {
        let mut headers = HashMap::new();
        headers.insert("icy-name".into(), "Test FM".into());
        headers.insert("icy-genre".into(), "Dance".into());
        headers.insert("icy-br".into(), "128".into());
        let meta = parse_icy_headers(&headers);
        assert_eq!(meta.icy_name.as_deref(), Some("Test FM"));
        assert_eq!(meta.icy_bitrate, Some(128));
        assert_eq!(reconnect_delay(0), Duration::from_secs(1));
        assert_eq!(reconnect_delay(1), Duration::from_secs(2));
        assert_eq!(reconnect_delay(2), Duration::from_secs(5));
        assert_eq!(reconnect_delay(9), Duration::from_secs(10));
        assert_eq!(clamp_buffer_seconds(1), 3);
        assert_eq!(clamp_buffer_seconds(30), 15);
        assert_eq!(sleep_timer_gain(60_000, 30_000), 1.0);
        assert_eq!(sleep_timer_gain(0, 30_000), 0.0);
        let mid = sleep_timer_gain(15_000, 30_000);
        assert!(mid > 0.0 && mid < 1.0);
    }

    #[test]
    fn icy_demuxer_splits_audio_and_metadata_across_chunk_borders() {
        // metaint=4, then audio 4 bytes, length byte (2 blocks = 32 bytes), metadata padded.
        let mut meta = b"StreamTitle='A - B';".to_vec();
        meta.resize(32, 0);
        let mut stream = Vec::new();
        stream.extend_from_slice(b"AAAA");
        stream.push(2);
        stream.extend_from_slice(&meta);
        stream.extend_from_slice(b"BBBB");
        stream.push(0);
        // Feed in awkward 3-byte chunks to exercise cross-chunk state.
        let mut demuxer = IcyDemuxer::new(Some(4));
        let mut audio = Vec::new();
        let mut titles = Vec::new();
        for chunk in stream.chunks(3) {
            demuxer.feed(
                chunk,
                |a| audio.extend_from_slice(a),
                |m| {
                    if let Some(t) = extract_stream_title(m) {
                        titles.push(t);
                    }
                },
            );
        }
        assert_eq!(audio, b"AAAABBBB");
        assert_eq!(titles, vec!["A - B"]);
    }

    #[test]
    fn extract_stream_title_handles_empty_and_unterminated_blocks() {
        assert_eq!(
            extract_stream_title("StreamTitle='Hello';padding\0\0").as_deref(),
            Some("Hello")
        );
        assert!(extract_stream_title("StreamTitle='';").is_none());
        assert!(extract_stream_title("\0\0\0").is_none());
    }

    #[test]
    fn resolves_station_route_overrides() {
        assert_eq!(
            route_mode_for_station(RegionRoute::DirectRf, core_models::VpnMode::Auto),
            core_models::VpnMode::DirectOnly
        );
        assert_eq!(
            route_mode_for_station(RegionRoute::ProxyEu, core_models::VpnMode::Auto),
            core_models::VpnMode::VpnOnly
        );
        assert_eq!(
            route_mode_for_station(RegionRoute::Auto, core_models::VpnMode::Auto),
            core_models::VpnMode::Auto
        );
    }

    #[test]
    fn parses_fpcalc_output_and_acoustid_response() {
        let (fp, dur) =
            parse_fpcalc_output(r#"{"duration": 214.52, "fingerprint": "AQADtM..."}"#).unwrap();
        assert_eq!(fp, "AQADtM...");
        assert_eq!(dur, 215);
        let (fp2, dur2) = parse_fpcalc_output("DURATION=12\nFINGERPRINT=ABC123\n").unwrap();
        assert_eq!((fp2.as_str(), dur2), ("ABC123", 12));
        assert!(parse_fpcalc_output("{}").is_err());
        assert!(parse_fpcalc_output("").is_err());

        let matches = parse_acoustid_response(
            r#"{
              "status": "ok",
              "results": [
                {
                  "score": 0.87,
                  "recordings": [
                    {
                      "id": "rec-1",
                      "title": "Around The World",
                      "artists": [{"name": "Daft Punk"}],
                      "releases": [{"title": "Homework"}]
                    }
                  ]
                },
                {
                  "score": 0.42,
                  "recordings": [
                    {"id": "rec-2", "title": "Other", "artists": [{"name": "X"}]}
                  ]
                }
              ]
            }"#,
        )
        .unwrap();
        assert_eq!(matches.len(), 2);
        assert_eq!(matches[0].recording_id, "rec-1");
        assert_eq!(matches[0].artists, vec!["Daft Punk"]);
        assert_eq!(matches[0].release.as_deref(), Some("Homework"));
        assert!(parse_acoustid_response(r#"{"error":{"message":"bad key"}}"#).is_err());
    }

    fn write_test_wav_i16(path: &std::path::Path, samples: &[i16], rate: u32) {
        let mut data = Vec::with_capacity(samples.len() * 2);
        for &s in samples {
            data.extend_from_slice(&s.to_le_bytes());
        }
        let data_size = data.len() as u32;
        let mut out = Vec::with_capacity(44 + data.len());
        out.extend_from_slice(b"RIFF");
        out.extend_from_slice(&(36 + data_size).to_le_bytes());
        out.extend_from_slice(b"WAVEfmt ");
        out.extend_from_slice(&16u32.to_le_bytes());
        out.extend_from_slice(&1u16.to_le_bytes()); // PCM
        out.extend_from_slice(&1u16.to_le_bytes()); // mono
        out.extend_from_slice(&rate.to_le_bytes());
        out.extend_from_slice(&(rate * 2).to_le_bytes());
        out.extend_from_slice(&2u16.to_le_bytes());
        out.extend_from_slice(&16u16.to_le_bytes());
        out.extend_from_slice(b"data");
        out.extend_from_slice(&data_size.to_le_bytes());
        out.extend_from_slice(&data);
        std::fs::write(path, out).unwrap();
    }

    #[test]
    fn computes_fingerprint_in_process_without_fpcalc() {
        let dir = tempfile::tempdir().unwrap();
        let wav = dir.path().join("recording.wav");
        let rate = 44_100u32;
        let frames = rate as usize * 5;
        let samples: Vec<i16> = (0..frames)
            .map(|i| {
                let t = i as f32 / rate as f32;
                let v = 0.4 * (t * 261.63 * std::f32::consts::TAU).sin()
                    + 0.25 * (t * 392.0 * std::f32::consts::TAU).sin()
                    + 0.15 * (t * 523.25 * std::f32::consts::TAU).sin();
                (v * 28000.0) as i16
            })
            .collect();
        write_test_wav_i16(&wav, &samples, rate);

        let json = fingerprint_file_json(&wav).expect("fingerprint without fpcalc");
        let value: Value = serde_json::from_str(&json).unwrap();
        let fp = value["fingerprint"].as_str().unwrap();
        assert!(!fp.is_empty());
        assert_eq!(value["duration"].as_u64(), Some(5));
        let (fp_direct, duration) = fingerprint_file(&wav).unwrap();
        assert_eq!(fp_direct, fp);
        assert_eq!(duration, 5);
        assert_eq!(fingerprint_similarity(fp, fp).unwrap(), 1.0);
        assert!(fingerprint_file_json(&dir.path().join("missing.wav")).is_err());
        assert!(fingerprint_pcm_i16(&[], rate).is_err());
        assert!(!fingerprint_pcm_i16(&samples, rate).unwrap().is_empty());
    }
}
