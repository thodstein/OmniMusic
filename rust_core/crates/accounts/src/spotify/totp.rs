//! Spotify web-player TOTP (RFC 6238, HMAC-SHA1, 30 second interval, 6 digits).
//!
//! Ported from `reference/Spotui/spotify/src/main/kotlin/com/metrolist/spotify/SpotifyAuth.kt`
//! (`base32Decode`, `generateTotp`) and checked against the donor test vectors in
//! `SpotifyAuthTotpTest.kt` (RFC 6238 appendix B, SHA-1 secret "12345678901234567890").

use hmac::{Hmac, Mac};
use sha1::Sha1;

const BASE32_ALPHABET: &[u8; 32] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
const PERIOD_SECONDS: u64 = 30;

type HmacSha1 = Hmac<Sha1>;

/// Decodes an RFC 4648 base32 string (case-insensitive, `=` padding ignored, unknown characters
/// skipped), matching the donor `SpotifyAuth.base32Decode` behaviour.
pub fn base32_decode(input: &str) -> Vec<u8> {
    let mut output = Vec::new();
    let mut buffer: u32 = 0;
    let mut bits_left: u32 = 0;

    for byte in input.bytes() {
        let upper = byte.to_ascii_uppercase();
        let Some(value) = BASE32_ALPHABET.iter().position(|c| *c == upper) else {
            continue;
        };
        buffer = (buffer << 5) | value as u32;
        bits_left += 5;
        if bits_left >= 8 {
            bits_left -= 8;
            output.push(((buffer >> bits_left) & 0xFF) as u8);
            buffer &= if bits_left == 0 {
                0
            } else {
                (1u32 << bits_left) - 1
            };
        }
    }
    output
}

/// Generates a 6-digit TOTP code for `secret` at `server_time_sec` (Unix seconds).
pub fn generate_totp(secret: &str, server_time_sec: u64) -> String {
    let key = base32_decode(secret);
    generate_totp_from_key(&key, server_time_sec)
}

/// Generates a 6-digit TOTP code from already decoded key bytes.
pub fn generate_totp_from_key(key: &[u8], server_time_sec: u64) -> String {
    let time_step = server_time_sec / PERIOD_SECONDS;
    let mut time_bytes = [0u8; 8];
    time_bytes.copy_from_slice(&time_step.to_be_bytes());

    let mut mac = match HmacSha1::new_from_slice(key) {
        Ok(mac) => mac,
        Err(_) => return "000000".to_string(),
    };
    mac.update(&time_bytes);
    let hash = mac.finalize().into_bytes();

    let Some(last) = hash.last() else {
        return "000000".to_string();
    };
    let offset = (last & 0x0F) as usize;
    let Some(window) = hash.get(offset..offset + 4) else {
        return "000000".to_string();
    };
    let code = (((window[0] & 0x7F) as u32) << 24)
        | ((window[1] as u32) << 16)
        | ((window[2] as u32) << 8)
        | (window[3] as u32);
    format!("{:06}", code % 1_000_000)
}

#[cfg(test)]
mod tests {
    use super::*;

    // RFC 6238 appendix B, SHA-1 secret "12345678901234567890" in base32.
    const RFC_SECRET: &str = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";

    #[test]
    fn base32_decodes_rfc_secret() {
        assert_eq!(base32_decode(RFC_SECRET), b"12345678901234567890");
        // Lowercase, padding and stray characters behave like the donor decoder.
        assert_eq!(
            base32_decode("gezd gnbv gy3t qojq gezd gnbv gy3t qojq===="),
            b"12345678901234567890"
        );
        assert!(base32_decode("").is_empty());
    }

    #[test]
    fn totp_matches_rfc_vectors() {
        // RFC values are 8 digits; the 6-digit code is their last 6 digits.
        assert_eq!(generate_totp(RFC_SECRET, 59), "287082");
        assert_eq!(generate_totp(RFC_SECRET, 1111111109), "081804");
        assert_eq!(generate_totp(RFC_SECRET, 20000000000), "353130");
        // T=30 and T=59 share the same 30-second counter (1); T=60 is counter 2 (RFC 4226).
        assert_eq!(generate_totp(RFC_SECRET, 30), "287082");
        assert_eq!(generate_totp(RFC_SECRET, 60), "359152");
    }
}
