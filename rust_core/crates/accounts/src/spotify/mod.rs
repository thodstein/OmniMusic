//! Spotify account client (optional): web-player token from an `sp_dc` cookie + community TOTP
//! secret, profile, liked songs, playlists, recommendations, Canvas and color-lyrics.
//!
//! Ported from `reference/Spotui/spotify/src/main/kotlin/com/metrolist/spotify/` (`SpotifyAuth.kt`,
//! `Spotify.kt`, `SpotifyHashProvider.kt`, `SpotifyCanvas.kt` and `models/`). All endpoints are
//! overridable through [`SpotifyEndpoints`] so tests run against a local mock server.

pub mod canvas;
mod models;
pub mod totp;

use std::collections::hash_map::DefaultHasher;
use std::collections::HashMap;
use std::fmt;
use std::hash::{Hash, Hasher};
use std::sync::{Mutex, OnceLock};

use core_models::CanonicalTrack;
use network::NetworkClient;
use reqwest::Method;
use serde_json::{json, Value};

use crate::http::{self, header};
use crate::util::{build_url, json_i64, json_non_empty_str, json_u64, now_ms};

pub use canvas::{decode_first_canvas_url, encode_canvas_request};
pub use models::{
    SpotifyLyricLine, SpotifyLyrics, SpotifyPlaylistInfo, SpotifyProfile, SpotifySession,
};
pub use totp::{base32_decode, generate_totp};

const SPOTIFY_USER_AGENT: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const SPOTIFY_WEB_ORIGIN: &str = "https://open.spotify.com";
const MAX_PAGE_SIZE: usize = 50;
const MAX_PAGINATION_PAGES: usize = 100;
const NUANCE_TTL_MS: i64 = 6 * 60 * 60 * 1000;
const TOKEN_EXPIRY_MARGIN_MS: i64 = 60_000;

// Persisted-query hashes from Spotui `SpotifyHashProvider.kt`.
const HASH_PROFILE_ATTRIBUTES: &str =
    "53bcb064f6cd18c23f752bc324a791194d20df612d8e1239c735144ab0399ced";
const HASH_LIBRARY_V3: &str = "973e511ca44261fda7eebac8b653155e7caee3675abb4fb110cc1b8c78b091c3";
const HASH_FETCH_PLAYLIST: &str =
    "346811f856fb0b7e4f6c59f8ebea78dd081c6e2fb01b77c954b26259d5fc6763";
const HASH_FETCH_LIBRARY_TRACKS: &str =
    "087278b20b743578a6262c2b0b4bcd20d879c503cc359a2285baf083ef944240";
const HASH_ADD_TO_LIBRARY: &str =
    "7c5a69420e2bfae3da5cc4e14cbc8bb3f6090f80afc00ffc179177f19be3f33d";
const HASH_REMOVE_FROM_LIBRARY: &str = HASH_ADD_TO_LIBRARY;
const HASH_CANVAS: &str = "575138ab27cd5c1b3e54da54d0a7cc8d85485402de26340c2145f0f6bb5e7a9f";

/// Endpoint URLs used by [`SpotifyClient`]. The defaults are the real Spotify endpoints; tests
/// point every field at a local mock server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SpotifyEndpoints {
    /// Community gist with the rotating TOTP secret (`{ "files": { ...: { "content": "[{s,v}]" } } }`).
    pub gist: String,
    /// Spotify server-time endpoint (`{"serverTime": <unix seconds>}`).
    pub server_time: String,
    /// Token endpoint without the query string (`?reason=transport&productType=web-player&...`).
    pub token: String,
    /// Base URL of the public REST API (for example `https://api.spotify.com/v1`).
    pub api_base: String,
    /// GraphQL pathfinder endpoint (`api-partner.spotify.com/pathfinder/v2/query`).
    pub gql: String,
    /// `canvaz-cache` protobuf endpoint.
    pub canvas: String,
    /// Color-lyrics base URL (`.../color-lyrics/v2/track`, `/{track_id}` is appended).
    pub lyrics: String,
}

impl Default for SpotifyEndpoints {
    fn default() -> Self {
        Self {
            gist: "https://api.github.com/gists/22ed9c6ba463899e933427f7de1f0eef".to_string(),
            server_time: format!("{SPOTIFY_WEB_ORIGIN}/api/server-time"),
            token: format!("{SPOTIFY_WEB_ORIGIN}/api/token"),
            api_base: "https://api.spotify.com/v1".to_string(),
            gql: "https://api-partner.spotify.com/pathfinder/v2/query".to_string(),
            canvas: "https://spclient.wg.spotify.com/canvaz-cache/v0/canvases".to_string(),
            lyrics: "https://spclient.wg.spotify.com/color-lyrics/v2/track".to_string(),
        }
    }
}

#[derive(Clone)]
struct CachedToken {
    access_token: String,
    expires_at_ms: i64,
}

impl fmt::Debug for CachedToken {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("CachedToken")
            .field("access_token", &"<redacted>")
            .field("expires_at_ms", &self.expires_at_ms)
            .finish()
    }
}

#[derive(Clone)]
struct CachedNuance {
    secret: String,
    version: u32,
    fetched_at_ms: i64,
}

impl fmt::Debug for CachedNuance {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("CachedNuance")
            .field("secret", &"<redacted>")
            .field("version", &self.version)
            .field("fetched_at_ms", &self.fetched_at_ms)
            .finish()
    }
}

/// Key of the process-wide Spotify auth cache.
///
/// Both fields are hashes of the `sp_dc` / `sp_key` cookie pair, so raw credentials never sit in
/// the shared map and never reach `Debug` output. `sp_dc` is hashed separately only so
/// [`clear_spotify_auth_cache_for`] can drop every `sp_key` variant of one account.
#[derive(Clone, Copy, PartialEq, Eq, Hash)]
struct AuthCacheKey {
    credentials: u64,
    sp_dc: u64,
}

impl fmt::Debug for AuthCacheKey {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str("AuthCacheKey(<redacted>)")
    }
}

fn hash_secret(value: &str) -> u64 {
    let mut hasher = DefaultHasher::new();
    value.hash(&mut hasher);
    hasher.finish()
}

fn auth_cache_key(sp_dc: &str, sp_key: Option<&str>) -> AuthCacheKey {
    let mut hasher = DefaultHasher::new();
    sp_dc.hash(&mut hasher);
    match sp_key {
        Some(sp_key) => {
            1u8.hash(&mut hasher);
            sp_key.hash(&mut hasher);
        }
        None => 2u8.hash(&mut hasher),
    }
    AuthCacheKey {
        credentials: hasher.finish(),
        sp_dc: hash_secret(sp_dc),
    }
}

#[derive(Debug, Clone, Default)]
struct SharedAuthEntry {
    nuance: Option<CachedNuance>,
    token: Option<CachedToken>,
}

#[derive(Debug, Default)]
struct SharedAuthCache {
    entries: HashMap<AuthCacheKey, SharedAuthEntry>,
}

impl SharedAuthCache {
    fn drop_empty(&mut self) {
        self.entries
            .retain(|_, entry| entry.nuance.is_some() || entry.token.is_some());
    }
}

fn shared_auth_cache() -> &'static Mutex<SharedAuthCache> {
    static CACHE: OnceLock<Mutex<SharedAuthCache>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(SharedAuthCache::default()))
}

/// Drops every cached Spotify TOTP secret and access token for all credential pairs.
///
/// Call this whenever the Spotify credentials change or are cleared (login with different
/// cookies, `accounts_configure`, logout) so a cached session can never outlive its cookie pair.
pub fn clear_spotify_auth_cache() {
    let mut cache = shared_auth_cache()
        .lock()
        .unwrap_or_else(|err| err.into_inner());
    cache.entries.clear();
}

/// Drops the cached Spotify auth state of one `sp_dc` cookie (all `sp_key` variants).
pub fn clear_spotify_auth_cache_for(sp_dc: &str) {
    let dc_hash = hash_secret(sp_dc.trim());
    let mut cache = shared_auth_cache()
        .lock()
        .unwrap_or_else(|err| err.into_inner());
    cache.entries.retain(|key, _| key.sp_dc != dc_hash);
}

