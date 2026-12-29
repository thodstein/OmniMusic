//! Zero-knowledge E2EE synchronization, encrypted backups, WebDAV/GitHub zero-server stores and
//! LAN Connect / Handoff / Jam direct TCP protocol (clock sync for Jam).

use std::collections::BTreeMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, RwLock};
use std::time::Duration;

use aes_gcm::aead::Aead;
use aes_gcm::{Aes256Gcm, KeyInit as _, Nonce as AesNonce};
use argon2::{Algorithm, Argon2, Params, Version};
use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine;
use chacha20poly1305::{XChaCha20Poly1305, XNonce};
use core_models::{
    now_ms, ClockSync, EncryptedSnapshot, LanPlaybackState, SyncDocument, SyncKeyMaterial,
    SyncSession,
};
use network::NetworkClient;
use rand::rngs::OsRng;
use rand::RngCore;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};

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
}

impl SyncClient {
    pub fn new(network: NetworkClient, server_url: impl Into<String>) -> Self {
        Self {
            network,
            server_url: server_url.into().trim_end_matches('/').to_string(),
        }
    }

    pub fn server_url(&self) -> &str {
        &self.server_url
    }

    fn bearer(session: &SyncSession) -> std::collections::HashMap<String, String> {
        let mut h = std::collections::HashMap::new();
        h.insert("Authorization".into(), format!("Bearer {}", session.token));
        h
    }

    pub async fn register(&self, username: &str, auth_hash_hex: &str) -> Result<(), String> {
        let url = format!("{}/api/register", self.server_url);
        self.network
            .post_json(
                &url,
                &json!({"username": username, "auth_hash_hex": auth_hash_hex}),
            )
            .await
            .map_err(|e| e.to_string())?;
        Ok(())
    }

    pub async fn login(&self, username: &str, password: &str) -> Result<SyncSession, String> {
        let material = derive_key_material(username, password)?;
        let url = format!("{}/api/login", self.server_url);
        let value = self
            .network
            .post_json(
                &url,
                &json!({"username": username, "auth_hash_hex": material.auth_hash_hex}),
            )
            .await
            .map_err(|e| e.to_string())?;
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
        let value = self
            .network
            .post_json_headers(&url, &json!({}), &Self::bearer(session))
            .await
            .map_err(|e| e.to_string())?;
        let _ = value;
        Ok(())
    }

    pub async fn push(
        &self,
        session: &SyncSession,
        snapshot: &EncryptedSnapshot,
    ) -> Result<(), String> {
        let url = format!("{}/api/snapshot/{}", self.server_url, session.username);
        let body = serde_json::to_value(snapshot).map_err(|e| e.to_string())?;
        self.network
            .put_json_headers(&url, &body, &Self::bearer(session))
            .await
            .map_err(|e| e.to_string())?;
        Ok(())
    }

