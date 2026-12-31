//! TLS support for the sync server: PEM certificates, generated self-signed identities
//! and SHA-256 SPKI fingerprints for client pinning.

use std::net::IpAddr;
use std::path::{Path, PathBuf};

use axum_server::tls_rustls::RustlsConfig;
use rcgen::{CertificateParams, DnType, ExtendedKeyUsagePurpose, IsCa, KeyPair, KeyUsagePurpose};
use sha2::{Digest, Sha256};
use x509_parser::certificate::X509Certificate;
use x509_parser::prelude::FromDer;

/// Environment variable selecting the transport security mode.
pub const ENV_TLS_MODE: &str = "OMNIMUSIC_SYNC_TLS";
/// Environment variable with the PEM certificate path.
pub const ENV_TLS_CERT: &str = "OMNIMUSIC_SYNC_CERT";
/// Environment variable with the PEM private key path.
pub const ENV_TLS_KEY: &str = "OMNIMUSIC_SYNC_KEY";
/// Environment variable with the self-signed host/IP list (`host[,ip]`).
pub const ENV_SELF_SIGNED: &str = "OMNIMUSIC_SYNC_SELF_SIGNED";
/// Base data directory for generated TLS material (`<data>/tls/`).
pub const ENV_DATA_DIR: &str = "OMNIMUSIC_SYNC_DATA";
/// Default data directory.
pub const DEFAULT_DATA_DIR: &str = "data";

/// Transport security mode for the sync server.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TlsMode {
    /// Plain HTTP (intended for loopback or a TLS-terminating reverse proxy).
    Off,
    /// PEM certificate + private key files (`RustlsConfig::from_pem_file`).
    Pem,
    /// Generated self-signed certificate stored under `<data>/tls/`.
    SelfSigned,
    /// ACME (TLS-ALPN-01/HTTP-01). Not compiled in this build; returns a clear startup error.
    Acme,
}

impl TlsMode {
    pub fn parse(value: &str) -> Result<Self, String> {
        match value.trim().to_ascii_lowercase().as_str() {
            "" | "off" => Ok(Self::Off),
            "pem" => Ok(Self::Pem),
            "self-signed" | "self_signed" | "selfsigned" => Ok(Self::SelfSigned),
            "acme" => Ok(Self::Acme),
            other => Err(format!(
                "invalid {ENV_TLS_MODE} value {other:?}: expected off, pem, self-signed or acme"
            )),
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Off => "off",
            Self::Pem => "pem",
            Self::SelfSigned => "self-signed",
            Self::Acme => "acme",
        }
    }
}

/// Generated or loaded certificate material.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SelfSignedMaterial {
    pub cert_pem: String,
    pub key_pem: String,
    pub cert_der: Vec<u8>,
    pub spki_sha256_hex: String,
    pub sans: Vec<String>,
}

/// SHA-256 fingerprint (lowercase hex) of the DER-encoded SubjectPublicKeyInfo of a certificate.
pub fn spki_sha256_hex(cert_der: &[u8]) -> Result<String, String> {
    let (_, cert) = X509Certificate::from_der(cert_der)
        .map_err(|err| format!("invalid X.509 certificate: {err}"))?;
    let spki = cert.tbs_certificate.subject_pki.raw;
    if spki.is_empty() {
        return Err("certificate has an empty SubjectPublicKeyInfo".to_string());
    }
    Ok(hex::encode(Sha256::digest(spki)))
}