fn token_is_fresh(token: &CachedToken) -> bool {
    !token.access_token.is_empty()
        && token.expires_at_ms > now_ms().saturating_add(TOKEN_EXPIRY_MARGIN_MS)
}

fn nuance_is_fresh(nuance: &CachedNuance) -> bool {
    now_ms().saturating_sub(nuance.fetched_at_ms) < NUANCE_TTL_MS
}

fn session_from_cached(token: &CachedToken) -> SpotifySession {
    SpotifySession {
        access_token: token.access_token.clone(),
        expires_at_ms: token.expires_at_ms,
        is_anonymous: false,
        client_id: String::new(),
    }
}

/// Stateful Spotify account client.
///
/// The `sp_dc` / `sp_key` cookies and the cached access token stay in memory; `Debug` prints
/// `<redacted>` instead of every secret.
///
/// Clients built with [`SpotifyClient::new`] (the real Spotify endpoints) additionally share the
/// TOTP secret (`nuance`) and access token through a process-wide cache keyed by the credential
/// pair, so short-lived clients created per call (Canvas/lyrics, library browsing) do not hit the
/// GitHub gist, the server-time endpoint and the token endpoint on every call. Clients built with
/// [`SpotifyClient::with_endpoints`] keep that shared cache disabled unless
/// [`SpotifyClient::with_shared_auth_cache`] enables it.
pub struct SpotifyClient {
    network: NetworkClient,
    sp_dc: String,
    sp_key: Option<String>,
    token: tokio::sync::Mutex<Option<CachedToken>>,
    nuance: Mutex<Option<CachedNuance>>,
    endpoints: SpotifyEndpoints,
    shared_cache: bool,
}

impl fmt::Debug for SpotifyClient {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("SpotifyClient")
            .field("sp_dc", &"<redacted>")
            .field("sp_key", &self.sp_key.as_ref().map(|_| "<redacted>"))
            .field("has_cached_token", &self.token_blocking_present())
            .field("shared_auth_cache", &self.shared_cache)
            .field("endpoints", &self.endpoints)
            .finish()
    }
}

impl SpotifyClient {
    /// Creates a client with the real Spotify endpoints and the process-wide auth cache enabled.
    /// No network request is made until a method (or [`SpotifyClient::ensure_token`]) needs a
    /// token.
    pub async fn new(network: NetworkClient, sp_dc: &str, sp_key: Option<&str>) -> Self {
        Self::with_endpoints(network, sp_dc, sp_key, SpotifyEndpoints::default())
            .with_shared_auth_cache(true)
    }

    /// Creates a client with explicit endpoint overrides (used by mock-server tests). The
    /// process-wide auth cache is **disabled** by default; chain
    /// [`SpotifyClient::with_shared_auth_cache`] to opt in.
    pub fn with_endpoints(
        network: NetworkClient,
        sp_dc: &str,
        sp_key: Option<&str>,
        endpoints: SpotifyEndpoints,
    ) -> Self {
        Self {
            network,
            sp_dc: sp_dc.trim().to_string(),
            sp_key: sp_key
                .map(str::trim)
                .filter(|value| !value.is_empty())
                .map(str::to_string),
            token: tokio::sync::Mutex::new(None),
            nuance: Mutex::new(None),
            endpoints,
            shared_cache: false,
        }
    }

    /// Enables or disables the process-wide (credential-keyed) auth cache for this client.
    ///
    /// Only clients that talk to the real Spotify endpoints should enable it; the cache key does
    /// not include the endpoints, so a mock-server client must opt in explicitly (tests do).
    pub fn with_shared_auth_cache(mut self, enabled: bool) -> Self {
        self.shared_cache = enabled;
        self
    }

    /// Configured endpoint URLs.
    pub fn endpoints(&self) -> &SpotifyEndpoints {
        &self.endpoints
    }

    fn shared_auth_key(&self) -> AuthCacheKey {
        auth_cache_key(&self.sp_dc, self.sp_key.as_deref())
    }

    fn token_blocking_present(&self) -> bool {
        self.token
            .try_lock()
            .map(|guard| guard.is_some())
            .unwrap_or(true)
    }

    /// Returns a valid web-player access token, fetching a new one (TOTP + sp_dc cookie) when
    /// the cached token is missing or within 60 seconds of expiry. With the shared cache enabled
    /// a valid token cached by any other client with the same credentials is reused first.
    pub async fn ensure_token(&self) -> Result<String, String> {
        Ok(self.ensure_session().await?.access_token)
    }

    async fn ensure_session(&self) -> Result<SpotifySession, String> {
        let mut guard = self.token.lock().await;
        if let Some(cached) = guard.as_ref() {
            if token_is_fresh(cached) {
                return Ok(session_from_cached(cached));
            }
        }
        if self.shared_cache {
            if let Some(cached) = self.shared_cached_token() {
                *guard = Some(cached.clone());
                return Ok(session_from_cached(&cached));
            }
        }
        let session = self.fetch_session().await?;
        // `fetch_session` already stored the token in the shared cache when enabled.
        *guard = Some(CachedToken {
            access_token: session.access_token.clone(),
            expires_at_ms: session.expires_at_ms,
        });
        Ok(session)
    }

    /// Fetches a fresh token (bypassing the token cache) while still reusing the cached TOTP
    /// secret when it is younger than 6 hours (own cache first, then the shared cache).
    pub async fn fetch_session(&self) -> Result<SpotifySession, String> {
        let sp_dc = self.sp_dc.trim();
        if sp_dc.is_empty() {
            return Err("Spotify sp_dc cookie is empty".to_string());
        }
        let result = self.fetch_session_inner(sp_dc).await;
        match &result {
            Ok(session) => {
                if self.shared_cache {
                    self.store_shared_token(&CachedToken {
                        access_token: session.access_token.clone(),
                        expires_at_ms: session.expires_at_ms,
                    });
                }
            }
            Err(_) => {
                // The TOTP secret may have rotated; force a gist refetch on the next attempt.
                self.clear_nuance();
            }
        }
        result
    }

    async fn fetch_session_inner(&self, sp_dc: &str) -> Result<SpotifySession, String> {
        let nuance = self.nuance().await?;
        let server_time_sec = self.fetch_server_time().await?;
        let totp = generate_totp(&nuance.secret, server_time_sec);
        let version = nuance.version.to_string();
        let token_url = build_url(
            &self.endpoints.token,
            &[],
            &[
                ("reason", "transport"),
                ("productType", "web-player"),
                ("totp", &totp),
                ("totpServer", &totp),
                ("totpVer", &version),
            ],
        )?;
        let cookie = match &self.sp_key {
            Some(sp_key) => format!("sp_dc={sp_dc}; sp_key={sp_key}"),
            None => format!("sp_dc={sp_dc}"),
        };
        let headers = vec![
            header("User-Agent", SPOTIFY_USER_AGENT),
            header("Accept", "application/json, text/plain, */*"),
            header("Accept-Language", "en"),
            header("Cookie", cookie),
        ];
        let response = http::request(&self.network, Method::GET, &token_url, &headers, None)
            .await
            .map_err(|err| format!("Failed to fetch Spotify token: {err}"))?;
        if !response.is_success() {
            return Err(match response.status {
                401 | 403 => format!(
                    "Spotify token endpoint rejected the session cookie (HTTP {})",
                    response.status
                ),
                status => format!("Spotify token endpoint returned HTTP {status}"),
            });
        }
        let value = response
            .json()
            .map_err(|err| format!("Invalid Spotify token response: {err}"))?;
        parse_internal_token(&value)
    }

    async fn fetch_server_time(&self) -> Result<u64, String> {
        let headers = vec![
            header("User-Agent", SPOTIFY_USER_AGENT),
            header("Accept", "application/json, text/plain, */*"),
            header("Accept-Language", "en"),
        ];
        let response = http::request(
            &self.network,
            Method::GET,
            &self.endpoints.server_time,
            &headers,
            None,
        )
        .await
        .map_err(|err| format!("Failed to fetch Spotify server time: {err}"))?;
        if !response.is_success() {
            return Err(format!(
                "Failed to fetch Spotify server time: HTTP {}",
                response.status
            ));
        }
        let value = response
            .json()
            .map_err(|err| format!("Failed to parse Spotify server time: {err}"))?;
        let seconds = json_i64(value.get("serverTime"))
            .ok_or_else(|| "Spotify server-time response has no serverTime".to_string())?;
        Ok(seconds.max(0) as u64)
    }

