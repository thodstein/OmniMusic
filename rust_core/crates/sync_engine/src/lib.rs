//! Zero-knowledge E2EE synchronization, encrypted backups, WebDAV/GitHub zero-server stores and
//! LAN Connect / Handoff / Jam direct TCP protocol (clock sync for Jam).

pub mod lan;
pub mod tls_pin;

pub use lan::*;
pub use tls_pin::*;

use std::collections::BTreeMap;

use aes_gcm::aead::Aead;
use aes_gcm::{Aes256Gcm, KeyInit as _, Nonce as AesNonce};
use argon2::{Algorithm, Argon2, Params, Version};
use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine;
use chacha20poly1305::{XChaCha20Poly1305, XNonce};
use core_models::{now_ms, EncryptedSnapshot, SyncDocument, SyncKeyMaterial, SyncSession};
use network::NetworkClient;
use rand::rngs::OsRng;
use rand::RngCore;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

const ARGON_MEM_KIB: u32 = 19_456;
const ARGON_ITERS: u32 = 2;
const ARGON_LANES: u32 = 1;
const SNAPSHOT_VERSION: u32 = 1;

/// Derives deterministic Argon2id key material from login + password. The auth hash is what the
/// server sees; the encryption key never leaves the device (store it only in secure storage).
pub fn derive_key_material(username: &str, password: &str) -> Result<SyncKeyMaterial, String> {
    let mut salt_hasher = Sha256::new();
    salt_hasher.update(b"omnimusic-sync-v1:");
    salt_hasher.update(username.trim().to_lowercase().as_bytes());
    let salt_digest = salt_hasher.finalize();
    let salt = &salt_digest[..16];
    let argon = Argon2::new(
        Algorithm::Argon2id,
        Version::V0x13,
        Params::new(ARGON_MEM_KIB, ARGON_ITERS, ARGON_LANES, Some(64))
            .map_err(|e| format!("argon2 params: {e}"))?,
    );
    let mut out = [0u8; 64];
    argon
        .hash_password_into(password.as_bytes(), salt, &mut out)
        .map_err(|e| format!("argon2id failed: {e}"))?;
    Ok(SyncKeyMaterial {
        auth_hash_hex: hex::encode(&out[..32]),
        encryption_key_hex: hex::encode(&out[32..]),
    })
}

fn parse_key(key_hex: &str) -> Result<[u8; 32], String> {
    let bytes = hex::decode(key_hex.trim()).map_err(|e| format!("invalid key hex: {e}"))?;
    if bytes.len() != 32 {
        return Err("encryption key must be 32 bytes".into());
    }
    let mut key = [0u8; 32];
    key.copy_from_slice(&bytes);
    Ok(key)
}

fn random_nonce<const N: usize>() -> [u8; N] {
    let mut nonce = [0u8; N];
    OsRng.fill_bytes(&mut nonce);
    nonce
}

/// Encrypts LWW documents into an XChaCha20-Poly1305 snapshot envelope.
pub fn encrypt_snapshot(
    key_hex: &str,
    documents: &[SyncDocument],
    device_id: &str,
) -> Result<EncryptedSnapshot, String> {
    let key = parse_key(key_hex)?;
    let cipher = XChaCha20Poly1305::new_from_slice(&key).map_err(|e| e.to_string())?;
    let plaintext = serde_json::to_vec(documents).map_err(|e| e.to_string())?;
    let nonce_bytes = random_nonce::<24>();
    let nonce = XNonce::from_slice(&nonce_bytes);
    let ciphertext = cipher
        .encrypt(nonce, plaintext.as_ref())
        .map_err(|e| format!("snapshot encryption failed: {e}"))?;
    Ok(EncryptedSnapshot {
        version: SNAPSHOT_VERSION,
        nonce_hex: hex::encode(nonce_bytes),
        ciphertext_base64: B64.encode(ciphertext),
        created_at_ms: now_ms(),
        device_id: device_id.to_string(),
    })
}

