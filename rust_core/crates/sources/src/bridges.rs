//! Optional "Eternal Safe" bridges (level 6): OpenSubsonic/Navidrome, slskd, Telegram.
//!
//! OpenSubsonic is fully implemented over the public Subsonic REST API (token+salt auth, JSON).
//! slskd and Telegram require user-provided credentials/configuration and are exposed as explicit
//! disabled bridges instead of being faked.

use std::collections::HashMap;

use async_trait::async_trait;
use core_models::{
    now_ms, AudioCodec, AudioStreamResult, CanonicalTrack, QualityProfile, SearchFilter,
};
use md5::{Digest, Md5};
use network::{EndpointsConfig, NetworkClient};
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};
use plugin_traits::{MusicSource, SourceError};
use serde_json::Value;

#[derive(Debug, Clone)]
pub struct OpenSubsonicSource {
    network: NetworkClient,
    base_url: String,
    username: String,
    password: String,
    client_name: String,
}

impl OpenSubsonicSource {
    pub fn new(
        network: NetworkClient,
        base_url: impl Into<String>,
        username: impl Into<String>,
        password: impl Into<String>,
    ) -> Self {
        Self {
            network,
            base_url: base_url.into().trim_end_matches('/').to_string(),
            username: username.into(),
            password: password.into(),
            client_name: "OmniMusic".into(),
        }
    }

    /// Builds an authenticated Subsonic URL (`u`, `t=md5(password+salt)`, `s`, `v`, `c`, `f=json`).
    pub fn auth_url(&self, method: &str, extra: &[(&str, String)]) -> String {
        let salt = format!("{:x}", now_ms());
        let mut hasher = Md5::new();
        hasher.update(self.password.as_bytes());
        hasher.update(salt.as_bytes());
        let token = hex::encode(hasher.finalize());
        let mut url = format!(
            "{}/rest/{}.view?u={}&t={}&s={}&v=1.16.1&c={}&f=json",
            self.base_url,
            method,
            encode(&self.username),
            token,
            salt,
            encode(&self.client_name)
        );
        for (key, value) in extra {
            url.push('&');
            url.push_str(key);
            url.push('=');
            url.push_str(&encode(value));
        }
        url
    }

    async fn call(&self, method: &str, extra: &[(&str, String)]) -> Result<Value, SourceError> {
        let url = self.auth_url(method, extra);
        let value = self
            .network
            .get_json(&url)
            .await
            .map_err(|e| SourceError::Network(e.to_string()))?;
        let status = value
            .pointer("/subsonic-response/status")
            .and_then(Value::as_str)
            .unwrap_or("ok");
        if !status.eq_ignore_ascii_case("ok") {
            let err = value
                .pointer("/subsonic-response/error/message")
                .and_then(Value::as_str)
                .unwrap_or("subsonic request failed");
            return Err(SourceError::Network(format!("OpenSubsonic: {err}")));
        }
        Ok(value)
    }
}

fn encode(input: &str) -> String {
    utf8_percent_encode(input, NON_ALPHANUMERIC).to_string()
}

#[async_trait]
impl MusicSource for OpenSubsonicSource {
    fn source_id(&self) -> &str {
        "opensubsonic"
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
        let value = self
            .call(
                "search3",
                &[
                    ("query", query.trim().to_string()),
                    ("songCount", limit.to_string()),
                    ("albumCount", "0".into()),
                    ("artistCount", "0".into()),
                ],
            )
            .await?;
        let songs = value
            .pointer("/subsonic-response/searchResult3/song")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        Ok(songs
            .iter()
            .filter_map(|song| parse_subsonic_song(song).ok())
            .collect())
    }

    async fn resolve_stream(
        &self,
        track: &CanonicalTrack,
        quality: &QualityProfile,
    ) -> Result<AudioStreamResult, SourceError> {
        let id = track
            .source_hints
            .get("opensubsonic")
            .ok_or_else(|| SourceError::Unsupported("track has no opensubsonic hint".into()))?;
        let song_value = self.call("getSong", &[("id", id.clone())]).await;
        let song = song_value
            .ok()
            .and_then(|v| v.pointer("/subsonic-response/song").cloned())
            .unwrap_or(Value::Null);
        let suffix = song
            .get("suffix")
            .and_then(Value::as_str)
            .unwrap_or("mp3")
            .to_ascii_lowercase();
        let codec = AudioCodec::from_extension(&suffix).unwrap_or(AudioCodec::Mp3);
        let bitrate = song
            .get("bitRate")
            .and_then(Value::as_u64)
            .map(|v| v as u32)
            .unwrap_or(if codec.is_lossless() { 1411 } else { 320 });
        if let Some(cap) = quality.max_bitrate_kbps {
            if !codec.is_lossless() && bitrate > cap {
                return Err(SourceError::Unsupported(format!(
                    "OpenSubsonic bitrate {bitrate} exceeds cap {cap}"
                )));
            }
        }
        let url = self.auth_url("stream", &[("id", id.clone()), ("format", "raw".into())]);
        Ok(AudioStreamResult {
            url_or_path: url,
            codec,
            container: suffix,
            bitrate_kbps: bitrate,
            sample_rate_hz: song
                .get("samplingRate")
                .and_then(Value::as_u64)
                .map(|v| v as u32)
                .unwrap_or(44_100),
            bit_depth: song
                .get("bitDepth")
                .and_then(Value::as_u64)
                .map(|v| v as u8),
            replay_gain_db: None,
            source_id: "opensubsonic".into(),
            is_lossless: codec.is_lossless(),
            sponsorblock_skip_ranges: vec![],
            headers: HashMap::new(),
            expires_at_ms: None,
        })
    }