    async fn fetch_nuance(&self) -> Result<CachedNuance, String> {
        let headers = vec![
            header("User-Agent", SPOTIFY_USER_AGENT),
            header("Accept", "application/json"),
            header("Accept-Language", "en"),
        ];
        let response = http::request(
            &self.network,
            Method::GET,
            &self.endpoints.gist,
            &headers,
            None,
        )
        .await
        .map_err(|err| format!("Failed to fetch TOTP secret from gist: {err}"))?;
        if !response.is_success() {
            return Err(format!(
                "Failed to fetch TOTP secret from gist: HTTP {}",
                response.status
            ));
        }
        let gist = response
            .json()
            .map_err(|err| format!("Failed to parse TOTP gist: {err}"))?;
        let content = gist
            .get("files")
            .and_then(Value::as_object)
            .and_then(|files| {
                files
                    .values()
                    .find_map(|file| json_non_empty_str(file.get("content")).map(str::to_string))
            })
            .ok_or_else(|| "Spotify TOTP gist has no files".to_string())?;
        let nuances: Value = serde_json::from_str(&content)
            .map_err(|err| format!("Spotify TOTP gist content is invalid: {err}"))?;
        let entries = nuances
            .as_array()
            .ok_or_else(|| "Spotify TOTP gist content is not an array".to_string())?;
        let mut best: Option<(u32, String)> = None;
        for entry in entries {
            let Some(secret) = json_non_empty_str(entry.get("s")) else {
                continue;
            };
            let Some(version) = json_u64(entry.get("v")) else {
                continue;
            };
            let version = version.min(u32::MAX as u64) as u32;
            if best.as_ref().is_none_or(|(best_v, _)| version > *best_v) {
                best = Some((version, secret.to_string()));
            }
        }
        let (version, secret) =
            best.ok_or_else(|| "Spotify TOTP gist has no nuance data".to_string())?;
        Ok(CachedNuance {
            secret,
            version,
            fetched_at_ms: now_ms(),
        })
    }

    fn cached_nuance(&self) -> Option<CachedNuance> {
        let guard = self.nuance.lock().unwrap_or_else(|err| err.into_inner());
        guard
            .as_ref()
            .filter(|entry| nuance_is_fresh(entry))
            .cloned()
    }

    fn shared_cached_nuance(&self) -> Option<CachedNuance> {
        let cache = shared_auth_cache()
            .lock()
            .unwrap_or_else(|err| err.into_inner());
        cache
            .entries
            .get(&self.shared_auth_key())
            .and_then(|entry| entry.nuance.as_ref())
            .filter(|entry| nuance_is_fresh(entry))
            .cloned()
    }

    fn store_shared_nuance(&self, nuance: &CachedNuance) {
        let mut cache = shared_auth_cache()
            .lock()
            .unwrap_or_else(|err| err.into_inner());
        cache
            .entries
            .entry(self.shared_auth_key())
            .or_default()
            .nuance = Some(nuance.clone());
    }

    fn shared_cached_token(&self) -> Option<CachedToken> {
        let cache = shared_auth_cache()
            .lock()
            .unwrap_or_else(|err| err.into_inner());
        cache
            .entries
            .get(&self.shared_auth_key())
            .and_then(|entry| entry.token.as_ref())
            .filter(|token| token_is_fresh(token))
            .cloned()
    }

    fn store_shared_token(&self, token: &CachedToken) {
        let mut cache = shared_auth_cache()
            .lock()
            .unwrap_or_else(|err| err.into_inner());
        cache
            .entries
            .entry(self.shared_auth_key())
            .or_default()
            .token = Some(token.clone());
    }

    fn clear_shared_nuance(&self) {
        if !self.shared_cache {
            return;
        }
        let mut cache = shared_auth_cache()
            .lock()
            .unwrap_or_else(|err| err.into_inner());
        if let Some(entry) = cache.entries.get_mut(&self.shared_auth_key()) {
            entry.nuance = None;
        }
        cache.drop_empty();
    }

    async fn nuance(&self) -> Result<CachedNuance, String> {
        if let Some(cached) = self.cached_nuance() {
            return Ok(cached);
        }
        if self.shared_cache {
            if let Some(cached) = self.shared_cached_nuance() {
                let mut guard = self.nuance.lock().unwrap_or_else(|err| err.into_inner());
                *guard = Some(cached.clone());
                return Ok(cached);
            }
        }
        let fetched = self.fetch_nuance().await?;
        {
            let mut guard = self.nuance.lock().unwrap_or_else(|err| err.into_inner());
            *guard = Some(fetched.clone());
        }
        if self.shared_cache {
            self.store_shared_nuance(&fetched);
        }
        Ok(fetched)
    }

    fn clear_nuance(&self) {
        {
            let mut guard = self.nuance.lock().unwrap_or_else(|err| err.into_inner());
            *guard = None;
        }
        self.clear_shared_nuance();
    }

    // ── GraphQL / REST transport ───────────────────────────────────────────

    async fn gql_call(
        &self,
        token: &str,
        operation: &str,
        hash: &str,
        variables: Value,
    ) -> Result<Value, String> {
        let body = json!({
            "variables": variables,
            "operationName": operation,
            "extensions": {
                "persistedQuery": {
                    "version": 1,
                    "sha256Hash": hash
                }
            }
        });
        let payload = serde_json::to_vec(&body)
            .map_err(|err| format!("failed to encode GraphQL request: {err}"))?;
        let headers = vec![
            header("Authorization", format!("Bearer {token}")),
            header("Accept", "application/json"),
            header("Content-Type", "application/json; charset=UTF-8"),
            header("app-platform", "WebPlayer"),
            header("Origin", SPOTIFY_WEB_ORIGIN),
            header("Referer", format!("{SPOTIFY_WEB_ORIGIN}/")),
            header("User-Agent", SPOTIFY_USER_AGENT),
        ];
        let response = http::request(
            &self.network,
            Method::POST,
            &self.endpoints.gql,
            &headers,
            Some(payload),
        )
        .await
        .map_err(|err| format!("Spotify GraphQL {operation} request failed: {err}"))?;
        match response.status {
            401 => return Err("Spotify token expired or invalid (HTTP 401)".to_string()),
            429 => return Err("Spotify rate limited (HTTP 429)".to_string()),
            412 => {
                return Err(format!(
                    "Spotify GraphQL {operation} PersistedQueryNotFound (hash may have rotated)"
                ))
            }
            status if !(200..300).contains(&status) => {
                return Err(format!(
                    "Spotify GraphQL {operation} HTTP {status}: {}",
                    response.snippet()
                ))
            }
            _ => {}
        }
        let value = response
            .json()
            .map_err(|err| format!("Spotify GraphQL {operation} returned invalid JSON: {err}"))?;
        if let Some(errors) = value.get("errors").and_then(Value::as_array) {
            if let Some(first) = errors.first() {
                let message = first
                    .get("message")
                    .and_then(Value::as_str)
                    .unwrap_or("Unknown GraphQL error");
                if message
                    .to_ascii_lowercase()
                    .contains("persistedquerynotfound")
                {
                    return Err(format!(
                        "Spotify GraphQL {operation} PersistedQueryNotFound (hash may have rotated)"
                    ));
                }
                return Err(format!("Spotify GraphQL {operation} error: {message}"));
            }
        }
        Ok(value)
    }

    fn api_url(&self, path: &str) -> Result<String, String> {
        let segments: Vec<&str> = path
            .split('/')
            .map(str::trim)
            .filter(|segment| !segment.is_empty())
            .collect();
        build_url(&self.endpoints.api_base, &segments, &[])
    }

    fn rest_headers(token: &str) -> Vec<(String, String)> {
        vec![
            header("Authorization", format!("Bearer {token}")),
            header("Accept", "application/json"),
            header("app-platform", "WebPlayer"),
            header("Origin", SPOTIFY_WEB_ORIGIN),
            header("Referer", format!("{SPOTIFY_WEB_ORIGIN}/")),
            header("User-Agent", SPOTIFY_USER_AGENT),
        ]
    }

