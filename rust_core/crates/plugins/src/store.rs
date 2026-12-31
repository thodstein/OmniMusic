//! Installed plugin store: local install/enable/remove, signature verification on install and on
//! every call, and repository (index + signed JSON bundle) install.
//!
//! Layout under `data_dir`:
//!
//! ```text
//! plugins/<id>/manifest.json   signed manifest (PluginManifest)
//! plugins/<id>/<entry>         JS entry source referenced by manifest.entry
//! plugins/<id>/enabled.json    {"enabled": bool, "installed_at_ms": i64}
//! ```

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use ed25519_dalek::SigningKey;
use network::NetworkClient;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use url::Url;

use crate::error::PluginError;
use crate::manifest::{is_valid_slug, validate_entry_name, PluginManifest, PluginOperation};
use crate::runtime::{
    PluginRuntime, RuntimeConfig, MAX_ARGS_BYTES, MAX_ENTRY_BYTES, MAX_MANIFEST_BYTES,
};
use crate::signature::{sign_manifest, verify_manifest_signature, TrustedKey};
use crate::util::{now_ms, read_file_bounded, sha256_hex, validate_outbound_url};

/// Schema version of the repository index accepted by [`PluginManager::install_from_repository`].
pub const REPOSITORY_SCHEMA_VERSION: u32 = 1;
/// Maximum repository index size (bytes).
pub const MAX_INDEX_BYTES: usize = 2 * 1024 * 1024;
/// Maximum plugin bundle size (bytes).
pub const MAX_BUNDLE_BYTES: usize = 2 * 1024 * 1024;
/// Timeout of a repository HTTP request (milliseconds).
pub const REPOSITORY_TIMEOUT_MS: u64 = 15_000;

const MAX_ENABLED_STATE_BYTES: usize = 4 * 1024;
const ENABLED_FILE: &str = "enabled.json";
const MANIFEST_FILE: &str = "manifest.json";
const PLUGINS_DIR: &str = "plugins";

/// Summary of an installed plugin exposed to clients.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct InstalledPlugin {
    pub id: String,
    pub name: String,
    pub version: String,
    pub capabilities: Vec<String>,
    pub enabled: bool,
    pub signed_by: String,
    pub installed_at_ms: i64,
    pub path: String,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
struct EnabledState {
    enabled: bool,
    #[serde(default)]
    installed_at_ms: i64,
}

impl Default for EnabledState {
    fn default() -> Self {
        Self {
            enabled: true,
            installed_at_ms: 0,
        }
    }
}

/// Repository index (`GET <index_url>`).
#[derive(Debug, Clone, Deserialize)]
struct RepositoryIndex {
    schema_version: u32,
    plugins: Vec<RepositoryPluginEntry>,
}

#[derive(Debug, Clone, Deserialize)]
struct RepositoryPluginEntry {
    id: String,
    version: String,
    url: String,
    sha256: String,
    signature: String,
    signer: String,
}

/// Signed plugin bundle served at `RepositoryPluginEntry::url`.
#[derive(Debug, Clone, Deserialize)]
struct PluginBundle {
    manifest: PluginManifest,
    entry_source: String,
    signature: String,
}

/// Installed plugin store and execution facade.
///
/// The manager owns the dedicated Tokio runtime used to drive host-mediated `omni.fetch`
/// requests; it can be created and called from synchronous code.
pub struct PluginManager {
    data_dir: PathBuf,
    trusted_keys: Vec<TrustedKey>,
    network: Mutex<Option<NetworkState>>,
    tokio_runtime: OnceLock<Result<Arc<tokio::runtime::Runtime>, String>>,
}

#[derive(Clone)]
struct NetworkState {
    client: NetworkClient,
    /// Loopback SOCKS5 port of the in-app proxy (same port the `NetworkClient` was built with).
    socks_port: Option<u16>,
}

impl PluginManager {
    /// Creates a manager rooted at `data_dir`. `omni.fetch` stays unavailable until a network
    /// client is configured with [`PluginManager::with_network`] or [`PluginManager::set_network`].
    pub fn new(data_dir: PathBuf, trusted_keys: Vec<TrustedKey>) -> Self {
        Self {
            data_dir,
            trusted_keys,
            network: Mutex::new(None),
            tokio_runtime: OnceLock::new(),
        }
    }

