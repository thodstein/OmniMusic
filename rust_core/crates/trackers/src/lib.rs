//! Scrobbling and music-statistics adapters: Last.fm and ListenBrainz.
//!
//! Both clients are real HTTP clients routed through [`NetworkClient`] (so the in-app VPN split
//! routing applies). Credentials are supplied by the caller and never persisted here.

use std::time::Duration;

use core_models::{CacheStatus, CanonicalTrack};
use md5::{Digest, Md5};
use network::NetworkClient;
use regex::Regex;
use serde_json::{json, Value};
use url::form_urlencoded;

pub const LASTFM_DEFAULT_BASE_URL: &str = "https://ws.audioscrobbler.com/2.0/";
pub const LISTENBRAINZ_DEFAULT_BASE_URL: &str = "https://api.listenbrainz.org";
const USER_AGENT: &str = "OmniMusic/0.2 (Android/Windows; +https://github.com/thodstein/OmniMusic)";
const TIMEOUT: Duration = Duration::from_secs(15);

#[derive(Debug, thiserror::Error)]
pub enum TrackerError {
    #[error("config: {0}")]
    Config(String),
    #[error("network: {0}")]
    Network(String),
    #[error("http {status}: {body}")]
    Http { status: u16, body: String },
    #[error("api error {code}: {message}")]
    Api { code: i64, message: String },
    #[error("parse: {0}")]
    Parse(String),
}

/// A track ready to be reported to a scrobbling service.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ScrobbleTrack {
    pub artist: String,
    pub track: String,
    pub album: Option<String>,
    pub duration_ms: Option<u64>,
}

impl ScrobbleTrack {
    pub fn new(artist: impl Into<String>, track: impl Into<String>) -> Self {
        Self {
            artist: artist.into(),
            track: track.into(),
            album: None,
            duration_ms: None,
        }
    }

    pub fn with_album(mut self, album: Option<String>) -> Self {
        self.album = album.filter(|value| !value.trim().is_empty());
        self
    }

    pub fn with_duration_ms(mut self, duration_ms: Option<u64>) -> Self {
        self.duration_ms = duration_ms.filter(|value| *value > 0);
        self
    }

    fn validate(&self) -> Result<(), TrackerError> {
        if self.artist.trim().is_empty() || self.track.trim().is_empty() {
            return Err(TrackerError::Config(
                "artist and track title are required".into(),
            ));
        }
        Ok(())
    }
}

/// Computes the Last.fm API signature: MD5 over `key + value` sorted by key, followed by the
/// shared secret. `format` and `callback` are excluded per the Last.fm spec.
pub fn lastfm_signature(params: &[(String, String)], api_secret: &str) -> String {
    let mut sorted: Vec<(&str, &str)> = params
        .iter()
        .filter(|(key, _)| key != "format" && key != "callback" && key != "api_sig")
        .map(|(key, value)| (key.as_str(), value.as_str()))
        .collect();
    sorted.sort_by(|a, b| a.0.cmp(b.0));
    let mut input = String::new();
    for (key, value) in sorted {
        input.push_str(key);
        input.push_str(value);
    }
    input.push_str(api_secret);
    md5_hex(input.as_bytes())
}

fn md5_hex(bytes: &[u8]) -> String {
    let mut hasher = Md5::new();
    hasher.update(bytes);
    format!("{:x}", hasher.finalize())
}

/// Metadata after applying user-configured regex cleanup rules.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct CleanedMetadata {
    pub artist: String,
    pub title: String,
}

