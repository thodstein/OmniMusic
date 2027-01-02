//! Real YouTube Music InnerTube client: anonymous WEB_REMIX search plus player resolution across
//! several public clients. No account, cookie or paid API key is required.
//!
//! Player requests use the same visitor session that YouTube issues on its web pages and the
//! current client contracts (`VISIONOS 0.1`, `IOS_PRODUCER`, `IOS`, `ANDROID_VR`, `TVHTML5`)
//! that return direct `googlevideo` audio URLs without requiring a proof-of-origin token. Client
//! order and timeout come from `meta.ytm.innertube_clients` / `meta.ytm.timeout_ms` in
//! `config/endpoints_override.json` (with the built-in list as a safe fallback).
//!
//! If YouTube only returns ciphered `signatureCipher` formats (no direct `url`), returns a
//! bot-check, or the egress is blocked, resolution falls back to Piped/Invidious mirrors
//! (`meta.piped.mirrors`, `meta.invidious.mirrors`) before failing with an explicit error.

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
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::ytm_mirrors::{resolve_via_mirrors, MirrorConfig};

pub const YTM_DEFAULT_BASE_URL: &str = "https://music.youtube.com";
const WEB_REMIX_VERSION: &str = "1.20261213.16.00";
const WEB_VERSION: &str = "2.20261201.01.00";
const VISITOR_DATA_TTL: Duration = Duration::from_secs(6 * 60 * 60);
const BROWSER_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const CONSENT_COOKIE: &str = "SOCS=CAISAiAD";
/// Fallback transport timeout for a single InnerTube call when the endpoints config has no
/// valid `meta.ytm.timeout_ms`. Kept short so a blocked/unreachable YouTube (typical in RF
/// without VPN) fails over to mirrors/previews quickly instead of stalling playback.
const DEFAULT_INNERTUBE_TIMEOUT_MS: u64 = 8_000;
/// After a transport-level failure (timeout/TLS/connection reset) YouTube is considered
/// unreachable directly for this many milliseconds; all InnerTube calls fail fast during it.
const EGRESS_COOLDOWN_MS: u64 = 3 * 60 * 1000;
/// Shorter pause after Google's HTML "automated queries" block page (recovers faster).
const BLOCK_COOLDOWN_MS: u64 = 30 * 1000;
/// Consecutive playability failures after which a single InnerTube client is skipped for a while.
const CLIENT_FAILURE_COOLDOWN_THRESHOLD: u32 = 2;
const CLIENT_FAILURE_COOLDOWN_MS: u64 = 2 * 60 * 1000;
/// Diagnostics keep only short error strings (never raw HTML block pages).
const MAX_ERROR_TEXT_CHARS: usize = 160;
/// Built-in tokenless-capable client order used when the config has no valid client list.
const DEFAULT_INNERTUBE_CLIENTS: &[&str] = &[
    "VISIONOS_0_1",
    "IOS_PRODUCER",
    "ANDROID_VR",
    "IOS",
    "VISIONOS",
    "TVHTML5",
];
const EMBEDDED_ENDPOINTS: &str = include_str!("../../../../config/endpoints_override.json");
const YTM_UNREACHABLE_MESSAGE: &str = "YouTube Music недоступен напрямую (таймаут/блокировка сети) — включите встроенный VPN или используется резервный источник (SoundCloud)";

static YTM_EGRESS_DOWN_UNTIL_MS: std::sync::atomic::AtomicU64 =
    std::sync::atomic::AtomicU64::new(0);
/// Cooldown for the direct-IPv6 fallback so IPv4-only networks do not pay a DNS lookup on
/// every InnerTube request after the first IPv6 attempt failed.
static YTM_IPV6_DOWN_UNTIL_MS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
const IPV6_RETRY_COOLDOWN_MS: u64 = 60 * 1000;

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
    if let Ok(mut state) = diagnostics_state().lock() {
        state.egress_failures = state.egress_failures.saturating_add(1);
    }
}

fn mark_ytm_egress_ok() {
    YTM_EGRESS_DOWN_UNTIL_MS.store(0, std::sync::atomic::Ordering::Relaxed);
}

/// Clears the egress cooldown and all YTM diagnostics counters (used after the user enables a
/// VPN or by diagnostics/tests).
pub fn reset_ytm_egress_cooldown() {
    mark_ytm_egress_ok();
    reset_ytm_ipv6_cooldown();
    reset_ytm_diagnostics();
}

/// True when the direct-IPv6 fallback is not cooling down.
fn ipv6_fallback_available() -> bool {
    (now_ms().max(0) as u64) >= YTM_IPV6_DOWN_UNTIL_MS.load(std::sync::atomic::Ordering::Relaxed)
}

fn mark_ipv6_down() {
    let until = (now_ms().max(0) as u64).saturating_add(IPV6_RETRY_COOLDOWN_MS);
    YTM_IPV6_DOWN_UNTIL_MS.store(until, std::sync::atomic::Ordering::Relaxed);
}

fn reset_ytm_ipv6_cooldown() {
    YTM_IPV6_DOWN_UNTIL_MS.store(0, std::sync::atomic::Ordering::Relaxed);
}

/// Clears the per-client cooldowns and YTM diagnostics counters (keeps the egress cooldown).
pub fn reset_ytm_diagnostics() {
    if let Ok(mut state) = diagnostics_state().lock() {
        *state = YtmState::default();
    }
}

fn ytm_unreachable_error() -> SourceError {
    SourceError::Network(YTM_UNREACHABLE_MESSAGE.into())
}

// ---------------------------------------------------------------------------------------------
// YTM settings (config-driven clients / timeout / mirrors)
// ---------------------------------------------------------------------------------------------

/// Runtime YTM settings parsed from `config/endpoints_override.json`.
///
/// Supported keys: `meta.ytm.innertube_clients` (or `audio.ytm.innertube_clients`),
/// `meta.ytm.timeout_ms`, `meta.piped.mirrors`, `meta.invidious.mirrors`,
/// `audio.ytm_mirrors.enabled`, `audio.ytm_mirrors.budget_ms`. Unknown/invalid client names are
/// ignored; when no valid client name remains the built-in tokenless list is used.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct YtmSettings {
    pub innertube_clients: Vec<String>,
    pub timeout_ms: u64,
    pub mirrors: MirrorConfig,
}

impl Default for YtmSettings {
    fn default() -> Self {
        Self {
            innertube_clients: DEFAULT_INNERTUBE_CLIENTS
                .iter()
                .map(|name| (*name).to_string())
                .collect(),
            timeout_ms: DEFAULT_INNERTUBE_TIMEOUT_MS,
            mirrors: MirrorConfig::default(),
        }
    }
}

impl YtmSettings {
    /// Parses settings from a full or partial `endpoints_override.json` document.
    pub fn from_json(json: &str) -> Self {
        match serde_json::from_str::<Value>(json) {
            Ok(value) => Self::from_value(&value),
            Err(_) => Self::default(),
        }
    }

    /// Parses settings from a validated endpoints config.
    pub fn from_endpoints_config(config: &network::EndpointsConfig) -> Self {
        serde_json::to_value(config)
            .map(|value| Self::from_value(&value))
            .unwrap_or_default()
    }

    /// Parses settings from an already-parsed JSON document; never fails (falls back to defaults).
    pub fn from_value(value: &Value) -> Self {
        let client_values = value
            .pointer("/meta/ytm/innertube_clients")
            .and_then(Value::as_array)
            .or_else(|| {
                value
                    .pointer("/audio/ytm/innertube_clients")
                    .and_then(Value::as_array)
            });
        let mut clients: Vec<String> = Vec::new();
        if let Some(items) = client_values {
            for item in items {
                let Some(raw) = item.as_str() else {
                    continue;
                };
                let normalized = normalize_client_name(raw);
                if find_client_spec(&normalized).is_some() && !clients.contains(&normalized) {
                    clients.push(normalized);
                }
            }
        }
        if clients.is_empty() {
            clients = DEFAULT_INNERTUBE_CLIENTS
                .iter()
                .map(|name| (*name).to_string())
                .collect();
        }
        let timeout_ms = value
            .pointer("/meta/ytm/timeout_ms")
            .or_else(|| value.pointer("/audio/ytm/timeout_ms"))
            .and_then(parse_positive_u64)
            .unwrap_or(DEFAULT_INNERTUBE_TIMEOUT_MS);
        Self {
            innertube_clients: clients,
            timeout_ms,
            mirrors: MirrorConfig::from_endpoints_value(value),
        }
    }

    /// Per-request InnerTube timeout bounded to a sane range.
    pub fn timeout(&self) -> Duration {
        Duration::from_millis(self.timeout_ms.clamp(1, 60_000))
    }
}

fn default_ytm_settings() -> &'static YtmSettings {
    static SETTINGS: OnceLock<YtmSettings> = OnceLock::new();
    SETTINGS.get_or_init(|| YtmSettings::from_json(EMBEDDED_ENDPOINTS))
}

fn parse_positive_u64(value: &Value) -> Option<u64> {
    value
        .as_u64()
        .or_else(|| {
            value
                .as_str()
                .and_then(|text| text.trim().parse::<u64>().ok())
        })
        .filter(|parsed| *parsed > 0)
}

// ---------------------------------------------------------------------------------------------
// Diagnostics & per-client backoff
// ---------------------------------------------------------------------------------------------

/// Per-client InnerTube counters for the Diagnostics screen.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, Default)]
pub struct YtmClientDiagnostics {
    pub name: String,
    pub attempts: u64,
    pub successes: u64,
    pub failures: u64,
    pub consecutive_failures: u32,
    pub cooldown_remaining_ms: u64,
    pub last_error: Option<String>,
}

/// Per-mirror Piped/Invidious counters for the Diagnostics screen.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, Default)]
pub struct YtmMirrorDiagnostics {
    pub kind: String,
    pub mirror: String,
    pub attempts: u64,
    pub wins: u64,
    pub failures: u64,
    pub last_error: Option<String>,
}

