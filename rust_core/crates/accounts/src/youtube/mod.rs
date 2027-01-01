//! YouTube Music account client (optional): cookie-header authentication using SAPISIDHASH,
//! InnerTube profile, liked songs, playlists, playlist tracks, history and like/unlike actions.
//!
//! Ported from `reference/Free-Music-Player/Sources/Muzify/Core/{YTAccount.swift,YTSync.swift,
//! YTMusic.swift}` and the `donors/YumaPlayer` InnerTube library helpers. Only the `WEB_REMIX`
//! web client context is used, matching `sources::ytm`.

mod auth;
mod parse;

use std::collections::{HashSet, VecDeque};
use std::fmt;

use core_models::{public_keys, CanonicalTrack};
use network::NetworkClient;
use reqwest::Method;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::http::{self, header};
use crate::util::{build_url, now_unix_secs};

pub use auth::{
    cookie_value, sapisid_hash, validate_cookie, youtube_auth_headers, youtube_authorization,
    YOUTUBE_MUSIC_ORIGIN,
};

use parse::{
    all_values, extract_continuation_token, parse_account_menu_profile, parse_row_track,
    parse_two_row_item, TwoRowItem,
};

const WEB_REMIX_CLIENT_VERSION: &str = "1.20260707.12.00";
const YT_BROWSER_USER_AGENT: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const MAX_BROWSE_PAGES: usize = 80;
const LIKE_ENDPOINT: &str = "like/like";
const UNLIKE_ENDPOINT: &str = "like/removelike";
const LIKED_SONGS_BROWSE_ID: &str = "FEmusic_liked_videos";
const LIBRARY_PLAYLISTS_BROWSE_ID: &str = "FEmusic_liked_playlists";
const HISTORY_BROWSE_ID: &str = "FEmusic_history";
const MAX_FOLDERS_VISITED: usize = 64;

/// Signed-in YouTube account profile from `account/account_menu`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct YtProfile {
    pub name: String,
    #[serde(default)]
    pub photo_url: Option<String>,
}

/// Playlist entry from the YouTube Music library.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct YtPlaylistInfo {
    /// Playlist id without the `VL` browse prefix.
    pub id: String,
    pub name: String,
    /// Listing subtitle (for example `Playlist • 12 songs`) when present.
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub track_count: Option<u32>,
    #[serde(default)]
    pub owner: Option<String>,
    #[serde(default)]
    pub cover_url: Option<String>,
}

/// Base URL and web origin for the InnerTube endpoints (overridable for mock-server tests).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct YtEndpoints {
    /// Base URL for `{base_url}/youtubei/v1/...`.
    pub base_url: String,
    /// Origin used in `Origin`, `X-Origin` and the SAPISIDHASH payload.
    pub origin: String,
}

impl Default for YtEndpoints {
    fn default() -> Self {
        Self {
            base_url: YOUTUBE_MUSIC_ORIGIN.to_string(),
            origin: YOUTUBE_MUSIC_ORIGIN.to_string(),
        }
    }
}

/// Stateful YouTube account client. The cookie header stays in memory and is redacted from
/// `Debug`.
pub struct YtAccountClient {
    network: NetworkClient,
    cookie: String,
    endpoints: YtEndpoints,
}

impl fmt::Debug for YtAccountClient {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("YtAccountClient")
            .field("cookie", &"<redacted>")
            .field("endpoints", &self.endpoints)
            .finish()
    }
}

impl YtAccountClient {
    /// Validates the cookie header and creates a client with the real YouTube Music endpoints.
    pub fn new(network: NetworkClient, cookie: &str) -> Result<Self, String> {
        Self::with_endpoints(network, cookie, YtEndpoints::default())
    }

