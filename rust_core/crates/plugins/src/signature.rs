//! Ed25519 manifest signatures: trusted keys, strict verification and the `sign_plugin_dir`
//! developer helper.

use std::path::Path;

use ed25519_dalek::{Signature, Signer, SigningKey, VerifyingKey};

use crate::error::PluginError;
use crate::manifest::{decode_signature_hex, is_valid_key_id, validate_entry_name, PluginManifest};

/// A publisher key the host trusts. `public_key_hex` is a 32-byte ed25519 public key in hex.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrustedKey {
    pub id: String,
    pub public_key_hex: String,
}

impl TrustedKey {
    pub fn new(id: impl Into<String>, public_key_hex: impl Into<String>) -> Self {
        Self {
            id: id.into(),
            public_key_hex: public_key_hex.into(),
        }
    }

    /// Decodes the 32-byte public key and builds an ed25519 verifying key.
    pub fn verifying_key(&self) -> Result<VerifyingKey, PluginError> {
        let bytes = hex::decode(self.public_key_hex.trim()).map_err(|_| {
            PluginError::InvalidSignature(format!("trusted key {} is not valid hex", self.id))
        })?;
        let array: [u8; 32] = bytes.try_into().map_err(|_| {
            PluginError::InvalidSignature(format!(
                "trusted key {} must be exactly 32 bytes",
                self.id
            ))
        })?;
        VerifyingKey::from_bytes(&array).map_err(|_| {
            PluginError::InvalidSignature(format!(
                "trusted key {} is not a valid ed25519 public key",
                self.id
            ))
        })
    }
}

/// Verifies `manifest.signature` over the canonical manifest bytes + entry bytes.
///
/// The signature must be present, the signer must be a trusted key id and the ed25519 signature
/// must verify strictly (no malleable signatures). Returns the signer id.
pub fn verify_manifest_signature(
    manifest: &PluginManifest,
    entry_source: &[u8],
    trusted_keys: &[TrustedKey],
) -> Result<String, PluginError> {
    let signer_id = manifest
        .signer
        .as_deref()
        .ok_or(PluginError::Unsigned)?
        .to_string();
    if !is_valid_key_id(&signer_id) {
        return Err(PluginError::UnknownSigner(signer_id));
    }
    let signature_hex = manifest.signature.as_deref().ok_or(PluginError::Unsigned)?;
    let signature_bytes = decode_signature_hex(signature_hex)?;
    let trusted = trusted_keys
        .iter()
        .find(|key| key.id == signer_id)
        .ok_or_else(|| PluginError::UnknownSigner(signer_id.clone()))?;
    let verifying_key = trusted.verifying_key()?;
    let signature = Signature::from_bytes(&signature_bytes);
    let payload = manifest.signing_payload(entry_source)?;
    verifying_key
        .verify_strict(&payload, &signature)
        .map_err(|_| {
            PluginError::InvalidSignature(format!(
                "ed25519 signature from signer {signer_id} does not match the manifest and entry"
            ))
        })?;
    Ok(signer_id)
}

/// Sets `signer` + `signature` on `manifest` for the given entry bytes.
pub fn sign_manifest(
    manifest: &mut PluginManifest,
    entry_source: &[u8],
    key_id: &str,
    signing_key: &SigningKey,
) -> Result<(), PluginError> {
    if !is_valid_key_id(key_id) {
        return Err(PluginError::InvalidManifest(format!(
            "signer key id {key_id:?} is invalid"
        )));
    }
    manifest.signer = Some(key_id.to_string());
    manifest.signature = None;
    let payload = manifest.signing_payload(entry_source)?;
    let signature: Signature = signing_key.sign(&payload);
    manifest.signature = Some(hex::encode(signature.to_bytes()));
    Ok(())
}

