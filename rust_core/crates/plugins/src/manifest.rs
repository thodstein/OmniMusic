//! Plugin manifest contract, canonical signing payload and strict validation.
//!
//! The canonical signing payload is the manifest serialized as JSON with the `signature` field
//! removed and object keys sorted, followed by a single `\n` byte and the raw entry file bytes.

use std::fmt;

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::error::PluginError;

/// Highest plugin API version understood by this host.
pub const CURRENT_PLUGIN_API_VERSION: u32 = 1;

const MAX_ID_LEN: usize = 64;
const MAX_NAME_LEN: usize = 128;
const MAX_VERSION_LEN: usize = 64;
const MAX_ENTRY_LEN: usize = 128;
const MAX_DESCRIPTION_LEN: usize = 1024;
const MAX_HOMEPAGE_LEN: usize = 512;
const MAX_HOST_LEN: usize = 253;
const MAX_ALLOWED_HOSTS: usize = 64;
const MAX_CAPABILITIES: usize = 8;

/// Capabilities a plugin can request. Values are the exact strings used in `manifest.json`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum Capability {
    #[serde(rename = "source.search")]
    SourceSearch,
    #[serde(rename = "source.resolve")]
    SourceResolve,
    #[serde(rename = "lyrics.fetch")]
    LyricsFetch,
    #[serde(rename = "chart.fetch")]
    ChartFetch,
    #[serde(rename = "import.parse")]
    ImportParse,
}

impl Capability {
    /// Every capability supported by plugin API version 1.
    pub const ALL: [Capability; 5] = [
        Capability::SourceSearch,
        Capability::SourceResolve,
        Capability::LyricsFetch,
        Capability::ChartFetch,
        Capability::ImportParse,
    ];

    pub const fn as_str(self) -> &'static str {
        match self {
            Capability::SourceSearch => "source.search",
            Capability::SourceResolve => "source.resolve",
            Capability::LyricsFetch => "lyrics.fetch",
            Capability::ChartFetch => "chart.fetch",
            Capability::ImportParse => "import.parse",
        }
    }

    pub fn parse(value: &str) -> Result<Self, PluginError> {
        match value {
            "source.search" => Ok(Capability::SourceSearch),
            "source.resolve" => Ok(Capability::SourceResolve),
            "lyrics.fetch" => Ok(Capability::LyricsFetch),
            "chart.fetch" => Ok(Capability::ChartFetch),
            "import.parse" => Ok(Capability::ImportParse),
            other => Err(PluginError::InvalidManifest(format!(
                "unknown capability {other}"
            ))),
        }
    }
}

impl fmt::Display for Capability {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

impl std::str::FromStr for Capability {
    type Err = PluginError;

    fn from_str(value: &str) -> Result<Self, Self::Err> {
        Capability::parse(value)
    }
}

/// Plugin operations exposed to the host. Each maps to a manifest capability and a JS export.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum PluginOperation {
    Search,
    Resolve,
    FetchLyrics,
    FetchChart,
    ParseImport,
}

impl PluginOperation {
    pub const ALL: [PluginOperation; 5] = [
        PluginOperation::Search,
        PluginOperation::Resolve,
        PluginOperation::FetchLyrics,
        PluginOperation::FetchChart,
        PluginOperation::ParseImport,
    ];

