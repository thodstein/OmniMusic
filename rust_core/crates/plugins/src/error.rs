//! Error type shared by the plugin store, the signature verifier and the JS sandbox.

use thiserror::Error;

/// All errors produced by the plugin subsystem.
///
/// Messages never include document bodies, response bodies or file contents — only paths,
/// identifiers, host names and bounded diagnostic text.
#[derive(Debug, Error, Clone, PartialEq, Eq)]
pub enum PluginError {
    #[error("invalid manifest: {0}")]
    InvalidManifest(String),
    #[error("plugin is unsigned")]
    Unsigned,
    #[error("unknown signer: {0}")]
    UnknownSigner(String),
    #[error("invalid signature: {0}")]
    InvalidSignature(String),
    #[error("invalid repository data: {0}")]
    InvalidRepository(String),
    #[error("plugin not found: {0}")]
    NotFound(String),
    #[error("plugin {0} is disabled")]
    Disabled(String),
    #[error("unsupported operation: {0}")]
    UnsupportedOperation(String),
    #[error("capability denied: plugin {plugin} lacks capability {capability}")]
    CapabilityDenied { plugin: String, capability: String },
    #[error("invalid argument: {0}")]
    InvalidArgument(String),
    #[error("host not allowed: {host}")]
    HostNotAllowed { host: String },
    #[error("disallowed URL: {0}")]
    UnsafeUrl(String),
    #[error("fetch limit exceeded: at most {limit} hosts requests per plugin call")]
    FetchLimitExceeded { limit: u32 },
    #[error("response exceeds the {limit} byte limit")]
    ResponseTooLarge { limit: usize },
    #[error("request timed out: {0}")]
    Timeout(String),
    #[error("resource limit exceeded: {0}")]
    ResourceLimit(String),
    #[error("network is not configured for plugin execution")]
    NetworkUnavailable,
    #[error("network error: {0}")]
    Network(String),
    #[error("HTTP status {status} from {url}")]
    HttpStatus { status: u16, url: String },
    #[error("JavaScript error: {0}")]
    Script(String),
    #[error("invalid plugin output: {0}")]
    InvalidOutput(String),
    #[error("invalid JSON: {0}")]
    Json(String),
    #[error("I/O error: {0}")]
    Io(String),
    #[error("runtime error: {0}")]
    Runtime(String),
}