/// Applies scrobbling metadata rules.
///
/// `rules_json` is either an array of `{field?, pattern, replacement?}` objects or an object with
/// `rules`, optional `strip_featuring` and `first_artist` flags. `field` is `title`, `artist` or
/// `both` (default). Invalid regexes are reported instead of silently ignored.
pub fn clean_scrobble_metadata(
    artist: &str,
    title: &str,
    rules_json: &str,
) -> Result<CleanedMetadata, TrackerError> {
    let original_artist = artist.trim().to_string();
    let original_title = title.trim().to_string();
    if rules_json.trim().is_empty() {
        return Ok(CleanedMetadata {
            artist: original_artist,
            title: original_title,
        });
    }
    let root: Value = serde_json::from_str(rules_json)
        .map_err(|err| TrackerError::Parse(format!("metadata rules JSON: {err}")))?;
    let (rules_value, strip_featuring, first_artist) = if let Some(array) = root.as_array() {
        (Some(array), false, false)
    } else if let Some(object) = root.as_object() {
        (
            object.get("rules").and_then(Value::as_array),
            object
                .get("strip_featuring")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            object
                .get("first_artist")
                .and_then(Value::as_bool)
                .unwrap_or(false),
        )
    } else {
        return Err(TrackerError::Parse(
            "metadata rules must be a JSON array or object".into(),
        ));
    };

    let mut cleaned_artist = original_artist.clone();
    let mut cleaned_title = original_title.clone();
    if let Some(rules) = rules_value {
        for (index, rule) in rules.iter().enumerate() {
            let pattern = rule
                .get("pattern")
                .and_then(Value::as_str)
                .filter(|pattern| !pattern.is_empty())
                .ok_or_else(|| {
                    TrackerError::Config(format!("rule #{index}: pattern is required"))
                })?;
            let regex = Regex::new(pattern)
                .map_err(|err| TrackerError::Config(format!("rule #{index}: {err}")))?;
            let replacement = rule
                .get("replacement")
                .and_then(Value::as_str)
                .unwrap_or("");
            let field = rule
                .get("field")
                .and_then(Value::as_str)
                .unwrap_or("both")
                .trim()
                .to_ascii_lowercase();
            match field.as_str() {
                "title" => {
                    cleaned_title = regex.replace_all(&cleaned_title, replacement).into_owned()
                }
                "artist" => {
                    cleaned_artist = regex.replace_all(&cleaned_artist, replacement).into_owned()
                }
                "both" => {
                    cleaned_title = regex.replace_all(&cleaned_title, replacement).into_owned();
                    cleaned_artist = regex.replace_all(&cleaned_artist, replacement).into_owned();
                }
                other => {
                    return Err(TrackerError::Config(format!(
                        "rule #{index}: unknown field `{other}`"
                    )))
                }
            }
        }
    }
    if strip_featuring {
        let feat = Regex::new(r"(?i)\s*[\(\[]?\s*(feat\.?|ft\.?|featuring)\s+[^\)\]]+[\)\]]?")
            .ok()
            .ok_or_else(|| TrackerError::Config("feature pattern failed".into()))?;
        cleaned_title = feat.replace_all(&cleaned_title, "").trim().to_string();
    }
    if first_artist {
        let primary = Regex::new(r"(?i)\s*(?:,|;|&|\sfeat\.?\s|\sft\.?\s)").ok();
        if let Some(primary) = primary {
            cleaned_artist = primary
                .split(&cleaned_artist)
                .next()
                .unwrap_or(&cleaned_artist)
                .trim()
                .to_string();
        }
    }
    let collapse = |value: &str| value.split_whitespace().collect::<Vec<_>>().join(" ");
    let final_artist = collapse(&cleaned_artist);
    let final_title = collapse(&cleaned_title);
    Ok(CleanedMetadata {
        artist: if final_artist.is_empty() {
            original_artist
        } else {
            final_artist
        },
        title: if final_title.is_empty() {
            original_title
        } else {
            final_title
        },
    })
}

#[derive(Clone)]
pub struct LastFmClient {
    network: NetworkClient,
    api_key: String,
    api_secret: String,
    base_url: String,
}

impl LastFmClient {
    pub fn new(
        network: NetworkClient,
        api_key: impl Into<String>,
        api_secret: impl Into<String>,
    ) -> Self {
        Self {
            network,
            api_key: api_key.into(),
            api_secret: api_secret.into(),
            base_url: LASTFM_DEFAULT_BASE_URL.to_string(),
        }
    }

    pub fn with_base_url(mut self, base_url: impl Into<String>) -> Self {
        self.base_url = base_url.into();
        self
    }

    fn endpoint(&self) -> String {
        if self.base_url.ends_with('/') {
            self.base_url.clone()
        } else {
            format!("{}/", self.base_url)
        }
    }

    fn ensure_configured(&self) -> Result<(), TrackerError> {
        if self.api_key.trim().is_empty() || self.api_secret.trim().is_empty() {
            return Err(TrackerError::Config(
                "Last.fm API key and shared secret are required".into(),
            ));
        }
        Ok(())
    }

