//! Level 2 of the audio cascade: configurable open lossless relays (Monochrome/QBDLX/Qobuz gateways).
//!
//! Relay endpoints are hot-reloadable through `audio.lossless_relays` in
//! `config/endpoints_override.json`; when the list is empty this level is skipped. The relay wire
//! contract is a simple JSON API documented in `docs/ARCHITECTURE.md`.

use std::collections::HashMap;

use async_trait::async_trait;
use core_models::{
    now_ms, AudioCodec, AudioStreamResult, CanonicalTrack, QualityProfile, SearchFilter, TimeRange,
};
use network::{EndpointsConfig, NetworkClient};
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};
use plugin_traits::{MusicSource, SourceError};
use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct RelayEndpoint {
    pub id: String,
    pub base_url: String,
    #[serde(default)]
    pub mirrors: Vec<String>,
    #[serde(default = "default_search_path")]
    pub search_path: String,
    #[serde(default = "default_resolve_path")]
    pub resolve_path: String,
    #[serde(default = "default_true")]
    pub enabled: bool,
}

fn default_search_path() -> String {
    "/search?q={query}".into()
}
fn default_resolve_path() -> String {
    "/stream/{id}".into()
}
fn default_true() -> bool {
    true
}

impl RelayEndpoint {
    fn candidates(&self) -> Vec<String> {
        let mut out = vec![self.base_url.trim_end_matches('/').to_string()];
        for mirror in &self.mirrors {
            let m = mirror.trim_end_matches('/').to_string();
            if !m.is_empty() && !out.contains(&m) {
                out.push(m);
            }
        }
        out
    }
}

/// Reads enabled lossless relay endpoints from the hot-reloadable audio config.
pub fn parse_relay_endpoints(config: &EndpointsConfig) -> Vec<RelayEndpoint> {
    let Some(items) = config
        .audio
        .get("lossless_relays")
        .and_then(Value::as_array)
    else {
        return Vec::new();
    };
    items
        .iter()
        .filter_map(|item| serde_json::from_value::<RelayEndpoint>(item.clone()).ok())
        .filter(|relay| relay.enabled && !relay.base_url.trim().is_empty())
        .collect()
}

/// One configured relay as a `MusicSource`.
#[derive(Debug, Clone)]
pub struct LosslessRelaySource {
    network: NetworkClient,
    endpoint: RelayEndpoint,
}

impl LosslessRelaySource {
    pub fn new(network: NetworkClient, endpoint: RelayEndpoint) -> Self {
        Self { network, endpoint }
    }

    pub fn hint_key(&self) -> String {
        format!("relay_{}", self.endpoint.id)
    }

    async fn get_json_mirrors(&self, path: &str) -> Result<Value, SourceError> {
        let mut last_err = String::new();
        for base in self.endpoint.candidates() {
            let url = format!("{base}{path}");
            match self.network.get_json(&url).await {
                Ok(value) => return Ok(value),
                Err(err) => last_err = err.to_string(),
            }
        }
        Err(SourceError::Network(if last_err.is_empty() {
            "relay has no candidates".into()
        } else {
            last_err
        }))
    }
}

#[async_trait]
impl MusicSource for LosslessRelaySource {
    fn source_id(&self) -> &str {
        // Source ids are fixed strings; hint keys carry the relay id.
        "lossless_relay"
    }

    async fn search(
        &self,
        query: &str,
        filter: &SearchFilter,
    ) -> Result<Vec<CanonicalTrack>, SourceError> {
        if query.trim().is_empty() {
            return Ok(Vec::new());
        }
        let path = self.endpoint.search_path.replace(
            "{query}",
            &utf8_percent_encode(query.trim(), NON_ALPHANUMERIC).to_string(),
        );
        let value = self.get_json_mirrors(&path).await?;
        let tracks = parse_relay_search(&value, &self.endpoint.id);
        let limit = if filter.limit == 0 {
            20
        } else {
            filter.limit as usize
        };
        Ok(tracks.into_iter().take(limit).collect())
    }