    /// Creates a client with explicit endpoint overrides (tests use a local mock server).
    pub fn with_endpoints(
        network: NetworkClient,
        cookie: &str,
        endpoints: YtEndpoints,
    ) -> Result<Self, String> {
        let cookie = validate_cookie(cookie)?;
        for (name, value) in [
            ("base_url", endpoints.base_url.as_str()),
            ("origin", endpoints.origin.as_str()),
        ] {
            let parsed = url::Url::parse(value)
                .map_err(|err| format!("invalid YouTube endpoints {name}: {err}"))?;
            if parsed.scheme() != "http" && parsed.scheme() != "https" {
                return Err(format!(
                    "invalid YouTube endpoints {name}: only http/https URLs are supported"
                ));
            }
        }
        Ok(Self {
            network,
            cookie,
            endpoints,
        })
    }

    /// Configured endpoint overrides.
    pub fn endpoints(&self) -> &YtEndpoints {
        &self.endpoints
    }

    /// Account profile from `account/account_menu` (`activeAccountHeaderRenderer`).
    pub async fn profile(&self) -> Result<YtProfile, String> {
        let value = self
            .innertube_call("account/account_menu", json!({}))
            .await?;
        parse_account_menu_profile(&value)
            .ok_or_else(|| "YouTube account_menu response has no active account header".to_string())
    }

    /// Liked songs (`FEmusic_liked_videos`) with continuation paging up to `limit`.
    pub async fn liked_songs(&self, limit: usize) -> Result<Vec<CanonicalTrack>, String> {
        self.collect_browse_tracks(LIKED_SONGS_BROWSE_ID, limit)
            .await
    }

