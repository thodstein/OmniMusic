//! JioSaavn keyless catalog + full-track AAC source.
//!
//! Provenance: protocol shape and media-URL decryption recipe (DES-ECB with key `38346591`,
//! PKCS7 padding, base64) follow the public JioSaavn web `api.php` v4 wire format
//! (`search.getResults`, `song.getDetails`, CDN `_96/_160/_320.mp4` suffixes). Live response
//! shapes were captured on 2027-01-01 from the public endpoint and sanitized into
//! `tests/fixtures/jiosaavn/`. No JioSaavn implementation exists in `donors/` (BloomeeTunes
//! commit `f341a03` only mentions JioSaavn in plugin type labels), so this module is an
//! original Rust implementation using `network::NetworkClient` only.
//!
//! The decrypted media URL is a transient runtime value and is never written into
//! `CanonicalTrack`; only the JioSaavn track id is stored in `source_hints`.

use std::collections::HashMap;

use async_trait::async_trait;
use core_models::{AudioCodec, AudioStreamResult, CanonicalTrack, QualityProfile, SearchFilter};
use des::cipher::generic_array::GenericArray;
use des::cipher::{BlockDecrypt, KeyInit};
use des::Des;
use network::NetworkClient;
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};
use plugin_traits::{MusicSource, SourceError};
use serde_json::Value;

const DEFAULT_BASE_URL: &str = "https://www.jiosaavn.com";
const DES_KEY: &[u8; 8] = b"38346591";
const BROWSER_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

/// Parsed `song.getDetails` media metadata.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JioSaavnMedia {
    pub encrypted_media_url: String,
    pub kbps_320: bool,
}

#[derive(Debug, Clone)]
pub struct JioSaavnSource {
    network: NetworkClient,
    base_url: String,
}

impl JioSaavnSource {
    pub fn new(network: NetworkClient) -> Self {
        Self::with_base(network, DEFAULT_BASE_URL)
    }

    pub fn with_base(network: NetworkClient, base_url: impl Into<String>) -> Self {
        let base = base_url.into().trim().trim_end_matches('/').to_string();
        Self {
            network,
            base_url: if base.is_empty() {
                DEFAULT_BASE_URL.to_string()
            } else {
                base
            },
        }
    }

    fn api_headers() -> HashMap<String, String> {
        let mut headers = HashMap::new();
        headers.insert("Accept".into(), "application/json".into());
        headers.insert("User-Agent".into(), BROWSER_UA.into());
        headers.insert("Referer".into(), "https://www.jiosaavn.com/".into());
        headers
    }
}

#[async_trait]
impl MusicSource for JioSaavnSource {
    fn source_id(&self) -> &str {
        "jiosaavn"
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
        let limit = if filter.limit == 0 {
            20
        } else {
            filter.limit.clamp(1, 100)
        };
        let url = format!(
            "{}/api.php?__call=search.getResults&q={}&_format=json&_marker=0&api_version=4&ctx=web6dot0&n={limit}",
            self.base_url,
            encode_component(trimmed)
        );
        let value = self
            .network
            .get_json_with_headers(&url, &Self::api_headers())
            .await
            .map_err(|err| SourceError::Network(format!("JioSaavn: {err}")))?;
        let mut tracks = parse_jiosaavn_search(&value);
        tracks.truncate(limit as usize);
        Ok(tracks)
    }

