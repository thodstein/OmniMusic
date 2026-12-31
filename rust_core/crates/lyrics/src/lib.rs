//! Lyrics cascade: LRCLIB -> NetEase Cloud Music -> YouTube Music, LRC parsing, translation search
//! and plain-text translation. All network access goes through the shared `network::NetworkClient`
//! so Split-Routing and the in-app SOCKS5 proxy apply automatically.

use std::collections::HashMap;

use async_trait::async_trait;
use core_models::{CanonicalTrack, LyricsBundle, LyricsLine, LyricsPayload, SearchFilter};
use network::{EndpointsConfig, NetworkClient, NetworkError};
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};
use plugin_traits::{LyricsProvider, MusicSource, SourceError};
use serde_json::{json, Value};

pub mod rich;
pub use rich::{
    active_line_at, apply_lyrics_offset, parse_rich_lyrics, parse_ttml, parse_yrc, romanize_text,
    LyricsRich, LyricsRichLine, LyricsWord,
};

const PUBLIC_INNERTUBE_KEY: &str = "AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8"; // audit:allow-public-key (public InnerTube web key)
const MYMEMORY_URL: &str = "https://api.mymemory.translated.net/get";

fn encode(input: &str) -> String {
    utf8_percent_encode(input, NON_ALPHANUMERIC).to_string()
}

/// Parses LRC text into synced lines, supporting multiple timestamps per line and `[mm:ss.xx]`.
pub fn parse_lrc(text: &str) -> Vec<LyricsLine> {
    let mut lines = Vec::new();
    for raw in text.lines() {
        let mut rest = raw.trim();
        let mut stamps = Vec::new();
        while rest.starts_with('[') {
            let Some(end) = rest.find(']') else { break };
            let tag = &rest[1..end];
            if let Some(ms) = parse_lrc_time(tag) {
                stamps.push(ms);
            }
            rest = rest[end + 1..].trim_start();
        }
        let content = rest.trim();
        if content.is_empty() {
            continue;
        }
        for ms in stamps {
            lines.push(LyricsLine {
                timestamp_ms: ms,
                text: content.to_string(),
            });
        }
    }
    lines.sort_by_key(|l| l.timestamp_ms);
    lines
}

/// Parses `mm:ss`, `mm:ss.xx`, `hh:mm:ss.xx` to milliseconds.
pub fn parse_lrc_time(tag: &str) -> Option<u64> {
    let tag = tag.trim();
    let parts: Vec<&str> = tag.split(':').collect();
    if parts.len() < 2 || parts.len() > 3 {
        return None;
    }
    let (h, m, s) = if parts.len() == 3 {
        (
            parts[0].parse::<u64>().ok()?,
            parts[1].parse::<u64>().ok()?,
            parts[2],
        )
    } else {
        (0, parts[0].parse::<u64>().ok()?, parts[1])
    };
    let (sec_str, frac_str) = match s.split_once('.') {
        Some((a, b)) => (a, b),
        None => match s.split_once(':') {
            Some((a, b)) => (a, b),
            None => (s, ""),
        },
    };
    let secs = sec_str.parse::<u64>().ok()?;
    let frac = if frac_str.is_empty() {
        0
    } else {
        let digits: String = frac_str.chars().take(3).collect();
        let value = digits.parse::<u64>().ok()?;
        match digits.len() {
            1 => value * 100,
            2 => value * 10,
            _ => value,
        }
    };
    Some(((h * 3600 + m * 60 + secs) * 1000) + frac)
}

/// Plain text from LRC (drops metadata tags and timestamps).
pub fn lrc_to_plain(text: &str) -> String {
    parse_lrc(text)
        .into_iter()
        .map(|l| l.text)
        .collect::<Vec<_>>()
        .join("\n")
}

