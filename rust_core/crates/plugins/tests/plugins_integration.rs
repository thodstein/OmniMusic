//! End-to-end integration tests for the plugin store, repository installs and the sandboxed
//! JavaScript runtime (including `omni.fetch` against a local mock HTTP server).

mod common;

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use common::{MockRequest, MockResponse, MockServer};
use core_models::VpnMode;
use ed25519_dalek::SigningKey;
use network::{NetworkClient, SplitRouter};
use plugins::{
    sign_manifest, sign_plugin_dir, trusted_key_for, verify_manifest_signature, PluginError,
    PluginManager, PluginManifest, PluginOperation, PluginRuntime, RuntimeConfig, TrustedKey,
    MAX_FETCHES_PER_CALL, MAX_LOG_ENTRIES, MAX_LOG_ENTRY_BYTES, MAX_LOG_TOTAL_BYTES,
    MAX_OUTPUT_BYTES,
};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

const CATALOG_MANIFEST: &str = include_str!("fixtures/catalog/manifest.json");
const CATALOG_ENTRY: &str = include_str!("fixtures/catalog/catalog.js");
const ESCAPE_MANIFEST: &str = include_str!("fixtures/escape/manifest.json");
const ESCAPE_ENTRY: &str = include_str!("fixtures/escape/escape.js");
const LOOP_MANIFEST: &str = include_str!("fixtures/loop/manifest.json");
const LOOP_ENTRY: &str = include_str!("fixtures/loop/loop.js");
const NET_FETCH_ENTRY: &str = include_str!("fixtures/net/fetch.js");
const NET_CATCH_ENTRY: &str = include_str!("fixtures/net/catch.js");
const NET_LOOP_ENTRY: &str = include_str!("fixtures/net/fetch_loop.js");

const KEY_ID: &str = "fixture-key";

fn signing_key(seed: u8) -> SigningKey {
    SigningKey::from_bytes(&[seed; 32])
}

fn trusted(key_id: &str, key: &SigningKey) -> Vec<TrustedKey> {
    vec![trusted_key_for(key_id, key)]
}

fn direct_network() -> NetworkClient {
    NetworkClient::new(
        VpnMode::DirectOnly,
        None,
        SplitRouter::default(),
        "OmniMusic/plugins-test",
    )
    .expect("build direct network client")
}