    async fn resolve_stream(
        &self,
        track: &CanonicalTrack,
        quality: &QualityProfile,
    ) -> Result<AudioStreamResult, SourceError> {
        let id = track
            .source_hints
            .get("jiosaavn")
            .map(String::as_str)
            .map(str::trim)
            .filter(|id| !id.is_empty())
            .ok_or_else(|| SourceError::Unsupported("JioSaavn: трек без jiosaavn-id".into()))?;

        let url = format!(
            "{}/api.php?__call=song.getDetails&cc=in&_marker=0&api_version=4&_format=json&_handlers=false&pids={}",
            self.base_url,
            encode_component(id)
        );
        let value = self
            .network
            .get_json_with_headers(&url, &Self::api_headers())
            .await
            .map_err(|err| SourceError::Network(format!("JioSaavn: {err}")))?;
        let media = parse_jiosaavn_details(&value, id)?;

        let bitrate_kbps = select_jiosaavn_quality(media.kbps_320, quality.max_bitrate_kbps)?;
        let mut stream_url =
            decrypt_jiosaavn_media_url(&media.encrypted_media_url, bitrate_kbps == 320)?;
        if bitrate_kbps == 96 {
            stream_url = replace_quality_suffix(&stream_url, "_96.mp4");
        }

        let mut headers = HashMap::new();
        headers.insert("User-Agent".into(), BROWSER_UA.into());
        headers.insert("Referer".into(), "https://www.jiosaavn.com/".into());

        Ok(AudioStreamResult {
            url_or_path: stream_url,
            codec: AudioCodec::Aac,
            container: "mp4".into(),
            bitrate_kbps,
            sample_rate_hz: 44_100,
            bit_depth: None,
            replay_gain_db: None,
            source_id: "jiosaavn".into(),
            is_lossless: false,
            sponsorblock_skip_ranges: Vec::new(),
            headers,
            expires_at_ms: None,
        })
    }
}

fn encode_component(value: &str) -> String {
    utf8_percent_encode(value, NON_ALPHANUMERIC).to_string()
}

/// Picks the highest JioSaavn quality that does not exceed the hard bitrate cap.
/// A track without the 320 kbps flag never requests `_320.mp4`; caps below the lowest
/// available tier (96 kbps) are rejected instead of silently exceeding the cap.
fn select_jiosaavn_quality(
    available_320: bool,
    max_bitrate_kbps: Option<u32>,
) -> Result<u32, SourceError> {
    let available: &[u32] = if available_320 {
        &[320, 160, 96]
    } else {
        &[160, 96]
    };
    match max_bitrate_kbps {
        None => Ok(if available_320 { 320 } else { 160 }),
        Some(cap) => available
            .iter()
            .copied()
            .find(|quality| *quality <= cap)
            .ok_or_else(|| {
                SourceError::Unsupported(format!(
                    "JioSaavn: минимальный доступный битрейт 96 kbps выше лимита {cap} kbps"
                ))
            }),
    }
}

fn parse_u64(value: &Value) -> Option<u64> {
    match value {
        Value::Number(number) => number
            .as_u64()
            .or_else(|| number.as_i64().and_then(|n| u64::try_from(n).ok())),
        Value::String(text) => text.trim().parse::<u64>().ok(),
        _ => None,
    }
}

fn non_empty_str<'a>(value: &'a Value, key: &str) -> Option<&'a str> {
    value
        .get(key)
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|text| !text.is_empty())
}

fn decode_artists(item: &Value, more: Option<&Value>) -> Vec<String> {
    let mut artists = Vec::new();
    if let Some(more) = more {
        if let Some(artist_map) = more.get("artistMap") {
            for key in ["primary_artists", "featured_artists"] {
                let Some(list) = artist_map.get(key).and_then(Value::as_array) else {
                    continue;
                };
                let names: Vec<String> = list
                    .iter()
                    .filter_map(|artist| artist.get("name").and_then(Value::as_str))
                    .map(|name| html_decode(name).trim().to_string())
                    .filter(|name| !name.is_empty())
                    .collect();
                if !names.is_empty() {
                    artists = names;
                    break;
                }
            }
        }
        if artists.is_empty() {
            if let Some(subtitle) = more.get("subtitle").and_then(Value::as_str) {
                artists = split_subtitle_artists(subtitle);
            }
        }
    }
    if artists.is_empty() {
        if let Some(subtitle) = item.get("subtitle").and_then(Value::as_str) {
            artists = split_subtitle_artists(subtitle);
        }
    }
    if artists.is_empty() {
        artists.push("Unknown artist".into());
    }
    artists
}

fn split_subtitle_artists(subtitle: &str) -> Vec<String> {
    html_decode(subtitle)
        .split(',')
        .map(|part| part.trim().to_string())
        .filter(|part| !part.is_empty())
        .collect()
}

