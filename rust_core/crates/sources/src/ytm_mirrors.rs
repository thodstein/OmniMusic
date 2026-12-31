//! Piped / Invidious fallback resolution for YouTube Music tracks.
//!
//! When InnerTube tokenless clients fail (bot check, no direct audio URL, blocked egress) the
//! sources crate asks Piped and Invidious mirrors for the audio stream. All requests go through
//! the shared [`NetworkClient`] so the split router (`eu_proxy` for mirror hosts from
//! `config/endpoints_override.json`) and the per-host circuit breaker apply. Stream URLs are
//! only taken from mirror responses or built against the mirror's own `latest_version` proxy
//! endpoint; this module never constructs `googlevideo` hosts itself.

use std::collections::HashMap;
use std::time::{Duration, Instant};

use core_models::{now_ms, AudioCodec, AudioStreamResult, QualityProfile, TimeRange};
use network::{redacted_url, NetworkClient};
use plugin_traits::SourceError;
use serde_json::Value;

use crate::ytm::{
    record_mirror_attempt, record_mirror_failure, record_mirror_win, short_error_text,
    source_error_text,
};

/// Browser UA used for mirror API calls and for stream URLs handed to the player.
const MIRROR_USER_AGENT: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 \
(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

/// Default per-request timeout for a single Piped/Invidious mirror call.
pub const DEFAULT_MIRROR_TIMEOUT_MS: u64 = 4_000;
/// Default total budget spent across all mirrors before giving up (keeps fallback short).
pub const DEFAULT_MIRROR_BUDGET_MS: u64 = 12_000;

/// Piped/Invidious mirror configuration parsed from `config/endpoints_override.json`
/// (`meta.piped.mirrors`, `meta.invidious.mirrors`, `audio.ytm_mirrors`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MirrorConfig {
    pub enabled: bool,
    pub piped: Vec<String>,
    pub invidious: Vec<String>,
    pub piped_timeout_ms: u64,
    pub invidious_timeout_ms: u64,
    pub budget_ms: u64,
}

impl Default for MirrorConfig {
    fn default() -> Self {
        Self {
            enabled: true,
            piped: Vec::new(),
            invidious: Vec::new(),
            piped_timeout_ms: DEFAULT_MIRROR_TIMEOUT_MS,
            invidious_timeout_ms: DEFAULT_MIRROR_TIMEOUT_MS,
            budget_ms: DEFAULT_MIRROR_BUDGET_MS,
        }
    }
}

impl MirrorConfig {
    /// Parses mirror settings from the parsed `endpoints_override.json` document.
    /// Missing or malformed entries fall back to safe defaults (empty mirror lists).
    pub fn from_endpoints_value(value: &Value) -> Self {
        let enabled = value
            .pointer("/audio/ytm_mirrors/enabled")
            .and_then(Value::as_bool)
            .or_else(|| {
                value
                    .pointer("/meta/ytm/mirrors_enabled")
                    .and_then(Value::as_bool)
            })
            .unwrap_or(true);
        let piped = collect_mirror_urls(value, "piped");
        let invidious = collect_mirror_urls(value, "invidious");
        let piped_timeout_ms = value
            .pointer("/meta/piped/timeout_ms")
            .and_then(parse_positive_u64)
            .unwrap_or(DEFAULT_MIRROR_TIMEOUT_MS);
        let invidious_timeout_ms = value
            .pointer("/meta/invidious/timeout_ms")
            .and_then(parse_positive_u64)
            .unwrap_or(DEFAULT_MIRROR_TIMEOUT_MS);
        let budget_ms = value
            .pointer("/audio/ytm_mirrors/budget_ms")
            .and_then(parse_positive_u64)
            .unwrap_or(DEFAULT_MIRROR_BUDGET_MS);
        Self {
            enabled,
            piped,
            invidious,
            piped_timeout_ms,
            invidious_timeout_ms,
            budget_ms,
        }
    }

    /// True when mirror fallback is enabled and at least one mirror is configured.
    pub fn has_mirrors(&self) -> bool {
        self.enabled && (!self.piped.is_empty() || !self.invidious.is_empty())
    }
}