    /// Creates a manager with host networking for `omni.fetch`.
    ///
    /// Proxied routes (`VpnMode::Auto` foreign hosts, `VpnMode::VpnOnly`) fail closed until a
    /// loopback SOCKS5 port is provided via [`PluginManager::with_network_and_proxy`] or
    /// [`PluginManager::set_network_and_proxy`].
    pub fn with_network(
        data_dir: PathBuf,
        trusted_keys: Vec<TrustedKey>,
        network: NetworkClient,
    ) -> Self {
        Self::with_network_and_proxy(data_dir, trusted_keys, network, None)
    }

    /// Creates a manager with host networking plus the loopback SOCKS5 port of the in-app proxy.
    pub fn with_network_and_proxy(
        data_dir: PathBuf,
        trusted_keys: Vec<TrustedKey>,
        network: NetworkClient,
        socks_port: Option<u16>,
    ) -> Self {
        Self {
            data_dir,
            trusted_keys,
            network: Mutex::new(Some(NetworkState {
                client: network,
                socks_port,
            })),
            tokio_runtime: OnceLock::new(),
        }
    }

    /// Sets or replaces the network client used by `omni.fetch` (no SOCKS5 proxy port).
    pub fn set_network(&self, network: NetworkClient) {
        self.set_network_and_proxy(network, None);
    }

    /// Sets or replaces the network client and loopback SOCKS5 proxy port used by `omni.fetch`.
    pub fn set_network_and_proxy(&self, network: NetworkClient, socks_port: Option<u16>) {
        *self
            .network
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(NetworkState {
            client: network,
            socks_port,
        });
    }

    /// Disables host networking for `omni.fetch`.
    pub fn clear_network(&self) {
        *self
            .network
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = None;
    }

    pub fn data_dir(&self) -> &Path {
        &self.data_dir
    }

    pub fn trusted_keys(&self) -> &[TrustedKey] {
        &self.trusted_keys
    }

    fn plugins_root(&self) -> PathBuf {
        self.data_dir.join(PLUGINS_DIR)
    }

    /// Lists installed plugins sorted by id.
    ///
    /// Directories without a readable, valid manifest (or with a corrupt `enabled.json`) are
    /// skipped so a single broken installation cannot hide the rest of the list. Signatures are
    /// verified on install and again on every [`PluginManager::call_operation`].
    pub fn list(&self) -> Result<Vec<InstalledPlugin>, PluginError> {
        let root = self.plugins_root();
        let entries = match std::fs::read_dir(&root) {
            Ok(entries) => entries,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
            Err(error) => {
                return Err(PluginError::Io(format!(
                    "cannot read {}: {error}",
                    root.display()
                )))
            }
        };
        let mut plugins = Vec::new();
        for entry in entries {
            let entry = entry.map_err(|error| {
                PluginError::Io(format!("cannot read {}: {error}", root.display()))
            })?;
            let file_type = entry.file_type().map_err(|error| {
                PluginError::Io(format!(
                    "cannot inspect {}: {error}",
                    entry.path().display()
                ))
            })?;
            if !file_type.is_dir() || file_type.is_symlink() {
                continue;
            }
            let Some(name) = entry.file_name().to_str().map(str::to_string) else {
                continue;
            };
            if name.starts_with('.') || !is_valid_slug(&name) {
                continue;
            }
            if let Ok(plugin) = self.load_installed(&entry.path()) {
                plugins.push(plugin);
            }
        }
        plugins.sort_by(|left, right| left.id.cmp(&right.id));
        Ok(plugins)
    }

    /// Returns one installed plugin, or `None` when it is not installed.
    pub fn get(&self, id: &str) -> Result<Option<InstalledPlugin>, PluginError> {
        if !is_valid_slug(id) {
            return Ok(None);
        }
        let dir = self.plugins_root().join(id);
        match std::fs::symlink_metadata(&dir) {
            Ok(metadata) if metadata.is_dir() && !metadata.is_symlink() => {
                self.load_installed(&dir).map(Some)
            }
            _ => Ok(None),
        }
    }

