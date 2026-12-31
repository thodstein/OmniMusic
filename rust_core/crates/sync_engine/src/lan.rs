//! LAN Connect / Handoff / Jam protocol with token pairing, HMAC-SHA256 request signing,
//! replay protection, optional TLS pinning and last-write-wins state convergence.
//!
//! Pairing payload (JSON, camelCase):
//! `{"peerId":"...","lanToken":"<64 hex>","certFingerprint":"<64 hex>"}`.
//! Every authenticated request carries `peerId`, a random `nonce`, a millisecond `ts`, a
//! `body`, and `sig = HMAC-SHA256(lanToken, "cmd\nbody_json\nnonce\nts")`.
//! Legacy unauthenticated mode exists only for loopback-bound [`LanServer::start`].

use std::collections::HashMap;
use std::net::{IpAddr, SocketAddr};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::Duration;

use core_models::{now_ms, ClockSync, LanPlaybackState};
use hmac::{Hmac, Mac};
use rand::rngs::OsRng;
use rand::RngCore;
use rustls::pki_types::CertificateDer;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::Sha256;
use tokio::io::{AsyncBufRead, AsyncBufReadExt, AsyncRead, AsyncWrite, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};
use tokio_rustls::{TlsAcceptor, TlsConnector};

use crate::tls_pin::{
    build_pinned_client_config, generate_self_signed_identity, normalize_spki_fingerprint,
    parse_server_name, spki_sha256_hex_from_der,
};

/// Hex length of the 32-byte LAN token.
pub const LAN_TOKEN_HEX_LEN: usize = 64;
/// Maximum accepted size of a single JSON line (request or response).
pub const LAN_MAX_LINE_BYTES: usize = 256 * 1024;
/// Allowed clock skew for signed request timestamps.
pub const LAN_AUTH_WINDOW_MS: i64 = 60_000;
/// Nonce cache TTL (longer than twice the timestamp window).
pub const LAN_NONCE_TTL_MS: i64 = 120_000;
/// Maximum number of remembered nonces.
pub const LAN_NONCE_CACHE_CAPACITY: usize = 4096;
/// Timeout for reading/writing a LAN connection.
pub const LAN_IO_TIMEOUT: Duration = Duration::from_secs(10);
/// Default client connect/response timeout.
pub const LAN_CLIENT_TIMEOUT: Duration = Duration::from_secs(3);

/// Pairing payload shared via QR/code between LAN peers.
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct LanPairing {
    pub peer_id: String,
    pub lan_token: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cert_fingerprint: Option<String>,
}

impl LanPairing {
    /// Generates a fresh pairing with a random peer id and a 32-byte random token.
    pub fn generate() -> Result<Self, String> {
        let mut peer_bytes = [0u8; 16];
        let mut token_bytes = [0u8; 32];
        OsRng.fill_bytes(&mut peer_bytes);
        OsRng.fill_bytes(&mut token_bytes);
        Ok(Self {
            peer_id: format!("omnimusic-{}", hex::encode(peer_bytes)),
            lan_token: hex::encode(token_bytes),
            cert_fingerprint: None,
        })
    }

    /// Canonicalizes token hex and certificate fingerprint, validating all fields.
    pub fn normalized(&self) -> Result<Self, String> {
        let peer_id = self.peer_id.trim().to_string();
        if peer_id.is_empty()
            || peer_id.len() > 64
            || !peer_id
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.'))
        {
            return Err("pairing peerId must be 1-64 characters of [a-zA-Z0-9_.-]".to_string());
        }
        let token_hex = self.lan_token.trim().to_ascii_lowercase();
        if token_hex.len() != LAN_TOKEN_HEX_LEN || !token_hex.bytes().all(|b| b.is_ascii_hexdigit())
        {
            return Err("pairing lanToken must be 64 hex characters (32 bytes)".to_string());
        }
        let cert_fingerprint = match &self.cert_fingerprint {
            Some(raw) if !raw.trim().is_empty() => Some(
                normalize_spki_fingerprint(raw)
                    .map_err(|err| format!("pairing certFingerprint is invalid: {err}"))?,
            ),
            _ => None,
        };
        Ok(Self {
            peer_id,
            lan_token: token_hex,
            cert_fingerprint,
        })
    }

    pub fn token_bytes(&self) -> Result<[u8; 32], String> {
        let normalized = self.normalized()?;
        let bytes = hex::decode(&normalized.lan_token)
            .map_err(|err| format!("invalid lanToken hex: {err}"))?;
        let mut out = [0u8; 32];
        if bytes.len() != 32 {
            return Err("lanToken must be 32 bytes".to_string());
        }
        out.copy_from_slice(&bytes);
        Ok(out)
    }

    pub fn to_json(&self) -> Result<String, String> {
        let normalized = self.normalized()?;
        serde_json::to_string(&normalized).map_err(|err| err.to_string())
    }

    pub fn from_json(json_text: &str) -> Result<Self, String> {
        let parsed: Self = serde_json::from_str(json_text)
            .map_err(|err| format!("invalid pairing JSON: {err}"))?;
        parsed.normalized()
    }
}

/// Self-signed TLS identity for the LAN server (certificate + key + SPKI fingerprint).
#[derive(Clone, Debug)]
pub struct LanTlsIdentity {
    cert_pem: String,
    key_pem: String,
    cert_der: Vec<u8>,
    fingerprint_sha256: String,
}

impl PartialEq for LanTlsIdentity {
    fn eq(&self, other: &Self) -> bool {
        self.fingerprint_sha256 == other.fingerprint_sha256
            && self.cert_der == other.cert_der
            && self.cert_pem == other.cert_pem
            && self.key_pem == other.key_pem
    }
}

impl Eq for LanTlsIdentity {}

impl LanTlsIdentity {
    /// Generates a fresh self-signed identity with localhost/LAN SANs plus `extra_names`.
    pub fn generate(extra_names: &[String]) -> Result<Self, String> {
        let generated = generate_self_signed_identity(extra_names)?;
        Ok(Self {
            cert_pem: generated.cert_pem,
            key_pem: generated.key_pem,
            cert_der: generated.cert_der,
            fingerprint_sha256: generated.spki_sha256_hex,
        })
    }