/// Process-wide YTM diagnostics snapshot (short messages only, no raw HTML pages).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, Default)]
pub struct YtmDiagnostics {
    pub egress_available: bool,
    pub egress_cooldown_remaining_ms: u64,
    pub egress_failures: u64,
    pub innertube_attempts: u64,
    pub innertube_successes: u64,
    pub innertube_failures: u64,
    pub mirror_attempts: u64,
    pub mirror_wins: u64,
    pub mirror_failures: u64,
    pub clients: Vec<YtmClientDiagnostics>,
    pub mirrors: Vec<YtmMirrorDiagnostics>,
    pub last_error: Option<String>,
}

#[derive(Debug, Default)]
struct YtmState {
    egress_failures: u64,
    innertube_attempts: u64,
    innertube_successes: u64,
    innertube_failures: u64,
    mirror_attempts: u64,
    mirror_wins: u64,
    mirror_failures: u64,
    clients: HashMap<String, ClientCounter>,
    mirrors: HashMap<String, MirrorCounter>,
    last_error: Option<String>,
}

#[derive(Debug, Default)]
struct ClientCounter {
    attempts: u64,
    successes: u64,
    failures: u64,
    consecutive_failures: u32,
    cooldown_until_ms: u64,
    last_error: Option<String>,
}

#[derive(Debug, Default)]
struct MirrorCounter {
    kind: String,
    mirror: String,
    attempts: u64,
    wins: u64,
    failures: u64,
    last_error: Option<String>,
}

fn diagnostics_state() -> &'static Mutex<YtmState> {
    static STATE: OnceLock<Mutex<YtmState>> = OnceLock::new();
    STATE.get_or_init(|| Mutex::new(YtmState::default()))
}

fn now_epoch_ms_u64() -> u64 {
    now_ms().max(0) as u64
}

/// Returns the bare message of a `SourceError` without the enum's Display prefix.
pub(crate) fn source_error_text(err: &SourceError) -> String {
    match err {
        SourceError::Network(message)
        | SourceError::Parse(message)
        | SourceError::Unsupported(message) => message.clone(),
        SourceError::NotFound => "no matching stream found".into(),
        SourceError::Expired => "stream URL expired and must be re-resolved".into(),
        SourceError::ProxyUnavailable => {
            "proxy is required for this route but is not running".into()
        }
    }
}

/// Collapses whitespace, strips HTML tags and caps the length of a diagnostic error message.
pub(crate) fn short_error_text(message: &str) -> String {
    let mut out = String::new();
    let mut in_tag = false;
    let mut chars = 0usize;
    for ch in message.chars() {
        if chars >= MAX_ERROR_TEXT_CHARS {
            break;
        }
        match ch {
            '<' => in_tag = true,
            '>' => in_tag = false,
            _ if in_tag => {}
            '\n' | '\r' | '\t' => {
                if !out.ends_with(' ') {
                    out.push(' ');
                    chars += 1;
                }
            }
            ch if ch.is_control() => {}
            ch => {
                out.push(ch);
                chars += 1;
            }
        }
    }
    let trimmed = out.trim();
    if trimmed.is_empty() {
        return "unknown error".into();
    }
    let truncated: String = trimmed.chars().take(MAX_ERROR_TEXT_CHARS).collect();
    if trimmed.chars().count() > MAX_ERROR_TEXT_CHARS {
        let mut tail: String = truncated
            .chars()
            .take(MAX_ERROR_TEXT_CHARS.saturating_sub(1))
            .collect();
        tail.push('…');
        tail
    } else {
        truncated
    }
}

fn record_client_attempt(name: &str) {
    if let Ok(mut state) = diagnostics_state().lock() {
        state.innertube_attempts = state.innertube_attempts.saturating_add(1);
        let entry = state.clients.entry(name.to_string()).or_default();
        entry.attempts = entry.attempts.saturating_add(1);
    }
}

fn record_client_success(name: &str) {
    if let Ok(mut state) = diagnostics_state().lock() {
        state.innertube_successes = state.innertube_successes.saturating_add(1);
        let entry = state.clients.entry(name.to_string()).or_default();
        entry.successes = entry.successes.saturating_add(1);
        entry.consecutive_failures = 0;
        entry.cooldown_until_ms = 0;
        entry.last_error = None;
    }
}

fn record_client_failure(name: &str, error: &str) {
    let short = short_error_text(error);
    let now = now_epoch_ms_u64();
    if let Ok(mut state) = diagnostics_state().lock() {
        state.innertube_failures = state.innertube_failures.saturating_add(1);
        state.last_error = Some(short.clone());
        let entry = state.clients.entry(name.to_string()).or_default();
        entry.failures = entry.failures.saturating_add(1);
        entry.consecutive_failures = entry.consecutive_failures.saturating_add(1);
        entry.last_error = Some(short);
        if entry.consecutive_failures >= CLIENT_FAILURE_COOLDOWN_THRESHOLD {
            entry.cooldown_until_ms = now.saturating_add(CLIENT_FAILURE_COOLDOWN_MS);
        }
    }
}

fn client_cooldown_remaining_ms(name: &str) -> u64 {
    let Ok(state) = diagnostics_state().lock() else {
        return 0;
    };
    state
        .clients
        .get(name)
        .map(|entry| entry.cooldown_until_ms.saturating_sub(now_epoch_ms_u64()))
        .unwrap_or(0)
}

pub(crate) fn record_mirror_attempt(kind: &str, mirror: &str) {
    if let Ok(mut state) = diagnostics_state().lock() {
        state.mirror_attempts = state.mirror_attempts.saturating_add(1);
        let key = format!("{kind}:{mirror}");
        let entry = state.mirrors.entry(key).or_insert_with(|| MirrorCounter {
            kind: kind.to_string(),
            mirror: mirror.to_string(),
            ..Default::default()
        });
        entry.attempts = entry.attempts.saturating_add(1);
    }
}

pub(crate) fn record_mirror_win(kind: &str, mirror: &str) {
    if let Ok(mut state) = diagnostics_state().lock() {
        state.mirror_wins = state.mirror_wins.saturating_add(1);
        let key = format!("{kind}:{mirror}");
        let entry = state.mirrors.entry(key).or_insert_with(|| MirrorCounter {
            kind: kind.to_string(),
            mirror: mirror.to_string(),
            ..Default::default()
        });
        entry.wins = entry.wins.saturating_add(1);
    }
}

pub(crate) fn record_mirror_failure(kind: &str, mirror: &str, error: &str) {
    let short = short_error_text(error);
    if let Ok(mut state) = diagnostics_state().lock() {
        state.mirror_failures = state.mirror_failures.saturating_add(1);
        state.last_error = Some(short.clone());
        let key = format!("{kind}:{mirror}");
        let entry = state.mirrors.entry(key).or_insert_with(|| MirrorCounter {
            kind: kind.to_string(),
            mirror: mirror.to_string(),
            ..Default::default()
        });
        entry.failures = entry.failures.saturating_add(1);
        entry.last_error = Some(short);
    }
}

/// Snapshot of the process-wide YTM counters (for the Diagnostics UI).
pub fn ytm_diagnostics() -> YtmDiagnostics {
    let now = now_epoch_ms_u64();
    let (
        egress_failures,
        innertube_attempts,
        innertube_successes,
        innertube_failures,
        mirror_attempts,
        mirror_wins,
        mirror_failures,
        clients,
        mirrors,
        last_error,
    ) = {
        let state = diagnostics_state()
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let mut clients: Vec<YtmClientDiagnostics> = state
            .clients
            .iter()
            .map(|(name, entry)| YtmClientDiagnostics {
                name: name.clone(),
                attempts: entry.attempts,
                successes: entry.successes,
                failures: entry.failures,
                consecutive_failures: entry.consecutive_failures,
                cooldown_remaining_ms: entry.cooldown_until_ms.saturating_sub(now),
                last_error: entry.last_error.clone(),
            })
            .collect();
        clients.sort_by(|left, right| left.name.cmp(&right.name));
        let mut mirrors: Vec<YtmMirrorDiagnostics> = state
            .mirrors
            .values()
            .map(|entry| YtmMirrorDiagnostics {
                kind: entry.kind.clone(),
                mirror: entry.mirror.clone(),
                attempts: entry.attempts,
                wins: entry.wins,
                failures: entry.failures,
                last_error: entry.last_error.clone(),
            })
            .collect();
        mirrors.sort_by(|left, right| {
            (left.kind.as_str(), left.mirror.as_str())
                .cmp(&(right.kind.as_str(), right.mirror.as_str()))
        });
        (
            state.egress_failures,
            state.innertube_attempts,
            state.innertube_successes,
            state.innertube_failures,
            state.mirror_attempts,
            state.mirror_wins,
            state.mirror_failures,
            clients,
            mirrors,
            state.last_error.clone(),
        )
    };
    YtmDiagnostics {
        egress_available: ytm_egress_available(),
        egress_cooldown_remaining_ms: ytm_cooldown_remaining_ms(),
        egress_failures,
        innertube_attempts,
        innertube_successes,
        innertube_failures,
        mirror_attempts,
        mirror_wins,
        mirror_failures,
        clients,
        mirrors,
        last_error,
    }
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
    settings: YtmSettings,
}

impl YtmSource {
    pub fn new(network: NetworkClient) -> Self {
        Self::with_base_url(network, YTM_DEFAULT_BASE_URL)
    }

    /// Uses the embedded `config/endpoints_override.json` defaults (client list, timeout,
    /// Piped/Invidious mirrors).
    pub fn with_base_url(network: NetworkClient, base_url: impl Into<String>) -> Self {
        Self::with_settings(network, base_url, default_ytm_settings().clone())
    }

