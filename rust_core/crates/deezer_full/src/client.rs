//! Deezer ARL session login, gateway/media calls, stream planning and Flow radio.
//!
//! Ported from OpenDeezer commit `0e89f86` (`internal/deezer/client.go`,
//! `internal/deezer/flow.go`, `internal/deezer/download.go`,
//! `internal/deezer/models.go`). Only the protocol behaviour is reused; every
//! request goes through OmniMusic's `network::NetworkClient` and maps into
//! `core_models` contracts.

use std::collections::HashSet;
use std::time::Duration;

use core_models::{CacheStatus, CanonicalTrack};
use network::NetworkClient;
use reqwest::header::{HeaderMap, SET_COOKIE};
use serde::Serialize;
use serde_json::{json, Value};

use crate::pipe::{DeezerGraphQLEndpoints, PipeRequest, PipeSession};

/// Error returned for a missing, empty, expired or anonymous ARL session.
pub const ARL_INVALID_MESSAGE: &str =
    "Deezer: ARL недействителен или истёк — войдите в deezer.com и скопируйте cookie arl";

const DEFAULT_GW_URL: &str = "https://www.deezer.com/ajax/gw-light.php";
const DEFAULT_MEDIA_URL: &str = "https://media.deezer.com/v1/get_url";
const DEFAULT_REST_URL: &str = "https://api.deezer.com";
const DEFAULT_USER_AGENT: &str = "Mozilla/5.0 OpenDeezer/0.1";

/// Maximum number of FALLBACK replacement hops followed when planning a stream.
const MAX_REPLACEMENT_HOPS: usize = 3;

/// Maximum attempts for transient media resolution failures (initial + 2 retries).
const MAX_MEDIA_ATTEMPTS: u32 = 3;

/// Endpoint base URLs and User-Agent used by the Deezer client. Tests override
/// these to point at local mock servers.
#[derive(Debug, Clone)]
pub struct DeezerEndpoints {
    pub gw_url: String,
    pub media_url: String,
    pub rest_url: String,
    pub user_agent: String,
}

impl Default for DeezerEndpoints {
    fn default() -> Self {
        Self {
            gw_url: DEFAULT_GW_URL.to_string(),
            media_url: DEFAULT_MEDIA_URL.to_string(),
            rest_url: DEFAULT_REST_URL.to_string(),
            user_agent: DEFAULT_USER_AGENT.to_string(),
        }
    }
}

/// Authenticated Deezer session returned by ARL login.
#[derive(Clone)]
pub struct DeezerSession {
    pub arl: String,
    pub sid: String,
    pub api_token: String,
    pub user_id: String,
    pub license_token: String,
    pub user_name: String,
    pub offer: String,
    pub can_hq: bool,
    pub can_hifi: bool,
}

impl std::fmt::Debug for DeezerSession {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("DeezerSession")
            .field("arl", &"<redacted>")
            .field("sid", &"<redacted>")
            .field("api_token", &"<redacted>")
            .field("user_id", &self.user_id)
            .field("license_token", &"<redacted>")
            .field("user_name", &self.user_name)
            .field("offer", &self.offer)
            .field("can_hq", &self.can_hq)
            .field("can_hifi", &self.can_hifi)
            .finish()
    }
}

/// User-facing account summary derived from a Deezer login.
#[derive(Debug, Clone, Serialize)]
pub struct DeezerAccountInfo {
    pub user_id: String,
    pub name: String,
    pub offer: String,
    pub can_hq: bool,
    pub can_hifi: bool,
    pub premium: bool,
    pub logged_in: bool,
}

/// Resolved stream plan. `media_track_id` is the id whose media is served (the
/// requested id or Deezer's FALLBACK replacement) and therefore keys decryption.
#[derive(Clone)]
pub struct DeezerStreamPlan {
    pub cdn_url: String,
    pub media_track_id: String,
    pub format: String,
    pub encrypted: bool,
    pub preview: bool,
    pub gain_db: f64,
}

impl std::fmt::Debug for DeezerStreamPlan {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("DeezerStreamPlan")
            .field("cdn_url", &"<redacted>")
            .field("media_track_id", &self.media_track_id)
            .field("format", &self.format)
            .field("encrypted", &self.encrypted)
            .field("preview", &self.preview)
            .field("gain_db", &self.gain_db)
            .finish()
    }
}

/// Raw HTTP reply from a Deezer JSON endpoint.
struct HttpReply {
    status: u16,
    headers: HeaderMap,
    body: String,
}

/// Posts a JSON body through the shared `NetworkClient` and returns status,
/// headers and body. Transport errors never include secret-bearing URLs.
async fn http_post_json(
    network: &NetworkClient,
    url: &str,
    body: &Value,
    headers: &[(&str, String)],
) -> Result<HttpReply, String> {
    let (client, decision) = network
        .client_for_url(url)
        .map_err(|e| format!("маршрут недоступен: {e}"))?;
    let now = core_models::now_ms();
    if !network.breaker().allow(&decision.host, now) {
        return Err("слишком много сетевых ошибок подряд, повторите позже".to_string());
    }
    let mut request = client.post(url).json(body);
    for (key, value) in headers {
        request = request.header(*key, value);
    }
    let response = request
        .send()
        .await
        .map_err(|e| format!("сетевая ошибка: {}", e.without_url()))?;
    let status = response.status().as_u16();
    if response.status().is_server_error() || status == 429 {
        network.breaker().record_failure(&decision.host, now);
    } else {
        network.breaker().record_success(&decision.host);
    }
    let headers_out = response.headers().clone();
    let body = response
        .text()
        .await
        .map_err(|e| format!("ошибка чтения ответа: {}", e.without_url()))?;
    Ok(HttpReply {
        status,
        headers: headers_out,
        body,
    })
}