fn upgrade_cover_url(image: &str) -> String {
    image.trim().replace("-150x150", "-500x500")
}

fn is_explicit_content(value: &Value) -> bool {
    match value {
        Value::String(text) => text.trim() == "1",
        Value::Number(number) => number.as_u64() == Some(1),
        Value::Bool(flag) => *flag,
        _ => false,
    }
}

fn is_320kbps(value: Option<&Value>) -> bool {
    match value {
        Some(Value::String(text)) => text.trim().eq_ignore_ascii_case("true"),
        Some(Value::Bool(flag)) => *flag,
        Some(Value::Number(number)) => number.as_u64() == Some(1),
        _ => false,
    }
}

/// Parses a JioSaavn `search.getResults` payload into canonical tracks.
pub fn parse_jiosaavn_search(value: &Value) -> Vec<CanonicalTrack> {
    let items = value
        .as_array()
        .or_else(|| value.get("results").and_then(Value::as_array));
    let Some(items) = items else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for item in items {
        if item.get("type").and_then(Value::as_str) != Some("song") {
            continue;
        }
        let Some(id) = item.get("id").and_then(|v| {
            v.as_str()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(ToOwned::to_owned)
                .or_else(|| {
                    v.as_u64()
                        .or_else(|| v.as_i64().and_then(|n| u64::try_from(n).ok()))
                        .map(|n| n.to_string())
                })
        }) else {
            continue;
        };
        let Some(title) = non_empty_str(item, "title") else {
            continue;
        };
        let title = html_decode(title).trim().to_string();
        if title.is_empty() {
            continue;
        }
        let more = item.get("more_info");
        let artists = decode_artists(item, more);
        let mut track = CanonicalTrack::new(title, artists);
        track.album = more
            .and_then(|m| m.get("album"))
            .or_else(|| item.get("album"))
            .and_then(Value::as_str)
            .map(html_decode)
            .map(|album| album.trim().to_string())
            .filter(|album| !album.is_empty());
        track.duration_ms = more
            .and_then(|m| m.get("duration"))
            .and_then(parse_u64)
            .or_else(|| item.get("duration").and_then(parse_u64))
            .map(|seconds| seconds.saturating_mul(1000))
            .unwrap_or(0);
        track.cover_url = item
            .get("image")
            .and_then(Value::as_str)
            .map(upgrade_cover_url)
            .filter(|url| !url.is_empty());
        track.is_explicit = item
            .get("explicit_content")
            .is_some_and(is_explicit_content);
        track.year = item
            .get("year")
            .and_then(parse_u64)
            .and_then(|year| u16::try_from(year).ok());
        track.isrc = more
            .and_then(|m| m.get("isrc"))
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|isrc| !isrc.is_empty())
            .map(ToOwned::to_owned);
        track.source_hints.insert("jiosaavn".into(), id);
        out.push(track);
    }
    out
}

/// Extracts media metadata from a `song.getDetails` payload. Accepts either a map keyed by the
/// track id or any object whose first value holds the song object.
pub fn parse_jiosaavn_details(value: &Value, track_id: &str) -> Result<JioSaavnMedia, SourceError> {
    let entry = if let Some(entry) = value.get(track_id).filter(|entry| entry.is_object()) {
        entry
    } else if value.is_object() && value.get("more_info").is_some() {
        value
    } else if let Some(map) = value.as_object() {
        if map.len() == 1 {
            match map.values().next() {
                Some(entry) if entry.is_object() => entry,
                _ => {
                    return Err(SourceError::Parse(
                        "JioSaavn: пустой ответ song.getDetails".into(),
                    ))
                }
            }
        } else {
            return Err(SourceError::Parse(
                "JioSaavn: пустой ответ song.getDetails".into(),
            ));
        }
    } else {
        return Err(SourceError::Parse(
            "JioSaavn: пустой ответ song.getDetails".into(),
        ));
    };
    let more = entry.get("more_info").unwrap_or(entry);
    let encrypted_media_url = more
        .get("encrypted_media_url")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|url| !url.is_empty())
        .ok_or_else(|| SourceError::Parse("JioSaavn: в ответе нет encrypted_media_url".into()))?;
    let kbps_320 = is_320kbps(more.get("320kbps"));
    Ok(JioSaavnMedia {
        encrypted_media_url: encrypted_media_url.to_string(),
        kbps_320,
    })
}