    async fn call(&self, mut params: Vec<(String, String)>) -> Result<Value, TrackerError> {
        self.ensure_configured()?;
        params.push(("api_key".into(), self.api_key.clone()));
        let signature = lastfm_signature(&params, &self.api_secret);
        params.push(("api_sig".into(), signature));
        params.push(("format".into(), "json".into()));

        let url = self.endpoint();
        let (client, _) = self
            .network
            .client_for_url(&url)
            .map_err(|err| TrackerError::Network(err.to_string()))?;
        let body = form_urlencoded::Serializer::new(String::new())
            .extend_pairs(params.iter().map(|(k, v)| (k.as_str(), v.as_str())))
            .finish();
        let response = client
            .post(&url)
            .header(reqwest::header::USER_AGENT, USER_AGENT)
            .header(
                reqwest::header::CONTENT_TYPE,
                "application/x-www-form-urlencoded",
            )
            .timeout(TIMEOUT)
            .body(body)
            .send()
            .await
            .map_err(|err| TrackerError::Network(err.to_string()))?;
        let status = response.status();
        let text = response
            .text()
            .await
            .map_err(|err| TrackerError::Network(err.to_string()))?;
        if !status.is_success() {
            return Err(TrackerError::Http {
                status: status.as_u16(),
                body: truncate(&text),
            });
        }
        let value: Value = serde_json::from_str(&text)
            .map_err(|err| TrackerError::Parse(format!("Last.fm JSON: {err}")))?;
        if let Some(code) = value.get("error").and_then(Value::as_i64) {
            let message = value
                .get("message")
                .and_then(Value::as_str)
                .unwrap_or("unknown Last.fm error")
                .to_string();
            return Err(TrackerError::Api { code, message });
        }
        Ok(value)
    }

    /// Exchanges a username/password pair for a reusable Last.fm session key.
    pub async fn auth_mobile_session(
        &self,
        username: &str,
        password: &str,
    ) -> Result<String, TrackerError> {
        if username.trim().is_empty() || password.is_empty() {
            return Err(TrackerError::Config(
                "Last.fm username and password are required".into(),
            ));
        }
        let params = vec![
            ("method".into(), "auth.getMobileSession".into()),
            ("username".into(), username.trim().to_string()),
            ("password".into(), password.to_string()),
        ];
        let value = self.call(params).await?;
        value
            .pointer("/session/key")
            .and_then(Value::as_str)
            .filter(|key| !key.is_empty())
            .map(ToOwned::to_owned)
            .ok_or_else(|| TrackerError::Parse("Last.fm session key is missing".into()))
    }

    fn ensure_session(session_key: &str) -> Result<(), TrackerError> {
        if session_key.trim().is_empty() {
            return Err(TrackerError::Config(
                "Last.fm session key is required".into(),
            ));
        }
        Ok(())
    }

    /// Sends `track.updateNowPlaying`.
    pub async fn update_now_playing(
        &self,
        session_key: &str,
        track: &ScrobbleTrack,
    ) -> Result<(), TrackerError> {
        Self::ensure_session(session_key)?;
        track.validate()?;
        let mut params = vec![
            ("method".into(), "track.updateNowPlaying".into()),
            ("artist".into(), track.artist.trim().to_string()),
            ("track".into(), track.track.trim().to_string()),
            ("sk".into(), session_key.to_string()),
        ];
        push_optional_lastfm_track_params(&mut params, track);
        self.call(params).await.map(|_| ())
    }

    /// Sends a single scrobble (`track.scrobble`).
    pub async fn scrobble(
        &self,
        session_key: &str,
        track: &ScrobbleTrack,
        timestamp: i64,
    ) -> Result<(), TrackerError> {
        Self::ensure_session(session_key)?;
        track.validate()?;
        let mut params = vec![
            ("method".into(), "track.scrobble".into()),
            ("artist".into(), track.artist.trim().to_string()),
            ("track".into(), track.track.trim().to_string()),
            ("timestamp".into(), timestamp.max(0).to_string()),
            ("sk".into(), session_key.to_string()),
        ];
        push_optional_lastfm_track_params(&mut params, track);
        self.call(params).await.map(|_| ())
    }