/// Signs a plugin directory in place: reads `manifest.json` + the entry file, computes the
/// ed25519 signature and rewrites `manifest.json` with `signer` and `signature`.
///
/// Intended for tests and offline developer tooling; it also validates the manifest before
/// writing. Returns the updated manifest.
pub fn sign_plugin_dir(
    dir: &Path,
    key_id: &str,
    signing_key: &SigningKey,
) -> Result<PluginManifest, PluginError> {
    if !is_valid_key_id(key_id) {
        return Err(PluginError::InvalidManifest(format!(
            "signer key id {key_id:?} is invalid"
        )));
    }
    let manifest_path = dir.join("manifest.json");
    let raw = std::fs::read_to_string(&manifest_path).map_err(|error| {
        PluginError::Io(format!("cannot read {}: {error}", manifest_path.display()))
    })?;
    let mut manifest: PluginManifest = serde_json::from_str(&raw).map_err(|error| {
        PluginError::InvalidManifest(format!("manifest.json is not valid JSON: {error}"))
    })?;
    manifest.validate()?;
    validate_entry_name(&manifest.entry)?;
    let entry_path = dir.join(&manifest.entry);
    let entry_bytes = std::fs::read(&entry_path).map_err(|error| {
        PluginError::Io(format!(
            "cannot read entry {}: {error}",
            entry_path.display()
        ))
    })?;
    sign_manifest(&mut manifest, &entry_bytes, key_id, signing_key)?;
    let serialized = serde_json::to_string_pretty(&manifest)
        .map_err(|error| PluginError::Json(error.to_string()))?;
    std::fs::write(&manifest_path, format!("{serialized}\n")).map_err(|error| {
        PluginError::Io(format!("cannot write {}: {error}", manifest_path.display()))
    })?;
    Ok(manifest)
}

/// Hex-encodes the public key of a signing key (32 bytes, lowercase).
pub fn public_key_hex(signing_key: &SigningKey) -> String {
    hex::encode(signing_key.verifying_key().to_bytes())
}

