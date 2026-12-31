//! Error type shared by discovery, description parsing, SOAP control and the media server.

use thiserror::Error;

/// Errors produced by the cast/DLNA layer.
#[derive(Debug, Error)]
pub enum CastError {
    /// An SSDP response could not be parsed (missing status line, headers or required fields).
    #[error("invalid SSDP response: {0}")]
    Ssdp(String),
    /// An XML document (device description or SOAP body) could not be parsed.
    #[error("invalid XML: {0}")]
    Xml(String),
    /// A URL was malformed or could not be resolved against the device base URL.
    #[error("invalid URL: {0}")]
    Url(String),
    /// Transport-level HTTP failure (connection refused, timeout, malformed response).
    #[error("HTTP transport error: {0}")]
    Http(String),
    /// The device answered with a non-success HTTP status where a success was required.
    #[error("unexpected HTTP status {status} for {target}")]
    HttpStatus { status: u16, target: String },
    /// UPnP control error reported inside a SOAP fault (`UPnPError`).
    #[error("UPnP error {code}: {description}")]
    Upnp { code: i32, description: String },
    /// SOAP action failed with a non-success HTTP status and no parsable `UPnPError`.
    #[error("SOAP action {action} failed with HTTP status {status}")]
    SoapStatus { action: String, status: u16 },
    /// The device description does not expose an AVTransport service with a control URL.
    #[error("device description has no AVTransport service with a control URL")]
    MissingAvTransport,
    /// Volume must be in the inclusive `0..=100` range.
    #[error("invalid volume {0}: expected 0..=100")]
    InvalidVolume(u8),
    /// A media route name is empty or contains characters that cannot be routed.
    #[error("invalid media name: {0}")]
    InvalidName(String),
    /// Filesystem I/O failure while serving local media.
    #[error("I/O error: {0}")]
    Io(String),
    /// Local media server lifecycle failure (bind, accept loop, lock poisoning).
    #[error("local media server error: {0}")]
    Server(String),
}

impl From<std::io::Error> for CastError {
    fn from(value: std::io::Error) -> Self {
        Self::Io(value.to_string())
    }
}