    /// Loads an identity from PEM certificate chain + private key.
    pub fn from_pem(cert_pem: &str, key_pem: &str) -> Result<Self, String> {
        let mut cert_reader = cert_pem.as_bytes();
        let certs: Vec<CertificateDer<'static>> = rustls_pemfile::certs(&mut cert_reader)
            .collect::<Result<Vec<_>, _>>()
            .map_err(|err| format!("invalid certificate PEM: {err}"))?;
        let cert = certs
            .first()
            .ok_or_else(|| "certificate PEM contains no certificates".to_string())?;
        let cert_der = cert.as_ref().to_vec();
        let fingerprint_sha256 = spki_sha256_hex_from_der(&cert_der)?;
        let mut key_reader = key_pem.as_bytes();
        let key = rustls_pemfile::private_key(&mut key_reader)
            .map_err(|err| format!("invalid private key PEM: {err}"))?
            .ok_or_else(|| "key PEM contains no private key".to_string())?;
        let _ = key;
        Ok(Self {
            cert_pem: cert_pem.to_string(),
            key_pem: key_pem.to_string(),
            cert_der,
            fingerprint_sha256,
        })
    }

    pub fn cert_pem(&self) -> &str {
        &self.cert_pem
    }

    pub fn key_pem(&self) -> &str {
        &self.key_pem
    }

    pub fn cert_der(&self) -> &[u8] {
        &self.cert_der
    }

    pub fn fingerprint_sha256(&self) -> &str {
        &self.fingerprint_sha256
    }

    fn server_config(&self) -> Result<Arc<rustls::ServerConfig>, String> {
        let mut cert_reader = self.cert_pem.as_bytes();
        let certs: Vec<CertificateDer<'static>> = rustls_pemfile::certs(&mut cert_reader)
            .collect::<Result<Vec<_>, _>>()
            .map_err(|err| format!("invalid certificate PEM: {err}"))?;
        let mut key_reader = self.key_pem.as_bytes();
        let key = rustls_pemfile::private_key(&mut key_reader)
            .map_err(|err| format!("invalid private key PEM: {err}"))?
            .ok_or_else(|| "key PEM contains no private key".to_string())?;
        #[allow(deprecated)]
        let provider = Arc::new(rustls::crypto::ring::default_provider());
        let config = rustls::ServerConfig::builder_with_provider(provider)
            .with_safe_default_protocol_versions()
            .map_err(|err| format!("invalid TLS protocol versions: {err}"))?
            .with_no_client_auth()
            .with_single_cert(certs, key)
            .map_err(|err| format!("invalid TLS certificate/key pair: {err}"))?;
        Ok(Arc::new(config))
    }
}

/// Configuration for an authenticated (and optionally TLS-protected) LAN server.
#[derive(Clone, Debug)]
pub struct LanServerConfig {
    pub bind_ip: IpAddr,
    pub port: u16,
    pub pairing: LanPairing,
    pub tls: Option<LanTlsIdentity>,
    /// Announces the server via mDNS (`_omnimusic._tcp.local.`) while running.
    pub mdns: bool,
}

impl LanServerConfig {
    /// Creates a config bound to `bind_ip:port` with a freshly generated pairing.
    pub fn new(bind_ip: IpAddr, port: u16) -> Result<Self, String> {
        let pairing = LanPairing::generate()?;
        Ok(Self {
            bind_ip,
            port,
            pairing,
            tls: None,
            mdns: false,
        })
    }

    /// Creates a config from an external pairing (token + peer id are validated).
    pub fn with_pairing(bind_ip: IpAddr, port: u16, pairing: LanPairing) -> Result<Self, String> {
        let pairing = pairing.normalized()?;
        Ok(Self {
            bind_ip,
            port,
            pairing,
            tls: None,
            mdns: false,
        })
    }

    /// Enables or disables the mDNS announcement (UDP discovery always stays enabled).
    pub fn with_mdns(mut self, enabled: bool) -> Self {
        self.mdns = enabled;
        self
    }

    /// Enables TLS with the given identity and records its fingerprint in the pairing payload.
    pub fn with_tls(mut self, tls: LanTlsIdentity) -> Self {
        self.pairing.cert_fingerprint = Some(tls.fingerprint_sha256.clone());
        self.tls = Some(tls);
        self
    }