fn collect_mirror_urls(value: &Value, group: &str) -> Vec<String> {
    let mut observed: Vec<String> = Vec::new();
    let Some(group_value) = value.pointer(&format!("/meta/{group}")) else {
        return observed;
    };
    let mut push = |raw: &str| {
        let base = raw.trim().trim_end_matches('/');
        let valid = base.starts_with("https://") || base.starts_with("http://");
        if valid && !observed.iter().any(|existing| existing == base) {
            observed.push(base.to_string());
        }
    };
    if let Some(base_url) = group_value.get("base_url").and_then(Value::as_str) {
        push(base_url);
    }
    if let Some(mirrors) = group_value.get("mirrors").and_then(Value::as_array) {
        for mirror in mirrors {
            if let Some(url) = mirror.as_str() {
                push(url);
            }
        }
    }
    observed
}

/// Result of a successful mirror resolution: the stream plus the metadata parsed for the
/// preview guard / diagnostics.
#[derive(Debug, Clone, PartialEq)]
pub struct MirrorStream {
    pub stream: AudioStreamResult,
    pub title: Option<String>,
    pub duration_ms: Option<u64>,
}

/// Tries Piped mirrors (`{mirror}/streams/{id}`) and then Invidious mirrors
/// (`{mirror}/api/v1/videos/{id}?fields=...`) under a short overall budget.
///
/// The URL passed to `NetworkClient::client_for_url` determines the route (`eu_proxy` for
/// configured mirror hosts). Failures are recorded into the process-wide YTM diagnostics.
pub async fn resolve_via_mirrors(
    video_id: &str,
    config: &MirrorConfig,
    network: &NetworkClient,
    quality: &QualityProfile,
) -> Result<MirrorStream, SourceError> {
    let video_id = video_id.trim();
    if video_id.is_empty() {
        return Err(SourceError::Unsupported("empty YouTube video id".into()));
    }
    if !config.enabled {
        return Err(SourceError::Unsupported(
            "Piped/Invidious mirror fallback is disabled in config".into(),
        ));
    }
    if config.piped.is_empty() && config.invidious.is_empty() {
        return Err(SourceError::Unsupported(
            "no Piped/Invidious mirrors configured".into(),
        ));
    }
    let budget_ms = config.budget_ms.max(1);
    let deadline = Instant::now() + Duration::from_millis(budget_ms);
    let encoded_id =
        percent_encoding::utf8_percent_encode(video_id, percent_encoding::NON_ALPHANUMERIC)
            .to_string();
    let headers = mirror_api_headers();
    let mut errors: Vec<String> = Vec::new();

    for mirror in &config.piped {
        let Some(timeout) = remaining_timeout(deadline, config.piped_timeout_ms) else {
            errors.push("mirror budget exhausted".into());
            break;
        };
        let base = mirror.trim_end_matches('/');
        let url = format!("{base}/streams/{encoded_id}");
        record_mirror_attempt("piped", base);
        match fetch_json(network, &url, timeout, &headers).await {
            Ok(value) => match parse_piped_streams(&value, base, video_id, quality) {
                Ok(mirror_stream) => {
                    record_mirror_win("piped", base);
                    return Ok(mirror_stream);
                }
                Err(err) => {
                    let short = short_error_text(&source_error_text(&err));
                    record_mirror_failure("piped", base, &short);
                    errors.push(format!("{base}: {short}"));
                }
            },
            Err(err) => {
                let short = short_error_text(&err);
                record_mirror_failure("piped", base, &short);
                errors.push(format!("{base}: {short}"));
            }
        }
    }

    for mirror in &config.invidious {
        let Some(timeout) = remaining_timeout(deadline, config.invidious_timeout_ms) else {
            errors.push("mirror budget exhausted".into());
            break;
        };
        let base = mirror.trim_end_matches('/');
        let url =
            format!("{base}/api/v1/videos/{encoded_id}?fields=adaptiveFormats,title,lengthSeconds");
        record_mirror_attempt("invidious", base);
        match fetch_json(network, &url, timeout, &headers).await {
            Ok(value) => match parse_invidious_video(&value, base, video_id, quality) {
                Ok(mirror_stream) => {
                    record_mirror_win("invidious", base);
                    return Ok(mirror_stream);
                }
                Err(err) => {
                    let short = short_error_text(&source_error_text(&err));
                    record_mirror_failure("invidious", base, &short);
                    errors.push(format!("{base}: {short}"));
                }
            },
            Err(err) => {
                let short = short_error_text(&err);
                record_mirror_failure("invidious", base, &short);
                errors.push(format!("{base}: {short}"));
            }
        }
    }

    if errors.is_empty() {
        errors.push("mirror budget exhausted".into());
    }
    Err(SourceError::Unsupported(format!(
        "all Piped/Invidious mirrors failed for {video_id} ({})",
        errors.join("; ")
    )))
}