    async fn rest_get_url(&self, token: &str, url: &str) -> Result<Value, String> {
        let headers = Self::rest_headers(token);
        let response = http::request(&self.network, Method::GET, url, &headers, None)
            .await
            .map_err(|err| format!("Spotify REST request failed: {err}"))?;
        match response.status {
            401 => return Err("Spotify token expired or invalid (HTTP 401)".to_string()),
            429 => return Err("Spotify rate limited (HTTP 429)".to_string()),
            status if !(200..300).contains(&status) => {
                return Err(format!(
                    "Spotify REST {} HTTP {status}: {}",
                    network::redacted_url(url),
                    response.snippet()
                ))
            }
            _ => {}
        }
        response
            .json()
            .map_err(|err| format!("Spotify REST returned invalid JSON: {err}"))
    }

    // ── Public account API ────────────────────────────────────────────────

    /// Current user profile (GQL `profileAttributes`, falling back to REST `/me`).
    pub async fn profile(&self) -> Result<SpotifyProfile, String> {
        let token = self.ensure_token().await?;
        let gql_error = match self
            .gql_call(
                &token,
                "profileAttributes",
                HASH_PROFILE_ATTRIBUTES,
                json!({}),
            )
            .await
        {
            Ok(value) => match parse_profile_gql(&value) {
                Ok(profile) => return Ok(profile),
                Err(err) => err,
            },
            Err(err) => err,
        };
        let url = self.api_url("me")?;
        match self.rest_get_url(&token, &url).await {
            Ok(value) => parse_profile_rest(&value),
            Err(rest_error) => Err(format!(
                "Spotify profile failed: gql: {gql_error}; rest: {rest_error}"
            )),
        }
    }

    /// Liked songs (GQL `fetchLibraryTracks`, falling back to REST `/me/tracks`).
    pub async fn saved_tracks(&self, limit: usize) -> Result<Vec<CanonicalTrack>, String> {
        if limit == 0 {
            return Ok(Vec::new());
        }
        let token = self.ensure_token().await?;
        match self.saved_tracks_gql(&token, limit).await {
            Ok(tracks) => Ok(tracks),
            Err(gql_error) => match self.saved_tracks_rest(&token, limit).await {
                Ok(tracks) => Ok(tracks),
                Err(rest_error) => Err(format!(
                    "Spotify saved tracks failed: gql: {gql_error}; rest: {rest_error}"
                )),
            },
        }
    }

    async fn saved_tracks_gql(
        &self,
        token: &str,
        limit: usize,
    ) -> Result<Vec<CanonicalTrack>, String> {
        let mut out = Vec::new();
        let mut offset = 0usize;
        for _ in 0..MAX_PAGINATION_PAGES {
            let remaining = limit.saturating_sub(out.len());
            if remaining == 0 {
                break;
            }
            let page_size = remaining.min(MAX_PAGE_SIZE);
            let variables = json!({ "offset": offset, "limit": page_size });
            let response = self
                .gql_call(
                    token,
                    "fetchLibraryTracks",
                    HASH_FETCH_LIBRARY_TRACKS,
                    variables,
                )
                .await?;
            let tracks_data = response.pointer("/data/me/library/tracks").ok_or_else(|| {
                "Invalid fetchLibraryTracks response: missing data.me.library.tracks".to_string()
            })?;
            let total = json_u64(tracks_data.get("totalCount")).unwrap_or(0) as usize;
            let Some(items) = tracks_data.get("items").and_then(Value::as_array) else {
                break;
            };
            if items.is_empty() {
                break;
            }
            let raw_len = items.len();
            for item in items {
                let Some(track_wrapper) = item.get("track") else {
                    continue;
                };
                let Some(track_data) = track_wrapper.get("data") else {
                    continue;
                };
                let wrapper_uri = json_non_empty_str(track_wrapper.get("_uri"))
                    .or_else(|| json_non_empty_str(track_wrapper.get("uri")));
                if let Some(track) = parse_gql_track(track_data, wrapper_uri) {
                    out.push(track);
                    if out.len() >= limit {
                        return Ok(out);
                    }
                }
            }
            offset = offset.saturating_add(raw_len);
            if total > 0 && offset >= total {
                break;
            }
            if total == 0 && raw_len < page_size {
                break;
            }
        }
        Ok(out)
    }

    async fn saved_tracks_rest(
        &self,
        token: &str,
        limit: usize,
    ) -> Result<Vec<CanonicalTrack>, String> {
        let base = self.api_url("me/tracks")?;
        let mut out = Vec::new();
        let mut offset = 0usize;
        for _ in 0..MAX_PAGINATION_PAGES {
            let remaining = limit.saturating_sub(out.len());
            if remaining == 0 {
                break;
            }
            let page_size = remaining.min(MAX_PAGE_SIZE);
            let page_size_text = page_size.to_string();
            let offset_text = offset.to_string();
            let url = build_url(
                &base,
                &[],
                &[("limit", &page_size_text), ("offset", &offset_text)],
            )?;
            let value = self.rest_get_url(token, &url).await?;
            let Some(items) = value.get("items").and_then(Value::as_array) else {
                return Err("Invalid Spotify /me/tracks response: missing items".to_string());
            };
            if items.is_empty() {
                break;
            }
            let raw_len = items.len();
            for item in items {
                let Some(track_value) = item.get("track") else {
                    continue;
                };
                if let Some(track) = parse_rest_track(track_value) {
                    out.push(track);
                    if out.len() >= limit {
                        return Ok(out);
                    }
                }
            }
            let total = json_u64(value.get("total")).unwrap_or(0) as usize;
            offset = offset.saturating_add(raw_len);
            if total > 0 && offset >= total {
                break;
            }
            if raw_len < page_size {
                break;
            }
        }
        Ok(out)
    }

    /// User playlists from the library (GQL `libraryV3` flattened, falling back to REST
    /// `/me/playlists`).
    pub async fn playlists(&self, limit: usize) -> Result<Vec<SpotifyPlaylistInfo>, String> {
        if limit == 0 {
            return Ok(Vec::new());
        }
        let token = self.ensure_token().await?;
        match self.playlists_gql(&token, limit).await {
            Ok(playlists) => Ok(playlists),
            Err(gql_error) => match self.playlists_rest(&token, limit).await {
                Ok(playlists) => Ok(playlists),
                Err(rest_error) => Err(format!(
                    "Spotify playlists failed: gql: {gql_error}; rest: {rest_error}"
                )),
            },
        }
    }

    async fn playlists_gql(
        &self,
        token: &str,
        limit: usize,
    ) -> Result<Vec<SpotifyPlaylistInfo>, String> {
        let mut out: Vec<SpotifyPlaylistInfo> = Vec::new();
        let mut offset = 0usize;
        for _ in 0..MAX_PAGINATION_PAGES {
            let remaining = limit.saturating_sub(out.len());
            if remaining == 0 {
                break;
            }
            let page_size = remaining.min(MAX_PAGE_SIZE);
            let variables = json!({
                "filters": ["Playlists"],
                "order": Value::Null,
                "textFilter": "",
                "features": ["LIKED_SONGS", "YOUR_EPISODES_V2", "PRERELEASES", "EVENTS"],
                "limit": page_size,
                "offset": offset,
                "flatten": true,
                "expandedFolders": [],
                "folderUri": Value::Null,
                "includeFoldersWhenFlattening": false
            });
            let response = self
                .gql_call(token, "libraryV3", HASH_LIBRARY_V3, variables)
                .await?;
            let library = response.pointer("/data/me/libraryV3").ok_or_else(|| {
                "Invalid libraryV3 response: missing data.me.libraryV3".to_string()
            })?;
            let total = json_u64(library.get("totalCount")).unwrap_or(0) as usize;
            let Some(items) = library.get("items").and_then(Value::as_array) else {
                break;
            };
            if items.is_empty() {
                break;
            }
            let raw_len = items.len();
            for item in items {
                let Some(wrapper) = item.get("item") else {
                    continue;
                };
                let type_name = wrapper
                    .get("__typename")
                    .and_then(Value::as_str)
                    .unwrap_or("");
                if !type_name.eq_ignore_ascii_case("PlaylistResponseWrapper")
                    && !type_name.to_ascii_lowercase().contains("playlist")
                {
                    continue;
                }
                if let Some(playlist) = parse_playlist_gql(wrapper) {
                    if out.iter().any(|existing| existing.id == playlist.id) {
                        continue;
                    }
                    out.push(playlist);
                    if out.len() >= limit {
                        return Ok(out);
                    }
                }
            }
            offset = offset.saturating_add(raw_len);
            if total > 0 && offset >= total {
                break;
            }
            if total == 0 && raw_len < page_size {
                break;
            }
        }
        Ok(out)
    }