/// Extracts lyrics from a YouTube Music InnerTube `next` response (description shelf).
pub fn parse_ytm_lyrics(value: &Value) -> Option<String> {
    fn walk(v: &Value) -> Option<String> {
        if let Some(obj) = v.as_object() {
            if let Some(shelf) = obj.get("musicDescriptionShelfRenderer") {
                if let Some(desc) = shelf.get("description") {
                    if let Some(runs) = desc.get("runs").and_then(Value::as_array) {
                        let text = runs
                            .iter()
                            .filter_map(|r| r.get("text").and_then(Value::as_str))
                            .collect::<Vec<_>>()
                            .join("");
                        if !text.trim().is_empty() {
                            return Some(text);
                        }
                    }
                    if let Some(simple) = desc.get("simpleText").and_then(Value::as_str) {
                        if !simple.trim().is_empty() {
                            return Some(simple.to_string());
                        }
                    }
                }
            }
            if let Some(shelf) = obj.get("musicShelfRenderer") {
                if let Some(contents) = shelf.get("contents").and_then(Value::as_array) {
                    for item in contents {
                        if let Some(text) = item
                            .pointer("/musicResponsiveListItemRenderer/flexColumns/0/musicResponsiveListItemRenderer/flexColumns/0/musicResponsiveListItemRenderer/flexColumns")
                            .and_then(Value::as_array)
                        {
                            let lines: Vec<String> = text
                                .iter()
                                .filter_map(|c| {
                                    c.pointer("/musicResponsiveListItemFlexColumnRenderer/text/runs/0/text")
                                        .and_then(Value::as_str)
                                        .map(ToOwned::to_owned)
                                })
                                .collect();
                            if !lines.is_empty() {
                                return Some(lines.join("\n"));
                            }
                        }
                    }
                }
            }
            for child in obj.values() {
                if let Some(text) = walk(child) {
                    return Some(text);
                }
            }
        } else if let Some(arr) = v.as_array() {
            for child in arr {
                if let Some(text) = walk(child) {
                    return Some(text);
                }
            }
        }
        None
    }
    walk(value)
        .map(|text| text.trim().to_string())
        .filter(|s| !s.is_empty())
}

/// LRCLIB provider (`/api/get` then `/api/search` fallback).
#[derive(Debug, Clone)]
pub struct LrclibProvider {
    network: NetworkClient,
    base_url: String,
}

impl LrclibProvider {
    pub fn new(network: NetworkClient, base_url: impl Into<String>) -> Self {
        Self {
            network,
            base_url: base_url.into().trim_end_matches('/').to_string(),
        }
    }

    async fn get_exact(
        &self,
        track: &CanonicalTrack,
    ) -> Result<Option<LyricsPayload>, SourceError> {
        let artist = track.artists.first().cloned().unwrap_or_default();
        let album = track.album.clone().unwrap_or_default();
        let duration_s = track.duration_ms / 1000;
        let url = format!(
            "{}/api/get?artist_name={}&track_name={}&album_name={}&duration={}",
            self.base_url,
            encode(&artist),
            encode(&track.title),
            encode(&album),
            duration_s
        );
        match self.network.get_json(&url).await {
            Ok(value) => Ok(parse_lrclib_record(&value).map(|mut p| {
                p.provider = "lrclib".into();
                p
            })),
            Err(NetworkError::HttpStatus(404, _)) => Ok(None),
            Err(err) => Err(SourceError::Network(err.to_string())),
        }
    }