    async fn fetch_album(&self, album_id: &str) -> Result<Vec<CanonicalTrack>, SourceError> {
        let value = self
            .call("getAlbum", &[("id", album_id.to_string())])
            .await?;
        let songs = value
            .pointer("/subsonic-response/album/song")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        Ok(songs
            .iter()
            .filter_map(|song| parse_subsonic_song(song).ok())
            .collect())
    }
}

/// Parses a Subsonic `song` object into `CanonicalTrack`.
pub fn parse_subsonic_song(song: &Value) -> Result<CanonicalTrack, SourceError> {
    let id = song
        .get("id")
        .and_then(Value::as_str)
        .ok_or_else(|| SourceError::Parse("subsonic song without id".into()))?;
    let title = song
        .get("title")
        .and_then(Value::as_str)
        .ok_or_else(|| SourceError::Parse("subsonic song without title".into()))?;
    let artist = song
        .get("artist")
        .and_then(Value::as_str)
        .unwrap_or("Unknown artist");
    let mut track = CanonicalTrack::new(title, vec![artist.to_string()]);
    track.album = song
        .get("album")
        .and_then(Value::as_str)
        .map(ToOwned::to_owned);
    track.duration_ms = song
        .get("duration")
        .and_then(Value::as_u64)
        .map(|s| s * 1000)
        .unwrap_or(0);
    track.year = song.get("year").and_then(Value::as_u64).map(|y| y as u16);
    track.isrc = song
        .get("isrc")
        .and_then(Value::as_str)
        .map(ToOwned::to_owned);
    track.codec = song
        .get("suffix")
        .and_then(Value::as_str)
        .and_then(AudioCodec::from_extension);
    track.bitrate_kbps = song
        .get("bitRate")
        .and_then(Value::as_u64)
        .map(|v| v as u32);
    track
        .source_hints
        .insert("opensubsonic".into(), id.to_string());
    Ok(track)
}

/// Summary of optional bridges parsed from `audio.optional_bridges`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BridgeAvailability {
    pub opensubsonic_enabled: bool,
    pub opensubsonic_base_url: Option<String>,
    pub slskd_enabled: bool,
    pub slskd_base_url: Option<String>,
    pub telegram_enabled: bool,
    pub telegram_channel: Option<String>,
}

pub fn parse_bridge_availability(config: &EndpointsConfig) -> BridgeAvailability {
    let bridges = config.audio.get("optional_bridges");
    let get = |name: &str, field: &str| -> Option<String> {
        bridges
            .and_then(|b| b.get(name))
            .and_then(|v| v.get(field))
            .and_then(Value::as_str)
            .map(ToOwned::to_owned)
    };
    let get_bool = |name: &str| -> bool {
        bridges
            .and_then(|b| b.get(name))
            .and_then(|v| v.get("enabled"))
            .and_then(Value::as_bool)
            .unwrap_or(false)
    };
    BridgeAvailability {
        opensubsonic_enabled: get_bool("opensubsonic"),
        opensubsonic_base_url: get("opensubsonic", "base_url").filter(|s| !s.is_empty()),
        slskd_enabled: get_bool("slskd"),
        slskd_base_url: get("slskd", "base_url").filter(|s| !s.is_empty()),
        telegram_enabled: get_bool("telegram"),
        telegram_channel: get("telegram", "channel").filter(|s| !s.is_empty()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn subsonic_auth_url_contains_md5_token_and_json_format() {
        let client = NetworkClient::new(
            core_models::VpnMode::DirectOnly,
            None,
            network::SplitRouter::default(),
            "OmniMusic/test",
        )
        .unwrap();
        let source =
            OpenSubsonicSource::new(client, "https://music.example.org/", "user name", "secret");
        let url = source.auth_url("search3", &[("query", "daft punk".into())]);
        assert!(url.starts_with("https://music.example.org/rest/search3.view?"));
        assert!(url.contains("u=user%20name"));
        assert!(url.contains("t="));
        assert!(url.contains("f=json"));
        assert!(url.contains("query=daft%20punk"));
        assert!(!url.contains("secret"));
    }

    #[test]
    fn parses_subsonic_song_object() {
        let song = json!({
            "id": "5",
            "title": "Veridis Quo",
            "artist": "Daft Punk",
            "album": "Discovery",
            "duration": 345,
            "year": 2001,
            "suffix": "flac",
            "bitRate": 1000,
            "isrc": "GBDUW0000060"
        });
        let track = parse_subsonic_song(&song).unwrap();
        assert_eq!(track.title, "Veridis Quo");
        assert_eq!(track.duration_ms, 345_000);
        assert_eq!(track.codec, Some(AudioCodec::Flac));
        assert_eq!(track.source_hints["opensubsonic"], "5");
        assert_eq!(track.isrc.as_deref(), Some("GBDUW0000060"));
    }

    #[test]
    fn bridge_availability_reads_config() {
        let cfg =
            EndpointsConfig::from_json(include_str!("../../../../config/endpoints_override.json"))
                .unwrap();
        let avail = parse_bridge_availability(&cfg);
        assert!(!avail.opensubsonic_enabled);
        assert!(!avail.slskd_enabled);
        assert!(!avail.telegram_enabled);
    }
}
