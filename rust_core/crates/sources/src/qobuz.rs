//! Qobuz lossless / Hi-Res FLAC source (direct Qobuz API with signed `getFileUrl` requests).
//!
//! Provenance: port of `donors/YumaPlayer/flaccore` (commit `690f932`), files
//! `qbdlx/QbdlxApiClient.kt`, `qbdlx/QbdlxSigner.kt`, `qbdlx/QbdlxSigningResolver.kt`,
//! `qbdlx/QbdlxQobuzModels.kt`, `qbdlx/QobuzLoginClient.kt`,
//! `qbdlx/QobuzWebCredentialsClient.kt` and `qbdlx/QbdlxCredentialStore.kt`
//! (GPL-3.0; YumaPlayer by MuwMix, signing/model layer ported there from Stash, GPL-3.0).
//! Only the protocol, signing formula and classification rules were ported; Android/OkHttp
//! code is intentionally absent and all requests go through `network::NetworkClient`.
//! User tokens, app secrets and stream URLs are never logged and never embedded in errors.

use std::collections::HashMap;
use std::sync::OnceLock;

use async_trait::async_trait;
use core_models::{
    now_ms, AudioCodec, AudioStreamResult, CanonicalTrack, QualityProfile, SearchFilter,
};
use md5::{Digest, Md5};
use network::{NetworkClient, NetworkError};
use percent_encoding::{utf8_percent_encode, AsciiSet, NON_ALPHANUMERIC};
use plugin_traits::{MusicSource, SourceError};
use regex::Regex;
use serde_json::Value;

pub const QOBUZ_WEB_BASE: &str = "https://open.qobuz.com";
const DEFAULT_API_BASE: &str = "https://www.qobuz.com";
const API_UA: &str = "Mozilla/5.0 (Linux; Android 15) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/149.0.0.0 Mobile Safari/537.36";
const WEB_UA: &str = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36";
const MAX_WEB_SCRIPTS: usize = 12;
const MAX_TOKEN_LENGTH: usize = 512;
const STREAM_EXPIRES_MS: i64 = 30 * 60 * 1000;

const ENCODE_SET: &AsciiSet = &NON_ALPHANUMERIC
    .remove(b'-')
    .remove(b'_')
    .remove(b'.')
    .remove(b'~');

fn encode_component(value: &str) -> String {
    utf8_percent_encode(value, ENCODE_SET).to_string()
}

fn md5_hex(input: &str) -> String {
    let mut hasher = Md5::new();
    hasher.update(input.as_bytes());
    hex::encode(hasher.finalize())
}

#[derive(Clone, PartialEq, Eq)]
pub struct QobuzCredentials {
    pub token: String,
    pub email: Option<String>,
    pub app_id: String,
    pub app_secret: String,
}

impl std::fmt::Debug for QobuzCredentials {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("QobuzCredentials")
            .field("token", &"<redacted>")
            .field("email", &self.email.as_ref().map(|_| "<redacted>"))
            .field("app_id", &self.app_id)
            .field("app_secret", &"<redacted>")
            .finish()
    }
}

#[derive(Clone, PartialEq, Eq)]
pub struct QobuzWebCreds {
    pub app_id: String,
    pub app_secret: String,
}

impl std::fmt::Debug for QobuzWebCreds {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("QobuzWebCreds")
            .field("app_id", &self.app_id)
            .field("app_secret", &"<redacted>")
            .finish()
    }
}