    async fn playlists_rest(
        &self,
        token: &str,
        limit: usize,
    ) -> Result<Vec<SpotifyPlaylistInfo>, String> {
        let base = self.api_url("me/playlists")?;
        let mut out = Vec::new();
        let mut offset = 0usize;
        for _ in 0..MAX_PAGINATION_PAGES {
            let remaining = limit.saturating_sub(out.len());
            if remaining == 0 {
                break;
            }
            let page_size = remaining.min(MAX_PAGE_SIZE);
            let page_size_text = page_size.to_string();
            let offset_text = offset.to_string();
            let url = build_url(
                &base,
                &[],
                &[("limit", &page_size_text), ("offset", &offset_text)],
            )?;
            let value = self.rest_get_url(token, &url).await?;
            let Some(items) = value.get("items").and_then(Value::as_array) else {
                return Err("Invalid Spotify /me/playlists response: missing items".to_string());
            };
            if items.is_empty() {
                break;
            }
            let raw_len = items.len();
            for item in items {
                if let Some(playlist) = parse_playlist_rest(item) {
                    out.push(playlist);
                    if out.len() >= limit {
                        return Ok(out);
                    }
                }
            }
            let total = json_u64(value.get("total")).unwrap_or(0) as usize;
            offset = offset.saturating_add(raw_len);
            if total > 0 && offset >= total {
                break;
            }
            if raw_len < page_size {
                break;
            }
        }
        Ok(out)
    }

    /// Tracks of one playlist (GQL `fetchPlaylist`, falling back to REST
    /// `/playlists/{id}/tracks`).
    pub async fn playlist_tracks(
        &self,
        playlist_id: &str,
        limit: usize,
    ) -> Result<Vec<CanonicalTrack>, String> {
        let id = normalize_playlist_id(playlist_id);
        if id.is_empty() {
            return Err("Spotify playlist id is empty".to_string());
        }
        if limit == 0 {
            return Ok(Vec::new());
        }
        let token = self.ensure_token().await?;
        match self.playlist_tracks_gql(&token, &id, limit).await {
            Ok(tracks) => Ok(tracks),
            Err(gql_error) => match self.playlist_tracks_rest(&token, &id, limit).await {
                Ok(tracks) => Ok(tracks),
                Err(rest_error) => Err(format!(
                    "Spotify playlist tracks failed: gql: {gql_error}; rest: {rest_error}"
                )),
            },
        }
    }

    async fn playlist_tracks_gql(
        &self,
        token: &str,
        playlist_id: &str,
        limit: usize,
    ) -> Result<Vec<CanonicalTrack>, String> {
        let mut out = Vec::new();
        let mut offset = 0usize;
        for _ in 0..MAX_PAGINATION_PAGES {
            let remaining = limit.saturating_sub(out.len());
            if remaining == 0 {
                break;
            }
            let page_size = remaining.min(MAX_PAGE_SIZE);
            let variables = json!({
                "uri": format!("spotify:playlist:{playlist_id}"),
                "offset": offset,
                "limit": page_size,
                "enableWatchFeedEntrypoint": false
            });
            let response = self
                .gql_call(token, "fetchPlaylist", HASH_FETCH_PLAYLIST, variables)
                .await?;
            let content = response
                .pointer("/data/playlistV2/content")
                .ok_or_else(|| "No content in fetchPlaylist response".to_string())?;
            let total = json_u64(content.get("totalCount")).unwrap_or(0) as usize;
            let Some(items) = content.get("items").and_then(Value::as_array) else {
                break;
            };
            if items.is_empty() {
                break;
            }
            let raw_len = items.len();
            for item in items {
                let Some(item_wrapper) = item.get("itemV2") else {
                    continue;
                };
                let Some(item_data) = item_wrapper.get("data") else {
                    continue;
                };
                let wrapper_uri = json_non_empty_str(item_wrapper.get("_uri"))
                    .or_else(|| json_non_empty_str(item_wrapper.get("uri")));
                if let Some(track) = parse_gql_track(item_data, wrapper_uri) {
                    out.push(track);
                    if out.len() >= limit {
                        return Ok(out);
                    }
                }
            }
            offset = offset.saturating_add(raw_len);
            if total > 0 && offset >= total {
                break;
            }
            if total == 0 && raw_len < page_size {
                break;
            }
        }
        Ok(out)
    }

    async fn playlist_tracks_rest(
        &self,
        token: &str,
        playlist_id: &str,
        limit: usize,
    ) -> Result<Vec<CanonicalTrack>, String> {
        let base = build_url(
            &self.endpoints.api_base,
            &["playlists", playlist_id, "tracks"],
            &[],
        )?;
        let mut out = Vec::new();
        let mut offset = 0usize;
        for _ in 0..MAX_PAGINATION_PAGES {
            let remaining = limit.saturating_sub(out.len());
            if remaining == 0 {
                break;
            }
            let page_size = remaining.min(MAX_PAGE_SIZE);
            let page_size_text = page_size.to_string();
            let offset_text = offset.to_string();
            let url = build_url(
                &base,
                &[],
                &[
                    ("limit", &page_size_text),
                    ("offset", &offset_text),
                    ("market", "from_token"),
                ],
            )?;
            let value = self.rest_get_url(token, &url).await?;
            let Some(items) = value.get("items").and_then(Value::as_array) else {
                return Err("Invalid Spotify playlist tracks response: missing items".to_string());
            };
            if items.is_empty() {
                break;
            }
            let raw_len = items.len();
            for item in items {
                let Some(track_value) = item.get("track") else {
                    continue;
                };
                if let Some(track) = parse_rest_track(track_value) {
                    out.push(track);
                    if out.len() >= limit {
                        return Ok(out);
                    }
                }
            }
            let total = json_u64(value.get("total")).unwrap_or(0) as usize;
            offset = offset.saturating_add(raw_len);
            if total > 0 && offset >= total {
                break;
            }
            if raw_len < page_size {
                break;
            }
        }
        Ok(out)
    }

    /// Track recommendations from seed tracks and/or seed artists using REST `/recommendations`.
    pub async fn recommendations(
        &self,
        seed_tracks: &[String],
        seed_artists: &[String],
        limit: usize,
    ) -> Result<Vec<CanonicalTrack>, String> {
        if limit == 0 {
            return Ok(Vec::new());
        }
        let seeds_tracks: Vec<&str> = seed_tracks
            .iter()
            .map(|seed| seed.trim())
            .filter(|seed| !seed.is_empty())
            .collect();
        let seeds_artists: Vec<&str> = seed_artists
            .iter()
            .map(|seed| seed.trim())
            .filter(|seed| !seed.is_empty())
            .collect();
        if seeds_tracks.is_empty() && seeds_artists.is_empty() {
            return Err(
                "Spotify recommendations require at least one seed track or seed artist"
                    .to_string(),
            );
        }
        let token = self.ensure_token().await?;
        let base = self.api_url("recommendations")?;
        let limit_text = limit.min(100).to_string();
        let joined_tracks = seeds_tracks.join(",");
        let joined_artists = seeds_artists.join(",");
        let mut query: Vec<(&str, &str)> = Vec::new();
        if !seeds_tracks.is_empty() {
            query.push(("seed_tracks", &joined_tracks));
        }
        if !seeds_artists.is_empty() {
            query.push(("seed_artists", &joined_artists));
        }
        query.push(("limit", &limit_text));
        let url = build_url(&base, &[], &query)?;
        let value = self.rest_get_url(&token, &url).await?;
        let Some(tracks) = value.get("tracks").and_then(Value::as_array) else {
            return Err("Invalid Spotify recommendations response: missing tracks".to_string());
        };
        let mut out = Vec::new();
        for track_value in tracks {
            if let Some(track) = parse_rest_track(track_value) {
                out.push(track);
                if out.len() >= limit {
                    break;
                }
            }
        }
        Ok(out)
    }

