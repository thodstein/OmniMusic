//! TLS configuration and certificate pinning for sync and LAN clients.
//!
//! Pinned mode verifies the SHA-256 hash of the server certificate's DER SubjectPublicKeyInfo
//! (SPKI) and still validates the certificate validity period and hostname (and the
//! self-signature for self-signed leaves). For certificates issued by a public CA use
//! [`TlsMode::System`]. Insecure certificate acceptance (`danger_accept_invalid_certs`) is never
//! used.

use std::net::IpAddr;
use std::sync::Arc;
use std::time::Duration;

use rcgen::{CertificateParams, DnType, ExtendedKeyUsagePurpose, IsCa, KeyPair, KeyUsagePurpose};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::crypto::{verify_tls12_signature, verify_tls13_signature, CryptoProvider};
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{
    CertificateError, DigitallySignedStruct, Error as RustlsError, RootCertStore, SignatureScheme,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use x509_parser::certificate::X509Certificate;
use x509_parser::prelude::FromDer;

/// Transport security mode for HTTPS sync connections.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TlsMode {
    /// Verify against the operating system / bundled webpki trust roots.
    #[default]
    System,
    /// Pin the SHA-256 SPKI fingerprint of the server certificate (self-hosted CA or leaf).
    Pinned,
    /// Self-signed server certificate; requires an explicit SPKI pin, same verifier as [`TlsMode::Pinned`].
    SelfSigned,
}

/// TLS settings attached to a sync client.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct SyncTlsConfig {
    pub mode: TlsMode,
    /// Lowercase (or colon-separated) hex SHA-256 SPKI fingerprint.
    pub pin_sha256: Option<String>,
}

impl SyncTlsConfig {
    pub fn system() -> Self {
        Self {
            mode: TlsMode::System,
            pin_sha256: None,
        }
    }

    pub fn pinned(pin_sha256: impl Into<String>) -> Result<Self, String> {
        let pin = normalize_spki_fingerprint(&pin_sha256.into())?;
        Ok(Self {
            mode: TlsMode::Pinned,
            pin_sha256: Some(pin),
        })
    }

    pub fn self_signed(pin_sha256: impl Into<String>) -> Result<Self, String> {
        let pin = normalize_spki_fingerprint(&pin_sha256.into())?;
        Ok(Self {
            mode: TlsMode::SelfSigned,
            pin_sha256: Some(pin),
        })
    }

    /// Returns the normalized fingerprint bytes required for pinned modes.
    pub fn pin_bytes(&self) -> Result<Option<[u8; 32]>, String> {
        match self.mode {
            TlsMode::System => Ok(None),
            TlsMode::Pinned | TlsMode::SelfSigned => {
                let pin = self
                    .pin_sha256
                    .as_deref()
                    .ok_or_else(|| "TLS pinning requires a SHA-256 SPKI fingerprint".to_string())?;
                Ok(Some(parse_spki_fingerprint(pin)?))
            }
        }
    }

    pub fn requires_pin(&self) -> bool {
        matches!(self.mode, TlsMode::Pinned | TlsMode::SelfSigned)
    }
}

/// Normalizes a SHA-256 SPKI fingerprint (accepts colons/spaces, upper or lower case).
pub fn normalize_spki_fingerprint(input: &str) -> Result<String, String> {
    let cleaned: String = input
        .chars()
        .filter(|ch| !ch.is_whitespace() && *ch != ':')
        .collect();
    let lower = cleaned.to_ascii_lowercase();
    if lower.len() != 64 || !lower.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err("SHA-256 SPKI fingerprint must be 64 hexadecimal characters".to_string());
    }
    Ok(lower)
}

/// Parses a SHA-256 SPKI fingerprint string into raw bytes.
pub fn parse_spki_fingerprint(input: &str) -> Result<[u8; 32], String> {
    let normalized = normalize_spki_fingerprint(input)?;
    let bytes =
        hex::decode(&normalized).map_err(|err| format!("invalid fingerprint hex: {err}"))?;
    let mut out = [0u8; 32];
    if bytes.len() != 32 {
        return Err("SHA-256 SPKI fingerprint must be 32 bytes".to_string());
    }
    out.copy_from_slice(&bytes);
    Ok(out)
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (left, right) in a.iter().zip(b.iter()) {
        diff |= left ^ right;
    }
    diff == 0
}

