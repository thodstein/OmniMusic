//! Production plugin subsystem for OmniMusic.
//!
//! * [`PluginManifest`] — strict manifest contract (slug id, semver version, API version 1,
//!   entry file confined to the plugin directory, capability subset, host allowlist).
//! * [`verify_manifest_signature`] / [`sign_plugin_dir`] — ed25519 signatures over the canonical
//!   manifest JSON (without `signature`, sorted keys) + `\n` + entry file bytes.
//! * [`PluginManager`] — install from directory or signed repository index, list, enable/disable,
//!   remove and [`PluginManager::call_operation`].
//! * [`PluginRuntime`] — sandboxed Boa (pure-Rust ECMAScript) execution in a fresh context per
//!   call with a bounded `omni` host API (`fetch`, `log`, `version`).
//!
//! No Python, no C toolchain: the JavaScript engine (`boa_engine`) and the signature stack
//! (`ed25519-dalek`) are pure Rust.

mod error;
mod manifest;
mod runtime;
mod signature;
mod store;
mod util;

pub use error::PluginError;
pub use manifest::{
    canonical_json, canonical_manifest_json, decode_signature_hex, host_matches_allowed,
    is_valid_key_id, is_valid_slug, normalize_host_suffix, validate_entry_name, Capability,
    PluginManifest, PluginOperation, CURRENT_PLUGIN_API_VERSION,
};
pub use runtime::{
    PluginRuntime, RuntimeConfig, CALL_TIMEOUT_MS, FETCH_TIMEOUT_MS, MAX_ARGS_BYTES,
    MAX_ENTRY_BYTES, MAX_FETCHES_PER_CALL, MAX_FETCH_RESPONSE_BYTES, MAX_LOG_ENTRIES,
    MAX_LOG_ENTRY_BYTES, MAX_LOG_TOTAL_BYTES, MAX_LOOP_ITERATIONS, MAX_MANIFEST_BYTES,
    MAX_OUTPUT_BYTES, MAX_RECURSION_DEPTH, MAX_REDIRECTS, MAX_REQUEST_BODY_BYTES,
    MAX_REQUEST_HEADERS, MAX_RESPONSE_HEADERS, MAX_VM_STACK_SIZE,
};
pub use signature::{
    public_key_hex, sign_manifest, sign_plugin_dir, trusted_key_for, verify_manifest_signature,
    TrustedKey,
};
pub use store::{
    InstalledPlugin, PluginManager, MAX_BUNDLE_BYTES, MAX_INDEX_BYTES, REPOSITORY_SCHEMA_VERSION,
    REPOSITORY_TIMEOUT_MS,
};