fn remaining_timeout(deadline: Instant, per_request_ms: u64) -> Option<Duration> {
    let remaining = deadline.checked_duration_since(Instant::now())?;
    if remaining.is_zero() {
        return None;
    }
    let per_request = Duration::from_millis(per_request_ms.max(1));
    Some(per_request.min(remaining))
}

fn mirror_api_headers() -> HashMap<String, String> {
    let mut headers = HashMap::new();
    headers.insert("User-Agent".into(), MIRROR_USER_AGENT.into());
    headers.insert("Accept".into(), "application/json".into());
    headers
}

async fn fetch_json(
    network: &NetworkClient,
    url: &str,
    timeout: Duration,
    headers: &HashMap<String, String>,
) -> Result<Value, String> {
    let (client, decision) = network
        .client_for_url(url)
        .map_err(|err| format!("{}: {err}", redacted_url(url)))?;
    let now = now_ms();
    if !network.breaker().allow(&decision.host, now) {
        return Err(format!(
            "{}: circuit breaker open for {}",
            redacted_url(url),
            decision.host
        ));
    }
    let mut request = client.get(url).timeout(timeout);
    for (name, value) in headers {
        request = request.header(name.as_str(), value.as_str());
    }
    let response = match tokio::time::timeout(timeout, request.send()).await {
        Ok(Ok(response)) => response,
        Ok(Err(err)) => {
            network.breaker().record_failure(&decision.host, now);
            if err.is_timeout() {
                return Err(format!(
                    "{}: timeout after {}ms",
                    redacted_url(url),
                    timeout.as_millis()
                ));
            }
            return Err(format!("{}: {}", redacted_url(url), err.without_url()));
        }
        Err(_) => {
            network.breaker().record_failure(&decision.host, now);
            return Err(format!(
                "{}: timeout after {}ms",
                redacted_url(url),
                timeout.as_millis()
            ));
        }
    };
    let status = response.status();
    if status.is_server_error() || status.as_u16() == 429 {
        network.breaker().record_failure(&decision.host, now);
    } else {
        network.breaker().record_success(&decision.host);
    }
    if !status.is_success() {
        return Err(format!("{}: HTTP {}", redacted_url(url), status.as_u16()));
    }
    match tokio::time::timeout(timeout, response.json::<Value>()).await {
        Ok(Ok(value)) => Ok(value),
        Ok(Err(err)) => Err(format!(
            "{}: invalid JSON: {}",
            redacted_url(url),
            err.without_url()
        )),
        Err(_) => Err(format!(
            "{}: body timeout after {}ms",
            redacted_url(url),
            timeout.as_millis()
        )),
    }
}