    /// Operation name accepted by [`crate::PluginManager::call_operation`].
    pub const fn as_str(self) -> &'static str {
        match self {
            PluginOperation::Search => "search",
            PluginOperation::Resolve => "resolve",
            PluginOperation::FetchLyrics => "fetchLyrics",
            PluginOperation::FetchChart => "fetchChart",
            PluginOperation::ParseImport => "parseImport",
        }
    }

    /// Global JS function evaluated for this operation.
    pub const fn exported_function(self) -> &'static str {
        self.as_str()
    }

    /// Manifest capability required to run this operation.
    pub const fn required_capability(self) -> Capability {
        match self {
            PluginOperation::Search => Capability::SourceSearch,
            PluginOperation::Resolve => Capability::SourceResolve,
            PluginOperation::FetchLyrics => Capability::LyricsFetch,
            PluginOperation::FetchChart => Capability::ChartFetch,
            PluginOperation::ParseImport => Capability::ImportParse,
        }
    }

    pub fn parse(value: &str) -> Result<Self, PluginError> {
        match value {
            "search" => Ok(PluginOperation::Search),
            "resolve" => Ok(PluginOperation::Resolve),
            "fetchLyrics" => Ok(PluginOperation::FetchLyrics),
            "fetchChart" => Ok(PluginOperation::FetchChart),
            "parseImport" => Ok(PluginOperation::ParseImport),
            other => Err(PluginError::UnsupportedOperation(other.to_string())),
        }
    }
}

impl fmt::Display for PluginOperation {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

/// Signed plugin manifest (`manifest.json`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PluginManifest {
    pub id: String,
    pub name: String,
    pub version: String,
    pub api_version: u32,
    pub entry: String,
    #[serde(default)]
    pub capabilities: Vec<Capability>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub homepage: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(default)]
    pub allowed_hosts: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub signature: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub signer: Option<String>,
}

impl PluginManifest {
    /// Validates every field: slug id, semver version, api version, entry name (no traversal),
    /// capability subset, allowed host suffixes, optional homepage/signature shape.
    pub fn validate(&self) -> Result<(), PluginError> {
        if !is_valid_slug(&self.id) {
            return Err(PluginError::InvalidManifest(format!(
                "id {:?} must be a lowercase slug (a-z, 0-9, '-', 1..={MAX_ID_LEN} chars)",
                self.id
            )));
        }
        if self.name.trim().is_empty()
            || self.name.chars().count() > MAX_NAME_LEN
            || self.name.chars().any(char::is_control)
        {
            return Err(PluginError::InvalidManifest(
                "name must be a non-empty single-line string".into(),
            ));
        }
        if self.version.len() > MAX_VERSION_LEN || !is_valid_semver(&self.version) {
            return Err(PluginError::InvalidManifest(format!(
                "version {:?} is not a valid semver string",
                self.version
            )));
        }
        if self.api_version == 0 || self.api_version > CURRENT_PLUGIN_API_VERSION {
            return Err(PluginError::InvalidManifest(format!(
                "unsupported api_version {} (host supports {CURRENT_PLUGIN_API_VERSION})",
                self.api_version
            )));
        }
        validate_entry_name(&self.entry)?;
        if self.capabilities.len() > MAX_CAPABILITIES {
            return Err(PluginError::InvalidManifest("too many capabilities".into()));
        }
        for (index, capability) in self.capabilities.iter().enumerate() {
            if self.capabilities[..index].contains(capability) {
                return Err(PluginError::InvalidManifest(format!(
                    "duplicate capability {capability}"
                )));
            }
        }
        if self.allowed_hosts.len() > MAX_ALLOWED_HOSTS {
            return Err(PluginError::InvalidManifest(
                "too many allowed_hosts entries".into(),
            ));
        }
        for host in &self.allowed_hosts {
            normalize_host_suffix(host).map_err(|reason| {
                PluginError::InvalidManifest(format!("allowed_hosts: {reason}"))
            })?;
        }
        if let Some(homepage) = &self.homepage {
            validate_homepage(homepage)?;
        }
        if let Some(description) = &self.description {
            if description.chars().count() > MAX_DESCRIPTION_LEN
                || description.chars().any(char::is_control)
            {
                return Err(PluginError::InvalidManifest(
                    "description is too long or contains control characters".into(),
                ));
            }
        }
        if let Some(signature) = &self.signature {
            decode_signature_hex(signature)?;
        }
        match (&self.signer, &self.signature) {
            (Some(signer), _) if !is_valid_key_id(signer) => {
                return Err(PluginError::InvalidManifest(format!(
                    "signer {signer:?} is not a valid key id"
                )));
            }
            (Some(_), None) => {
                return Err(PluginError::InvalidManifest(
                    "manifest has a signer but no signature".into(),
                ));
            }
            (None, Some(_)) => {
                return Err(PluginError::InvalidManifest(
                    "manifest has a signature but no signer".into(),
                ));
            }
            _ => {}
        }
        Ok(())
    }