    /// Marks a track as loved.
    pub async fn love(
        &self,
        session_key: &str,
        artist: &str,
        title: &str,
    ) -> Result<(), TrackerError> {
        Self::ensure_session(session_key)?;
        if artist.trim().is_empty() || title.trim().is_empty() {
            return Err(TrackerError::Config("artist and track are required".into()));
        }
        let params = vec![
            ("method".into(), "track.love".into()),
            ("artist".into(), artist.trim().to_string()),
            ("track".into(), title.trim().to_string()),
            ("sk".into(), session_key.to_string()),
        ];
        self.call(params).await.map(|_| ())
    }

    /// Fetches similar tracks via `track.getSimilar` (used for recommendations).
    pub async fn similar_tracks(
        &self,
        artist: &str,
        title: &str,
        limit: u32,
    ) -> Result<Vec<CanonicalTrack>, TrackerError> {
        if artist.trim().is_empty() || title.trim().is_empty() {
            return Err(TrackerError::Config("artist and track are required".into()));
        }
        let params = vec![
            ("method".into(), "track.getSimilar".into()),
            ("artist".into(), artist.trim().to_string()),
            ("track".into(), title.trim().to_string()),
            ("limit".into(), limit.clamp(1, 100).to_string()),
            ("autocorrect".into(), "1".into()),
        ];
        let value = self.call(params).await?;
        Ok(parse_similar_tracks(&value))
    }
}

fn push_optional_lastfm_track_params(params: &mut Vec<(String, String)>, track: &ScrobbleTrack) {
    if let Some(album) = &track.album {
        if !album.trim().is_empty() {
            params.push(("album".into(), album.trim().to_string()));
        }
    }
    if let Some(duration_ms) = track.duration_ms {
        let seconds = (duration_ms / 1000).max(1);
        params.push(("duration".into(), seconds.to_string()));
    }
}

/// Parses Last.fm `track.getSimilar` JSON into canonical tracks (no stream URLs).
pub fn parse_similar_tracks(value: &Value) -> Vec<CanonicalTrack> {
    let Some(items) = value
        .pointer("/similartracks/track")
        .and_then(Value::as_array)
    else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for item in items {
        let Some(title) = item
            .get("name")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|value| !value.is_empty())
        else {
            continue;
        };
        let artist = item
            .get("artist")
            .and_then(|artist| {
                artist
                    .as_str()
                    .or_else(|| artist.get("name").and_then(Value::as_str))
            })
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .unwrap_or("Unknown artist")
            .to_string();
        let mut track = CanonicalTrack::new(title, vec![artist.clone()]);
        let mbid = item
            .get("mbid")
            .and_then(Value::as_str)
            .filter(|value| !value.is_empty());
        if let Some(mbid) = mbid {
            track.id = format!("lastfm:{mbid}");
            track.source_hints.insert("lastfm".into(), mbid.to_string());
        } else {
            let key = format!("lastfm:{}|{}", artist.to_lowercase(), title.to_lowercase());
            track.id = format!("lastfm:{}", md5_hex(key.as_bytes()));
            track
                .source_hints
                .insert("lastfm".into(), format!("{artist} - {title}"));
        }
        if let Some(duration) = item.get("duration").and_then(|value| {
            value
                .as_u64()
                .or_else(|| value.as_str().and_then(|s| s.parse::<u64>().ok()))
        }) {
            track.duration_ms = duration.saturating_mul(1000);
        }
        track.cover_url = item
            .get("image")
            .and_then(Value::as_array)
            .and_then(|images| {
                images
                    .iter()
                    .rev()
                    .find_map(|image| image.get("#text").and_then(Value::as_str))
                    .filter(|url| !url.is_empty())
                    .map(ToOwned::to_owned)
            });
        track.cache_status = CacheStatus::Metadata;
        track.codec = None;
        track.bitrate_kbps = None;
        out.push(track);
    }
    out
}

#[derive(Clone)]
pub struct ListenBrainzClient {
    network: NetworkClient,
    token: String,
    base_url: String,
}

impl ListenBrainzClient {
    pub fn new(network: NetworkClient, token: impl Into<String>) -> Self {
        Self {
            network,
            token: token.into(),
            base_url: LISTENBRAINZ_DEFAULT_BASE_URL.to_string(),
        }
    }