fn is_success(status: u16) -> bool {
    (200..300).contains(&status)
}

/// Builds a gw-light URL with `method`, `input=3`, `api_version=1.0` and the
/// session `api_token` (empty for the login call).
fn gw_method_url(base: &str, method: &str, api_token: &str) -> String {
    let sep = if base.contains('?') { '&' } else { '?' };
    let mut query = url::form_urlencoded::Serializer::new(String::new());
    query
        .append_pair("method", method)
        .append_pair("input", "3")
        .append_pair("api_version", "1.0")
        .append_pair("api_token", api_token);
    format!("{}{}{}", base, sep, query.finish())
}

fn session_cookie(arl: &str, sid: &str) -> String {
    if sid.trim().is_empty() {
        format!("arl={}", arl.trim())
    } else {
        format!("arl={}; sid={}", arl.trim(), sid.trim())
    }
}

/// Extracts the `sid` cookie value from one or more `Set-Cookie` headers.
fn extract_sid(headers: &HeaderMap) -> Option<String> {
    let mut sid = None;
    for value in headers.get_all(SET_COOKIE) {
        let Ok(raw) = value.to_str() else {
            continue;
        };
        let first = raw.split(';').next().unwrap_or("").trim();
        if let Some((name, value)) = first.split_once('=') {
            if name.trim().eq_ignore_ascii_case("sid") {
                let value = value.trim().trim_matches('"');
                if !value.is_empty() {
                    sid = Some(value.to_string());
                }
            }
        }
    }
    sid
}

/// Returns the populated gw error envelope as compact JSON, `None` for the
/// OK shapes (`{}`, `[]`, `null`) and an error for malformed envelopes.
fn gw_error(envelope: &Value) -> Result<Option<String>, String> {
    let object = envelope
        .as_object()
        .ok_or_else(|| "некорректный ответ шлюза Deezer".to_string())?;
    let error = object
        .get("error")
        .ok_or_else(|| "некорректный ответ шлюза Deezer (нет error)".to_string())?;
    if error.is_null()
        || error.as_array().is_some_and(Vec::is_empty)
        || error.as_object().is_some_and(|o| o.is_empty())
    {
        if !object.contains_key("results") {
            return Err("некорректный ответ шлюза Deezer (нет results)".to_string());
        }
        return Ok(None);
    }
    let detail = match error {
        Value::String(text) => text.clone(),
        other => {
            serde_json::to_string(other).unwrap_or_else(|_| "неизвестная ошибка Deezer".to_string())
        }
    };
    Ok(Some(detail))
}

pub(crate) fn json_id_string(value: Option<&Value>) -> String {
    match value {
        Some(Value::String(text)) => text.trim().to_string(),
        Some(Value::Number(number)) => {
            if let Some(n) = number.as_i64() {
                n.to_string()
            } else if let Some(n) = number.as_u64() {
                n.to_string()
            } else if let Some(n) = number.as_f64() {
                if n.is_finite() && n.fract() == 0.0 {
                    format!("{:.0}", n)
                } else {
                    String::new()
                }
            } else {
                String::new()
            }
        }
        _ => String::new(),
    }
}

fn json_string_field(value: Option<&Value>) -> String {
    value
        .and_then(Value::as_str)
        .map(|s| s.to_string())
        .unwrap_or_default()
}

fn json_f64_lenient(value: Option<&Value>) -> f64 {
    match value {
        Some(Value::Number(number)) => number.as_f64().unwrap_or(0.0),
        Some(Value::String(text)) => text.trim().parse::<f64>().unwrap_or(0.0),
        _ => 0.0,
    }
}

pub(crate) fn json_u64_lenient(value: Option<&Value>) -> u64 {
    match value {
        Some(Value::Number(number)) => number
            .as_u64()
            .or_else(|| number.as_i64().and_then(|n| u64::try_from(n).ok()))
            .or_else(|| {
                let f = number.as_f64()?;
                if f.is_finite() && f >= 0.0 {
                    Some(f as u64)
                } else {
                    None
                }
            })
            .unwrap_or(0),
        Some(Value::String(text)) => {
            let trimmed = text.trim();
            trimmed
                .parse::<u64>()
                .ok()
                .or_else(|| {
                    let f = trimmed.parse::<f64>().ok()?;
                    if f.is_finite() && f >= 0.0 {
                        Some(f as u64)
                    } else {
                        None
                    }
                })
                .unwrap_or(0)
        }
        _ => 0,
    }
}

fn json_flag(value: Option<&Value>) -> bool {
    match value {
        Some(Value::Bool(flag)) => *flag,
        Some(Value::Number(number)) => number.as_f64().map(|n| n != 0.0).unwrap_or(false),
        Some(Value::String(text)) => {
            let lowered = text.trim().to_ascii_lowercase();
            matches!(lowered.as_str(), "1" | "true" | "yes")
        }
        _ => false,
    }
}