    /// Capability names as strings, in manifest order.
    pub fn capability_names(&self) -> Vec<String> {
        self.capabilities
            .iter()
            .map(|capability| capability.as_str().to_string())
            .collect()
    }

    /// Byte length of the canonical JSON used for signing (excludes `signature`).
    pub fn signing_payload(&self, entry_source: &[u8]) -> Result<Vec<u8>, PluginError> {
        let mut payload = canonical_manifest_json(self)?.into_bytes();
        payload.push(b'\n');
        payload.extend_from_slice(entry_source);
        Ok(payload)
    }
}

/// Serializes the manifest without `signature` and with recursively sorted object keys.
pub fn canonical_manifest_json(manifest: &PluginManifest) -> Result<String, PluginError> {
    let mut value = serde_json::to_value(manifest).map_err(|error| {
        PluginError::InvalidManifest(format!("cannot serialize manifest: {error}"))
    })?;
    if let Value::Object(map) = &mut value {
        map.remove("signature");
    }
    canonical_json(&value)
}

/// Deterministic JSON serialization with sorted object keys and no insignificant whitespace.
pub fn canonical_json(value: &Value) -> Result<String, PluginError> {
    let mut out = String::new();
    write_canonical(value, &mut out)?;
    Ok(out)
}

fn write_canonical(value: &Value, out: &mut String) -> Result<(), PluginError> {
    match value {
        Value::Null => out.push_str("null"),
        Value::Bool(true) => out.push_str("true"),
        Value::Bool(false) => out.push_str("false"),
        Value::Number(number) => out.push_str(&number.to_string()),
        Value::String(text) => {
            let encoded = serde_json::to_string(text)
                .map_err(|error| PluginError::Json(error.to_string()))?;
            out.push_str(&encoded);
        }
        Value::Array(items) => {
            out.push('[');
            for (index, item) in items.iter().enumerate() {
                if index > 0 {
                    out.push(',');
                }
                write_canonical(item, out)?;
            }
            out.push(']');
        }
        Value::Object(map) => {
            let mut keys: Vec<&String> = map.keys().collect();
            keys.sort();
            out.push('{');
            for (index, key) in keys.iter().enumerate() {
                if index > 0 {
                    out.push(',');
                }
                let encoded_key = serde_json::to_string(key.as_str())
                    .map_err(|error| PluginError::Json(error.to_string()))?;
                out.push_str(&encoded_key);
                out.push(':');
                if let Some(entry) = map.get(key.as_str()) {
                    write_canonical(entry, out)?;
                }
            }
            out.push('}');
        }
    }
    Ok(())
}

/// True when `id` is a lowercase slug (`a-z`, `0-9`, `-`, no leading/trailing dash, 1..=64).
pub fn is_valid_slug(id: &str) -> bool {
    let bytes = id.as_bytes();
    if bytes.is_empty() || bytes.len() > MAX_ID_LEN {
        return false;
    }
    let Some(first) = bytes.first() else {
        return false;
    };
    let Some(last) = bytes.last() else {
        return false;
    };
    if !(first.is_ascii_lowercase() || first.is_ascii_digit()) {
        return false;
    }
    if !(last.is_ascii_lowercase() || last.is_ascii_digit()) {
        return false;
    }
    bytes
        .iter()
        .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || *byte == b'-')
}