    /// Installs (or updates) a plugin from a local directory containing `manifest.json` and its
    /// entry file.
    ///
    /// * `signer: Some(key)` — signs the manifest with `key` during install. The key must match a
    ///   trusted key's public key; that trusted key id is written to `manifest.signer`.
    /// * `signer: None` — the manifest must already carry a valid signature from a trusted key.
    ///
    /// Reinstalling an existing id preserves its `enabled` flag and original `installed_at_ms`.
    pub fn install_from_dir(
        &self,
        src: &Path,
        signer: Option<&SigningKey>,
    ) -> Result<InstalledPlugin, PluginError> {
        let src_dir = std::fs::canonicalize(src).map_err(|error| {
            PluginError::Io(format!("cannot resolve {}: {error}", src.display()))
        })?;
        if !src_dir.is_dir() {
            return Err(PluginError::Io(format!(
                "{} is not a plugin directory",
                src.display()
            )));
        }
        let manifest_bytes = read_file_bounded(&src_dir.join(MANIFEST_FILE), MAX_MANIFEST_BYTES)?;
        let mut manifest: PluginManifest =
            serde_json::from_slice(&manifest_bytes).map_err(|error| {
                PluginError::InvalidManifest(format!("manifest.json is not valid JSON: {error}"))
            })?;
        manifest.validate()?;
        let entry_path = resolve_entry_path(&src_dir, &manifest.entry)?;
        let entry_bytes = read_file_bounded(&entry_path, MAX_ENTRY_BYTES)?;
        validate_entry_source(&entry_bytes)?;
        let signed_by = match signer {
            Some(signing_key) => {
                let key_id = find_trusted_key_id(&self.trusted_keys, signing_key)?;
                sign_manifest(&mut manifest, &entry_bytes, &key_id, signing_key)?;
                verify_manifest_signature(&manifest, &entry_bytes, &self.trusted_keys)?
            }
            None => verify_manifest_signature(&manifest, &entry_bytes, &self.trusted_keys)?,
        };
        self.install_verified(&manifest, &entry_bytes, &signed_by)
    }