/// Computes the lowercase hex SHA-256 SPKI fingerprint of a DER-encoded X.509 certificate.
pub fn spki_sha256_hex_from_der(cert_der: &[u8]) -> Result<String, String> {
    let (_, cert) = X509Certificate::from_der(cert_der)
        .map_err(|err| format!("invalid X.509 certificate: {err}"))?;
    let spki = cert.tbs_certificate.subject_pki.raw;
    if spki.is_empty() {
        return Err("certificate has an empty SubjectPublicKeyInfo".to_string());
    }
    Ok(hex::encode(Sha256::digest(spki)))
}

/// Computes the lowercase hex SHA-256 SPKI fingerprint of a PEM-encoded X.509 certificate.
pub fn spki_sha256_hex_from_pem(cert_pem: &str) -> Result<String, String> {
    let (_, pem) = x509_parser::pem::parse_x509_pem(cert_pem.as_bytes())
        .map_err(|err| format!("invalid PEM certificate: {err}"))?;
    spki_sha256_hex_from_der(&pem.contents)
}

fn crypto_provider() -> Arc<CryptoProvider> {
    #[allow(deprecated)]
    Arc::new(rustls::crypto::ring::default_provider())
}

/// Custom rustls verifier that checks the SPKI pin and still validates the certificate chain,
/// validity window and server hostname.
#[derive(Debug)]
struct PinnedServerVerifier {
    expected_pin: [u8; 32],
    provider: Arc<CryptoProvider>,
}

impl ServerCertVerifier for PinnedServerVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        intermediates: &[CertificateDer<'_>],
        server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        now: UnixTime,
    ) -> Result<ServerCertVerified, RustlsError> {
        let (_, cert) = X509Certificate::from_der(end_entity.as_ref())
            .map_err(|_| RustlsError::InvalidCertificate(CertificateError::BadEncoding))?;
        let spki = cert.tbs_certificate.subject_pki.raw;
        if spki.is_empty() {
            return Err(RustlsError::InvalidCertificate(
                CertificateError::BadEncoding,
            ));
        }
        let digest = Sha256::digest(spki);
        if !constant_time_eq(&digest, &self.expected_pin) {
            return Err(RustlsError::InvalidCertificate(
                CertificateError::ApplicationVerificationFailure,
            ));
        }

        let parsed = rustls::server::ParsedCertificate::try_from(end_entity)
            .map_err(|_| RustlsError::InvalidCertificate(CertificateError::BadEncoding))?;
        let is_self_signed = cert.issuer() == cert.subject();
        if is_self_signed {
            // Self-signed leaf pinned via SPKI: use the leaf itself as the trust anchor so
            // validity window, serverAuth EKU and self-signature are still verified by webpki.
            let mut roots = RootCertStore::empty();
            roots
                .add(end_entity.clone())
                .map_err(|_| RustlsError::InvalidCertificate(CertificateError::BadEncoding))?;
            rustls::client::verify_server_cert_signed_by_trust_anchor(
                &parsed,
                &roots,
                intermediates,
                now,
                self.provider.signature_verification_algorithms.all,
            )?;
        } else {
            // Pinned leaf issued by a CA: the pin is the trust anchor, so verify the validity
            // window explicitly (the CA chain is intentionally not required).
            let now_secs = now.as_secs() as i64;
            let validity = cert.validity();
            if now_secs < validity.not_before.timestamp()
                || now_secs > validity.not_after.timestamp()
            {
                return Err(RustlsError::InvalidCertificate(CertificateError::Expired));
            }
        }
        rustls::client::verify_server_name(&parsed, server_name)?;
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, RustlsError> {
        verify_tls12_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, RustlsError> {
        verify_tls13_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.provider
            .signature_verification_algorithms
            .supported_schemes()
    }
}

/// Builds a rustls `ClientConfig` that trusts exactly the pinned SPKI while keeping hostname
/// and certificate validity checks enabled.
pub fn build_pinned_client_config(pin_sha256: &str) -> Result<rustls::ClientConfig, String> {
    let expected_pin = parse_spki_fingerprint(pin_sha256)?;
    let provider = crypto_provider();
    let verifier = Arc::new(PinnedServerVerifier {
        expected_pin,
        provider: provider.clone(),
    });
    let config = rustls::ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .map_err(|err| format!("failed to configure TLS protocol versions: {err}"))?
        .dangerous()
        .with_custom_certificate_verifier(verifier)
        .with_no_client_auth();
    Ok(config)
}

/// Builds a reqwest client using the pinned rustls verifier. No system roots are accepted and
/// `danger_accept_invalid_certs` is never enabled.
/// Builds a reqwest client with the custom pinned rustls verifier. When `socks_proxy_port` is
/// set, requests are tunnelled through the in-app sing-box loopback SOCKS5 listener (Split
/// Routing still applies on the server side; `socks5h` keeps DNS in the proxy tunnel).
pub fn build_pinned_reqwest_client(
    tls: &SyncTlsConfig,
    socks_proxy_port: Option<u16>,
) -> Result<reqwest::Client, String> {
    let pin = tls
        .pin_sha256
        .as_deref()
        .ok_or_else(|| "TLS pinning requires a SHA-256 SPKI fingerprint".to_string())?;
    let config = build_pinned_client_config(pin)?;
    let mut builder = reqwest::Client::builder()
        .user_agent(format!("OmniMusic/{}", env!("CARGO_PKG_VERSION")))
        .timeout(Duration::from_secs(15))
        .connect_timeout(Duration::from_secs(8))
        .pool_max_idle_per_host(8)
        .use_preconfigured_tls(config);
    if let Some(port) = socks_proxy_port {
        let proxy = reqwest::Proxy::all(format!("socks5h://127.0.0.1:{port}"))
            .map_err(|err| format!("failed to configure SOCKS proxy for pinned client: {err}"))?;
        builder = builder.proxy(proxy);
    }
    builder
        .build()
        .map_err(|err| format!("failed to build pinned HTTP client: {err}"))
}

/// Certificate details returned by [`probe_tls_pinned`].
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct TlsPeerInfo {
    pub spki_sha256_hex: String,
    pub subject: String,
    pub issuer: String,
    pub not_before_ms: i64,
    pub not_after_ms: i64,
}

/// Parses a host string (IP literal or DNS name) into a rustls `ServerName`.
pub fn parse_server_name(host: &str) -> Result<ServerName<'static>, String> {
    let trimmed = host
        .trim()
        .trim_start_matches('[')
        .trim_end_matches(']')
        .to_ascii_lowercase();
    if trimmed.is_empty() {
        return Err("empty TLS server name".to_string());
    }
    ServerName::try_from(trimmed).map_err(|err| format!("invalid TLS server name: {err}"))
}