    pub fn bind_addr(&self) -> SocketAddr {
        SocketAddr::new(self.bind_ip, self.port)
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct LanRequest {
    cmd: String,
    #[serde(default)]
    peer_id: String,
    #[serde(default)]
    nonce: String,
    #[serde(default)]
    ts: i64,
    #[serde(default)]
    body: Value,
    #[serde(default)]
    sig: String,
}

struct LanAuthState {
    token: [u8; 32],
    peer_id: String,
    nonces: Mutex<HashMap<String, i64>>,
    window_ms: i64,
    nonce_ttl_ms: i64,
    capacity: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct LanAuthError {
    code: &'static str,
}

impl LanAuthState {
    fn new(token: [u8; 32], peer_id: String) -> Self {
        Self {
            token,
            peer_id,
            nonces: Mutex::new(HashMap::new()),
            window_ms: LAN_AUTH_WINDOW_MS,
            nonce_ttl_ms: LAN_NONCE_TTL_MS,
            capacity: LAN_NONCE_CACHE_CAPACITY,
        }
    }

    fn verify(&self, request: &LanRequest, now_ms_value: i64) -> Result<(), LanAuthError> {
        if request.peer_id != self.peer_id {
            return Err(LanAuthError {
                code: "unauthorized",
            });
        }
        if request.nonce.len() != 32 || !request.nonce.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err(LanAuthError {
                code: "unauthorized",
            });
        }
        let sig_bytes = hex::decode(&request.sig).map_err(|_| LanAuthError {
            code: "unauthorized",
        })?;
        if sig_bytes.len() != 32 {
            return Err(LanAuthError {
                code: "unauthorized",
            });
        }
        let message = lan_auth_message(&request.cmd, &request.body, &request.nonce, request.ts);
        let mut mac = Hmac::<Sha256>::new_from_slice(&self.token).map_err(|_| LanAuthError {
            code: "unauthorized",
        })?;
        mac.update(message.as_bytes());
        mac.verify_slice(&sig_bytes).map_err(|_| LanAuthError {
            code: "unauthorized",
        })?;

        if (now_ms_value - request.ts).abs() > self.window_ms {
            return Err(LanAuthError {
                code: "stale_timestamp",
            });
        }

        let mut nonces = self.nonces.lock().unwrap_or_else(|e| e.into_inner());
        nonces.retain(|_, expires_at| *expires_at > now_ms_value);
        if nonces.contains_key(&request.nonce) {
            return Err(LanAuthError { code: "replay" });
        }
        if nonces.len() >= self.capacity {
            if let Some(oldest) = nonces
                .iter()
                .min_by_key(|(_, expires_at)| **expires_at)
                .map(|(nonce, _)| nonce.clone())
            {
                nonces.remove(&oldest);
            }
        }
        nonces.insert(request.nonce.clone(), now_ms_value + self.nonce_ttl_ms);
        Ok(())
    }
}

fn lan_auth_message(cmd: &str, body: &Value, nonce: &str, ts: i64) -> String {
    let body_text = serde_json::to_string(body).unwrap_or_else(|_| "null".to_string());
    format!("{cmd}\n{body_text}\n{nonce}\n{ts}")
}

fn sign_lan_request(
    token: &[u8; 32],
    cmd: &str,
    body: &Value,
    nonce: &str,
    ts: i64,
) -> Result<String, String> {
    let message = lan_auth_message(cmd, body, nonce, ts);
    let mut mac =
        Hmac::<Sha256>::new_from_slice(token).map_err(|err| format!("HMAC init failed: {err}"))?;
    mac.update(message.as_bytes());
    Ok(hex::encode(mac.finalize().into_bytes()))
}

fn random_nonce_hex() -> String {
    let mut bytes = [0u8; 16];
    OsRng.fill_bytes(&mut bytes);
    hex::encode(bytes)
}

struct LanServerInner {
    state: Arc<RwLock<LanPlaybackState>>,
    auth: Option<Arc<LanAuthState>>,
    tls: Option<TlsAcceptor>,
}

/// Direct LAN JSON-line server exposing playback state for Connect/Handoff/Jam.
/// Service type advertised over mDNS/DNS-SD for LAN discovery.
pub const LAN_MDNS_SERVICE_TYPE: &str = "_omnimusic._tcp.local.";

struct MdnsRegistration {
    daemon: mdns_sd::ServiceDaemon,
    fullname: String,
}

impl MdnsRegistration {
    fn register(pairing: &LanPairing, port: u16) -> Result<Self, String> {
        let daemon = mdns_sd::ServiceDaemon::new()
            .map_err(|err| format!("mDNS daemon unavailable: {err}"))?;
        let instance = format!("OmniMusic-{}", pairing.peer_id);
        let host = format!("{}.local.", pairing.peer_id);
        let tls = if pairing.cert_fingerprint.is_some() {
            "1"
        } else {
            "0"
        };
        let fp = pairing.cert_fingerprint.as_deref().unwrap_or("");
        let props: Vec<(&str, &str)> = vec![
            ("peerId", pairing.peer_id.as_str()),
            ("tls", tls),
            ("fp", fp),
            ("proto", "omnimusic-lan-v1"),
        ];
        let info = mdns_sd::ServiceInfo::new(
            LAN_MDNS_SERVICE_TYPE,
            &instance,
            &host,
            "",
            port,
            &props[..],
        )
        .map_err(|err| format!("mDNS service info: {err}"))?
        .enable_addr_auto();
        let fullname = info.get_fullname().to_string();
        daemon
            .register(info)
            .map_err(|err| format!("mDNS register: {err}"))?;
        Ok(Self { daemon, fullname })
    }

    fn shutdown(&self) {
        let _ = self.daemon.unregister(&self.fullname);
        let _ = self.daemon.shutdown();
    }
}

pub struct LanServer {
    addr: SocketAddr,
    state: Arc<RwLock<LanPlaybackState>>,
    stop: Arc<AtomicBool>,
    handle: Option<tokio::task::JoinHandle<()>>,
    pairing: Option<LanPairing>,
    mdns: Option<MdnsRegistration>,
}

impl LanServer {
    /// Legacy unauthenticated server bound to loopback only (`127.0.0.1`).
    ///
    /// This exists for local backward compatibility and tests; LAN exposure requires
    /// [`LanServer::start_with_config`] with a pairing token (and optional TLS).
    pub async fn start(port: u16, initial: LanPlaybackState) -> Result<Self, String> {
        let listener = TcpListener::bind(SocketAddr::from(([127, 0, 0, 1], port)))
            .await
            .map_err(|e| format!("LAN bind failed: {e}"))?;
        let addr = listener.local_addr().map_err(|e| e.to_string())?;
        Self::spawn(listener, addr, initial, None, None, None).await
    }

    /// Starts an authenticated server on the configured bind address. Requires a valid
    /// pairing token (32 bytes hex); TLS is enabled when the config carries an identity.
    pub async fn start_with_config(
        config: LanServerConfig,
        initial: LanPlaybackState,
    ) -> Result<Self, String> {
        let pairing = config.pairing.normalized()?;
        let token = pairing.token_bytes()?;
        if let Some(tls) = &config.tls {
            match &pairing.cert_fingerprint {
                Some(fingerprint) if fingerprint != &tls.fingerprint_sha256 => {
                    return Err(
                        "pairing certFingerprint does not match the configured TLS identity"
                            .to_string(),
                    );
                }
                None => {
                    return Err(
                        "pairing with TLS identity must include certFingerprint (use LanServerConfig::with_tls)"
                            .to_string(),
                    );
                }
                Some(_) => {}
            }
        } else if pairing.cert_fingerprint.is_some() {
            return Err(
                "pairing certFingerprint is set but no TLS identity was configured".to_string(),
            );
        }

        let bind_addr = config.bind_addr();
        let listener = TcpListener::bind(bind_addr)
            .await
            .map_err(|e| format!("LAN bind failed on {bind_addr}: {e}"))?;
        let addr = listener.local_addr().map_err(|e| e.to_string())?;
        let auth = Arc::new(LanAuthState::new(token, pairing.peer_id.clone()));
        let tls = match &config.tls {
            Some(identity) => Some(TlsAcceptor::from(identity.server_config()?)),
            None => None,
        };
        let announce = config.mdns;
        let mut server =
            Self::spawn(listener, addr, initial, Some(auth), tls, Some(pairing)).await?;
        if announce {
            let pairing = server.pairing.clone().unwrap_or_else(|| LanPairing {
                peer_id: "omnimusic".into(),
                lan_token: String::new(),
                cert_fingerprint: None,
            });
            // mDNS is best-effort: UDP broadcast discovery keeps working if multicast is blocked.
            server.mdns = MdnsRegistration::register(&pairing, addr.port()).ok();
        }
        Ok(server)
    }

    async fn spawn(
        listener: TcpListener,
        addr: SocketAddr,
        initial: LanPlaybackState,
        auth: Option<Arc<LanAuthState>>,
        tls: Option<TlsAcceptor>,
        pairing: Option<LanPairing>,
    ) -> Result<Self, String> {
        let state = Arc::new(RwLock::new(initial));
        let stop = Arc::new(AtomicBool::new(false));
        let inner = Arc::new(LanServerInner {
            state: state.clone(),
            auth,
            tls,
        });

        // UDP discovery responder on the same port; clients broadcast OMNIMUSIC_DISCOVER_V1.
        let udp_stop = stop.clone();
        let udp = tokio::net::UdpSocket::bind(addr).await.ok();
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

        let stop_task = stop.clone();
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
                let inner_conn = inner.clone();
                tokio::spawn(async move {
                    let _ = handle_lan_connection(stream, inner_conn).await;
                });
            }
        });