/// Extracts a numeric Deezer track id from `"deezer:track:123"`, a share URL
/// (query/fragment dropped, last path segment used) or a bare `"123"` /
/// `"-123"`. Returns an empty string when no valid id is present.
pub fn track_id_of(uri: &str) -> String {
    let mut value = uri.trim();
    if let Some(index) = value.find(['?', '#']) {
        value = &value[..index];
    }
    let value = value.trim_end_matches('/');
    let segment = match value.rfind([':', '/']) {
        Some(index) => &value[index + 1..],
        None => value,
    };
    let digits = segment.strip_prefix('-').unwrap_or(segment);
    if digits.is_empty() || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return String::new();
    }
    segment.to_string()
}

pub(crate) fn is_positive_library_id(id: &str) -> bool {
    match id.parse::<u64>() {
        Ok(n) => n > 0 && n.to_string() == id,
        Err(_) => false,
    }
}

/// Authenticates with the configured endpoints. See [`deezer_login`].
pub async fn login_with_endpoints(
    network: &NetworkClient,
    arl: &str,
    endpoints: &DeezerEndpoints,
) -> Result<(DeezerSession, DeezerAccountInfo), String> {
    let arl = arl.trim();
    if arl.is_empty() {
        return Err(ARL_INVALID_MESSAGE.to_string());
    }
    let url = gw_method_url(&endpoints.gw_url, "deezer.getUserData", "");
    let headers = [
        ("Cookie", format!("arl={arl}")),
        ("User-Agent", endpoints.user_agent.clone()),
    ];
    let reply = http_post_json(network, &url, &json!({}), &headers)
        .await
        .map_err(|e| format!("Deezer: не удалось выполнить вход: {e}"))?;

    let parsed: Value = serde_json::from_str(&reply.body).map_err(|_| {
        if is_success(reply.status) {
            "Deezer: некорректный ответ deezer.getUserData".to_string()
        } else {
            format!("Deezer: HTTP {} от deezer.getUserData", reply.status)
        }
    })?;

    match gw_error(&parsed) {
        Ok(Some(detail)) => {
            if !detail.contains("AUTH") {
                return Err(format!("Deezer: ошибка deezer.getUserData: {detail}"));
            }
        }
        Ok(None) => {}
        Err(detail) => {
            if !is_success(reply.status) {
                return Err(format!(
                    "Deezer: HTTP {} от deezer.getUserData",
                    reply.status
                ));
            }
            return Err(format!("Deezer: {detail}"));
        }
    }

    if !is_success(reply.status) {
        return Err(format!(
            "Deezer: HTTP {} от deezer.getUserData",
            reply.status
        ));
    }

    let results = parsed.get("results").unwrap_or(&Value::Null);
    let check_form = json_string_field(results.get("checkForm"));
    let user = results.get("USER").unwrap_or(&Value::Null);
    let user_id = json_id_string(user.get("USER_ID"));
    let license_token = json_string_field(
        user.get("OPTIONS")
            .and_then(|options| options.get("license_token")),
    );
    if check_form.is_empty() || user_id.is_empty() || user_id == "0" {
        return Err(ARL_INVALID_MESSAGE.to_string());
    }

    let options = user.get("OPTIONS").unwrap_or(&Value::Null);
    let can_hq = json_flag(options.get("web_hq")) || json_flag(options.get("mobile_hq"));
    let can_hifi =
        json_flag(options.get("web_lossless")) || json_flag(options.get("mobile_lossless"));

    let blog_name = json_string_field(user.get("BLOG_NAME"));
    let user_name = if blog_name.trim().is_empty() {
        json_string_field(user.get("FIRSTNAME"))
    } else {
        blog_name
    };

    let offer_title = results
        .get("OFFERS")
        .and_then(Value::as_array)
        .and_then(|offers| offers.first())
        .map(|offer| json_string_field(offer.get("title")))
        .unwrap_or_default();
    let offer = if offer_title.trim().is_empty() {
        if can_hifi {
            "Deezer (HiFi)".to_string()
        } else if can_hq {
            "Deezer Premium".to_string()
        } else {
            "Deezer Free".to_string()
        }
    } else {
        offer_title
    };

    let sid = extract_sid(&reply.headers).unwrap_or_default();
    let session = DeezerSession {
        arl: arl.to_string(),
        sid,
        api_token: check_form,
        user_id,
        license_token,
        user_name,
        offer,
        can_hq,
        can_hifi,
    };
    let info = DeezerAccountInfo {
        user_id: session.user_id.clone(),
        name: session.user_name.clone(),
        offer: session.offer.clone(),
        can_hq: session.can_hq,
        can_hifi: session.can_hifi,
        premium: session.can_hq || session.can_hifi,
        logged_in: !session.api_token.is_empty(),
    };
    Ok((session, info))
}

/// Logs in to Deezer with an ARL cookie using the production endpoints.
pub async fn deezer_login(
    network: &NetworkClient,
    arl: &str,
) -> Result<(DeezerSession, DeezerAccountInfo), String> {
    login_with_endpoints(network, arl, &DeezerEndpoints::default()).await
}