/// Extracts `app_id`/`app_secret` from a Qobuz web bundle script.
pub fn parse_qobuz_web_credentials(js: &str) -> Option<QobuzWebCreds> {
    static CREDS_RE: OnceLock<Regex> = OnceLock::new();
    let regex = CREDS_RE.get_or_init(|| {
        Regex::new(r#"app_id:"(\d{9})",app_secret:"([a-f0-9]{32})""#)
            .expect("valid qobuz web credentials regex")
    });
    let captures = regex.captures(js)?;
    Some(QobuzWebCreds {
        app_id: captures.get(1)?.as_str().to_string(),
        app_secret: captures.get(2)?.as_str().to_string(),
    })
}

fn web_headers() -> HashMap<String, String> {
    let mut headers = HashMap::new();
    headers.insert("User-Agent".into(), WEB_UA.into());
    headers
}

fn unique_push(list: &mut Vec<String>, value: String) {
    if !value.is_empty() && !list.contains(&value) {
        list.push(value);
    }
}

/// Fetches `app_id`/`app_secret` from the public Qobuz web player bundles.
pub async fn fetch_qobuz_web_credentials(
    network: &NetworkClient,
    web_base: &str,
) -> Result<QobuzWebCreds, SourceError> {
    let base = web_base.trim().trim_end_matches('/');
    if base.is_empty() {
        return Err(SourceError::Unsupported(
            "Qobuz: не задан адрес open.qobuz.com".into(),
        ));
    }
    let index_url = format!("{base}/");
    let html = network
        .get_text(&index_url, &web_headers())
        .await
        .map_err(|err| {
            SourceError::Network(format!("Qobuz: не удалось загрузить {base}: {err}"))
        })?;

    static RESOURCES_RE: OnceLock<Regex> = OnceLock::new();
    let resources_re = RESOURCES_RE.get_or_init(|| {
        Regex::new(r#"/resources/[^"']+\.js"#).expect("valid qobuz resources regex")
    });
    static SCRIPT_SRC_RE: OnceLock<Regex> = OnceLock::new();
    let script_src_re = SCRIPT_SRC_RE.get_or_init(|| {
        Regex::new(r#"<script[^>]+src=["']([^"']+\.js[^"']*)["']"#).expect("valid script src regex")
    });

    let mut chunks: Vec<String> = Vec::new();
    for matched in resources_re.find_iter(&html) {
        unique_push(&mut chunks, matched.as_str().to_string());
    }
    if chunks.is_empty() {
        for captures in script_src_re.captures_iter(&html) {
            if let Some(src) = captures.get(1) {
                unique_push(&mut chunks, src.as_str().to_string());
            }
        }
    }
    if chunks.is_empty() {
        return Err(SourceError::Unsupported(
            "Qobuz: не удалось найти web-credentials (app_id/app_secret) на open.qobuz.com".into(),
        ));
    }

    for chunk in chunks.into_iter().take(MAX_WEB_SCRIPTS) {
        let url = if chunk.starts_with("http://") || chunk.starts_with("https://") {
            chunk
        } else if chunk.starts_with('/') {
            format!("{base}{chunk}")
        } else {
            format!("{base}/{chunk}")
        };
        let Ok(js) = network.get_text(&url, &web_headers()).await else {
            continue;
        };
        if let Some(creds) = parse_qobuz_web_credentials(&js) {
            return Ok(creds);
        }
    }
    Err(SourceError::Unsupported(
        "Qobuz: не удалось получить web-credentials (app_id/app_secret) на open.qobuz.com".into(),
    ))
}

async fn get_api_json(
    network: &NetworkClient,
    url: &str,
    headers: &HashMap<String, String>,
) -> Result<Value, NetworkError> {
    let response = network.get_with_headers(url, headers).await?;
    response
        .json::<Value>()
        .await
        .map_err(|err| NetworkError::Json(err.to_string()))
}

fn invalid_password_error() -> SourceError {
    SourceError::Unsupported("Qobuz: неверный email или пароль".into())
}

fn invalid_token_error() -> SourceError {
    SourceError::Unsupported("Qobuz: токен недействителен или истёк".into())
}

fn free_account_error() -> SourceError {
    SourceError::Unsupported(
        "Qobuz: аккаунт без подписки (нужен Studio/Sublime для полных FLAC)".into(),
    )
}

fn qobuz_user_is_free(user: &Value) -> bool {
    let params = user
        .get("credential")
        .and_then(|credential| credential.get("parameters"))
        .filter(|parameters| parameters.is_object());
    if let Some(params) = params {
        let lossless = params.get("lossless_streaming").and_then(Value::as_bool);
        let hires = params.get("hires_streaming").and_then(Value::as_bool);
        return lossless == Some(false) && hires != Some(true);
    }
    match user.get("subscription") {
        None | Some(Value::Null) => true,
        Some(_) => false,
    }
}

fn looks_like_qobuz_user(value: &Value) -> bool {
    value.as_object().is_some_and(|object| {
        ["email", "credential", "subscription", "id"]
            .iter()
            .any(|key| object.contains_key(*key))
    })
}

fn token_rejected_error() -> SourceError {
    SourceError::Unsupported("Qobuz: токен отклонён — обновите вход".into())
}

fn clean_qobuz_token(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > MAX_TOKEN_LENGTH {
        return None;
    }
    if trimmed
        .chars()
        .any(|character| character.is_whitespace() || character.is_control())
    {
        return None;
    }
    Some(trimmed.to_string())
}

/// Logs in to Qobuz with email + password (MD5 hashed) and returns credentials for the account.
pub async fn qobuz_login_with_password(
    network: &NetworkClient,
    api_base: &str,
    web_base: &str,
    email: &str,
    password: &str,
) -> Result<QobuzCredentials, SourceError> {
    let email = email.trim();
    if email.is_empty() || password.is_empty() {
        return Err(invalid_password_error());
    }
    let creds = fetch_qobuz_web_credentials(network, web_base).await?;
    let api_base = api_base.trim().trim_end_matches('/');
    let password_md5 = md5_hex(password);
    let url = format!(
        "{api_base}/api.json/0.2/user/login?email={}&password={password_md5}&app_id={}",
        encode_component(email),
        encode_component(&creds.app_id)
    );
    let mut headers = HashMap::new();
    headers.insert("X-App-Id".into(), creds.app_id.clone());
    headers.insert("Accept".into(), "application/json".into());
    headers.insert("User-Agent".into(), WEB_UA.into());

    let value = match get_api_json(network, &url, &headers).await {
        Ok(value) => value,
        Err(NetworkError::HttpStatus(code, _)) if code == 400 || code == 401 => {
            return Err(invalid_password_error())
        }
        Err(NetworkError::HttpStatus(code, _)) => {
            return Err(SourceError::Network(format!(
                "Qobuz: HTTP {code} при входе"
            )))
        }
        Err(NetworkError::Json(_)) => {
            return Err(SourceError::Parse(
                "Qobuz: неразборчивый ответ входа".into(),
            ))
        }
        Err(err) => return Err(SourceError::Network(format!("Qobuz: {err}"))),
    };

    let token = value
        .get("user_auth_token")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|token| !token.is_empty())
        .ok_or_else(invalid_password_error)?;
    let user = value.get("user").filter(|user| user.is_object());
    if let Some(user) = user {
        if qobuz_user_is_free(user) {
            return Err(free_account_error());
        }
    }
    let email = user
        .and_then(|user| user.get("email"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|email| !email.is_empty())
        .map(ToOwned::to_owned);
    Ok(QobuzCredentials {
        token: token.to_string(),
        email,
        app_id: creds.app_id,
        app_secret: creds.app_secret,
    })
}

/// Validates a pasted Qobuz user token against `/user/get` and returns credentials.
pub async fn qobuz_login_with_token(
    network: &NetworkClient,
    api_base: &str,
    web_base: &str,
    token: &str,
) -> Result<QobuzCredentials, SourceError> {
    let cleaned = clean_qobuz_token(token).ok_or_else(invalid_token_error)?;
    let creds = fetch_qobuz_web_credentials(network, web_base).await?;
    let api_base = api_base.trim().trim_end_matches('/');
    let url = format!(
        "{api_base}/api.json/0.2/user/get?app_id={}",
        encode_component(&creds.app_id)
    );
    let mut headers = HashMap::new();
    headers.insert("X-App-Id".into(), creds.app_id.clone());
    headers.insert("X-User-Auth-Token".into(), cleaned.clone());
    headers.insert("Accept".into(), "application/json".into());
    headers.insert("User-Agent".into(), WEB_UA.into());

    let value = match get_api_json(network, &url, &headers).await {
        Ok(value) => value,
        Err(NetworkError::HttpStatus(code, _)) if code == 400 || code == 401 => {
            return Err(invalid_token_error())
        }
        Err(NetworkError::HttpStatus(code, _)) => {
            return Err(SourceError::Network(format!(
                "Qobuz: HTTP {code} при проверке токена"
            )))
        }
        Err(NetworkError::Json(_)) => {
            return Err(SourceError::Parse(
                "Qobuz: неразборчивый ответ проверки токена".into(),
            ))
        }
        Err(err) => return Err(SourceError::Network(format!("Qobuz: {err}"))),
    };

    let candidate = value
        .get("user")
        .filter(|user| user.is_object())
        .unwrap_or(&value);
    if !looks_like_qobuz_user(candidate) {
        return Err(token_rejected_error());
    }
    let user = candidate;
    if qobuz_user_is_free(user) {
        return Err(free_account_error());
    }
    let email = user
        .get("email")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|email| !email.is_empty())
        .map(ToOwned::to_owned);
    Ok(QobuzCredentials {
        token: cleaned,
        email,
        app_id: creds.app_id,
        app_secret: creds.app_secret,
    })
}

/// Qobuz `request_sig` for `track/getFileUrl`:
/// `md5("trackgetFileUrl" + "format_id{format_id}" + "intentstream" +
/// "track_id{track_id}" + request_ts + app_secret)`.
pub fn qobuz_sign_file_url(
    request_ts: i64,
    track_id: i64,
    format_id: u32,
    app_secret: &str,
) -> String {
    let payload = format!(
        "trackgetFileUrlformat_id{format_id}intentstreamtrack_id{track_id}{request_ts}{app_secret}"
    );
    md5_hex(&payload)
}

fn value_u32(value: &Value) -> Option<u32> {
    match value {
        Value::Number(number) => number
            .as_u64()
            .and_then(|n| u32::try_from(n).ok())
            .or_else(|| number.as_i64().and_then(|n| u32::try_from(n).ok()))
            .or_else(|| {
                number
                    .as_f64()
                    .filter(|f| f.is_finite() && *f >= 0.0)
                    .map(|f| f as u32)
            }),
        Value::String(text) => text.trim().parse::<u32>().ok(),
        _ => None,
    }
}

fn value_f64(value: &Value) -> Option<f64> {
    match value {
        Value::Number(number) => number.as_f64(),
        Value::String(text) => text.trim().parse::<f64>().ok(),
        _ => None,
    }
}

fn value_i64(value: &Value) -> Option<i64> {
    match value {
        Value::Number(number) => number
            .as_i64()
            .or_else(|| number.as_u64().and_then(|n| i64::try_from(n).ok())),
        Value::String(text) => text.trim().parse::<i64>().ok(),
        _ => None,
    }
}

fn value_boolish(value: &Value) -> bool {
    match value {
        Value::Bool(flag) => *flag,
        Value::Number(number) => number.as_i64().is_some_and(|n| n != 0),
        Value::String(text) => matches!(
            text.trim().to_ascii_lowercase().as_str(),
            "true" | "1" | "yes"
        ),
        _ => false,
    }
}

fn non_empty_field<'a>(value: &'a Value, key: &str) -> Option<&'a str> {
    value
        .get(key)
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|text| !text.is_empty())
}