    /// Installs or updates a plugin from a signed repository.
    ///
    /// Steps: fetch the index (schema version 1) from `index_url`; locate `plugin_id`; download
    /// its bundle (a JSON object `{"manifest", "entry_source", "signature"}`); verify the bundle
    /// SHA-256 against the index; verify the ed25519 signature over the canonical manifest + entry
    /// bytes against a trusted key; only then install.
    pub async fn install_from_repository(
        &self,
        index_url: &str,
        plugin_id: &str,
        network: &NetworkClient,
    ) -> Result<InstalledPlugin, PluginError> {
        if !is_valid_slug(plugin_id) {
            return Err(PluginError::InvalidArgument(format!(
                "plugin id {plugin_id:?} is not a valid slug"
            )));
        }
        let index_url = parse_repository_url(index_url)?;
        let index_bytes =
            fetch_repository_bytes(network, index_url.clone(), MAX_INDEX_BYTES).await?;
        let index: RepositoryIndex = serde_json::from_slice(&index_bytes).map_err(|error| {
            PluginError::InvalidRepository(format!("index is not valid JSON: {error}"))
        })?;
        if index.schema_version != REPOSITORY_SCHEMA_VERSION {
            return Err(PluginError::InvalidRepository(format!(
                "unsupported index schema_version {} (expected {REPOSITORY_SCHEMA_VERSION})",
                index.schema_version
            )));
        }
        let mut seen = HashSet::new();
        for candidate in &index.plugins {
            validate_repository_entry(candidate)?;
            if !seen.insert(candidate.id.clone()) {
                return Err(PluginError::InvalidRepository(format!(
                    "duplicate plugin id {} in the repository index",
                    candidate.id
                )));
            }
        }
        let entry = index
            .plugins
            .iter()
            .find(|candidate| candidate.id == plugin_id)
            .ok_or_else(|| {
                PluginError::NotFound(format!(
                    "plugin {plugin_id} is not present in the repository index"
                ))
            })?;
        let bundle_url = resolve_repository_bundle_url(&index_url, &entry.url)?;
        let bundle_bytes = fetch_repository_bytes(network, bundle_url, MAX_BUNDLE_BYTES).await?;
        let actual_sha = sha256_hex(&bundle_bytes);
        if !actual_sha.eq_ignore_ascii_case(entry.sha256.trim()) {
            return Err(PluginError::InvalidRepository(format!(
                "sha256 mismatch for plugin {plugin_id}: expected {}, got {actual_sha}",
                entry.sha256.trim()
            )));
        }
        let bundle: PluginBundle = serde_json::from_slice(&bundle_bytes).map_err(|error| {
            PluginError::InvalidRepository(format!("plugin bundle is not valid JSON: {error}"))
        })?;
        let entry_source = bundle.entry_source.as_bytes();
        validate_entry_source(entry_source)?;
        let expected_signature = entry.signature.trim().to_string();
        if !bundle
            .signature
            .trim()
            .eq_ignore_ascii_case(&expected_signature)
        {
            return Err(PluginError::InvalidRepository(
                "bundle signature does not match the repository index signature".into(),
            ));
        }
        let mut manifest = bundle.manifest;
        if manifest.id != entry.id {
            return Err(PluginError::InvalidRepository(format!(
                "bundle manifest id {} does not match index id {}",
                manifest.id, entry.id
            )));
        }
        if manifest.version != entry.version {
            return Err(PluginError::InvalidRepository(format!(
                "bundle manifest version {} does not match index version {}",
                manifest.version, entry.version
            )));
        }
        if let Some(signer) = manifest.signer.as_deref() {
            if signer != entry.signer {
                return Err(PluginError::InvalidRepository(format!(
                    "bundle manifest signer {signer} does not match index signer {}",
                    entry.signer
                )));
            }
        }
        if let Some(signature) = manifest.signature.as_deref() {
            if !signature.trim().eq_ignore_ascii_case(&expected_signature) {
                return Err(PluginError::InvalidRepository(
                    "bundle manifest signature does not match the index signature".into(),
                ));
            }
        }
        manifest.signer = Some(entry.signer.clone());
        manifest.signature = Some(expected_signature);
        manifest.validate()?;
        let signed_by = verify_manifest_signature(&manifest, entry_source, &self.trusted_keys)?;
        self.install_verified(&manifest, entry_source, &signed_by)
    }

    /// Removes an installed plugin directory.
    pub fn remove(&self, id: &str) -> Result<(), PluginError> {
        if !is_valid_slug(id) {
            return Err(PluginError::NotFound(id.to_string()));
        }
        let dir = self.plugins_root().join(id);
        let metadata =
            std::fs::symlink_metadata(&dir).map_err(|_| PluginError::NotFound(id.to_string()))?;
        if metadata.is_symlink() || !metadata.is_dir() {
            return Err(PluginError::Io(format!(
                "{} is not a plugin directory",
                dir.display()
            )));
        }
        std::fs::remove_dir_all(&dir)
            .map_err(|error| PluginError::Io(format!("cannot remove {}: {error}", dir.display())))
    }

    /// Enables or disables an installed plugin, persisting `enabled.json`.
    pub fn set_enabled(&self, id: &str, enabled: bool) -> Result<InstalledPlugin, PluginError> {
        if !is_valid_slug(id) {
            return Err(PluginError::NotFound(id.to_string()));
        }
        let dir = self.plugins_root().join(id);
        let metadata =
            std::fs::symlink_metadata(&dir).map_err(|_| PluginError::NotFound(id.to_string()))?;
        if metadata.is_symlink() || !metadata.is_dir() {
            return Err(PluginError::NotFound(id.to_string()));
        }
        let mut plugin = self.load_installed(&dir)?;
        let state = EnabledState {
            enabled,
            installed_at_ms: plugin.installed_at_ms,
        };
        write_enabled_state(&dir, state)?;
        plugin.enabled = enabled;
        Ok(plugin)
    }