/// Performs one authenticated gw-light POST and returns the `results` value.
pub(crate) async fn gw_post(
    network: &NetworkClient,
    session: &DeezerSession,
    endpoints: &DeezerEndpoints,
    method: &str,
    body: &Value,
) -> Result<Value, String> {
    if session.api_token.trim().is_empty() {
        return Err("Deezer: сессия не авторизована — выполните вход с ARL".to_string());
    }
    let url = gw_method_url(&endpoints.gw_url, method, &session.api_token);
    let headers = [
        ("Cookie", session_cookie(&session.arl, &session.sid)),
        ("User-Agent", endpoints.user_agent.clone()),
    ];
    let reply = http_post_json(network, &url, body, &headers)
        .await
        .map_err(|e| format!("Deezer: ошибка запроса {method}: {e}"))?;
    let parsed: Value = serde_json::from_str(&reply.body).map_err(|_| {
        if is_success(reply.status) {
            format!("Deezer: некорректный ответ {method}")
        } else {
            format!("Deezer: HTTP {} от {method}", reply.status)
        }
    })?;
    match gw_error(&parsed) {
        Ok(Some(detail)) => {
            return Err(format!("Deezer: ошибка {method}: {detail}"));
        }
        Ok(None) => {
            if !is_success(reply.status) {
                return Err(format!("Deezer: HTTP {} от {method}", reply.status));
            }
        }
        Err(detail) => {
            if !is_success(reply.status) {
                return Err(format!("Deezer: HTTP {} от {method}", reply.status));
            }
            return Err(format!("Deezer: {detail}"));
        }
    }
    Ok(parsed.get("results").cloned().unwrap_or(Value::Null))
}

struct SongMedia {
    token: String,
    gain_db: f64,
    fallback_id: String,
}

async fn fetch_song_data(
    network: &NetworkClient,
    session: &DeezerSession,
    endpoints: &DeezerEndpoints,
    track_id: &str,
) -> Result<SongMedia, String> {
    let results = gw_post(
        network,
        session,
        endpoints,
        "song.getData",
        &json!({"sng_id": track_id}),
    )
    .await?;
    let token = json_string_field(results.get("TRACK_TOKEN"));
    let gain_db = json_f64_lenient(results.get("GAIN"));
    let mut fallback_id = String::new();
    if let Some(fallback) = results.get("FALLBACK").and_then(Value::as_object) {
        let candidate = json_id_string(fallback.get("SNG_ID"));
        if !candidate.is_empty()
            && candidate != "0"
            && candidate != track_id
            && track_id_of(&candidate) == candidate
        {
            fallback_id = candidate;
        }
    }
    Ok(SongMedia {
        token,
        gain_db,
        fallback_id,
    })
}

struct MediaSource {
    url: String,
    format: String,
}

enum MediaFailure {
    /// Retryable transport/5xx/429 failure.
    Transient(String),
    /// Entitlement or missing-media rejection: try replacements and preview.
    /// `auth` marks token/license rejections that call for a single re-login.
    Rejected { message: String, auth: bool },
    /// Non-retryable protocol failure.
    Fatal(String),
}

fn media_auth_rejection(message: &str) -> bool {
    let lowered = message.to_ascii_lowercase();
    lowered.contains("auth")
        || lowered.contains("token")
        || lowered.contains("licen")
        || lowered.contains("unauthorized")
        || lowered.contains("forbidden")
}

fn format_allowed(max_bitrate_kbps: Option<u32>, bitrate_kbps: u32) -> bool {
    max_bitrate_kbps.is_none_or(|cap| cap >= bitrate_kbps)
}

/// Builds the FULL media format preference list for the session and bitrate
/// cap. No tier above the cap is ever requested.
fn media_formats(
    session: &DeezerSession,
    prefer_lossless: bool,
    max_bitrate_kbps: Option<u32>,
) -> Vec<Value> {
    let mut formats: Vec<Value> = Vec::new();
    if prefer_lossless && session.can_hifi && format_allowed(max_bitrate_kbps, 1411) {
        formats.push(json!({"cipher": "BF_CBC_STRIPE", "format": "FLAC"}));
    }
    if session.can_hq && format_allowed(max_bitrate_kbps, 320) {
        formats.push(json!({"cipher": "BF_CBC_STRIPE", "format": "MP3_320"}));
    }
    if format_allowed(max_bitrate_kbps, 128) {
        formats.push(json!({"cipher": "BF_CBC_STRIPE", "format": "MP3_128"}));
    }
    if format_allowed(max_bitrate_kbps, 64) {
        formats.push(json!({"cipher": "BF_CBC_STRIPE", "format": "MP3_64"}));
    }
    if max_bitrate_kbps.is_none() {
        formats.push(json!({"cipher": "BF_CBC_STRIPE", "format": "MP3_MISC"}));
    }
    formats
}

