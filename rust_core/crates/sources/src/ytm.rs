//! Real YouTube Music InnerTube client: anonymous WEB_REMIX search plus player resolution across
//! several public clients. No account, cookie or paid API key is required.
//!
//! Player requests use the same visitor session that YouTube issues on its web pages and the
//! current client contracts (`IOS`, `VISIONOS`, `TVHTML5`, `ANDROID_VR`) that return direct
//! `googlevideo` audio URLs without requiring a proof-of-origin token. If YouTube only returns
//! ciphered `signatureCipher` formats (no direct `url`), resolution fails with an explicit
//! `Unsupported` error instead of returning a fake stream.

use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

use async_trait::async_trait;
use core_models::{
    now_ms, AudioCodec, AudioStreamResult, CacheStatus, CanonicalTrack, QualityProfile,
    SearchFilter, TimeRange,
};
use network::{NetworkClient, NetworkError};
use plugin_traits::{MusicSource, SourceError};
use serde_json::{json, Value};

pub const YTM_DEFAULT_BASE_URL: &str = "https://music.youtube.com";
const WEB_REMIX_VERSION: &str = "1.20260707.12.00";
const VISITOR_DATA_TTL: Duration = Duration::from_secs(6 * 60 * 60);
const BROWSER_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const CONSENT_COOKIE: &str = "SOCS=CAISAiAD";
/// Transport timeout for a single InnerTube call. Kept short so a blocked/unreachable YouTube
/// (typical in RF without VPN) fails over to the preview/cascade sources quickly instead of
/// stalling playback for tens of seconds.
const INNERTUBE_TIMEOUT: Duration = Duration::from_secs(8);
/// After a transport-level failure (timeout/TLS/connection reset) YouTube is considered
/// unreachable directly for this many milliseconds; all InnerTube calls fail fast during it.
const EGRESS_COOLDOWN_MS: u64 = 3 * 60 * 1000;
/// Shorter pause after Google's HTML "automated queries" block page (recovers faster).
const BLOCK_COOLDOWN_MS: u64 = 30 * 1000;

static YTM_EGRESS_DOWN_UNTIL_MS: std::sync::atomic::AtomicU64 =
    std::sync::atomic::AtomicU64::new(0);

/// True when InnerTube is not in the post-failure cooldown window.
pub fn ytm_egress_available() -> bool {
    (now_ms().max(0) as u64) >= YTM_EGRESS_DOWN_UNTIL_MS.load(std::sync::atomic::Ordering::Relaxed)
}

/// Milliseconds remaining until InnerTube is attempted again (0 when available).
pub fn ytm_cooldown_remaining_ms() -> u64 {
    let until = YTM_EGRESS_DOWN_UNTIL_MS.load(std::sync::atomic::Ordering::Relaxed);
    until.saturating_sub(now_ms().max(0) as u64)
}

fn mark_ytm_egress_down() {
    mark_ytm_egress_down_for(EGRESS_COOLDOWN_MS);
}

fn mark_ytm_egress_down_for(cooldown_ms: u64) {
    let until = (now_ms().max(0) as u64).saturating_add(cooldown_ms);
    YTM_EGRESS_DOWN_UNTIL_MS.store(until, std::sync::atomic::Ordering::Relaxed);
}

fn mark_ytm_egress_ok() {
    YTM_EGRESS_DOWN_UNTIL_MS.store(0, std::sync::atomic::Ordering::Relaxed);
}

/// Clears the egress cooldown (used after the user enables a VPN or by diagnostics/tests).
pub fn reset_ytm_egress_cooldown() {
    mark_ytm_egress_ok();
}

fn ytm_unreachable_error() -> SourceError {
    SourceError::Network(
        "YouTube Music недоступен напрямую (таймаут/блокировка сети) — включите встроенный VPN \
         или используется резервный источник (превью Deezer/iTunes)"
            .into(),
    )
}

#[derive(Debug, Clone)]
struct CachedVisitor {
    value: String,
    fetched_at: Instant,
}

/// Process-wide visitor cache keyed by base URL. Reusing the same anonymous session across
/// `YtmSource` instances (each cascade resolution creates one) keeps search and player requests
/// on one session instead of inventing a new fingerprint for every track.
fn global_visitor_cache() -> &'static Mutex<HashMap<String, CachedVisitor>> {
    static CACHE: OnceLock<Mutex<HashMap<String, CachedVisitor>>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

/// Public InnerTube client used for search and stream resolution.
#[derive(Debug, Clone)]
pub struct YtmSource {
    network: NetworkClient,
    base_url: String,
}