    async fn search_fallback(
        &self,
        track: &CanonicalTrack,
    ) -> Result<Option<LyricsPayload>, SourceError> {
        let query = format!(
            "{} {}",
            track.artists.first().cloned().unwrap_or_default(),
            track.title
        );
        let url = format!("{}/api/search?q={}", self.base_url, encode(query.trim()));
        let value = self
            .network
            .get_json(&url)
            .await
            .map_err(|e| SourceError::Network(e.to_string()))?;
        let Some(items) = value.as_array() else {
            return Ok(None);
        };
        let mut candidates: Vec<&Value> = items.iter().collect();
        candidates.sort_by_key(|item| {
            let dur = item.get("duration").and_then(Value::as_u64).unwrap_or(0) * 1000;
            let has_synced = item
                .get("syncedLyrics")
                .and_then(Value::as_str)
                .is_some_and(|s| !s.is_empty());
            (
                if has_synced { 0 } else { 1 },
                track.duration_ms.abs_diff(dur),
            )
        });
        Ok(candidates
            .first()
            .and_then(|v| parse_lrclib_record(v))
            .map(|mut p| {
                p.provider = "lrclib".into();
                p
            }))
    }
}

#[async_trait]
impl LyricsProvider for LrclibProvider {
    fn provider_id(&self) -> &str {
        "lrclib"
    }

    async fn fetch_lyrics(
        &self,
        track: &CanonicalTrack,
    ) -> Result<Option<LyricsPayload>, SourceError> {
        if let Some(found) = self.get_exact(track).await? {
            return Ok(Some(found));
        }
        self.search_fallback(track).await
    }
}

/// Parses one LRCLIB record (`syncedLyrics` / `plainLyrics`).
pub fn parse_lrclib_record(value: &Value) -> Option<LyricsPayload> {
    let synced_raw = value
        .get("syncedLyrics")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let plain = value
        .get("plainLyrics")
        .and_then(Value::as_str)
        .filter(|s| !s.trim().is_empty())
        .map(ToOwned::to_owned);
    let synced = parse_lrc(synced_raw);
    let language = value
        .get("language")
        .and_then(Value::as_str)
        .map(ToOwned::to_owned);
    if synced.is_empty() && plain.is_none() {
        return None;
    }
    Some(LyricsPayload {
        provider: "lrclib".into(),
        plain: plain.or_else(|| {
            if synced.is_empty() {
                None
            } else {
                Some(lrc_to_plain(synced_raw))
            }
        }),
        synced,
        language,
    })
}

/// NetEase Cloud Music provider (public web API, no account).
#[derive(Debug, Clone)]
pub struct NetEaseProvider {
    network: NetworkClient,
    search_base: String,
    api_base: String,
}

impl NetEaseProvider {
    pub fn new(network: NetworkClient) -> Self {
        Self {
            network,
            search_base: "https://music.163.com".into(),
            api_base: "https://music.163.com".into(),
        }
    }

    fn headers() -> HashMap<String, String> {
        let mut h = HashMap::new();
        h.insert("Referer".into(), "https://music.163.com/".into());
        h.insert(
            "User-Agent".into(),
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/131 Safari/537.36"
                .into(),
        );
        h
    }
}

#[async_trait]
impl LyricsProvider for NetEaseProvider {
    fn provider_id(&self) -> &str {
        "netease"
    }

    async fn fetch_lyrics(
        &self,
        track: &CanonicalTrack,
    ) -> Result<Option<LyricsPayload>, SourceError> {
        let query = format!(
            "{} {}",
            track.artists.first().cloned().unwrap_or_default(),
            track.title
        );
        let search_url = format!(
            "{}/api/search/get?s={}&type=1&limit=5&offset=0",
            self.search_base,
            encode(query.trim())
        );
        let search = self
            .network
            .get_text(&search_url, &Self::headers())
            .await
            .map_err(|e| SourceError::Network(e.to_string()))?;
        let search_json: Value = serde_json::from_str(&search)
            .map_err(|e| SourceError::Parse(format!("netease search JSON: {e}")))?;
        let Some(song_id) = parse_netease_search_song_id(&search_json, &track.title) else {
            return Ok(None);
        };
        let lyric_url = format!(
            "{}/api/song/lyric?id={song_id}&lv=1&kv=1&tv=-1",
            self.api_base
        );
        let lyric_raw = self
            .network
            .get_text(&lyric_url, &Self::headers())
            .await
            .map_err(|e| SourceError::Network(e.to_string()))?;
        let lyric_json: Value = serde_json::from_str(&lyric_raw)
            .map_err(|e| SourceError::Parse(format!("netease lyric JSON: {e}")))?;
        Ok(parse_netease_lyrics(&lyric_json))
    }
}