    /// Executes a plugin operation and returns validated JSON.
    ///
    /// Before running, the installed manifest and entry bytes are re-verified against the trusted
    /// keys, the plugin must be enabled, and the manifest must declare the capability required by
    /// `operation`. Errors are returned as stable, human-readable strings.
    pub fn call_operation(
        &self,
        plugin_id: &str,
        operation: &str,
        args_json: &str,
    ) -> Result<String, String> {
        self.call_operation_inner(plugin_id, operation, args_json)
            .map_err(|error| error.to_string())
    }

    fn call_operation_inner(
        &self,
        plugin_id: &str,
        operation: &str,
        args_json: &str,
    ) -> Result<String, PluginError> {
        if !is_valid_slug(plugin_id) {
            return Err(PluginError::NotFound(plugin_id.to_string()));
        }
        let operation = PluginOperation::parse(operation)?;
        let dir = self.plugins_root().join(plugin_id);
        let metadata = std::fs::symlink_metadata(&dir)
            .map_err(|_| PluginError::NotFound(plugin_id.to_string()))?;
        if metadata.is_symlink() || !metadata.is_dir() {
            return Err(PluginError::NotFound(plugin_id.to_string()));
        }
        let manifest_bytes = read_file_bounded(&dir.join(MANIFEST_FILE), MAX_MANIFEST_BYTES)?;
        let manifest: PluginManifest =
            serde_json::from_slice(&manifest_bytes).map_err(|error| {
                PluginError::InvalidManifest(format!("manifest.json is not valid JSON: {error}"))
            })?;
        manifest.validate()?;
        if manifest.id != plugin_id {
            return Err(PluginError::InvalidManifest(format!(
                "manifest id {} does not match directory {plugin_id}",
                manifest.id
            )));
        }
        let state = read_enabled_state(&dir)?;
        if !state.enabled {
            return Err(PluginError::Disabled(plugin_id.to_string()));
        }
        let entry_path = resolve_entry_path(&dir, &manifest.entry)?;
        let entry_bytes = read_file_bounded(&entry_path, MAX_ENTRY_BYTES)?;
        validate_entry_source(&entry_bytes)?;
        let _signed_by = verify_manifest_signature(&manifest, &entry_bytes, &self.trusted_keys)?;
        if !manifest
            .capabilities
            .contains(&operation.required_capability())
        {
            return Err(PluginError::CapabilityDenied {
                plugin: plugin_id.to_string(),
                capability: operation.required_capability().as_str().to_string(),
            });
        }
        if args_json.len() > MAX_ARGS_BYTES {
            return Err(PluginError::InvalidArgument(format!(
                "arguments exceed the {MAX_ARGS_BYTES} byte limit"
            )));
        }
        let trimmed_args = args_json.trim();
        let args: Value = serde_json::from_str(if trimmed_args.is_empty() {
            "{}"
        } else {
            trimmed_args
        })
        .map_err(|error| {
            PluginError::InvalidArgument(format!("arguments are not valid JSON: {error}"))
        })?;
        if !args.is_object() {
            return Err(PluginError::InvalidArgument(
                "arguments must be a JSON object".into(),
            ));
        }
        let entry_source = String::from_utf8(entry_bytes)
            .map_err(|_| PluginError::InvalidManifest("entry source must be valid UTF-8".into()))?;
        let config = RuntimeConfig {
            plugin_id: manifest.id.clone(),
            plugin_version: manifest.version.clone(),
            capabilities: manifest.capabilities.clone(),
            allowed_hosts: manifest.allowed_hosts.clone(),
            entry_source,
        };
        let runtime = {
            let network = self
                .network
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .clone();
            match network {
                Some(state) => {
                    let tokio_rt = self.shared_runtime()?;
                    PluginRuntime::with_network_and_proxy(
                        config,
                        state.client,
                        state.socks_port,
                        tokio_rt,
                    )?
                }
                None => PluginRuntime::new(config),
            }
        };
        runtime.call_operation(operation, &args)
    }

    fn shared_runtime(&self) -> Result<Arc<tokio::runtime::Runtime>, PluginError> {
        let cached = self.tokio_runtime.get_or_init(|| {
            tokio::runtime::Builder::new_multi_thread()
                .worker_threads(2)
                .thread_name("omnimusic-plugins")
                .enable_all()
                .build()
                .map(Arc::new)
                .map_err(|error| format!("cannot start the plugin network runtime: {error}"))
        });
        match cached {
            Ok(runtime) => Ok(Arc::clone(runtime)),
            Err(message) => Err(PluginError::Runtime(message.clone())),
        }
    }