async fn get_media_url(
    network: &NetworkClient,
    session: &DeezerSession,
    endpoints: &DeezerEndpoints,
    track_token: &str,
    prefer_lossless: bool,
    max_bitrate_kbps: Option<u32>,
) -> Result<MediaSource, MediaFailure> {
    let formats = media_formats(session, prefer_lossless, max_bitrate_kbps);
    if formats.is_empty() {
        return Err(MediaFailure::Fatal(
            "Deezer: нет доступного формата потока в пределах лимита битрейта".to_string(),
        ));
    }

    let body = json!({
        "license_token": session.license_token,
        "media": [{"type": "FULL", "formats": formats}],
        "track_tokens": [track_token],
    });
    let headers = [("User-Agent", endpoints.user_agent.clone())];
    let reply = http_post_json(network, &endpoints.media_url, &body, &headers)
        .await
        .map_err(MediaFailure::Transient)?;

    if !is_success(reply.status) {
        if reply.status >= 500 || reply.status == 429 {
            return Err(MediaFailure::Transient(format!("HTTP {}", reply.status)));
        }
        return Err(MediaFailure::Rejected {
            message: format!("HTTP {}", reply.status),
            auth: reply.status == 401 || reply.status == 403,
        });
    }
    let parsed: Value = serde_json::from_str(&reply.body)
        .map_err(|_| MediaFailure::Fatal("Deezer: некорректный ответ media get_url".to_string()))?;

    let first = parsed
        .get("data")
        .and_then(Value::as_array)
        .and_then(|data| data.first());
    if let Some(entry) = first {
        if let Some(media) = entry
            .get("media")
            .and_then(Value::as_array)
            .and_then(|media| media.first())
        {
            let url = media
                .get("sources")
                .and_then(Value::as_array)
                .and_then(|sources| sources.first())
                .and_then(|source| source.get("url"))
                .and_then(Value::as_str)
                .map(str::trim)
                .unwrap_or("");
            if !url.is_empty() {
                let format = json_string_field(media.get("format"));
                return Ok(MediaSource {
                    url: url.to_string(),
                    format,
                });
            }
        }
        if let Some(errors) = entry.get("errors").and_then(Value::as_array) {
            if let Some(error) = errors.first() {
                let message = error
                    .get("message")
                    .and_then(Value::as_str)
                    .unwrap_or("media error");
                let code = error
                    .get("code")
                    .and_then(Value::as_i64)
                    .unwrap_or_default();
                let detail = format!("{message} (code {code})");
                let lowered = detail.to_ascii_lowercase();
                if lowered.contains("429")
                    || lowered.contains("rate")
                    || lowered.contains("too many requests")
                {
                    return Err(MediaFailure::Transient(detail));
                }
                let auth = media_auth_rejection(&detail);
                return Err(MediaFailure::Rejected {
                    message: detail,
                    auth,
                });
            }
        }
    }
    Err(MediaFailure::Rejected {
        message: "нет доступного формата".to_string(),
        auth: false,
    })
}

async fn resolve_media_url(
    network: &NetworkClient,
    session: &DeezerSession,
    endpoints: &DeezerEndpoints,
    track_token: &str,
    prefer_lossless: bool,
    max_bitrate_kbps: Option<u32>,
) -> Result<MediaSource, MediaFailure> {
    if track_token.trim().is_empty() {
        return Err(MediaFailure::Rejected {
            message: "отсутствует track_token".to_string(),
            auth: false,
        });
    }
    if session.license_token.trim().is_empty() {
        return Err(MediaFailure::Rejected {
            message: "отсутствует license_token".to_string(),
            auth: true,
        });
    }
    let mut last: Option<MediaFailure> = None;
    for attempt in 0..MAX_MEDIA_ATTEMPTS {
        match get_media_url(
            network,
            session,
            endpoints,
            track_token,
            prefer_lossless,
            max_bitrate_kbps,
        )
        .await
        {
            Ok(source) => return Ok(source),
            Err(MediaFailure::Transient(message)) if attempt + 1 < MAX_MEDIA_ATTEMPTS => {
                last = Some(MediaFailure::Transient(message));
                let backoff_ms = 50u64 * u64::from(attempt + 1);
                tokio::time::sleep(Duration::from_millis(backoff_ms)).await;
            }
            Err(other) => return Err(other),
        }
    }
    Err(last.unwrap_or(MediaFailure::Rejected {
        message: "нет доступного формата".to_string(),
        auth: false,
    }))
}

async fn fetch_preview_url(
    network: &NetworkClient,
    endpoints: &DeezerEndpoints,
    track_id: &str,
) -> Result<String, String> {
    let encoded: String = url::form_urlencoded::byte_serialize(track_id.as_bytes()).collect();
    let url = format!(
        "{}/track/{}",
        endpoints.rest_url.trim_end_matches('/'),
        encoded
    );
    let value = network
        .get_json(&url)
        .await
        .map_err(|e| format!("Deezer: ошибка REST /track/{track_id}: {e}"))?;
    let preview = value
        .get("preview")
        .and_then(Value::as_str)
        .map(str::trim)
        .unwrap_or("");
    if preview.is_empty() {
        return Err("Deezer: превью отсутствует".to_string());
    }
    Ok(preview.to_string())
}

fn normalize_deezer_error(message: &str) -> String {
    let trimmed = message.trim();
    if trimmed.starts_with("Deezer:") {
        trimmed.to_string()
    } else {
        format!("Deezer: {trimmed}")
    }
}

/// Plans a full-length stream with the configured endpoints. See
/// [`crate::DeezerFullSource::prepare_stream`].
pub async fn prepare_stream_with_endpoints(
    network: &NetworkClient,
    session: &DeezerSession,
    track_id: &str,
    prefer_lossless: bool,
    endpoints: &DeezerEndpoints,
) -> Result<DeezerStreamPlan, String> {
    prepare_stream_with_endpoints_cap(network, session, track_id, prefer_lossless, None, endpoints)
        .await
}