        Ok(Self {
            addr,
            state,
            stop,
            handle: Some(handle),
            pairing,
            mdns: None,
        })
    }

    pub fn local_addr(&self) -> SocketAddr {
        self.addr
    }

    /// Loopback address usable for connecting from the same machine when bound to `0.0.0.0`.
    pub fn connect_addr(&self) -> SocketAddr {
        if self.addr.ip().is_unspecified() {
            SocketAddr::from(([127, 0, 0, 1], self.addr.port()))
        } else {
            self.addr
        }
    }

    pub fn pairing(&self) -> Option<&LanPairing> {
        self.pairing.as_ref()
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
        if let Some(mdns) = self.mdns.take() {
            mdns.shutdown();
        }
    }
}

async fn handle_lan_connection(
    stream: TcpStream,
    inner: Arc<LanServerInner>,
) -> Result<(), String> {
    match inner.tls.clone() {
        Some(acceptor) => {
            let tls_stream = tokio::time::timeout(LAN_IO_TIMEOUT, acceptor.accept(stream))
                .await
                .map_err(|_| "LAN TLS handshake timed out".to_string())?
                .map_err(|err| format!("LAN TLS handshake failed: {err}"))?;
            handle_lan_stream(tls_stream, inner).await
        }
        None => handle_lan_stream(stream, inner).await,
    }
}

async fn handle_lan_stream<S>(stream: S, inner: Arc<LanServerInner>) -> Result<(), String>
where
    S: AsyncRead + AsyncWrite + Unpin + Send,
{
    let (read_half, mut write_half) = tokio::io::split(stream);
    let mut reader = BufReader::new(read_half);
    loop {
        let line = match tokio::time::timeout(LAN_IO_TIMEOUT, read_limited_line(&mut reader)).await
        {
            Ok(Ok(Some(line))) => line,
            Ok(Ok(None)) => break,
            Ok(Err(err)) => {
                let _ = write_json_line(
                    &mut write_half,
                    &json!({"ok": false, "status": 400, "error": err}),
                )
                .await;
                break;
            }
            Err(_) => break,
        };
        let response = process_lan_line(&line, &inner);
        write_json_line(&mut write_half, &response).await?;
    }
    Ok(())
}

async fn write_json_line<W>(writer: &mut W, value: &Value) -> Result<(), String>
where
    W: AsyncWrite + Unpin,
{
    let mut text = value.to_string();
    text.push('\n');
    writer
        .write_all(text.as_bytes())
        .await
        .map_err(|e| e.to_string())?;
    writer.flush().await.map_err(|e| e.to_string())
}

async fn read_limited_line<R>(reader: &mut R) -> Result<Option<String>, String>
where
    R: AsyncBufRead + Unpin,
{
    let mut buf: Vec<u8> = Vec::new();
    loop {
        let available = reader.fill_buf().await.map_err(|e| e.to_string())?;
        if available.is_empty() {
            if buf.is_empty() {
                return Ok(None);
            }
            break;
        }
        if let Some(pos) = available.iter().position(|byte| *byte == b'\n') {
            if buf.len() + pos > LAN_MAX_LINE_BYTES {
                return Err("LAN line too large".to_string());
            }
            buf.extend_from_slice(&available[..pos]);
            reader.consume(pos + 1);
            break;
        }
        let len = available.len();
        if buf.len() + len > LAN_MAX_LINE_BYTES {
            return Err("LAN line too large".to_string());
        }
        buf.extend_from_slice(available);
        reader.consume(len);
    }
    if buf.last() == Some(&b'\r') {
        buf.pop();
    }
    String::from_utf8(buf)
        .map(Some)
        .map_err(|_| "invalid UTF-8 in LAN request".to_string())
}

fn auth_error_response(code: &'static str) -> Value {
    // Never include playback state in rejected responses.
    json!({"ok": false, "status": 401, "error": code})
}

fn process_lan_line(line: &str, inner: &LanServerInner) -> Value {
    let value: Value = match serde_json::from_str(line) {
        Ok(value) => value,
        Err(_) => return json!({"ok": false, "status": 400, "error": "invalid json"}),
    };

    let request = if let Some(auth) = &inner.auth {
        let parsed: LanRequest = match serde_json::from_value(value) {
            Ok(parsed) => parsed,
            Err(_) => return auth_error_response("unauthorized"),
        };
        if let Err(err) = auth.verify(&parsed, now_ms()) {
            return auth_error_response(err.code);
        }
        parsed
    } else {
        let cmd = value
            .get("cmd")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_string();
        let body = match cmd.as_str() {
            "set" => value.get("state").cloned().unwrap_or(Value::Null),
            "ping" => json!({"t": value.get("t").cloned().unwrap_or(json!(0))}),
            _ => Value::Null,
        };
        LanRequest {
            cmd,
            peer_id: String::new(),
            nonce: String::new(),
            ts: 0,
            body,
            sig: String::new(),
        }
    };

    dispatch_lan_command(request, inner)
}