/// Decrypts an XChaCha20-Poly1305 snapshot envelope back into LWW documents.
pub fn decrypt_snapshot(
    key_hex: &str,
    snapshot: &EncryptedSnapshot,
) -> Result<Vec<SyncDocument>, String> {
    if snapshot.version != SNAPSHOT_VERSION {
        return Err(format!("unsupported snapshot version {}", snapshot.version));
    }
    let key = parse_key(key_hex)?;
    let nonce_bytes = hex::decode(snapshot.nonce_hex.trim()).map_err(|e| e.to_string())?;
    if nonce_bytes.len() != 24 {
        return Err("snapshot nonce must be 24 bytes".into());
    }
    let ciphertext = B64
        .decode(snapshot.ciphertext_base64.trim())
        .map_err(|e| format!("invalid ciphertext base64: {e}"))?;
    let cipher = XChaCha20Poly1305::new_from_slice(&key).map_err(|e| e.to_string())?;
    let nonce = XNonce::from_slice(&nonce_bytes);
    let plaintext = cipher
        .decrypt(nonce, ciphertext.as_ref())
        .map_err(|_| "snapshot decryption failed (wrong key or corrupted data)".to_string())?;
    serde_json::from_slice(&plaintext).map_err(|e| format!("invalid snapshot JSON: {e}"))
}

/// Last-write-wins merge keyed by `(collection, entity_id)`. Ties prefer deleted tombstones and
/// then lexicographically larger payloads for deterministic convergence.
pub fn merge_documents(local: &[SyncDocument], remote: &[SyncDocument]) -> Vec<SyncDocument> {
    let mut merged: BTreeMap<(String, String), SyncDocument> = BTreeMap::new();
    for doc in local.iter().chain(remote.iter()) {
        let key = (doc.collection.clone(), doc.entity_id.clone());
        match merged.get(&key) {
            Some(existing) => {
                let newer = doc.updated_at_ms > existing.updated_at_ms
                    || (doc.updated_at_ms == existing.updated_at_ms
                        && (doc.deleted && !existing.deleted
                            || (doc.deleted == existing.deleted
                                && doc.payload_json >= existing.payload_json)));
                if newer {
                    merged.insert(key, doc.clone());
                }
            }
            None => {
                merged.insert(key, doc.clone());
            }
        }
    }
    merged.into_values().collect()
}

/// Encrypts an arbitrary backup archive with a password-derived AES-256-GCM key.
/// Output format: JSON `{version, kdf, salt_hex, nonce_hex, ciphertext_base64}`.
pub fn encrypt_backup(password: &str, plaintext: &[u8]) -> Result<String, String> {
    let mut salt = [0u8; 16];
    OsRng.fill_bytes(&mut salt);
    let mut key = [0u8; 32];
    Argon2::new(
        Algorithm::Argon2id,
        Version::V0x13,
        Params::new(ARGON_MEM_KIB, ARGON_ITERS, ARGON_LANES, Some(32))
            .map_err(|e| e.to_string())?,
    )
    .hash_password_into(password.as_bytes(), &salt, &mut key)
    .map_err(|e| format!("backup KDF failed: {e}"))?;
    let cipher = Aes256Gcm::new_from_slice(&key).map_err(|e| e.to_string())?;
    let nonce_bytes = random_nonce::<12>();
    let nonce = AesNonce::from_slice(&nonce_bytes);
    let ciphertext = cipher
        .encrypt(nonce, plaintext)
        .map_err(|e| format!("backup encryption failed: {e}"))?;
    let envelope = json!({
        "version": 1,
        "kdf": "argon2id",
        "cipher": "aes-256-gcm",
        "salt_hex": hex::encode(salt),
        "nonce_hex": hex::encode(nonce_bytes),
        "ciphertext_base64": B64.encode(ciphertext),
    });
    Ok(envelope.to_string())
}