/// Plans a full-length stream with the configured endpoints and an optional
/// maximum bitrate (kbps). No media tier above the cap is requested; a cap
/// below the lowest Deezer tier (64 kbps) fails without network calls.
pub async fn prepare_stream_with_endpoints_cap(
    network: &NetworkClient,
    session: &DeezerSession,
    track_id: &str,
    prefer_lossless: bool,
    max_bitrate_kbps: Option<u32>,
    endpoints: &DeezerEndpoints,
) -> Result<DeezerStreamPlan, String> {
    if session.api_token.trim().is_empty() {
        return Err("Deezer: сессия не авторизована — выполните вход с ARL".to_string());
    }
    if let Some(cap) = max_bitrate_kbps {
        if cap < 64 {
            return Err(format!(
                "Deezer: нет доступного формата потока в пределах лимита битрейта ({cap} кбит/с)"
            ));
        }
    }
    let requested_id = track_id_of(track_id);
    if requested_id.is_empty() {
        return Err("Deezer: некорректный id трека".to_string());
    }
    let mut current_session = session.clone();
    let mut renewed = false;
    let mut root_error: Option<String> = None;
    let mut preview_error: Option<String> = None;
    let mut chain: Vec<String> = vec![requested_id];
    let mut gain_for_preview = 0.0f64;
    let mut index = 0usize;
    while index < chain.len() {
        let id = chain[index].clone();
        let media = match fetch_song_data(network, &current_session, endpoints, &id).await {
            Ok(media) => media,
            Err(err) => {
                root_error = Some(err);
                break;
            }
        };
        if index == 0 {
            gain_for_preview = media.gain_db;
        }
        if !media.token.trim().is_empty() {
            let mut media_result = resolve_media_url(
                network,
                &current_session,
                endpoints,
                &media.token,
                prefer_lossless,
                max_bitrate_kbps,
            )
            .await;
            if let Err(MediaFailure::Rejected { message, auth }) = &media_result {
                if *auth && !renewed {
                    renewed = true;
                    let original_error = format!("Deezer: ошибка получения потока: {message}");
                    match login_with_endpoints(network, &current_session.arl, endpoints).await {
                        Ok((new_session, _info)) => {
                            current_session = new_session;
                            media_result = resolve_media_url(
                                network,
                                &current_session,
                                endpoints,
                                &media.token,
                                prefer_lossless,
                                max_bitrate_kbps,
                            )
                            .await;
                        }
                        Err(_) => return Err(original_error),
                    }
                }
            }
            match media_result {
                Ok(source) => {
                    return Ok(DeezerStreamPlan {
                        cdn_url: source.url,
                        media_track_id: id,
                        format: source.format,
                        encrypted: true,
                        preview: false,
                        gain_db: media.gain_db,
                    });
                }
                Err(MediaFailure::Rejected { message, .. }) => {
                    root_error = Some(format!("ошибка получения потока: {message}"));
                }
                Err(MediaFailure::Transient(message)) => {
                    return Err(format!("Deezer: ошибка получения потока: {message}"));
                }
                Err(MediaFailure::Fatal(message)) => return Err(message),
            }
        }
        if !media.fallback_id.is_empty()
            && chain.len() <= MAX_REPLACEMENT_HOPS
            && !chain.contains(&media.fallback_id)
        {
            chain.push(media.fallback_id);
        }
        index += 1;
    }

    for id in &chain {
        match fetch_preview_url(network, endpoints, id).await {
            Ok(preview_url) => {
                return Ok(DeezerStreamPlan {
                    cdn_url: preview_url,
                    media_track_id: id.clone(),
                    format: "MP3_128".to_string(),
                    encrypted: false,
                    preview: true,
                    gain_db: gain_for_preview,
                });
            }
            Err(err) => preview_error = Some(err),
        }
    }
    if let Some(root) = root_error {
        return Err(normalize_deezer_error(&root));
    }
    if let Some(preview) = preview_error {
        return Err(normalize_deezer_error(&preview));
    }
    Err("Deezer: трек недоступен".to_string())
}

fn gw_track_artists(item: &Value) -> Vec<String> {
    let mut artists: Vec<String> = Vec::new();
    if let Some(list) = item.get("ARTISTS").and_then(Value::as_array) {
        for artist in list {
            let name = artist
                .get("ART_NAME")
                .and_then(Value::as_str)
                .or_else(|| artist.as_str())
                .map(str::trim)
                .unwrap_or("");
            if !name.is_empty() && !artists.iter().any(|existing| existing == name) {
                artists.push(name.to_string());
            }
        }
    }
    if artists.is_empty() {
        let name = item
            .get("ART_NAME")
            .and_then(Value::as_str)
            .map(str::trim)
            .unwrap_or("");
        if !name.is_empty() {
            artists.push(name.to_string());
        }
    }
    artists
}

pub(crate) fn gw_track_to_canonical(item: &Value) -> Option<CanonicalTrack> {
    let id = json_id_string(item.get("SNG_ID"));
    if !is_positive_library_id(&id) {
        return None;
    }
    let title = item
        .get("SNG_TITLE")
        .and_then(Value::as_str)
        .map(str::trim)
        .unwrap_or("")
        .to_string();
    let artists = gw_track_artists(item);
    let mut track = CanonicalTrack::new(title, artists);
    track.album = item
        .get("ALB_TITLE")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(ToOwned::to_owned);
    track.duration_ms = json_u64_lenient(item.get("DURATION")).saturating_mul(1000);
    let picture = item
        .get("ALB_PICTURE")
        .and_then(Value::as_str)
        .map(str::trim)
        .unwrap_or("");
    if !picture.is_empty() {
        track.cover_url = Some(format!(
            "https://e-cdns-images.dzcdn.net/images/cover/{picture}/500x500-000000-80-0-0.jpg"
        ));
    }
    track.isrc = item
        .get("ISRC")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(ToOwned::to_owned);
    track.is_explicit = json_flag(item.get("EXPLICIT_LYRICS").or_else(|| item.get("EXPLICIT")));
    track.cache_status = CacheStatus::Metadata;
    track.source_hints.insert("deezer".to_string(), id);
    Some(track)
}

