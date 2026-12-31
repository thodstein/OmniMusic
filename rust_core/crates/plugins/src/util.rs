//! Small shared helpers: bounded reads, URL policy and truncation.

use std::io::Read;
use std::path::Path;

use sha2::{Digest, Sha256};
use url::Url;

use crate::error::PluginError;

/// Returns a prefix of `value` that is at most `max_bytes` UTF-8 bytes long.
pub(crate) fn truncate_utf8(value: &str, max_bytes: usize) -> String {
    if value.len() <= max_bytes {
        return value.to_string();
    }
    let mut end = max_bytes;
    while end > 0 && !value.is_char_boundary(end) {
        end -= 1;
    }
    value[..end].to_string()
}

/// True for `localhost` and loopback IP literals (IPv4/IPv6).
pub(crate) fn is_loopback_host(host: &str) -> bool {
    let host = host
        .trim_start_matches('[')
        .trim_end_matches(']')
        .trim_end_matches('.');
    if host.eq_ignore_ascii_case("localhost") {
        return true;
    }
    host.parse::<std::net::IpAddr>()
        .map(|ip| ip.is_loopback())
        .unwrap_or(false)
}

/// Outbound URL policy shared by plugin fetches and repository downloads: `https` only, with a
/// loopback `http` exception so local mock servers and LAN sidecars stay reachable. URLs with
/// embedded credentials are rejected.
pub(crate) fn validate_outbound_url(url: &Url) -> Result<(), String> {
    if !url.username().is_empty() || url.password().is_some() {
        return Err("credentials in URLs are not allowed".into());
    }
    match url.scheme() {
        "https" => {}
        "http" => {
            let loopback = url.host_str().map(is_loopback_host).unwrap_or(false);
            if !loopback {
                return Err(
                    "only https URLs are allowed (http is limited to loopback hosts)".into(),
                );
            }
        }
        other => return Err(format!("scheme {other} is not allowed")),
    }
    if url.host_str().is_none() {
        return Err("URL has no host".into());
    }
    Ok(())
}

/// Normalized lowercase host of an absolute URL, without IPv6 brackets.
pub(crate) fn host_from_url(url: &Url) -> Option<String> {
    url.host_str().map(|host| {
        host.trim_start_matches('[')
            .trim_end_matches(']')
            .trim_end_matches('.')
            .to_ascii_lowercase()
    })
}

/// Lowercase hex SHA-256 of `bytes`.
pub(crate) fn sha256_hex(bytes: &[u8]) -> String {
    let digest = Sha256::digest(bytes);
    hex::encode(digest)
}

/// Reads at most `max_bytes` from a file, failing when the file is larger.
pub(crate) fn read_file_bounded(path: &Path, max_bytes: usize) -> Result<Vec<u8>, PluginError> {
    let metadata = std::fs::metadata(path)
        .map_err(|error| PluginError::Io(format!("cannot stat {}: {error}", path.display())))?;
    if !metadata.is_file() {
        return Err(PluginError::Io(format!(
            "{} is not a regular file",
            path.display()
        )));
    }
    if metadata.len() > max_bytes as u64 {
        return Err(PluginError::Io(format!(
            "{} exceeds the {max_bytes} byte limit",
            path.display()
        )));
    }
    let file = std::fs::File::open(path)
        .map_err(|error| PluginError::Io(format!("cannot open {}: {error}", path.display())))?;
    let mut buffer = Vec::new();
    file.take(max_bytes as u64 + 1)
        .read_to_end(&mut buffer)
        .map_err(|error| PluginError::Io(format!("cannot read {}: {error}", path.display())))?;
    if buffer.len() > max_bytes {
        return Err(PluginError::Io(format!(
            "{} exceeds the {max_bytes} byte limit",
            path.display()
        )));
    }
    Ok(buffer)
}

/// Current epoch time in milliseconds.
pub(crate) fn now_ms() -> i64 {
    use std::time::{SystemTime, UNIX_EPOCH};
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as i64)
        .unwrap_or(0)
}