    /// Library playlists (`FEmusic_liked_playlists`), following playlist folders and
    /// continuations until `limit` playlists are collected.
    pub async fn playlists(&self, limit: usize) -> Result<Vec<YtPlaylistInfo>, String> {
        if limit == 0 {
            return Ok(Vec::new());
        }
        let mut out: Vec<YtPlaylistInfo> = Vec::new();
        let mut seen_ids: HashSet<String> = HashSet::new();
        let mut queue: VecDeque<String> = VecDeque::new();
        let mut visited_targets: HashSet<String> = HashSet::new();
        let mut pages_fetched = 0usize;
        visited_targets.insert(LIBRARY_PLAYLISTS_BROWSE_ID.to_string());
        queue.push_back(LIBRARY_PLAYLISTS_BROWSE_ID.to_string());

        'targets: while let Some(target) = queue.pop_front() {
            if visited_targets.len() > MAX_FOLDERS_VISITED {
                break;
            }
            let mut body = json!({ "browseId": target });
            let mut seen_tokens: HashSet<String> = HashSet::new();
            loop {
                if pages_fetched >= MAX_BROWSE_PAGES {
                    break 'targets;
                }
                let page = self.innertube_call("browse", body).await?;
                pages_fetched += 1;
                for renderer in all_values(&page, "musicTwoRowItemRenderer") {
                    match parse_two_row_item(renderer) {
                        Some(TwoRowItem::Playlist(info)) => {
                            if seen_ids.insert(info.id.clone()) {
                                out.push(info);
                                if out.len() >= limit {
                                    break 'targets;
                                }
                            }
                        }
                        Some(TwoRowItem::Folder { browse_id }) => {
                            if visited_targets.insert(browse_id.clone()) {
                                queue.push_back(browse_id);
                            }
                        }
                        None => {}
                    }
                }
                let Some(token) = extract_continuation_token(&page) else {
                    break;
                };
                if !seen_tokens.insert(token.clone()) {
                    break;
                }
                body = json!({ "continuation": token });
            }
        }
        Ok(out)
    }

    /// Tracks of a playlist (`VL<playlist_id>`), with continuation paging up to `limit`.
    pub async fn playlist_tracks(
        &self,
        playlist_id: &str,
        limit: usize,
    ) -> Result<Vec<CanonicalTrack>, String> {
        let browse_id = playlist_browse_id(playlist_id)?;
        self.collect_browse_tracks(&browse_id, limit).await
    }

    /// Recently played history (`FEmusic_history`), with continuation paging up to `limit`.
    pub async fn history(&self, limit: usize) -> Result<Vec<CanonicalTrack>, String> {
        self.collect_browse_tracks(HISTORY_BROWSE_ID, limit).await
    }

    /// Likes (`liked = true` → `like/like`) or removes the like (`like/removelike`) for a video.
    /// Both endpoints are verified in `Muzify/Core/YTSync.swift` (`mergeLikes`).
    pub async fn set_liked(&self, video_id: &str, liked: bool) -> Result<(), String> {
        let id = video_id.trim();
        if id.is_empty() {
            return Err("YouTube video id is empty".to_string());
        }
        let endpoint = if liked {
            LIKE_ENDPOINT
        } else {
            UNLIKE_ENDPOINT
        };
        let body = json!({ "target": { "videoId": id } });
        let _ = self.innertube_call(endpoint, body).await?;
        Ok(())
    }

    async fn collect_browse_tracks(
        &self,
        initial_browse_id: &str,
        limit: usize,
    ) -> Result<Vec<CanonicalTrack>, String> {
        if limit == 0 {
            return Ok(Vec::new());
        }
        let mut out: Vec<CanonicalTrack> = Vec::new();
        let mut seen_video_ids: HashSet<String> = HashSet::new();
        let mut seen_tokens: HashSet<String> = HashSet::new();
        let mut body = json!({ "browseId": initial_browse_id });
        for _ in 0..MAX_BROWSE_PAGES {
            let page = self.innertube_call("browse", body).await?;
            for row in all_values(&page, "musicResponsiveListItemRenderer") {
                let Some(track) = parse_row_track(row) else {
                    continue;
                };
                let Some(video_id) = track.source_hints.get("youtube").cloned() else {
                    continue;
                };
                if !seen_video_ids.insert(video_id) {
                    continue;
                }
                out.push(track);
                if out.len() >= limit {
                    return Ok(out);
                }
            }
            let Some(token) = extract_continuation_token(&page) else {
                break;
            };
            if !seen_tokens.insert(token.clone()) {
                break;
            }
            body = json!({ "continuation": token });
        }
        Ok(out)
    }

    async fn innertube_call(&self, endpoint: &str, body: Value) -> Result<Value, String> {
        let endpoint = endpoint.trim_matches('/');
        if endpoint.is_empty() {
            return Err("YouTube InnerTube endpoint is empty".to_string());
        }
        let mut segments: Vec<&str> = vec!["youtubei", "v1"];
        segments.extend(
            endpoint
                .split('/')
                .map(str::trim)
                .filter(|segment| !segment.is_empty()),
        );
        let key = public_keys::innertube_web_key();
        let url = build_url(
            &self.endpoints.base_url,
            &segments,
            &[("key", &key), ("prettyPrint", "false")],
        )?;
        let authorization =
            youtube_authorization(&self.cookie, &self.endpoints.origin, now_unix_secs() as i64)
                .ok_or_else(|| {
                    "YouTube cookie has no SAPISID or __Secure-3PAPISID value for authorization"
                        .to_string()
                })?;
        let payload = serde_json::to_vec(&with_context(body))
            .map_err(|err| format!("failed to encode InnerTube request: {err}"))?;
        let headers = vec![
            header("Content-Type", "application/json"),
            header("Accept", "application/json"),
            header("User-Agent", YT_BROWSER_USER_AGENT),
            header("Origin", self.endpoints.origin.clone()),
            header(
                "Referer",
                format!("{}/", self.endpoints.origin.trim_end_matches('/')),
            ),
            header("X-YouTube-Client-Name", "67"),
            header("X-YouTube-Client-Version", WEB_REMIX_CLIENT_VERSION),
            header("Cookie", self.cookie.clone()),
            header("Authorization", authorization),
            header("X-Origin", self.endpoints.origin.clone()),
            header("X-Goog-AuthUser", "0"),
        ];
        let response = http::request(&self.network, Method::POST, &url, &headers, Some(payload))
            .await
            .map_err(|err| format!("YouTube Music {endpoint} request failed: {err}"))?;
        match response.status {
            401 | 403 => {
                return Err(format!(
                "YouTube account session expired (HTTP {}): sign in again and update the cookie",
                response.status
            ))
            }
            429 => return Err("YouTube Music rate limited (HTTP 429)".to_string()),
            status if !(200..300).contains(&status) => {
                return Err(format!(
                    "YouTube Music {endpoint} HTTP {status}: {}",
                    response.snippet()
                ))
            }
            _ => {}
        }
        if response.body.iter().all(u8::is_ascii_whitespace) {
            return Ok(Value::Null);
        }
        let value = response
            .json()
            .map_err(|err| format!("YouTube Music {endpoint} returned invalid JSON: {err}"))?;
        if let Some(error) = value.get("error") {
            if !error.is_null() {
                let message = error
                    .get("message")
                    .and_then(Value::as_str)
                    .or_else(|| error.as_str())
                    .map(str::to_string)
                    .unwrap_or_else(|| crate::util::truncate_chars(&error.to_string(), 160));
                return Err(format!("YouTube Music {endpoint} error: {message}"));
            }
        }
        Ok(value)
    }
}