    fn load_installed(&self, dir: &Path) -> Result<InstalledPlugin, PluginError> {
        let manifest_bytes = read_file_bounded(&dir.join(MANIFEST_FILE), MAX_MANIFEST_BYTES)?;
        let manifest: PluginManifest =
            serde_json::from_slice(&manifest_bytes).map_err(|error| {
                PluginError::InvalidManifest(format!("manifest.json is not valid JSON: {error}"))
            })?;
        manifest.validate()?;
        let dir_name = dir
            .file_name()
            .and_then(|name| name.to_str())
            .unwrap_or_default();
        if dir_name != manifest.id {
            return Err(PluginError::InvalidManifest(format!(
                "plugin directory {dir_name} does not match manifest id {}",
                manifest.id
            )));
        }
        let state = read_enabled_state(dir)?;
        Ok(InstalledPlugin {
            id: manifest.id.clone(),
            name: manifest.name.clone(),
            version: manifest.version.clone(),
            capabilities: manifest.capability_names(),
            enabled: state.enabled,
            signed_by: manifest.signer.clone().unwrap_or_default(),
            installed_at_ms: state.installed_at_ms,
            path: dir.to_string_lossy().into_owned(),
        })
    }

    fn install_verified(
        &self,
        manifest: &PluginManifest,
        entry_bytes: &[u8],
        signed_by: &str,
    ) -> Result<InstalledPlugin, PluginError> {
        let root = self.plugins_root();
        std::fs::create_dir_all(&root).map_err(|error| {
            PluginError::Io(format!("cannot create {}: {error}", root.display()))
        })?;
        let target = root.join(&manifest.id);
        let previous = self.load_installed(&target).ok();
        let state = EnabledState {
            enabled: previous
                .as_ref()
                .map(|plugin| plugin.enabled)
                .unwrap_or(true),
            installed_at_ms: previous
                .as_ref()
                .map(|plugin| plugin.installed_at_ms)
                .filter(|value| *value > 0)
                .unwrap_or_else(now_ms),
        };
        let suffix = unique_suffix();
        let staging = root.join(format!(".staging-{}-{suffix}", manifest.id));
        let backup = root.join(format!(".backup-{}-{suffix}", manifest.id));
        let write_result = write_staging_plugin(&staging, manifest, entry_bytes, state);
        if let Err(error) = write_result {
            let _ = std::fs::remove_dir_all(&staging);
            return Err(error);
        }
        let had_target = target.exists();
        if had_target {
            if let Err(error) = std::fs::rename(&target, &backup) {
                let _ = std::fs::remove_dir_all(&staging);
                return Err(PluginError::Io(format!(
                    "cannot replace {}: {error}",
                    target.display()
                )));
            }
        }
        if let Err(error) = std::fs::rename(&staging, &target) {
            if had_target {
                let _ = std::fs::rename(&backup, &target);
            }
            let _ = std::fs::remove_dir_all(&staging);
            return Err(PluginError::Io(format!(
                "cannot install plugin {}: {error}",
                manifest.id
            )));
        }
        if had_target {
            let _ = std::fs::remove_dir_all(&backup);
        }
        Ok(InstalledPlugin {
            id: manifest.id.clone(),
            name: manifest.name.clone(),
            version: manifest.version.clone(),
            capabilities: manifest.capability_names(),
            enabled: state.enabled,
            signed_by: signed_by.to_string(),
            installed_at_ms: state.installed_at_ms,
            path: target.to_string_lossy().into_owned(),
        })
    }
}

fn validate_entry_source(entry_bytes: &[u8]) -> Result<(), PluginError> {
    if entry_bytes.is_empty() {
        return Err(PluginError::InvalidManifest(
            "plugin entry source is empty".into(),
        ));
    }
    if entry_bytes.len() > MAX_ENTRY_BYTES {
        return Err(PluginError::InvalidManifest(format!(
            "plugin entry exceeds {MAX_ENTRY_BYTES} bytes"
        )));
    }
    std::str::from_utf8(entry_bytes).map_err(|_| {
        PluginError::InvalidManifest("plugin entry source must be valid UTF-8".into())
    })?;
    Ok(())
}