    pub fn with_base_url(mut self, base_url: impl Into<String>) -> Self {
        self.base_url = base_url.into().trim_end_matches('/').to_string();
        self
    }

    fn ensure_token(&self) -> Result<(), TrackerError> {
        if self.token.trim().is_empty() {
            return Err(TrackerError::Config(
                "ListenBrainz token is required".into(),
            ));
        }
        Ok(())
    }

    fn auth_header(&self) -> String {
        format!("Token {}", self.token.trim())
    }

    /// Validates the user token and returns the ListenBrainz username.
    pub async fn validate_token(&self) -> Result<String, TrackerError> {
        self.ensure_token()?;
        let url = format!("{}/1/validate-token", self.base_url);
        let (client, _) = self
            .network
            .client_for_url(&url)
            .map_err(|err| TrackerError::Network(err.to_string()))?;
        let response = client
            .get(&url)
            .header(reqwest::header::USER_AGENT, USER_AGENT)
            .header(reqwest::header::AUTHORIZATION, self.auth_header())
            .timeout(TIMEOUT)
            .send()
            .await
            .map_err(|err| TrackerError::Network(err.to_string()))?;
        let status = response.status();
        let text = response
            .text()
            .await
            .map_err(|err| TrackerError::Network(err.to_string()))?;
        if !status.is_success() {
            return Err(TrackerError::Http {
                status: status.as_u16(),
                body: truncate(&text),
            });
        }
        let value: Value = serde_json::from_str(&text)
            .map_err(|err| TrackerError::Parse(format!("ListenBrainz JSON: {err}")))?;
        if value.get("valid").and_then(Value::as_bool) != Some(true) {
            return Err(TrackerError::Api {
                code: 401,
                message: "ListenBrainz token is invalid".into(),
            });
        }
        value
            .get("user_name")
            .and_then(Value::as_str)
            .filter(|name| !name.is_empty())
            .map(ToOwned::to_owned)
            .ok_or_else(|| TrackerError::Parse("ListenBrainz user_name is missing".into()))
    }

    fn payload_for(listen_type: &str, items: &[(ScrobbleTrack, Option<i64>)]) -> Value {
        let payload: Vec<Value> = items
            .iter()
            .map(|(track, timestamp)| {
                let mut metadata = serde_json::Map::new();
                metadata.insert("artist_name".into(), json!(track.artist.trim()));
                metadata.insert("track_name".into(), json!(track.track.trim()));
                if let Some(album) = track
                    .album
                    .as_ref()
                    .filter(|album| !album.trim().is_empty())
                {
                    metadata.insert("release_name".into(), json!(album.trim()));
                }
                let mut additional = serde_json::Map::new();
                if let Some(duration_ms) = track.duration_ms.filter(|value| *value > 0) {
                    additional.insert("duration_ms".into(), json!(duration_ms));
                }
                additional.insert("media_player".into(), json!("OmniMusic"));
                additional.insert("submission_client".into(), json!("OmniMusic"));
                additional.insert(
                    "submission_client_version".into(),
                    json!(env!("CARGO_PKG_VERSION")),
                );
                metadata.insert("additional_info".into(), Value::Object(additional));
                let mut listen = serde_json::Map::new();
                listen.insert("track_metadata".into(), Value::Object(metadata));
                if let Some(timestamp) = timestamp {
                    listen.insert("listened_at".into(), json!(timestamp));
                }
                Value::Object(listen)
            })
            .collect();
        json!({ "listen_type": listen_type, "payload": payload })
    }

    async fn submit(&self, body: &Value) -> Result<(), TrackerError> {
        self.ensure_token()?;
        let url = format!("{}/1/submit-listens", self.base_url);
        let (client, _) = self
            .network
            .client_for_url(&url)
            .map_err(|err| TrackerError::Network(err.to_string()))?;
        let response = client
            .post(&url)
            .header(reqwest::header::USER_AGENT, USER_AGENT)
            .header(reqwest::header::AUTHORIZATION, self.auth_header())
            .header(reqwest::header::CONTENT_TYPE, "application/json")
            .timeout(TIMEOUT)
            .json(body)
            .send()
            .await
            .map_err(|err| TrackerError::Network(err.to_string()))?;
        let status = response.status();
        let text = response
            .text()
            .await
            .map_err(|err| TrackerError::Network(err.to_string()))?;
        if !status.is_success() {
            return Err(TrackerError::Http {
                status: status.as_u16(),
                body: truncate(&text),
            });
        }
        if !text.trim().is_empty() {
            if let Ok(value) = serde_json::from_str::<Value>(&text) {
                if value.get("status").and_then(Value::as_str) == Some("error") {
                    return Err(TrackerError::Api {
                        code: status.as_u16() as i64,
                        message: value
                            .get("error")
                            .and_then(Value::as_str)
                            .unwrap_or("ListenBrainz rejected the listen")
                            .to_string(),
                    });
                }
            }
        }
        Ok(())
    }