impl YtmSource {
    pub fn new(network: NetworkClient) -> Self {
        Self::with_base_url(network, YTM_DEFAULT_BASE_URL)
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

    /// Player API host for the configured base URL. YouTube Music search lives on
    /// `music.youtube.com`, while player requests are served by `www.youtube.com` (the same
    /// `youtube.com` split-routing suffix). Custom/mock base URLs are used as-is.
    fn player_base_url(&self) -> String {
        if self.base_url.contains("music.youtube.com") {
            self.base_url
                .replace("music.youtube.com", "www.youtube.com")
        } else {
            self.base_url.clone()
        }
    }

    /// Returns a cached YouTube visitor id, fetching a fresh one from the public YouTube Music
    /// page when needed. The visitor id lets YouTube bind the anonymous player request to a
    /// normal web session instead of rejecting it as a bot.
    async fn visitor_data(&self) -> Option<String> {
        if let Some(value) = self.cached_visitor() {
            return Some(value);
        }
        let fetched = match self
            .fetch_visitor_data(&format!("{}/", self.base_url))
            .await
        {
            Some(value) => Some(value),
            None => self.fetch_visitor_data("https://www.youtube.com/").await,
        };
        if let Some(value) = &fetched {
            self.store_visitor(value);
        }
        fetched
    }

    fn cached_visitor(&self) -> Option<String> {
        let guard = global_visitor_cache().lock().ok()?;
        guard.get(&self.base_url).and_then(|cached| {
            (cached.fetched_at.elapsed() < VISITOR_DATA_TTL).then(|| cached.value.clone())
        })
    }

    fn store_visitor(&self, value: &str) {
        if value.trim().is_empty() {
            return;
        }
        if let Ok(mut guard) = global_visitor_cache().lock() {
            guard.insert(
                self.base_url.clone(),
                CachedVisitor {
                    value: value.to_string(),
                    fetched_at: Instant::now(),
                },
            );
        }
    }

    fn clear_visitor(&self) {
        if let Ok(mut guard) = global_visitor_cache().lock() {
            guard.remove(&self.base_url);
        }
    }

    async fn fetch_visitor_data(&self, url: &str) -> Option<String> {
        // Preferred source (donor protocol): `sw.js_data` returns a JSON array whose first
        // visitorData string matches `Cg[ts]...`; falls back to scanning the HTML page.
        let origin = self.base_url.trim_end_matches('/').to_string();
        let sw_url = format!("{origin}/sw.js_data");
        let (client, _) = self.network.client_for_url(&sw_url).ok()?;
        match client
            .get(&sw_url)
            .header(reqwest::header::USER_AGENT, BROWSER_UA)
            .header(reqwest::header::ACCEPT_LANGUAGE, "en-US,en;q=0.9")
            .header(reqwest::header::COOKIE, CONSENT_COOKIE)
            .timeout(INNERTUBE_TIMEOUT)
            .send()
            .await
        {
            Ok(response) => {
                mark_ytm_egress_ok();
                if response.status().is_success() {
                    if let Ok(body) = response.text().await {
                        if let Some(found) = extract_visitor_from_sw_data(&body) {
                            return Some(found);
                        }
                    }
                }
            }
            Err(_) => {
                // Same host as InnerTube: a transport failure means the egress is blocked.
                mark_ytm_egress_down();
                return None;
            }
        }
        let (client, _) = self.network.client_for_url(url).ok()?;
        let response = client
            .get(url)
            .header(reqwest::header::USER_AGENT, BROWSER_UA)
            .header(reqwest::header::ACCEPT_LANGUAGE, "en-US,en;q=0.9")
            .header(reqwest::header::COOKIE, CONSENT_COOKIE)
            .timeout(INNERTUBE_TIMEOUT)
            .send()
            .await
            .ok()?;
        if !response.status().is_success() {
            return None;
        }
        let body = response.text().await.ok()?;
        extract_visitor_data(&body)
    }

    /// Runs an anonymous YouTube Music search and returns canonical tracks.
    ///
    /// The first attempt goes out without fetching a visitor page: when YouTube is reachable
    /// this saves a request, and when it is blocked it fails after one short timeout instead of
    /// two. A visitor session is only fetched for the web client retry.
    pub async fn search_tracks(
        &self,
        query: &str,
        limit: usize,
    ) -> Result<Vec<CanonicalTrack>, SourceError> {
        let query = query.trim();
        if query.is_empty() {
            return Ok(Vec::new());
        }
        if !ytm_egress_available() {
            return Err(ytm_unreachable_error());
        }
        let url = format!(
            "{}/youtubei/v1/search?key={}&prettyPrint=false",
            self.base_url,
            core_models::public_keys::innertube_web_key()
        );
        let mut value = None;
        let mut last_err = None;
        for attempt in 0..2 {
            let visitor = if attempt == 0 {
                self.cached_visitor()
            } else {
                self.visitor_data().await
            };
            let body = json!({
                "context": {"client": web_remix_context(visitor.as_deref())},
                "query": query,
                "params": "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"
            });
            let headers = search_headers(visitor.as_deref());
            match post_inner_tube(&self.network, &url, &body, &headers).await {
                Ok(response) => {
                    if let Some(err) = response.get("error") {
                        last_err = Some(SourceError::Network(format!("InnerTube error: {err}")));
                        break;
                    }
                    if let Some(fresh) = response_visitor_data(&response) {
                        self.store_visitor(&fresh);
                    }
                    let tracks = parse_search_response(&response);
                    if !tracks.is_empty() || attempt == 1 {
                        value = Some(response);
                        break;
                    }
                    // Empty response can be a visitor/consent requirement: retry once with visitor.
                }
                Err(err) => {
                    last_err = Some(err);
                    // Transport failure means the egress is blocked; fail fast for this and
                    // subsequent requests during the cooldown window.
                    break;
                }
            }
        }
        let Some(value) = value else {
            return Err(
                last_err.unwrap_or_else(|| SourceError::Network("empty InnerTube response".into()))
            );
        };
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
        if !ytm_egress_available() {
            return Err(ytm_unreachable_error());
        }
        let url = format!(
            "{}/youtubei/v1/player?key={}&prettyPrint=false",
            self.player_base_url(),
            core_models::public_keys::innertube_web_key()
        );
        let mut last_errors = Vec::new();
        // Round 0 fetches a visitor id (donor protocol: VISIONOS 0.1 works best with a visitor);
        // round 1 refreshes it and retries only after a bot-check response. A transport error
        // aborts immediately (egress is blocked) so the cascade falls over to previews quickly.
        for round in 0..2 {
            let visitor = if round == 0 {
                match self.cached_visitor() {
                    Some(cached) => Some(cached),
                    None => self.visitor_data().await,
                }
            } else {
                self.clear_visitor();
                tokio::time::sleep(Duration::from_millis(400)).await;
                self.visitor_data().await
            };
            let mut errors = Vec::new();
            let mut transport_failed = false;
            for client in player_clients(visitor.as_deref()) {
                let body = player_request_body(&client, video_id);
                let headers = player_headers(&client, visitor.as_deref());
                let response = match post_inner_tube(&self.network, &url, &body, &headers).await {
                    Ok(value) => value,
                    Err(err) => {
                        let is_network = matches!(err, SourceError::Network(_));
                        errors.push(format!("{}: {err}", client.name));
                        if is_network {
                            transport_failed = true;
                            break;
                        }
                        continue;
                    }
                };
                if let Some(fresh) = response_visitor_data(&response) {
                    self.store_visitor(&fresh);
                }
                match parse_player_response(&response, client.user_agent, quality) {
                    Ok(mut stream) => {
                        stream.source_id = "youtube".into();
                        stream.url_or_path =
                            patch_client_version(&stream.url_or_path, client.client_version);
                        stream
                            .headers
                            .entry("User-Agent".into())
                            .or_insert_with(|| client.user_agent.to_string());
                        // Native clients play without Origin/Referer; web-like clients need both.
                        if let Some(origin) = client.origin {
                            stream
                                .headers
                                .entry("Origin".into())
                                .or_insert_with(|| origin.to_string());
                        }
                        if let Some(referer) = client.referer {
                            stream
                                .headers
                                .entry("Referer".into())
                                .or_insert_with(|| referer.to_string());
                        }
                        return Ok(stream);
                    }
                    Err(err) => errors.push(format!("{}: {err}", client.name)),
                }
            }
            if transport_failed {
                return Err(ytm_unreachable_error());
            }
            let bot_checked = errors.iter().any(|error| {
                let lower = error.to_ascii_lowercase();
                error.contains("LOGIN_REQUIRED")
                    || lower.contains("unusual traffic")
                    || lower.contains("not a bot")
                    || lower.contains("automated")
            });
            last_errors = errors;
            if !bot_checked {
                break;
            }
        }
        let hint = if last_errors
            .iter()
            .any(|error| error.contains("LOGIN_REQUIRED"))
        {
            "; YouTube rejected anonymous player requests from this network (sign-in/bot check) — enable the in-app VPN/proxy or switch network"
        } else {
            ""
        };
        Err(SourceError::Unsupported(format!(
            "no direct playable audio format returned by InnerTube ({}){hint}",
            last_errors.join("; ")
        )))
    }
}

/// Cache key shared by `ytm_resolve` and the cascade so the same video is never resolved twice.
pub fn ytm_cache_key(video_id: &str, max_bitrate_kbps: Option<u32>, scope: &str) -> String {
    format!("ytm:{video_id}:{max_bitrate_kbps:?}:{scope}")
}

/// `YtmSource` wrapper that reuses `core_models::stream_cache` resolutions. Repeated plays of
/// the same track then cost zero InnerTube player requests for a few minutes, which is both
/// faster and avoids triggering YouTube's anonymous-player bot check.
#[derive(Debug, Clone)]
pub struct CachingYtmSource {
    inner: YtmSource,
    scope: String,
}

impl CachingYtmSource {
    pub fn new(inner: YtmSource, scope: impl Into<String>) -> Self {
        Self {
            inner,
            scope: scope.into(),
        }
    }
}

#[async_trait]
impl MusicSource for CachingYtmSource {
    fn source_id(&self) -> &str {
        "youtube"
    }

