//! DIAL (Discovery and Launch) protocol support for multiscreen devices.
//!
//! DIAL devices advertise the `urn:dial-multiscreen-org:service:dial:1` search target over SSDP.
//! Their REST service lives at the device origin under `/apps`: `GET /apps` returns the list of
//! launchable applications as `<app id="YouTube">` XML elements, and `POST /apps/<app>` with an
//! optional `text/plain` payload launches an application.

use std::collections::HashSet;
use std::time::Duration;

use roxmltree::Document;
use serde::{Deserialize, Serialize};
use url::Url;

use crate::error::CastError;

/// Timeout applied to DIAL HTTP requests.
pub const DIAL_TIMEOUT: Duration = Duration::from_secs(10);
/// Maximum accepted DIAL application name length.
pub const DIAL_APP_NAME_MAX_LEN: usize = 64;
/// Maximum accepted DIAL HTTP response body size (64 KiB); larger bodies are rejected.
pub const DIAL_MAX_BODY_BYTES: usize = 64 * 1024;

/// A DIAL application advertised by a device's `/apps` endpoint.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DialApp {
    /// Application identifier from the `<app id="...">` attribute.
    pub name: String,
    /// Launch URL resolved from an optional `<app href="...">` attribute against the apps URL.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
}

/// Returns whether `name` is a safe DIAL application identifier (`1..=64` ASCII letters, digits,
/// `-`, `_` or `.`). Slashes, whitespace and control characters are rejected.
pub fn is_valid_dial_app_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= DIAL_APP_NAME_MAX_LEN
        && name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.'))
}

fn validate_dial_app_name(name: &str) -> Result<&str, CastError> {
    let trimmed = name.trim();
    if !is_valid_dial_app_name(trimmed) {
        return Err(CastError::InvalidName(format!(
            "expected 1..={DIAL_APP_NAME_MAX_LEN} ASCII letters, digits, '-', '_' or '.', got {name:?}"
        )));
    }
    Ok(trimmed)
}

/// Resolves the DIAL REST root (`http(s)://host[:port]/`) from a SSDP `LOCATION` URL
/// (typically `http://host:port/ssdp/device-desc.xml`).
fn dial_origin(location_url: &str) -> Result<Url, CastError> {
    let parsed =
        Url::parse(location_url).map_err(|e| CastError::Url(format!("{location_url}: {e}")))?;
    if parsed.scheme() != "http" && parsed.scheme() != "https" {
        return Err(CastError::Url(format!(
            "unsupported DIAL location scheme: {location_url}"
        )));
    }
    if parsed.host_str().is_none() {
        return Err(CastError::Url(format!(
            "DIAL location has no host: {location_url}"
        )));
    }
    let mut origin = parsed;
    origin.set_path("/");
    origin.set_query(None);
    origin.set_fragment(None);
    Ok(origin)
}

/// Absolute URL of the device's DIAL application list endpoint (`<origin>/apps`).
pub fn dial_apps_url(location_url: &str) -> Result<Url, CastError> {
    let mut url = dial_origin(location_url)?;
    url.set_path("/apps");
    Ok(url)
}

/// Absolute URL used to launch `app_name` on the device (`<origin>/apps/<app>`).
pub fn dial_app_url(location_url: &str, app_name: &str) -> Result<Url, CastError> {
    let name = validate_dial_app_name(app_name)?;
    let mut url = dial_origin(location_url)?;
    let mut segments = url
        .path_segments_mut()
        .map_err(|_| CastError::Url(format!("cannot build DIAL path for {location_url}")))?;
    segments.clear().push("apps").push(name);
    drop(segments);
    Ok(url)
}

