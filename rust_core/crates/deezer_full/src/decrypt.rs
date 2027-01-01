//! Blowfish `BF_CBC_STRIPE` decryption for Deezer CDN streams.
//!
//! Ported from OpenDeezer commit `0e89f86` (`internal/deezer/decrypt.go`,
//! `internal/deezer/decrypt_test.go`). Deezer encrypts every third 2048-byte
//! chunk with Blowfish-CBC using a fixed IV reset per chunk; the other chunks
//! and any trailing partial chunk are plaintext.

use blowfish::cipher::{Block, BlockDecrypt, BlockEncrypt, KeyInit};
use blowfish::Blowfish;
use md5::{Digest, Md5};

/// Size of one BF_CBC_STRIPE chunk in bytes.
pub const CHUNK_SIZE: usize = 2048;

/// Blowfish CBC block size in bytes.
const BLOCK_SIZE: usize = 8;

/// Fixed key-derivation secret used by Deezer's stripe cipher.
const SECRET: &[u8; 16] = b"g4el58wc0zvf9na1";

/// Fixed per-chunk CBC IV (reset for every encrypted chunk).
pub const STRIPE_IV: [u8; BLOCK_SIZE] = [0, 1, 2, 3, 4, 5, 6, 7];

/// Derives the per-track Blowfish key:
/// `key[i] = md5hex(track_id)[i] ^ md5hex(track_id)[i + 16] ^ secret[i]`.
pub fn blowfish_key(track_id: &str) -> [u8; 16] {
    let digest = Md5::digest(track_id.as_bytes());
    let hex = hex::encode(digest);
    let bytes = hex.as_bytes();
    let mut key = [0u8; 16];
    for (i, slot) in key.iter_mut().enumerate() {
        *slot = bytes[i] ^ bytes[i + 16] ^ SECRET[i];
    }
    key
}

fn cipher_from_key(key: &[u8]) -> Result<Blowfish, String> {
    Blowfish::new_from_slice(key)
        .map_err(|_| "Deezer: некорректная длина ключа Blowfish".to_string())
}

fn decrypt_block(cipher: &Blowfish, block: &[u8], previous: &[u8; BLOCK_SIZE]) -> [u8; BLOCK_SIZE] {
    let mut buf = Block::<Blowfish>::default();
    buf.copy_from_slice(block);
    cipher.decrypt_block(&mut buf);
    let mut out = [0u8; BLOCK_SIZE];
    for i in 0..BLOCK_SIZE {
        out[i] = buf[i] ^ previous[i];
    }
    out
}

fn encrypt_block(cipher: &Blowfish, block: &[u8], previous: &[u8; BLOCK_SIZE]) -> [u8; BLOCK_SIZE] {
    let mut buf = Block::<Blowfish>::default();
    for i in 0..BLOCK_SIZE {
        buf[i] = block[i] ^ previous[i];
    }
    cipher.encrypt_block(&mut buf);
    let mut out = [0u8; BLOCK_SIZE];
    out.copy_from_slice(&buf);
    out
}

/// Decrypts one BF_CBC_STRIPE chunk (a whole 2048-byte block, or any multiple of
/// 8 bytes for test vectors) with the fixed per-chunk IV.
pub fn decrypt_chunk_cbc(key: &[u8; 16], chunk: &[u8]) -> Result<Vec<u8>, String> {
    if chunk.is_empty() || !chunk.len().is_multiple_of(BLOCK_SIZE) {
        return Err(format!(
            "Deezer: размер зашифрованного чанка должен быть кратен {BLOCK_SIZE} байтам"
        ));
    }
    let cipher = cipher_from_key(key)?;
    let mut out = Vec::with_capacity(chunk.len());
    let mut previous = STRIPE_IV;
    for block in chunk.as_chunks::<BLOCK_SIZE>().0 {
        let plain = decrypt_block(&cipher, block, &previous);
        out.extend_from_slice(&plain);
        previous.copy_from_slice(block);
    }
    Ok(out)
}

