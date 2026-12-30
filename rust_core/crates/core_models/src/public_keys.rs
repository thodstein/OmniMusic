//! Embedded public CLIENT credentials of the OmniMusic application.
//!
//! Source of truth: `config/public_keys.json` (compiled in with `include_str!`).
//! These values identify the application to public APIs (Last.fm, AcoustID, InnerTube) and are
//! safe to ship in source and binaries, exactly like other F-Droid reproducible builds do. They
//! are NOT user secrets: user tokens, session keys, passwords and VPN credentials never live in
//! this file and are stored only in `flutter_secure_storage` / Android Keystore.
//!
//! Users can override every value in Settings; an empty or whitespace-only user value falls back
//! to the embedded public credential.

use serde::Deserialize;

const EMBEDDED_PUBLIC_KEYS: &str = include_str!("../../../../config/public_keys.json");

#[derive(Debug, Clone, Deserialize)]
struct PublicKeysFile {
    schema_version: u32,
    lastfm: LastFmKeys,
    acoustid: AcoustIdKeys,
    innertube: InnerTubeKeys,
}

#[derive(Debug, Clone, Deserialize)]
struct LastFmKeys {
    api_key: String,
    api_secret: String,
}

#[derive(Debug, Clone, Deserialize)]
struct AcoustIdKeys {
    application_key: String,
}

#[derive(Debug, Clone, Deserialize)]
struct InnerTubeKeys {
    public_web_key: String,
}

fn embedded() -> PublicKeysFile {
    let parsed: PublicKeysFile = serde_json::from_str(EMBEDDED_PUBLIC_KEYS)
        .expect("embedded config/public_keys.json must be valid JSON");
    assert_eq!(
        parsed.schema_version, 1,
        "unsupported public_keys.json schema_version"
    );
    parsed
}

/// The embedded Last.fm public application key.
pub fn lastfm_api_key() -> String {
    embedded().lastfm.api_key
}

/// The embedded Last.fm public application shared secret.
pub fn lastfm_api_secret() -> String {
    embedded().lastfm.api_secret
}

/// Fills empty/whitespace-only Last.fm credentials with the embedded public application pair.
pub fn resolve_lastfm(api_key: &str, api_secret: &str) -> (String, String) {
    let key = if api_key.trim().is_empty() {
        lastfm_api_key()
    } else {
        api_key.trim().to_string()
    };
    let secret = if api_secret.trim().is_empty() {
        lastfm_api_secret()
    } else {
        api_secret.trim().to_string()
    };
    (key, secret)
}

/// The embedded AcoustID application key.
pub fn acoustid_application_key() -> String {
    embedded().acoustid.application_key
}

/// Fills an empty AcoustID key with the embedded public application key.
pub fn resolve_acoustid(client_key: &str) -> String {
    if client_key.trim().is_empty() {
        acoustid_application_key()
    } else {
        client_key.trim().to_string()
    }
}

/// The public YouTube InnerTube web client key embedded in `youtube.com` pages.
pub fn innertube_web_key() -> String {
    embedded().innertube.public_web_key
}

/// JSON catalog of the embedded public keys, served to the Flutter/native clients so they can
/// prefill Settings without duplicating the values.
pub fn public_keys_json() -> String {
    EMBEDDED_PUBLIC_KEYS.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn embedded_public_keys_are_present_and_well_formed() {
        let keys = embedded();
        assert_eq!(keys.lastfm.api_key.len(), 32);
        assert_eq!(keys.lastfm.api_secret.len(), 32);
        assert!(!keys.acoustid.application_key.is_empty());
        assert!(keys.innertube.public_web_key.starts_with("AIza"));
    }

    #[test]
    fn empty_user_values_fall_back_to_embedded_credentials() {
        let (key, secret) = resolve_lastfm("  ", "");
        assert_eq!(key, lastfm_api_key());
        assert_eq!(secret, lastfm_api_secret());
        let (custom_key, custom_secret) = resolve_lastfm(" user-key ", " user-secret ");
        assert_eq!(custom_key, "user-key");
        assert_eq!(custom_secret, "user-secret");
        assert_eq!(resolve_acoustid(""), acoustid_application_key());
        assert_eq!(resolve_acoustid(" custom "), "custom");
    }

    #[test]
    fn public_keys_json_round_trips_and_has_no_user_secrets() {
        let value: serde_json::Value = serde_json::from_str(&public_keys_json()).unwrap();
        assert_eq!(value["schema_version"], 1);
        let object = value.as_object().unwrap();
        let credential_sections: Vec<&String> = object
            .keys()
            .filter(|key| matches!(key.as_str(), "lastfm" | "acoustid" | "innertube"))
            .collect();
        assert_eq!(credential_sections.len(), 3);
        for section in credential_sections {
            let entry = value[section].as_object().unwrap();
            for field in entry.keys() {
                let lower = field.to_ascii_lowercase();
                assert!(
                    !lower.contains("token")
                        && !lower.contains("password")
                        && !lower.contains("session")
                        && !lower.contains("private"),
                    "public key section must not contain user secrets: {section}.{field}"
                );
            }
        }
    }
}