/// Extracts the best matching song id from NetEase search JSON.
pub fn parse_netease_search_song_id(value: &Value, title: &str) -> Option<u64> {
    let songs = value.pointer("/result/songs").and_then(Value::as_array)?;
    let normalized = title.to_lowercase();
    let mut best: Option<(u8, u64)> = None;
    for song in songs {
        let id = song.get("id").and_then(Value::as_u64)?;
        let name = song
            .get("name")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_lowercase();
        let score = if name == normalized {
            3
        } else if name.contains(&normalized) || normalized.contains(&name) {
            2
        } else {
            1
        };
        if best.is_none_or(|(b, _)| score > b) {
            best = Some((score, id));
        }
    }
    best.map(|(_, id)| id)
}

/// Parses NetEase lyric JSON (`lrc.lyric`, optional `tlyric.lyric` as translation).
pub fn parse_netease_lyrics(value: &Value) -> Option<LyricsPayload> {
    let lrc = value
        .pointer("/lrc/lyric")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let synced = parse_lrc(lrc);
    if synced.is_empty() {
        return None;
    }
    let has_cjk = synced.iter().any(|line| {
        line.text
            .chars()
            .any(|c| ('\u{4e00}'..='\u{9fff}').contains(&c))
    });
    Some(LyricsPayload {
        provider: "netease".into(),
        plain: Some(lrc_to_plain(lrc)),
        synced,
        language: if has_cjk { Some("zh".into()) } else { None },
    })
}

/// YouTube Music InnerTube lyrics provider (uses the track's `youtube` hint).
#[derive(Debug, Clone)]
pub struct YtmLyricsProvider {
    network: NetworkClient,
    base_url: String,
}

impl YtmLyricsProvider {
    pub fn new(network: NetworkClient, base_url: impl Into<String>) -> Self {
        Self {
            network,
            base_url: base_url.into().trim_end_matches('/').to_string(),
        }
    }
}

#[async_trait]
impl LyricsProvider for YtmLyricsProvider {
    fn provider_id(&self) -> &str {
        "ytm"
    }

    async fn fetch_lyrics(
        &self,
        track: &CanonicalTrack,
    ) -> Result<Option<LyricsPayload>, SourceError> {
        let Some(video_id) = track.source_hints.get("youtube") else {
            return Ok(None);
        };
        let url = format!(
            "{}/youtubei/v1/next?key={PUBLIC_INNERTUBE_KEY}&prettyPrint=false",
            self.base_url
        );
        let body = json!({
            "context": {"client": {"clientName": "WEB_REMIX", "clientVersion": "1.20241201.01.00", "hl": "en", "gl": "US"}},
            "videoId": video_id
        });
        let value = self
            .network
            .post_json(&url, &body)
            .await
            .map_err(|e| SourceError::Network(e.to_string()))?;
        let Some(plain) = parse_ytm_lyrics(&value) else {
            return Ok(None);
        };
        Ok(Some(LyricsPayload {
            provider: "ytm".into(),
            plain: Some(plain),
            synced: Vec::new(),
            language: None,
        }))
    }
}

/// Ordered cascade of lyrics providers.
pub struct LyricsCascade {
    providers: Vec<Box<dyn LyricsProvider>>,
    translator: Option<Translator>,
}

impl LyricsCascade {
    pub fn new(providers: Vec<Box<dyn LyricsProvider>>) -> Self {
        Self {
            providers,
            translator: None,
        }
    }

    pub fn with_translator(mut self, translator: Translator) -> Self {
        self.translator = Some(translator);
        self
    }