/// Decodes a PEM certificate (`-----BEGIN CERTIFICATE-----`) into DER bytes.
pub fn cert_pem_to_der(cert_pem: &str) -> Result<Vec<u8>, String> {
    let (_, pem) = x509_parser::pem::parse_x509_pem(cert_pem.as_bytes())
        .map_err(|err| format!("invalid PEM certificate: {err}"))?;
    if pem.contents.is_empty() {
        return Err("PEM certificate is empty".to_string());
    }
    Ok(pem.contents)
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

/// Splits a comma/whitespace separated host list and appends local names and LAN IPs.
pub fn build_sans(hosts: &[String]) -> Result<Vec<String>, String> {
    let mut sans: Vec<String> = Vec::new();
    let mut push = |candidate: &str| -> Result<(), String> {
        let trimmed = candidate.trim();
        if trimmed.is_empty() {
            return Ok(());
        }
        if !is_valid_san_name(trimmed) {
            return Err(format!(
                "invalid hostname or IP address in SAN list: {trimmed:?}"
            ));
        }
        if !sans
            .iter()
            .any(|existing| existing.eq_ignore_ascii_case(trimmed))
        {
            sans.push(trimmed.to_string());
        }
        Ok(())
    };

    for host in hosts {
        for part in host.split(',') {
            push(part)?;
        }
    }
    // Always include local hostnames and loopback addresses so local clients can pin.
    push("localhost")?;
    push("127.0.0.1")?;
    push("::1")?;
    for ip in discover_lan_ips() {
        push(&ip.to_string())?;
    }
    if sans.is_empty() {
        return Err("no subject alternative names were provided".to_string());
    }
    Ok(sans)
}

/// Best-effort enumeration of non-loopback local IP addresses for certificate SANs.
pub fn discover_lan_ips() -> Vec<IpAddr> {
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
            if !ips.contains(&ip) {
                ips.push(ip);
            }
        }
    }
    ips
}

/// Generates a self-signed certificate (ECDSA P-256 via `ring`) with the given SANs.
pub fn generate_self_signed(hosts: &[String]) -> Result<SelfSignedMaterial, String> {
    let sans = build_sans(hosts)?;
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
        .unwrap_or_else(|| "omnimusic-sync".to_string());
    params
        .distinguished_name
        .push(DnType::CommonName, common_name);

    let cert = params
        .self_signed(&key_pair)
        .map_err(|err| format!("self-signed certificate generation failed: {err}"))?;
    let cert_der = cert.der().to_vec();
    let spki_sha256_hex = spki_sha256_hex(&cert_der)?;
    Ok(SelfSignedMaterial {
        cert_pem: cert.pem(),
        key_pem: key_pair.serialize_pem(),
        cert_der,
        spki_sha256_hex,
        sans,
    })
}

/// Returns the default directory for generated TLS material (`<data>/tls`).
pub fn default_tls_dir() -> PathBuf {
    let data_dir = std::env::var(ENV_DATA_DIR).unwrap_or_else(|_| DEFAULT_DATA_DIR.to_string());
    PathBuf::from(data_dir).join("tls")
}

fn write_secret_file(path: &Path, contents: &str) -> Result<(), String> {
    #[cfg(unix)]
    {
        use std::io::Write;
        use std::os::unix::fs::OpenOptionsExt;
        let mut file = std::fs::OpenOptions::new()
            .create(true)
            .write(true)
            .truncate(true)
            .mode(0o600)
            .open(path)
            .map_err(|err| format!("failed to create {}: {err}", path.display()))?;
        file.write_all(contents.as_bytes())
            .map_err(|err| format!("failed to write {}: {err}", path.display()))?;
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))
            .map_err(|err| format!("failed to chmod {}: {err}", path.display()))?;
    }
    #[cfg(not(unix))]
    {
        std::fs::write(path, contents)
            .map_err(|err| format!("failed to write {}: {err}", path.display()))?;
    }
    Ok(())
}

/// Loads `<dir>/cert.pem` + `<dir>/key.pem` if both exist, otherwise generates a new
/// self-signed pair and writes it with 0600 permissions on Unix.
pub fn load_or_generate_self_signed(
    dir: &Path,
    hosts: &[String],
) -> Result<(SelfSignedMaterial, bool), String> {
    let cert_path = dir.join("cert.pem");
    let key_path = dir.join("key.pem");
    if cert_path.is_file() && key_path.is_file() {
        let cert_pem = std::fs::read_to_string(&cert_path)
            .map_err(|err| format!("failed to read {}: {err}", cert_path.display()))?;
        let key_pem = std::fs::read_to_string(&key_path)
            .map_err(|err| format!("failed to read {}: {err}", key_path.display()))?;
        if !key_pem.contains("PRIVATE KEY") {
            return Err(format!(
                "{} does not contain a PEM private key; delete it and restart to regenerate",
                key_path.display()
            ));
        }
        let cert_der = cert_pem_to_der(&cert_pem)?;
        let spki_sha256_hex = spki_sha256_hex(&cert_der)?;
        let sans = build_sans(hosts)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            for path in [&cert_path, &key_path] {
                let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600));
            }
        }
        return Ok((
            SelfSignedMaterial {
                cert_pem,
                key_pem,
                cert_der,
                spki_sha256_hex,
                sans,
            },
            false,
        ));
    }

    let material = generate_self_signed(hosts)?;
    std::fs::create_dir_all(dir)
        .map_err(|err| format!("failed to create {}: {err}", dir.display()))?;
    write_secret_file(&cert_path, &material.cert_pem)?;
    write_secret_file(&key_path, &material.key_pem)?;
    Ok((material, true))
}