/// Parses a Qobuz `catalog/search` payload (`tracks.items[]`).
pub fn parse_qobuz_search(value: &Value) -> Vec<CanonicalTrack> {
    let Some(items) = value
        .get("tracks")
        .and_then(|tracks| tracks.get("items"))
        .and_then(Value::as_array)
    else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for item in items {
        if item.get("streamable").and_then(Value::as_bool) == Some(false) {
            continue;
        }
        let Some(id) = item.get("id").and_then(value_i64) else {
            continue;
        };
        let Some(title) = non_empty_field(item, "title") else {
            continue;
        };
        let mut artists: Vec<String> = item
            .get("performer")
            .and_then(|performer| non_empty_field(performer, "name"))
            .map(|name| vec![name.to_string()])
            .unwrap_or_default();
        if artists.is_empty() {
            artists.push("Unknown artist".into());
        }
        let mut track = CanonicalTrack::new(title, artists);
        let album = item.get("album");
        track.album = album
            .and_then(|album| non_empty_field(album, "title"))
            .map(ToOwned::to_owned);
        track.cover_url = album
            .and_then(|album| album.get("image"))
            .and_then(|image| {
                non_empty_field(image, "large")
                    .or_else(|| non_empty_field(image, "thumbnail"))
                    .or_else(|| non_empty_field(image, "small"))
            })
            .map(ToOwned::to_owned);
        track.duration_ms = item
            .get("duration")
            .and_then(|duration| match duration {
                Value::Number(number) => number
                    .as_u64()
                    .or_else(|| number.as_i64().and_then(|n| u64::try_from(n).ok()))
                    .or_else(|| {
                        number
                            .as_f64()
                            .filter(|f| f.is_finite() && *f >= 0.0)
                            .map(|f| f as u64)
                    }),
                Value::String(text) => text.trim().parse::<u64>().ok(),
                _ => None,
            })
            .map(|seconds| seconds.saturating_mul(1000))
            .unwrap_or(0);
        track.isrc = non_empty_field(item, "isrc").map(ToOwned::to_owned);
        track.is_explicit = item.get("parental_warning").is_some_and(value_boolish);
        track.source_hints.insert("qobuz".into(), id.to_string());
        out.push(track);
    }
    out
}