fn resolve_entry_path(plugin_dir: &Path, entry: &str) -> Result<PathBuf, PluginError> {
    validate_entry_name(entry)?;
    let dir_abs = std::fs::canonicalize(plugin_dir).map_err(|error| {
        PluginError::Io(format!("cannot resolve {}: {error}", plugin_dir.display()))
    })?;
    let candidate = dir_abs.join(entry);
    let resolved = std::fs::canonicalize(&candidate).map_err(|error| {
        PluginError::Io(format!(
            "cannot resolve entry {}: {error}",
            candidate.display()
        ))
    })?;
    if resolved.parent() != Some(dir_abs.as_path()) {
        return Err(PluginError::InvalidManifest(format!(
            "entry {entry:?} resolves outside the plugin directory"
        )));
    }
    if !resolved.is_file() {
        return Err(PluginError::InvalidManifest(format!(
            "entry {entry:?} is not a regular file"
        )));
    }
    Ok(resolved)
}

fn find_trusted_key_id(
    trusted_keys: &[TrustedKey],
    signing_key: &SigningKey,
) -> Result<String, PluginError> {
    let public_bytes = signing_key.verifying_key().to_bytes();
    for key in trusted_keys {
        let Ok(decoded) = hex::decode(key.public_key_hex.trim()) else {
            continue;
        };
        if decoded.len() == public_bytes.len() && decoded.as_slice() == public_bytes.as_slice() {
            return Ok(key.id.clone());
        }
    }
    Err(PluginError::UnknownSigner(
        "the provided signing key does not match any trusted key".into(),
    ))
}

fn read_enabled_state(dir: &Path) -> Result<EnabledState, PluginError> {
    let path = dir.join(ENABLED_FILE);
    match read_file_bounded(&path, MAX_ENABLED_STATE_BYTES) {
        Ok(bytes) => serde_json::from_slice(&bytes).map_err(|error| {
            PluginError::InvalidManifest(format!("enabled.json is not valid JSON: {error}"))
        }),
        Err(PluginError::Io(_)) if !path.exists() => Ok(EnabledState::default()),
        Err(error) => Err(error),
    }
}

fn write_enabled_state(dir: &Path, state: EnabledState) -> Result<(), PluginError> {
    let serialized = serde_json::to_string_pretty(&state)
        .map_err(|error| PluginError::Json(error.to_string()))?;
    let temp_path = dir.join(format!("{ENABLED_FILE}.tmp"));
    std::fs::write(&temp_path, format!("{serialized}\n")).map_err(|error| {
        PluginError::Io(format!("cannot write {}: {error}", temp_path.display()))
    })?;
    let final_path = dir.join(ENABLED_FILE);
    std::fs::rename(&temp_path, &final_path).map_err(|error| {
        let _ = std::fs::remove_file(&temp_path);
        PluginError::Io(format!("cannot write {}: {error}", final_path.display()))
    })
}

fn write_staging_plugin(
    staging: &Path,
    manifest: &PluginManifest,
    entry_bytes: &[u8],
    state: EnabledState,
) -> Result<(), PluginError> {
    validate_entry_name(&manifest.entry)?;
    std::fs::create_dir_all(staging).map_err(|error| {
        PluginError::Io(format!("cannot create {}: {error}", staging.display()))
    })?;
    let manifest_json = serde_json::to_string_pretty(manifest)
        .map_err(|error| PluginError::Json(error.to_string()))?;
    let manifest_path = staging.join(MANIFEST_FILE);
    std::fs::write(&manifest_path, format!("{manifest_json}\n")).map_err(|error| {
        PluginError::Io(format!("cannot write {}: {error}", manifest_path.display()))
    })?;
    let entry_path = staging.join(&manifest.entry);
    if entry_path.parent() != Some(staging) {
        return Err(PluginError::InvalidManifest(format!(
            "entry {:?} escapes the staging directory",
            manifest.entry
        )));
    }
    std::fs::write(&entry_path, entry_bytes).map_err(|error| {
        PluginError::Io(format!("cannot write {}: {error}", entry_path.display()))
    })?;
    write_enabled_state(staging, state)
}