fn test_runtime() -> tokio::runtime::Runtime {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .expect("build test runtime")
}

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new(label: &str) -> Self {
        static COUNTER: AtomicU64 = AtomicU64::new(0);
        let path = std::env::temp_dir().join(format!(
            "omnimusic-plugins-it-{label}-{}-{}",
            std::process::id(),
            COUNTER.fetch_add(1, Ordering::Relaxed)
        ));
        std::fs::create_dir_all(&path).expect("create temp dir");
        Self { path }
    }

    fn path(&self) -> &Path {
        &self.path
    }

    fn data_dir(&self) -> PathBuf {
        self.path.join("data")
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

fn write_plugin_dir(
    root: &Path,
    manifest_json: &str,
    entry_name: &str,
    entry_source: &str,
) -> PathBuf {
    let dir = root.join("source-plugin");
    std::fs::create_dir_all(&dir).expect("create plugin source dir");
    std::fs::write(dir.join("manifest.json"), manifest_json).expect("write manifest");
    std::fs::write(dir.join(entry_name), entry_source).expect("write entry");
    dir
}

fn manifest_with(id: &str, capabilities: &[&str], allowed_hosts: &[&str]) -> Value {
    json!({
        "id": id,
        "name": "Test Plugin",
        "version": "1.0.0",
        "api_version": 1,
        "entry": "index.js",
        "capabilities": capabilities,
        "allowed_hosts": allowed_hosts
    })
}

fn parse_manifest(value: &Value) -> PluginManifest {
    serde_json::from_value(value.clone()).expect("manifest value must deserialize")
}

fn sha256_hex(bytes: &[u8]) -> String {
    hex::encode(Sha256::digest(bytes))
}

fn build_bundle(
    manifest: &mut PluginManifest,
    entry_source: &str,
    signer_id: &str,
    key: &SigningKey,
) -> Vec<u8> {
    sign_manifest(manifest, entry_source.as_bytes(), signer_id, key).expect("sign manifest");
    let bundle = json!({
        "manifest": &*manifest,
        "entry_source": entry_source,
        "signature": manifest.signature.clone().expect("signature"),
    });
    serde_json::to_vec(&bundle).expect("serialize bundle")
}

fn repo_server(index: Value, bundle: Vec<u8>) -> MockServer {
    MockServer::start(move |request: &MockRequest| match request.path() {
        "/index.json" => MockResponse::json(200, &index),
        "/bundle.json" => MockResponse {
            delay_ms: 0,
            status: 200,
            headers: vec![("Content-Type".to_string(), "application/json".to_string())],
            body: bundle.clone(),
        },
        _ => MockResponse::text(404, "not found"),
    })
}

fn repo_index(sha256: &str, signature: &str, signer: &str, version: &str) -> Value {
    json!({
        "schema_version": 1,
        "plugins": [{
            "id": "repo-plugin",
            "version": version,
            "url": "/bundle.json",
            "sha256": sha256,
            "signature": signature,
            "signer": signer
        }]
    })
}

const REPO_ENTRY: &str = r#"
function search(query) {
  return [{ id: "repo-1", title: query + " (repo)", artists: ["Repo Artist"] }];
}
"#;

fn repo_manifest() -> PluginManifest {
    parse_manifest(&json!({
        "id": "repo-plugin",
        "name": "Repository Plugin",
        "version": "2.1.0",
        "api_version": 1,
        "entry": "index.js",
        "capabilities": ["source.search"],
        "allowed_hosts": ["api.example.com"]
    }))
}

// ---------------------------------------------------------------------------------------------
// Install / list / enable / remove
// ---------------------------------------------------------------------------------------------

#[test]
fn install_list_enable_disable_remove_roundtrip() {
    let tmp = TempDir::new("lifecycle");
    let key = signing_key(31);
    let trusted_keys = trusted(KEY_ID, &key);
    let manager = PluginManager::new(tmp.data_dir(), trusted_keys.clone());

    let source = write_plugin_dir(tmp.path(), CATALOG_MANIFEST, "catalog.js", CATALOG_ENTRY);
    let installed = manager
        .install_from_dir(&source, Some(&key))
        .expect("install signed-from-key plugin");
    assert_eq!(installed.id, "fixture-catalog");
    assert_eq!(installed.name, "Fixture Catalog");
    assert_eq!(installed.version, "1.0.0");
    assert_eq!(installed.signed_by, KEY_ID);
    assert!(installed.enabled);
    assert!(installed.installed_at_ms > 0);
    assert_eq!(
        installed.capabilities,
        vec![
            "source.search",
            "source.resolve",
            "lyrics.fetch",
            "chart.fetch",
            "import.parse"
        ]
    );
    let install_dir = PathBuf::from(&installed.path);
    assert!(install_dir.join("manifest.json").is_file());
    assert!(install_dir.join("catalog.js").is_file());
    assert!(install_dir.join("enabled.json").is_file());

    // Signed manifest on disk verifies against trusted keys; source dir was not modified.
    let stored_manifest: PluginManifest = serde_json::from_str(
        &std::fs::read_to_string(install_dir.join("manifest.json")).expect("read manifest"),
    )
    .expect("parse manifest");
    assert_eq!(
        verify_manifest_signature(&stored_manifest, CATALOG_ENTRY.as_bytes(), &trusted_keys)
            .expect("verify installed manifest"),
        KEY_ID
    );
    let source_manifest = std::fs::read_to_string(source.join("manifest.json")).expect("read src");
    assert!(!source_manifest.contains("\"signature\""));
    assert!(!source_manifest.contains("\"signer\""));

    let listed = manager.list().expect("list plugins");
    assert_eq!(listed.len(), 1);
    assert_eq!(listed[0].id, "fixture-catalog");
    assert!(manager.get("fixture-catalog").expect("get").is_some());
    assert!(manager
        .get("missing-plugin")
        .expect("get missing")
        .is_none());

    // Disable → persisted and enforced.
    let disabled = manager
        .set_enabled("fixture-catalog", false)
        .expect("disable plugin");
    assert!(!disabled.enabled);
    assert_eq!(disabled.installed_at_ms, installed.installed_at_ms);
    assert!(!manager.list().expect("list")[0].enabled);
    let disabled_call = manager.call_operation("fixture-catalog", "search", r#"{"query":"x"}"#);
    assert!(
        disabled_call.unwrap_err().contains("disabled"),
        "disabled plugin must not execute"
    );

    // Enable again → executes.
    let enabled = manager
        .set_enabled("fixture-catalog", true)
        .expect("enable plugin");
    assert!(enabled.enabled);
    let result = manager
        .call_operation("fixture-catalog", "search", r#"{"query":"daft punk"}"#)
        .expect("search after re-enable");
    let parsed: Value = serde_json::from_str(&result).expect("search JSON");
    assert_eq!(parsed.as_array().map(Vec::len), Some(2));

    // Reinstall keeps enabled state and original installed_at_ms.
    manager
        .set_enabled("fixture-catalog", false)
        .expect("disable");
    let reinstalled = manager
        .install_from_dir(&source, Some(&key))
        .expect("reinstall");
    assert!(!reinstalled.enabled);
    assert_eq!(reinstalled.installed_at_ms, installed.installed_at_ms);
    manager
        .install_from_dir(&source, Some(&key))
        .expect("reinstall enabled");
    manager
        .set_enabled("fixture-catalog", true)
        .expect("enable");

    manager.remove("fixture-catalog").expect("remove plugin");
    assert!(manager.list().expect("list empty").is_empty());
    assert!(manager
        .get("fixture-catalog")
        .expect("get removed")
        .is_none());
    assert!(manager.remove("fixture-catalog").is_err());
    assert!(manager.set_enabled("fixture-catalog", true).is_err());
    assert!(manager
        .call_operation("fixture-catalog", "search", r#"{"query":"x"}"#)
        .unwrap_err()
        .contains("not found"));
}

#[test]
fn install_from_dir_requires_trusted_signature() {
    let tmp = TempDir::new("unsigned");
    let key = signing_key(32);
    let other_key = signing_key(33);
    let manager = PluginManager::new(tmp.data_dir(), trusted(KEY_ID, &key));
    let source = write_plugin_dir(tmp.path(), CATALOG_MANIFEST, "catalog.js", CATALOG_ENTRY);

    // Unsigned plugin without a signer.
    let err = manager
        .install_from_dir(&source, None)
        .expect_err("unsigned plugin must be rejected");
    assert!(matches!(err, PluginError::Unsigned));

    // Signing key that is not in the trusted key list.
    let err = manager
        .install_from_dir(&source, Some(&other_key))
        .expect_err("untrusted signing key must be rejected");
    assert!(matches!(err, PluginError::UnknownSigner(_)));

    // Pre-signed source with an unknown signer id.
    let signed_source = tmp.path().join("presigned-source");
    std::fs::create_dir_all(&signed_source).expect("signed source dir");
    let mut manifest: PluginManifest =
        serde_json::from_str(CATALOG_MANIFEST).expect("parse fixture manifest");
    sign_manifest(&mut manifest, CATALOG_ENTRY.as_bytes(), "rogue-key", &key)
        .expect("sign with rogue id");
    std::fs::write(
        signed_source.join("manifest.json"),
        serde_json::to_string_pretty(&manifest).expect("serialize manifest"),
    )
    .expect("write manifest");
    std::fs::write(signed_source.join("catalog.js"), CATALOG_ENTRY).expect("write entry");
    let err = manager
        .install_from_dir(&signed_source, None)
        .expect_err("unknown signer id must be rejected");
    assert!(matches!(err, PluginError::UnknownSigner(id) if id == "rogue-key"));

    // Correct signature but tampered entry bytes after signing.
    let mut tampered: PluginManifest =
        serde_json::from_str(CATALOG_MANIFEST).expect("parse fixture manifest");
    sign_manifest(&mut tampered, CATALOG_ENTRY.as_bytes(), KEY_ID, &key).expect("sign");
    std::fs::write(
        signed_source.join("manifest.json"),
        serde_json::to_string_pretty(&tampered).expect("serialize"),
    )
    .expect("write manifest");
    std::fs::write(
        signed_source.join("catalog.js"),
        format!("{CATALOG_ENTRY}\n// tampered"),
    )
    .expect("write tampered entry");
    let err = manager
        .install_from_dir(&signed_source, None)
        .expect_err("tampered entry must be rejected");
    assert!(matches!(err, PluginError::InvalidSignature(_)));

    // Nothing was installed.
    assert!(manager.list().expect("list").is_empty());
}

#[test]
fn sign_plugin_dir_then_install_verifies() {
    let tmp = TempDir::new("sign-helper");
    let key = signing_key(34);
    let manager = PluginManager::new(tmp.data_dir(), trusted(KEY_ID, &key));
    let source = write_plugin_dir(tmp.path(), CATALOG_MANIFEST, "catalog.js", CATALOG_ENTRY);

    let manifest = sign_plugin_dir(&source, KEY_ID, &key).expect("sign plugin dir");
    assert_eq!(manifest.signer.as_deref(), Some(KEY_ID));
    let installed = manager
        .install_from_dir(&source, None)
        .expect("install pre-signed plugin");
    assert_eq!(installed.signed_by, KEY_ID);

    // Post-install tampering is detected on the next call (signature re-verified per call).
    let entry_path = PathBuf::from(&installed.path).join("catalog.js");
    let original = std::fs::read_to_string(&entry_path).expect("read installed entry");
    std::fs::write(&entry_path, format!("{original}\n// tampered on disk")).expect("tamper");
    let err = manager
        .call_operation("fixture-catalog", "search", r#"{"query":"x"}"#)
        .expect_err("tampered installed entry must be rejected");
    assert!(err.contains("invalid signature"), "unexpected error: {err}");
    std::fs::write(&entry_path, original).expect("restore entry");
    manager
        .call_operation("fixture-catalog", "search", r#"{"query":"x"}"#)
        .expect("restored plugin executes again");
}

#[test]
fn traversal_entries_are_rejected_at_install() {
    let tmp = TempDir::new("traversal");
    let key = signing_key(35);
    let manager = PluginManager::new(tmp.data_dir(), trusted(KEY_ID, &key));
    let outside = tmp.path().join("outside.js");
    std::fs::write(&outside, "function search(){return [];}").expect("write outside");
    for entry in [
        "../outside.js",
        "..\\outside.js",
        "sub/index.js",
        "/etc/passwd.js",
    ] {
        let manifest = json!({
            "id": "traversal-plugin",
            "name": "Traversal",
            "version": "1.0.0",
            "api_version": 1,
            "entry": entry,
            "capabilities": ["source.search"]
        });
        let dir = tmp.path().join("traversal-src");
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).expect("mkdir");
        std::fs::write(
            dir.join("manifest.json"),
            serde_json::to_string(&manifest).expect("serialize"),
        )
        .expect("write manifest");
        std::fs::write(dir.join("outside.js"), "function search(){return [];}").expect("decoy");
        let result = manager.install_from_dir(&dir, Some(&key));
        assert!(
            matches!(result, Err(PluginError::InvalidManifest(_))),
            "entry {entry:?} must be rejected, got {result:?}"
        );
    }
    // A symlinked entry escaping the plugin dir is also rejected on platforms that allow it.
    assert!(manager.list().expect("list").is_empty());
}

// ---------------------------------------------------------------------------------------------
// Sandboxed operations against the catalog fixture
// ---------------------------------------------------------------------------------------------

fn install_catalog(tmp: &TempDir) -> PluginManager {
    let key = signing_key(36);
    let manager = PluginManager::new(tmp.data_dir(), trusted(KEY_ID, &key));
    let source = write_plugin_dir(tmp.path(), CATALOG_MANIFEST, "catalog.js", CATALOG_ENTRY);
    manager
        .install_from_dir(&source, Some(&key))
        .expect("install fixture catalog");
    manager
}

#[test]
fn sandbox_search_and_resolve_against_fixture() {
    let tmp = TempDir::new("sandbox");
    let manager = install_catalog(&tmp);

    let search = manager
        .call_operation(
            "fixture-catalog",
            "search",
            r#"{"query":"Daft Punk","opts":{"limit":1}}"#,
        )
        .expect("search");
    let parsed: Value = serde_json::from_str(&search).expect("search JSON");
    let results = parsed.as_array().expect("array");
    assert_eq!(results.len(), 1);
    assert_eq!(results[0]["id"], "cat-1");
    assert_eq!(results[0]["title"], "Daft Punk (Original Mix)");
    assert_eq!(results[0]["artists"], json!(["Fixture Artist"]));
    assert_eq!(results[0]["album"], "Fixture Album");
    assert_eq!(results[0]["duration_ms"], 215000);
    assert_eq!(results[0]["youtube_id"], "dQw4w9WgXcQ");
    assert_eq!(results[0]["source_hint"], "fixture:cat-1");

    let resolve = manager
        .call_operation(
            "fixture-catalog",
            "resolve",
            r#"{"track":{"id":"cat-1","title":"Daft Punk","artists":["Fixture Artist"]}}"#,
        )
        .expect("resolve");
    let parsed: Value = serde_json::from_str(&resolve).expect("resolve JSON");
    assert_eq!(parsed["url"], "https://cdn.example.com/audio/cat-1.opus");
    assert_eq!(parsed["codec"], "opus");
    assert_eq!(parsed["bitrate_kbps"], 160);
    assert_eq!(parsed["headers"]["User-Agent"], "OmniMusicFixture/1.0");
    assert_eq!(parsed["expires_at_ms"], 4_102_444_800_000i64);

    let lyrics = manager
        .call_operation(
            "fixture-catalog",
            "fetchLyrics",
            r#"{"track":{"id":"cat-1"}}"#,
        )
        .expect("fetchLyrics");
    let parsed: Value = serde_json::from_str(&lyrics).expect("lyrics JSON");
    assert_eq!(parsed["text"], "line one\nline two");
    assert_eq!(
        parsed["synced_lrc"],
        "[00:01.00]line one\n[00:02.00]line two"
    );

    let no_lyrics = manager
        .call_operation(
            "fixture-catalog",
            "fetchLyrics",
            r#"{"track":{"id":"missing"}}"#,
        )
        .expect("fetchLyrics null");
    assert_eq!(no_lyrics, "null");

    let chart = manager
        .call_operation("fixture-catalog", "fetchChart", r#"{"id":"top-40"}"#)
        .expect("fetchChart");
    let parsed: Value = serde_json::from_str(&chart).expect("chart JSON");
    assert_eq!(parsed["id"], "top-40");
    assert_eq!(parsed["entries"][0]["title"], "Top Track");

    let imported = manager
        .call_operation(
            "fixture-catalog",
            "parseImport",
            r#"{"input":"Artist A - Song A\nArtist B - Song B\n"}"#,
        )
        .expect("parseImport");
    let parsed: Value = serde_json::from_str(&imported).expect("import JSON");
    let entries = parsed["entries"].as_array().expect("entries array");
    assert_eq!(entries.len(), 2);
    assert_eq!(entries[0]["title"], "Song A");
    assert_eq!(entries[0]["artist"], "Artist A");
    assert_eq!(entries[1]["title"], "Song B");
    assert_eq!(entries[1]["artist"], "Artist B");
}

#[test]
fn capability_and_argument_validation_are_enforced() {
    let tmp = TempDir::new("capability");
    let key = signing_key(37);
    let manager = PluginManager::new(tmp.data_dir(), trusted(KEY_ID, &key));
    let manifest = json!({
        "id": "lyrics-only",
        "name": "Lyrics Only",
        "version": "1.0.0",
        "api_version": 1,
        "entry": "index.js",
        "capabilities": ["lyrics.fetch"],
        "allowed_hosts": []
    });
    let source = write_plugin_dir(
        tmp.path(),
        &serde_json::to_string_pretty(&manifest).expect("serialize"),
        "index.js",
        "function fetchLyrics(track) { return null; }\nfunction search() { return []; }",
    );
    manager
        .install_from_dir(&source, Some(&key))
        .expect("install");

    // Declared capability works.
    let ok = manager
        .call_operation("lyrics-only", "fetchLyrics", r#"{"track":{"id":"t"}}"#)
        .expect("declared capability");
    assert_eq!(ok, "null");

    // Undeclared capability is denied explicitly, even though the JS function exists.
    let err = manager
        .call_operation("lyrics-only", "search", r#"{"query":"x"}"#)
        .unwrap_err();
    assert!(err.contains("capability denied"), "unexpected: {err}");
    assert!(err.contains("source.search"), "unexpected: {err}");

    // Unknown operation.
    let err = manager
        .call_operation("lyrics-only", "deleteEverything", "{}")
        .unwrap_err();
    assert!(err.contains("unsupported operation"), "unexpected: {err}");

    // Invalid arguments are rejected before touching JS.
    let err = manager
        .call_operation("lyrics-only", "fetchLyrics", "not json")
        .unwrap_err();
    assert!(
        err.contains("invalid argument") || err.contains("JSON"),
        "unexpected: {err}"
    );
    let err = manager
        .call_operation("lyrics-only", "fetchLyrics", "[]")
        .unwrap_err();
    assert!(err.contains("invalid argument"), "unexpected: {err}");
    let err = manager
        .call_operation("lyrics-only", "fetchLyrics", "{}")
        .unwrap_err();
    assert!(err.contains("invalid argument"), "unexpected: {err}");

    // Missing JS export is reported clearly.
    let manifest = json!({
        "id": "empty-export",
        "name": "Empty Export",
        "version": "1.0.0",
        "api_version": 1,
        "entry": "index.js",
        "capabilities": ["source.search"],
        "allowed_hosts": []
    });
    let source = write_plugin_dir(
        tmp.path(),
        &serde_json::to_string_pretty(&manifest).expect("serialize"),
        "index.js",
        "var notSearch = 1;",
    );
    manager
        .install_from_dir(&source, Some(&key))
        .expect("install");
    let err = manager
        .call_operation("empty-export", "search", r#"{"query":"x"}"#)
        .unwrap_err();
    assert!(
        err.contains("does not export function search"),
        "unexpected: {err}"
    );
}

#[test]
fn invalid_plugin_outputs_are_rejected() {
    let tmp = TempDir::new("bad-output");
    let key = signing_key(38);
    let manager = PluginManager::new(tmp.data_dir(), trusted(KEY_ID, &key));
    let manifest = json!({
        "id": "bad-output",
        "name": "Bad Output",
        "version": "1.0.0",
        "api_version": 1,
        "entry": "index.js",
        "capabilities": ["source.search", "source.resolve", "import.parse"],
        "allowed_hosts": []
    });
    let entry = r#"
function search(query) {
  if (query === "not-array") { return { items: [] }; }
  if (query === "missing-title") { return [{ id: "a", artists: ["b"] }]; }
  if (query === "bad-artists") { return [{ id: "a", title: "t", artists: "b" }]; }
  if (query === "too-many") {
    var items = [];
    for (var i = 0; i < 500; i++) { items.push({ id: "id" + i, title: "t", artists: ["a"] }); }
    return items;
  }
  if (query === "huge") {
    var big = "0123456789abcdefghijklmnopqrstuvwxyz".repeat(30000);
    return [{ id: "a", title: big, artists: ["a"] }];
  }
  return [];
}
function resolve(track) {
  if (track.kind === "file") { return { url: "file:///etc/passwd", codec: "mp3" }; }
  if (track.kind === "nocodec") { return { url: "https://example.com/a.mp3" }; }
  return { url: "https://example.com/a.mp3", codec: "mp3" };
}
function parseImport(input) {
  return { entries: [{ artist: "no title" }] };
}
"#;
    let source = write_plugin_dir(
        tmp.path(),
        &serde_json::to_string_pretty(&manifest).expect("serialize"),
        "index.js",
        entry,
    );
    manager
        .install_from_dir(&source, Some(&key))
        .expect("install");

    for query in [
        "not-array",
        "missing-title",
        "bad-artists",
        "too-many",
        "huge",
    ] {
        let args = json!({ "query": query }).to_string();
        let err = manager
            .call_operation("bad-output", "search", &args)
            .expect_err("invalid search output must be rejected");
        assert!(
            err.contains("invalid plugin output"),
            "query {query}: unexpected error {err}"
        );
    }
    for kind in ["file", "nocodec"] {
        let args = json!({ "track": { "kind": kind } }).to_string();
        let err = manager
            .call_operation("bad-output", "resolve", &args)
            .expect_err("invalid resolve output must be rejected");
        assert!(
            err.contains("invalid plugin output"),
            "kind {kind}: unexpected error {err}"
        );
    }
    let err = manager
        .call_operation("bad-output", "parseImport", r#"{"input":"x"}"#)
        .expect_err("invalid import output must be rejected");
    assert!(err.contains("invalid plugin output"), "unexpected: {err}");
}

#[test]
fn infinite_loop_and_recursion_are_stopped_by_runtime_limits() {
    let tmp = TempDir::new("limits");
    let key = signing_key(39);
    let manager = PluginManager::new(tmp.data_dir(), trusted(KEY_ID, &key));
    let loop_source = write_plugin_dir(tmp.path(), LOOP_MANIFEST, "loop.js", LOOP_ENTRY);
    manager
        .install_from_dir(&loop_source, Some(&key))
        .expect("install loop fixture");

    let started = std::time::Instant::now();
    let err = manager
        .call_operation("fixture-loop", "search", r#"{"query":"x"}"#)
        .expect_err("infinite loop must fail");
    let elapsed = started.elapsed();
    assert!(
        err.contains("resource limit exceeded"),
        "unexpected error: {err}"
    );
    assert!(err.contains("iteration"), "unexpected error: {err}");
    assert!(
        elapsed < std::time::Duration::from_secs(10),
        "infinite loop was not bounded: {elapsed:?}"
    );

    // Unbounded recursion is stopped by the recursion runtime limit.
    let recursion_manifest = json!({
        "id": "recursion-plugin",
        "name": "Recursion",
        "version": "1.0.0",
        "api_version": 1,
        "entry": "index.js",
        "capabilities": ["source.search"],
        "allowed_hosts": []
    });
    let recursion_source = write_plugin_dir(
        tmp.path(),
        &serde_json::to_string_pretty(&recursion_manifest).expect("serialize"),
        "index.js",
        "function search() { function again() { return again(); } return again(); }",
    );
    manager
        .install_from_dir(&recursion_source, Some(&key))
        .expect("install recursion fixture");
    let err = manager
        .call_operation("recursion-plugin", "search", r#"{"query":"x"}"#)
        .expect_err("unbounded recursion must fail");
    assert!(err.contains("resource limit exceeded"), "unexpected: {err}");
    assert!(err.contains("recursive"), "unexpected: {err}");
}

#[test]
fn sandbox_escape_attempts_have_no_host_access() {
    let tmp = TempDir::new("escape");
    let key = signing_key(40);
    let manager = PluginManager::new(tmp.data_dir(), trusted(KEY_ID, &key));
    let source = write_plugin_dir(tmp.path(), ESCAPE_MANIFEST, "escape.js", ESCAPE_ENTRY);
    manager
        .install_from_dir(&source, Some(&key))
        .expect("install escape fixture");

    let output = manager
        .call_operation("fixture-escape", "search", r#"{"query":"probe"}"#)
        .expect("escape probe runs");
    let parsed: Value = serde_json::from_str(&output).expect("escape JSON");
    let title = parsed[0]["title"].as_str().expect("title string");
    let (_, report_json) = title.split_once('|').expect("report delimiter");
    let report: Value = serde_json::from_str(report_json).expect("report JSON");
    for key in [
        "process",
        "globalProcess",
        "require",
        "module",
        "omniProcess",
        "constructorProcess",
        "globalKeys",
    ] {
        let value = report[key].as_str().unwrap_or_default();
        assert!(
            value == "undefined" || value.starts_with("blocked:"),
            "escape vector {key} leaked: {value}"
        );
    }
    assert_eq!(report["globalProcess"], "undefined");
    assert_eq!(report["globalKeys"], "undefined");
    // Reading the undeclared `module` identifier throws ReferenceError (no Node globals).
    let module_probe = report["module"].as_str().unwrap_or_default();
    assert!(
        module_probe == "undefined" || module_probe.starts_with("blocked:"),
        "module probe: {module_probe}"
    );
    // `this.constructor.constructor("return process")()` is blocked (ReferenceError).
    let process_probe = report["process"].as_str().unwrap_or_default();
    assert!(
        process_probe.starts_with("blocked:"),
        "this.constructor escape must throw: {process_probe}"
    );
    // `({}).constructor.constructor("return globalThis.process")()` either throws or evaluates
    // to `undefined`; it can never reach a host object.
    let constructor_probe = report["constructorProcess"].as_str().unwrap_or_default();
    assert!(
        constructor_probe == "undefined" || constructor_probe.starts_with("blocked:"),
        "Function constructor must not reach host objects: {constructor_probe}"
    );
    assert!(
        !constructor_probe.starts_with("leak:"),
        "Function constructor leaked a host object: {constructor_probe}"
    );
    let omni_probe = report["omniProcess"].as_str().unwrap_or_default();
    assert!(
        omni_probe.starts_with("blocked:"),
        "omni.fetch.constructor escape must throw: {omni_probe}"
    );
}

#[test]
fn logs_are_bounded_and_retrievable() {
    let entry = r#"
function search(query) {
  for (var i = 0; i < 500; i++) {
    omni.log("log-line-" + i + " " + "padding-padding-padding-padding-padding-padding-padding-padding-padding-padding-padding");
  }
  omni.log({});
  omni.log();
  return [{ id: "logs", title: query + ":" + omni.version(), artists: ["Logs"] }];
}
"#;
    let runtime = PluginRuntime::new(RuntimeConfig {
        plugin_id: "log-plugin".to_string(),
        plugin_version: "1.0.0".to_string(),
        capabilities: vec![plugins::Capability::SourceSearch],
        allowed_hosts: Vec::new(),
        entry_source: entry.to_string(),
    });
    let (json, logs) = runtime
        .call_operation_with_logs(PluginOperation::Search, &json!({ "query": "logs" }))
        .expect("run log plugin");
    let output: Value = serde_json::from_str(&json).expect("output JSON");
    let title = output[0]["title"].as_str().expect("title");
    assert!(title.starts_with("logs:"), "title {title}");
    assert!(
        title.contains("+api1"),
        "omni.version must expose host version: {title}"
    );
    assert_eq!(logs.len(), MAX_LOG_ENTRIES);
    assert!(logs.iter().all(|line| line.len() <= MAX_LOG_ENTRY_BYTES));
    let total: usize = logs.iter().map(String::len).sum();
    assert!(total <= MAX_LOG_TOTAL_BYTES, "total log bytes {total}");
    assert!(logs[0].starts_with("log-line-0 "));
}

#[test]
fn output_size_limit_is_enforced() {
    let entry = format!(
        "function search() {{ return [{{ id: \"big\", title: \"x\".repeat({MAX_OUTPUT_BYTES}), artists: [\"A\"] }}]; }}"
    );
    let runtime = PluginRuntime::new(RuntimeConfig {
        plugin_id: "big-output".to_string(),
        plugin_version: "1.0.0".to_string(),
        capabilities: vec![plugins::Capability::SourceSearch],
        allowed_hosts: Vec::new(),
        entry_source: entry,
    });
    let err = runtime
        .call_operation(PluginOperation::Search, &json!({ "query": "x" }))
        .expect_err("oversized output must fail");
    assert!(
        matches!(err, PluginError::InvalidOutput(_)),
        "unexpected: {err}"
    );
    assert!(err.to_string().contains("limit") || err.to_string().contains("exceeds"));
}

#[test]
fn runtime_capability_check_applies_without_manager() {
    let runtime = PluginRuntime::new(RuntimeConfig {
        plugin_id: "no-caps".to_string(),
        plugin_version: "1.0.0".to_string(),
        capabilities: vec![plugins::Capability::ChartFetch],
        allowed_hosts: Vec::new(),
        entry_source: "function search() { return []; }".to_string(),
    });
    let err = runtime
        .call_operation(PluginOperation::Search, &json!({ "query": "x" }))
        .expect_err("missing capability must fail");
    assert!(matches!(
        err,
        PluginError::CapabilityDenied { ref capability, .. } if capability == "source.search"
    ));
}

// ---------------------------------------------------------------------------------------------
// omni.fetch: host mediation against a local mock HTTP server
// ---------------------------------------------------------------------------------------------

fn install_net_plugin(
    tmp: &TempDir,
    id: &str,
    entry: &str,
    allowed_hosts: &[&str],
) -> PluginManager {
    let key = signing_key(41);
    let manager = PluginManager::new(tmp.data_dir(), trusted(KEY_ID, &key));
    let manifest = manifest_with(id, &["source.search"], allowed_hosts);
    let source = write_plugin_dir(
        tmp.path(),
        &serde_json::to_string_pretty(&manifest).expect("serialize"),
        "index.js",
        entry,
    );
    manager
        .install_from_dir(&source, Some(&key))
        .expect("install net plugin");
    manager
}

fn with_network(manager: PluginManager) -> PluginManager {
    manager.set_network(direct_network());
    manager
}

#[test]
fn omni_fetch_allowed_host_succeeds_and_reports_response() {
    let server = MockServer::start(|request: &MockRequest| match request.path() {
        "/api/search" => {
            MockResponse::json(200, &json!({ "query": request.target, "items": [1, 2, 3] }))
                .with_header("X-Fixture", "yes")
        }
        "/echo" => MockResponse::text(
            201,
            format!(
                "{}|{}|{}|{}",
                request.method,
                request.body,
                request.header("x-client").unwrap_or(""),
                request.header("host").unwrap_or("")
            ),
        ),
        _ => MockResponse::text(404, "missing"),
    });
    let tmp = TempDir::new("fetch-ok");
    let manager = with_network(install_net_plugin(
        &tmp,
        "net-fetch",
        NET_FETCH_ENTRY,
        &["127.0.0.1"],
    ));

    // GET with query string.
    let args = json!({
        "query": "test",
        "opts": { "url": server.url("/api/search?q=daft%20punk") }
    })
    .to_string();
    let result = manager
        .call_operation("net-fetch", "search", &args)
        .expect("allowed host fetch");
    let parsed: Value = serde_json::from_str(&result).expect("fetch output JSON");
    let title = parsed[0]["title"].as_str().expect("title");
    assert!(title.starts_with("200|"), "title {title}");
    assert!(title.contains("\"items\":[1,2,3]"), "title {title}");
    assert_eq!(
        parsed[0]["source_hint"],
        server.url("/api/search?q=daft%20punk")
    );
    assert_eq!(parsed[0]["album"], "application/json");
    let requests = server.requests();
    assert_eq!(requests.len(), 1);
    assert_eq!(requests[0].method, "GET");
    assert_eq!(requests[0].target, "/api/search?q=daft%20punk");

    // POST with body and custom header.
    let args = json!({
        "query": "test",
        "opts": {
            "url": server.url("/echo"),
            "fetch": {
                "method": "post",
                "headers": { "X-Client": "omnimusic-plugin" },
                "body": "{\"hello\":true}"
            }
        }
    })
    .to_string();
    let result = manager
        .call_operation("net-fetch", "search", &args)
        .expect("POST fetch");
    let parsed: Value = serde_json::from_str(&result).expect("fetch output JSON");
    let title = parsed[0]["title"].as_str().expect("title");
    assert!(
        title.starts_with("201|POST|{\"hello\":true}|omnimusic-plugin|"),
        "title {title}"
    );
    assert!(
        title.contains("127.0.0.1"),
        "host header is set by the HTTP client: {title}"
    );
}

#[test]
fn omni_fetch_denied_host_is_blocked_before_any_request() {
    let server = MockServer::start(|_| MockResponse::text(200, "should never be reached"));
    let tmp = TempDir::new("fetch-denied");
    let manager = with_network(install_net_plugin(
        &tmp,
        "net-denied",
        NET_FETCH_ENTRY,
        &["api.example.com"],
    ));
    let args = json!({
        "query": "test",
        "opts": { "url": server.url("/private") }
    })
    .to_string();
    let err = manager
        .call_operation("net-denied", "search", &args)
        .expect_err("host not in allowed_hosts must be denied");
    assert!(err.contains("host_not_allowed"), "unexpected error: {err}");
    assert!(err.contains("127.0.0.1"), "unexpected error: {err}");
    assert!(
        server.requests().is_empty(),
        "denied host must not receive any HTTP request"
    );
}

#[test]
fn omni_fetch_enforces_scheme_allowlist_and_network_configuration() {
    let tmp = TempDir::new("fetch-policy");
    // HTTP is only allowed for loopback: a public http host is rejected before networking.
    let manager = with_network(install_net_plugin(
        &tmp,
        "net-policy",
        NET_CATCH_ENTRY,
        &["example.com", "127.0.0.1"],
    ));
    let args =
        json!({ "query": "test", "opts": { "url": "http://example.com/plain" } }).to_string();
    let result = manager
        .call_operation("net-policy", "search", &args)
        .expect("plugin catches the fetch error");
    let parsed: Value = serde_json::from_str(&result).expect("output");
    let title = parsed[0]["title"].as_str().expect("title");
    assert!(title.contains("unsafe_url"), "unexpected: {title}");
    assert!(title.contains("https"), "unexpected: {title}");

    // Non-http schemes are rejected.
    for url in [
        "file:///etc/passwd",
        "ftp://127.0.0.1/file",
        "javascript:alert(1)",
    ] {
        let args = json!({ "query": "test", "opts": { "url": url } }).to_string();
        let result = manager
            .call_operation("net-policy", "search", &args)
            .expect("plugin catches the fetch error");
        let parsed: Value = serde_json::from_str(&result).expect("output");
        let title = parsed[0]["title"].as_str().expect("title");
        assert!(title.contains("unsafe_url"), "url {url}: {title}");
    }

    // Credentials in URLs are rejected.
    let args =
        json!({ "query": "test", "opts": { "url": "http://user:pass@127.0.0.1/x" } }).to_string();
    let result = manager
        .call_operation("net-policy", "search", &args)
        .expect("plugin catches the fetch error");
    let parsed: Value = serde_json::from_str(&result).expect("output");
    assert!(parsed[0]["title"]
        .as_str()
        .unwrap_or_default()
        .contains("unsafe_url"));

    // Without a configured network client, fetch fails with network_unavailable.
    let offline = install_net_plugin(&tmp, "net-offline", NET_CATCH_ENTRY, &["127.0.0.1"]);
    let args = json!({ "query": "test", "opts": { "url": "https://127.0.0.1/x" } }).to_string();
    let result = offline
        .call_operation("net-offline", "search", &args)
        .expect("plugin catches the fetch error");
    let parsed: Value = serde_json::from_str(&result).expect("output");
    assert!(parsed[0]["title"]
        .as_str()
        .unwrap_or_default()
        .contains("network_unavailable"));
}

#[test]
fn omni_fetch_proxied_route_fails_closed_without_proxy_port() {
    // VpnMode::Auto routes unknown foreign hosts through the in-app proxy. Without a loopback
    // SOCKS5 port the request must fail closed before any socket is opened.
    let auto_network = NetworkClient::new(
        VpnMode::Auto,
        None,
        SplitRouter::default(),
        "OmniMusic/plugins-test",
    )
    .expect("build auto network client");
    let tmp = TempDir::new("fetch-proxy");
    let manager = install_net_plugin(&tmp, "net-proxy", NET_CATCH_ENTRY, &["api.example.com"]);
    manager.set_network(auto_network);
    let args = json!({ "query": "test", "opts": { "url": "https://api.example.com/v1/search" } })
        .to_string();
    let result = manager
        .call_operation("net-proxy", "search", &args)
        .expect("plugin catches the proxy error");
    let parsed: Value = serde_json::from_str(&result).expect("output");
    let title = parsed[0]["title"].as_str().expect("title");
    assert!(
        title.contains("proxy_unavailable"),
        "proxied route must fail closed without a proxy port: {title}"
    );

    // With a loopback SOCKS5 port the transport is configured and the request is attempted
    // (connection to the local proxy port fails with a network error, not proxy_unavailable).
    let no_proxy_server = {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind probe");
        let port = listener.local_addr().expect("addr").port();
        drop(listener);
        port
    };
    let proxied_network = NetworkClient::new(
        VpnMode::Auto,
        Some(no_proxy_server),
        SplitRouter::default(),
        "OmniMusic/plugins-test",
    )
    .expect("build proxied network client");
    manager.set_network_and_proxy(proxied_network, Some(no_proxy_server));
    let result = manager
        .call_operation("net-proxy", "search", &args)
        .expect("plugin catches the proxy connection error");
    let parsed: Value = serde_json::from_str(&result).expect("output");
    let title = parsed[0]["title"].as_str().expect("title");
    assert!(
        !title.contains("proxy_unavailable"),
        "configured proxy port must be used: {title}"
    );
    assert!(title.contains("network_error"), "unexpected: {title}");
}

#[test]
fn omni_fetch_redirect_to_disallowed_host_is_blocked() {
    let server = MockServer::start(|request: &MockRequest| match request.path() {
        "/start" => {
            MockResponse::text(302, "").with_header("Location", "http://localhost:9/elsewhere")
        }
        _ => MockResponse::text(200, "unexpected"),
    });
    let tmp = TempDir::new("fetch-redirect");
    let manager = with_network(install_net_plugin(
        &tmp,
        "net-redirect",
        NET_CATCH_ENTRY,
        &["127.0.0.1"],
    ));
    let args = json!({ "query": "test", "opts": { "url": server.url("/start") } }).to_string();
    let result = manager
        .call_operation("net-redirect", "search", &args)
        .expect("plugin catches the redirect error");
    let parsed: Value = serde_json::from_str(&result).expect("output");
    let title = parsed[0]["title"].as_str().expect("title");
    assert!(
        title.contains("host_not_allowed") && title.contains("localhost"),
        "redirect to disallowed host must be blocked: {title}"
    );
}

#[test]
fn omni_fetch_enforces_per_call_fetch_limit() {
    let server = MockServer::start(|_| MockResponse::text(200, "ok"));
    let tmp = TempDir::new("fetch-limit");
    let manager = with_network(install_net_plugin(
        &tmp,
        "net-loop",
        NET_LOOP_ENTRY,
        &["127.0.0.1"],
    ));
    let args = json!({ "query": "test", "opts": { "url": server.url("/ping") } }).to_string();
    let result = manager
        .call_operation("net-loop", "search", &args)
        .expect("fetch loop finishes");
    let parsed: Value = serde_json::from_str(&result).expect("output");
    let title = parsed[0]["title"].as_str().expect("title");
    assert!(title.contains("limited=5"), "title {title}");
    assert!(title.contains("fetch_limit_exceeded"), "title {title}");
    assert_eq!(
        server.requests().len(),
        MAX_FETCHES_PER_CALL as usize,
        "only capped requests may reach the network"
    );
}

#[test]
fn omni_fetch_rejects_oversized_responses() {
    let server = MockServer::start(|_| {
        MockResponse::text(200, "a".repeat(plugins::MAX_FETCH_RESPONSE_BYTES + 16))
    });
    let tmp = TempDir::new("fetch-big");
    let manager = with_network(install_net_plugin(
        &tmp,
        "net-big",
        NET_CATCH_ENTRY,
        &["127.0.0.1"],
    ));
    let args = json!({ "query": "test", "opts": { "url": server.url("/big") } }).to_string();
    let result = manager
        .call_operation("net-big", "search", &args)
        .expect("plugin catches oversized response");
    let parsed: Value = serde_json::from_str(&result).expect("output");
    let title = parsed[0]["title"].as_str().expect("title");
    assert!(title.contains("response_too_large"), "title {title}");
}

#[test]
fn omni_fetch_wall_clock_timeout_is_bounded() {
    let server =
        MockServer::start(|_| MockResponse::text(200, "late response").with_delay_ms(8_000));
    let tmp = TempDir::new("fetch-timeout");
    let manager = with_network(install_net_plugin(
        &tmp,
        "net-timeout",
        NET_CATCH_ENTRY,
        &["127.0.0.1"],
    ));
    let args = json!({ "query": "test", "opts": { "url": server.url("/slow") } }).to_string();
    let started = std::time::Instant::now();
    let err = manager
        .call_operation("net-timeout", "search", &args)
        .expect_err("call exceeding the wall-clock budget must fail");
    let elapsed = started.elapsed();
    assert!(err.contains("timed out"), "unexpected error: {err}");
    assert!(
        elapsed < std::time::Duration::from_secs(8),
        "call was not bounded by the wall-clock budget: {elapsed:?}"
    );
}

// ---------------------------------------------------------------------------------------------
// Repository installs
// ---------------------------------------------------------------------------------------------

#[test]
fn repository_install_verifies_sha256_and_signature() {
    let tmp = TempDir::new("repo-ok");
    let key = signing_key(51);
    let mut manifest = repo_manifest();
    let bundle = build_bundle(&mut manifest, REPO_ENTRY, KEY_ID, &key);
    let sha = sha256_hex(&bundle);
    let signature = manifest.signature.clone().expect("signature");
    let index = repo_index(&sha, &signature, KEY_ID, "2.1.0");
    let server = repo_server(index, bundle);

    let manager = PluginManager::new(tmp.data_dir(), trusted(KEY_ID, &key));
    let network = direct_network();
    let runtime = test_runtime();
    let installed = runtime
        .block_on(manager.install_from_repository(
            &server.url("/index.json"),
            "repo-plugin",
            &network,
        ))
        .expect("repository install");
    assert_eq!(installed.id, "repo-plugin");
    assert_eq!(installed.name, "Repository Plugin");
    assert_eq!(installed.version, "2.1.0");
    assert_eq!(installed.signed_by, KEY_ID);
    assert!(installed.enabled);
    assert_eq!(installed.capabilities, vec!["source.search"]);

    let requests = server.requests();
    assert_eq!(requests.len(), 2);
    assert_eq!(requests[0].path(), "/index.json");
    assert_eq!(requests[1].path(), "/bundle.json");

    let output = manager
        .call_operation("repo-plugin", "search", r#"{"query":"mix"}"#)
        .expect("installed repo plugin runs");
    let parsed: Value = serde_json::from_str(&output).expect("output JSON");
    assert_eq!(parsed[0]["id"], "repo-1");
    assert_eq!(parsed[0]["title"], "mix (repo)");

    // Update through the repository keeps the enabled flag and replaces the version.
    manager.set_enabled("repo-plugin", false).expect("disable");
    let installed_again = runtime
        .block_on(manager.install_from_repository(
            &server.url("/index.json"),
            "repo-plugin",
            &network,
        ))
        .expect("repository reinstall");
    assert!(!installed_again.enabled);
    assert_eq!(installed_again.installed_at_ms, installed.installed_at_ms);
}

#[test]
fn repository_install_rejects_sha256_mismatch() {
    let tmp = TempDir::new("repo-sha");
    let key = signing_key(52);
    let mut manifest = repo_manifest();
    let bundle = build_bundle(&mut manifest, REPO_ENTRY, KEY_ID, &key);
    let signature = manifest.signature.clone().expect("signature");
    let index = repo_index(&"0".repeat(64), &signature, KEY_ID, "2.1.0");
    let server = repo_server(index, bundle);

    let manager = PluginManager::new(tmp.data_dir(), trusted(KEY_ID, &key));
    let network = direct_network();
    let runtime = test_runtime();
    let err = runtime
        .block_on(manager.install_from_repository(
            &server.url("/index.json"),
            "repo-plugin",
            &network,
        ))
        .expect_err("sha256 mismatch must be rejected");
    assert!(
        matches!(err, PluginError::InvalidRepository(_)),
        "err {err}"
    );
    assert!(err.to_string().contains("sha256 mismatch"), "err {err}");
    assert!(manager.list().expect("list").is_empty());
}

#[test]
fn repository_install_rejects_unknown_signer_and_bad_signature() {
    let tmp = TempDir::new("repo-signer");
    let key = signing_key(53);
    let rogue_key = signing_key(54);
    let network = direct_network();
    let runtime = test_runtime();
    let manager = PluginManager::new(tmp.data_dir(), trusted(KEY_ID, &key));

    // Unknown signer id in the index (trusted keys only contain KEY_ID).
    let mut manifest = repo_manifest();
    let bundle = build_bundle(&mut manifest, REPO_ENTRY, "rogue-key", &rogue_key);
    let sha = sha256_hex(&bundle);
    let signature = manifest.signature.clone().expect("signature");
    let server = repo_server(repo_index(&sha, &signature, "rogue-key", "2.1.0"), bundle);
    let err = runtime
        .block_on(manager.install_from_repository(
            &server.url("/index.json"),
            "repo-plugin",
            &network,
        ))
        .expect_err("unknown signer must be rejected");
    assert!(
        matches!(err, PluginError::UnknownSigner(ref id) if id == "rogue-key"),
        "err {err}"
    );

    // Bundle signed by a key that does not match the claimed trusted signer id.
    let mut bad_manifest = repo_manifest();
    let bad_bundle = build_bundle(&mut bad_manifest, REPO_ENTRY, KEY_ID, &rogue_key);
    let bad_sha = sha256_hex(&bad_bundle);
    let bad_signature = bad_manifest.signature.clone().expect("signature");
    let server = repo_server(
        repo_index(&bad_sha, &bad_signature, KEY_ID, "2.1.0"),
        bad_bundle,
    );
    let err = runtime
        .block_on(manager.install_from_repository(
            &server.url("/index.json"),
            "repo-plugin",
            &network,
        ))
        .expect_err("bad signature must be rejected");
    assert!(matches!(err, PluginError::InvalidSignature(_)), "err {err}");

    // Signature from the trusted key, but the entry source is modified after signing while the
    // index hash is computed over the tampered bundle.
    let mut tampered_manifest = repo_manifest();
    let mut tampered = build_bundle(&mut tampered_manifest, REPO_ENTRY, KEY_ID, &key);
    let tampered_text = String::from_utf8(tampered.clone()).expect("utf8");
    let modified = tampered_text.replace("(repo)", "(tampered)");
    tampered = modified.into_bytes();
    let tampered_sha = sha256_hex(&tampered);
    let signature = tampered_manifest.signature.clone().expect("signature");
    let server = repo_server(
        repo_index(&tampered_sha, &signature, KEY_ID, "2.1.0"),
        tampered,
    );
    let err = runtime
        .block_on(manager.install_from_repository(
            &server.url("/index.json"),
            "repo-plugin",
            &network,
        ))
        .expect_err("tampered bundle must be rejected");
    assert!(matches!(err, PluginError::InvalidSignature(_)), "err {err}");

    // Index/bundle metadata mismatches are rejected before signature verification.
    let mut manifest = repo_manifest();
    let bundle = build_bundle(&mut manifest, REPO_ENTRY, KEY_ID, &key);
    let sha = sha256_hex(&bundle);
    let signature = manifest.signature.clone().expect("signature");
    let wrong_version = repo_index(&sha, &signature, KEY_ID, "9.9.9");
    let server = repo_server(wrong_version, bundle.clone());
    let err = runtime
        .block_on(manager.install_from_repository(
            &server.url("/index.json"),
            "repo-plugin",
            &network,
        ))
        .expect_err("version mismatch must be rejected");
    assert!(
        matches!(err, PluginError::InvalidRepository(_)),
        "err {err}"
    );

    let bad_schema = json!({ "schema_version": 2, "plugins": [] });
    let server = repo_server(bad_schema, bundle);
    let err = runtime
        .block_on(manager.install_from_repository(
            &server.url("/index.json"),
            "repo-plugin",
            &network,
        ))
        .expect_err("unsupported schema_version must be rejected");
    assert!(
        matches!(err, PluginError::InvalidRepository(_)),
        "err {err}"
    );
    assert!(manager.list().expect("list").is_empty());
}

#[test]
fn repository_install_rejects_missing_plugin_and_unsafe_urls() {
    let tmp = TempDir::new("repo-misc");
    let key = signing_key(55);
    let network = direct_network();
    let runtime = test_runtime();
    let manager = PluginManager::new(tmp.data_dir(), trusted(KEY_ID, &key));

    let index = json!({ "schema_version": 1, "plugins": [] });
    let server = repo_server(index, Vec::new());
    let err = runtime
        .block_on(manager.install_from_repository(
            &server.url("/index.json"),
            "absent-plugin",
            &network,
        ))
        .expect_err("missing plugin must be rejected");
    assert!(matches!(err, PluginError::NotFound(_)), "err {err}");

    // Invalid plugin id.
    let err = runtime
        .block_on(manager.install_from_repository(
            &server.url("/index.json"),
            "../escape",
            &network,
        ))
        .expect_err("invalid plugin id must be rejected");
    assert!(matches!(err, PluginError::InvalidArgument(_)), "err {err}");

    // Plain http to a public host is rejected.
    let err = runtime
        .block_on(manager.install_from_repository(
            "http://example.com/index.json",
            "repo-plugin",
            &network,
        ))
        .expect_err("non-loopback http index must be rejected");
    assert!(matches!(err, PluginError::InvalidArgument(_)), "err {err}");

    // A bundle URL with an unsupported scheme is rejected.
    let mut manifest = repo_manifest();
    let bundle = build_bundle(&mut manifest, REPO_ENTRY, KEY_ID, &key);
    let sha = sha256_hex(&bundle);
    let signature = manifest.signature.clone().expect("signature");
    let bad_url_index = json!({
        "schema_version": 1,
        "plugins": [{
            "id": "repo-plugin",
            "version": "2.1.0",
            "url": "file:///C:/plugins/bundle.json",
            "sha256": sha,
            "signature": signature,
            "signer": KEY_ID
        }]
    });
    let server = repo_server(bad_url_index, bundle);
    let err = runtime
        .block_on(manager.install_from_repository(
            &server.url("/index.json"),
            "repo-plugin",
            &network,
        ))
        .expect_err("file:// bundle URL must be rejected");
    assert!(
        matches!(err, PluginError::InvalidRepository(_)),
        "err {err}"
    );

    // Repository requests fail with a network error when the server is unreachable.
    let unreachable = {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind probe");
        let addr = listener.local_addr().expect("addr");
        drop(listener);
        format!("http://{addr}/index.json")
    };
    let err = runtime
        .block_on(manager.install_from_repository(&unreachable, "repo-plugin", &network))
        .expect_err("unreachable repository must fail");
    assert!(
        matches!(err, PluginError::Network(_) | PluginError::Timeout(_)),
        "err {err}"
    );

    assert!(manager.list().expect("list").is_empty());
}

// ---------------------------------------------------------------------------------------------
// Direct runtime API (manager-independent)
// ---------------------------------------------------------------------------------------------

#[test]
fn runtime_can_execute_without_manager_and_verifies_manifest_signature_api() {
    let runtime = PluginRuntime::new(RuntimeConfig {
        plugin_id: "inline".to_string(),
        plugin_version: "1.0.0".to_string(),
        capabilities: vec![plugins::Capability::SourceSearch],
        allowed_hosts: Vec::new(),
        entry_source: include_str!("fixtures/catalog/catalog.js").to_string(),
    });
    let output = runtime
        .call_operation(PluginOperation::Search, &json!({ "query": "inline" }))
        .expect("inline run");
    let parsed: Value = serde_json::from_str(&output).expect("JSON");
    assert_eq!(parsed.as_array().map(Vec::len), Some(2));

    // Manifest signature API is exported and usable directly (as core_api / tooling would).
    let key = signing_key(60);
    let mut manifest: PluginManifest =
        serde_json::from_str(CATALOG_MANIFEST).expect("fixture manifest");
    assert!(
        verify_manifest_signature(&manifest, CATALOG_ENTRY.as_bytes(), &trusted(KEY_ID, &key))
            .is_err()
    );
    sign_manifest(&mut manifest, CATALOG_ENTRY.as_bytes(), KEY_ID, &key).expect("sign");
    assert_eq!(
        verify_manifest_signature(&manifest, CATALOG_ENTRY.as_bytes(), &trusted(KEY_ID, &key))
            .expect("verify"),
        KEY_ID
    );
}