#[derive(Clone)]
pub struct QobuzSource {
    network: NetworkClient,
    api_base: String,
    credentials: QobuzCredentials,
}

impl std::fmt::Debug for QobuzSource {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("QobuzSource")
            .field("network", &self.network)
            .field("api_base", &self.api_base)
            .field("credentials", &self.credentials)
            .finish()
    }
}

impl QobuzSource {
    pub fn new(
        network: NetworkClient,
        api_base: impl Into<String>,
        credentials: QobuzCredentials,
    ) -> Self {
        let api_base = api_base.into().trim().trim_end_matches('/').to_string();
        Self {
            network,
            api_base: if api_base.is_empty() {
                DEFAULT_API_BASE.to_string()
            } else {
                api_base
            },
            credentials,
        }
    }

    fn api_headers(&self) -> HashMap<String, String> {
        let mut headers = HashMap::new();
        headers.insert("X-App-Id".into(), self.credentials.app_id.clone());
        headers.insert("X-User-Auth-Token".into(), self.credentials.token.clone());
        headers.insert("Accept".into(), "application/json".into());
        headers.insert("User-Agent".into(), API_UA.into());
        headers
    }

    async fn try_format(
        &self,
        track_id: i64,
        requested_format: u32,
        prefer_lossless: bool,
        max_bitrate_kbps: Option<u32>,
    ) -> FormatAttempt {
        let request_ts = now_ms() / 1000;
        let request_sig = qobuz_sign_file_url(
            request_ts,
            track_id,
            requested_format,
            &self.credentials.app_secret,
        );
        let url = format!(
            "{}/api.json/0.2/track/getFileUrl?track_id={track_id}&format_id={requested_format}&app_id={}&request_ts={request_ts}&request_sig={request_sig}&intent=stream",
            self.api_base,
            encode_component(&self.credentials.app_id)
        );
        let value = match get_api_json(&self.network, &url, &self.api_headers()).await {
            Ok(value) => value,
            Err(NetworkError::HttpStatus(code, _)) if code == 401 || code == 403 => {
                return FormatAttempt::Fatal(SourceError::Unsupported(
                    "Qobuz: токен отклонён (401) — обновите вход".into(),
                ))
            }
            Err(NetworkError::HttpStatus(code, _)) => {
                return FormatAttempt::Retry(SourceError::Network(format!(
                    "Qobuz: HTTP {code} при получении потока"
                )))
            }
            Err(NetworkError::Json(_)) => {
                return FormatAttempt::Fatal(SourceError::Parse(
                    "Qobuz: неразборчивый ответ getFileUrl".into(),
                ))
            }
            Err(err) => return FormatAttempt::Retry(SourceError::Network(format!("Qobuz: {err}"))),
        };
        let Some(object) = value.as_object() else {
            return FormatAttempt::Fatal(SourceError::Parse(
                "Qobuz: неразборчивый ответ getFileUrl".into(),
            ));
        };

        let stream_url = non_empty_field(&value, "url").map(ToOwned::to_owned);
        let response_format = object
            .get("format_id")
            .and_then(value_u32)
            .unwrap_or(requested_format);
        let bit_depth = object.get("bit_depth").and_then(value_u32).unwrap_or(0);
        let sampling_rate = object
            .get("sampling_rate")
            .and_then(value_f64)
            .unwrap_or(0.0);
        let sample = object.get("sample").is_some_and(value_boolish);
        let restrictions: Vec<String> = object
            .get("restrictions")
            .and_then(Value::as_array)
            .map(|items| {
                items
                    .iter()
                    .filter_map(|item| {
                        item.get("code")
                            .and_then(Value::as_str)
                            .or_else(|| item.as_str())
                    })
                    .map(ToOwned::to_owned)
                    .collect()
            })
            .unwrap_or_default();

        if sample {
            return FormatAttempt::Fatal(SourceError::Unsupported(
                "Qobuz: получен только 30-секундный preview (проверьте подписку и app_id/app_secret)"
                    .into(),
            ));
        }
        if let Some(code) = restrictions
            .iter()
            .find(|code| is_entitlement_restriction(code))
        {
            return FormatAttempt::Fatal(SourceError::Unsupported(format!(
                "Qobuz: трек недоступен по подписке или региону (ограничение {code})"
            )));
        }
        if response_format < 6 {
            if !prefer_lossless && response_format == 5 {
                let Some(stream_url) = stream_url else {
                    return FormatAttempt::Retry(SourceError::Parse(
                        "Qobuz: пустой ответ getFileUrl".into(),
                    ));
                };
                if let Some(cap) = max_bitrate_kbps.filter(|cap| *cap < 320) {
                    return FormatAttempt::Fatal(SourceError::Unsupported(format!(
                        "Qobuz: доступный формат 320 kbps выше лимита {cap} kbps"
                    )));
                }
                let sample_rate_hz = if sampling_rate > 0.0 {
                    (sampling_rate * 1000.0).round() as u32
                } else {
                    44_100
                };
                let mut headers = HashMap::new();
                headers.insert("User-Agent".into(), API_UA.into());
                return FormatAttempt::Stream(AudioStreamResult {
                    url_or_path: stream_url,
                    codec: AudioCodec::Mp3,
                    container: "mp3".into(),
                    bitrate_kbps: 320,
                    sample_rate_hz,
                    bit_depth: None,
                    replay_gain_db: None,
                    source_id: "qobuz".into(),
                    is_lossless: false,
                    sponsorblock_skip_ranges: Vec::new(),
                    headers,
                    expires_at_ms: Some(now_ms().saturating_add(STREAM_EXPIRES_MS)),
                });
            }
            return FormatAttempt::Fatal(SourceError::Unsupported(format!(
                "Qobuz: формат {response_format} недоступен — нужна подписка Studio/Sublime для полного FLAC"
            )));
        }
        let Some(stream_url) = stream_url else {
            return FormatAttempt::Retry(SourceError::Parse(
                "Qobuz: пустой ответ getFileUrl".into(),
            ));
        };
        let sample_rate_hz = if sampling_rate > 0.0 {
            (sampling_rate * 1000.0).round() as u32
        } else {
            44_100
        };
        let bit_depth_opt = if bit_depth > 0 {
            Some(u8::try_from(bit_depth).unwrap_or(16))
        } else {
            Some(16)
        };
        let bitrate_kbps = if bit_depth >= 24 {
            if sampling_rate >= 88.0 {
                4608
            } else {
                2304
            }
        } else {
            1411
        };
        if let Some(cap) = max_bitrate_kbps.filter(|cap| bitrate_kbps > *cap) {
            return FormatAttempt::Retry(SourceError::Unsupported(format!(
                "Qobuz: FLAC {bitrate_kbps} kbps выше лимита {cap} kbps"
            )));
        }
        let mut headers = HashMap::new();
        headers.insert("User-Agent".into(), API_UA.into());
        FormatAttempt::Stream(AudioStreamResult {
            url_or_path: stream_url,
            codec: AudioCodec::Flac,
            container: "flac".into(),
            bitrate_kbps,
            sample_rate_hz,
            bit_depth: bit_depth_opt,
            replay_gain_db: None,
            source_id: "qobuz".into(),
            is_lossless: true,
            sponsorblock_skip_ranges: Vec::new(),
            headers,
            expires_at_ms: Some(now_ms().saturating_add(STREAM_EXPIRES_MS)),
        })
    }
}