    /// Canvas video URL for a track: GQL `canvas` operation, then the `canvaz-cache` protobuf
    /// endpoint. Returns `Ok(None)` when the track has no canvas.
    pub async fn canvas_url(&self, track_id: &str) -> Result<Option<String>, String> {
        let id = track_id.trim();
        if id.is_empty() {
            return Ok(None);
        }
        let token = self.ensure_token().await?;
        let track_uri = format!("spotify:track:{id}");
        let gql_attempt = self
            .gql_call(
                &token,
                "canvas",
                HASH_CANVAS,
                json!({ "trackUri": track_uri.clone() }),
            )
            .await;
        if let Ok(value) = gql_attempt {
            if let Some(url) =
                json_non_empty_str(value.pointer("/data/trackUnion/canvas/url")).map(str::to_string)
            {
                return Ok(Some(url));
            }
        }
        let body = encode_canvas_request(&track_uri);
        let headers = vec![
            header("Authorization", format!("Bearer {token}")),
            header("Accept", "application/protobuf"),
            header("Content-Type", "application/protobuf"),
            header("app-platform", "WebPlayer"),
            header("Origin", SPOTIFY_WEB_ORIGIN),
            header("Referer", format!("{SPOTIFY_WEB_ORIGIN}/")),
            header("User-Agent", SPOTIFY_USER_AGENT),
        ];
        let response = http::request(
            &self.network,
            Method::POST,
            &self.endpoints.canvas,
            &headers,
            Some(body),
        )
        .await
        .map_err(|err| format!("Spotify canvas request failed: {err}"))?;
        if !response.is_success() {
            return Ok(None);
        }
        Ok(decode_first_canvas_url(&response.body))
    }

    /// Spotify color-lyrics (`spclient` `color-lyrics/v2`). `Ok(None)` when the track has no
    /// lyrics (HTTP 404 or empty lines).
    pub async fn lyrics(&self, track_id: &str) -> Result<Option<SpotifyLyrics>, String> {
        let id = track_id.trim();
        if id.is_empty() {
            return Ok(None);
        }
        let token = self.ensure_token().await?;
        let url = build_url(
            &self.endpoints.lyrics,
            &[id],
            &[
                ("format", "json"),
                ("vocalRemoval", "false"),
                ("market", "from_token"),
            ],
        )?;
        let headers = vec![
            header("Authorization", format!("Bearer {token}")),
            header("Accept", "application/json"),
            header("app-platform", "WebPlayer"),
            header("Origin", SPOTIFY_WEB_ORIGIN),
            header("Referer", format!("{SPOTIFY_WEB_ORIGIN}/")),
            header("User-Agent", SPOTIFY_USER_AGENT),
        ];
        let response = http::request(&self.network, Method::GET, &url, &headers, None)
            .await
            .map_err(|err| format!("Spotify lyrics request failed: {err}"))?;
        match response.status {
            404 => return Ok(None),
            401 => return Err("Spotify token expired or invalid (HTTP 401)".to_string()),
            status if !(200..300).contains(&status) => {
                return Err(format!("color-lyrics HTTP {status}"))
            }
            _ => {}
        }
        let value = response
            .json()
            .map_err(|err| format!("Invalid Spotify lyrics response: {err}"))?;
        parse_color_lyrics(&value)
    }

    /// Adds (`saved = true`) or removes (`saved = false`) a track from Liked Songs. Uses GQL
    /// `addToLibrary` / `removeFromLibrary` and falls back to REST `PUT/DELETE /me/tracks`.
    pub async fn set_saved(&self, track_id: &str, saved: bool) -> Result<(), String> {
        let id = track_id.trim();
        if id.is_empty() {
            return Err("Spotify track id is empty".to_string());
        }
        let token = self.ensure_token().await?;
        let (operation, hash) = if saved {
            ("addToLibrary", HASH_ADD_TO_LIBRARY)
        } else {
            ("removeFromLibrary", HASH_REMOVE_FROM_LIBRARY)
        };
        let variables = json!({ "libraryItemUris": [format!("spotify:track:{id}")] });
        let gql_error = match self.gql_call(&token, operation, hash, variables).await {
            Ok(_) => return Ok(()),
            Err(err) => err,
        };
        let url = build_url(&self.api_url("me/tracks")?, &[], &[("ids", id)])?;
        let method = if saved { Method::PUT } else { Method::DELETE };
        let payload = serde_json::to_vec(&json!({ "ids": [id] }))
            .map_err(|err| format!("failed to encode saved-tracks body: {err}"))?;
        let mut headers = Self::rest_headers(&token);
        headers.push(header("Content-Type", "application/json"));
        let response = http::request(&self.network, method, &url, &headers, Some(payload))
            .await
            .map_err(|err| format!("Spotify set_saved REST request failed: {err}"))?;
        if !response.is_success() {
            return Err(format!(
                "Spotify set_saved failed: gql: {gql_error}; rest HTTP {}",
                response.status
            ));
        }
        Ok(())
    }
}

/// Fetches a fresh Spotify session token with the default endpoints (stateless helper).
pub async fn spotify_login(
    network: &NetworkClient,
    sp_dc: &str,
    sp_key: Option<&str>,
) -> Result<SpotifySession, String> {
    let client = SpotifyClient::new(network.clone(), sp_dc, sp_key).await;
    client.fetch_session().await
}

// ── Parsing helpers (no external-data unwraps) ─────────────────────────────

fn normalize_playlist_id(raw: &str) -> String {
    let trimmed = raw.trim();
    trimmed
        .strip_prefix("spotify:playlist:")
        .unwrap_or(trimmed)
        .trim()
        .to_string()
}

fn parse_internal_token(value: &Value) -> Result<SpotifySession, String> {
    let access_token = json_non_empty_str(value.get("accessToken"))
        .unwrap_or("")
        .to_string();
    let is_anonymous = value
        .get("isAnonymous")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    if is_anonymous || access_token.is_empty() {
        return Err(
            "Spotify returned an anonymous token: sp_dc cookie is invalid or expired".to_string(),
        );
    }
    let expires_at_ms = json_i64(value.get("accessTokenExpirationTimestampMs")).unwrap_or(0);
    let client_id = json_non_empty_str(value.get("clientId"))
        .unwrap_or("")
        .to_string();
    Ok(SpotifySession {
        access_token,
        expires_at_ms,
        is_anonymous,
        client_id,
    })
}

fn pick_best_image<'a>(candidates: impl Iterator<Item = &'a Value>) -> Option<String> {
    let mut best: Option<(u64, String)> = None;
    for image in candidates {
        let Some(url) = json_non_empty_str(image.get("url")) else {
            continue;
        };
        let width = json_u64(image.get("width")).unwrap_or(0);
        let height = json_u64(image.get("height")).unwrap_or(0);
        let score = width.max(height);
        if best
            .as_ref()
            .is_none_or(|(best_score, _)| score > *best_score)
        {
            best = Some((score, url.to_string()));
        }
    }
    best.map(|(_, url)| url)
}

fn best_image_from_sources(sources: Option<&Value>) -> Option<String> {
    let sources = sources?.as_array()?;
    pick_best_image(sources.iter())
}

fn best_image_from_array(images: Option<&Value>) -> Option<String> {
    let images = images?.as_array()?;
    pick_best_image(images.iter())
}

fn best_image_from_gql_groups(images: Option<&Value>) -> Option<String> {
    let items = images?.get("items")?.as_array()?;
    let sources = items
        .iter()
        .filter_map(|group| group.get("sources").and_then(Value::as_array))
        .flatten();
    pick_best_image(sources)
}

fn gql_duration_ms(track_data: &Value) -> u64 {
    for candidate in [
        json_u64(track_data.pointer("/duration/totalMilliseconds")),
        json_u64(track_data.get("durationMs")),
        json_u64(track_data.get("duration_ms")),
    ]
    .into_iter()
    .flatten()
    {
        if candidate > 0 {
            return candidate;
        }
    }
    if let Some(seconds) = json_u64(track_data.get("duration")) {
        if seconds > 0 {
            return seconds.saturating_mul(1000);
        }
    }
    0
}