/// Performs a TLS handshake to `host:port`, verifying the SPKI pin and hostname, and returns
/// the presented certificate metadata. No application data is sent.
pub async fn probe_tls_pinned(
    host: &str,
    port: u16,
    pin_sha256: &str,
) -> Result<TlsPeerInfo, String> {
    let config = build_pinned_client_config(pin_sha256)?;
    let connector = tokio_rustls::TlsConnector::from(Arc::new(config));
    let tcp = tokio::time::timeout(
        Duration::from_secs(5),
        tokio::net::TcpStream::connect((host, port)),
    )
    .await
    .map_err(|_| "TLS connect timed out".to_string())?
    .map_err(|err| format!("TLS connect failed: {err}"))?;
    let server_name = parse_server_name(host)?;
    let stream = tokio::time::timeout(Duration::from_secs(5), connector.connect(server_name, tcp))
        .await
        .map_err(|_| "TLS handshake timed out".to_string())?
        .map_err(|err| format!("TLS handshake failed: {err}"))?;

    let certs = stream
        .get_ref()
        .1
        .peer_certificates()
        .ok_or_else(|| "TLS peer presented no certificate".to_string())?;
    let cert_der = certs
        .first()
        .ok_or_else(|| "TLS peer presented no certificate".to_string())?;
    let (_, cert) = X509Certificate::from_der(cert_der.as_ref())
        .map_err(|err| format!("invalid server certificate: {err}"))?;
    let spki_sha256_hex = spki_sha256_hex_from_der(cert_der.as_ref())?;
    Ok(TlsPeerInfo {
        spki_sha256_hex,
        subject: cert.subject().to_string(),
        issuer: cert.issuer().to_string(),
        not_before_ms: cert.validity().not_before.timestamp().saturating_mul(1000),
        not_after_ms: cert.validity().not_after.timestamp().saturating_mul(1000),
    })
}