fn is_entitlement_restriction(code: &str) -> bool {
    let lower = code.to_ascii_lowercase();
    [
        "userunauthenticated",
        "usersubscription",
        "not_entitled",
        "notentitled",
        "user_blocked",
        "userblocked",
    ]
    .iter()
    .any(|marker| lower.contains(marker))
}

enum FormatAttempt {
    Stream(AudioStreamResult),
    Retry(SourceError),
    Fatal(SourceError),
}

#[async_trait]
impl MusicSource for QobuzSource {
    fn source_id(&self) -> &str {
        "qobuz"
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
        let limit = if filter.limit == 0 { 10 } else { filter.limit };
        let url = format!(
            "{}/api.json/0.2/catalog/search?query={}&type=tracks&limit={limit}&app_id={}",
            self.api_base,
            encode_component(trimmed),
            encode_component(&self.credentials.app_id)
        );
        let value = match get_api_json(&self.network, &url, &self.api_headers()).await {
            Ok(value) => value,
            Err(NetworkError::HttpStatus(code, _)) if code == 401 || code == 403 => {
                return Err(SourceError::Unsupported(
                    "Qobuz: токен отклонён (401) — обновите вход".into(),
                ))
            }
            Err(NetworkError::Json(_)) => {
                return Err(SourceError::Parse(
                    "Qobuz: неразборчивый ответ поиска".into(),
                ))
            }
            Err(err) => return Err(SourceError::Network(format!("Qobuz: {err}"))),
        };
        let mut tracks = parse_qobuz_search(&value);
        tracks.truncate(limit as usize);
        Ok(tracks)
    }