/// Inverse of [`decrypt_chunk_cbc`]: encrypts one chunk with the stripe CBC
/// construction. Used for fixture/vector tests and local verification.
pub fn encrypt_chunk_cbc(key: &[u8; 16], chunk: &[u8]) -> Result<Vec<u8>, String> {
    if chunk.is_empty() || !chunk.len().is_multiple_of(BLOCK_SIZE) {
        return Err(format!(
            "Deezer: размер открытого чанка должен быть кратен {BLOCK_SIZE} байтам"
        ));
    }
    let cipher = cipher_from_key(key)?;
    let mut out = Vec::with_capacity(chunk.len());
    let mut previous = STRIPE_IV;
    for block in chunk.as_chunks::<BLOCK_SIZE>().0 {
        let cipher_block = encrypt_block(&cipher, block, &previous);
        out.extend_from_slice(&cipher_block);
        previous = cipher_block;
    }
    Ok(out)
}

/// Streaming BF_CBC_STRIPE decryptor. Ciphertext can be fed in arbitrary
/// pieces; full 2048-byte chunks at index `index % 3 == 0` are decrypted with
/// CBC, all other chunks and the trailing partial chunk pass through unchanged.
pub struct StripeDecryptor {
    key: [u8; 16],
    buf: Vec<u8>,
    chunk_index: u64,
    consumed_bytes: u64,
}

impl StripeDecryptor {
    /// Builds a decryptor for a Deezer track/media id.
    pub fn new(track_id: &str) -> Self {
        Self {
            key: blowfish_key(track_id),
            buf: Vec::with_capacity(CHUNK_SIZE),
            chunk_index: 0,
            consumed_bytes: 0,
        }
    }

    /// Feeds ciphertext bytes and returns the decrypted/passthrough output for
    /// every complete chunk available so far.
    pub fn feed(&mut self, data: &[u8]) -> Result<Vec<u8>, String> {
        let mut out = Vec::with_capacity(data.len());
        let mut offset = 0usize;
        while offset < data.len() {
            let need = CHUNK_SIZE - self.buf.len();
            let take = need.min(data.len() - offset);
            self.buf.extend_from_slice(&data[offset..offset + take]);
            self.consumed_bytes = self.consumed_bytes.saturating_add(take as u64);
            offset += take;
            if self.buf.len() == CHUNK_SIZE {
                if self.chunk_index % 3 == 0 {
                    let plain = decrypt_chunk_cbc(&self.key, &self.buf)?;
                    out.extend_from_slice(&plain);
                } else {
                    out.extend_from_slice(&self.buf);
                }
                self.chunk_index += 1;
                self.buf.clear();
            }
        }
        Ok(out)
    }

    /// Flushes the trailing partial chunk, which always stays plaintext.
    pub fn finish(&mut self) -> Vec<u8> {
        let tail = std::mem::take(&mut self.buf);
        self.buf = Vec::with_capacity(CHUNK_SIZE);
        tail
    }

    /// Number of ciphertext bytes fed so far (full chunks plus any buffered
    /// partial chunk). The stripe cipher is byte-for-byte 1:1.
    pub fn consumed(&self) -> u64 {
        self.consumed_bytes
    }
}