/// Decrypts a JioSaavn `encrypted_media_url` (base64 + DES-ECB/PKCS7, key `38346591`) and rewrites
/// the trailing quality suffix to `_320.mp4` or `_160.mp4`.
pub fn decrypt_jiosaavn_media_url(encrypted: &str, kbps_320: bool) -> Result<String, SourceError> {
    let trimmed = encrypted.trim();
    if trimmed.is_empty() {
        return Err(SourceError::Parse(
            "JioSaavn: пустой encrypted_media_url".into(),
        ));
    }
    let ciphertext = base64_decode(trimmed)?;
    if ciphertext.is_empty() || ciphertext.len() % 8 != 0 {
        return Err(SourceError::Parse(
            "JioSaavn: некорректная длина зашифрованного URL".into(),
        ));
    }
    let cipher = Des::new_from_slice(DES_KEY)
        .map_err(|_| SourceError::Parse("JioSaavn: ошибка инициализации DES".into()))?;
    let mut plain = Vec::with_capacity(ciphertext.len());
    let (chunks, _remainder) = ciphertext.as_chunks::<8>();
    for chunk in chunks {
        let mut block = GenericArray::clone_from_slice(chunk);
        cipher.decrypt_block(&mut block);
        plain.extend_from_slice(&block);
    }
    let pad = *plain.last().unwrap_or(&0) as usize;
    if pad == 0
        || pad > 8
        || pad > plain.len()
        || !plain[plain.len() - pad..]
            .iter()
            .all(|byte| *byte as usize == pad)
    {
        return Err(SourceError::Parse(
            "JioSaavn: некорректный padding после расшифровки URL".into(),
        ));
    }
    plain.truncate(plain.len() - pad);
    let decoded = String::from_utf8(plain)
        .map_err(|_| SourceError::Parse("JioSaavn: расшифрованный URL не UTF-8".into()))?;
    let decoded = decoded.trim();
    if decoded.is_empty() {
        return Err(SourceError::Parse(
            "JioSaavn: расшифрованный URL пуст".into(),
        ));
    }
    let target_suffix = if kbps_320 { "_320.mp4" } else { "_160.mp4" };
    Ok(replace_quality_suffix(decoded, target_suffix))
}

fn replace_quality_suffix(url: &str, target_suffix: &str) -> String {
    for suffix in ["_96.mp4", "_160.mp4", "_320.mp4"] {
        if let Some(prefix) = url.strip_suffix(suffix) {
            return format!("{prefix}{target_suffix}");
        }
    }
    url.to_string()
}

fn base64_decode(input: &str) -> Result<Vec<u8>, SourceError> {
    let mut out = Vec::new();
    let mut buffer: u64 = 0;
    let mut bits: u32 = 0;
    let mut saw_padding = false;
    let mut padding_count = 0usize;
    for byte in input.bytes() {
        if byte.is_ascii_whitespace() {
            continue;
        }
        if byte == b'=' {
            saw_padding = true;
            padding_count += 1;
            if padding_count > 2 {
                return Err(SourceError::Parse(
                    "JioSaavn: некорректный base64 (padding)".into(),
                ));
            }
            continue;
        }
        if saw_padding {
            return Err(SourceError::Parse(
                "JioSaavn: некорректный base64 (данные после padding)".into(),
            ));
        }
        let value: u64 = match byte {
            b'A'..=b'Z' => u64::from(byte - b'A'),
            b'a'..=b'z' => u64::from(byte - b'a') + 26,
            b'0'..=b'9' => u64::from(byte - b'0') + 52,
            b'+' | b'-' => 62,
            b'/' | b'_' => 63,
            _ => {
                return Err(SourceError::Parse(
                    "JioSaavn: некорректный base64 (символ)".into(),
                ))
            }
        };
        buffer = (buffer << 6) | value;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push(((buffer >> bits) & 0xFF) as u8);
            if bits == 0 {
                buffer = 0;
            } else {
                buffer &= (1u64 << bits) - 1;
            }
        }
    }
    if bits >= 6 {
        return Err(SourceError::Parse(
            "JioSaavn: некорректный base64 (длина)".into(),
        ));
    }
    Ok(out)
}