fn unique_suffix() -> String {
    use std::sync::atomic::{AtomicU64, Ordering};
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let sequence = COUNTER.fetch_add(1, Ordering::Relaxed);
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|duration| duration.as_nanos())
        .unwrap_or(0);
    format!("{}-{nanos}-{sequence}", std::process::id())
}

fn parse_repository_url(raw: &str) -> Result<Url, PluginError> {
    let url = Url::parse(raw.trim()).map_err(|error| {
        PluginError::InvalidArgument(format!("invalid repository URL: {error}"))
    })?;
    validate_outbound_url(&url).map_err(|reason| {
        PluginError::InvalidArgument(format!("invalid repository URL: {reason}"))
    })?;
    Ok(url)
}

fn resolve_repository_bundle_url(index_url: &Url, raw: &str) -> Result<Url, PluginError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(PluginError::InvalidRepository(
            "repository plugin entry has an empty url".into(),
        ));
    }
    let resolved = index_url.join(trimmed).map_err(|error| {
        PluginError::InvalidRepository(format!("invalid plugin bundle URL: {error}"))
    })?;
    validate_outbound_url(&resolved).map_err(|reason| {
        PluginError::InvalidRepository(format!("invalid plugin bundle URL: {reason}"))
    })?;
    Ok(resolved)
}

fn validate_repository_entry(entry: &RepositoryPluginEntry) -> Result<(), PluginError> {
    if !is_valid_slug(&entry.id) {
        return Err(PluginError::InvalidRepository(format!(
            "plugin id {:?} is not a valid slug",
            entry.id
        )));
    }
    if entry.version.is_empty() || entry.version.len() > 64 {
        return Err(PluginError::InvalidRepository(format!(
            "plugin {} has an invalid version",
            entry.id
        )));
    }
    let sha = entry.sha256.trim();
    if sha.len() != 64 || !sha.bytes().all(|byte| byte.is_ascii_hexdigit()) {
        return Err(PluginError::InvalidRepository(format!(
            "plugin {} has an invalid sha256",
            entry.id
        )));
    }
    if entry.url.trim().is_empty() {
        return Err(PluginError::InvalidRepository(format!(
            "plugin {} has an empty url",
            entry.id
        )));
    }
    if entry.signer.is_empty() || entry.signer.len() > 64 {
        return Err(PluginError::InvalidRepository(format!(
            "plugin {} has an invalid signer id",
            entry.id
        )));
    }
    let signature = entry.signature.trim();
    if signature.len() != 128 || !signature.bytes().all(|byte| byte.is_ascii_hexdigit()) {
        return Err(PluginError::InvalidRepository(format!(
            "plugin {} has an invalid signature",
            entry.id
        )));
    }
    Ok(())
}

async fn fetch_repository_bytes(
    network: &NetworkClient,
    url: Url,
    max_bytes: usize,
) -> Result<Vec<u8>, PluginError> {
    let display = network::redacted_url(url.as_str());
    let request =
        async {
            let mut response = network
                .get_with_headers(url.as_str(), &HashMap::new())
                .await
                .map_err(|error| PluginError::Network(format!("{display}: {error}")))?;
            let mut bytes = Vec::new();
            while let Some(chunk) = response.chunk().await.map_err(|error| {
                PluginError::Network(format!("{display}: {}", error.without_url()))
            })? {
                if bytes.len().saturating_add(chunk.len()) > max_bytes {
                    return Err(PluginError::ResponseTooLarge { limit: max_bytes });
                }
                bytes.extend_from_slice(&chunk);
            }
            Ok(bytes)
        };
    match tokio::time::timeout(Duration::from_millis(REPOSITORY_TIMEOUT_MS), request).await {
        Ok(result) => result,
        Err(_) => Err(PluginError::Timeout(format!(
            "repository request to {display} exceeded {REPOSITORY_TIMEOUT_MS} ms"
        ))),
    }
}