    async fn resolve_stream(
        &self,
        track: &CanonicalTrack,
        quality: &QualityProfile,
    ) -> Result<AudioStreamResult, SourceError> {
        let raw_id = track
            .source_hints
            .get("qobuz")
            .map(String::as_str)
            .map(str::trim)
            .filter(|id| !id.is_empty())
            .ok_or_else(|| SourceError::Unsupported("Qobuz: трек без qobuz-id".into()))?;
        let track_id = raw_id
            .parse::<i64>()
            .ok()
            .filter(|id| *id > 0)
            .ok_or_else(|| SourceError::Unsupported("Qobuz: некорректный qobuz-id".into()))?;
        let formats: &[u32] = if quality.prefer_lossless {
            &[27, 7, 6]
        } else {
            &[5, 6]
        };
        let mut last_error: Option<SourceError> = None;
        for requested_format in formats {
            match self
                .try_format(
                    track_id,
                    *requested_format,
                    quality.prefer_lossless,
                    quality.max_bitrate_kbps,
                )
                .await
            {
                FormatAttempt::Stream(stream) => return Ok(stream),
                FormatAttempt::Retry(err) => last_error = Some(err),
                FormatAttempt::Fatal(err) => return Err(err),
            }
        }
        Err(last_error
            .unwrap_or_else(|| SourceError::Unsupported("Qobuz: поток недоступен".into())))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const SEARCH_FIXTURE: &str = include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/tests/fixtures/qobuz/search.json"
    ));
    const WEB_CREDS_JS: &str = include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/tests/fixtures/qobuz/web_creds.js"
    ));

    #[test]
    fn web_credentials_parser_extracts_app_id_and_secret() {
        let creds = parse_qobuz_web_credentials(WEB_CREDS_JS).unwrap();
        assert_eq!(creds.app_id, "123456789");
        assert_eq!(creds.app_secret, "0123456789abcdef0123456789abcdef");
        assert!(parse_qobuz_web_credentials("no creds here").is_none());
        assert!(parse_qobuz_web_credentials(
            r#"app_id:"12345",app_secret:"0123456789abcdef0123456789abcdef""#
        )
        .is_none());
    }

    #[test]
    fn file_url_signing_matches_known_vector() {
        assert_eq!(
            qobuz_sign_file_url(
                1_700_000_000,
                123_456_789,
                27,
                "0123456789abcdef0123456789abcdef"
            ),
            "325ade15dc6e796bdd252340c2b321cc"
        );
        assert_eq!(md5_hex("secret"), "5ebe2294ecd0e0f08eab7690d2a6ee69");
        // Donor HAR vectors from `QbdlxSignerTest.kt` (YumaPlayer commit 690f932).
        let donor_secret = "abb21364945c0583309667d13ca3d93a";
        assert_eq!(
            qobuz_sign_file_url(1_782_781_652, 2_841_459, 27, donor_secret),
            "013c10042c5e15ca5f1d85610bdd62ad"
        );
        assert_eq!(
            qobuz_sign_file_url(1_782_781_565, 3_144_087, 6, donor_secret),
            "ff083dedd464374d86affbb22daeae01"
        );
    }

    #[test]
    fn debug_output_redacts_credentials_and_secrets() {
        let creds = QobuzCredentials {
            token: "token-secret-value".into(),
            email: Some("private@example.test".into()),
            app_id: "123456789".into(),
            app_secret: "0123456789abcdef0123456789abcdef".into(),
        };
        let rendered = format!("{creds:?}");
        assert!(rendered.contains("QobuzCredentials"));
        assert!(rendered.contains("123456789"));
        assert!(rendered.contains("<redacted>"));
        assert!(!rendered.contains("token-secret-value"));
        assert!(!rendered.contains("0123456789abcdef0123456789abcdef"));
        assert!(!rendered.contains("private@example.test"));

        let web = QobuzWebCreds {
            app_id: "123456789".into(),
            app_secret: "0123456789abcdef0123456789abcdef".into(),
        };
        let rendered = format!("{web:?}");
        assert!(rendered.contains("QobuzWebCreds"));
        assert!(rendered.contains("<redacted>"));
        assert!(!rendered.contains("0123456789abcdef0123456789abcdef"));
    }

    #[test]
    fn user_payload_shape_rejects_error_envelopes() {
        for valid in [
            json!({"email": "u@example.test"}),
            json!({"credential": {"parameters": {}}}),
            json!({"subscription": {"offer": "studio"}}),
            json!({"id": 7}),
            json!({"subscription": null}),
        ] {
            assert!(looks_like_qobuz_user(&valid), "{valid}");
        }
        for invalid in [
            json!({}),
            json!({"error": "invalid_token"}),
            json!({"error": {"message": "bad"}}),
            json!("not an object"),
            json!([1, 2]),
        ] {
            assert!(!looks_like_qobuz_user(&invalid), "{invalid}");
        }
    }

    #[test]
    fn search_fixture_parses_and_skips_unstreamable() {
        let value: Value = serde_json::from_str(SEARCH_FIXTURE).unwrap();
        let tracks = parse_qobuz_search(&value);
        assert_eq!(tracks.len(), 1);
        let track = &tracks[0];
        assert_eq!(track.title, "Around the World");
        assert_eq!(track.artists, vec!["Daft Punk"]);
        assert_eq!(track.album.as_deref(), Some("Homework"));
        assert_eq!(
            track.cover_url.as_deref(),
            Some("https://static.qobuz.com/images/covers/large.jpg")
        );
        assert_eq!(track.duration_ms, 429_000);
        assert_eq!(track.isrc.as_deref(), Some("GBDUW0600009"));
        assert!(!track.is_explicit);
        assert_eq!(
            track.source_hints.get("qobuz").map(String::as_str),
            Some("123456789")
        );
    }

    #[test]
    fn search_parser_handles_fallbacks_and_explicit() {
        let value = json!({
            "tracks": {
                "items": [
                    {
                        "id": 42,
                        "title": "Explicit Song",
                        "duration": 10,
                        "streamable": true,
                        "performer": {"name": "Artist"},
                        "parental_warning": true,
                        "album": {
                            "title": "Album",
                            "image": {
                                "thumbnail": "https://img/thumb.jpg",
                                "small": "https://img/small.jpg"
                            }
                        }
                    },
                    {
                        "id": "43",
                        "title": "Fallback Cover",
                        "duration": 5.5,
                        "album": {"image": {"small": "https://img/small.jpg"}}
                    }
                ]
            }
        });
        let tracks = parse_qobuz_search(&value);
        assert_eq!(tracks.len(), 2);
        assert_eq!(tracks[0].duration_ms, 10_000);
        assert!(tracks[0].is_explicit);
        assert_eq!(
            tracks[0].cover_url.as_deref(),
            Some("https://img/thumb.jpg")
        );
        assert_eq!(tracks[1].source_hints["qobuz"], "43");
        assert_eq!(tracks[1].artists, vec!["Unknown artist"]);
        assert_eq!(
            tracks[1].cover_url.as_deref(),
            Some("https://img/small.jpg")
        );
        assert_eq!(tracks[1].duration_ms, 5_000);
    }

    #[test]
    fn free_account_detection_matches_donor_rules() {
        // Parameters present: free only when lossless is explicitly false and hires is not true.
        assert!(qobuz_user_is_free(&json!({
            "credential": {"parameters": {"lossless_streaming": false, "hires_streaming": false}}
        })));
        assert!(qobuz_user_is_free(&json!({
            "credential": {"parameters": {"lossless_streaming": false}}
        })));
        assert!(!qobuz_user_is_free(&json!({
            "credential": {"parameters": {"lossless_streaming": false, "hires_streaming": true}}
        })));
        assert!(!qobuz_user_is_free(&json!({
            "credential": {"parameters": {"lossless_streaming": true, "hires_streaming": false}}
        })));
        // Parameters absent: subscription null/missing means free.
        assert!(qobuz_user_is_free(&json!({"subscription": null})));
        assert!(qobuz_user_is_free(&json!({})));
        assert!(!qobuz_user_is_free(
            &json!({"subscription": {"offer": "studio"}})
        ));
    }

    #[test]
    fn token_cleaning_rejects_control_whitespace_and_oversize() {
        assert_eq!(
            clean_qobuz_token("  token-placeholder  "),
            Some("token-placeholder".into())
        );
        assert!(clean_qobuz_token("").is_none());
        assert!(clean_qobuz_token("   ").is_none());
        assert!(clean_qobuz_token("has space").is_none());
        assert!(clean_qobuz_token("line\nbreak").is_none());
        assert!(clean_qobuz_token(&"a".repeat(MAX_TOKEN_LENGTH + 1)).is_none());
        assert!(clean_qobuz_token(&"a".repeat(MAX_TOKEN_LENGTH)).is_some());
    }

    #[test]
    fn restriction_classification_matches_entitlement_codes() {
        assert!(is_entitlement_restriction("UserUnauthenticated"));
        assert!(is_entitlement_restriction("UserSubscription"));
        assert!(is_entitlement_restriction("TrackNotEntitled"));
        assert!(!is_entitlement_restriction("SomeRateLimit"));
    }
}