/// Parses a Piped `/streams/{id}` response and selects the best audio stream.
pub fn parse_piped_streams(
    value: &Value,
    mirror_base: &str,
    video_id: &str,
    quality: &QualityProfile,
) -> Result<MirrorStream, SourceError> {
    if let Some(error) = value
        .get("error")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|text| !text.is_empty())
    {
        return Err(SourceError::Unsupported(format!(
            "Piped response error: {}",
            short_error_text(error)
        )));
    }
    let title = value
        .get("title")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .map(ToOwned::to_owned);
    let total_duration_ms =
        parse_nonzero_u64(value.get("duration")).map(|seconds| seconds.saturating_mul(1000));
    let Some(entries) = value.get("audioStreams").and_then(Value::as_array) else {
        return Err(SourceError::Unsupported(format!(
            "Piped response for {video_id} has no audioStreams"
        )));
    };
    let mut candidates: Vec<MirrorCandidate> = Vec::new();
    let mut skipped_previews = 0usize;
    for entry in entries {
        let mime = entry
            .get("mimeType")
            .or_else(|| entry.get("mime_type"))
            .or_else(|| entry.get("format"))
            .and_then(Value::as_str)
            .unwrap_or("");
        let Some((codec, container)) = parse_codec(mime, None) else {
            continue;
        };
        let Some(raw_url) = entry.get("url").and_then(Value::as_str) else {
            continue;
        };
        let Some(url) = resolve_piped_url(raw_url, mirror_base) else {
            continue;
        };
        let entry_duration_ms = parse_entry_duration_ms(entry);
        if let (Some(expected), Some(approx)) = (total_duration_ms, entry_duration_ms) {
            if is_preview_length(expected, approx) {
                skipped_previews += 1;
                continue;
            }
        }
        let bitrate_kbps = bitrate_kbps(
            entry
                .get("bitrate")
                .or_else(|| entry.get("averageBitrate"))
                .or_else(|| entry.get("bitrate_kbps")),
        );
        let sample_rate_hz = parse_nonzero_u64(
            entry
                .get("sampleRate")
                .or_else(|| entry.get("sampleRateHz"))
                .or_else(|| entry.get("audioSampleRate")),
        )
        .map(|value| value.min(u32::MAX as u64) as u32)
        .unwrap_or(48_000);
        let expires_at_ms = expires_at_from_url(&url);
        let itag = extract_itag(entry);
        let mut headers = HashMap::new();
        headers.insert("User-Agent".into(), MIRROR_USER_AGENT.to_string());
        candidates.push(MirrorCandidate {
            stream: AudioStreamResult {
                url_or_path: url,
                codec,
                container: container.to_string(),
                bitrate_kbps,
                sample_rate_hz,
                bit_depth: None,
                replay_gain_db: None,
                source_id: "youtube".into(),
                is_lossless: codec.is_lossless(),
                sponsorblock_skip_ranges: Vec::<TimeRange>::new(),
                headers,
                expires_at_ms,
            },
            itag,
            duration_ms: entry_duration_ms.or(total_duration_ms),
        });
    }
    let (stream, duration_ms) =
        select_best_candidate(candidates, quality, skipped_previews, "Piped", video_id)?;
    Ok(MirrorStream {
        stream,
        title,
        duration_ms,
    })
}

/// Parses an Invidious `/api/v1/videos/{id}?fields=adaptiveFormats,title,lengthSeconds` response
/// and selects the best audio-only format. Formats without an absolute `url` (or with a relative
/// one) are played through the mirror's `latest_version?...&local=true` proxy endpoint.
pub fn parse_invidious_video(
    value: &Value,
    mirror_base: &str,
    video_id: &str,
    quality: &QualityProfile,
) -> Result<MirrorStream, SourceError> {
    if let Some(error) = value
        .get("error")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|text| !text.is_empty())
    {
        return Err(SourceError::Unsupported(format!(
            "Invidious response error: {}",
            short_error_text(error)
        )));
    }
    let title = value
        .get("title")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .map(ToOwned::to_owned);
    let length_ms =
        parse_nonzero_u64(value.get("lengthSeconds")).map(|seconds| seconds.saturating_mul(1000));
    let Some(formats) = value.get("adaptiveFormats").and_then(Value::as_array) else {
        return Err(SourceError::Unsupported(format!(
            "Invidious response for {video_id} has no adaptiveFormats"
        )));
    };
    let mut candidates: Vec<MirrorCandidate> = Vec::new();
    let mut skipped_previews = 0usize;
    for format in formats {
        let itag = extract_itag(format);
        let mime = format
            .get("mimeType")
            .or_else(|| format.get("type"))
            .and_then(Value::as_str)
            .unwrap_or("");
        let lower = mime.to_ascii_lowercase();
        if lower.starts_with("video/") {
            continue;
        }
        let audio_mime = lower.starts_with("audio/");
        let audio_itag = itag.is_some_and(is_invidious_audio_itag);
        if !audio_mime && !audio_itag {
            continue;
        }
        let Some((codec, container)) = parse_codec(mime, itag) else {
            continue;
        };
        let url = match format
            .get("url")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|text| !text.is_empty())
        {
            Some(raw) if raw.starts_with("https://") || raw.starts_with("http://") => {
                raw.to_string()
            }
            _ => {
                let Some(itag) = itag else {
                    continue;
                };
                invidious_local_url(mirror_base, video_id, itag)
            }
        };
        let approx_ms = parse_entry_duration_ms(format);
        if let (Some(expected), Some(approx)) = (length_ms, approx_ms) {
            if is_preview_length(expected, approx) {
                skipped_previews += 1;
                continue;
            }
        }
        let bitrate_kbps = bitrate_kbps(
            format
                .get("bitrate")
                .or_else(|| format.get("averageBitrate"))
                .or_else(|| format.get("bitrate_kbps")),
        );
        let sample_rate_hz = parse_nonzero_u64(
            format
                .get("sampleRate")
                .or_else(|| format.get("audioSampleRate")),
        )
        .map(|value| value.min(u32::MAX as u64) as u32)
        .unwrap_or(48_000);
        let expires_at_ms = expires_at_from_url(&url);
        let mut headers = HashMap::new();
        headers.insert("User-Agent".into(), MIRROR_USER_AGENT.to_string());
        candidates.push(MirrorCandidate {
            stream: AudioStreamResult {
                url_or_path: url,
                codec,
                container: container.to_string(),
                bitrate_kbps,
                sample_rate_hz,
                bit_depth: None,
                replay_gain_db: None,
                source_id: "youtube".into(),
                is_lossless: codec.is_lossless(),
                sponsorblock_skip_ranges: Vec::<TimeRange>::new(),
                headers,
                expires_at_ms,
            },
            itag,
            duration_ms: approx_ms.or(length_ms),
        });
    }
    let (stream, duration_ms) =
        select_best_candidate(candidates, quality, skipped_previews, "Invidious", video_id)?;
    Ok(MirrorStream {
        stream,
        title,
        duration_ms,
    })
}