/// Parses a DIAL `/apps` XML document into applications, preserving document order and
/// deduplicating by id. Relative `href` attributes are resolved against `apps_url`.
pub fn parse_dial_apps(xml: &str, apps_url: &str) -> Result<Vec<DialApp>, CastError> {
    let mut base = Url::parse(apps_url).map_err(|e| CastError::Url(format!("{apps_url}: {e}")))?;
    if !base.path().ends_with('/') {
        let directory = format!("{}/", base.path());
        base.set_path(&directory);
    }
    let document = Document::parse(xml).map_err(|e| CastError::Xml(e.to_string()))?;
    let mut apps = Vec::new();
    let mut seen = HashSet::new();
    for node in document
        .descendants()
        .filter(|node| node.is_element() && node.tag_name().name().eq_ignore_ascii_case("app"))
    {
        let Some(name) = node
            .attribute("id")
            .map(str::trim)
            .filter(|id| !id.is_empty())
        else {
            continue;
        };
        if !seen.insert(name.to_string()) {
            continue;
        }
        let url = match node
            .attribute("href")
            .map(str::trim)
            .filter(|href| !href.is_empty())
        {
            Some(href) => Some(
                base.join(href)
                    .map_err(|e| CastError::Url(format!("{href}: {e}")))?
                    .to_string(),
            ),
            None => None,
        };
        apps.push(DialApp {
            name: name.to_string(),
            url,
        });
    }
    Ok(apps)
}

/// Reads a DIAL HTTP response body, rejecting payloads larger than [`DIAL_MAX_BODY_BYTES`].
/// The limit is enforced both on the advertised `Content-Length` and while streaming chunks, so
/// a malicious or broken device cannot exhaust memory with an unbounded `/apps` document.
async fn read_dial_body(mut response: reqwest::Response, url: &Url) -> Result<String, CastError> {
    let too_large = || {
        CastError::Http(format!(
            "DIAL response from {url} exceeds {DIAL_MAX_BODY_BYTES} bytes"
        ))
    };
    if let Some(length) = response.content_length() {
        if length > DIAL_MAX_BODY_BYTES as u64 {
            return Err(too_large());
        }
    }
    let mut body: Vec<u8> = Vec::new();
    while let Some(chunk) = response
        .chunk()
        .await
        .map_err(|e| CastError::Http(format!("reading body from {url}: {e}")))?
    {
        if body.len() + chunk.len() > DIAL_MAX_BODY_BYTES {
            return Err(too_large());
        }
        body.extend_from_slice(&chunk);
    }
    Ok(String::from_utf8_lossy(&body).into_owned())
}

/// Fetches and parses the DIAL application list from `location_url` (`GET <origin>/apps`).
pub async fn fetch_dial_apps(
    client: &reqwest::Client,
    location_url: &str,
) -> Result<Vec<DialApp>, CastError> {
    let apps_url = dial_apps_url(location_url)?;
    let response = client
        .get(apps_url.clone())
        .timeout(DIAL_TIMEOUT)
        .send()
        .await
        .map_err(|e| CastError::Http(format!("GET {apps_url}: {e}")))?;
    let status = response.status();
    if !status.is_success() {
        return Err(CastError::HttpStatus {
            status: status.as_u16(),
            target: apps_url.to_string(),
        });
    }
    let body = read_dial_body(response, &apps_url).await?;
    parse_dial_apps(&body, apps_url.as_str())
}

/// Launches `app_name` on a DIAL device (`POST <origin>/apps/<app>`).
///
/// The request carries `Content-Type: text/plain; charset=utf-8` and `payload` (if any) as the
/// body. Any 2xx response (DIAL spec uses `201 Created`) is accepted; non-success statuses are
/// mapped to [`CastError::HttpStatus`] (for example `404` for a missing application).
pub async fn dial_launch(
    client: &reqwest::Client,
    location_url: &str,
    app_name: &str,
    payload: Option<&str>,
) -> Result<(), CastError> {
    let url = dial_app_url(location_url, app_name)?;
    let response = client
        .post(url.clone())
        .timeout(DIAL_TIMEOUT)
        .header(reqwest::header::CONTENT_TYPE, "text/plain; charset=utf-8")
        .body(payload.unwrap_or_default().to_string())
        .send()
        .await
        .map_err(|e| CastError::Http(format!("POST {url}: {e}")))?;
    let status = response.status();
    if !status.is_success() {
        return Err(CastError::HttpStatus {
            status: status.as_u16(),
            target: url.to_string(),
        });
    }
    Ok(())
}