/// Builds a trusted key entry from a signing key.
pub fn trusted_key_for(key_id: &str, signing_key: &SigningKey) -> TrustedKey {
    TrustedKey::new(key_id, public_key_hex(signing_key))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::manifest::Capability;
    use std::sync::atomic::{AtomicU64, Ordering};

    fn signing_key(seed: u8) -> SigningKey {
        SigningKey::from_bytes(&[seed; 32])
    }

    fn manifest() -> PluginManifest {
        PluginManifest {
            id: "signed-plugin".to_string(),
            name: "Signed Plugin".to_string(),
            version: "0.4.0".to_string(),
            api_version: 1,
            entry: "index.js".to_string(),
            capabilities: vec![Capability::SourceSearch],
            homepage: None,
            description: Some("signature test fixture".to_string()),
            allowed_hosts: vec!["api.example.com".to_string()],
            signature: None,
            signer: None,
        }
    }

    const ENTRY: &[u8] = b"function search(query) { return []; }";

    struct TempDir {
        path: std::path::PathBuf,
    }

    impl TempDir {
        fn new(label: &str) -> Self {
            static COUNTER: AtomicU64 = AtomicU64::new(0);
            let path = std::env::temp_dir().join(format!(
                "omnimusic-plugins-unit-{label}-{}-{}",
                std::process::id(),
                COUNTER.fetch_add(1, Ordering::Relaxed)
            ));
            std::fs::create_dir_all(&path).expect("create temp dir");
            Self { path }
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.path);
        }
    }

    #[test]
    fn sign_and_verify_roundtrip_detects_tampering() {
        let key = signing_key(7);
        let other_key = signing_key(9);
        let mut signed = manifest();
        sign_manifest(&mut signed, ENTRY, "publisher-1", &key).expect("sign manifest");
        let trusted = vec![trusted_key_for("publisher-1", &key)];

        assert_eq!(
            verify_manifest_signature(&signed, ENTRY, &trusted).expect("verify"),
            "publisher-1"
        );

        // Tampered entry bytes.
        assert!(matches!(
            verify_manifest_signature(&signed, b"function search() { return [1]; }", &trusted),
            Err(PluginError::InvalidSignature(_))
        ));

        // Tampered manifest field.
        let mut tampered = signed.clone();
        tampered.name = "Changed".to_string();
        assert!(matches!(
            verify_manifest_signature(&tampered, ENTRY, &trusted),
            Err(PluginError::InvalidSignature(_))
        ));

        // Tampered allowed_hosts (security-critical field).
        let mut widened = signed.clone();
        widened.allowed_hosts.push("evil.example".to_string());
        assert!(matches!(
            verify_manifest_signature(&widened, ENTRY, &trusted),
            Err(PluginError::InvalidSignature(_))
        ));

        // Unknown signer id.
        let unknown_keys = vec![trusted_key_for("other-publisher", &other_key)];
        assert!(matches!(
            verify_manifest_signature(&signed, ENTRY, &unknown_keys),
            Err(PluginError::UnknownSigner(id)) if id == "publisher-1"
        ));

        // Unsigned manifest.
        let mut unsigned = manifest();
        assert!(matches!(
            verify_manifest_signature(&unsigned, ENTRY, &trusted),
            Err(PluginError::Unsigned)
        ));
        unsigned.signer = Some("publisher-1".to_string());
        assert!(matches!(
            verify_manifest_signature(&unsigned, ENTRY, &trusted),
            Err(PluginError::Unsigned)
        ));

        // Signature made by a different key than the claimed signer.
        let mut relabeled = manifest();
        sign_manifest(&mut relabeled, ENTRY, "publisher-1", &other_key).expect("sign");
        let two_keys = vec![
            trusted_key_for("publisher-1", &key),
            trusted_key_for("publisher-2", &other_key),
        ];
        assert!(matches!(
            verify_manifest_signature(&relabeled, ENTRY, &two_keys),
            Err(PluginError::InvalidSignature(_))
        ));

        // Malformed signature hex.
        let mut malformed = signed.clone();
        malformed.signature = Some("zz".repeat(64));
        assert!(matches!(
            verify_manifest_signature(&malformed, ENTRY, &trusted),
            Err(PluginError::InvalidSignature(_))
        ));
        malformed.signature = Some("ab".repeat(32));
        assert!(matches!(
            verify_manifest_signature(&malformed, ENTRY, &trusted),
            Err(PluginError::InvalidSignature(_))
        ));

        // Malformed trusted key.
        let bad_keys = vec![TrustedKey::new("publisher-1", "not-hex")];
        assert!(matches!(
            verify_manifest_signature(&signed, ENTRY, &bad_keys),
            Err(PluginError::InvalidSignature(_))
        ));
        let bad_keys = vec![TrustedKey::new("publisher-1", "ab".repeat(16))];
        assert!(matches!(
            verify_manifest_signature(&signed, ENTRY, &bad_keys),
            Err(PluginError::InvalidSignature(_))
        ));
    }

    #[test]
    fn public_key_hex_is_32_bytes() {
        let key = signing_key(3);
        let hex_key = public_key_hex(&key);
        assert_eq!(hex_key.len(), 64);
        assert!(hex_key.bytes().all(|byte| byte.is_ascii_hexdigit()));
        let trusted = trusted_key_for("publisher-1", &key);
        assert_eq!(trusted.id, "publisher-1");
        assert_eq!(trusted.public_key_hex, hex_key);
    }

    #[test]
    fn sign_plugin_dir_writes_manifest_signature_and_verifies() {
        let dir = TempDir::new("sign-dir");
        let key = signing_key(21);
        let unsigned = manifest();
        std::fs::write(
            dir.path.join("manifest.json"),
            serde_json::to_string_pretty(&unsigned).expect("serialize"),
        )
        .expect("write manifest");
        std::fs::write(dir.path.join("index.js"), ENTRY).expect("write entry");

        let signed = sign_plugin_dir(&dir.path, "publisher-1", &key).expect("sign dir");
        assert_eq!(signed.signer.as_deref(), Some("publisher-1"));
        let signature_hex = signed.signature.clone().expect("signature");
        assert_eq!(signature_hex.len(), 128);

        let stored = std::fs::read_to_string(dir.path.join("manifest.json")).expect("read");
        let parsed: PluginManifest = serde_json::from_str(&stored).expect("parse stored manifest");
        assert_eq!(parsed.signature.as_deref(), Some(signature_hex.as_str()));
        assert_eq!(parsed.signer.as_deref(), Some("publisher-1"));
        let trusted = vec![trusted_key_for("publisher-1", &key)];
        assert_eq!(
            verify_manifest_signature(&parsed, ENTRY, &trusted).expect("verify"),
            "publisher-1"
        );

        // Signing again is deterministic for the same key and payload.
        let again = sign_plugin_dir(&dir.path, "publisher-1", &key).expect("re-sign");
        assert_eq!(again.signature, signed.signature);

        // Invalid key id is rejected before touching files.
        assert!(sign_plugin_dir(&dir.path, "bad key id", &key).is_err());
    }

    #[test]
    fn sign_plugin_dir_rejects_traversal_entry() {
        let dir = TempDir::new("sign-dir-bad");
        let key = signing_key(22);
        let mut bad = manifest();
        bad.entry = "../outside.js".to_string();
        std::fs::write(
            dir.path.join("manifest.json"),
            serde_json::to_string(&bad).expect("serialize"),
        )
        .expect("write manifest");
        assert!(matches!(
            sign_plugin_dir(&dir.path, "publisher-1", &key),
            Err(PluginError::InvalidManifest(_))
        ));
    }
}