/// Loads PEM files into an `axum-server` rustls configuration.
pub async fn load_pem_config(cert_path: &Path, key_path: &Path) -> Result<RustlsConfig, String> {
    if !cert_path.is_file() {
        return Err(format!(
            "TLS certificate file not found: {} (set {ENV_TLS_CERT} or --tls-cert)",
            cert_path.display()
        ));
    }
    if !key_path.is_file() {
        return Err(format!(
            "TLS private key file not found: {} (set {ENV_TLS_KEY} or --tls-key)",
            key_path.display()
        ));
    }
    RustlsConfig::from_pem_file(cert_path, key_path)
        .await
        .map_err(|err| {
            format!(
                "failed to load TLS PEM files ({} / {}): {err}",
                cert_path.display(),
                key_path.display()
            )
        })
}

/// Builds a rustls configuration from in-memory PEM material (used for self-signed mode).
pub async fn load_pem_config_from_material(
    cert_pem: &str,
    key_pem: &str,
) -> Result<RustlsConfig, String> {
    RustlsConfig::from_pem(cert_pem.as_bytes().to_vec(), key_pem.as_bytes().to_vec())
        .await
        .map_err(|err| format!("failed to build TLS configuration from PEM material: {err}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tls_mode_parses_known_values_and_rejects_unknown() {
        assert_eq!(TlsMode::parse("off").unwrap(), TlsMode::Off);
        assert_eq!(TlsMode::parse("").unwrap(), TlsMode::Off);
        assert_eq!(TlsMode::parse("PEM").unwrap(), TlsMode::Pem);
        assert_eq!(TlsMode::parse("self-signed").unwrap(), TlsMode::SelfSigned);
        assert_eq!(TlsMode::parse("self_signed").unwrap(), TlsMode::SelfSigned);
        assert_eq!(TlsMode::parse("acme").unwrap(), TlsMode::Acme);
        assert!(TlsMode::parse("bogus").is_err());
    }

    #[test]
    fn generated_self_signed_cert_has_expected_sans_and_fingerprint() {
        let material = generate_self_signed(&["sync.example.test".into(), "10.0.0.5".into()])
            .expect("generate cert");
        assert!(material.sans.iter().any(|s| s == "sync.example.test"));
        assert!(material.sans.iter().any(|s| s == "10.0.0.5"));
        assert!(material.sans.iter().any(|s| s == "localhost"));
        assert!(material.sans.iter().any(|s| s == "127.0.0.1"));
        assert_eq!(material.spki_sha256_hex.len(), 64);
        assert_eq!(
            spki_sha256_hex(&material.cert_der).unwrap(),
            material.spki_sha256_hex
        );
        assert!(material.cert_pem.contains("BEGIN CERTIFICATE"));
        assert!(material.key_pem.contains("BEGIN PRIVATE KEY"));
    }

    #[test]
    fn load_or_generate_reuses_existing_material() {
        let dir = tempfile::tempdir().expect("tempdir");
        let tls_dir = dir.path().join("tls");
        let hosts = vec!["localhost".to_string()];
        let (first, generated) = load_or_generate_self_signed(&tls_dir, &hosts).unwrap();
        assert!(generated);
        let (second, generated_again) = load_or_generate_self_signed(&tls_dir, &hosts).unwrap();
        assert!(!generated_again);
        assert_eq!(first.spki_sha256_hex, second.spki_sha256_hex);
        assert!(tls_dir.join("cert.pem").is_file());
        assert!(tls_dir.join("key.pem").is_file());
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            for name in ["cert.pem", "key.pem"] {
                let mode = std::fs::metadata(tls_dir.join(name))
                    .unwrap()
                    .permissions()
                    .mode()
                    & 0o777;
                assert_eq!(mode, 0o600, "{name} must be 0600");
            }
        }
    }

    #[test]
    fn build_sans_rejects_invalid_names() {
        assert!(build_sans(&["bad host".into()]).is_err());
        assert!(build_sans(&["nice.example".into()]).is_ok());
    }
}