/// A Flow tuner (mix) advertised by Deezer for the current listener.
#[derive(Debug, Clone, Serialize)]
pub struct DeezerFlowTuner {
    pub id: String,
    pub title: String,
}

const TUNER_QUERY: &str =
    r#"query Tuner { me { id flowTuner { discoveryTuner __typename } __typename } }"#;

const FLOW_TUNER_HEADER_QUERY: &str = r#"query FlowTunerHeader($flowConfigId: String!) {
  flowConfig(flowConfigId: $flowConfigId) {
    id title
    visuals { dynamicPageIcon { id urls(uiAssetRequest: {height: 100, width: 100}) __typename } __typename }
    __typename
  }
}"#;

/// Validates and normalizes a Flow tuner/config id like OpenDeezer's `flowID`:
/// at most 128 ASCII characters `[A-Za-z0-9_-]`, lowercased. Returns an empty
/// string for an invalid id.
fn flow_id(value: &str) -> String {
    if value.is_empty() || value.len() > 128 {
        return String::new();
    }
    if !value
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    {
        return String::new();
    }
    value.to_ascii_lowercase()
}

async fn fetch_radio_results(
    network: &NetworkClient,
    session: &DeezerSession,
    tuner: Option<&str>,
    endpoints: &DeezerEndpoints,
) -> Result<Value, String> {
    let body = match tuner {
        Some(tuner) => json!({"user_id": session.user_id, "tuner": tuner}),
        None => json!({"user_id": session.user_id}),
    };
    gw_post(network, session, endpoints, "radio.getUserRadio", &body).await
}

/// Fetches Flow radio tracks with an optional validated tuner id using the
/// configured gateway endpoints.
pub async fn flow_tracks_with_tuner_and_endpoints(
    network: &NetworkClient,
    session: &DeezerSession,
    tuner: Option<&str>,
    limit: usize,
    endpoints: &DeezerEndpoints,
) -> Result<Vec<CanonicalTrack>, String> {
    let normalized_tuner = match tuner {
        Some(raw) => {
            let id = flow_id(raw);
            if id.is_empty() {
                return Err("Deezer: некорректный id Flow-тюнера".to_string());
            }
            Some(id)
        }
        None => None,
    };
    if limit == 0 {
        return Ok(Vec::new());
    }
    let results =
        fetch_radio_results(network, session, normalized_tuner.as_deref(), endpoints).await?;
    let items: Vec<&Value> = match &results {
        Value::Array(array) => array.iter().collect(),
        Value::Object(object) => object
            .get("data")
            .and_then(Value::as_array)
            .map(|array| array.iter().collect())
            .unwrap_or_default(),
        _ => Vec::new(),
    };
    let mut out: Vec<CanonicalTrack> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    for item in items {
        if out.len() >= limit {
            break;
        }
        let Some(track) = gw_track_to_canonical(item) else {
            continue;
        };
        let Some(id) = track.source_hints.get("deezer").cloned() else {
            continue;
        };
        if seen.insert(id) {
            out.push(track);
        }
    }
    Ok(out)
}

/// Fetches the user's Deezer Flow radio tracks with the configured endpoints.
pub async fn flow_tracks_with_endpoints(
    network: &NetworkClient,
    session: &DeezerSession,
    limit: usize,
    endpoints: &DeezerEndpoints,
) -> Result<Vec<CanonicalTrack>, String> {
    flow_tracks_with_tuner_and_endpoints(network, session, None, limit, endpoints).await
}

/// Fetches Flow radio tracks, optionally scoped to a tuner id returned by
/// [`deezer_flow_tuners`]. Invalid tuner ids are rejected before any request.
pub async fn deezer_flow_tracks_with_tuner(
    network: &NetworkClient,
    session: &DeezerSession,
    tuner: Option<&str>,
    limit: usize,
) -> Result<Vec<CanonicalTrack>, String> {
    flow_tracks_with_tuner_and_endpoints(
        network,
        session,
        tuner,
        limit,
        &DeezerEndpoints::default(),
    )
    .await
}

/// Fetches the user's Deezer Flow radio tracks using the production endpoints.
/// Invalid ids are skipped, duplicates are removed and the result is capped to
/// `limit`. An empty service response yields an empty vector.
pub async fn deezer_flow_tracks(
    network: &NetworkClient,
    session: &DeezerSession,
    limit: usize,
) -> Result<Vec<CanonicalTrack>, String> {
    deezer_flow_tracks_with_tuner(network, session, None, limit).await
}