#[derive(Debug, Clone)]
struct MirrorCandidate {
    stream: AudioStreamResult,
    itag: Option<u32>,
    duration_ms: Option<u64>,
}

fn select_best_candidate(
    mut candidates: Vec<MirrorCandidate>,
    quality: &QualityProfile,
    skipped_previews: usize,
    source_label: &str,
    video_id: &str,
) -> Result<(AudioStreamResult, Option<u64>), SourceError> {
    if candidates.is_empty() {
        if skipped_previews > 0 {
            return Err(SourceError::Unsupported(format!(
                "only preview-length formats returned by {source_label} mirror ({skipped_previews} skipped); full track unavailable"
            )));
        }
        return Err(SourceError::Unsupported(format!(
            "{source_label} mirror returned no audio-only formats for {video_id}"
        )));
    }
    if let Some(cap) = quality.max_bitrate_kbps {
        let capped: Vec<MirrorCandidate> = candidates
            .iter()
            .filter(|candidate| candidate.stream.bitrate_kbps <= cap)
            .cloned()
            .collect();
        if !capped.is_empty() {
            candidates = capped;
        }
    }
    candidates.sort_by_key(|candidate| {
        // Invidious/Piped audio formats: prefer the canonical 251 (Opus 160k) / 140 (AAC 128k)
        // pairs, then Opus over AAC, then the highest bitrate.
        let preferred_pair = matches!(candidate.itag, Some(251 | 140));
        let lossless_rank = u8::from(candidate.stream.is_lossless);
        let codec_rank = match candidate.stream.codec {
            AudioCodec::Flac | AudioCodec::Alac | AudioCodec::Wav => 3,
            AudioCodec::Opus => 2,
            AudioCodec::Aac => 1,
            _ => 0,
        };
        (
            preferred_pair,
            lossless_rank,
            codec_rank,
            candidate.stream.bitrate_kbps,
        )
    });
    let best = candidates.pop().expect("non-empty candidates");
    Ok((best.stream, best.duration_ms))
}

