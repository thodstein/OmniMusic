//! Authenticated HTTP helper built on top of `network::NetworkClient`.
//!
//! Routes every request through the split-routing / SOCKS5 policy, accounts for the shared
//! circuit breaker and never places URL queries (tokens, TOTP codes) into error messages.

use network::{redacted_url, NetworkClient};
use reqwest::Method;
use serde_json::Value;

use crate::util::{now_ms, truncate_chars};

const MAX_ERROR_BODY_CHARS: usize = 200;

pub(crate) struct HttpResponse {
    pub status: u16,
    pub body: Vec<u8>,
}

impl HttpResponse {
    pub fn is_success(&self) -> bool {
        (200..300).contains(&self.status)
    }

    pub fn text(&self) -> String {
        String::from_utf8_lossy(&self.body).into_owned()
    }

    pub fn json(&self) -> Result<Value, String> {
        serde_json::from_slice(&self.body).map_err(|err| format!("invalid JSON response: {err}"))
    }

    /// Short single-line body excerpt for diagnostics (never includes cookies or tokens).
    pub fn snippet(&self) -> String {
        truncate_chars(&self.text(), MAX_ERROR_BODY_CHARS)
    }
}

/// Sends an HTTP request through the configured network route.
///
/// HTTP error statuses are returned to the caller (`Ok(HttpResponse)`) so each adapter can
/// handle 404/401 specifically; transport failures and open circuit breakers are `Err`.
pub(crate) async fn request(
    network: &NetworkClient,
    method: Method,
    url: &str,
    headers: &[(String, String)],
    body: Option<Vec<u8>>,
) -> Result<HttpResponse, String> {
    let safe_url = redacted_url(url);
    let (client, decision) = network
        .client_for_url(url)
        .map_err(|err| format!("network route unavailable for {safe_url}: {err}"))?;
    let host = decision.host;
    if !network.breaker().allow(&host, now_ms()) {
        return Err(format!("circuit breaker is open for {host}"));
    }

    let mut builder = client.request(method, url);
    for (name, value) in headers {
        builder = builder.header(name.as_str(), value.as_str());
    }
    if let Some(bytes) = body {
        builder = builder.body(bytes);
    }

    let response = match builder.send().await {
        Ok(response) => response,
        Err(err) => {
            network.breaker().record_failure(&host, now_ms());
            return Err(format!(
                "request to {safe_url} failed: {}",
                err.without_url()
            ));
        }
    };

    let status = response.status();
    if status.is_server_error() || status.as_u16() == 429 {
        network.breaker().record_failure(&host, now_ms());
    } else {
        network.breaker().record_success(&host);
    }

    let bytes = response.bytes().await.map_err(|err| {
        format!(
            "failed reading response from {safe_url}: {}",
            err.without_url()
        )
    })?;
    Ok(HttpResponse {
        status: status.as_u16(),
        body: bytes.to_vec(),
    })
}

/// Shorthand for a `(String, String)` header pair.
pub(crate) fn header(name: &str, value: impl Into<String>) -> (String, String) {
    (name.to_string(), value.into())
}