    /// Reports the currently playing track (`playing_now`).
    pub async fn playing_now(&self, track: &ScrobbleTrack) -> Result<(), TrackerError> {
        track.validate()?;
        let body = Self::payload_for("playing_now", &[(track.clone(), None)]);
        self.submit(&body).await
    }

    /// Submits a single completed listen.
    pub async fn scrobble(
        &self,
        track: &ScrobbleTrack,
        timestamp: i64,
    ) -> Result<(), TrackerError> {
        track.validate()?;
        let body = Self::payload_for("single", &[(track.clone(), Some(timestamp.max(0)))]);
        self.submit(&body).await
    }

    /// Submits a batch of completed listens using `listen_type=import` (offline queue flush).
    pub async fn submit_batch(&self, items: &[(ScrobbleTrack, i64)]) -> Result<(), TrackerError> {
        if items.is_empty() {
            return Ok(());
        }
        for (track, _) in items {
            track.validate()?;
        }
        let owned: Vec<(ScrobbleTrack, Option<i64>)> = items
            .iter()
            .map(|(track, timestamp)| (track.clone(), Some((*timestamp).max(0))))
            .collect();
        let body = Self::payload_for("import", &owned);
        self.submit(&body).await
    }
}

fn truncate(text: &str) -> String {
    text.chars().take(300).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Mutex};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    use core_models::VpnMode;
    use network::SplitRouter;

    fn client() -> NetworkClient {
        NetworkClient::new(
            VpnMode::DirectOnly,
            None,
            SplitRouter::default(),
            "OmniMusic/test",
        )
        .unwrap()
    }

    fn find_subslice(haystack: &[u8], needle: &[u8]) -> Option<usize> {
        haystack
            .windows(needle.len())
            .position(|window| window == needle)
    }

    async fn spawn_server(
        responses: Vec<(u16, String)>,
    ) -> (String, Arc<Mutex<Vec<String>>>, tokio::task::JoinHandle<()>) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let seen = Arc::new(Mutex::new(Vec::<String>::new()));
        let seen_clone = seen.clone();
        let handle = tokio::spawn(async move {
            for (status, body) in responses {
                let (mut socket, _) = listener.accept().await.unwrap();
                let mut buf = Vec::new();
                let mut tmp = [0u8; 4096];
                let header_end = loop {
                    let n = socket.read(&mut tmp).await.unwrap();
                    if n == 0 {
                        break None;
                    }
                    buf.extend_from_slice(&tmp[..n]);
                    if let Some(pos) = find_subslice(&buf, b"\r\n\r\n") {
                        break Some(pos);
                    }
                };
                let Some(pos) = header_end else { continue };
                let head = String::from_utf8_lossy(&buf[..pos]).to_string();
                let content_length = head
                    .lines()
                    .find_map(|line| {
                        let (key, value) = line.split_once(':')?;
                        key.eq_ignore_ascii_case("content-length")
                            .then(|| value.trim().parse::<usize>().ok())
                            .flatten()
                    })
                    .unwrap_or(0);
                while buf.len() < pos + 4 + content_length {
                    let n = socket.read(&mut tmp).await.unwrap();
                    if n == 0 {
                        break;
                    }
                    buf.extend_from_slice(&tmp[..n]);
                }
                let request = String::from_utf8_lossy(&buf).to_string();
                seen_clone.lock().unwrap().push(request);
                let response = format!(
                    "HTTP/1.1 {status} X\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(response.as_bytes()).await;
                let _ = socket.shutdown().await;
            }
        });
        (format!("http://{addr}"), seen, handle)
    }

    #[test]
    fn lastfm_signature_matches_known_md5_vector() {
        let params = vec![
            ("method".into(), "auth.getMobileSession".into()),
            ("username".into(), "user".into()),
            ("password".into(), "secret".into()),
            ("api_key".into(), "abc".into()),
            ("format".into(), "json".into()),
        ];
        assert_eq!(
            lastfm_signature(&params, "shh"),
            "85bddcfff22d3cda275d5d04f049de85"
        );
    }

    #[test]
    fn lastfm_signature_is_key_order_independent_and_excludes_format() {
        let a = vec![
            ("b".into(), "2".into()),
            ("a".into(), "1".into()),
            ("format".into(), "json".into()),
        ];
        let b = vec![
            ("format".into(), "xml".into()),
            ("a".into(), "1".into()),
            ("b".into(), "2".into()),
        ];
        assert_eq!(lastfm_signature(&a, "s"), lastfm_signature(&b, "s"));
    }

    #[test]
    fn similar_tracks_parse_into_canonical_tracks() {
        let value = json!({
            "similartracks": {
                "track": [
                    {
                        "name": "One More Time",
                        "duration": 320,
                        "mbid": "b3e4f1",
                        "artist": {"name": "Daft Punk"},
                        "image": [{"#text": "https://img/small.jpg", "size": "small"}, {"#text": "https://img/large.jpg", "size": "large"}]
                    },
                    {
                        "name": "Digital Love",
                        "duration": "301",
                        "artist": {"name": "Daft Punk"}
                    }
                ]
            }
        });
        let tracks = parse_similar_tracks(&value);
        assert_eq!(tracks.len(), 2);
        assert_eq!(tracks[0].id, "lastfm:b3e4f1");
        assert_eq!(tracks[0].title, "One More Time");
        assert_eq!(tracks[0].artists, vec!["Daft Punk".to_string()]);
        assert_eq!(tracks[0].duration_ms, 320_000);
        assert_eq!(
            tracks[0].cover_url.as_deref(),
            Some("https://img/large.jpg")
        );
        assert_eq!(
            tracks[0].source_hints.get("lastfm").map(String::as_str),
            Some("b3e4f1")
        );
        assert!(tracks[1].id.starts_with("lastfm:"));
        assert_eq!(tracks[1].duration_ms, 301_000);
    }

    #[tokio::test]
    async fn lastfm_auth_and_scrobble_send_signed_form() {
        let (base, seen, handle) = spawn_server(vec![
            (
                200,
                json!({"session": {"key": "session-123", "name": "alice"}}).to_string(),
            ),
            (
                200,
                json!({"scrobbles": {"@attr": {"accepted": 1}}}).to_string(),
            ),
        ])
        .await;
        let client = LastFmClient::new(client(), "key", "secret").with_base_url(&base);
        let session = client.auth_mobile_session("alice", "pass").await.unwrap();
        assert_eq!(session, "session-123");

        let track = ScrobbleTrack::new("Daft Punk", "One More Time")
            .with_album(Some("Discovery".into()))
            .with_duration_ms(Some(320_000));
        client
            .scrobble("session-123", &track, 1_700_000_000)
            .await
            .unwrap();
        handle.await.unwrap();

        let requests = seen.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert!(requests[0].contains("method=auth.getMobileSession"));
        assert!(requests[0].contains("api_sig="));
        assert!(requests[1].contains("method=track.scrobble"));
        assert!(requests[1].contains("timestamp=1700000000"));
        assert!(requests[1].contains("duration=320"));
        assert!(requests[1].contains("sk=session-123"));
        assert!(requests[1].contains("api_sig="));
    }

    #[tokio::test]
    async fn lastfm_api_error_is_reported() {
        let (base, _seen, handle) = spawn_server(vec![(
            200,
            json!({"error": 9, "message": "Invalid session key"}).to_string(),
        )])
        .await;
        let client = LastFmClient::new(client(), "key", "secret").with_base_url(&base);
        let err = client
            .update_now_playing("bad-key", &ScrobbleTrack::new("A", "B"))
            .await
            .unwrap_err();
        assert!(matches!(err, TrackerError::Api { code: 9, .. }));
        handle.await.unwrap();
    }

    #[tokio::test]
    async fn listenbrainz_validate_playing_now_and_scrobble() {
        let (base, seen, handle) = spawn_server(vec![
            (
                200,
                json!({"code": 200, "message": "Token valid.", "valid": true, "user_name": "alice"}).to_string(),
            ),
            (200, json!({"status": "ok"}).to_string()),
            (200, json!({"status": "ok"}).to_string()),
        ])
        .await;
        let client = ListenBrainzClient::new(client(), "token-1").with_base_url(&base);
        assert_eq!(client.validate_token().await.unwrap(), "alice");

        let track = ScrobbleTrack::new("Daft Punk", "One More Time")
            .with_album(Some("Discovery".into()))
            .with_duration_ms(Some(320_000));
        client.playing_now(&track).await.unwrap();
        client.scrobble(&track, 1_700_000_001).await.unwrap();
        handle.await.unwrap();

        let requests = seen.lock().unwrap();
        assert_eq!(requests.len(), 3);
        assert!(requests[0].starts_with("GET /1/validate-token"));
        assert!(requests[0]
            .to_ascii_lowercase()
            .contains("authorization: token token-1"));
        assert!(requests[1].starts_with("POST /1/submit-listens"));
        assert!(requests[1].contains("\"listen_type\":\"playing_now\""));
        assert!(!requests[1].contains("listened_at"));
        assert!(requests[2].contains("\"listen_type\":\"single\""));
        assert!(requests[2].contains("\"listened_at\":1700000001"));
        assert!(requests[2].contains("\"release_name\":\"Discovery\""));
        assert!(requests[2].contains("\"duration_ms\":320000"));
    }

    #[tokio::test]
    async fn listenbrainz_batch_uses_import_payload() {
        let (base, seen, handle) = spawn_server(vec![(200, "{}".to_string())]).await;
        let client = ListenBrainzClient::new(client(), "token-2").with_base_url(&base);
        let tracks = vec![
            (ScrobbleTrack::new("A", "One"), 100),
            (ScrobbleTrack::new("B", "Two"), 200),
        ];
        client.submit_batch(&tracks).await.unwrap();
        handle.await.unwrap();
        let requests = seen.lock().unwrap();
        assert!(requests[0].contains("\"listen_type\":\"import\""));
        assert!(requests[0].contains("\"listened_at\":100"));
        assert!(requests[0].contains("\"listened_at\":200"));
    }

    #[test]
    fn metadata_rules_clean_title_artist_and_featuring() {
        let rules = json!({
            "rules": [
                {"field": "title", "pattern": "(?i)\\s*\\((remastered|official audio)\\)", "replacement": ""},
                {"field": "both", "pattern": "\\s+", "replacement": " "}
            ],
            "strip_featuring": true,
            "first_artist": true
        })
        .to_string();
        let cleaned = clean_scrobble_metadata(
            "Daft Punk, Pharrell Williams & Nile Rodgers",
            "Get Lucky (feat. Pharrell Williams) (Remastered)",
            &rules,
        )
        .unwrap();
        assert_eq!(cleaned.artist, "Daft Punk");
        assert_eq!(cleaned.title, "Get Lucky");
    }

    #[test]
    fn metadata_rules_accept_array_and_keep_original_on_empty() {
        let rules = json!([
            {"pattern": "\\s*-\\s*Single$", "field": "title", "replacement": ""}
        ])
        .to_string();
        let cleaned = clean_scrobble_metadata("Artist", "Song - Single", &rules).unwrap();
        assert_eq!(cleaned.title, "Song");
        assert_eq!(cleaned.artist, "Artist");

        let unchanged = clean_scrobble_metadata(" Artist ", " Title ", "").unwrap();
        assert_eq!(unchanged.artist, "Artist");
        assert_eq!(unchanged.title, "Title");
    }

    #[test]
    fn metadata_rules_reject_invalid_regex_and_field() {
        let invalid = json!([{"pattern": "(", "field": "title"}]).to_string();
        assert!(matches!(
            clean_scrobble_metadata("A", "B", &invalid),
            Err(TrackerError::Config(_))
        ));
        let bad_field = json!([{"pattern": "a", "field": "album"}]).to_string();
        assert!(matches!(
            clean_scrobble_metadata("A", "B", &bad_field),
            Err(TrackerError::Config(_))
        ));
    }
}
