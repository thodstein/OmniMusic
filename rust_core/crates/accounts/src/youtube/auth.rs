//! YouTube cookie validation and SAPISIDHASH request authorization.
//!
//! Ported from `reference/Free-Music-Player/Sources/Muzify/Core/YTAccount.swift`
//! (`YTAccount.save(header:)`, `authHeaders(origin:)`, `value(_:in:)`) and the YumaPlayer
//! `YoutubeiRequestAuthentication` donor (`SAPISIDHASH <ts>_<sha1>`).

use sha1::{Digest, Sha1};

/// Origin used by the YouTube Music web client for `Origin`, `X-Origin` and the SAPISIDHASH
/// payload.
pub const YOUTUBE_MUSIC_ORIGIN: &str = "https://music.youtube.com";

/// Validates and normalizes a raw `Cookie` header for a YouTube account.
///
/// Accepts an optional `Cookie:` prefix, rejects multi-line input, drops blank cookie parts and
/// requires `SAPISID` or `__Secure-3PAPISID`. Returns the normalized `name=value; name=value`
/// header. Error messages never echo cookie values.
pub fn validate_cookie(raw: &str) -> Result<String, String> {
    if raw.contains('\r') || raw.contains('\n') {
        return Err("YouTube cookie must be a single header line".to_string());
    }
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err("YouTube cookie is empty".to_string());
    }
    let without_prefix = if trimmed
        .get(..7)
        .is_some_and(|prefix| prefix.eq_ignore_ascii_case("cookie:"))
    {
        // `get(7..)` is always `Some` once the 7-byte ASCII prefix matched at a char boundary.
        trimmed.get(7..).unwrap_or("").trim()
    } else {
        trimmed
    };
    if without_prefix.is_empty() {
        return Err("YouTube cookie is empty after the Cookie: prefix".to_string());
    }
    let mut parts: Vec<String> = Vec::new();
    for part in without_prefix.split(';') {
        let part = part.trim();
        if part.is_empty() || !part.contains('=') {
            continue;
        }
        parts.push(part.to_string());
    }
    if parts.is_empty() {
        return Err("YouTube cookie has no name=value pairs".to_string());
    }
    let normalized = parts.join("; ");
    if cookie_value(&normalized, "SAPISID").is_none()
        && cookie_value(&normalized, "__Secure-3PAPISID").is_none()
    {
        return Err("YouTube cookie must contain SAPISID or __Secure-3PAPISID".to_string());
    }
    Ok(normalized)
}

/// Returns the non-empty value of `name` inside a normalized cookie header.
pub fn cookie_value(header: &str, name: &str) -> Option<String> {
    for part in header.split(';') {
        let part = part.trim();
        let Some((key, value)) = part.split_once('=') else {
            continue;
        };
        if key.trim() == name {
            let value = value.trim();
            if !value.is_empty() {
                return Some(value.to_string());
            }
        }
    }
    None
}

/// Computes `<timestamp>_<sha1-hex>` where the digest is `SHA1("{ts} {secret} {origin}")`.
pub fn sapisid_hash(secret: &str, origin: &str, timestamp_secs: i64) -> String {
    let payload = format!("{timestamp_secs} {secret} {origin}");
    let digest = Sha1::digest(payload.as_bytes());
    format!("{timestamp_secs}_{}", hex::encode(digest))
}

/// Builds the `Authorization` header value (`SAPISIDHASH ...`, plus `SAPISID1PHASH` /
/// `SAPISID3PHASH` when the matching cookies exist), or `None` when the cookie has no SAPISID.
pub fn youtube_authorization(
    cookie_header: &str,
    origin: &str,
    timestamp_secs: i64,
) -> Option<String> {
    let mut parts: Vec<String> = Vec::new();
    if let Some(secret) = cookie_value(cookie_header, "SAPISID")
        .or_else(|| cookie_value(cookie_header, "__Secure-3PAPISID"))
    {
        parts.push(format!(
            "SAPISIDHASH {}",
            sapisid_hash(&secret, origin, timestamp_secs)
        ));
    }
    if let Some(secret) = cookie_value(cookie_header, "__Secure-1PAPISID") {
        parts.push(format!(
            "SAPISID1PHASH {}",
            sapisid_hash(&secret, origin, timestamp_secs)
        ));
    }
    if let Some(secret) = cookie_value(cookie_header, "__Secure-3PAPISID") {
        parts.push(format!(
            "SAPISID3PHASH {}",
            sapisid_hash(&secret, origin, timestamp_secs)
        ));
    }
    if parts.is_empty() {
        None
    } else {
        Some(parts.join(" "))
    }
}