/// Decrypts a whole in-memory BF_CBC_STRIPE buffer.
pub fn decrypt_track(track_id: &str, data: &[u8]) -> Result<Vec<u8>, String> {
    let mut decryptor = StripeDecryptor::new(track_id);
    let mut out = Vec::with_capacity(data.len());
    out.extend_from_slice(&decryptor.feed(data)?);
    out.extend_from_slice(&decryptor.finish());
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn blowfish_key_matches_opendeezer_vector() {
        let want = [
            108u8, 108, 102, 107, 57, 102, 44, 55, 101, 37, 117, 96, 60, 100, 52, 57,
        ];
        assert_eq!(blowfish_key("3135556"), want);
        assert_ne!(blowfish_key("3135556"), blowfish_key("3135557"));
    }

    #[test]
    fn passthrough_chunks_one_and_two() {
        let data: Vec<u8> = (0..CHUNK_SIZE * 3).map(|i| (i % 251) as u8).collect();
        let out = decrypt_track("3135556", &data).expect("decrypt");
        assert_eq!(out.len(), data.len());
        assert_eq!(&out[CHUNK_SIZE..], &data[CHUNK_SIZE..]);
        assert_ne!(&out[..CHUNK_SIZE], &data[..CHUNK_SIZE]);
    }

    #[test]
    fn trailing_partial_chunk_is_plaintext() {
        let data: Vec<u8> = (0..CHUNK_SIZE + 100).map(|i| (i % 251) as u8).collect();
        let out = decrypt_track("3135556", &data).expect("decrypt");
        assert_eq!(out.len(), data.len());
        assert_eq!(&out[CHUNK_SIZE..], &data[CHUNK_SIZE..]);
    }

    #[test]
    fn chunked_feeding_matches_single_shot() {
        let mut plain: Vec<u8> = Vec::new();
        for chunk in 0..5 {
            if chunk % 3 == 0 {
                plain.extend((0..CHUNK_SIZE).map(|i| (i % 199) as u8));
            } else {
                plain.extend((0..CHUNK_SIZE).map(|i| ((i + chunk) % 251) as u8));
            }
        }
        plain.extend_from_slice(&[7, 8, 9, 10]);

        let key = blowfish_key("3135556");
        let mut data = Vec::with_capacity(plain.len());
        for (index, chunk) in plain.chunks(CHUNK_SIZE).enumerate() {
            if index % 3 == 0 && chunk.len() == CHUNK_SIZE {
                data.extend_from_slice(&encrypt_chunk_cbc(&key, chunk).expect("encrypt"));
            } else {
                data.extend_from_slice(chunk);
            }
        }

        let single = decrypt_track("3135556", &data).expect("single shot");
        assert_eq!(single, plain);

        let mut decryptor = StripeDecryptor::new("3135556");
        let mut streamed = Vec::new();
        for piece in data.chunks(333) {
            streamed.extend_from_slice(&decryptor.feed(piece).expect("feed"));
        }
        streamed.extend_from_slice(&decryptor.finish());
        assert_eq!(streamed, plain);
        assert_eq!(decryptor.consumed(), data.len() as u64);
    }

    #[test]
    fn cbc_roundtrip_full_chunk_and_rejects_bad_length() {
        let key = blowfish_key("3135556");
        let plain: Vec<u8> = (0..CHUNK_SIZE).map(|i| (i % 253) as u8).collect();
        let cipher = encrypt_chunk_cbc(&key, &plain).expect("encrypt");
        assert_ne!(cipher, plain);
        let decrypted = decrypt_chunk_cbc(&key, &cipher).expect("decrypt");
        assert_eq!(decrypted, plain);

        assert!(decrypt_chunk_cbc(&key, &[0u8; 7]).is_err());
        assert!(decrypt_chunk_cbc(&key, &[]).is_err());
    }

    #[test]
    fn iv_resets_per_encrypted_chunk() {
        let key = blowfish_key("3135556");
        let plain_a = vec![0x11u8; CHUNK_SIZE];
        let plain_b = vec![0x11u8; CHUNK_SIZE];
        let cipher_a = encrypt_chunk_cbc(&key, &plain_a).expect("encrypt a");
        let cipher_b = encrypt_chunk_cbc(&key, &plain_b).expect("encrypt b");
        assert_eq!(cipher_a, cipher_b);
        assert_eq!(
            decrypt_chunk_cbc(&key, &cipher_a).expect("decrypt"),
            plain_a
        );
    }
}