    async fn resolve_stream(
        &self,
        track: &CanonicalTrack,
        quality: &QualityProfile,
    ) -> Result<AudioStreamResult, SourceError> {
        let hint = track
            .source_hints
            .get(&self.hint_key())
            .cloned()
            .ok_or_else(|| {
                SourceError::Unsupported(format!("track has no {} hint", self.hint_key()))
            })?;
        let path = self.endpoint.resolve_path.replace(
            "{id}",
            &utf8_percent_encode(&hint, NON_ALPHANUMERIC).to_string(),
        );
        let value = self.get_json_mirrors(&path).await?;
        let mut stream = parse_relay_stream(&value, &self.endpoint.id)?;
        if let Some(cap) = quality.max_bitrate_kbps {
            if !stream.is_lossless && stream.bitrate_kbps > cap {
                return Err(SourceError::Unsupported(format!(
                    "relay bitrate {} kbps exceeds cap {cap} kbps",
                    stream.bitrate_kbps
                )));
            }
        }
        if let Some(expires) = value.get("expires_at_ms").and_then(Value::as_i64) {
            stream.expires_at_ms = Some(expires);
        } else if let Some(expires_in) = value.get("expires_in_s").and_then(Value::as_i64) {
            stream.expires_at_ms = Some(now_ms().saturating_add(expires_in * 1000));
        }
        Ok(stream)
    }
}

/// Parses generic relay search JSON: `{ "tracks": [...] }` or `{ "data": [...] }`.
pub fn parse_relay_search(value: &Value, relay_id: &str) -> Vec<CanonicalTrack> {
    let items = value
        .get("tracks")
        .or_else(|| value.get("data"))
        .or_else(|| value.get("results"))
        .and_then(Value::as_array);
    let mut out = Vec::new();
    let Some(items) = items else { return out };
    for item in items {
        let Some(id) = item.get("id").and_then(|v| {
            v.as_str()
                .map(ToOwned::to_owned)
                .or_else(|| v.as_u64().map(|n| n.to_string()))
        }) else {
            continue;
        };
        let Some(title) = item.get("title").and_then(Value::as_str) else {
            continue;
        };
        let artists_raw = item
            .get("artist")
            .or_else(|| item.get("artists"))
            .and_then(Value::as_str)
            .unwrap_or("Unknown artist");
        let artists = artists_raw
            .split([',', '&'])
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .collect::<Vec<_>>();
        let mut track = CanonicalTrack::new(
            title,
            if artists.is_empty() {
                vec!["Unknown artist".into()]
            } else {
                artists
            },
        );
        track.album = item
            .get("album")
            .and_then(Value::as_str)
            .map(ToOwned::to_owned);
        track.duration_ms = item
            .get("duration_ms")
            .and_then(Value::as_u64)
            .or_else(|| {
                item.get("duration_s")
                    .and_then(Value::as_u64)
                    .map(|s| s * 1000)
            })
            .unwrap_or(0);
        track.isrc = item
            .get("isrc")
            .and_then(Value::as_str)
            .map(ToOwned::to_owned);
        track.is_explicit = item
            .get("explicit")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        track.cover_url = item
            .get("cover_url")
            .and_then(Value::as_str)
            .map(ToOwned::to_owned);
        track.codec = item
            .get("codec")
            .and_then(Value::as_str)
            .and_then(AudioCodec::from_extension);
        track.bitrate_kbps = item
            .get("bitrate_kbps")
            .and_then(Value::as_u64)
            .map(|v| v as u32);
        track.source_hints.insert(format!("relay_{relay_id}"), id);
        out.push(track);
    }
    out
}