fn playlist_browse_id(playlist_id: &str) -> Result<String, String> {
    let trimmed = playlist_id.trim();
    if trimmed.is_empty() {
        return Err("YouTube playlist id is empty".to_string());
    }
    if let Some(rest) = trimmed.strip_prefix("VL") {
        if rest.is_empty() {
            return Err("YouTube playlist id is empty".to_string());
        }
        return Ok(trimmed.to_string());
    }
    Ok(format!("VL{trimmed}"))
}

fn with_context(body: Value) -> Value {
    let mut body = match body {
        Value::Object(map) => Value::Object(map),
        _ => json!({}),
    };
    if let Some(object) = body.as_object_mut() {
        object.insert(
            "context".to_string(),
            json!({ "client": web_remix_client_context() }),
        );
    }
    body
}

fn web_remix_client_context() -> Value {
    json!({
        "clientName": "WEB_REMIX",
        "clientVersion": WEB_REMIX_CLIENT_VERSION,
        "hl": "en",
        "gl": "US",
        "browserName": "Chrome",
        "browserVersion": "131.0.0.0",
        "osName": "Windows",
        "osVersion": "10.0",
        "platform": "DESKTOP"
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn playlist_browse_id_normalizes_ids() {
        assert_eq!(playlist_browse_id("PL123").as_deref(), Ok("VLPL123"));
        assert_eq!(playlist_browse_id(" VLPL123 ").as_deref(), Ok("VLPL123"));
        assert_eq!(playlist_browse_id("LM").as_deref(), Ok("VLLM"));
        assert!(playlist_browse_id("").is_err());
        assert!(playlist_browse_id("VL").is_err());
    }

    #[test]
    fn with_context_injects_web_remix_client() {
        let value = with_context(json!({ "browseId": "FEmusic_liked_videos" }));
        assert_eq!(
            value
                .pointer("/context/client/clientName")
                .and_then(Value::as_str),
            Some("WEB_REMIX")
        );
        assert_eq!(
            value
                .pointer("/context/client/clientVersion")
                .and_then(Value::as_str),
            Some(WEB_REMIX_CLIENT_VERSION)
        );
        assert_eq!(
            value.get("browseId").and_then(Value::as_str),
            Some("FEmusic_liked_videos")
        );
    }

    #[test]
    fn endpoints_validation_rejects_non_http_schemes() {
        let network = test_network();
        let err = YtAccountClient::with_endpoints(
            network.clone(),
            "SAPISID=value",
            YtEndpoints {
                base_url: "ftp://music.youtube.com".to_string(),
                origin: YOUTUBE_MUSIC_ORIGIN.to_string(),
            },
        )
        .expect_err("ftp base url must fail");
        assert!(err.contains("base_url"), "{err}");
        let err =
            YtAccountClient::with_endpoints(network, "SID=missing-sapisid", YtEndpoints::default())
                .expect_err("missing SAPISID must fail");
        assert!(err.contains("SAPISID"), "{err}");
    }

    fn test_network() -> NetworkClient {
        NetworkClient::new(
            core_models::VpnMode::DirectOnly,
            None,
            network::SplitRouter::default(),
            "OmniMusic/test",
        )
        .expect("test network client")
    }
}