/// True when `key_id` can identify a trusted signing key.
pub fn is_valid_key_id(key_id: &str) -> bool {
    !key_id.is_empty()
        && key_id.len() <= 64
        && key_id
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'_' | b'-'))
}

/// Validates the entry file name: a bare `*.js` file name inside the plugin directory.
///
/// Anything that could escape the plugin directory (slashes, backslashes, `..`, absolute paths,
/// drive prefixes, control characters) is rejected.
pub fn validate_entry_name(entry: &str) -> Result<(), PluginError> {
    if entry.is_empty() || entry.len() > MAX_ENTRY_LEN {
        return Err(PluginError::InvalidManifest(
            "entry must be a non-empty .js file name".into(),
        ));
    }
    if entry.starts_with('.') || entry.contains("..") {
        return Err(PluginError::InvalidManifest(format!(
            "entry {entry:?} must not contain path traversal segments"
        )));
    }
    if !entry.ends_with(".js") || entry.len() <= 3 {
        return Err(PluginError::InvalidManifest(format!(
            "entry {entry:?} must end with .js"
        )));
    }
    if !entry
        .bytes()
        .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'_' | b'-'))
    {
        return Err(PluginError::InvalidManifest(format!(
            "entry {entry:?} must be a bare file name (letters, digits, '.', '_', '-')"
        )));
    }
    Ok(())
}

/// Normalizes a host suffix from `allowed_hosts` (lowercase, strips `*.`/leading/trailing dots).
pub fn normalize_host_suffix(raw: &str) -> Result<String, String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > MAX_HOST_LEN {
        return Err("host suffix must be 1..=253 characters".into());
    }
    let lowered = trimmed
        .trim_start_matches("*.")
        .trim_start_matches('.')
        .trim_end_matches('.')
        .to_ascii_lowercase();
    if lowered.is_empty() || lowered.len() > MAX_HOST_LEN {
        return Err("host suffix must be 1..=253 characters".into());
    }
    if let Ok(ipv6) = lowered.parse::<std::net::Ipv6Addr>() {
        return Ok(ipv6.to_string());
    }
    if lowered.starts_with('.') || lowered.ends_with('.') || lowered.contains("..") {
        return Err(format!("host suffix {raw:?} has invalid dot placement"));
    }
    if !lowered.bytes().all(|byte| {
        byte.is_ascii_lowercase() || byte.is_ascii_digit() || matches!(byte, b'-' | b'.')
    }) {
        return Err(format!(
            "host suffix {raw:?} may only contain letters, digits, '-' and '.'"
        ));
    }
    Ok(lowered)
}

/// Label-boundary suffix match used for `omni.fetch` host allowlisting.
pub fn host_matches_allowed(host: &str, allowed: &[String]) -> bool {
    let host = host.trim().trim_end_matches('.').to_ascii_lowercase();
    if host.is_empty() {
        return false;
    }
    for raw in allowed {
        let Ok(suffix) = normalize_host_suffix(raw) else {
            continue;
        };
        if host == suffix {
            return true;
        }
        if let Some(prefix) = host.strip_suffix(suffix.as_str()) {
            if prefix.ends_with('.') {
                return true;
            }
        }
    }
    false
}

/// Decodes a hex ed25519 signature into its 64 raw bytes.
pub fn decode_signature_hex(signature: &str) -> Result<[u8; 64], PluginError> {
    let trimmed = signature.trim();
    if trimmed.len() != 128 {
        return Err(PluginError::InvalidSignature(
            "signature must be 128 hex characters (64 bytes)".into(),
        ));
    }
    let bytes = hex::decode(trimmed)
        .map_err(|_| PluginError::InvalidSignature("signature is not valid hex".into()))?;
    let array: [u8; 64] = bytes
        .try_into()
        .map_err(|_| PluginError::InvalidSignature("signature must be 64 bytes".into()))?;
    Ok(array)
}