/// Builds the full InnerTube authentication header set:
/// `Cookie`, `Authorization`, `X-Origin`, `X-Goog-AuthUser`.
pub fn youtube_auth_headers(
    cookie_header: &str,
    origin: &str,
    timestamp_secs: i64,
) -> Option<Vec<(String, String)>> {
    let authorization = youtube_authorization(cookie_header, origin, timestamp_secs)?;
    Some(vec![
        ("Cookie".to_string(), cookie_header.to_string()),
        ("Authorization".to_string(), authorization),
        ("X-Origin".to_string(), origin.to_string()),
        ("X-Goog-AuthUser".to_string(), "0".to_string()),
    ])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validate_cookie_normalizes_prefix_and_spacing() {
        let raw =
            "Cookie:  SAPISID=secret-sapisid ;  __Secure-3PAPISID=secret-3papi ; SID=other; ; ";
        let normalized = validate_cookie(raw).expect("valid cookie");
        assert_eq!(
            normalized,
            "SAPISID=secret-sapisid; __Secure-3PAPISID=secret-3papi; SID=other"
        );
        assert_eq!(
            validate_cookie("__Secure-3PAPISID=only-3papi-value").expect("3papi fallback"),
            "__Secure-3PAPISID=only-3papi-value"
        );
        assert_eq!(
            validate_cookie("cookie:SAPISID=lower").expect("case-insensitive prefix"),
            "SAPISID=lower"
        );
    }

    #[test]
    fn validate_cookie_rejects_missing_sapisid_and_multiline_values() {
        let err = validate_cookie("SID=abc; HSID=def").expect_err("missing SAPISID must fail");
        assert!(err.contains("SAPISID"), "{err}");
        assert!(
            !err.contains("abc"),
            "error must not echo cookie values: {err}"
        );
        let err = validate_cookie("SAPISID=abc\r\nX-Injected: 1").expect_err("multiline fails");
        assert!(
            err.to_ascii_lowercase().contains("single header line"),
            "{err}"
        );
        let err = validate_cookie("SAPISID=   ").expect_err("empty value fails");
        assert!(!err.contains("SAPISID=   "), "{err}");
        assert!(validate_cookie("").is_err());
        assert!(validate_cookie("Cookie:   ").is_err());
        assert!(validate_cookie("no-equals-sign").is_err());
    }

    #[test]
    fn validate_cookie_handles_non_ascii_input_without_panicking() {
        // Multi-byte characters straddling the 7-byte `Cookie:` prefix boundary must not panic.
        let cyrillic = "привет=мир; SAPISID=секретное-значение";
        assert_eq!(
            validate_cookie(cyrillic).expect("non-ASCII cookie with SAPISID is accepted"),
            "привет=мир; SAPISID=секретное-значение"
        );
        let emoji = "😀😀SAPISID=секрет";
        let err = validate_cookie(emoji).expect_err("emoji-prefixed name is not SAPISID");
        assert!(err.contains("SAPISID"), "{err}");
        assert!(!err.contains("секрет"), "{err}");
        assert!(validate_cookie("😀😀😀").is_err());
        assert!(validate_cookie("кириллица").is_err());
        // A real `Cookie:` prefix followed by non-ASCII values still normalizes.
        assert_eq!(
            validate_cookie("Cookie: SAPISID=значение; SID=значение-2")
                .expect("prefixed non-ASCII cookie"),
            "SAPISID=значение; SID=значение-2"
        );
        // The prefix is only stripped at a char boundary; `cooki` + multibyte is not a prefix.
        assert!(validate_cookie("cookié:SAPISID=abc").is_err());
    }

    #[test]
    fn sapisid_hash_matches_fixed_vectors() {
        // Vectors computed independently with SHA-1 over "{ts} {secret} {origin}".
        assert_eq!(
            sapisid_hash(
                "SAPISID_SECRET_TEST",
                "https://music.youtube.com",
                1700000000
            ),
            "1700000000_219d4fd433ee6e6f0b0638b4ee71ea9113ff3fb1"
        );
        assert_eq!(
            sapisid_hash("PAPISID1_TEST", "https://music.youtube.com", 1700003600),
            "1700003600_9bfa6e8a17844978d5dc7a3535f8755f0cbb5486"
        );
        assert_eq!(
            sapisid_hash("THREE_TEST", "https://music.youtube.com", 1700000000),
            "1700000000_e3846a21b238c53658227a2d8fd2fc1f96d50a52"
        );
    }

    #[test]
    fn authorization_combines_sapisid_papi_hashes() {
        let cookie = "SAPISID=SAPISID_SECRET_TEST; __Secure-1PAPISID=PAPISID1_TEST; __Secure-3PAPISID=THREE_TEST";
        let authorization = youtube_authorization(cookie, "https://music.youtube.com", 1700000000)
            .expect("authorization header");
        assert_eq!(
            authorization,
            "SAPISIDHASH 1700000000_219d4fd433ee6e6f0b0638b4ee71ea9113ff3fb1 \
             SAPISID1PHASH 1700000000_bb36cfe2e73c1cac8cf6b7572ce59e4f287e86be \
             SAPISID3PHASH 1700000000_e3846a21b238c53658227a2d8fd2fc1f96d50a52"
        );
        assert!(youtube_authorization("SID=abc", "https://music.youtube.com", 1).is_none());
        let headers = youtube_auth_headers(
            "SAPISID=SAPISID_SECRET_TEST",
            "https://music.youtube.com",
            1700000000,
        )
        .expect("headers");
        let names: Vec<&str> = headers.iter().map(|(name, _)| name.as_str()).collect();
        assert_eq!(
            names,
            ["Cookie", "Authorization", "X-Origin", "X-Goog-AuthUser"]
        );
    }
}