    pub fn from_config(client: NetworkClient, config: &EndpointsConfig) -> Self {
        let base = |name: &str, fallback: &str| {
            config
                .meta
                .get(name)
                .map(|g| g.base_url.clone())
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| fallback.to_string())
        };
        let translate_base = config
            .meta
            .get("translate")
            .map(|g| g.base_url.clone())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| MYMEMORY_URL.to_string());
        Self::new(vec![
            Box::new(LrclibProvider::new(
                client.clone(),
                base("lrclib", "https://lrclib.net"),
            )),
            Box::new(NetEaseProvider::new(client.clone())),
            Box::new(YtmLyricsProvider::new(
                client.clone(),
                base("ytm", "https://music.youtube.com"),
            )),
        ])
        .with_translator(Translator::new(client, translate_base))
    }

    /// Tries each provider in order and optionally translates the winning text.
    pub async fn fetch(&self, track: &CanonicalTrack, translate_to: Option<&str>) -> LyricsBundle {
        let mut attempts = Vec::new();
        let mut found: Option<LyricsPayload> = None;
        for provider in &self.providers {
            let name = provider.provider_id().to_string();
            match provider.fetch_lyrics(track).await {
                Ok(Some(payload)) => {
                    attempts.push(format!("{name}: ok"));
                    found = Some(payload);
                    break;
                }
                Ok(None) => attempts.push(format!("{name}: not found")),
                Err(err) => attempts.push(format!("{name}: {err}")),
            }
        }
        let mut translation = None;
        if let (Some(payload), Some(lang), Some(translator)) =
            (&found, translate_to, &self.translator)
        {
            let source_lang = payload.language.as_deref().unwrap_or("en");
            match translator
                .translate_payload(payload, source_lang, lang)
                .await
            {
                Ok(translated) => {
                    attempts.push(format!("translate({source_lang}->{lang}): ok"));
                    translation = Some(translated);
                }
                Err(err) => attempts.push(format!("translate: {err}")),
            }
        }
        LyricsBundle {
            lyrics: found,
            translation,
            attempts,
        }
    }
}

/// Translates lyrics via MyMemory-compatible HTTP endpoint (`?q=...&langpair=src|dst`).
#[derive(Debug, Clone)]
pub struct Translator {
    network: NetworkClient,
    endpoint: String,
}

impl Translator {
    pub fn new(network: NetworkClient, endpoint: impl Into<String>) -> Self {
        Self {
            network,
            endpoint: endpoint.into(),
        }
    }

    pub async fn translate_text(
        &self,
        text: &str,
        source_lang: &str,
        target_lang: &str,
    ) -> Result<String, String> {
        let url = format!(
            "{}?q={}&langpair={}|{}",
            self.endpoint,
            encode(text),
            encode(source_lang),
            encode(target_lang)
        );
        let value = self
            .network
            .get_json(&url)
            .await
            .map_err(|e| e.to_string())?;
        let status = value
            .pointer("/responseStatus")
            .and_then(|v| {
                v.as_u64()
                    .or_else(|| v.as_str().and_then(|s| s.parse().ok()))
            })
            .unwrap_or(200);
        if status != 200 {
            return Err(format!("translate endpoint status {status}"));
        }
        value
            .pointer("/responseData/translatedText")
            .and_then(Value::as_str)
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .ok_or_else(|| "translate response has no translatedText".into())
    }