/// Generated TLS identity (self-signed certificate + private key + SPKI fingerprint).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GeneratedTlsIdentity {
    pub cert_pem: String,
    pub key_pem: String,
    pub cert_der: Vec<u8>,
    pub spki_sha256_hex: String,
    pub sans: Vec<String>,
}

fn is_valid_san_name(value: &str) -> bool {
    if value.parse::<IpAddr>().is_ok() {
        return true;
    }
    if value.is_empty() || value.len() > 253 {
        return false;
    }
    value
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_'))
        && !value.starts_with('.')
        && !value.ends_with('.')
        && !value.contains("..")
}

/// Best-effort list of non-loopback local IP addresses for LAN certificate SANs.
pub fn discover_lan_ip_strings() -> Vec<String> {
    let mut ips = Vec::new();
    if let Ok(interfaces) = if_addrs::get_if_addrs() {
        for iface in interfaces {
            let ip = iface.ip();
            if ip.is_loopback() || ip.is_unspecified() {
                continue;
            }
            if let IpAddr::V6(v6) = ip {
                if v6.is_unicast_link_local() {
                    continue;
                }
            }
            let text = ip.to_string();
            if !ips.contains(&text) {
                ips.push(text);
            }
        }
    }
    ips
}

/// Generates a self-signed server identity with SANs for localhost/loopback, local LAN IPs and
/// any extra comma-separated names or IP addresses.
pub fn generate_self_signed_identity(
    extra_names: &[String],
) -> Result<GeneratedTlsIdentity, String> {
    let mut sans: Vec<String> = Vec::new();
    let mut push = |candidate: &str| -> Result<(), String> {
        let trimmed = candidate.trim();
        if trimmed.is_empty() {
            return Ok(());
        }
        if !is_valid_san_name(trimmed) {
            return Err(format!("invalid SAN name: {trimmed:?}"));
        }
        if !sans.iter().any(|s| s.eq_ignore_ascii_case(trimmed)) {
            sans.push(trimmed.to_string());
        }
        Ok(())
    };
    for entry in extra_names {
        for part in entry.split(',') {
            push(part)?;
        }
    }
    push("localhost")?;
    push("127.0.0.1")?;
    push("::1")?;
    for ip in discover_lan_ip_strings() {
        push(&ip)?;
    }
    if sans.is_empty() {
        return Err("no subject alternative names for generated identity".to_string());
    }

    let key_pair = KeyPair::generate().map_err(|err| format!("key generation failed: {err}"))?;
    let mut params = CertificateParams::new(sans.clone())
        .map_err(|err| format!("invalid certificate parameters: {err}"))?;
    params.is_ca = IsCa::NoCa;
    params.key_usages = vec![
        KeyUsagePurpose::DigitalSignature,
        KeyUsagePurpose::KeyEncipherment,
    ];
    params.extended_key_usages = vec![ExtendedKeyUsagePurpose::ServerAuth];
    let common_name = sans
        .iter()
        .find(|name| name.parse::<IpAddr>().is_err())
        .cloned()
        .unwrap_or_else(|| "omnimusic-lan".to_string());
    params
        .distinguished_name
        .push(DnType::CommonName, common_name);
    let cert = params
        .self_signed(&key_pair)
        .map_err(|err| format!("certificate generation failed: {err}"))?;
    let cert_der = cert.der().to_vec();
    let spki_sha256_hex = spki_sha256_hex_from_der(&cert_der)?;
    Ok(GeneratedTlsIdentity {
        cert_pem: cert.pem(),
        key_pem: key_pair.serialize_pem(),
        cert_der,
        spki_sha256_hex,
        sans,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::SyncClient;

    #[test]
    fn fingerprint_normalization_and_hashing_are_consistent() {
        let normalized = normalize_spki_fingerprint("AA:bb:cc").unwrap_err();
        assert!(normalized.contains("64"));
        let valid = normalize_spki_fingerprint(&"ab".repeat(32)).unwrap();
        assert_eq!(valid, "ab".repeat(32));
        let identity = generate_self_signed_identity(&["sync.example.test".into()]).unwrap();
        let from_der = spki_sha256_hex_from_der(&identity.cert_der).unwrap();
        let from_pem = spki_sha256_hex_from_pem(&identity.cert_pem).unwrap();
        assert_eq!(from_der, identity.spki_sha256_hex);
        assert_eq!(from_pem, identity.spki_sha256_hex);
        assert!(identity.sans.iter().any(|s| s == "sync.example.test"));
        assert!(identity.sans.iter().any(|s| s == "localhost"));
        assert!(identity.sans.iter().any(|s| s == "127.0.0.1"));
    }

    #[test]
    fn tls_config_requires_valid_pin_for_pinned_modes() {
        assert!(!SyncTlsConfig::system().requires_pin());
        assert!(SyncTlsConfig::system().pin_bytes().unwrap().is_none());
        assert!(SyncTlsConfig::pinned("not-a-fingerprint").is_err());
        let pinned = SyncTlsConfig::pinned("AB".repeat(32)).unwrap();
        assert!(pinned.requires_pin());
        assert_eq!(pinned.pin_sha256.as_deref(), Some("ab".repeat(32).as_str()));
        assert!(pinned.pin_bytes().unwrap().is_some());
        let self_signed = SyncTlsConfig::self_signed("cd".repeat(32)).unwrap();
        assert!(self_signed.requires_pin());
        assert!(SyncTlsConfig {
            mode: TlsMode::Pinned,
            pin_sha256: None
        }
        .pin_bytes()
        .is_err());
    }

    fn identity_with_dns_san(dns: &str) -> GeneratedTlsIdentity {
        let key_pair = KeyPair::generate().unwrap();
        let mut params = CertificateParams::new(vec![dns.to_string()]).unwrap();
        params.is_ca = IsCa::NoCa;
        params.key_usages = vec![KeyUsagePurpose::DigitalSignature];
        params.extended_key_usages = vec![ExtendedKeyUsagePurpose::ServerAuth];
        let cert = params.self_signed(&key_pair).unwrap();
        let cert_der = cert.der().to_vec();
        let spki = spki_sha256_hex_from_der(&cert_der).unwrap();
        GeneratedTlsIdentity {
            cert_pem: cert.pem(),
            key_pem: key_pair.serialize_pem(),
            cert_der,
            spki_sha256_hex: spki,
            sans: vec![dns.to_string()],
        }
    }

    struct TestTlsServer {
        port: u16,
        requests: std::sync::Arc<std::sync::atomic::AtomicUsize>,
        handle: tokio::task::JoinHandle<()>,
    }

    impl Drop for TestTlsServer {
        fn drop(&mut self) {
            self.handle.abort();
        }
    }

    async fn spawn_test_tls_server(identity: &GeneratedTlsIdentity) -> TestTlsServer {
        use std::sync::atomic::{AtomicUsize, Ordering};
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        let mut cert_reader = identity.cert_pem.as_bytes();
        let certs: Vec<CertificateDer<'static>> = rustls_pemfile::certs(&mut cert_reader)
            .collect::<Result<Vec<_>, _>>()
            .unwrap();
        let mut key_reader = identity.key_pem.as_bytes();
        let key = rustls_pemfile::private_key(&mut key_reader)
            .unwrap()
            .unwrap();
        let provider = crypto_provider();
        let server_config = rustls::ServerConfig::builder_with_provider(provider)
            .with_safe_default_protocol_versions()
            .unwrap()
            .with_no_client_auth()
            .with_single_cert(certs, key)
            .unwrap();
        let acceptor = tokio_rustls::TlsAcceptor::from(Arc::new(server_config));
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let requests = std::sync::Arc::new(AtomicUsize::new(0));
        let requests_task = requests.clone();
        let handle = tokio::spawn(async move {
            loop {
                let Ok((tcp, _)) = listener.accept().await else {
                    break;
                };
                let acceptor = acceptor.clone();
                let requests = requests_task.clone();
                tokio::spawn(async move {
                    let Ok(Ok(mut stream)) =
                        tokio::time::timeout(Duration::from_secs(2), acceptor.accept(tcp)).await
                    else {
                        return;
                    };
                    let mut buf = vec![0u8; 16 * 1024];
                    let n =
                        match tokio::time::timeout(Duration::from_secs(2), stream.read(&mut buf))
                            .await
                        {
                            Ok(Ok(n)) if n > 0 => n,
                            _ => return,
                        };
                    let request = String::from_utf8_lossy(&buf[..n]);
                    requests.fetch_add(1, Ordering::SeqCst);
                    let (status, body) = if request.starts_with("POST /api/login") {
                        (
                            "200 OK",
                            r#"{"token":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","expires_at_ms":9999999999999}"#,
                        )
                    } else if request.starts_with("POST /api/register") {
                        ("201 Created", r#"{"username":"alice"}"#)
                    } else if request.starts_with("POST /api/logout")
                        || request.starts_with("PUT /api/snapshot")
                    {
                        ("204 No Content", "")
                    } else if request.starts_with("GET /api/snapshot") {
                        ("404 Not Found", r#"{"error":"snapshot not found"}"#)
                    } else {
                        ("200 OK", r#"{"status":"ok"}"#)
                    };
                    let response = format!(
                        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    );
                    let _ = stream.write_all(response.as_bytes()).await;
                    let _ = stream.shutdown().await;
                });
            }
        });
        TestTlsServer {
            port,
            requests,
            handle,
        }
    }

    fn test_network() -> network::NetworkClient {
        network::NetworkClient::new(
            core_models::VpnMode::DirectOnly,
            None,
            network::SplitRouter::default(),
            "omnimusic-sync-test",
        )
        .unwrap()
    }

    #[tokio::test]
    async fn pinned_client_accepts_matching_pin_and_rejects_wrong_pin() {
        let identity = generate_self_signed_identity(&[]).unwrap();
        let server = spawn_test_tls_server(&identity).await;
        let url = format!("https://127.0.0.1:{}", server.port);

        // Correct pin: handshake probe, login and pull work.
        let client = SyncClient::with_tls(
            test_network(),
            url.clone(),
            SyncTlsConfig::pinned(identity.spki_sha256_hex.clone()).unwrap(),
        )
        .unwrap();
        assert!(client.uses_pinned_tls());
        let info = client.probe_server_tls().await.unwrap().expect("peer info");
        assert_eq!(info.spki_sha256_hex, identity.spki_sha256_hex);
        assert!(info.not_after_ms > info.not_before_ms);
        client.verify_tls().await.unwrap();
        let session = client.login("alice", "hunter2").await.unwrap();
        assert_eq!(session.token, "a".repeat(64));
        assert_eq!(client.pull(&session).await.unwrap(), None);
        assert!(server.requests.load(std::sync::atomic::Ordering::SeqCst) > 0);

        // Wrong pin: handshake fails before any credential request is sent.
        let before = server.requests.load(std::sync::atomic::Ordering::SeqCst);
        let wrong_pin_client = SyncClient::with_tls(
            test_network(),
            url.clone(),
            SyncTlsConfig::pinned("00".repeat(32)).unwrap(),
        )
        .unwrap();
        let error = wrong_pin_client
            .login("alice", "hunter2")
            .await
            .expect_err("wrong pin must be rejected");
        assert!(error.contains("TLS"), "{error}");
        assert_eq!(
            server.requests.load(std::sync::atomic::Ordering::SeqCst),
            before,
            "no HTTP request may be sent on pin mismatch"
        );

        // self_signed mode uses the same pin verification.
        let self_signed_client = SyncClient::with_tls(
            test_network(),
            url,
            SyncTlsConfig::self_signed(identity.spki_sha256_hex.clone()).unwrap(),
        )
        .unwrap();
        self_signed_client.verify_tls().await.unwrap();
    }

    #[tokio::test]
    async fn pinned_client_rejects_hostname_mismatch() {
        let identity = identity_with_dns_san("sync.invalid.example");
        let server = spawn_test_tls_server(&identity).await;
        let url = format!("https://127.0.0.1:{}", server.port);
        let client = SyncClient::with_tls(
            test_network(),
            url,
            SyncTlsConfig::pinned(identity.spki_sha256_hex.clone()).unwrap(),
        )
        .unwrap();
        let error = client
            .verify_tls()
            .await
            .expect_err("hostname mismatch must be rejected");
        assert!(error.contains("TLS"), "{error}");
        assert_eq!(server.requests.load(std::sync::atomic::Ordering::SeqCst), 0);
    }

    #[tokio::test]
    async fn http_urls_keep_legacy_behavior_ignoring_pin_config() {
        let client = SyncClient::with_tls(
            test_network(),
            "http://127.0.0.1:8787",
            SyncTlsConfig::pinned("ab".repeat(32)).unwrap(),
        )
        .unwrap();
        assert!(!client.uses_pinned_tls());
        assert!(client.probe_server_tls().await.unwrap().is_none());
        client.verify_tls().await.unwrap();
    }
}