fn dispatch_lan_command(request: LanRequest, inner: &LanServerInner) -> Value {
    match request.cmd.as_str() {
        "get" => {
            let current = inner
                .state
                .read()
                .unwrap_or_else(|e| e.into_inner())
                .clone();
            json!({"ok": true, "server_time_ms": now_ms(), "state": current})
        }
        "set" => {
            let incoming: LanPlaybackState = match serde_json::from_value(request.body) {
                Ok(state) => state,
                Err(err) => {
                    return json!({
                        "ok": false,
                        "status": 400,
                        "error": format!("invalid LAN state: {err}")
                    })
                }
            };
            let mut guard = inner.state.write().unwrap_or_else(|e| e.into_inner());
            let accepted = lww_accepts(&incoming, &guard);
            if accepted {
                *guard = incoming;
            }
            json!({
                "ok": true,
                "server_time_ms": now_ms(),
                "state": guard.clone(),
                "accepted": accepted
            })
        }
        "ping" => {
            let t = request.body.get("t").and_then(Value::as_i64).unwrap_or(0);
            json!({"ok": true, "t": t, "server_time_ms": now_ms()})
        }
        _ => json!({"ok": false, "status": 400, "error": "unknown command"}),
    }
}

fn lww_accepts(incoming: &LanPlaybackState, current: &LanPlaybackState) -> bool {
    if incoming.updated_at_ms != current.updated_at_ms {
        return incoming.updated_at_ms > current.updated_at_ms;
    }
    let incoming_json = serde_json::to_string(incoming).unwrap_or_default();
    let current_json = serde_json::to_string(current).unwrap_or_default();
    incoming_json > current_json
}

fn state_from_response(response: &Value) -> Result<LanPlaybackState, String> {
    serde_json::from_value(response.get("state").cloned().unwrap_or(Value::Null))
        .map_err(|err| format!("invalid LAN state: {err}"))
}

/// Authenticated LAN client created from a pairing payload.
#[derive(Clone, Debug)]
pub struct LanClient {
    pairing: LanPairing,
    timeout: Duration,
}

impl LanClient {
    pub fn new(pairing: LanPairing) -> Result<Self, String> {
        let pairing = pairing.normalized()?;
        Ok(Self {
            pairing,
            timeout: LAN_CLIENT_TIMEOUT,
        })
    }

    pub fn with_timeout(mut self, timeout: Duration) -> Self {
        self.timeout = timeout;
        self
    }

    pub fn pairing(&self) -> &LanPairing {
        &self.pairing
    }

    pub async fn get_state(&self, addr: &str) -> Result<LanPlaybackState, String> {
        let response = self.request(addr, "get", Value::Null).await?;
        state_from_response(&response)
    }

    pub async fn set_state(
        &self,
        addr: &str,
        state: &LanPlaybackState,
    ) -> Result<LanPlaybackState, String> {
        let body = serde_json::to_value(state).map_err(|err| err.to_string())?;
        let response = self.request(addr, "set", body).await?;
        state_from_response(&response)
    }

    pub async fn ping(&self, addr: &str) -> Result<ClockSync, String> {
        let t0 = now_ms();
        let response = self.request(addr, "ping", json!({"t": t0})).await?;
        let t1 = now_ms();
        let rtt_ms = (t1 - t0).max(0) as u64;
        let server_time_ms = response
            .get("server_time_ms")
            .and_then(Value::as_i64)
            .ok_or_else(|| "LAN ping response missing server_time_ms".to_string())?;
        Ok(ClockSync {
            rtt_ms,
            offset_ms: server_time_ms - (t0 + (t1 - t0) / 2),
            server_time_ms,
        })
    }

    async fn request(&self, addr: &str, cmd: &str, body: Value) -> Result<Value, String> {
        let token = self.pairing.token_bytes()?;
        let nonce = random_nonce_hex();
        let ts = now_ms();
        let sig = sign_lan_request(&token, cmd, &body, &nonce, ts)?;
        let envelope = json!({
            "cmd": cmd,
            "peerId": self.pairing.peer_id,
            "nonce": nonce,
            "ts": ts,
            "body": body,
            "sig": sig,
        });
        let response = self.roundtrip(addr, &envelope).await?;
        if response.get("ok").and_then(Value::as_bool) != Some(true) {
            let status = response.get("status").and_then(Value::as_u64).unwrap_or(0);
            let error = response
                .get("error")
                .and_then(Value::as_str)
                .unwrap_or("unknown error");
            return Err(format!("LAN request rejected (status {status}): {error}"));
        }
        Ok(response)
    }

    async fn roundtrip(&self, addr: &str, request: &Value) -> Result<Value, String> {
        let (socket_addr, host) = resolve_lan_addr(addr).await?;
        let tcp = tokio::time::timeout(self.timeout, TcpStream::connect(socket_addr))
            .await
            .map_err(|_| "LAN connect timed out".to_string())?
            .map_err(|err| format!("LAN connect failed: {err}"))?;
        if let Some(pin) = &self.pairing.cert_fingerprint {
            // A new connection (and TLS handshake with pin/hostname verification) is performed
            // for every request, so the peer fingerprint is verified on each call.
            let config = build_pinned_client_config(pin)?;
            let connector = TlsConnector::from(Arc::new(config));
            let server_name = parse_server_name(&host)?;
            let tls_stream =
                tokio::time::timeout(self.timeout, connector.connect(server_name, tcp))
                    .await
                    .map_err(|_| "LAN TLS handshake timed out".to_string())?
                    .map_err(|err| format!("LAN TLS handshake failed: {err}"))?;
            lan_roundtrip_stream(tls_stream, request, self.timeout).await
        } else {
            lan_roundtrip_stream(tcp, request, self.timeout).await
        }
    }
}

async fn resolve_lan_addr(addr: &str) -> Result<(SocketAddr, String), String> {
    let trimmed = addr.trim();
    if trimmed.is_empty() {
        return Err("LAN address is empty".to_string());
    }
    if let Ok(socket) = trimmed.parse::<SocketAddr>() {
        let host = match socket.ip() {
            IpAddr::V4(v4) => v4.to_string(),
            IpAddr::V6(v6) => v6.to_string(),
        };
        return Ok((socket, host));
    }
    let resolved = tokio::time::timeout(Duration::from_secs(3), tokio::net::lookup_host(trimmed))
        .await
        .map_err(|_| "LAN address resolution timed out".to_string())?
        .map_err(|err| format!("LAN address resolution failed: {err}"))?
        .next()
        .ok_or_else(|| format!("LAN address resolved to no endpoints: {trimmed}"))?;
    Ok((resolved, resolved.ip().to_string()))
}