/// Resolves Flow tuners with the configured gateway and GraphQL endpoints.
/// The radio-reported tuner and the listener's discovery tuner are both looked
/// up via `FlowTunerHeader`; invalid or mismatched configs are skipped.
pub async fn deezer_flow_tuners_with_endpoints(
    network: &NetworkClient,
    session: &DeezerSession,
    gw_endpoints: &DeezerEndpoints,
    graphql_endpoints: &DeezerGraphQLEndpoints,
) -> Result<Vec<DeezerFlowTuner>, String> {
    let mut pipe = PipeSession::new(
        network,
        session,
        &gw_endpoints.user_agent,
        graphql_endpoints,
    )?;
    let results = fetch_radio_results(network, session, None, gw_endpoints).await?;
    let reported = results
        .get("tuner")
        .and_then(Value::as_str)
        .map(flow_id)
        .unwrap_or_default();
    let mut issue: Option<String> = None;
    let mut ids: Vec<String> = Vec::new();
    if !reported.is_empty() {
        ids.push(reported.clone());
    }
    let tuner_op = PipeRequest::new("Tuner", TUNER_QUERY, json!({}));
    match pipe.execute(&tuner_op).await {
        Ok(data) => {
            let me = data.get("me");
            let me_id = json_id_string(me.and_then(|value| value.get("id")));
            if me_id == session.user_id {
                let discovery_raw = me
                    .and_then(|value| value.get("flowTuner"))
                    .and_then(|value| value.get("discoveryTuner"))
                    .and_then(Value::as_str)
                    .unwrap_or("");
                let discovery = flow_id(discovery_raw);
                if !discovery.is_empty() && !ids.contains(&discovery) {
                    ids.push(discovery);
                }
            }
        }
        Err(err) => issue = Some(err),
    }
    let mut out: Vec<DeezerFlowTuner> = Vec::new();
    for id in ids {
        if id.is_empty() {
            continue;
        }
        let op = PipeRequest::new(
            "FlowTunerHeader",
            FLOW_TUNER_HEADER_QUERY,
            json!({"flowConfigId": id}),
        );
        match pipe.execute(&op).await {
            Ok(data) => {
                let Some(config) = data.get("flowConfig") else {
                    continue;
                };
                let config_id = config
                    .get("id")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .unwrap_or("");
                let title = config
                    .get("title")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .unwrap_or("");
                if config_id != id || title.is_empty() || title.chars().any(char::is_control) {
                    continue;
                }
                out.push(DeezerFlowTuner {
                    id: id.clone(),
                    title: title.to_string(),
                });
            }
            Err(err) => issue = Some(err),
        }
    }
    if out.is_empty() {
        if let Some(err) = issue {
            return Err(err);
        }
    }
    Ok(out)
}

/// Resolves Flow tuners for the current listener using production endpoints.
pub async fn deezer_flow_tuners(
    network: &NetworkClient,
    session: &DeezerSession,
) -> Result<Vec<DeezerFlowTuner>, String> {
    deezer_flow_tuners_with_endpoints(
        network,
        session,
        &DeezerEndpoints::default(),
        &DeezerGraphQLEndpoints::default(),
    )
    .await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn track_id_of_accepts_forms_and_rejects_garbage() {
        assert_eq!(track_id_of("3135556"), "3135556");
        assert_eq!(track_id_of(" -42 "), "-42");
        assert_eq!(track_id_of("deezer:track:123"), "123");
        assert_eq!(track_id_of("https://www.deezer.com/track/123?utm=1"), "123");
        assert_eq!(
            track_id_of("https://www.deezer.com/fr/track/123/#frag"),
            "123"
        );
        assert_eq!(track_id_of(""), "");
        assert_eq!(track_id_of("abc"), "");
        assert_eq!(track_id_of("12a3"), "");
        assert_eq!(track_id_of("-"), "");
    }

    #[test]
    fn sid_is_extracted_case_insensitively() {
        let mut headers = HeaderMap::new();
        headers.append(SET_COOKIE, "other=1; Path=/".parse().expect("header"));
        headers.append(
            SET_COOKIE,
            "SID=\"abc123\"; Path=/; HttpOnly".parse().expect("header"),
        );
        assert_eq!(extract_sid(&headers).as_deref(), Some("abc123"));
    }

    #[test]
    fn gw_error_shapes() {
        assert_eq!(
            gw_error(&json!({"error": [], "results": {}})).unwrap(),
            None
        );
        assert_eq!(
            gw_error(&json!({"error": {}, "results": []})).unwrap(),
            None
        );
        let detail = gw_error(&json!({"error": {"VALID_TOKEN_REQUIRED": "AUTH"}, "results": []}))
            .unwrap()
            .expect("detail");
        assert!(detail.contains("VALID_TOKEN_REQUIRED"));
        assert!(gw_error(&json!({"error": []})).is_err());
    }

    #[test]
    fn debug_redacts_session_tokens_and_plan_url() {
        let session = DeezerSession {
            arl: "super-secret-arl".to_string(),
            sid: "super-secret-sid".to_string(),
            api_token: "super-secret-api-token".to_string(),
            user_id: "42".to_string(),
            license_token: "super-secret-license-token".to_string(),
            user_name: "Listener".to_string(),
            offer: "Deezer Premium".to_string(),
            can_hq: true,
            can_hifi: true,
        };
        let debug = format!("{session:?}");
        for secret in [
            "super-secret-arl",
            "super-secret-sid",
            "super-secret-api-token",
            "super-secret-license-token",
        ] {
            assert!(!debug.contains(secret), "leaked {secret}: {debug}");
        }
        assert!(debug.contains("<redacted>"), "debug: {debug}");

        let plan = DeezerStreamPlan {
            cdn_url: "https://cdn.example.invalid/track.flac?signed=secret-token".to_string(),
            media_track_id: "3135556".to_string(),
            format: "FLAC".to_string(),
            encrypted: true,
            preview: false,
            gain_db: -1.5,
        };
        let debug = format!("{plan:?}");
        assert!(!debug.contains("cdn.example.invalid"));
        assert!(!debug.contains("secret-token"));
        assert!(debug.contains("<redacted>"), "debug: {debug}");
        assert!(debug.contains("3135556"));
    }
}