fn parse_gql_track(track_data: &Value, uri_override: Option<&str>) -> Option<CanonicalTrack> {
    if let Some(typename) = track_data.get("__typename").and_then(Value::as_str) {
        if typename.eq_ignore_ascii_case("Episode") {
            return None;
        }
    }
    let uri = uri_override
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .or_else(|| json_non_empty_str(track_data.get("uri")))
        .or_else(|| json_non_empty_str(track_data.get("_uri")))
        .unwrap_or("");
    let id = uri.rsplit(':').next().unwrap_or("").trim();
    if id.is_empty() {
        return None;
    }
    let title = json_non_empty_str(track_data.get("name"))?;
    let artists: Vec<String> = track_data
        .pointer("/artists/items")
        .and_then(Value::as_array)
        .map(|items| {
            items
                .iter()
                .filter_map(|artist| {
                    json_non_empty_str(artist.pointer("/profile/name"))
                        .or_else(|| json_non_empty_str(artist.get("name")))
                        .map(str::to_string)
                })
                .collect()
        })
        .unwrap_or_default();
    let album_data = track_data.get("albumOfTrack");
    let album = album_data
        .and_then(|data| json_non_empty_str(data.get("name")))
        .map(str::to_string);
    let cover_url =
        best_image_from_sources(album_data.and_then(|data| data.pointer("/coverArt/sources")))
            .or_else(|| best_image_from_sources(track_data.pointer("/coverArt/sources")));
    let is_explicit = track_data
        .pointer("/contentRating/label")
        .and_then(Value::as_str)
        .is_some_and(|label| label.eq_ignore_ascii_case("EXPLICIT"));
    let isrc = track_data
        .get("externalIds")
        .or_else(|| track_data.get("external_ids"))
        .and_then(|ids| json_non_empty_str(ids.get("isrc")))
        .map(str::to_string);

    let mut track = CanonicalTrack::new(title, artists);
    track.album = album;
    track.duration_ms = gql_duration_ms(track_data);
    track.is_explicit = is_explicit;
    track.isrc = isrc;
    track.cover_url = cover_url;
    track
        .source_hints
        .insert("spotify".to_string(), id.to_string());
    Some(track)
}

fn parse_rest_track(track_value: &Value) -> Option<CanonicalTrack> {
    if !track_value.is_object() {
        return None;
    }
    if track_value.get("is_local").and_then(Value::as_bool) == Some(true) {
        return None;
    }
    let id = json_non_empty_str(track_value.get("id"))?;
    let title = json_non_empty_str(track_value.get("name"))?;
    let artists: Vec<String> = track_value
        .get("artists")
        .and_then(Value::as_array)
        .map(|artists| {
            artists
                .iter()
                .filter_map(|artist| json_non_empty_str(artist.get("name")).map(str::to_string))
                .collect()
        })
        .unwrap_or_default();
    let album_data = track_value.get("album");
    let album = album_data
        .and_then(|data| json_non_empty_str(data.get("name")))
        .map(str::to_string);
    let cover_url = best_image_from_array(album_data.and_then(|data| data.get("images")));
    let isrc = json_non_empty_str(track_value.pointer("/external_ids/isrc")).map(str::to_string);

    let mut track = CanonicalTrack::new(title, artists);
    track.album = album;
    track.duration_ms = json_u64(track_value.get("duration_ms")).unwrap_or(0);
    track.is_explicit = track_value
        .get("explicit")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    track.isrc = isrc;
    track.cover_url = cover_url;
    track
        .source_hints
        .insert("spotify".to_string(), id.to_string());
    Some(track)
}

fn parse_profile_gql(value: &Value) -> Result<SpotifyProfile, String> {
    let profile = value
        .pointer("/data/me/profile")
        .ok_or_else(|| "Invalid profileAttributes response: missing data.me.profile".to_string())?;
    let uri = json_non_empty_str(profile.get("uri")).unwrap_or("");
    let id = uri.rsplit(':').next().unwrap_or("").trim();
    if id.is_empty() {
        return Err("Invalid profileAttributes response: missing profile uri".to_string());
    }
    Ok(SpotifyProfile {
        id: id.to_string(),
        display_name: json_non_empty_str(profile.get("name")).map(str::to_string),
        email: None,
        image_url: best_image_from_sources(profile.pointer("/avatar/sources")),
    })
}

fn parse_profile_rest(value: &Value) -> Result<SpotifyProfile, String> {
    let id = json_non_empty_str(value.get("id"))
        .ok_or_else(|| "Spotify /me response has no id".to_string())?;
    Ok(SpotifyProfile {
        id: id.to_string(),
        display_name: json_non_empty_str(value.get("display_name")).map(str::to_string),
        email: json_non_empty_str(value.get("email")).map(str::to_string),
        image_url: best_image_from_array(value.get("images")),
    })
}

fn parse_playlist_gql(wrapper: &Value) -> Option<SpotifyPlaylistInfo> {
    let data = wrapper.get("data")?;
    if data.get("__typename").and_then(Value::as_str) != Some("Playlist") {
        return None;
    }
    let playlist_uri = json_non_empty_str(wrapper.get("_uri"))
        .or_else(|| json_non_empty_str(wrapper.get("uri")))?;
    let id = playlist_uri.rsplit(':').next().unwrap_or("").trim();
    if id.is_empty() {
        return None;
    }
    let name = json_non_empty_str(data.get("name"))
        .unwrap_or("")
        .to_string();
    let owner_data = data.pointer("/ownerV2/data");
    let owner = owner_data
        .and_then(|owner| {
            json_non_empty_str(owner.get("name")).or_else(|| {
                json_non_empty_str(owner.get("uri"))
                    .map(|uri| uri.rsplit(':').next().unwrap_or(uri))
            })
        })
        .map(str::to_string);
    let description = json_non_empty_str(data.get("description")).map(str::to_string);
    let cover_url = best_image_from_gql_groups(data.get("images"));
    let track_count = json_u64(data.pointer("/content/totalCount"))
        .unwrap_or(0)
        .min(u64::from(u32::MAX)) as u32;
    Some(SpotifyPlaylistInfo {
        id: id.to_string(),
        name,
        description,
        track_count,
        owner,
        cover_url,
    })
}

fn parse_playlist_rest(item: &Value) -> Option<SpotifyPlaylistInfo> {
    let id = json_non_empty_str(item.get("id"))?;
    let name = json_non_empty_str(item.get("name"))
        .unwrap_or("")
        .to_string();
    let description = json_non_empty_str(item.get("description")).map(str::to_string);
    let track_count = json_u64(item.pointer("/tracks/total"))
        .unwrap_or(0)
        .min(u64::from(u32::MAX)) as u32;
    let owner = json_non_empty_str(item.pointer("/owner/display_name"))
        .or_else(|| json_non_empty_str(item.pointer("/owner/id")))
        .map(str::to_string);
    let cover_url = best_image_from_array(item.get("images"));
    Some(SpotifyPlaylistInfo {
        id: id.to_string(),
        name,
        description,
        track_count,
        owner,
        cover_url,
    })
}