    async fn search(
        &self,
        query: &str,
        filter: &SearchFilter,
    ) -> Result<Vec<CanonicalTrack>, SourceError> {
        self.inner.search(query, filter).await
    }

    async fn resolve_stream(
        &self,
        track: &CanonicalTrack,
        quality: &QualityProfile,
    ) -> Result<AudioStreamResult, SourceError> {
        let Some(video_id) = track.source_hints.get("youtube") else {
            return self.inner.resolve_stream(track, quality).await;
        };
        let key = ytm_cache_key(video_id, quality.max_bitrate_kbps, &self.scope);
        if let Some(hit) = core_models::stream_cache::get(&key) {
            return Ok(hit);
        }
        let stream = self.inner.resolve_stream(track, quality).await?;
        core_models::stream_cache::put(key, &stream);
        Ok(stream)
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

fn web_remix_context(visitor_data: Option<&str>) -> Value {
    let mut context = json!({
        "clientName": "WEB_REMIX",
        "clientVersion": WEB_REMIX_VERSION,
        "hl": "en",
        "gl": "US",
        "browserName": "Chrome",
        "browserVersion": "131.0.0.0",
        "osName": "Windows",
        "osVersion": "10.0",
        "platform": "DESKTOP"
    });
    if let Some(visitor) = visitor_data {
        context["visitorData"] = json!(visitor);
    }
    context
}

#[derive(Debug, Clone)]
struct PlayerClient {
    name: &'static str,
    /// Value for `X-YouTube-Client-Name`.
    header_name: &'static str,
    /// Value for `X-YouTube-Client-Version`.
    client_version: &'static str,
    user_agent: &'static str,
    /// `Origin` / `X-Origin` for web-like clients; native clients send none.
    origin: Option<&'static str>,
    referer: Option<&'static str>,
    context: Value,
}

fn client_context(mut context: Value, visitor_data: Option<&str>) -> Value {
    if let Some(object) = context.as_object_mut() {
        object.insert("hl".into(), json!("en"));
        object.insert("gl".into(), json!("US"));
        if object.get("platform").and_then(Value::as_str) == Some("MOBILE") {
            object.insert("timeZone".into(), json!("UTC"));
            object.insert("utcOffsetMinutes".into(), json!(0));
        }
        if let Some(visitor) = visitor_data {
            object.insert("visitorData".into(), json!(visitor));
        }
    }
    context
}

fn player_clients(visitor_data: Option<&str>) -> Vec<PlayerClient> {
    // Donor protocol (Metrolist docs/innertube.md, YumaPlayer YouTubeClient.kt):
    //  1. VISIONOS 0.1 serves complete songs without a PO token (tokenless fast path).
    //  2. IOS_PRODUCER returns a full-length muxed 360p MP4 (itag 18) without a token.
    //  3. ANDROID_VR / IOS / VISIONOS 1.02 are additional tokenless fallbacks.
    //  4. TVHTML5 is a web-like fallback (sends Origin/Referer).
    let ios_ua = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_0 like Mac OS X;)";
    let ios_producer_ua =
        "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)";
    let vision_v01_ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15";
    let vision_ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";
    let tv_ua = "Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/2.4.0 TV Safari/538.1";
    let vr_ua = "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip";
    vec![
        PlayerClient {
            name: "VISIONOS_0_1",
            header_name: "101",
            client_version: "0.1",
            user_agent: vision_v01_ua,
            origin: None,
            referer: None,
            context: client_context(
                json!({
                    "clientName": "VISIONOS",
                    "clientVersion": "0.1",
                    "deviceMake": "Apple",
                    "deviceModel": "RealityDevice14,1",
                    "osName": "visionOS",
                    "osVersion": "1.3.21O771",
                    "userAgent": vision_v01_ua
                }),
                visitor_data,
            ),
        },
        PlayerClient {
            name: "IOS_PRODUCER",
            header_name: "92",
            client_version: "0.147.945",
            user_agent: ios_producer_ua,
            origin: None,
            referer: None,
            context: client_context(
                json!({
                    "clientName": "IOS_PRODUCER",
                    "clientVersion": "0.147.945",
                    "deviceMake": "Apple",
                    "deviceModel": "iPhone16,2",
                    "osName": "iPhone",
                    "osVersion": "18.3.2.22D82",
                    "platform": "MOBILE",
                    "userAgent": ios_producer_ua
                }),
                visitor_data,
            ),
        },
        PlayerClient {
            name: "ANDROID_VR",
            header_name: "28",
            client_version: "1.65.10",
            user_agent: vr_ua,
            origin: None,
            referer: None,
            context: client_context(
                json!({
                    "clientName": "ANDROID_VR",
                    "clientVersion": "1.65.10",
                    "deviceMake": "Oculus",
                    "deviceModel": "Quest 3",
                    "androidSdkVersion": 32,
                    "osName": "Android",
                    "osVersion": "12L",
                    "platform": "MOBILE",
                    "userAgent": vr_ua
                }),
                visitor_data,
            ),
        },
        PlayerClient {
            name: "IOS",
            header_name: "5",
            client_version: "20.10.4",
            user_agent: ios_ua,
            origin: None,
            referer: None,
            context: client_context(
                json!({
                    "clientName": "IOS",
                    "clientVersion": "20.10.4",
                    "deviceMake": "Apple",
                    "deviceModel": "iPhone16,2",
                    "osName": "iPhone",
                    "osVersion": "18.3.0.22D72",
                    "platform": "MOBILE",
                    "userAgent": ios_ua
                }),
                visitor_data,
            ),
        },
        PlayerClient {
            name: "VISIONOS",
            header_name: "101",
            client_version: "1.02",
            user_agent: vision_ua,
            origin: None,
            referer: None,
            context: client_context(
                json!({
                    "clientName": "VISIONOS",
                    "clientVersion": "1.02",
                    "deviceMake": "Apple",
                    "deviceModel": "RealityDevice17,1",
                    "osName": "visionOS",
                    "osVersion": "26.5.23O471",
                    "userAgent": vision_ua
                }),
                visitor_data,
            ),
        },
        PlayerClient {
            name: "TVHTML5",
            header_name: "7",
            client_version: "5.20260707",
            user_agent: tv_ua,
            origin: Some("https://www.youtube.com"),
            referer: Some("https://www.youtube.com/tv"),
            context: client_context(
                json!({
                    "clientName": "TVHTML5",
                    "clientVersion": "5.20260707",
                    "deviceMake": "Samsung",
                    "deviceModel": "UKS9800",
                    "osName": "Tizen",
                    "osVersion": "2.4.0",
                    "userAgent": tv_ua
                }),
                visitor_data,
            ),
        },
    ]
}

fn search_headers(visitor_data: Option<&str>) -> Vec<(String, String)> {
    let mut headers = vec![
        ("User-Agent".into(), BROWSER_UA.into()),
        ("Origin".into(), "https://music.youtube.com".into()),
        ("Referer".into(), "https://music.youtube.com/".into()),
        ("Cookie".into(), CONSENT_COOKIE.into()),
        ("X-YouTube-Client-Name".into(), "67".into()),
        ("X-YouTube-Client-Version".into(), WEB_REMIX_VERSION.into()),
    ];
    if let Some(visitor) = visitor_data {
        headers.push(("X-Goog-Visitor-Id".into(), visitor.into()));
    }
    headers
}

fn player_request_body(client: &PlayerClient, video_id: &str) -> Value {
    json!({
        "context": {
            "client": client.context,
            "request": {"internalExperimentFlags": [], "useSsl": true}
        },
        "videoId": video_id,
        "contentCheckOk": true,
        "racyCheckOk": true
    })
}

fn player_headers(client: &PlayerClient, visitor_data: Option<&str>) -> Vec<(String, String)> {
    let mut headers = vec![
        ("User-Agent".into(), client.user_agent.into()),
        ("Accept-Language".into(), "en-US,en;q=0.9".into()),
        ("Content-Type".into(), "application/json".into()),
        ("Cookie".into(), CONSENT_COOKIE.into()),
        ("X-YouTube-Client-Name".into(), client.header_name.into()),
        (
            "X-YouTube-Client-Version".into(),
            client.client_version.into(),
        ),
        ("X-Goog-Api-Format-Version".into(), "1".into()),
    ];
    if let Some(origin) = client.origin {
        headers.push(("Origin".into(), origin.into()));
        headers.push(("X-Origin".into(), origin.into()));
    }
    if let Some(referer) = client.referer {
        headers.push(("Referer".into(), referer.into()));
    }
    if let Some(visitor) = visitor_data {
        headers.push(("X-Goog-Visitor-Id".into(), visitor.into()));
    }
    headers
}

/// Extracts the visitor id from YouTube's `sw.js_data` payload (`)]}'` prefix + JSON array).
pub fn extract_visitor_from_sw_data(body: &str) -> Option<String> {
    let start = body.find('[')?;
    let value: Value = serde_json::from_str(&body[start..]).ok()?;
    fn walk(value: &Value) -> Option<String> {
        match value {
            Value::String(text) => {
                let valid_prefix = text.starts_with("Cgt") || text.starts_with("Cgs");
                let valid_chars = text.len() >= 23
                    && text.len() <= 512
                    && text
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-' | b'%'));
                (valid_prefix && valid_chars).then(|| text.clone())
            }
            Value::Array(items) => items.iter().find_map(walk),
            Value::Object(map) => map.values().find_map(walk),
            _ => None,
        }
    }
    walk(&value)
}

/// Keeps the `cver` query parameter in sync with the client that resolved the stream.
fn patch_client_version(url: &str, client_version: &str) -> String {
    let Some((base, query)) = url.split_once('?') else {
        return url.to_string();
    };
    let patched = query
        .split('&')
        .map(|part| {
            if let Some((key, _)) = part.split_once('=') {
                if key == "cver" {
                    return format!("cver={client_version}");
                }
            }
            part.to_string()
        })
        .collect::<Vec<_>>()
        .join("&");
    format!("{base}?{patched}")
}

/// Extracts `visitorData` from the embedded JSON of a YouTube/YouTube Music page.
pub fn extract_visitor_data(html: &str) -> Option<String> {
    const NEEDLE: &str = "\"visitorData\":\"";
    for (index, _) in html.match_indices(NEEDLE) {
        let rest = &html[index + NEEDLE.len()..];
        let end = rest.find('"')?;
        let raw = &rest[..end];
        if raw.is_empty() || raw.len() > 1024 || raw.contains('\n') {
            continue;
        }
        let value = unescape_json_string(raw);
        if !value.is_empty() {
            return Some(value);
        }
    }
    None
}

fn unescape_json_string(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    let mut chars = raw.chars();
    while let Some(ch) = chars.next() {
        if ch != '\\' {
            out.push(ch);
            continue;
        }
        match chars.next() {
            Some('u') => {
                let hex: String = (0..4).filter_map(|_| chars.next()).collect();
                if let Ok(code) = u32::from_str_radix(&hex, 16) {
                    if let Some(decoded) = char::from_u32(code) {
                        out.push(decoded);
                    }
                }
            }
            Some('/') => out.push('/'),
            Some('"') => out.push('"'),
            Some('\\') => out.push('\\'),
            Some(other) => {
                out.push('\\');
                out.push(other);
            }
            None => {}
        }
    }
    out
}

fn response_visitor_data(value: &Value) -> Option<String> {
    value
        .pointer("/responseContext/visitorData")
        .and_then(Value::as_str)
        .or_else(|| {
            value
                .pointer("/context/client/visitorData")
                .and_then(Value::as_str)
        })
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(ToOwned::to_owned)
}

async fn post_inner_tube(
    network: &NetworkClient,
    url: &str,
    body: &Value,
    headers: &[(String, String)],
) -> Result<Value, SourceError> {
    let (client, _decision) = network
        .client_for_url(url)
        .map_err(|e| SourceError::Network(e.to_string()))?;
    let mut request = client.post(url).timeout(INNERTUBE_TIMEOUT).json(body);
    for (name, value) in headers {
        request = request.header(name.as_str(), value.as_str());
    }
    let response = match request.send().await {
        Ok(response) => {
            mark_ytm_egress_ok();
            response
        }
        Err(err) => {
            // Transport-level failure => YouTube is unreachable from this egress right now.
            mark_ytm_egress_down();
            let root = err.without_url().to_string();
            return Err(SourceError::Network(format!(
                "InnerTube недоступен: {root} (включён 3-минутный cooldown, далее резервные источники)"
            )));
        }
    };
    let status = response.status();
    if !status.is_success() {
        let body = response.text().await.unwrap_or_default();
        let lower = body
            .chars()
            .take(64 * 1024)
            .collect::<String>()
            .to_ascii_lowercase();
        if lower.contains("automated queries") || lower.contains("answer/86640") {
            // Google's HTML block page: short pause so the next egress/retry can recover.
            mark_ytm_egress_down_for(BLOCK_COOLDOWN_MS);
            return Err(SourceError::Network(format!(
                "YouTube blocked this egress with an automated-queries page (HTTP {}); paused for {}s",
                status.as_u16(),
                BLOCK_COOLDOWN_MS / 1000
            )));
        }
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

    let expected_ms = response
        .pointer("/videoDetails/lengthSeconds")
        .and_then(|value| {
            value
                .as_str()
                .and_then(|s| s.parse::<u64>().ok())
                .or_else(|| value.as_u64())
        })
        .unwrap_or(0)
        .saturating_mul(1000);
    let mut skipped_previews = 0usize;
    let mut candidates: Vec<AudioStreamResult> = Vec::new();
    for format in formats {
        let mime = format.get("mimeType").and_then(Value::as_str).unwrap_or("");
        let itag = format.get("itag").and_then(Value::as_u64).unwrap_or(0);
        let is_audio_only = mime.starts_with("audio/");
        // IOS_PRODUCER's tokenless progressive fallback is muxed 360p MP4 (itag 18); its AAC
        // track is full-length and playable as audio-only by mpv.
        let is_muxed_audio = mime.starts_with("video/mp4") && itag == 18;
        if !is_audio_only && !is_muxed_audio {
            continue;
        }
        let Some(url) = format
            .get("url")
            .and_then(Value::as_str)
            .filter(|u| u.starts_with("http"))
        else {
            continue;
        };
        // Guard against 30-second preview formats masquerading as the full track.
        let approx_ms = format
            .get("approxDurationMs")
            .and_then(|value| {
                value
                    .as_str()
                    .and_then(|s| s.parse::<u64>().ok())
                    .or_else(|| value.as_u64())
            })
            .unwrap_or(0);
        if expected_ms >= 90_000 && approx_ms > 0 {
            let preview_cutoff = std::cmp::min(90_000, expected_ms.saturating_mul(9) / 10);
            if approx_ms <= preview_cutoff {
                skipped_previews += 1;
                continue;
            }
        }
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
        if skipped_previews > 0 {
            return Err(SourceError::Unsupported(format!(
                "only preview-length formats returned ({skipped_previews} skipped); full track unavailable"
            )));
        }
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
    use std::sync::Arc;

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

    #[test]
    fn extracts_visitor_data_from_page_json() {
        let html =
            r#"<html><script>var x={"visitorData":"CgtAbc%3D%3D","hl":"en"};</script></html>"#;
        assert_eq!(extract_visitor_data(html).as_deref(), Some("CgtAbc%3D%3D"));
        let escaped = r#"{"visitorData":"abc\u003d\u003d"}"#;
        assert_eq!(extract_visitor_data(escaped).as_deref(), Some("abc=="));
        assert_eq!(extract_visitor_data("<html></html>"), None);
    }

    #[test]
    fn cache_key_is_stable_and_scope_aware() {
        let a = ytm_cache_key("K0HSD_i2DvA", None, "DirectOnly:None");
        let b = ytm_cache_key("K0HSD_i2DvA", None, "DirectOnly:None");
        let proxied = ytm_cache_key("K0HSD_i2DvA", None, "Auto:Some(10808)");
        let capped = ytm_cache_key("K0HSD_i2DvA", Some(128), "DirectOnly:None");
        assert_eq!(a, b);
        assert_ne!(a, proxied);
        assert_ne!(a, capped);
        assert!(a.starts_with("ytm:K0HSD_i2DvA:None:"));
    }

    #[test]
    fn response_context_visitor_data_is_extracted() {
        let value = json!({"responseContext": {"visitorData": "fresh-visitor"}});
        assert_eq!(
            response_visitor_data(&value).as_deref(),
            Some("fresh-visitor")
        );
    }

    #[test]
    fn player_clients_use_direct_url_capable_contracts() {
        let clients = player_clients(Some("visitor-1"));
        let names: Vec<_> = clients.iter().map(|c| c.name).collect();
        assert_eq!(
            names,
            [
                "VISIONOS_0_1",
                "IOS_PRODUCER",
                "ANDROID_VR",
                "IOS",
                "VISIONOS",
                "TVHTML5"
            ]
        );

        let vision01 = &clients[0];
        assert_eq!(vision01.header_name, "101");
        assert_eq!(vision01.client_version, "0.1");
        assert_eq!(vision01.context["clientName"], "VISIONOS");
        assert_eq!(vision01.context["visitorData"], "visitor-1");
        assert_eq!(vision01.context["osName"], "visionOS");
        assert_eq!(
            player_request_body(vision01, "K0HSD_i2DvA")["videoId"],
            "K0HSD_i2DvA"
        );
        let vision_headers = player_headers(vision01, Some("visitor-1"));
        let header_of = |headers: &[(String, String)], name: &str| {
            headers
                .iter()
                .find(|(key, _)| key == name)
                .map(|(_, value)| value.as_str().to_string())
        };
        assert_eq!(
            header_of(&vision_headers, "X-YouTube-Client-Name").as_deref(),
            Some("101")
        );
        assert_eq!(
            header_of(&vision_headers, "X-YouTube-Client-Version").as_deref(),
            Some("0.1")
        );
        assert_eq!(
            header_of(&vision_headers, "X-Goog-Visitor-Id").as_deref(),
            Some("visitor-1")
        );
        assert_eq!(
            header_of(&vision_headers, "X-Goog-Api-Format-Version").as_deref(),
            Some("1")
        );
        // Native clients must not send Origin/Referer.
        assert_eq!(header_of(&vision_headers, "Origin"), None);

        let ios = clients
            .iter()
            .find(|c| c.name == "IOS")
            .expect("IOS fallback");
        assert_eq!(ios.header_name, "5");
        assert_eq!(ios.client_version, "20.10.4");
        assert_eq!(ios.context["clientName"], "IOS");
        assert_eq!(ios.context["deviceModel"], "iPhone16,2");

        let tv = clients
            .iter()
            .find(|c| c.name == "TVHTML5")
            .expect("TV fallback");
        let tv_headers = player_headers(tv, None);
        assert_eq!(
            header_of(&tv_headers, "Origin").as_deref(),
            Some("https://www.youtube.com")
        );
        assert_eq!(
            header_of(&tv_headers, "Referer").as_deref(),
            Some("https://www.youtube.com/tv")
        );
    }

    #[test]
    fn sw_js_data_and_cver_helpers_work() {
        let body = ")]}'\n[[{\"a\":\"CgtVISITORswjsDATA1234567890\"}]]";
        assert_eq!(
            extract_visitor_from_sw_data(body).as_deref(),
            Some("CgtVISITORswjsDATA1234567890")
        );
        assert_eq!(
            patch_client_version(
                "https://rr1.example.invalid/videoplayback?c=IOS&cver=20.10.4&expire=1",
                "0.1"
            ),
            "https://rr1.example.invalid/videoplayback?c=IOS&cver=0.1&expire=1"
        );
    }

    #[test]
    fn parse_player_response_skips_preview_formats() {
        let response = json!({
            "playabilityStatus": {"status": "OK"},
            "videoDetails": {"lengthSeconds": "200"},
            "streamingData": {
                "adaptiveFormats": [
                    {
                        "mimeType": "audio/webm; codecs=\"opus\"",
                        "url": "https://rr1.example.invalid/videoplayback?expire=1",
                        "bitrate": 160000,
                        "approxDurationMs": "30000"
                    }
                ]
            }
        });
        let err = parse_player_response(&response, "UA", &QualityProfile::default()).unwrap_err();
        assert!(err.to_string().contains("preview-length"), "{err}");
    }

    #[test]
    fn player_base_url_uses_www_for_youtube_music() {
        let router = network::SplitRouter::default();
        let client = NetworkClient::new(
            core_models::VpnMode::DirectOnly,
            None,
            router,
            "OmniMusic/test",
        )
        .unwrap();
        let source = YtmSource::new(client.clone());
        assert_eq!(source.player_base_url(), "https://www.youtube.com");
        let mock = YtmSource::with_base_url(client, "http://127.0.0.1:8080");
        assert_eq!(mock.player_base_url(), "http://127.0.0.1:8080");
    }

    fn find_subslice(haystack: &[u8], needle: &[u8]) -> Option<usize> {
        haystack
            .windows(needle.len())
            .position(|window| window == needle)
    }

    #[tokio::test]
    async fn resolve_video_uses_direct_audio_url_without_visitor_fetch() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        reset_ytm_egress_cooldown();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let seen = Arc::new(Mutex::new(Vec::<String>::new()));
        let seen_clone = seen.clone();
        let server = tokio::spawn(async move {
            // Round 0 fetches the visitor via sw.js_data, then the first tokenless client
            // (VISIONOS 0.1) succeeds — two requests total.
            for _ in 0..2 {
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
                let Some(pos) = header_end else {
                    continue;
                };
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
                let (content_type, body) = if head.starts_with("GET /sw.js_data") {
                    (
                        "application/json",
                        ")]}'\n[[{\"v\":\"CgtVISITORswjsDATA1234567890\"}]]".to_string(),
                    )
                } else if head.starts_with("GET / ") {
                    (
                        "text/html; charset=utf-8",
                        "<html><script>{\"visitorData\":\"visitor-from-page%3D%3D\"}</script></html>"
                            .to_string(),
                    )
                } else {
                    ("application/json", PLAYER_FIXTURE.to_string())
                };
                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: {content_type}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(response.as_bytes()).await;
                let _ = socket.shutdown().await;
            }
        });

        let router = network::SplitRouter::default();
        let client = NetworkClient::new(
            core_models::VpnMode::DirectOnly,
            None,
            router,
            "OmniMusic/test",
        )
        .unwrap();
        let source = YtmSource::with_base_url(client, format!("http://{addr}"));
        let stream = source
            .resolve_video("K0HSD_i2DvA", &QualityProfile::default())
            .await
            .unwrap();
        assert_eq!(stream.codec, AudioCodec::Opus);
        assert!(stream.url_or_path.starts_with("https://"));
        server.await.unwrap();

        let requests = seen.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert!(requests[0].starts_with("GET /sw.js_data"));
        let post = requests
            .iter()
            .find(|r| r.starts_with("POST /youtubei/v1/player"))
            .expect("player POST");
        let lower = post.to_ascii_lowercase();
        assert!(lower.contains("x-youtube-client-name: 101"));
        assert!(lower.contains("x-youtube-client-version: 0.1"));
        assert!(lower.contains("x-goog-visitor-id: cgtvisitorswjsdata1234567890"));
        assert!(post.contains("\"videoId\":\"K0HSD_i2DvA\""));
        // Native VISIONOS client sends no browser Origin/Referer headers.
        assert!(!lower.contains("origin:"));
    }

    #[tokio::test]
    async fn resolve_video_retries_after_bot_check_round() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        reset_ytm_egress_cooldown();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let requests_seen = Arc::new(Mutex::new(Vec::<String>::new()));
        let seen_clone = requests_seen.clone();
        let server = tokio::spawn(async move {
            let mut player_posts = 0usize;
            let mut page_gets = 0usize;
            // Round 0: 1 sw.js_data GET + 6 tokenless client POSTs all LOGIN_REQUIRED.
            // Round 1: 1 fresh sw.js_data GET + 1 OK POST with the refreshed visitor.
            for _ in 0..9 {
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
                let Some(pos) = header_end else {
                    continue;
                };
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
                let (content_type, body) = if head.starts_with("GET /sw.js_data")
                    || head.starts_with("GET / ")
                {
                    page_gets += 1;
                    (
                        "application/json",
                        format!(")]}}'\n[[{{\"v\":\"CgtVISITOR{page_gets}ABCDEFGH1234567890\"}}]]"),
                    )
                } else {
                    player_posts += 1;
                    if player_posts <= 6 {
                        (
                            "application/json",
                            json!({
                                "playabilityStatus": {
                                    "status": "LOGIN_REQUIRED",
                                    "reason": "Sign in to confirm you're not a bot"
                                }
                            })
                            .to_string(),
                        )
                    } else {
                        ("application/json", PLAYER_FIXTURE.to_string())
                    }
                };
                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: {content_type}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(response.as_bytes()).await;
                let _ = socket.shutdown().await;
            }
        });

        let router = network::SplitRouter::default();
        let client = NetworkClient::new(
            core_models::VpnMode::DirectOnly,
            None,
            router,
            "OmniMusic/test",
        )
        .unwrap();
        let source = YtmSource::with_base_url(client, format!("http://{addr}"));
        let stream = source
            .resolve_video("K0HSD_i2DvA", &QualityProfile::default())
            .await
            .unwrap();
        assert_eq!(stream.codec, AudioCodec::Opus);
        server.await.unwrap();

        let requests = requests_seen.lock().unwrap();
        assert_eq!(requests.len(), 9);
        let post_count = requests
            .iter()
            .filter(|r| r.starts_with("POST /youtubei/v1/player"))
            .count();
        assert_eq!(post_count, 7);
        let get_count = requests
            .iter()
            .filter(|r| r.starts_with("GET /sw.js_data") || r.starts_with("GET / "))
            .count();
        assert_eq!(get_count, 2);
        let last = requests.last().unwrap();
        assert!(
            last.to_ascii_lowercase()
                .contains("x-goog-visitor-id: cgtvisitor2abcdefgh1234567890"),
            "{last}"
        );
    }
}