fn validate_homepage(homepage: &str) -> Result<(), PluginError> {
    if homepage.len() > MAX_HOMEPAGE_LEN {
        return Err(PluginError::InvalidManifest(
            "homepage URL is too long".into(),
        ));
    }
    if homepage.chars().any(char::is_control) {
        return Err(PluginError::InvalidManifest(
            "homepage URL contains control characters".into(),
        ));
    }
    let parsed = url::Url::parse(homepage)
        .map_err(|_| PluginError::InvalidManifest("homepage is not a valid URL".into()))?;
    if !matches!(parsed.scheme(), "https" | "http") || parsed.host_str().is_none() {
        return Err(PluginError::InvalidManifest(
            "homepage must be an http(s) URL".into(),
        ));
    }
    Ok(())
}

fn is_valid_semver(version: &str) -> bool {
    let (without_build, build) = match version.split_once('+') {
        Some((core, build)) => (core, Some(build)),
        None => (version, None),
    };
    if let Some(build) = build {
        if !is_valid_semver_identifiers(build) {
            return false;
        }
    }
    let (core, pre) = match without_build.split_once('-') {
        Some((core, pre)) => (core, Some(pre)),
        None => (without_build, None),
    };
    if let Some(pre) = pre {
        if !is_valid_semver_identifiers(pre) {
            return false;
        }
    }
    let mut parts = core.split('.');
    let (Some(major), Some(minor), Some(patch), None) =
        (parts.next(), parts.next(), parts.next(), parts.next())
    else {
        return false;
    };
    [major, minor, patch].iter().all(|part| {
        !part.is_empty()
            && part.bytes().all(|byte| byte.is_ascii_digit())
            && (part.len() == 1 || !part.starts_with('0'))
    })
}