    pub async fn pull(&self, session: &SyncSession) -> Result<Option<EncryptedSnapshot>, String> {
        let url = format!("{}/api/snapshot/{}", self.server_url, session.username);
        match self
            .network
            .get_json_with_headers(&url, &Self::bearer(session))
            .await
        {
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

// ---------------------------------------------------------------------------------------------
// LAN Connect / Handoff / Jam direct TCP protocol.
// ---------------------------------------------------------------------------------------------

/// Direct LAN HTTP-less JSON line server exposing playback state for Connect/Handoff/Jam.
pub struct LanServer {
    addr: std::net::SocketAddr,
    state: Arc<RwLock<LanPlaybackState>>,
    stop: Arc<AtomicBool>,
    handle: Option<tokio::task::JoinHandle<()>>,
}

impl LanServer {
    pub async fn start(port: u16, initial: LanPlaybackState) -> Result<Self, String> {
        let listener = TcpListener::bind(("0.0.0.0", port))
            .await
            .map_err(|e| format!("LAN bind failed: {e}"))?;
        let addr = listener.local_addr().map_err(|e| e.to_string())?;
        let state = Arc::new(RwLock::new(initial));
        let stop = Arc::new(AtomicBool::new(false));
        let state_task = state.clone();
        let stop_task = stop.clone();
        // UDP discovery responder on the same port; clients broadcast OMNIMUSIC_DISCOVER_V1.
        let udp_stop = stop.clone();
        let udp = tokio::net::UdpSocket::bind(("0.0.0.0", addr.port()))
            .await
            .ok();
        if let Some(udp) = udp {
            tokio::spawn(async move {
                let mut buf = [0u8; 256];
                loop {
                    if udp_stop.load(Ordering::SeqCst) {
                        break;
                    }
                    match tokio::time::timeout(Duration::from_millis(500), udp.recv_from(&mut buf))
                        .await
                    {
                        Ok(Ok((len, src))) => {
                            if &buf[..len] == b"OMNIMUSIC_DISCOVER_V1" {
                                let _ = udp.send_to(b"OMNIMUSIC_DISCOVER_V1", src).await;
                            }
                        }
                        _ => continue,
                    }
                }
            });
        }
        let handle = tokio::spawn(async move {
            loop {
                if stop_task.load(Ordering::SeqCst) {
                    break;
                }
                let accept =
                    tokio::time::timeout(Duration::from_millis(500), listener.accept()).await;
                let Ok(Ok((stream, _peer))) = accept else {
                    continue;
                };
                let state_conn = state_task.clone();
                tokio::spawn(async move {
                    let _ = handle_lan_connection(stream, state_conn).await;
                });
            }
        });
        Ok(Self {
            addr,
            state,
            stop,
            handle: Some(handle),
        })
    }

    pub fn local_addr(&self) -> std::net::SocketAddr {
        self.addr
    }

    /// Loopback address usable for connecting from the same machine when bound to `0.0.0.0`.
    pub fn connect_addr(&self) -> std::net::SocketAddr {
        if self.addr.ip().is_unspecified() {
            std::net::SocketAddr::from(([127, 0, 0, 1], self.addr.port()))
        } else {
            self.addr
        }
    }

    pub fn state(&self) -> LanPlaybackState {
        self.state.read().unwrap_or_else(|e| e.into_inner()).clone()
    }

    pub fn set_state(&self, next: LanPlaybackState) {
        *self.state.write().unwrap_or_else(|e| e.into_inner()) = next;
    }

    pub fn stop(mut self) {
        self.stop.store(true, Ordering::SeqCst);
        if let Some(handle) = self.handle.take() {
            handle.abort();
        }
    }
}

async fn handle_lan_connection(
    stream: TcpStream,
    state: Arc<RwLock<LanPlaybackState>>,
) -> Result<(), String> {
    let (reader, mut writer) = stream.into_split();
    let mut lines = BufReader::new(reader).lines();
    while let Some(line) = lines.next_line().await.map_err(|e| e.to_string())? {
        let value: Value = match serde_json::from_str(&line) {
            Ok(v) => v,
            Err(_) => continue,
        };
        let response = match value.get("cmd").and_then(Value::as_str) {
            Some("get") => {
                let current = state.read().unwrap_or_else(|e| e.into_inner()).clone();
                json!({"ok": true, "server_time_ms": now_ms(), "state": current})
            }
            Some("set") => {
                let incoming: LanPlaybackState =
                    serde_json::from_value(value.get("state").cloned().unwrap_or(Value::Null))
                        .map_err(|e| format!("invalid LAN state: {e}"))?;
                let mut guard = state.write().unwrap_or_else(|e| e.into_inner());
                if incoming.updated_at_ms >= guard.updated_at_ms {
                    *guard = incoming.clone();
                }
                json!({"ok": true, "server_time_ms": now_ms(), "state": guard.clone()})
            }
            Some("ping") => {
                let t = value.get("t").and_then(Value::as_i64).unwrap_or(0);
                json!({"ok": true, "t": t, "server_time_ms": now_ms()})
            }
            _ => json!({"ok": false, "error": "unknown command"}),
        };
        let mut text = response.to_string();
        text.push('\n');
        writer
            .write_all(text.as_bytes())
            .await
            .map_err(|e| e.to_string())?;
        writer.flush().await.map_err(|e| e.to_string())?;
    }
    Ok(())
}

async fn lan_request(addr: &str, request: &Value) -> Result<Value, String> {
    let stream = tokio::time::timeout(Duration::from_secs(3), TcpStream::connect(addr))
        .await
        .map_err(|_| "LAN connect timed out".to_string())?
        .map_err(|e| format!("LAN connect failed: {e}"))?;
    let (reader, mut writer) = stream.into_split();
    let mut line = request.to_string();
    line.push('\n');
    writer
        .write_all(line.as_bytes())
        .await
        .map_err(|e| e.to_string())?;
    writer.flush().await.map_err(|e| e.to_string())?;
    let mut lines = BufReader::new(reader).lines();
    let response = tokio::time::timeout(Duration::from_secs(3), lines.next_line())
        .await
        .map_err(|_| "LAN response timed out".to_string())?
        .map_err(|e| e.to_string())?
        .ok_or_else(|| "LAN peer closed connection".to_string())?;
    serde_json::from_str(&response).map_err(|e| format!("invalid LAN response: {e}"))
}

/// Fetches the playback state from a LAN peer (`ip:port`).
pub async fn lan_get_state(addr: &str) -> Result<LanPlaybackState, String> {
    let value = lan_request(addr, &json!({"cmd": "get"})).await?;
    serde_json::from_value(value.get("state").cloned().unwrap_or(Value::Null))
        .map_err(|e| format!("invalid LAN state: {e}"))
}

/// Pushes playback state to a LAN peer (Handoff / Connect remote control).
pub async fn lan_set_state(
    addr: &str,
    state: &LanPlaybackState,
) -> Result<LanPlaybackState, String> {
    let response = lan_request(addr, &json!({"cmd": "set", "state": state})).await?;
    serde_json::from_value(response.get("state").cloned().unwrap_or(Value::Null))
        .map_err(|e| format!("invalid LAN state: {e}"))
}

/// Performs one NTP-style round trip over LAN and returns RTT + clock offset for Jam.
pub async fn lan_ping(addr: &str) -> Result<ClockSync, String> {
    let t0 = now_ms();
    let response = lan_request(addr, &json!({"cmd": "ping", "t": t0})).await?;
    let t1 = now_ms();
    let rtt_ms = (t1 - t0).max(0) as u64;
    let server_time_ms = response
        .get("server_time_ms")
        .and_then(Value::as_i64)
        .ok_or_else(|| "LAN ping response missing server_time_ms".to_string())?;
    let offset_ms = server_time_ms - (t0 + (t1 - t0) / 2);
    Ok(ClockSync {
        rtt_ms,
        offset_ms,
        server_time_ms,
    })
}

/// Discovers LAN peers on loopback in addition to broadcast (helpers for tests and same-host peers).
pub async fn lan_discover_with_loopback(timeout_ms: u64, port: u16) -> Vec<String> {
    let mut peers = lan_discover(timeout_ms, port).await;
    let loopback = format!("127.0.0.1:{port}");
    // Always probe loopback directly (same-host peers and tests do not depend on broadcast routing).
    if let Ok(socket) = tokio::net::UdpSocket::bind("127.0.0.1:0").await {
        if socket
            .send_to(b"OMNIMUSIC_DISCOVER_V1", &loopback)
            .await
            .is_ok()
        {
            let mut buf = [0u8; 256];
            if let Ok(Ok((len, src))) = tokio::time::timeout(
                Duration::from_millis(timeout_ms.min(1000)),
                socket.recv_from(&mut buf),
            )
            .await
            {
                if &buf[..len] == b"OMNIMUSIC_DISCOVER_V1"
                    && src.ip().is_loopback()
                    && !peers.iter().any(|p| p == "127.0.0.1")
                {
                    peers.push("127.0.0.1".to_string());
                }
            }
        }
    }
    peers
}

/// Best-effort LAN peer discovery using UDP broadcast; returns responder addresses.
pub async fn lan_discover(timeout_ms: u64, port: u16) -> Vec<String> {
    let socket = match tokio::net::UdpSocket::bind("0.0.0.0:0").await {
        Ok(s) => s,
        Err(_) => return Vec::new(),
    };
    let _ = socket.set_broadcast(true);
    let broadcast = "255.255.255.255";
    let msg = b"OMNIMUSIC_DISCOVER_V1";
    let _ = socket.send_to(msg, format!("{broadcast}:{port}")).await;
    let deadline = tokio::time::Instant::now() + Duration::from_millis(timeout_ms.min(5000));
    let mut peers = Vec::new();
    let mut buf = [0u8; 256];
    loop {
        let now = tokio::time::Instant::now();
        if now >= deadline {
            break;
        }
        match tokio::time::timeout(deadline - now, socket.recv_from(&mut buf)).await {
            Ok(Ok((len, src))) => {
                if &buf[..len] == b"OMNIMUSIC_DISCOVER_V1" && !peers.contains(&src.ip().to_string())
                {
                    peers.push(src.ip().to_string());
                }
            }
            Ok(Err(_)) => {
                // On Windows an ICMP port-unreachable can surface as ConnectionReset; keep
                // collecting replies until the deadline instead of aborting discovery.
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
            Err(_) => break,
        }
    }
    peers
}

#[cfg(test)]
mod tests {
    use super::*;
    use core_models::CanonicalTrack;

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

    #[tokio::test]
    async fn lan_server_handoff_and_clock_sync() {
        let mut track = CanonicalTrack::new("Song", vec!["Artist".into()]);
        track.id = "t1".into();
        let initial = LanPlaybackState {
            track_id: Some("t1".into()),
            track: Some(track.clone()),
            position_ms: 10_000,
            is_playing: true,
            volume: 0.8,
            queue: vec![track.clone()],
            updated_at_ms: now_ms(),
            host_name: "Test PC".into(),
            jam_mode: false,
        };
        let server = LanServer::start(0, initial.clone()).await.unwrap();
        let addr = server.connect_addr().to_string();
        let fetched = lan_get_state(&addr).await.unwrap();
        assert_eq!(fetched.track_id.as_deref(), Some("t1"));
        let mut next = initial.clone();
        next.position_ms = 42_000;
        next.updated_at_ms = now_ms() + 10;
        let pushed = lan_set_state(&addr, &next).await.unwrap();
        assert_eq!(pushed.position_ms, 42_000);
        let clock = lan_ping(&addr).await.unwrap();
        assert!(clock.server_time_ms > 0);
        server.stop();
    }

    #[tokio::test]
    async fn lan_server_answers_udp_discovery() {
        let initial = LanPlaybackState {
            track_id: None,
            track: None,
            position_ms: 0,
            is_playing: false,
            volume: 1.0,
            queue: vec![],
            updated_at_ms: now_ms(),
            host_name: "Discover".into(),
            jam_mode: false,
        };
        let server = LanServer::start(0, initial).await.unwrap();
        let port = server.local_addr().port();
        let peers = lan_discover_with_loopback(1200, port).await;
        assert!(!peers.is_empty(), "peers={peers:?}");
        server.stop();
    }
}