async fn lan_roundtrip_stream<S>(
    stream: S,
    request: &Value,
    timeout_duration: Duration,
) -> Result<Value, String>
where
    S: AsyncRead + AsyncWrite + Unpin,
{
    let (read_half, mut write_half) = tokio::io::split(stream);
    let mut line = serde_json::to_string(request).map_err(|err| err.to_string())?;
    line.push('\n');
    tokio::time::timeout(timeout_duration, write_half.write_all(line.as_bytes()))
        .await
        .map_err(|_| "LAN write timed out".to_string())?
        .map_err(|err| err.to_string())?;
    tokio::time::timeout(timeout_duration, write_half.flush())
        .await
        .map_err(|_| "LAN flush timed out".to_string())?
        .map_err(|err| err.to_string())?;
    let mut reader = BufReader::new(read_half);
    let response_line = tokio::time::timeout(timeout_duration, read_limited_line(&mut reader))
        .await
        .map_err(|_| "LAN response timed out".to_string())?
        .map_err(|err| err.to_string())?
        .ok_or_else(|| "LAN peer closed connection".to_string())?;
    serde_json::from_str(&response_line).map_err(|err| format!("invalid LAN response: {err}"))
}

async fn legacy_lan_request(addr: &str, request: &Value) -> Result<Value, String> {
    let (socket_addr, _host) = resolve_lan_addr(addr).await?;
    let tcp = tokio::time::timeout(LAN_CLIENT_TIMEOUT, TcpStream::connect(socket_addr))
        .await
        .map_err(|_| "LAN connect timed out".to_string())?
        .map_err(|err| format!("LAN connect failed: {err}"))?;
    let response = lan_roundtrip_stream(tcp, request, LAN_CLIENT_TIMEOUT).await?;
    if response.get("ok").and_then(Value::as_bool) != Some(true) {
        let status = response.get("status").and_then(Value::as_u64).unwrap_or(0);
        let error = response
            .get("error")
            .and_then(Value::as_str)
            .unwrap_or("unknown error");
        return Err(format!("LAN request rejected (status {status}): {error}"));
    }
    Ok(response)
}

/// Fetches the playback state from a legacy (unauthenticated, loopback) LAN peer (`ip:port`).
pub async fn lan_get_state(addr: &str) -> Result<LanPlaybackState, String> {
    let value = legacy_lan_request(addr, &json!({"cmd": "get"})).await?;
    state_from_response(&value)
}

/// Pushes playback state to a legacy (unauthenticated, loopback) LAN peer.
pub async fn lan_set_state(
    addr: &str,
    state: &LanPlaybackState,
) -> Result<LanPlaybackState, String> {
    let response = legacy_lan_request(addr, &json!({"cmd": "set", "state": state})).await?;
    state_from_response(&response)
}