fn is_valid_semver_identifiers(value: &str) -> bool {
    !value.is_empty()
        && value.split('.').all(|identifier| {
            !identifier.is_empty()
                && identifier
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn base_manifest() -> PluginManifest {
        PluginManifest {
            id: "demo-plugin".to_string(),
            name: "Demo Plugin".to_string(),
            version: "1.2.3".to_string(),
            api_version: 1,
            entry: "main.js".to_string(),
            capabilities: vec![Capability::SourceSearch, Capability::LyricsFetch],
            homepage: Some("https://example.org/demo".to_string()),
            description: Some("Demo plugin".to_string()),
            allowed_hosts: vec!["api.example.com".to_string()],
            signature: None,
            signer: None,
        }
    }

    #[test]
    fn valid_manifest_passes_validation() {
        let manifest = base_manifest();
        assert!(manifest.validate().is_ok());
        assert_eq!(
            manifest.capability_names(),
            vec!["source.search".to_string(), "lyrics.fetch".to_string()]
        );
    }

    #[test]
    fn manifest_json_roundtrips_and_rejects_unknown_fields_or_capabilities() {
        let manifest = base_manifest();
        let json = serde_json::to_string(&manifest).expect("serialize manifest");
        let parsed: PluginManifest = serde_json::from_str(&json).expect("parse manifest");
        assert_eq!(parsed, manifest);

        let unknown_capability = json.replace("lyrics.fetch", "filesystem.read");
        assert!(serde_json::from_str::<PluginManifest>(&unknown_capability).is_err());

        let unknown_field = json.replacen("{\"id\"", "{\"extra\":1,\"id\"", 1);
        assert!(serde_json::from_str::<PluginManifest>(&unknown_field).is_err());

        let wrong_api: PluginManifest =
            serde_json::from_str(&json.replace("\"api_version\":1", "\"api_version\":2"))
                .expect("parse api_version 2");
        assert!(matches!(
            wrong_api.validate(),
            Err(PluginError::InvalidManifest(_))
        ));
    }

    #[test]
    fn entry_path_traversal_and_bad_names_are_rejected() {
        for entry in [
            "",
            ".",
            "..",
            "../evil.js",
            "..\\evil.js",
            "sub/evil.js",
            "sub\\evil.js",
            "/abs.js",
            "C:\\evil.js",
            "C:/evil.js",
            ".hidden.js",
            "..hidden.js",
            "evil..js",
            "evil.ts",
            "evil.js/../x.js",
            "main.js\0",
            "main.js\n",
            "ma in.js",
            "encoded%2f.js",
            "main.js ",
        ] {
            let mut manifest = base_manifest();
            manifest.entry = entry.to_string();
            let result = manifest.validate();
            assert!(
                matches!(result, Err(PluginError::InvalidManifest(_))),
                "entry {entry:?} must be rejected, got {result:?}"
            );
            assert!(validate_entry_name(entry).is_err(), "entry {entry:?}");
        }
        for entry in ["main.js", "my-plugin_v2.js", "A1.js"] {
            assert!(validate_entry_name(entry).is_ok(), "entry {entry:?}");
        }
    }

    #[test]
    fn invalid_ids_versions_hosts_and_capabilities_are_rejected() {
        let mut manifest = base_manifest();
        for id in [
            "",
            "-demo",
            "demo-",
            "Demo",
            "de mo",
            "demo/plugin",
            "../demo",
            "demo.plugin",
        ] {
            manifest.id = id.to_string();
            assert!(manifest.validate().is_err(), "id {id:?} must be rejected");
        }
        manifest.id = "demo-plugin".to_string();

        for version in [
            "", "1", "1.2", "1.2.3.4", "1.2.x", "01.2.3", "v1.2.3", "1.2.3-", "1.2.3+",
        ] {
            manifest.version = version.to_string();
            assert!(
                manifest.validate().is_err(),
                "version {version:?} must be rejected"
            );
        }
        for version in [
            "0.0.1",
            "1.2.3",
            "1.2.3-beta.1",
            "1.2.3+build.5",
            "10.20.30-rc.1+sha.abc",
        ] {
            manifest.version = version.to_string();
            assert!(
                manifest.validate().is_ok(),
                "version {version:?} must be accepted"
            );
        }
        manifest.version = "1.2.3".to_string();

        manifest.capabilities = vec![Capability::SourceSearch, Capability::SourceSearch];
        assert!(manifest.validate().is_err());
        manifest.capabilities = vec![Capability::SourceSearch];

        for host in [
            "",
            "https://api.example.com",
            "api.example.com/path",
            "api example.com",
            "api..example.com",
            "a:b",
            "*.",
            "..",
        ] {
            manifest.allowed_hosts = vec![host.to_string()];
            assert!(
                manifest.validate().is_err(),
                "host {host:?} must be rejected"
            );
        }
        for host in [
            "api.example.com",
            "*.cdn.example.net",
            "127.0.0.1",
            "::1",
            "localhost",
        ] {
            manifest.allowed_hosts = vec![host.to_string()];
            assert!(
                manifest.validate().is_ok(),
                "host {host:?} must be accepted"
            );
        }
        manifest.allowed_hosts = vec!["api.example.com".to_string()];

        manifest.homepage = Some("file:///etc/passwd".to_string());
        assert!(manifest.validate().is_err());
        manifest.homepage = Some("https://example.org/demo".to_string());

        manifest.signature = Some("not-hex".to_string());
        manifest.signer = Some("publisher-1".to_string());
        assert!(manifest.validate().is_err());
        manifest.signature = Some("ab".repeat(64));
        assert!(manifest.validate().is_ok());
        manifest.signature = None;
        assert!(
            manifest.validate().is_err(),
            "signer without signature is never produced by signing"
        );
    }

    #[test]
    fn canonical_manifest_json_is_sorted_and_excludes_signature() {
        let mut manifest = base_manifest();
        let canonical_unsigned = canonical_manifest_json(&manifest).expect("canonical json");
        assert!(canonical_unsigned.starts_with("{\"allowed_hosts\":"));
        assert!(!canonical_unsigned.contains("signature"));
        let allowed_pos = canonical_unsigned
            .find("\"allowed_hosts\"")
            .expect("allowed_hosts key");
        let api_pos = canonical_unsigned
            .find("\"api_version\"")
            .expect("api_version key");
        let capabilities_pos = canonical_unsigned
            .find("\"capabilities\"")
            .expect("capabilities key");
        let description_pos = canonical_unsigned
            .find("\"description\"")
            .expect("description key");
        let id_pos = canonical_unsigned.find("\"id\"").expect("id key");
        assert!(allowed_pos < api_pos);
        assert!(api_pos < capabilities_pos);
        assert!(capabilities_pos < description_pos);
        assert!(description_pos < id_pos);

        manifest.signer = Some("publisher-1".to_string());
        manifest.signature = Some("cd".repeat(64));
        let canonical_signed = canonical_manifest_json(&manifest).expect("canonical json");
        assert!(!canonical_signed.contains("signature"));
        assert!(canonical_signed.contains("\"signer\":\"publisher-1\""));
        assert!(canonical_signed.contains("\"capabilities\":[\"source.search\",\"lyrics.fetch\"]"));

        let payload = manifest
            .signing_payload(b"function search(){}")
            .expect("payload");
        let mut expected = canonical_signed.into_bytes();
        expected.push(b'\n');
        expected.extend_from_slice(b"function search(){}");
        assert_eq!(payload, expected);
    }

    #[test]
    fn host_matching_respects_label_boundaries() {
        let allowed = vec![
            "api.example.com".to_string(),
            "*.cdn.example.net".to_string(),
            "127.0.0.1".to_string(),
            "::1".to_string(),
        ];
        assert!(host_matches_allowed("api.example.com", &allowed));
        assert!(host_matches_allowed("API.EXAMPLE.COM.", &allowed));
        assert!(host_matches_allowed("v2.api.example.com", &allowed));
        assert!(!host_matches_allowed("evilapi.example.com", &allowed));
        assert!(!host_matches_allowed("api.example.com.evil.org", &allowed));
        assert!(host_matches_allowed("cdn.example.net", &allowed));
        assert!(host_matches_allowed("img.cdn.example.net", &allowed));
        assert!(host_matches_allowed("127.0.0.1", &allowed));
        assert!(host_matches_allowed("::1", &allowed));
        assert!(!host_matches_allowed("example.org", &allowed));
        assert!(!host_matches_allowed("", &allowed));
        assert!(!host_matches_allowed("api.example.com", &[]));
    }

    #[test]
    fn operation_capability_mapping_is_complete() {
        for operation in PluginOperation::ALL {
            assert_eq!(
                PluginOperation::parse(operation.as_str()).expect("parse operation"),
                operation
            );
            assert_eq!(
                operation.required_capability().as_str(),
                Capability::parse(operation.required_capability().as_str())
                    .expect("parse capability")
                    .as_str()
            );
        }
        assert!(matches!(
            PluginOperation::parse("deleteAll"),
            Err(PluginError::UnsupportedOperation(_))
        ));
        assert_eq!(Capability::ALL.len(), 5);
    }

    #[test]
    fn slug_and_key_id_validation() {
        for slug in ["a", "demo", "demo-plugin", "plugin-2", "0-day"] {
            assert!(is_valid_slug(slug), "slug {slug:?}");
        }
        for slug in [
            "",
            "-a",
            "a-",
            "A",
            "a_b",
            "a.b",
            "a/b",
            "a b",
            &"a".repeat(65),
        ] {
            assert!(!is_valid_slug(slug), "slug {slug:?}");
        }
        for key in ["publisher", "publisher-1", "key.v2_a"] {
            assert!(is_valid_key_id(key), "key {key:?}");
        }
        for key in ["", "key id", "key/id", "key:id", &"k".repeat(65)] {
            assert!(!is_valid_key_id(key), "key {key:?}");
        }
    }
}