    pub async fn translate_payload(
        &self,
        payload: &LyricsPayload,
        source_lang: &str,
        target_lang: &str,
    ) -> Result<LyricsPayload, String> {
        if !payload.synced.is_empty() {
            let mut translated_lines = Vec::with_capacity(payload.synced.len());
            // Translate in chunks joined by newlines to limit request count; if the provider
            // collapses lines, fall back to one-by-one translation.
            let mut index = 0;
            while index < payload.synced.len() {
                let mut chunk = String::new();
                let start = index;
                while index < payload.synced.len() {
                    let line = &payload.synced[index].text;
                    if !chunk.is_empty() && chunk.len() + line.len() + 1 > 400 {
                        break;
                    }
                    if !chunk.is_empty() {
                        chunk.push('\n');
                    }
                    chunk.push_str(line);
                    index += 1;
                }
                let translated = self
                    .translate_text(&chunk, source_lang, target_lang)
                    .await?;
                let parts: Vec<&str> = translated.lines().collect();
                if parts.len() == index - start {
                    for (offset, text) in parts.into_iter().enumerate() {
                        translated_lines.push(LyricsLine {
                            timestamp_ms: payload.synced[start + offset].timestamp_ms,
                            text: text.trim().to_string(),
                        });
                    }
                } else {
                    for item in &payload.synced[start..index] {
                        let single = self
                            .translate_text(&item.text, source_lang, target_lang)
                            .await?;
                        translated_lines.push(LyricsLine {
                            timestamp_ms: item.timestamp_ms,
                            text: single,
                        });
                    }
                }
            }
            return Ok(LyricsPayload {
                provider: format!("translate:{target_lang}"),
                plain: Some(
                    translated_lines
                        .iter()
                        .map(|l| l.text.as_str())
                        .collect::<Vec<_>>()
                        .join("\n"),
                ),
                synced: translated_lines,
                language: Some(target_lang.to_string()),
            });
        }
        let plain = payload
            .plain
            .clone()
            .ok_or_else(|| "lyrics payload has neither synced nor plain text".to_string())?;
        let translated = self
            .translate_text(&plain, source_lang, target_lang)
            .await?;
        Ok(LyricsPayload {
            provider: format!("translate:{target_lang}"),
            plain: Some(translated),
            synced: Vec::new(),
            language: Some(target_lang.to_string()),
        })
    }
}

/// LRCLIB full-text search as a `MusicSource` for Lyrics Search in the unified search bar.
#[derive(Debug, Clone)]
pub struct LrclibSearchSource {
    network: NetworkClient,
    base_url: String,
}

impl LrclibSearchSource {
    pub fn new(network: NetworkClient, base_url: impl Into<String>) -> Self {
        Self {
            network,
            base_url: base_url.into().trim_end_matches('/').to_string(),
        }
    }
}

#[async_trait]
impl MusicSource for LrclibSearchSource {
    fn source_id(&self) -> &str {
        "lrclib_search"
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
            filter.limit.min(50)
        };
        let url = format!("{}/api/search?q={}", self.base_url, encode(query.trim()));
        let value = self
            .network
            .get_json(&url)
            .await
            .map_err(|e| SourceError::Network(e.to_string()))?;
        Ok(parse_lrclib_search_tracks(&value, limit as usize))
    }

    async fn resolve_stream(
        &self,
        _track: &CanonicalTrack,
        _quality: &core_models::QualityProfile,
    ) -> Result<core_models::AudioStreamResult, SourceError> {
        Err(SourceError::Unsupported(
            "LRCLIB search source only provides metadata".into(),
        ))
    }
}