/// Performs one NTP-style round trip over a legacy (unauthenticated, loopback) LAN peer.
pub async fn lan_ping(addr: &str) -> Result<ClockSync, String> {
    let t0 = now_ms();
    let response = legacy_lan_request(addr, &json!({"cmd": "ping", "t": t0})).await?;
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

/// Discovers OmniMusic peers through mDNS (`_omnimusic._tcp.local.`) and returns IPv4 addresses.
/// Best-effort: returns an empty list when mDNS multicast is unavailable.
pub async fn lan_discover_mdns(timeout_ms: u64) -> Vec<String> {
    let timeout = Duration::from_millis(timeout_ms.clamp(200, 5000));
    let discovery = tokio::task::spawn_blocking(move || -> Vec<String> {
        let daemon = match mdns_sd::ServiceDaemon::new() {
            Ok(daemon) => daemon,
            Err(_) => return Vec::new(),
        };
        let receiver = match daemon.browse(LAN_MDNS_SERVICE_TYPE) {
            Ok(receiver) => receiver,
            Err(_) => {
                let _ = daemon.shutdown();
                return Vec::new();
            }
        };
        let deadline = std::time::Instant::now() + timeout;
        let mut peers: Vec<String> = Vec::new();
        loop {
            let now = std::time::Instant::now();
            if now >= deadline {
                break;
            }
            match receiver.recv_timeout(deadline - now) {
                Ok(mdns_sd::ServiceEvent::ServiceResolved(info)) => {
                    for addr in info.get_addresses_v4() {
                        if addr.is_loopback() {
                            continue;
                        }
                        let text = addr.to_string();
                        if !peers.contains(&text) {
                            peers.push(text);
                        }
                    }
                }
                Ok(_) => continue,
                // Timeout or a closed channel: stop browsing and return what was found.
                Err(_) => break,
            }
        }
        let _ = daemon.stop_browse(LAN_MDNS_SERVICE_TYPE);
        let _ = daemon.shutdown();
        peers
    })
    .await;
    discovery.unwrap_or_default()
}

/// Discovers LAN peers on loopback in addition to broadcast and mDNS (helpers for tests and
/// same-host peers).
pub async fn lan_discover_with_loopback(timeout_ms: u64, port: u16) -> Vec<String> {
    let mut peers = lan_discover(timeout_ms, port).await;
    for mdns_peer in lan_discover_mdns(timeout_ms).await {
        if !peers.contains(&mdns_peer) {
            peers.push(mdns_peer);
        }
    }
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

    fn sample_initial() -> LanPlaybackState {
        let mut track = CanonicalTrack::new("Song", vec!["Artist".into()]);
        track.id = "t1".into();
        LanPlaybackState {
            track_id: Some("t1".into()),
            track: Some(track.clone()),
            position_ms: 10_000,
            is_playing: true,
            volume: 0.8,
            queue: vec![track],
            updated_at_ms: now_ms(),
            host_name: "Test PC".into(),
            jam_mode: false,
        }
    }

    async fn start_authenticated(
        config: LanServerConfig,
        initial: LanPlaybackState,
    ) -> (LanServer, LanClient, String) {
        let pairing = config.pairing.clone();
        let server = LanServer::start_with_config(config, initial).await.unwrap();
        let client = LanClient::new(pairing).unwrap();
        let addr = server.connect_addr().to_string();
        (server, client, addr)
    }

    async fn raw_plain_request(addr: SocketAddr, line: &str) -> Value {
        let mut tcp = TcpStream::connect(addr).await.unwrap();
        tcp.write_all(line.as_bytes()).await.unwrap();
        tcp.write_all(b"\n").await.unwrap();
        tcp.flush().await.unwrap();
        let (read_half, _write_half) = tokio::io::split(tcp);
        let mut reader = BufReader::new(read_half);
        let response = tokio::time::timeout(Duration::from_secs(2), read_limited_line(&mut reader))
            .await
            .expect("response timeout")
            .expect("read ok")
            .expect("response line");
        serde_json::from_str(&response).expect("valid JSON response")
    }

    #[tokio::test]
    async fn lan_legacy_loopback_handoff_and_clock_sync() {
        let initial = sample_initial();
        let server = LanServer::start(0, initial.clone()).await.unwrap();
        assert_eq!(server.local_addr().ip().to_string(), "127.0.0.1");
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
    async fn lan_legacy_server_answers_udp_discovery() {
        let initial = sample_initial();
        let server = LanServer::start(0, initial).await.unwrap();
        let port = server.local_addr().port();
        let peers = lan_discover_with_loopback(1200, port).await;
        assert!(!peers.is_empty(), "peers={peers:?}");
        server.stop();
    }

    #[test]
    fn pairing_roundtrip_and_validation() {
        let pairing = LanPairing::generate().unwrap();
        assert_eq!(pairing.lan_token.len(), 64);
        let json_text = pairing.to_json().unwrap();
        assert!(json_text.contains("\"peerId\""));
        assert!(json_text.contains("\"lanToken\""));
        let parsed = LanPairing::from_json(&json_text).unwrap();
        assert_eq!(parsed, pairing);
        let with_pin = LanPairing {
            cert_fingerprint: Some("AB".repeat(32)),
            ..pairing.clone()
        };
        let normalized = with_pin.normalized().unwrap();
        assert_eq!(
            normalized.cert_fingerprint.as_deref(),
            Some("ab".repeat(32).as_str())
        );
        assert!(LanPairing::from_json("{\"peerId\":\"a\",\"lanToken\":\"short\"}").is_err());
        assert!(LanPairing {
            peer_id: "bad peer".into(),
            ..pairing
        }
        .normalized()
        .is_err());
    }

    #[tokio::test]
    async fn read_limited_line_enforces_body_size_limit() {
        let oversized = format!("{{\"cmd\":\"{}\"}}", "x".repeat(LAN_MAX_LINE_BYTES + 10));
        let mut reader = oversized.as_bytes();
        let error = read_limited_line(&mut reader).await.unwrap_err();
        assert!(error.contains("too large"), "{error}");
    }

    #[test]
    fn auth_nonce_cache_is_bounded_and_prunes_expired_entries() {
        let mut auth = LanAuthState::new([9u8; 32], "peer-a".into());
        auth.capacity = 2;
        let now = now_ms();
        let body = Value::Null;
        let token = [9u8; 32];
        for index in 0..3 {
            let nonce = random_nonce_hex();
            let sig = sign_lan_request(&token, "get", &body, &nonce, now).unwrap();
            let request = LanRequest {
                cmd: "get".into(),
                peer_id: "peer-a".into(),
                nonce,
                ts: now,
                body: body.clone(),
                sig,
            };
            assert!(auth.verify(&request, now).is_ok(), "request {index}");
            assert!(auth.nonces.lock().unwrap().len() <= 2);
        }
        // Expired nonces are pruned and no longer block a fresh request.
        let later_non_key = auth.nonce_ttl_ms + 1;
        let future = now + later_non_key;
        let nonce = random_nonce_hex();
        let sig = sign_lan_request(&token, "get", &body, &nonce, future).unwrap();
        let request = LanRequest {
            cmd: "get".into(),
            peer_id: "peer-a".into(),
            nonce,
            ts: future,
            body,
            sig,
        };
        assert!(auth.verify(&request, future).is_ok());
        assert_eq!(auth.nonces.lock().unwrap().len(), 1);
    }

    #[test]
    fn auth_state_rejects_replay_stale_and_bad_signature() {
        let token = [7u8; 32];
        let auth = LanAuthState::new(token, "peer-a".into());
        let nonce = random_nonce_hex();
        let now = now_ms();
        let body = json!({"t": 1});
        let sig = sign_lan_request(&token, "ping", &body, &nonce, now).unwrap();
        let request = LanRequest {
            cmd: "ping".into(),
            peer_id: "peer-a".into(),
            nonce: nonce.clone(),
            ts: now,
            body: body.clone(),
            sig: sig.clone(),
        };
        assert!(auth.verify(&request, now).is_ok());
        let replay = auth.verify(&request, now).unwrap_err();
        assert_eq!(replay.code, "replay");

        let stale_nonce = random_nonce_hex();
        let stale_ts = now - LAN_AUTH_WINDOW_MS - 5_000;
        let stale_sig = sign_lan_request(&token, "ping", &body, &stale_nonce, stale_ts).unwrap();
        let stale_request = LanRequest {
            cmd: "ping".into(),
            peer_id: "peer-a".into(),
            nonce: stale_nonce,
            ts: stale_ts,
            body: body.clone(),
            sig: stale_sig,
        };
        assert_eq!(
            auth.verify(&stale_request, now).unwrap_err().code,
            "stale_timestamp"
        );

        let bad_nonce = random_nonce_hex();
        let mut bad_request = request.clone();
        bad_request.nonce = bad_nonce;
        bad_request.ts = now;
        assert_eq!(
            auth.verify(&bad_request, now).unwrap_err().code,
            "unauthorized"
        );

        let other_peer = LanRequest {
            cmd: "ping".into(),
            peer_id: "peer-b".into(),
            ..request
        };
        assert_eq!(
            auth.verify(&other_peer, now).unwrap_err().code,
            "unauthorized"
        );
    }

    #[tokio::test]
    async fn authenticated_two_instances_transfer_jam_mode_and_lww_conflict() {
        let config_a = LanServerConfig::new(IpAddr::from([127, 0, 0, 1]), 0).unwrap();
        let config_b = LanServerConfig::new(IpAddr::from([127, 0, 0, 1]), 0).unwrap();
        let server_a = LanServer::start_with_config(config_a.clone(), sample_initial())
            .await
            .unwrap();
        let server_b = LanServer::start_with_config(config_b.clone(), sample_initial())
            .await
            .unwrap();
        let client_a = LanClient::new(config_a.pairing.clone()).unwrap();
        let client_b = LanClient::new(config_b.pairing.clone()).unwrap();
        let addr_a = server_a.connect_addr().to_string();
        let addr_b = server_b.connect_addr().to_string();

        // Auth ok: get and ping with the paired token.
        let fetched = client_a.get_state(&addr_a).await.unwrap();
        assert_eq!(fetched.track_id.as_deref(), Some("t1"));
        let clock = client_b.ping(&addr_b).await.unwrap();
        assert!(clock.server_time_ms > 0);

        // Instance A pushes a Jam state to instance B (using B's pairing payload); jam_mode
        // survives the transfer.
        let mut jam_state = sample_initial();
        jam_state.jam_mode = true;
        jam_state.position_ms = 55_000;
        jam_state.updated_at_ms = now_ms() + 500;
        let accepted = client_b.set_state(&addr_b, &jam_state).await.unwrap();
        assert!(accepted.jam_mode);
        assert_eq!(accepted.position_ms, 55_000);
        let from_b = client_b.get_state(&addr_b).await.unwrap();
        assert!(from_b.jam_mode);

        // Version conflict (older timestamp) is rejected by LWW: the server state stays newer.
        let mut older = jam_state.clone();
        older.position_ms = 1_000;
        older.updated_at_ms = jam_state.updated_at_ms - 1_000;
        let after_older = client_b.set_state(&addr_b, &older).await.unwrap();
        assert_eq!(after_older.position_ms, 55_000);
        assert!(after_older.jam_mode);

        // Newer timestamp wins and propagates back.
        let mut newer = jam_state.clone();
        newer.position_ms = 77_000;
        newer.updated_at_ms = jam_state.updated_at_ms + 1_000;
        let after_newer = client_b.set_state(&addr_b, &newer).await.unwrap();
        assert_eq!(after_newer.position_ms, 77_000);

        // Wrong token is rejected with 401 semantics and does not leak state.
        let wrong = LanPairing {
            lan_token: "ff".repeat(32),
            ..config_a.pairing.clone()
        };
        let bad_client = LanClient::new(wrong).unwrap();
        let error = bad_client.get_state(&addr_a).await.unwrap_err();
        assert!(error.contains("status 401"), "{error}");
        assert!(error.contains("unauthorized"), "{error}");
        // Server state remains intact after unauthorized attempt.
        assert_eq!(server_a.state().track_id.as_deref(), Some("t1"));

        server_a.stop();
        server_b.stop();
    }

    #[tokio::test]
    async fn rejected_requests_never_include_state_and_replay_is_401() {
        let config = LanServerConfig::new(IpAddr::from([127, 0, 0, 1]), 0).unwrap();
        let server = LanServer::start_with_config(config.clone(), sample_initial())
            .await
            .unwrap();
        let addr = server.local_addr();
        let token = config.pairing.token_bytes().unwrap();
        let now = now_ms();
        let nonce = random_nonce_hex();
        let body = Value::Null;
        let sig = sign_lan_request(&token, "get", &body, &nonce, now).unwrap();
        let request = json!({
            "cmd": "get",
            "peerId": config.pairing.peer_id,
            "nonce": nonce,
            "ts": now,
            "body": body,
            "sig": sig,
        })
        .to_string();

        let first = raw_plain_request(addr, &request).await;
        assert_eq!(first["ok"], json!(true));
        assert!(first.get("state").is_some());

        let replay = raw_plain_request(addr, &request).await;
        assert_eq!(replay["ok"], json!(false));
        assert_eq!(replay["status"], json!(401));
        assert_eq!(replay["error"], json!("replay"));
        assert!(replay.get("state").is_none());

        let stale_ts = now - LAN_AUTH_WINDOW_MS - 1_000;
        let stale_nonce = random_nonce_hex();
        let stale_sig = sign_lan_request(&token, "get", &body, &stale_nonce, stale_ts).unwrap();
        let stale = json!({
            "cmd": "get",
            "peerId": config.pairing.peer_id,
            "nonce": stale_nonce,
            "ts": stale_ts,
            "body": body,
            "sig": stale_sig,
        })
        .to_string();
        let stale_response = raw_plain_request(addr, &stale).await;
        assert_eq!(stale_response["status"], json!(401));
        assert_eq!(stale_response["error"], json!("stale_timestamp"));
        assert!(stale_response.get("state").is_none());

        // Unauthenticated legacy request is rejected without state.
        let legacy = raw_plain_request(addr, "{\"cmd\":\"get\"}").await;
        assert_eq!(legacy["status"], json!(401));
        assert!(legacy.get("state").is_none());

        server.stop();
    }

    #[tokio::test]
    async fn tls_lan_server_accepts_matching_pin_and_rejects_mismatch() {
        let tls = LanTlsIdentity::generate(&["localhost".into(), "127.0.0.1".into()]).unwrap();
        let config = LanServerConfig::new(IpAddr::from([127, 0, 0, 1]), 0)
            .unwrap()
            .with_tls(tls.clone());
        let (server, client, addr) = start_authenticated(config.clone(), sample_initial()).await;
        assert_eq!(
            config.pairing.cert_fingerprint.as_deref(),
            Some(tls.fingerprint_sha256())
        );
        let state = client.get_state(&addr).await.unwrap();
        assert_eq!(state.track_id.as_deref(), Some("t1"));

        // Mismatched pin (valid 64-hex fingerprint, wrong key) is rejected during handshake.
        let wrong_pairing = LanPairing {
            cert_fingerprint: Some("11".repeat(32)),
            ..config.pairing.clone()
        };
        let bad_client = LanClient::new(wrong_pairing).unwrap();
        let error = bad_client.get_state(&addr).await.unwrap_err();
        assert!(error.contains("TLS"), "{error}");

        // Plain legacy client cannot talk to a TLS-only server.
        let legacy_error = lan_get_state(&addr).await.unwrap_err();
        assert!(!legacy_error.is_empty());

        server.stop();
    }
}