/// Decrypts a backup produced by [`encrypt_backup`].
pub fn decrypt_backup(password: &str, envelope_json: &str) -> Result<Vec<u8>, String> {
    let value: Value = serde_json::from_str(envelope_json).map_err(|e| e.to_string())?;
    let salt = hex::decode(
        value
            .get("salt_hex")
            .and_then(Value::as_str)
            .ok_or_else(|| "backup missing salt_hex".to_string())?,
    )
    .map_err(|e| e.to_string())?;
    let nonce = hex::decode(
        value
            .get("nonce_hex")
            .and_then(Value::as_str)
            .ok_or_else(|| "backup missing nonce_hex".to_string())?,
    )
    .map_err(|e| e.to_string())?;
    if nonce.len() != 12 || salt.len() < 8 {
        return Err("invalid backup salt/nonce length".into());
    }
    let ciphertext = B64
        .decode(
            value
                .get("ciphertext_base64")
                .and_then(Value::as_str)
                .ok_or_else(|| "backup missing ciphertext".to_string())?,
        )
        .map_err(|e| e.to_string())?;
    let mut key = [0u8; 32];
    Argon2::new(
        Algorithm::Argon2id,
        Version::V0x13,
        Params::new(ARGON_MEM_KIB, ARGON_ITERS, ARGON_LANES, Some(32))
            .map_err(|e| e.to_string())?,
    )
    .hash_password_into(password.as_bytes(), &salt, &mut key)
    .map_err(|e| format!("backup KDF failed: {e}"))?;
    let cipher = Aes256Gcm::new_from_slice(&key).map_err(|e| e.to_string())?;
    let nonce_ref = AesNonce::from_slice(&nonce);
    cipher
        .decrypt(nonce_ref, ciphertext.as_ref())
        .map_err(|_| "backup decryption failed (wrong password or corrupted archive)".to_string())
}

/// Client for the self-hosted `sync_server` REST API.
#[derive(Debug, Clone)]
pub struct SyncClient {
    network: NetworkClient,
    server_url: String,
    tls: SyncTlsConfig,
    pinned_http: Option<reqwest::Client>,
}

impl SyncClient {
    /// Creates a client using system TLS roots for `https://` and the shared network client for
    /// `http://` (unchanged legacy behaviour).
    pub fn new(network: NetworkClient, server_url: impl Into<String>) -> Self {
        Self {
            network,
            server_url: server_url.into().trim_end_matches('/').to_string(),
            tls: SyncTlsConfig::system(),
            pinned_http: None,
        }
    }

    /// Creates a client with explicit TLS settings. In `pinned`/`self_signed` modes an `https://`
    /// URL gets a dedicated rustls client that verifies the SPKI pin (hostname and validity are
    /// still checked). For `http://` URLs the TLS settings do not apply and the plain network
    /// client is used as before.
    pub fn with_tls(
        network: NetworkClient,
        server_url: impl Into<String>,
        tls: SyncTlsConfig,
    ) -> Result<Self, String> {
        let server_url = server_url.into().trim_end_matches('/').to_string();
        let is_https = server_url.to_ascii_lowercase().starts_with("https://");
        let pinned_http = if is_https && tls.requires_pin() {
            let proxy_port = network
                .proxy_port_for_url(&server_url)
                .map_err(|err| format!("sync server route unavailable: {err}"))?;
            Some(build_pinned_reqwest_client(&tls, proxy_port)?)
        } else {
            None
        };
        Ok(Self {
            network,
            server_url,
            tls,
            pinned_http,
        })
    }

    pub fn server_url(&self) -> &str {
        &self.server_url
    }

    pub fn tls_config(&self) -> &SyncTlsConfig {
        &self.tls
    }

    /// True when requests are sent over the pinned rustls HTTP client.
    pub fn uses_pinned_tls(&self) -> bool {
        self.pinned_http.is_some()
    }

    /// Probes the server TLS certificate with the configured pin (handshake only, no
    /// credentials or HTTP request are sent). Returns `None` for plain HTTP or system TLS.
    pub async fn probe_server_tls(&self) -> Result<Option<TlsPeerInfo>, String> {
        if !self.uses_pinned_tls() {
            return Ok(None);
        }
        let parsed = url::Url::parse(&self.server_url)
            .map_err(|err| format!("invalid sync server URL: {err}"))?;
        let host = parsed
            .host_str()
            .ok_or_else(|| "sync server URL has no host".to_string())?
            .to_string();
        let port = parsed
            .port_or_known_default()
            .ok_or_else(|| "sync server URL has no port".to_string())?;
        let pin = self
            .tls
            .pin_sha256
            .as_deref()
            .ok_or_else(|| "TLS pinning requires a SHA-256 SPKI fingerprint".to_string())?;
        let info = probe_tls_pinned(&host, port, pin).await?;
        Ok(Some(info))
    }

    /// Verifies the pinned TLS handshake before any credentials are transmitted.
    pub async fn verify_tls(&self) -> Result<(), String> {
        self.probe_server_tls().await.map(|_| ())
    }