/// Decodes common HTML entities found in JioSaavn metadata (numeric and named).
pub fn html_decode(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    while let Some(index) = rest.find('&') {
        out.push_str(&rest[..index]);
        let after = &rest[index..];
        if let Some(semi) = after.find(';') {
            let entity = &after[1..semi];
            if entity.len() <= 12 {
                if let Some(decoded) = decode_entity(entity) {
                    out.push_str(&decoded);
                    rest = &after[semi + 1..];
                    continue;
                }
            }
        }
        out.push('&');
        rest = &after[1..];
    }
    out.push_str(rest);
    out
}

fn decode_entity(entity: &str) -> Option<String> {
    if let Some(numeric) = entity.strip_prefix('#') {
        let code = if let Some(hex) = numeric
            .strip_prefix('x')
            .or_else(|| numeric.strip_prefix('X'))
        {
            u32::from_str_radix(hex, 16).ok()?
        } else {
            numeric.parse::<u32>().ok()?
        };
        if code == 0 {
            return None;
        }
        return char::from_u32(code).map(|ch| ch.to_string());
    }
    let text = match entity {
        "amp" => "&",
        "quot" => "\"",
        "apos" => "'",
        "lt" => "<",
        "gt" => ">",
        "nbsp" => "\u{00A0}",
        "ndash" => "\u{2013}",
        "mdash" => "\u{2014}",
        "lsquo" => "\u{2018}",
        "rsquo" => "\u{2019}",
        "ldquo" => "\u{201C}",
        "rdquo" => "\u{201D}",
        "hellip" => "\u{2026}",
        _ => return None,
    };
    Some(text.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const SEARCH_FIXTURE: &str = include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/tests/fixtures/jiosaavn/search.json"
    ));
    const DETAILS_FIXTURE: &str = include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/tests/fixtures/jiosaavn/details.json"
    ));

    #[test]
    fn search_fixture_parses_real_shape() {
        let value: Value = serde_json::from_str(SEARCH_FIXTURE).unwrap();
        let tracks = parse_jiosaavn_search(&value);
        assert_eq!(tracks.len(), 2);
        let first = &tracks[0];
        assert_eq!(first.title, "Tu Mil Jaaye (From \"KING\")");
        assert_eq!(
            first.artists,
            vec!["Sachin-Jigar", "Ed Sheeran", "Arijit Singh"]
        );
        assert_eq!(first.album.as_deref(), Some("Tu Mil Jaaye (From \"KING\")"));
        assert_eq!(first.duration_ms, 315_000);
        assert_eq!(
            first.cover_url.as_deref(),
            Some(
                "https://c.saavncdn.com/320/Tu-Mil-Jaaye-From-KING-Hindi-2026-20261031131042-500x500.jpg"
            )
        );
        assert_eq!(first.year, Some(2026));
        assert!(!first.is_explicit);
        assert_eq!(
            first.source_hints.get("jiosaavn").map(String::as_str),
            Some("QcfFd62t")
        );
        assert_eq!(tracks[1].title, "Tu Mil Jaaye");
        assert_eq!(tracks[1].album.as_deref(), Some("KING"));
    }

    #[test]
    fn search_parser_handles_top_level_array_and_skips_non_songs() {
        let value = json!([
            {
                "id": "song-1",
                "title": "A &amp; B",
                "type": "song",
                "explicit_content": "1",
                "year": 2020,
                "image": "https://c.saavncdn.com/x-150x150.jpg",
                "more_info": {
                    "album": "Album &quot;One&quot;",
                    "duration": "123",
                    "isrc": "USRC17607839",
                    "artistMap": {
                        "primary_artists": [],
                        "featured_artists": [{"name": "Featured &amp; Co"}]
                    }
                }
            },
            {
                "id": "album-1",
                "title": "Album Entry",
                "type": "album"
            }
        ]);
        let tracks = parse_jiosaavn_search(&value);
        assert_eq!(tracks.len(), 1);
        let track = &tracks[0];
        assert_eq!(track.title, "A & B");
        assert_eq!(track.artists, vec!["Featured & Co"]);
        assert_eq!(track.album.as_deref(), Some("Album \"One\""));
        assert_eq!(track.duration_ms, 123_000);
        assert_eq!(track.isrc.as_deref(), Some("USRC17607839"));
        assert!(track.is_explicit);
        assert_eq!(track.year, Some(2020));
        assert_eq!(track.source_hints["jiosaavn"], "song-1");
    }

    #[test]
    fn search_parser_falls_back_to_subtitle_artists() {
        let value = json!({
            "results": [{
                "id": "s1",
                "title": "Song",
                "type": "song",
                "subtitle": "A, B",
                "more_info": {"duration": "10"}
            }]
        });
        let tracks = parse_jiosaavn_search(&value);
        assert_eq!(tracks[0].artists, vec!["A", "B"]);
    }

    #[test]
    fn details_fixture_and_captured_vector_decrypt() {
        let value: Value = serde_json::from_str(DETAILS_FIXTURE).unwrap();
        let media = parse_jiosaavn_details(&value, "QcfFd62t").unwrap();
        assert!(media.kbps_320);
        assert!(!media.encrypted_media_url.is_empty());
        let url = decrypt_jiosaavn_media_url(&media.encrypted_media_url, true).unwrap();
        assert!(url.starts_with("https://aac.saavncdn.com/"), "{url}");
        assert!(url.ends_with("_320.mp4"), "{url}");
    }

    #[test]
    fn details_fallback_to_first_object_value() {
        let value = json!({
            "anything": {"more_info": {"encrypted_media_url": "abc", "320kbps": "false"}}
        });
        let media = parse_jiosaavn_details(&value, "missing-id").unwrap();
        assert_eq!(media.encrypted_media_url, "abc");
        assert!(!media.kbps_320);
        assert!(parse_jiosaavn_details(&json!({}), "x").is_err());
        assert!(parse_jiosaavn_details(&json!({"x": {"more_info": {}}}), "x").is_err());
    }

    #[test]
    fn details_rejects_degraded_and_ambiguous_payloads() {
        // Zero-entry payload.
        assert!(parse_jiosaavn_details(&json!({}), "id").is_err());
        // Error envelope object without more_info.
        assert!(parse_jiosaavn_details(&json!({"error": {"message": "bad"}}), "id").is_err());
        // Multi-entry map without the requested id must not pick an arbitrary entry.
        let multi = json!({
            "other-1": {"more_info": {"encrypted_media_url": "abc"}},
            "other-2": {"more_info": {"encrypted_media_url": "def"}}
        });
        assert!(parse_jiosaavn_details(&multi, "missing").is_err());
        // Requested id is still found in a multi-entry map.
        let media = parse_jiosaavn_details(&multi, "other-1").unwrap();
        assert_eq!(media.encrypted_media_url, "abc");
        // A direct song object with more_info is accepted.
        let direct = json!({"more_info": {"encrypted_media_url": "ghi", "320kbps": "true"}});
        let media = parse_jiosaavn_details(&direct, "unknown").unwrap();
        assert_eq!(media.encrypted_media_url, "ghi");
        assert!(media.kbps_320);
        // Degraded entry with empty more_info is an error.
        assert!(parse_jiosaavn_details(&json!({"id": {"more_info": {}}}), "id").is_err());
    }

    #[test]
    fn quality_selection_respects_availability_and_hard_cap() {
        assert_eq!(select_jiosaavn_quality(true, None).unwrap(), 320);
        assert_eq!(select_jiosaavn_quality(true, Some(320)).unwrap(), 320);
        assert_eq!(select_jiosaavn_quality(true, Some(200)).unwrap(), 160);
        assert_eq!(select_jiosaavn_quality(true, Some(128)).unwrap(), 96);
        assert_eq!(select_jiosaavn_quality(true, Some(96)).unwrap(), 96);
        assert!(matches!(
            select_jiosaavn_quality(true, Some(64)),
            Err(SourceError::Unsupported(_))
        ));

        assert_eq!(select_jiosaavn_quality(false, None).unwrap(), 160);
        assert_eq!(select_jiosaavn_quality(false, Some(320)).unwrap(), 160);
        assert_eq!(select_jiosaavn_quality(false, Some(160)).unwrap(), 160);
        assert_eq!(select_jiosaavn_quality(false, Some(128)).unwrap(), 96);
        assert_eq!(select_jiosaavn_quality(false, Some(96)).unwrap(), 96);
        assert!(matches!(
            select_jiosaavn_quality(false, Some(64)),
            Err(SourceError::Unsupported(_))
        ));
    }

    #[test]
    fn captured_decrypt_vector_matches() {
        let encrypted = "ID2ieOjCrwfgWvL5sXl4B1ImC5QfbsDyvLXgmRDc4sU2PxCTFc8QAZmyrcweyHDcSqE5BY2m/62LbSyYYnh61Bw7tS9a8Gtq";
        assert_eq!(
            decrypt_jiosaavn_media_url(encrypted, true).unwrap(),
            "https://aac.saavncdn.com/444/c72a75582084c9e31a0e8f60339da41e_320.mp4"
        );
        assert_eq!(
            decrypt_jiosaavn_media_url(encrypted, false).unwrap(),
            "https://aac.saavncdn.com/444/c72a75582084c9e31a0e8f60339da41e_160.mp4"
        );
        assert!(decrypt_jiosaavn_media_url("", true).is_err());
        assert!(decrypt_jiosaavn_media_url("!!!!", true).is_err());
        assert!(decrypt_jiosaavn_media_url("QUJD", true).is_err());
    }

    #[test]
    fn base64_decoder_handles_standard_and_urlsafe() {
        assert_eq!(base64_decode("YWJj").unwrap(), b"abc");
        assert_eq!(base64_decode("YWI=").unwrap(), b"ab");
        assert_eq!(base64_decode("YQ==").unwrap(), b"a");
        assert_eq!(base64_decode("YQ").unwrap(), b"a");
        assert_eq!(base64_decode("-_8=").unwrap(), vec![0xFB, 0xFF]);
        assert!(base64_decode("Y").is_err());
        assert!(base64_decode("YQ===").is_err());
        assert!(base64_decode("YQ=A").is_err());
        assert!(base64_decode("YQ*=").is_err());
    }

    #[test]
    fn html_decode_handles_entities() {
        assert_eq!(
            html_decode("Tu &quot;Mil&quot; &amp; Jaaye &#8211; &#x2117;"),
            "Tu \"Mil\" & Jaaye \u{2013} \u{2117}"
        );
        assert_eq!(html_decode("plain"), "plain");
        assert_eq!(html_decode("&unknown;"), "&unknown;");
        assert_eq!(html_decode("a & b"), "a & b");
        // Numeric NUL and out-of-range code points are skipped, never emitted.
        let nul = html_decode("a&#0;b");
        assert_eq!(nul, "a&#0;b");
        assert!(!nul.contains('\0'));
        let hex_nul = html_decode("a&#x0;b");
        assert_eq!(hex_nul, "a&#x0;b");
        assert!(!hex_nul.contains('\0'));
        assert_eq!(html_decode("a&#x110000;b"), "a&#x110000;b");
        assert_eq!(html_decode("a&#999999999999;b"), "a&#999999999999;b");
        assert_eq!(html_decode("A&#39;B"), "A'B");
    }

    #[test]
    fn quality_suffix_replacement_is_scoped() {
        assert_eq!(
            replace_quality_suffix("https://x/a_96.mp4", "_320.mp4"),
            "https://x/a_320.mp4"
        );
        assert_eq!(
            replace_quality_suffix("https://x/a_320.mp4", "_160.mp4"),
            "https://x/a_160.mp4"
        );
        assert_eq!(
            replace_quality_suffix("https://x/a.mp4", "_160.mp4"),
            "https://x/a.mp4"
        );
    }
}