/// Parses a relay resolve response into a transient `AudioStreamResult`.
pub fn parse_relay_stream(value: &Value, relay_id: &str) -> Result<AudioStreamResult, SourceError> {
    let url = value
        .get("url")
        .and_then(Value::as_str)
        .filter(|s| !s.trim().is_empty())
        .ok_or_else(|| SourceError::Parse("relay response has no url".into()))?;
    let codec = value
        .get("codec")
        .and_then(Value::as_str)
        .map(|s| s.to_ascii_lowercase())
        .and_then(|s| AudioCodec::from_extension(&s))
        .unwrap_or(AudioCodec::Flac);
    let headers = value
        .get("headers")
        .and_then(Value::as_object)
        .map(|obj| {
            obj.iter()
                .filter_map(|(k, v)| v.as_str().map(|s| (k.clone(), s.to_string())))
                .collect::<HashMap<_, _>>()
        })
        .unwrap_or_default();
    Ok(AudioStreamResult {
        url_or_path: url.to_string(),
        codec,
        container: value
            .get("container")
            .and_then(Value::as_str)
            .unwrap_or(match codec {
                AudioCodec::Flac => "flac",
                AudioCodec::Mp3 => "mp3",
                _ => "audio",
            })
            .to_string(),
        bitrate_kbps: value
            .get("bitrate_kbps")
            .and_then(Value::as_u64)
            .map(|v| v as u32)
            .unwrap_or(if codec.is_lossless() { 1411 } else { 320 }),
        sample_rate_hz: value
            .get("sample_rate_hz")
            .and_then(Value::as_u64)
            .map(|v| v as u32)
            .unwrap_or(44_100),
        bit_depth: value
            .get("bit_depth")
            .and_then(Value::as_u64)
            .map(|v| v as u8),
        replay_gain_db: value
            .get("replay_gain_db")
            .and_then(Value::as_f64)
            .map(|v| v as f32),
        source_id: format!("relay_{relay_id}"),
        is_lossless: codec.is_lossless(),
        sponsorblock_skip_ranges: Vec::<TimeRange>::new(),
        headers,
        expires_at_ms: None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn relay_config_parses_enabled_endpoints_only() {
        let cfg = EndpointsConfig::from_json(
            &std::fs::read_to_string(concat!(
                env!("CARGO_MANIFEST_DIR"),
                "/../../../config/endpoints_override.json"
            ))
            .unwrap(),
        )
        .unwrap();
        assert!(parse_relay_endpoints(&cfg).is_empty());
        let mut custom = cfg;
        custom.audio = json!({
            "lossless_relays": [
                {"id": "mono", "base_url": "https://relay.example", "enabled": true},
                {"id": "off", "base_url": "https://off.example", "enabled": false}
            ]
        });
        let relays = parse_relay_endpoints(&custom);
        assert_eq!(relays.len(), 1);
        assert_eq!(relays[0].id, "mono");
        assert_eq!(relays[0].search_path, "/search?q={query}");
        assert_eq!(relays[0].resolve_path, "/stream/{id}");
    }

    #[test]
    fn relay_search_and_stream_fixtures_parse() {
        let search = json!({
            "tracks": [{
                "id": "abc-1",
                "title": "Veridis Quo",
                "artist": "Daft Punk",
                "album": "Discovery",
                "duration_ms": 345000,
                "codec": "flac",
                "bitrate_kbps": 1411,
                "isrc": "GBDUW0000060",
                "cover_url": "https://cdn.example/cover.jpg"
            }]
        });
        let tracks = parse_relay_search(&search, "mono");
        assert_eq!(tracks.len(), 1);
        assert_eq!(tracks[0].source_hints["relay_mono"], "abc-1");
        let stream = parse_relay_stream(
            &json!({
                "url": "https://relay.example/audio/abc-1.flac",
                "codec": "flac",
                "bitrate_kbps": 2840,
                "sample_rate_hz": 96000,
                "bit_depth": 24,
                "expires_in_s": 60,
                "headers": {"Referer": "https://relay.example"}
            }),
            "mono",
        )
        .unwrap();
        assert!(stream.is_lossless);
        assert_eq!(stream.bit_depth, Some(24));
        assert_eq!(stream.headers["Referer"], "https://relay.example");
        assert!(parse_relay_stream(&json!({}), "mono").is_err());
    }
}