    fn bearer(session: &SyncSession) -> std::collections::HashMap<String, String> {
        let mut h = std::collections::HashMap::new();
        h.insert("Authorization".into(), format!("Bearer {}", session.token));
        h
    }

    async fn pinned_send(
        &self,
        method: reqwest::Method,
        url: &str,
        body: Option<&Value>,
        headers: &std::collections::HashMap<String, String>,
        allow_not_found: bool,
    ) -> Result<Option<Value>, String> {
        let client = self
            .pinned_http
            .as_ref()
            .ok_or_else(|| "pinned TLS HTTP client is not configured".to_string())?;
        let mut request = client.request(method, url);
        for (key, value) in headers {
            request = request.header(key.as_str(), value.as_str());
        }
        if let Some(body) = body {
            request = request.json(body);
        }
        let response = request
            .send()
            .await
            .map_err(|err| format!("sync TLS request failed: {}", err.without_url()))?;
        let status = response.status();
        if status.as_u16() == 404 && allow_not_found {
            return Ok(None);
        }
        if !status.is_success() {
            return Err(format!(
                "HTTP status {} from {}",
                status.as_u16(),
                network::redacted_url(url)
            ));
        }
        let text = response.text().await.unwrap_or_default();
        if text.trim().is_empty() {
            Ok(Some(Value::Null))
        } else {
            serde_json::from_str::<Value>(&text)
                .map(Some)
                .map_err(|err| format!("invalid JSON payload: {err}"))
        }
    }

    pub async fn register(&self, username: &str, auth_hash_hex: &str) -> Result<(), String> {
        let url = format!("{}/api/register", self.server_url);
        let body = json!({"username": username, "auth_hash_hex": auth_hash_hex});
        if self.uses_pinned_tls() {
            self.verify_tls().await?;
            self.pinned_send(
                reqwest::Method::POST,
                &url,
                Some(&body),
                &std::collections::HashMap::new(),
                false,
            )
            .await?;
            return Ok(());
        }
        self.network
            .post_json(&url, &body)
            .await
            .map_err(|e| e.to_string())?;
        Ok(())
    }

    pub async fn login(&self, username: &str, password: &str) -> Result<SyncSession, String> {
        let material = derive_key_material(username, password)?;
        let url = format!("{}/api/login", self.server_url);
        let body = json!({"username": username, "auth_hash_hex": material.auth_hash_hex});
        let value = if self.uses_pinned_tls() {
            // Pin/hostname are verified by a TLS handshake before the auth hash is sent.
            self.verify_tls().await?;
            self.pinned_send(
                reqwest::Method::POST,
                &url,
                Some(&body),
                &std::collections::HashMap::new(),
                false,
            )
            .await?
            .unwrap_or(Value::Null)
        } else {
            self.network
                .post_json(&url, &body)
                .await
                .map_err(|e| e.to_string())?
        };
        let token = value
            .get("token")
            .and_then(Value::as_str)
            .ok_or_else(|| "login response has no token".to_string())?
            .to_string();
        Ok(SyncSession {
            username: username.to_string(),
            token,
            server_url: self.server_url.clone(),
            expires_at_ms: value.get("expires_at_ms").and_then(Value::as_i64),
        })
    }

    pub async fn logout(&self, session: &SyncSession) -> Result<(), String> {
        let url = format!("{}/api/logout", self.server_url);
        let headers = Self::bearer(session);
        if self.uses_pinned_tls() {
            self.pinned_send(
                reqwest::Method::POST,
                &url,
                Some(&json!({})),
                &headers,
                false,
            )
            .await?;
            return Ok(());
        }
        let _ = self
            .network
            .post_json_headers(&url, &json!({}), &headers)
            .await
            .map_err(|e| e.to_string())?;
        Ok(())
    }

    pub async fn push(
        &self,
        session: &SyncSession,
        snapshot: &EncryptedSnapshot,
    ) -> Result<(), String> {
        let url = format!("{}/api/snapshot/{}", self.server_url, session.username);
        let body = serde_json::to_value(snapshot).map_err(|e| e.to_string())?;
        let headers = Self::bearer(session);
        if self.uses_pinned_tls() {
            self.pinned_send(reqwest::Method::PUT, &url, Some(&body), &headers, false)
                .await?;
            return Ok(());
        }
        self.network
            .put_json_headers(&url, &body, &headers)
            .await
            .map_err(|e| e.to_string())?;
        Ok(())
    }