    /// Builds a source with explicit settings (used by hot-reload wiring and tests).
    pub fn with_settings(
        network: NetworkClient,
        base_url: impl Into<String>,
        settings: YtmSettings,
    ) -> Self {
        Self {
            network,
            base_url: base_url.into().trim_end_matches('/').to_string(),
            settings,
        }
    }

    pub fn base_url(&self) -> &str {
        &self.base_url
    }

    pub fn settings(&self) -> &YtmSettings {
        &self.settings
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

    /// Asks YouTube's `visitor_id` endpoint for an anonymous session id. Unlike page scraping
    /// this is a small JSON call and it goes through the shared InnerTube POST path, so the
    /// direct-IPv6 fallback works for it too.
    async fn fetch_visitor_via_api(&self) -> Option<String> {
        let origin = self.base_url.trim_end_matches('/').to_string();
        let url = format!("{origin}/youtubei/v1/visitor_id?prettyPrint=false");
        let body = json!({
            "context": {
                "client": {
                    "clientName": "WEB_REMIX",
                    "clientVersion": WEB_REMIX_VERSION,
                    "hl": "en",
                    "gl": "US"
                }
            }
        });
        let headers = vec![
            ("User-Agent".to_string(), BROWSER_UA.to_string()),
            ("Accept-Language".to_string(), "en-US,en;q=0.9".to_string()),
            ("Origin".to_string(), origin.clone()),
            ("Referer".to_string(), format!("{origin}/")),
        ];
        match post_inner_tube(
            &self.network,
            &url,
            &body,
            &headers,
            self.settings.timeout(),
        )
        .await
        {
            Ok(value) => response_visitor_data(&value),
            Err(_) => None,
        }
    }

    async fn fetch_visitor_data(&self, url: &str) -> Option<String> {
        // Preferred source (donor protocol): `sw.js_data` returns a JSON array whose first
        // visitorData string matches `Cg[ts]...`; falls back to the `visitor_id` JSON endpoint
        // and finally to scanning the HTML page.
        let timeout = self.settings.timeout();
        let origin = self.base_url.trim_end_matches('/').to_string();
        let sw_url = format!("{origin}/sw.js_data");
        if let Ok((client, _)) = self.network.client_for_url(&sw_url) {
            if let Ok(response) = client
                .get(&sw_url)
                .header(reqwest::header::USER_AGENT, BROWSER_UA)
                .header(reqwest::header::ACCEPT_LANGUAGE, "en-US,en;q=0.9")
                .header(reqwest::header::COOKIE, CONSENT_COOKIE)
                .timeout(timeout)
                .send()
                .await
            {
                mark_ytm_egress_ok();
                if response.status().is_success() {
                    if let Ok(body) = response.text().await {
                        if let Some(found) = extract_visitor_from_sw_data(&body) {
                            return Some(found);
                        }
                    }
                }
            }
        }
        if let Some(found) = self.fetch_visitor_via_api().await {
            return Some(found);
        }
        let (client, _) = self.network.client_for_url(url).ok()?;
        let response = client
            .get(url)
            .header(reqwest::header::USER_AGENT, BROWSER_UA)
            .header(reqwest::header::ACCEPT_LANGUAGE, "en-US,en;q=0.9")
            .header(reqwest::header::COOKIE, CONSENT_COOKIE)
            .timeout(timeout)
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
            match post_inner_tube(
                &self.network,
                &url,
                &body,
                &headers,
                self.settings.timeout(),
            )
            .await
            {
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

    /// Resolves an audio-only stream for a YouTube video id: tries the configured tokenless
    /// InnerTube clients first, then falls back to Piped/Invidious mirrors.
    pub async fn resolve_video(
        &self,
        video_id: &str,
        quality: &QualityProfile,
    ) -> Result<AudioStreamResult, SourceError> {
        if video_id.trim().is_empty() {
            return Err(SourceError::Unsupported("empty YouTube video id".into()));
        }
        let timeout = self.settings.timeout();
        let url = format!(
            "{}/youtubei/v1/player?key={}&prettyPrint=false",
            self.player_base_url(),
            core_models::public_keys::innertube_web_key()
        );
        let mut last_errors: Vec<String> = Vec::new();
        let mut unreachable = false;
        if !ytm_egress_available() {
            unreachable = true;
            last_errors.push(format!(
                "InnerTube egress cooldown active ({}s remaining)",
                ytm_cooldown_remaining_ms() / 1000
            ));
        } else {
            // Round 0 fetches a visitor id (donor protocol: VISIONOS 0.1 works best with a
            // visitor); round 1 refreshes it and retries only after a bot-check response. A
            // transport error aborts the InnerTube loop immediately (egress is blocked) so the
            // mirror fallback / cascade takes over quickly.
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
                let mut skipped_cooldown = 0usize;
                for client in
                    player_clients_for_names(visitor.as_deref(), &self.settings.innertube_clients)
                {
                    if client_cooldown_remaining_ms(client.name) > 0 {
                        skipped_cooldown += 1;
                        continue;
                    }
                    record_client_attempt(client.name);
                    let body = player_request_body(&client, video_id);
                    let headers = player_headers(&client, visitor.as_deref());
                    let response = match post_inner_tube(
                        &self.network,
                        &url,
                        &body,
                        &headers,
                        timeout,
                    )
                    .await
                    {
                        Ok(value) => value,
                        Err(err) => {
                            let is_network = matches!(err, SourceError::Network(_));
                            let message = format!("{}: {err}", client.name);
                            record_client_failure(client.name, &message);
                            errors.push(message);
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
                        Ok(stream) => {
                            record_client_success(client.name);
                            return Ok(finalize_player_stream(stream, &client));
                        }
                        Err(err) => {
                            let message = format!("{}: {err}", client.name);
                            // A bot check is tied to the egress address; the same request over
                            // direct IPv6 (a different network path) often succeeds.
                            if is_bot_check_error(&message) && ipv6_fallback_available() {
                                match post_json_via_ipv6(&url, &body, &headers, timeout).await {
                                    Ok(retried) => {
                                        if let Some(fresh) = response_visitor_data(&retried) {
                                            self.store_visitor(&fresh);
                                        }
                                        match parse_player_response(
                                            &retried,
                                            client.user_agent,
                                            quality,
                                        ) {
                                            Ok(stream) => {
                                                record_client_success(client.name);
                                                return Ok(finalize_player_stream(stream, &client));
                                            }
                                            Err(_) => mark_ipv6_down(),
                                        }
                                    }
                                    Err(_) => mark_ipv6_down(),
                                }
                            }
                            record_client_failure(client.name, &message);
                            errors.push(message);
                        }
                    }
                }
                if transport_failed {
                    unreachable = true;
                    break;
                }
                let bot_checked = errors.iter().any(|error| is_bot_check_error(error));
                if errors.is_empty() && skipped_cooldown > 0 {
                    errors.push(format!(
                        "all tokenless InnerTube clients are in cooldown ({skipped_cooldown} skipped)"
                    ));
                }
                last_errors = errors;
                if !bot_checked {
                    break;
                }
            }
        }

        // InnerTube failed or its egress is blocked: mirror hosts may still be reachable.
        let mirror_suffix = if self.settings.mirrors.has_mirrors() {
            match resolve_via_mirrors(video_id, &self.settings.mirrors, &self.network, quality)
                .await
            {
                Ok(mirror) => return Ok(mirror.stream),
                Err(err) => format!(
                    "; Piped/Invidious mirrors: {}",
                    short_error_text(&source_error_text(&err))
                ),
            }
        } else {
            String::new()
        };

        if unreachable {
            return Err(SourceError::Network(format!(
                "{YTM_UNREACHABLE_MESSAGE}{mirror_suffix}"
            )));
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
            "no direct playable audio format returned by InnerTube ({}){hint}{mirror_suffix}",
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

const UA_IOS: &str =
    "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_0 like Mac OS X;)";
const UA_IOS_PRODUCER: &str =
    "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)";
const UA_VISIONOS_0_1: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15";
const UA_VISIONOS: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";
const UA_TVHTML5: &str = "Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/2.4.0 TV Safari/538.1";
const UA_ANDROID_VR: &str = "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip";
const UA_ANDROID_VR_1_61: &str = "com.google.android.apps.youtube.vr.oculus/1.61.48 (Linux; U; Android 12; en_US; Quest 3; Build/SQ3A.220605.009.A1; Cronet/132.0.6808.3)";
const UA_ANDROID_VR_1_43: &str = "com.google.android.apps.youtube.vr.oculus/1.43.32 (Linux; U; Android 12; en_US; Quest 3; Build/SQ3A.220605.009.A1; Cronet/107.0.5284.2)";
const UA_ANDROID_VR_1_37: &str = "com.google.android.apps.youtube.vr.oculus/1.37 (Linux; U; Android 12; en_US; Quest 3; Build/SQ3A.220605.009.A1; Cronet/107.0.5284.2)";
// Donor table (donors/YumaPlayer/.../YouTubeClient.kt) for web/Android/iOS variants.
const UA_WEB: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36";
const UA_WEB_REMIX: &str =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:140.0) Gecko/20100101 Firefox/140.0";
const UA_MWEB: &str = "Mozilla/5.0 (Linux; Android 15; Pixel 9 Pro) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Mobile Safari/537.36";
const UA_TVHTML5_EMBEDDED: &str = "Mozilla/5.0 (PlayStation; PlayStation 4/12.02) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.4 Safari/605.1.15";
const UA_ANDROID: &str = "com.google.android.youtube/21.10.38 (Linux; U; Android 15; en_US; Pixel 9 Pro; Build/AP4A.250205.002; Cronet/132.0.6834.79) gzip";
const UA_ANDROID_MUSIC: &str = "com.google.android.apps.youtube.music/7.27.52 (Linux; U; Android 15; en_US; Pixel 9 Pro; Build/AP4A.250205.002; Cronet/132.0.6834.79) gzip";
const UA_ANDROID_CREATOR: &str = "com.google.android.apps.youtube.creator/23.47.101 (Linux; U; Android 15; en_US; Pixel 9 Pro Fold; Build/AP3A.241005.015.A2; Cronet/132.0.6779.0)";
const UA_ANDROID_TESTSUITE: &str = "com.google.android.youtube/1.9 (Linux; U; Android 15; en_US; Pixel 9 Pro; Build/AP4A.250205.002) gzip";
const UA_ANDROID_UNPLUGGED: &str = "com.google.android.apps.youtube.unplugged/8.49.0 (Linux; U; Android 15; en_US; Pixel 9 Pro; Build/AP4A.250205.002; Cronet/132.0.6834.79) gzip";
const UA_IOS_MUSIC: &str =
    "com.google.ios.youtubemusic/7.27.0 (iPhone16,2; U; CPU iOS 17_5_1 like Mac OS X;)";
const UA_IPADOS: &str =
    "com.google.ios.youtube/19.22.3 (iPad7,6; U; CPU iPadOS 17_7_10 like Mac OS X; en-US)";

#[derive(Clone, Copy)]
struct ClientSpec {
    name: &'static str,
    /// Value for `X-YouTube-Client-Name`.
    header_name: &'static str,
    /// Value for `X-YouTube-Client-Version`.
    client_version: &'static str,
    user_agent: &'static str,
    /// `Origin` / `X-Origin` for web-like clients; native clients send none.
    origin: Option<&'static str>,
    referer: Option<&'static str>,
    context: fn() -> Value,
}

fn visionos_0_1_context() -> Value {
    json!({
        "clientName": "VISIONOS",
        "clientVersion": "0.1",
        "deviceMake": "Apple",
        "deviceModel": "RealityDevice14,1",
        "osName": "visionOS",
        "osVersion": "1.3.21O771",
        "userAgent": UA_VISIONOS_0_1
    })
}

fn ios_producer_context() -> Value {
    json!({
        "clientName": "IOS_PRODUCER",
        "clientVersion": "0.147.945",
        "deviceMake": "Apple",
        "deviceModel": "iPhone16,2",
        "osName": "iPhone",
        "osVersion": "18.3.2.22D82",
        "platform": "MOBILE",
        "userAgent": UA_IOS_PRODUCER
    })
}

fn android_vr_context() -> Value {
    json!({
        "clientName": "ANDROID_VR",
        "clientVersion": "1.65.10",
        "deviceMake": "Oculus",
        "deviceModel": "Quest 3",
        "androidSdkVersion": 32,
        "osName": "Android",
        "osVersion": "12L",
        "platform": "MOBILE",
        "userAgent": UA_ANDROID_VR
    })
}

fn android_vr_1_61_context() -> Value {
    json!({
        "clientName": "ANDROID_VR",
        "clientVersion": "1.61.48",
        "deviceMake": "Oculus",
        "deviceModel": "Quest 3",
        "androidSdkVersion": 32,
        "buildId": "SQ3A.220605.009.A1",
        "cronetVersion": "132.0.6808.3",
        "osName": "Android",
        "osVersion": "12",
        "platform": "MOBILE",
        "userAgent": UA_ANDROID_VR_1_61
    })
}

fn android_vr_1_43_context() -> Value {
    json!({
        "clientName": "ANDROID_VR",
        "clientVersion": "1.43.32",
        "deviceMake": "Oculus",
        "deviceModel": "Quest 3",
        "androidSdkVersion": 32,
        "buildId": "SQ3A.220605.009.A1",
        "cronetVersion": "107.0.5284.2",
        "osName": "Android",
        "osVersion": "12",
        "platform": "MOBILE",
        "userAgent": UA_ANDROID_VR_1_43
    })
}

fn android_vr_1_37_context() -> Value {
    json!({
        "clientName": "ANDROID_VR",
        "clientVersion": "1.37",
        "deviceMake": "Oculus",
        "deviceModel": "Quest 3",
        "androidSdkVersion": 32,
        "osName": "Android",
        "osVersion": "12",
        "platform": "MOBILE",
        "userAgent": UA_ANDROID_VR_1_37
    })
}

fn ios_context() -> Value {
    json!({
        "clientName": "IOS",
        "clientVersion": "20.10.4",
        "deviceMake": "Apple",
        "deviceModel": "iPhone16,2",
        "osName": "iPhone",
        "osVersion": "18.3.0.22D72",
        "platform": "MOBILE",
        "userAgent": UA_IOS
    })
}

fn visionos_context() -> Value {
    json!({
        "clientName": "VISIONOS",
        "clientVersion": "1.02",
        "deviceMake": "Apple",
        "deviceModel": "RealityDevice17,1",
        "osName": "visionOS",
        "osVersion": "26.5.23O471",
        "userAgent": UA_VISIONOS
    })
}

fn tvhtml5_context() -> Value {
    json!({
        "clientName": "TVHTML5",
        "clientVersion": "5.20260707",
        "deviceMake": "Samsung",
        "deviceModel": "UKS9800",
        "osName": "Tizen",
        "osVersion": "2.4.0",
        "userAgent": UA_TVHTML5
    })
}

fn web_context(client_name: &str, client_version: &str, user_agent: &str) -> Value {
    json!({
        "clientName": client_name,
        "clientVersion": client_version,
        "browserName": "Chrome",
        "browserVersion": "141.0.0.0",
        "osName": "Windows",
        "osVersion": "10.0",
        "platform": "DESKTOP",
        "userAgent": user_agent
    })
}

fn web_remix_client_context() -> Value {
    json!({
        "clientName": "WEB_REMIX",
        "clientVersion": WEB_REMIX_VERSION,
        "browserName": "Firefox",
        "browserVersion": "140.0",
        "osName": "Windows",
        "osVersion": "10.0",
        "platform": "DESKTOP",
        "userAgent": UA_WEB_REMIX
    })
}

fn web_context_web() -> Value {
    web_context("WEB", WEB_VERSION, UA_WEB)
}

fn web_creator_context() -> Value {
    web_context("WEB_CREATOR", "1.20260114.00.00", UA_WEB)
}

fn web_embedded_context() -> Value {
    web_context("WEB_EMBEDDED_PLAYER", "1.20260114.00.00", UA_WEB)
}

fn mweb_context() -> Value {
    json!({
        "clientName": "MWEB",
        "clientVersion": "2.20260114.00.00",
        "browserName": "Chrome",
        "browserVersion": "141.0.0.0",
        "osName": "Android",
        "osVersion": "15",
        "platform": "MOBILE",
        "userAgent": UA_MWEB
    })
}

fn tvhtml5_embedded_context() -> Value {
    json!({
        "clientName": "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
        "clientVersion": "2.0",
        "deviceMake": "Sony",
        "deviceModel": "PlayStation 4",
        "osName": "PlayStation",
        "osVersion": "12.02",
        "userAgent": UA_TVHTML5_EMBEDDED
    })
}

fn android_context() -> Value {
    json!({
        "clientName": "ANDROID",
        "clientVersion": "21.10.38",
        "androidSdkVersion": 35,
        "osName": "Android",
        "osVersion": "15",
        "deviceMake": "Google",
        "deviceModel": "Pixel 9 Pro",
        "platform": "MOBILE",
        "userAgent": UA_ANDROID
    })
}

fn android_music_context() -> Value {
    json!({
        "clientName": "ANDROID_MUSIC",
        "clientVersion": "7.27.52",
        "androidSdkVersion": 35,
        "osName": "Android",
        "osVersion": "15",
        "deviceMake": "Google",
        "deviceModel": "Pixel 9 Pro",
        "buildId": "AP4A.250205.002",
        "cronetVersion": "132.0.6834.79",
        "platform": "MOBILE",
        "userAgent": UA_ANDROID_MUSIC
    })
}

fn android_creator_context() -> Value {
    json!({
        "clientName": "ANDROID_CREATOR",
        "clientVersion": "23.47.101",
        "androidSdkVersion": 35,
        "osName": "Android",
        "osVersion": "15",
        "deviceMake": "Google",
        "deviceModel": "Pixel 9 Pro Fold",
        "buildId": "AP3A.241005.015.A2",
        "cronetVersion": "132.0.6779.0",
        "platform": "MOBILE",
        "userAgent": UA_ANDROID_CREATOR
    })
}

fn android_testsuite_context() -> Value {
    json!({
        "clientName": "ANDROID_TESTSUITE",
        "clientVersion": "1.9",
        "androidSdkVersion": 35,
        "osName": "Android",
        "osVersion": "15",
        "deviceMake": "Google",
        "deviceModel": "Pixel 9 Pro",
        "platform": "MOBILE",
        "userAgent": UA_ANDROID_TESTSUITE
    })
}

fn android_unplugged_context() -> Value {
    json!({
        "clientName": "ANDROID_UNPLUGGED",
        "clientVersion": "8.49.0",
        "androidSdkVersion": 35,
        "osName": "Android",
        "osVersion": "15",
        "deviceMake": "Google",
        "deviceModel": "Pixel 9 Pro",
        "cronetVersion": "132.0.6834.79",
        "platform": "MOBILE",
        "userAgent": UA_ANDROID_UNPLUGGED
    })
}

fn ios_music_context() -> Value {
    json!({
        "clientName": "IOS_MUSIC",
        "clientVersion": "7.27.0",
        "osName": "iOS",
        "osVersion": "17.5.1.21F90",
        "deviceMake": "Apple",
        "deviceModel": "iPhone16,2",
        "platform": "MOBILE",
        "userAgent": UA_IOS_MUSIC
    })
}

fn ipados_context() -> Value {
    json!({
        "clientName": "IOS",
        "clientVersion": "19.22.3",
        "osName": "iPadOS",
        "osVersion": "17.7.10.21H450",
        "deviceMake": "Apple",
        "deviceModel": "iPad7,6",
        "platform": "MOBILE",
        "userAgent": UA_IPADOS
    })
}

/// Built-in client definitions. Values for existing clients are preserved; additional clients
/// come from the YumaPlayer donor table (`YouTubeClient.kt`) and can be selected through
/// `meta.ytm.innertube_clients`.
const CLIENT_SPECS: &[ClientSpec] = &[
    ClientSpec {
        name: "VISIONOS_0_1",
        header_name: "101",
        client_version: "0.1",
        user_agent: UA_VISIONOS_0_1,
        origin: None,
        referer: None,
        context: visionos_0_1_context,
    },
    ClientSpec {
        name: "IOS_PRODUCER",
        header_name: "92",
        client_version: "0.147.945",
        user_agent: UA_IOS_PRODUCER,
        origin: None,
        referer: None,
        context: ios_producer_context,
    },
    ClientSpec {
        name: "ANDROID_VR",
        header_name: "28",
        client_version: "1.65.10",
        user_agent: UA_ANDROID_VR,
        origin: None,
        referer: None,
        context: android_vr_context,
    },
    ClientSpec {
        name: "IOS",
        header_name: "5",
        client_version: "20.10.4",
        user_agent: UA_IOS,
        origin: None,
        referer: None,
        context: ios_context,
    },
    ClientSpec {
        name: "VISIONOS",
        header_name: "101",
        client_version: "1.02",
        user_agent: UA_VISIONOS,
        origin: None,
        referer: None,
        context: visionos_context,
    },
    ClientSpec {
        name: "TVHTML5",
        header_name: "7",
        client_version: "5.20260707",
        user_agent: UA_TVHTML5,
        origin: Some("https://www.youtube.com"),
        referer: Some("https://www.youtube.com/tv"),
        context: tvhtml5_context,
    },
    ClientSpec {
        name: "WEB_REMIX",
        header_name: "67",
        client_version: "1.20261213.16.00",
        user_agent: UA_WEB_REMIX,
        origin: Some("https://music.youtube.com"),
        referer: Some("https://music.youtube.com/"),
        context: web_remix_client_context,
    },
    ClientSpec {
        name: "WEB",
        header_name: "1",
        client_version: WEB_VERSION,
        user_agent: UA_WEB,
        origin: Some("https://www.youtube.com"),
        referer: Some("https://www.youtube.com/"),
        context: web_context_web,
    },
    ClientSpec {
        name: "WEB_CREATOR",
        header_name: "62",
        client_version: "1.20260114.00.00",
        user_agent: UA_WEB,
        origin: Some("https://www.youtube.com"),
        referer: Some("https://www.youtube.com/"),
        context: web_creator_context,
    },
    ClientSpec {
        name: "WEB_EMBEDDED_PLAYER",
        header_name: "56",
        client_version: "1.20260114.00.00",
        user_agent: UA_WEB,
        origin: Some("https://www.youtube.com"),
        referer: Some("https://www.youtube.com/"),
        context: web_embedded_context,
    },
    ClientSpec {
        name: "MWEB",
        header_name: "2",
        client_version: "2.20260114.00.00",
        user_agent: UA_MWEB,
        origin: Some("https://www.youtube.com"),
        referer: Some("https://www.youtube.com/"),
        context: mweb_context,
    },
    ClientSpec {
        name: "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
        header_name: "85",
        client_version: "2.0",
        user_agent: UA_TVHTML5_EMBEDDED,
        origin: Some("https://www.youtube.com"),
        referer: Some("https://www.youtube.com/tv"),
        context: tvhtml5_embedded_context,
    },
    ClientSpec {
        name: "ANDROID",
        header_name: "3",
        client_version: "21.10.38",
        user_agent: UA_ANDROID,
        origin: None,
        referer: None,
        context: android_context,
    },
    ClientSpec {
        name: "ANDROID_MUSIC",
        header_name: "21",
        client_version: "7.27.52",
        user_agent: UA_ANDROID_MUSIC,
        origin: None,
        referer: None,
        context: android_music_context,
    },
    ClientSpec {
        name: "ANDROID_CREATOR",
        header_name: "14",
        client_version: "23.47.101",
        user_agent: UA_ANDROID_CREATOR,
        origin: None,
        referer: None,
        context: android_creator_context,
    },
    ClientSpec {
        name: "ANDROID_TESTSUITE",
        header_name: "30",
        client_version: "1.9",
        user_agent: UA_ANDROID_TESTSUITE,
        origin: None,
        referer: None,
        context: android_testsuite_context,
    },
    ClientSpec {
        name: "ANDROID_UNPLUGGED",
        header_name: "29",
        client_version: "8.49.0",
        user_agent: UA_ANDROID_UNPLUGGED,
        origin: None,
        referer: None,
        context: android_unplugged_context,
    },
    ClientSpec {
        name: "IOS_MUSIC",
        header_name: "26",
        client_version: "7.27.0",
        user_agent: UA_IOS_MUSIC,
        origin: None,
        referer: None,
        context: ios_music_context,
    },
    ClientSpec {
        name: "IPADOS",
        header_name: "5",
        client_version: "19.22.3",
        user_agent: UA_IPADOS,
        origin: None,
        referer: None,
        context: ipados_context,
    },
    ClientSpec {
        name: "ANDROID_VR_1_61_48",
        header_name: "28",
        client_version: "1.61.48",
        user_agent: UA_ANDROID_VR_1_61,
        origin: None,
        referer: None,
        context: android_vr_1_61_context,
    },
    ClientSpec {
        name: "ANDROID_VR_1_43_32",
        header_name: "28",
        client_version: "1.43.32",
        user_agent: UA_ANDROID_VR_1_43,
        origin: None,
        referer: None,
        context: android_vr_1_43_context,
    },
    ClientSpec {
        name: "ANDROID_VR_NO_AUTH",
        header_name: "28",
        client_version: "1.37",
        user_agent: UA_ANDROID_VR_1_37,
        origin: None,
        referer: None,
        context: android_vr_1_37_context,
    },
];

fn normalize_client_name(raw: &str) -> String {
    let mut out = String::new();
    let mut last_underscore = false;
    for ch in raw.trim().chars() {
        if ch.is_ascii_alphanumeric() {
            out.push(ch.to_ascii_uppercase());
            last_underscore = false;
        } else if !last_underscore && !out.is_empty() {
            out.push('_');
            last_underscore = true;
        }
    }
    while out.ends_with('_') {
        out.pop();
    }
    out
}

fn find_client_spec(name: &str) -> Option<&'static ClientSpec> {
    let normalized = normalize_client_name(name);
    let canonical = match normalized.as_str() {
        "MOBILE" => "ANDROID",
        "WEB_SAFARI" => "WEB",
        "WEB_MUSIC" => "WEB_REMIX",
        other => other,
    };
    CLIENT_SPECS.iter().find(|spec| spec.name == canonical)
}

fn build_player_client(spec: &'static ClientSpec, visitor_data: Option<&str>) -> PlayerClient {
    PlayerClient {
        name: spec.name,
        header_name: spec.header_name,
        client_version: spec.client_version,
        user_agent: spec.user_agent,
        origin: spec.origin,
        referer: spec.referer,
        context: client_context((spec.context)(), visitor_data),
    }
}

fn player_clients_for_names(visitor_data: Option<&str>, names: &[String]) -> Vec<PlayerClient> {
    let mut clients = Vec::new();
    for name in names {
        if let Some(spec) = find_client_spec(name) {
            clients.push(build_player_client(spec, visitor_data));
        }
    }
    if clients.is_empty() {
        for name in DEFAULT_INNERTUBE_CLIENTS {
            if let Some(spec) = find_client_spec(name) {
                clients.push(build_player_client(spec, visitor_data));
            }
        }
    }
    clients
}

#[cfg(test)]
fn player_clients(visitor_data: Option<&str>) -> Vec<PlayerClient> {
    let names: Vec<String> = DEFAULT_INNERTUBE_CLIENTS
        .iter()
        .map(|name| (*name).to_string())
        .collect();
    player_clients_for_names(visitor_data, &names)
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

/// Applies the client-specific details to a parsed YouTube stream: source id, client version in
/// the URL and the headers mpv has to send (UA, plus Origin/Referer for web-like clients).
fn finalize_player_stream(
    mut stream: AudioStreamResult,
    client: &PlayerClient,
) -> AudioStreamResult {
    stream.source_id = "youtube".into();
    stream.url_or_path = patch_client_version(&stream.url_or_path, client.client_version);
    stream
        .headers
        .entry("User-Agent".into())
        .or_insert_with(|| client.user_agent.to_string());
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
    stream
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

/// True for global unicast IPv6 only (`2000::/3`); link-local, unique-local, loopback and
/// IPv4-mapped addresses can never reach YouTube's public endpoints.
fn is_global_ipv6(ip: std::net::Ipv6Addr) -> bool {
    (ip.segments()[0] & 0xE000) == 0x2000
}

/// Picks the first global IPv6 socket address for `host` (DNS AAAA record).
async fn resolve_global_ipv6(host: &str, port: u16) -> Option<std::net::SocketAddr> {
    let addrs = tokio::net::lookup_host((host, port)).await.ok()?;
    addrs.into_iter().find(|addr| match addr {
        std::net::SocketAddr::V6(v6) => is_global_ipv6(*v6.ip()),
        std::net::SocketAddr::V4(_) => false,
    })
}

/// POSTs an InnerTube JSON request over a direct IPv6 connection (no proxy, no IPv4).
/// This is the escape hatch for networks where IPv4 access to YouTube is refused or throttled
/// while IPv6 still works: TLS SNI still uses the URL host, only the destination is pinned to
/// the resolved AAAA address.
async fn post_json_via_ipv6(
    url: &str,
    body: &Value,
    headers: &[(String, String)],
    timeout: Duration,
) -> Result<Value, SourceError> {
    let parsed = reqwest::Url::parse(url)
        .map_err(|err| SourceError::Parse(format!("InnerTube URL: {err}")))?;
    let host = parsed
        .host_str()
        .ok_or_else(|| SourceError::Parse("InnerTube URL has no host".into()))?
        .to_string();
    let port = parsed.port_or_known_default().unwrap_or(443);
    let addr = resolve_global_ipv6(&host, port)
        .await
        .ok_or_else(|| SourceError::Network(format!("IPv6 недоступен для {host}")))?;
    let client = reqwest::Client::builder()
        .resolve(&host, addr)
        .timeout(timeout)
        .connect_timeout(timeout.min(Duration::from_secs(4)))
        .build()
        .map_err(|err| SourceError::Network(format!("IPv6 client: {err}")))?;
    let mut request = client.post(url).json(body);
    for (name, value) in headers {
        request = request.header(name.as_str(), value.as_str());
    }
    let response = request
        .send()
        .await
        .map_err(|err| SourceError::Network(format!("InnerTube IPv6: {}", err.without_url())))?;
    let status = response.status();
    if !status.is_success() {
        return Err(SourceError::Network(format!(
            "InnerTube IPv6 HTTP {} from {}",
            status.as_u16(),
            url.split('?').next().unwrap_or(url)
        )));
    }
    response
        .json::<Value>()
        .await
        .map_err(|err| SourceError::Parse(format!("InnerTube IPv6 JSON: {err}")))
}

/// True when a player error message describes YouTube's anonymous bot check; IPv6 retry and
/// visitor refresh only make sense for that class of failure.
fn is_bot_check_error(message: &str) -> bool {
    let lower = message.to_ascii_lowercase();
    message.contains("LOGIN_REQUIRED")
        || lower.contains("unusual traffic")
        || lower.contains("not a bot")
        || lower.contains("automated")
}

async fn post_inner_tube(
    network: &NetworkClient,
    url: &str,
    body: &Value,
    headers: &[(String, String)],
    timeout: Duration,
) -> Result<Value, SourceError> {
    let (client, _decision) = network
        .client_for_url(url)
        .map_err(|e| SourceError::Network(e.to_string()))?;
    let mut request = client.post(url).timeout(timeout).json(body);
    for (name, value) in headers {
        request = request.header(name.as_str(), value.as_str());
    }
    let response = match request.send().await {
        Ok(response) => {
            mark_ytm_egress_ok();
            response
        }
        Err(err) => {
            // Transport-level failure over the normal route: retry once over direct IPv6.
            // On IPv4-only networks the first failed attempt arms a short IPv6 cooldown so
            // subsequent requests do not pay another DNS lookup.
            if ipv6_fallback_available() {
                match post_json_via_ipv6(url, body, headers, timeout).await {
                    Ok(value) => {
                        mark_ytm_egress_ok();
                        return Ok(value);
                    }
                    Err(_) => mark_ipv6_down(),
                }
            }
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
    const PIPED_FIXTURE: &str = include_str!("../tests/fixtures/ytm_piped_streams.json");

    /// Serializes network-backed tests that share process-wide YTM diagnostics/cooldown state.
    static NETWORK_TEST_LOCK: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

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

        let _guard = NETWORK_TEST_LOCK.lock().await;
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

        let _guard = NETWORK_TEST_LOCK.lock().await;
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

    // -----------------------------------------------------------------------------------------
    // Config-driven clients, mirror fallback, diagnostics
    // -----------------------------------------------------------------------------------------

    fn test_network_client() -> NetworkClient {
        NetworkClient::new(
            core_models::VpnMode::DirectOnly,
            None,
            network::SplitRouter::default(),
            "OmniMusic/test",
        )
        .unwrap()
    }

    fn disabled_mirrors() -> MirrorConfig {
        MirrorConfig {
            enabled: false,
            ..Default::default()
        }
    }

    #[test]
    fn ytm_settings_read_clients_order_timeout_and_fallback() {
        let custom = json!({
            "meta": {
                "ytm": {
                    "innertube_clients": ["IOS", "VISIONOS_0_1", "WEB_REMIX", "NOT_A_CLIENT"],
                    "timeout_ms": 1234
                }
            }
        });
        let settings = YtmSettings::from_value(&custom);
        assert_eq!(
            settings.innertube_clients,
            vec!["IOS", "VISIONOS_0_1", "WEB_REMIX"]
        );
        assert_eq!(settings.timeout_ms, 1234);
        let clients = player_clients_for_names(Some("visitor-1"), &settings.innertube_clients);
        let names: Vec<_> = clients.iter().map(|c| c.name).collect();
        assert_eq!(names, ["IOS", "VISIONOS_0_1", "WEB_REMIX"]);
        assert_eq!(clients[2].header_name, "67");
        assert_eq!(clients[2].context["clientName"], "WEB_REMIX");
        assert_eq!(clients[2].context["visitorData"], "visitor-1");
        assert_eq!(clients[2].origin, Some("https://music.youtube.com"));

        // `audio.ytm.innertube_clients` is supported when `meta.ytm` has no client list.
        let audio_key = json!({
            "audio": {
                "ytm": {
                    "innertube_clients": ["MWEB", "WEB_EMBEDDED_PLAYER"],
                    "timeout_ms": 2500
                }
            }
        });
        let settings = YtmSettings::from_value(&audio_key);
        assert_eq!(
            settings.innertube_clients,
            vec!["MWEB", "WEB_EMBEDDED_PLAYER"]
        );
        assert_eq!(settings.timeout_ms, 2500);
        let clients = player_clients_for_names(None, &settings.innertube_clients);
        assert_eq!(clients[0].name, "MWEB");
        assert_eq!(clients[0].header_name, "2");
        assert_eq!(clients[1].name, "WEB_EMBEDDED_PLAYER");
        assert_eq!(clients[1].header_name, "56");
        assert_eq!(clients[1].origin, Some("https://www.youtube.com"));

        // Missing/invalid keys fall back to the current built-in list and timeout.
        let fallback_names: Vec<String> = DEFAULT_INNERTUBE_CLIENTS
            .iter()
            .map(|name| (*name).to_string())
            .collect();
        for bad in [
            json!({}),
            json!({"meta": {"ytm": {"innertube_clients": "IOS", "timeout_ms": 0}}}),
            json!({"meta": {"ytm": {"innertube_clients": ["NOPE", 7]}}}),
        ] {
            let settings = YtmSettings::from_value(&bad);
            assert_eq!(settings.innertube_clients, fallback_names);
            assert_eq!(settings.timeout_ms, DEFAULT_INNERTUBE_TIMEOUT_MS);
        }
        assert_eq!(
            YtmSettings::from_json("not json").innertube_clients,
            fallback_names
        );
    }

    #[test]
    fn embedded_endpoints_config_defines_valid_ytm_clients_and_mirrors() {
        let parsed = network::EndpointsConfig::from_json(EMBEDDED_ENDPOINTS);
        assert!(parsed.is_ok(), "{parsed:?}");
        let settings = YtmSettings::from_json(EMBEDDED_ENDPOINTS);
        assert_eq!(
            settings.innertube_clients,
            vec![
                "VISIONOS_0_1",
                "IOS_PRODUCER",
                "ANDROID_VR",
                "IOS",
                "VISIONOS",
                "TVHTML5"
            ]
        );
        for name in &settings.innertube_clients {
            assert!(find_client_spec(name).is_some(), "unknown client {name}");
        }
        assert_eq!(settings.timeout_ms, 3500);
        assert!(settings.mirrors.enabled);
        assert!(settings.mirrors.has_mirrors());
        assert!(!settings.mirrors.piped.is_empty());
        assert!(!settings.mirrors.invidious.is_empty());
        assert!(settings
            .mirrors
            .piped
            .iter()
            .all(|mirror| mirror.starts_with("https://")));
        assert!(settings
            .mirrors
            .invidious
            .iter()
            .all(|mirror| mirror.starts_with("https://")));
    }

    #[test]
    fn client_name_normalization_supports_aliases_and_donor_variants() {
        assert_eq!(
            find_client_spec("visionos 0.1").map(|s| s.name),
            Some("VISIONOS_0_1")
        );
        assert_eq!(
            find_client_spec("web_music").map(|s| s.name),
            Some("WEB_REMIX")
        );
        assert_eq!(find_client_spec("mobile").map(|s| s.name), Some("ANDROID"));
        assert_eq!(
            find_client_spec("android_vr_1_61_48").map(|s| s.name),
            Some("ANDROID_VR_1_61_48")
        );
        assert_eq!(
            find_client_spec("WEB_EMBEDDED_PLAYER").map(|s| s.name),
            Some("WEB_EMBEDDED_PLAYER")
        );
        assert!(find_client_spec("definitely_unknown").is_none());
    }

    async fn read_http_request(socket: &mut tokio::net::TcpStream) -> Option<String> {
        use tokio::io::AsyncReadExt;
        let mut buf = Vec::new();
        let mut tmp = [0u8; 4096];
        let header_end = loop {
            let n = socket.read(&mut tmp).await.ok()?;
            if n == 0 {
                return None;
            }
            buf.extend_from_slice(&tmp[..n]);
            if let Some(pos) = find_subslice(&buf, b"\r\n\r\n") {
                break pos;
            }
        };
        let head = String::from_utf8_lossy(&buf[..header_end]).to_string();
        let content_length = head
            .lines()
            .find_map(|line| {
                let (key, value) = line.split_once(':')?;
                key.eq_ignore_ascii_case("content-length")
                    .then(|| value.trim().parse::<usize>().ok())
                    .flatten()
            })
            .unwrap_or(0);
        while buf.len() < header_end + 4 + content_length {
            let n = socket.read(&mut tmp).await.ok()?;
            if n == 0 {
                break;
            }
            buf.extend_from_slice(&tmp[..n]);
        }
        Some(String::from_utf8_lossy(&buf).to_string())
    }

    async fn write_http_response(
        socket: &mut tokio::net::TcpStream,
        status_line: &str,
        content_type: &str,
        body: &str,
    ) {
        use tokio::io::AsyncWriteExt;
        let response = format!(
            "HTTP/1.1 {status_line}\r\nContent-Type: {content_type}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
            body.len()
        );
        let _ = socket.write_all(response.as_bytes()).await;
        let _ = socket.shutdown().await;
    }

    async fn spawn_innertube_sequence_mock(
        responses: Vec<String>,
    ) -> (std::net::SocketAddr, tokio::task::JoinHandle<()>) {
        use tokio::net::TcpListener;
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let counter = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let handle = tokio::spawn(async move {
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                let responses = responses.clone();
                let counter = counter.clone();
                tokio::spawn(async move {
                    let Some(request) = read_http_request(&mut socket).await else {
                        return;
                    };
                    let head = request.lines().next().unwrap_or("");
                    if head.starts_with("GET ") && !head.starts_with("GET /youtubei") {
                        write_http_response(
                            &mut socket,
                            "200 OK",
                            "application/json",
                            ")]}'\n[[{\"v\":\"CgtVISITORmockABCDEFGH1234567890\"}]]",
                        )
                        .await;
                    } else {
                        let index = counter.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                        let body = responses
                            .get(index)
                            .or_else(|| responses.last())
                            .cloned()
                            .unwrap_or_else(|| "{}".to_string());
                        write_http_response(&mut socket, "200 OK", "application/json", &body).await;
                    }
                });
            }
        });
        (addr, handle)
    }

    async fn spawn_innertube_mock(
        player_body: String,
    ) -> (std::net::SocketAddr, tokio::task::JoinHandle<()>) {
        spawn_innertube_sequence_mock(vec![player_body]).await
    }

    async fn spawn_json_mock(
        body: String,
        status_line: &'static str,
    ) -> (std::net::SocketAddr, tokio::task::JoinHandle<()>) {
        use tokio::net::TcpListener;
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let handle = tokio::spawn(async move {
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                let body = body.clone();
                tokio::spawn(async move {
                    let Some(_request) = read_http_request(&mut socket).await else {
                        return;
                    };
                    write_http_response(&mut socket, status_line, "application/json", &body).await;
                });
            }
        });
        (addr, handle)
    }

    async fn spawn_hanging_server() -> (std::net::SocketAddr, tokio::task::JoinHandle<()>) {
        use tokio::net::TcpListener;
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let handle = tokio::spawn(async move {
            let mut held = Vec::new();
            while let Ok((socket, _)) = listener.accept().await {
                held.push(socket);
            }
        });
        (addr, handle)
    }

    #[tokio::test]
    async fn resolve_video_falls_back_to_piped_mirror_when_innertube_fails() {
        let _guard = NETWORK_TEST_LOCK.lock().await;
        reset_ytm_egress_cooldown();
        let (ytm_addr, ytm_task) = spawn_innertube_mock(
            json!({"playabilityStatus": {"status": "UNPLAYABLE", "reason": "Video unavailable"}})
                .to_string(),
        )
        .await;
        let (piped_addr, piped_task) = spawn_json_mock(PIPED_FIXTURE.to_string(), "200 OK").await;
        let settings = YtmSettings {
            innertube_clients: vec!["IOS".into()],
            timeout_ms: 2000,
            mirrors: MirrorConfig {
                enabled: true,
                piped: vec![format!("http://{piped_addr}")],
                invidious: vec![],
                piped_timeout_ms: 1000,
                invidious_timeout_ms: 1000,
                budget_ms: 3000,
            },
        };
        let source = YtmSource::with_settings(
            test_network_client(),
            format!("http://{ytm_addr}"),
            settings,
        );
        let stream = source
            .resolve_video("K0HSD_i2DvA", &QualityProfile::default())
            .await
            .unwrap();
        assert_eq!(stream.codec, AudioCodec::Opus);
        assert_eq!(stream.container, "webm");
        assert_eq!(stream.bitrate_kbps, 160);
        assert_eq!(stream.source_id, "youtube");
        assert_eq!(
            stream.url_or_path,
            "https://rr1.example.invalid/videoplayback?expire=2000000000&itag=251"
        );
        ytm_task.abort();
        piped_task.abort();

        let diagnostics = ytm_diagnostics();
        assert_eq!(diagnostics.innertube_attempts, 1);
        assert_eq!(diagnostics.innertube_failures, 1);
        assert_eq!(diagnostics.mirror_attempts, 1);
        assert_eq!(diagnostics.mirror_wins, 1);
        assert_eq!(diagnostics.mirror_failures, 0);
        let ios = diagnostics
            .clients
            .iter()
            .find(|client| client.name == "IOS")
            .expect("IOS diagnostics");
        assert_eq!(ios.attempts, 1);
        assert_eq!(ios.failures, 1);
        let piped = diagnostics
            .mirrors
            .iter()
            .find(|mirror| mirror.kind == "piped")
            .expect("piped diagnostics");
        assert_eq!(piped.wins, 1);
        assert_eq!(piped.failures, 0);
        let last_error = diagnostics.last_error.unwrap_or_default();
        assert!(
            last_error.chars().count() <= MAX_ERROR_TEXT_CHARS,
            "{last_error}"
        );
    }

    #[tokio::test]
    async fn resolve_video_mirror_timeout_falls_back_to_next_mirror() {
        let _guard = NETWORK_TEST_LOCK.lock().await;
        reset_ytm_egress_cooldown();
        let (ytm_addr, ytm_task) = spawn_innertube_mock(
            json!({"playabilityStatus": {"status": "UNPLAYABLE", "reason": "Video unavailable"}})
                .to_string(),
        )
        .await;
        let (hanging_addr, hanging_task) = spawn_hanging_server().await;
        let (piped_addr, piped_task) = spawn_json_mock(PIPED_FIXTURE.to_string(), "200 OK").await;
        let settings = YtmSettings {
            innertube_clients: vec!["IOS".into()],
            timeout_ms: 2000,
            mirrors: MirrorConfig {
                enabled: true,
                piped: vec![
                    format!("http://{hanging_addr}"),
                    format!("http://{piped_addr}"),
                ],
                invidious: vec![],
                piped_timeout_ms: 250,
                invidious_timeout_ms: 250,
                budget_ms: 5000,
            },
        };
        let source = YtmSource::with_settings(
            test_network_client(),
            format!("http://{ytm_addr}"),
            settings,
        );
        let started = Instant::now();
        let stream = source
            .resolve_video("K0HSD_i2DvA", &QualityProfile::default())
            .await
            .unwrap();
        assert!(
            started.elapsed() < Duration::from_secs(4),
            "mirror fallback took {:?}",
            started.elapsed()
        );
        assert_eq!(stream.bitrate_kbps, 160);
        ytm_task.abort();
        hanging_task.abort();
        piped_task.abort();

        let diagnostics = ytm_diagnostics();
        assert_eq!(diagnostics.mirror_attempts, 2);
        assert_eq!(diagnostics.mirror_wins, 1);
        assert_eq!(diagnostics.mirror_failures, 1);
        let failed = diagnostics
            .mirrors
            .iter()
            .find(|mirror| mirror.failures == 1)
            .expect("failed mirror diagnostics");
        assert_eq!(failed.kind, "piped");
        assert!(
            failed
                .last_error
                .as_deref()
                .unwrap_or("")
                .contains("timeout"),
            "{:?}",
            failed.last_error
        );
    }

    #[tokio::test]
    async fn resolve_video_reports_clear_error_when_innertube_and_mirrors_fail() {
        let _guard = NETWORK_TEST_LOCK.lock().await;
        reset_ytm_egress_cooldown();
        let (ytm_addr, ytm_task) = spawn_innertube_mock(
            json!({"playabilityStatus": {"status": "UNPLAYABLE", "reason": "Video unavailable"}})
                .to_string(),
        )
        .await;
        let (piped_addr, piped_task) = spawn_json_mock(
            json!({"error": "piped upstream down"}).to_string(),
            "200 OK",
        )
        .await;
        let (inv_addr, inv_task) =
            spawn_json_mock("{}".to_string(), "500 Internal Server Error").await;
        let settings = YtmSettings {
            innertube_clients: vec!["IOS".into()],
            timeout_ms: 2000,
            mirrors: MirrorConfig {
                enabled: true,
                piped: vec![format!("http://{piped_addr}")],
                invidious: vec![format!("http://{inv_addr}")],
                piped_timeout_ms: 1000,
                invidious_timeout_ms: 1000,
                budget_ms: 4000,
            },
        };
        let source = YtmSource::with_settings(
            test_network_client(),
            format!("http://{ytm_addr}"),
            settings,
        );
        let err = source
            .resolve_video("K0HSD_i2DvA", &QualityProfile::default())
            .await
            .unwrap_err();
        let text = err.to_string();
        assert!(
            text.contains("no direct playable audio format returned by InnerTube"),
            "{text}"
        );
        assert!(text.contains("Piped/Invidious mirrors"), "{text}");
        assert!(text.contains("piped upstream down"), "{text}");
        ytm_task.abort();
        piped_task.abort();
        inv_task.abort();

        let diagnostics = ytm_diagnostics();
        assert_eq!(diagnostics.mirror_attempts, 2);
        assert_eq!(diagnostics.mirror_wins, 0);
        assert_eq!(diagnostics.mirror_failures, 2);
    }

    #[tokio::test]
    async fn diagnostics_count_client_failures_and_skip_client_during_cooldown() {
        let _guard = NETWORK_TEST_LOCK.lock().await;
        reset_ytm_egress_cooldown();
        let (ytm_addr, ytm_task) = spawn_innertube_mock(
            json!({"playabilityStatus": {"status": "UNPLAYABLE", "reason": "Video unavailable"}})
                .to_string(),
        )
        .await;
        let settings = YtmSettings {
            innertube_clients: vec!["IOS".into()],
            timeout_ms: 2000,
            mirrors: disabled_mirrors(),
        };
        let source = YtmSource::with_settings(
            test_network_client(),
            format!("http://{ytm_addr}"),
            settings,
        );
        let err1 = source
            .resolve_video("vid1", &QualityProfile::default())
            .await
            .unwrap_err();
        assert!(err1.to_string().contains("UNPLAYABLE"), "{err1}");
        let err2 = source
            .resolve_video("vid2", &QualityProfile::default())
            .await
            .unwrap_err();
        assert!(err2.to_string().contains("UNPLAYABLE"), "{err2}");

        let diagnostics = ytm_diagnostics();
        assert_eq!(diagnostics.innertube_attempts, 2);
        assert_eq!(diagnostics.innertube_failures, 2);
        assert_eq!(diagnostics.innertube_successes, 0);
        let ios = diagnostics
            .clients
            .iter()
            .find(|client| client.name == "IOS")
            .expect("IOS diagnostics");
        assert_eq!(ios.attempts, 2);
        assert_eq!(ios.failures, 2);
        assert_eq!(ios.consecutive_failures, 2);
        assert!(ios.cooldown_remaining_ms > 0);
        assert!(ios.cooldown_remaining_ms <= CLIENT_FAILURE_COOLDOWN_MS);
        assert!(ios
            .last_error
            .as_deref()
            .unwrap_or("")
            .contains("UNPLAYABLE"));
        assert!(ios.last_error.as_deref().unwrap_or("").chars().count() <= MAX_ERROR_TEXT_CHARS);

        // Third call skips the cooled-down client: no new InnerTube attempt is recorded.
        let err3 = source
            .resolve_video("vid3", &QualityProfile::default())
            .await
            .unwrap_err();
        assert!(err3.to_string().contains("cooldown"), "{err3}");
        let diagnostics = ytm_diagnostics();
        assert_eq!(diagnostics.innertube_attempts, 2);
        let ios = diagnostics
            .clients
            .iter()
            .find(|client| client.name == "IOS")
            .expect("IOS diagnostics");
        assert_eq!(ios.attempts, 2);

        // VPN start / diagnostics reset clears both the counters and cooldowns.
        reset_ytm_egress_cooldown();
        let cleared = ytm_diagnostics();
        assert_eq!(cleared.innertube_attempts, 0);
        assert_eq!(cleared.innertube_failures, 0);
        assert!(cleared.clients.is_empty());
        assert!(cleared.mirrors.is_empty());
        ytm_task.abort();
    }

    #[tokio::test]
    async fn successful_resolution_resets_client_consecutive_failures() {
        let _guard = NETWORK_TEST_LOCK.lock().await;
        reset_ytm_egress_cooldown();
        let (ytm_addr, ytm_task) = spawn_innertube_sequence_mock(vec![
            json!({"playabilityStatus": {"status": "UNPLAYABLE", "reason": "Video unavailable"}})
                .to_string(),
            PLAYER_FIXTURE.to_string(),
        ])
        .await;
        let settings = YtmSettings {
            innertube_clients: vec!["IOS".into()],
            timeout_ms: 2000,
            mirrors: disabled_mirrors(),
        };
        let source = YtmSource::with_settings(
            test_network_client(),
            format!("http://{ytm_addr}"),
            settings,
        );
        let first = source
            .resolve_video("vid-fail", &QualityProfile::default())
            .await
            .unwrap_err();
        assert!(first.to_string().contains("UNPLAYABLE"), "{first}");
        let after_failure = ytm_diagnostics();
        let ios = after_failure
            .clients
            .iter()
            .find(|client| client.name == "IOS")
            .unwrap();
        assert_eq!(ios.consecutive_failures, 1);
        assert_eq!(ios.cooldown_remaining_ms, 0);

        let stream = source
            .resolve_video("vid-ok", &QualityProfile::default())
            .await
            .unwrap();
        assert_eq!(stream.codec, AudioCodec::Opus);
        let after_success = ytm_diagnostics();
        let ios = after_success
            .clients
            .iter()
            .find(|client| client.name == "IOS")
            .unwrap();
        assert_eq!(ios.attempts, 2);
        assert_eq!(ios.successes, 1);
        assert_eq!(ios.failures, 1);
        assert_eq!(ios.consecutive_failures, 0);
        assert_eq!(ios.cooldown_remaining_ms, 0);
        assert!(ios.last_error.is_none());
        ytm_task.abort();
    }

    #[tokio::test]
    async fn resolve_video_uses_mirrors_when_egress_cooldown_is_active() {
        let _guard = NETWORK_TEST_LOCK.lock().await;
        reset_ytm_egress_cooldown();
        mark_ytm_egress_down_for(60_000);
        let (piped_addr, piped_task) = spawn_json_mock(PIPED_FIXTURE.to_string(), "200 OK").await;
        let settings = YtmSettings {
            innertube_clients: vec!["IOS".into()],
            timeout_ms: 2000,
            mirrors: MirrorConfig {
                enabled: true,
                piped: vec![format!("http://{piped_addr}")],
                invidious: vec![],
                piped_timeout_ms: 1000,
                invidious_timeout_ms: 1000,
                budget_ms: 3000,
            },
        };
        let source =
            YtmSource::with_settings(test_network_client(), "http://127.0.0.1:9", settings);
        let stream = source
            .resolve_video("K0HSD_i2DvA", &QualityProfile::default())
            .await
            .unwrap();
        assert_eq!(stream.bitrate_kbps, 160);
        let diagnostics = ytm_diagnostics();
        assert!(!diagnostics.egress_available);
        assert_eq!(diagnostics.innertube_attempts, 0);
        assert_eq!(diagnostics.mirror_wins, 1);
        piped_task.abort();
        reset_ytm_egress_cooldown();
    }

    #[test]
    fn short_error_text_strips_html_and_caps_length() {
        let html = format!("<html><body>{}</body></html>", "A".repeat(500));
        let short = short_error_text(&html);
        assert!(short.chars().count() <= MAX_ERROR_TEXT_CHARS);
        assert!(!short.contains('<'));
        assert!(!short.contains('>'));
        assert_eq!(short_error_text("  \n\t "), "unknown error");
    }

    #[test]
    fn ipv6_and_bot_check_classification() {
        use std::net::Ipv6Addr;
        let global: Ipv6Addr = "2001:4860:4860::8888".parse().unwrap();
        let google_eu: Ipv6Addr = "2a00:1450:4010:c0e::64".parse().unwrap();
        let link_local: Ipv6Addr = "fe80::1".parse().unwrap();
        let unique_local: Ipv6Addr = "fd00::1".parse().unwrap();
        let loopback: Ipv6Addr = "::1".parse().unwrap();
        let mapped: Ipv6Addr = "::ffff:8.8.8.8".parse().unwrap();
        assert!(is_global_ipv6(global));
        assert!(is_global_ipv6(google_eu));
        assert!(!is_global_ipv6(link_local));
        assert!(!is_global_ipv6(unique_local));
        assert!(!is_global_ipv6(loopback));
        assert!(!is_global_ipv6(mapped));

        assert!(is_bot_check_error(
            "VISIONOS_0_1: playabilityStatus=LOGIN_REQUIRED: Sign in to confirm you're not a bot"
        ));
        assert!(is_bot_check_error("unusual traffic from your network"));
        assert!(!is_bot_check_error(
            "playabilityStatus=UNPLAYABLE: Video unavailable"
        ));
    }

    #[tokio::test]
    async fn visitor_falls_back_to_visitor_id_endpoint_when_sw_data_has_no_id() {
        use tokio::net::TcpListener;
        let _guard = NETWORK_TEST_LOCK.lock().await;
        reset_ytm_egress_cooldown();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let seen = Arc::new(Mutex::new(Vec::<String>::new()));
        let seen_clone = seen.clone();
        let server = tokio::spawn(async move {
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                let seen_clone = seen_clone.clone();
                tokio::spawn(async move {
                    let Some(request) = read_http_request(&mut socket).await else {
                        return;
                    };
                    seen_clone.lock().unwrap().push(request.clone());
                    let head = request.lines().next().unwrap_or("");
                    if head.starts_with("GET /sw.js_data") {
                        write_http_response(
                            &mut socket,
                            "200 OK",
                            "application/json",
                            ")]}'\n[[{\"v\":\"no visitor here\"}]]",
                        )
                        .await;
                    } else if head.starts_with("POST /youtubei/v1/visitor_id") {
                        write_http_response(
                            &mut socket,
                            "200 OK",
                            "application/json",
                            r#"{"responseContext":{"visitorData":"CgtAPIvisitor1234567890"}}"#,
                        )
                        .await;
                    } else {
                        write_http_response(
                            &mut socket,
                            "200 OK",
                            "application/json",
                            PLAYER_FIXTURE,
                        )
                        .await;
                    }
                });
            }
        });
        let source = YtmSource::with_base_url(test_network_client(), format!("http://{addr}"));
        let stream = source
            .resolve_video("K0HSD_i2DvA", &QualityProfile::default())
            .await
            .unwrap();
        assert_eq!(stream.codec, AudioCodec::Opus);
        server.abort();
        let requests = seen.lock().unwrap();
        let visitor_post = requests
            .iter()
            .find(|r| r.starts_with("POST /youtubei/v1/visitor_id"))
            .expect("visitor_id POST");
        let visitor_lower = visitor_post.to_ascii_lowercase();
        assert!(visitor_lower.contains("origin: http://"), "{visitor_post}");
        assert!(
            visitor_post.contains("\"clientName\":\"WEB_REMIX\""),
            "{visitor_post}"
        );
        let player_post = requests
            .iter()
            .find(|r| r.starts_with("POST /youtubei/v1/player"))
            .expect("player POST");
        assert!(
            player_post
                .to_ascii_lowercase()
                .contains("x-goog-visitor-id: cgtapivisitor1234567890"),
            "{player_post}"
        );
    }
}