fn parse_codec(mime: &str, itag: Option<u32>) -> Option<(AudioCodec, &'static str)> {
    let lower = mime.to_ascii_lowercase();
    if !lower.is_empty() {
        let codec = if lower.contains("opus") {
            AudioCodec::Opus
        } else if lower.contains("mp4") || lower.contains("aac") || lower.contains("m4a") {
            AudioCodec::Aac
        } else if lower.contains("flac") {
            AudioCodec::Flac
        } else if lower.contains("mpeg") || lower.contains("mp3") {
            AudioCodec::Mp3
        } else if lower.contains("vorbis") || lower.contains("ogg") {
            AudioCodec::Ogg
        } else {
            return None;
        };
        let container = if lower.contains("webm") {
            "webm"
        } else if lower.contains("mp4") || lower.contains("m4a") {
            "mp4"
        } else if lower.contains("ogg") {
            "ogg"
        } else if lower.contains("mpeg") || lower.contains("mp3") {
            "mp3"
        } else {
            "audio"
        };
        return Some((codec, container));
    }
    match itag? {
        139..=141 => Some((AudioCodec::Aac, "mp4")),
        249..=251 => Some((AudioCodec::Opus, "webm")),
        171 | 172 => Some((AudioCodec::Ogg, "ogg")),
        _ => None,
    }
}

fn is_invidious_audio_itag(itag: u32) -> bool {
    matches!(
        itag,
        139 | 140 | 141 | 171 | 172 | 249 | 250 | 251 | 256 | 258 | 325 | 326 | 327 | 328
    )
}

fn extract_itag(value: &Value) -> Option<u32> {
    parse_nonzero_u64(value.get("itag")).map(|itag| itag.min(u32::MAX as u64) as u32)
}

fn resolve_piped_url(raw_url: &str, mirror_base: &str) -> Option<String> {
    let raw = raw_url.trim();
    if raw.starts_with("https://") || raw.starts_with("http://") {
        return Some(raw.to_string());
    }
    if raw.starts_with('/') {
        return Some(format!("{}{}", mirror_base.trim_end_matches('/'), raw));
    }
    None
}

fn invidious_local_url(mirror_base: &str, video_id: &str, itag: u32) -> String {
    format!(
        "{}/latest_version?id={}&itag={}&local=true",
        mirror_base.trim_end_matches('/'),
        video_id,
        itag
    )
}

fn expires_at_from_url(url: &str) -> Option<i64> {
    let parsed = url::Url::parse(url).ok()?;
    parsed
        .query_pairs()
        .find(|(key, _)| key == "expire")
        .and_then(|(_, value)| value.parse::<i64>().ok())
        .map(|seconds| seconds.saturating_mul(1000))
}

fn parse_entry_duration_ms(value: &Value) -> Option<u64> {
    for key in ["approxDurationMs", "durationMs"] {
        if let Some(ms) = parse_nonzero_u64(value.get(key)) {
            return Some(ms);
        }
    }
    parse_nonzero_u64(value.get("duration")).map(|seconds| seconds.saturating_mul(1000))
}

fn is_preview_length(expected_ms: u64, approx_ms: u64) -> bool {
    if expected_ms < 90_000 || approx_ms == 0 {
        return false;
    }
    let cutoff = 90_000.min(expected_ms.saturating_mul(9) / 10);
    approx_ms <= cutoff
}

fn bitrate_kbps(value: Option<&Value>) -> u32 {
    let raw = parse_nonzero_u64(value).unwrap_or(0);
    let kbps = if raw > 10_000 { raw / 1000 } else { raw };
    kbps.min(u32::MAX as u64) as u32
}

fn parse_nonzero_u64(value: Option<&Value>) -> Option<u64> {
    let value = value?;
    let parsed = value
        .as_u64()
        .or_else(|| {
            value
                .as_f64()
                .filter(|number| *number >= 0.0)
                .map(|number| number as u64)
        })
        .or_else(|| {
            value.as_str().and_then(|text| {
                let text = text.trim();
                text.parse::<u64>().ok().or_else(|| {
                    text.parse::<f64>()
                        .ok()
                        .filter(|n| *n >= 0.0)
                        .map(|n| n as u64)
                })
            })
        })?;
    (parsed > 0).then_some(parsed)
}