    pub async fn pull(&self, session: &SyncSession) -> Result<Option<EncryptedSnapshot>, String> {
        let url = format!("{}/api/snapshot/{}", self.server_url, session.username);
        let headers = Self::bearer(session);
        if self.uses_pinned_tls() {
            let Some(value) = self
                .pinned_send(reqwest::Method::GET, &url, None, &headers, true)
                .await?
            else {
                return Ok(None);
            };
            return Ok(Some(
                serde_json::from_value(value).map_err(|e| format!("invalid snapshot: {e}"))?,
            ));
        }
        match self.network.get_json_with_headers(&url, &headers).await {
            Ok(value) => Ok(Some(
                serde_json::from_value(value).map_err(|e| format!("invalid snapshot: {e}"))?,
            )),
            Err(network::NetworkError::HttpStatus(404, _)) => Ok(None),
            Err(err) => Err(err.to_string()),
        }
    }
}

/// WebDAV zero-server sync store (Nextcloud/Yandex Disk/any WebDAV endpoint), Basic auth.
#[derive(Debug, Clone)]
pub struct WebDavStore {
    network: NetworkClient,
    url: String,
    auth_header: String,
}

impl WebDavStore {
    pub fn new(
        network: NetworkClient,
        url: impl Into<String>,
        username: &str,
        password: &str,
    ) -> Self {
        let auth = B64.encode(format!("{username}:{password}"));
        Self {
            network,
            url: url.into(),
            auth_header: format!("Basic {auth}"),
        }
    }

    fn headers(&self) -> std::collections::HashMap<String, String> {
        let mut h = std::collections::HashMap::new();
        h.insert("Authorization".into(), self.auth_header.clone());
        h
    }

    pub async fn put_snapshot(&self, snapshot: &EncryptedSnapshot) -> Result<(), String> {
        let body = serde_json::to_value(snapshot).map_err(|e| e.to_string())?;
        self.network
            .put_json_headers(&self.url, &body, &self.headers())
            .await
            .map_err(|e| e.to_string())?;
        Ok(())
    }

    pub async fn get_snapshot(&self) -> Result<EncryptedSnapshot, String> {
        let value = self
            .network
            .get_json_with_headers(&self.url, &self.headers())
            .await
            .map_err(|e| e.to_string())?;
        serde_json::from_value(value).map_err(|e| format!("invalid WebDAV snapshot: {e}"))
    }
}

/// GitHub private-repo zero-server store using the Contents API.
#[derive(Debug, Clone)]
pub struct GitHubStore {
    network: NetworkClient,
    token: String,
    api_base: String,
    repo: String,
    path: String,
    branch: Option<String>,
}

impl GitHubStore {
    pub fn new(
        network: NetworkClient,
        token: impl Into<String>,
        repo: impl Into<String>,
        path: impl Into<String>,
        branch: Option<String>,
    ) -> Self {
        Self {
            network,
            token: token.into(),
            api_base: "https://api.github.com".into(),
            repo: repo.into(),
            path: path.into(),
            branch,
        }
    }

    fn headers(&self) -> std::collections::HashMap<String, String> {
        let mut h = std::collections::HashMap::new();
        h.insert("Authorization".into(), format!("Bearer {}", self.token));
        h.insert("Accept".into(), "application/vnd.github+json".into());
        h.insert("X-GitHub-Api-Version".into(), "2022-11-28".into());
        h
    }

    fn contents_url(&self) -> String {
        format!(
            "{}/repos/{}/contents/{}",
            self.api_base, self.repo, self.path
        )
    }

    pub async fn get_snapshot(&self) -> Result<(EncryptedSnapshot, String), String> {
        let value = self
            .network
            .get_json_with_headers(&self.contents_url(), &self.headers())
            .await
            .map_err(|e| e.to_string())?;
        let content = value
            .get("content")
            .and_then(Value::as_str)
            .ok_or_else(|| "GitHub file content missing".to_string())?;
        let cleaned: String = content.chars().filter(|c| !c.is_whitespace()).collect();
        let bytes = B64.decode(cleaned).map_err(|e| e.to_string())?;
        let snapshot: EncryptedSnapshot =
            serde_json::from_slice(&bytes).map_err(|e| e.to_string())?;
        let sha = value
            .get("sha")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_string();
        Ok((snapshot, sha))
    }