fn parse_color_lyrics(value: &Value) -> Result<Option<SpotifyLyrics>, String> {
    let lyrics = value
        .get("lyrics")
        .ok_or_else(|| "Invalid color-lyrics response: missing lyrics".to_string())?;
    let sync_type = json_non_empty_str(lyrics.get("syncType")).map(str::to_string);
    let synced = sync_type.as_deref() == Some("LINE_SYNCED");
    let language = json_non_empty_str(lyrics.get("language")).map(str::to_string);
    let mut lines: Vec<SpotifyLyricLine> = Vec::new();
    if let Some(items) = lyrics.get("lines").and_then(Value::as_array) {
        for item in items {
            let Some(words) = json_non_empty_str(item.get("words")) else {
                continue;
            };
            if words == "♪" {
                continue;
            }
            let start_ms = json_u64(item.get("startTimeMs")).unwrap_or(0);
            lines.push(SpotifyLyricLine {
                start_ms,
                words: words.to_string(),
            });
        }
    }
    if lines.is_empty() {
        return Ok(None);
    }
    Ok(Some(SpotifyLyrics {
        synced,
        sync_type,
        lines,
        language,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn internal_token_rejects_anonymous_and_blank_tokens() {
        let anonymous = json!({
            "accessToken": "token-value",
            "accessTokenExpirationTimestampMs": 4102444800000_i64,
            "isAnonymous": true
        });
        assert!(parse_internal_token(&anonymous)
            .expect_err("anonymous token must fail")
            .contains("anonymous"));
        let blank = json!({ "accessToken": "", "isAnonymous": false });
        assert!(parse_internal_token(&blank).is_err());

        let valid = json!({
            "accessToken": "token-value",
            "accessTokenExpirationTimestampMs": 4102444800000_i64,
            "isAnonymous": false,
            "clientId": "web-client"
        });
        let session = parse_internal_token(&valid).expect("valid token");
        assert_eq!(session.access_token(), "token-value");
        assert_eq!(session.expires_at_ms(), 4102444800000);
        assert!(!session.is_anonymous());
        assert_eq!(session.client_id(), "web-client");
        assert!(!format!("{session:?}").contains("token-value"));
    }

    #[test]
    fn gql_track_duration_prefers_nested_milliseconds() {
        let nested = json!({ "duration": { "totalMilliseconds": 123456 } });
        assert_eq!(gql_duration_ms(&nested), 123456);
        let flat_ms = json!({ "durationMs": 22000 });
        assert_eq!(gql_duration_ms(&flat_ms), 22000);
        let snake = json!({ "duration_ms": 33000 });
        assert_eq!(gql_duration_ms(&snake), 33000);
        let seconds = json!({ "duration": 45 });
        assert_eq!(gql_duration_ms(&seconds), 45000);
        assert_eq!(gql_duration_ms(&json!({})), 0);
    }

    #[test]
    fn color_lyrics_parser_skips_instrumental_markers_and_blank_lines() {
        let value = json!({
            "lyrics": {
                "syncType": "LINE_SYNCED",
                "language": "en",
                "lines": [
                    { "startTimeMs": "1000", "words": "Hello" },
                    { "startTimeMs": "1500", "words": "♪" },
                    { "startTimeMs": "2000", "words": "   " },
                    { "startTimeMs": 2500, "words": "World" }
                ]
            }
        });
        let lyrics = parse_color_lyrics(&value)
            .expect("valid lyrics")
            .expect("some lyrics");
        assert!(lyrics.synced);
        assert_eq!(lyrics.sync_type.as_deref(), Some("LINE_SYNCED"));
        assert_eq!(lyrics.language.as_deref(), Some("en"));
        assert_eq!(
            lyrics.lines,
            vec![
                SpotifyLyricLine {
                    start_ms: 1000,
                    words: "Hello".to_string()
                },
                SpotifyLyricLine {
                    start_ms: 2500,
                    words: "World".to_string()
                }
            ]
        );

        let empty = json!({ "lyrics": { "syncType": "UNSYNCED", "lines": [] } });
        assert!(parse_color_lyrics(&empty)
            .expect("empty lyrics parse")
            .is_none());
        assert!(parse_color_lyrics(&json!({})).is_err());
    }

    #[test]
    fn gql_track_maps_canonical_fields_without_stream_urls() {
        let track_data = json!({
            "__typename": "Track",
            "name": "Song One",
            "uri": "spotify:track:abc123",
            "duration": { "totalMilliseconds": 201000 },
            "contentRating": { "label": "EXPLICIT" },
            "artists": {
                "items": [
                    { "uri": "spotify:artist:a1", "profile": { "name": "Artist One" } },
                    { "uri": "spotify:artist:a2", "profile": { "name": "Artist Two" } }
                ]
            },
            "albumOfTrack": {
                "name": "Album One",
                "uri": "spotify:album:alb1",
                "coverArt": {
                    "sources": [
                        { "url": "https://i.scdn.co/small", "width": 64, "height": 64 },
                        { "url": "https://i.scdn.co/large", "width": 640, "height": 640 }
                    ]
                }
            }
        });
        let track = parse_gql_track(&track_data, None).expect("track parses");
        assert_eq!(track.title, "Song One");
        assert_eq!(track.artists, vec!["Artist One", "Artist Two"]);
        assert_eq!(track.album.as_deref(), Some("Album One"));
        assert_eq!(track.duration_ms, 201000);
        assert!(track.is_explicit);
        assert_eq!(track.isrc, None);
        assert_eq!(
            track.cover_url.as_deref(),
            Some("https://i.scdn.co/large"),
            "largest cover must win"
        );
        assert_eq!(
            track.source_hints.get("spotify").map(String::as_str),
            Some("abc123")
        );
        for remote_id in track.source_hints.values() {
            assert!(!remote_id.contains("://"));
        }
        // Episode entries and local/missing ids are skipped.
        assert!(parse_gql_track(
            &json!({ "__typename": "Episode", "name": "Ep", "uri": "spotify:episode:e1" }),
            None
        )
        .is_none());
        assert!(parse_gql_track(&json!({ "name": "No id" }), None).is_none());
    }

    #[test]
    fn rest_track_keeps_isrc_and_rejects_local_files() {
        let value = json!({
            "id": "t1",
            "name": "Rest Song",
            "duration_ms": 180000,
            "explicit": false,
            "is_local": false,
            "external_ids": { "isrc": "USABC1234567" },
            "artists": [{ "name": "Rest Artist" }],
            "album": {
                "name": "Rest Album",
                "images": [
                    { "url": "https://i.scdn.co/300", "width": 300, "height": 300 },
                    { "url": "https://i.scdn.co/640", "width": 640, "height": 640 }
                ]
            }
        });
        let track = parse_rest_track(&value).expect("rest track");
        assert_eq!(track.title, "Rest Song");
        assert_eq!(track.artists, vec!["Rest Artist"]);
        assert_eq!(track.album.as_deref(), Some("Rest Album"));
        assert_eq!(track.isrc.as_deref(), Some("USABC1234567"));
        assert_eq!(track.duration_ms, 180000);
        assert_eq!(track.cover_url.as_deref(), Some("https://i.scdn.co/640"));
        assert_eq!(
            track.source_hints.get("spotify").map(String::as_str),
            Some("t1")
        );

        let local = json!({ "id": "x", "name": "Local", "is_local": true });
        assert!(parse_rest_track(&local).is_none());
        assert!(parse_rest_track(&json!(null)).is_none());
    }

    #[test]
    fn playlist_id_normalization_accepts_uri_and_bare_id() {
        assert_eq!(normalize_playlist_id(" spotify:playlist:pl1 "), "pl1");
        assert_eq!(normalize_playlist_id("pl1"), "pl1");
        assert_eq!(normalize_playlist_id("  "), "");
    }

    #[test]
    fn playlist_gql_parser_reads_owner_count_and_cover() {
        let wrapper = json!({
            "__typename": "PlaylistResponseWrapper",
            "_uri": "spotify:playlist:pl9",
            "data": {
                "__typename": "Playlist",
                "name": "Morning Mix",
                "description": "Start the day",
                "ownerV2": { "data": { "uri": "spotify:user:owner1", "name": "Owner One" } },
                "images": {
                    "items": [
                        { "sources": [
                            { "url": "https://i.scdn.co/p-small", "width": 64, "height": 64 },
                            { "url": "https://i.scdn.co/p-large", "width": 300, "height": 300 }
                        ] }
                    ]
                },
                "content": { "totalCount": 42 }
            }
        });
        let info = parse_playlist_gql(&wrapper).expect("playlist parses");
        assert_eq!(info.id, "pl9");
        assert_eq!(info.name, "Morning Mix");
        assert_eq!(info.description.as_deref(), Some("Start the day"));
        assert_eq!(info.track_count, 42);
        assert_eq!(info.owner.as_deref(), Some("Owner One"));
        assert_eq!(info.cover_url.as_deref(), Some("https://i.scdn.co/p-large"));
        // Non-playlist payloads (folders, liked songs placeholders) are skipped.
        assert!(parse_playlist_gql(&json!({ "data": { "__typename": "Folder" } })).is_none());
    }
}