fn parse_positive_u64(value: &Value) -> Option<u64> {
    parse_nonzero_u64(Some(value))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const PIPED_FIXTURE: &str = include_str!("../tests/fixtures/ytm_piped_streams.json");
    const INVIDIOUS_FIXTURE: &str = include_str!("../tests/fixtures/ytm_invidious_video.json");

    #[test]
    fn piped_fixture_picks_highest_bitrate_audio_stream() {
        let value: Value = serde_json::from_str(PIPED_FIXTURE).unwrap();
        let mirror = parse_piped_streams(
            &value,
            "https://piped.example/",
            "K0HSD_i2DvA",
            &QualityProfile::default(),
        )
        .unwrap();
        assert_eq!(mirror.title.as_deref(), Some("Around The World"));
        assert_eq!(mirror.duration_ms, Some(429_000));
        assert_eq!(mirror.stream.codec, AudioCodec::Opus);
        assert_eq!(mirror.stream.container, "webm");
        assert_eq!(mirror.stream.bitrate_kbps, 160);
        assert_eq!(mirror.stream.source_id, "youtube");
        assert!(!mirror.stream.is_lossless);
        assert!(mirror.stream.url_or_path.starts_with("https://"));
        assert_eq!(mirror.stream.expires_at_ms, Some(2_000_000_000_000));
        assert!(mirror.stream.headers.contains_key("User-Agent"));
    }

    #[test]
    fn piped_bitrate_cap_and_relative_url_are_handled() {
        let value = json!({
            "title": "Veridis Quo",
            "duration": 345,
            "audioStreams": [
                {"url": "/mediastream/opus", "mimeType": "audio/webm; codecs=\"opus\"", "bitrate": 160000},
                {"url": "/mediastream/aac", "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"", "bitrate": 128000}
            ]
        });
        let quality = QualityProfile {
            prefer_lossless: false,
            max_bitrate_kbps: Some(130),
            allow_video_fallback: true,
        };
        let mirror = parse_piped_streams(&value, "https://piped.example", "abc", &quality).unwrap();
        assert_eq!(mirror.stream.codec, AudioCodec::Aac);
        assert_eq!(mirror.stream.bitrate_kbps, 128);
        assert_eq!(
            mirror.stream.url_or_path,
            "https://piped.example/mediastream/aac"
        );
    }

    #[test]
    fn piped_preview_duration_is_rejected() {
        let value = json!({
            "title": "Long track",
            "duration": 240,
            "audioStreams": [
                {"url": "https://rr1.example.invalid/videoplayback?expire=1", "mimeType": "audio/webm; codecs=\"opus\"", "bitrate": 160000, "duration": 30}
            ]
        });
        let err = parse_piped_streams(
            &value,
            "https://piped.example",
            "abc",
            &QualityProfile::default(),
        )
        .unwrap_err();
        assert!(err.to_string().contains("preview-length"), "{err}");
    }

    #[test]
    fn piped_error_payload_is_reported() {
        let value = json!({"error": "Video unavailable"});
        let err = parse_piped_streams(
            &value,
            "https://piped.example",
            "abc",
            &QualityProfile::default(),
        )
        .unwrap_err();
        assert!(err.to_string().contains("Video unavailable"), "{err}");
    }

    #[test]
    fn invidious_fixture_prefers_251_and_builds_local_url_when_missing() {
        let value: Value = serde_json::from_str(INVIDIOUS_FIXTURE).unwrap();
        let mirror = parse_invidious_video(
            &value,
            "https://inv.example/",
            "K0HSD_i2DvA",
            &QualityProfile::default(),
        )
        .unwrap();
        assert_eq!(mirror.title.as_deref(), Some("Around The World"));
        assert_eq!(mirror.duration_ms, Some(429_000));
        assert_eq!(mirror.stream.codec, AudioCodec::Opus);
        assert_eq!(mirror.stream.container, "webm");
        assert_eq!(mirror.stream.bitrate_kbps, 160);
        assert_eq!(
            mirror.stream.url_or_path,
            "https://inv.example/latest_version?id=K0HSD_i2DvA&itag=251&local=true"
        );
        assert_eq!(mirror.stream.expires_at_ms, None);
    }

    #[test]
    fn invidious_absolute_url_is_kept_and_140_preferred_over_other_audio() {
        let value = json!({
            "title": "Veridis Quo",
            "lengthSeconds": "345",
            "adaptiveFormats": [
                {
                    "itag": "999",
                    "url": "https://rr1.example.invalid/videoplayback?expire=2000000000&itag=999",
                    "type": "audio/webm; codecs=\"opus\"",
                    "bitrate": "320000",
                    "approxDurationMs": "345000"
                },
                {
                    "itag": 140,
                    "url": "https://rr1.example.invalid/videoplayback?expire=2000000000&itag=140",
                    "type": "audio/mp4; codecs=\"mp4a.40.2\"",
                    "bitrate": "128000",
                    "approxDurationMs": "345000"
                }
            ]
        });
        let mirror = parse_invidious_video(
            &value,
            "https://inv.example",
            "abc",
            &QualityProfile::default(),
        )
        .unwrap();
        assert_eq!(mirror.stream.codec, AudioCodec::Aac);
        assert_eq!(mirror.stream.bitrate_kbps, 128);
        assert!(mirror
            .stream
            .url_or_path
            .starts_with("https://rr1.example.invalid/videoplayback"));
        assert_eq!(mirror.stream.expires_at_ms, Some(2_000_000_000_000));
        assert_eq!(mirror.duration_ms, Some(345_000));
    }

    #[test]
    fn invidious_relative_url_uses_local_proxy() {
        let value = json!({
            "title": "Relative",
            "lengthSeconds": 120,
            "adaptiveFormats": [
                {
                    "itag": 251,
                    "url": "/videoplayback?id=abc",
                    "type": "audio/webm; codecs=\"opus\"",
                    "bitrate": "160000"
                }
            ]
        });
        let mirror = parse_invidious_video(
            &value,
            "https://inv.example",
            "abc",
            &QualityProfile::default(),
        )
        .unwrap();
        assert_eq!(
            mirror.stream.url_or_path,
            "https://inv.example/latest_version?id=abc&itag=251&local=true"
        );
    }

    #[test]
    fn invidious_preview_format_is_skipped() {
        let value = json!({
            "title": "Long track",
            "lengthSeconds": 200,
            "adaptiveFormats": [
                {
                    "itag": 140,
                    "url": "https://rr1.example.invalid/videoplayback?expire=1",
                    "type": "audio/mp4; codecs=\"mp4a.40.2\"",
                    "bitrate": "128000",
                    "approxDurationMs": "30000"
                }
            ]
        });
        let err = parse_invidious_video(
            &value,
            "https://inv.example",
            "abc",
            &QualityProfile::default(),
        )
        .unwrap_err();
        assert!(err.to_string().contains("preview-length"), "{err}");
    }

    #[test]
    fn invidious_without_audio_formats_is_an_error() {
        let value = json!({
            "title": "Video only",
            "lengthSeconds": 100,
            "adaptiveFormats": [
                {"itag": 137, "url": "https://rr1.example.invalid/videoplayback?expire=1", "type": "video/mp4", "bitrate": "4000000"}
            ]
        });
        let err = parse_invidious_video(
            &value,
            "https://inv.example",
            "abc",
            &QualityProfile::default(),
        )
        .unwrap_err();
        assert!(err.to_string().contains("no audio-only formats"), "{err}");
    }

    #[test]
    fn mirror_config_reads_lists_timeouts_and_flag() {
        let value = json!({
            "meta": {
                "piped": {
                    "mirrors": ["https://piped.example/", "not-a-url", "https://piped2.example"],
                    "route": "eu_proxy",
                    "timeout_ms": 2500
                },
                "invidious": {
                    "mirrors": ["https://inv.example"],
                    "route": "eu_proxy",
                    "timeout_ms": 3500
                }
            },
            "audio": {"ytm_mirrors": {"enabled": false, "budget_ms": 9000}}
        });
        let config = MirrorConfig::from_endpoints_value(&value);
        assert!(!config.enabled);
        assert!(!config.has_mirrors());
        assert_eq!(
            config.piped,
            vec![
                "https://piped.example".to_string(),
                "https://piped2.example".to_string()
            ]
        );
        assert_eq!(config.invidious, vec!["https://inv.example".to_string()]);
        assert_eq!(config.piped_timeout_ms, 2500);
        assert_eq!(config.invidious_timeout_ms, 3500);
        assert_eq!(config.budget_ms, 9000);
    }
}