    pub async fn put_snapshot(
        &self,
        snapshot: &EncryptedSnapshot,
        sha: Option<&str>,
        message: &str,
    ) -> Result<(), String> {
        let raw = serde_json::to_vec(snapshot).map_err(|e| e.to_string())?;
        let mut body = json!({
            "message": message,
            "content": B64.encode(raw),
        });
        if let Some(sha) = sha {
            body["sha"] = json!(sha);
        }
        if let Some(branch) = &self.branch {
            body["branch"] = json!(branch);
        }
        self.network
            .put_json_headers(&self.contents_url(), &body, &self.headers())
            .await
            .map_err(|e| e.to_string())?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn doc(collection: &str, id: &str, payload: &str, updated: i64, deleted: bool) -> SyncDocument {
        SyncDocument {
            collection: collection.into(),
            entity_id: id.into(),
            payload_json: payload.into(),
            updated_at_ms: updated,
            deleted,
        }
    }

    #[test]
    fn key_derivation_is_deterministic_and_distinct() {
        let a = derive_key_material("Alice", "hunter2").unwrap();
        let b = derive_key_material("alice", "hunter2").unwrap();
        assert_eq!(a.auth_hash_hex, b.auth_hash_hex);
        assert_eq!(a.auth_hash_hex.len(), 64);
        assert_eq!(a.encryption_key_hex.len(), 64);
        assert_ne!(a.auth_hash_hex, a.encryption_key_hex);
        let wrong = derive_key_material("alice", "wrong").unwrap();
        assert_ne!(a.auth_hash_hex, wrong.auth_hash_hex);
    }

    #[test]
    fn snapshot_encrypt_decrypt_roundtrip_and_tamper_detection() {
        let key = derive_key_material("alice", "hunter2")
            .unwrap()
            .encryption_key_hex;
        let docs = vec![doc("favorites", "t1", r#"{"liked":true}"#, 100, false)];
        let snapshot = encrypt_snapshot(&key, &docs, "device-1").unwrap();
        assert_eq!(snapshot.version, 1);
        let back = decrypt_snapshot(&key, &snapshot).unwrap();
        assert_eq!(back, docs);
        let mut tampered = snapshot.clone();
        tampered.ciphertext_base64.replace_range(0..4, "AAAA");
        assert!(decrypt_snapshot(&key, &tampered).is_err());
        let other_key = derive_key_material("bob", "hunter2")
            .unwrap()
            .encryption_key_hex;
        assert!(decrypt_snapshot(&other_key, &snapshot).is_err());
    }

    #[test]
    fn lww_merge_resolves_conflicts_deterministically() {
        let local = vec![
            doc("favorites", "a", "old", 10, false),
            doc("playlists", "p1", "local", 20, false),
        ];
        let remote = vec![
            doc("favorites", "a", "new", 15, false),
            doc("playlists", "p1", "remote", 20, false),
            doc("favorites", "b", "gone", 30, true),
        ];
        let merged = merge_documents(&local, &remote);
        assert_eq!(merged.len(), 3);
        let fav_a = merged
            .iter()
            .find(|d| d.collection == "favorites" && d.entity_id == "a")
            .unwrap();
        assert_eq!(fav_a.payload_json, "new");
        let p1 = merged
            .iter()
            .find(|d| d.collection == "playlists" && d.entity_id == "p1")
            .unwrap();
        assert_eq!(p1.payload_json, "remote");
        let again = merge_documents(&merged, &local);
        assert_eq!(again, merged);
    }

    #[test]
    fn backup_encryption_roundtrip_and_wrong_password() {
        let data = b"{\"tracks\": [1,2,3]}";
        let enc = encrypt_backup("correct horse", data).unwrap();
        assert!(!enc.contains("tracks"));
        assert_eq!(decrypt_backup("correct horse", &enc).unwrap(), data);
        assert!(decrypt_backup("wrong", &enc).is_err());
    }
}