/// Converts LRCLIB `/api/search` results into canonical tracks (metadata only, no stream).
pub fn parse_lrclib_search_tracks(value: &Value, limit: usize) -> Vec<CanonicalTrack> {
    let Some(items) = value.as_array() else {
        return Vec::new();
    };
    let mut out = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for item in items {
        let Some(title) = item.get("trackName").and_then(Value::as_str) else {
            continue;
        };
        let artist = item
            .get("artistName")
            .and_then(Value::as_str)
            .unwrap_or("Unknown artist");
        let key = format!("{}-{}", title.to_lowercase(), artist.to_lowercase());
        if !seen.insert(key) {
            continue;
        }
        let mut track = CanonicalTrack::new(title, vec![artist.to_string()]);
        track.album = item
            .get("albumName")
            .and_then(Value::as_str)
            .map(ToOwned::to_owned);
        track.duration_ms = item
            .get("duration")
            .and_then(Value::as_u64)
            .map(|s| s * 1000)
            .unwrap_or(0);
        if let Some(id) = item.get("id").and_then(Value::as_u64) {
            track.source_hints.insert("lrclib".into(), id.to_string());
        }
        out.push(track);
        if out.len() >= limit {
            break;
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn parses_lrc_with_multiple_timestamps_and_fractions() {
        let lrc = "[ar:Daft Punk]\n[00:01.23][00:10.5]Hello\n[01:02.345]World\n[00:00.00]\n";
        let lines = parse_lrc(lrc);
        assert_eq!(lines.len(), 3);
        assert_eq!(lines[0].timestamp_ms, 1_230);
        assert_eq!(lines[1].timestamp_ms, 10_500);
        assert_eq!(lines[2].timestamp_ms, 62_345);
        assert_eq!(lines[2].text, "World");
        assert_eq!(parse_lrc_time("01:02.5"), Some(62_500));
        assert!(parse_lrc_time("bad").is_none());
    }

    #[test]
    fn parses_lrclib_record_with_synced_and_plain() {
        let value = json!({
            "id": 1,
            "trackName": "One More Time",
            "artistName": "Daft Punk",
            "duration": 320.0,
            "syncedLyrics": "[00:01.00]One more time\n[00:05.00]We're gonna celebrate",
            "plainLyrics": "One more time\nWe're gonna celebrate"
        });
        let payload = parse_lrclib_record(&value).unwrap();
        assert_eq!(payload.provider, "lrclib");
        assert_eq!(payload.synced.len(), 2);
        assert!(payload.plain.as_ref().unwrap().contains("celebrate"));
        assert!(parse_lrclib_record(&json!({})).is_none());
    }

    #[test]
    fn parses_netease_search_and_lyrics() {
        let search = json!({
            "result": {"songs": [
                {"id": 1, "name": "Other"},
                {"id": 2, "name": "Around the World"}
            ]}
        });
        assert_eq!(
            parse_netease_search_song_id(&search, "Around The World"),
            Some(2)
        );
        let lyric =
            json!({"lrc": {"lyric": "[00:01.00]Around the world\n[00:03.50]Around the world"}});
        let payload = parse_netease_lyrics(&lyric).unwrap();
        assert_eq!(payload.provider, "netease");
        assert_eq!(payload.synced.len(), 2);
        assert!(parse_netease_lyrics(&json!({"lrc": {"lyric": ""}})).is_none());
    }

    #[test]
    fn parses_ytm_description_shelf_lyrics() {
        let value = json!({
            "contents": {
                "singleColumnBrowseResultsRenderer": {
                    "tabs": [{"tabRenderer": {"content": {"sectionListRenderer": {"contents": [
                        {"musicDescriptionShelfRenderer": {"description": {"runs": [{"text": "Line one\n"}, {"text": "Line two"}]}}}
                    ]}}}}]
                }
            }
        });
        assert_eq!(
            parse_ytm_lyrics(&value).as_deref(),
            Some("Line one\nLine two")
        );
        assert!(parse_ytm_lyrics(&json!({})).is_none());
    }

    #[test]
    fn parses_lrclib_search_tracks_and_dedups() {
        let value = json!([
            {"id": 1, "trackName": "Song", "artistName": "Artist", "albumName": "Album", "duration": 200},
            {"id": 2, "trackName": "Song", "artistName": "Artist", "albumName": "Album", "duration": 200},
            {"id": 3, "trackName": "Other", "artistName": "Artist", "duration": 180}
        ]);
        let tracks = parse_lrclib_search_tracks(&value, 10);
        assert_eq!(tracks.len(), 2);
        assert_eq!(tracks[0].source_hints["lrclib"], "1");
        assert_eq!(tracks[0].dedup_key(), "artist::song");
        assert_eq!(tracks[1].dedup_key(), "artist::other");
    }
}
