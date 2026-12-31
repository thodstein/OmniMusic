//! In-process Chromaprint audio fingerprinting (no `fpcalc` binary).
//!
//! Fingerprints are computed with the pure-Rust [`chromaprint-next`] port of
//! Chromaprint using the default `Test2` algorithm, whose compressed output is
//! bit-identical to the C reference implementation (`fpcalc` default) and is
//! directly accepted by the AcoustID `/v2/lookup` endpoint.
//!
//! Decoding reuses [`transcode::decode_to_pcm`] (Symphonia for FLAC/MP3/AAC/
//! Vorbis/WAV/PCM and `opus-pure` for Ogg Opus), so no external process or
//! Python is involved.

use std::path::Path;

use chromaprint::{decode_fingerprint, fingerprint_audio, Algorithm};

/// Detailed result of fingerprinting a file.
#[derive(Debug, Clone, PartialEq)]
pub struct FingerprintResult {
    /// Compressed base64-encoded Chromaprint fingerprint (AcoustID format).
    pub fingerprint: String,
    /// Rounded duration in seconds (same convention as `fpcalc` `duration`).
    pub duration_s: u32,
    /// Exact decoded duration in milliseconds.
    pub duration_ms: u64,
    /// Raw sub-fingerprint count.
    pub raw_len: usize,
    /// Chromaprint SimHash of the raw sub-fingerprints.
    pub hash: u32,
    /// Algorithm label (`chromaprint-test2` for the default AcoustID algorithm).
    pub algorithm: String,
}

/// Result of comparing two encoded fingerprints.
#[derive(Debug, Clone, PartialEq)]
pub struct FingerprintMatch {
    /// `1.0 - bit_error_rate`, in `0.0..=1.0`.
    pub similarity: f32,
    /// Fraction of differing bits across the overlapping sub-fingerprints.
    pub bit_error_rate: f32,
    /// `true` when the bit error rate is at or below the documented threshold
    /// (`0.35`), a practical heuristic for "same recording" comparisons.
    pub is_match: bool,
    /// Number of sub-fingerprints compared (the overlapping prefix length).
    pub compared_subfingerprints: usize,
}

/// Bit error rate threshold below which two fingerprints are considered the
/// same recording by [`match_fingerprints`]. This is a local similarity
/// heuristic (not an AcoustID server decision).
pub const MATCH_MAX_BIT_ERROR_RATE: f32 = 0.35;

/// Decodes an audio file and returns its compressed base64 Chromaprint
/// fingerprint.
pub fn fingerprint_file(path: &Path) -> Result<String, String> {
    fingerprint_file_with_meta(path).map(|result| result.fingerprint)
}

/// Like [`fingerprint_file`] but also returns duration and hash metadata.
pub fn fingerprint_file_with_meta(path: &Path) -> Result<FingerprintResult, String> {
    let audio = transcode::decode_to_pcm(path)?;
    let samples = f32_to_i16_interleaved(&audio.samples);
    let (fingerprint, raw_len, hash) =
        fingerprint_samples(&samples, audio.sample_rate, audio.channels)?;
    let duration_ms = audio.duration_ms();
    let duration_s = (duration_ms as f64 / 1000.0).round() as u32;
    Ok(FingerprintResult {
        fingerprint,
        duration_s,
        duration_ms,
        raw_len,
        hash,
        algorithm: algorithm_label(Algorithm::default()),
    })
}

/// Computes a Chromaprint fingerprint from mono 16-bit PCM samples.
pub fn fingerprint_pcm_i16(samples: &[i16], sample_rate: u32) -> Result<String, String> {
    fingerprint_pcm_i16_channels(samples, sample_rate, 1)
}

/// Computes a Chromaprint fingerprint from interleaved 16-bit PCM samples.
pub fn fingerprint_pcm_i16_channels(
    samples: &[i16],
    sample_rate: u32,
    channels: u16,
) -> Result<String, String> {
    if samples.is_empty() {
        return Err("no PCM samples to fingerprint".into());
    }
    if sample_rate == 0 {
        return Err("sample rate must be positive".into());
    }
    if channels == 0 || channels > 2 {
        return Err(format!(
            "unsupported channel count {channels} for Chromaprint (mono/stereo only)"
        ));
    }
    let channels_usize = channels as usize;
    let frames = samples.len() / channels_usize;
    if frames == 0 {
        return Err("no complete PCM frames to fingerprint".into());
    }
    fingerprint_samples(&samples[..frames * channels_usize], sample_rate, channels)
        .map(|(encoded, _, _)| encoded)
}

fn fingerprint_samples(
    samples: &[i16],
    sample_rate: u32,
    channels: u16,
) -> Result<(String, usize, u32), String> {
    let result = fingerprint_audio(samples, sample_rate, channels, Algorithm::default())
        .map_err(|e| format!("chromaprint failed: {e}"))?;
    let encoded = result.encoded().to_string();
    if encoded.is_empty() || result.raw.is_empty() {
        return Err("audio is too short to compute a Chromaprint fingerprint".into());
    }
    Ok((encoded, result.raw.len(), result.hash()))
}

/// Compares two encoded Chromaprint fingerprints by overlapping sub-fingerprint
/// bit error rate (the same normalized Hamming distance used for Chromaprint
/// sibling comparison). Fingerprints must use the same algorithm.
pub fn match_fingerprints(a: &str, b: &str) -> Result<FingerprintMatch, String> {
    let (raw_a, alg_a) =
        decode_fingerprint(a.trim()).map_err(|e| format!("invalid first fingerprint: {e}"))?;
    let (raw_b, alg_b) =
        decode_fingerprint(b.trim()).map_err(|e| format!("invalid second fingerprint: {e}"))?;
    if alg_a != alg_b {
        return Err("fingerprints were produced with different Chromaprint algorithms".into());
    }
    let compared = raw_a.len().min(raw_b.len());
    if compared == 0 {
        return Err("fingerprints contain no sub-fingerprints".into());
    }
    let mut differing_bits = 0u64;
    for (x, y) in raw_a.iter().zip(raw_b.iter()).take(compared) {
        differing_bits += (x ^ y).count_ones() as u64;
    }
    let bit_error_rate = differing_bits as f64 / (32.0 * compared as f64);
    let similarity = (1.0 - bit_error_rate) as f32;
    Ok(FingerprintMatch {
        similarity,
        bit_error_rate: bit_error_rate as f32,
        is_match: (bit_error_rate as f32) <= MATCH_MAX_BIT_ERROR_RATE,
        compared_subfingerprints: compared,
    })
}

fn algorithm_label(algorithm: Algorithm) -> String {
    match algorithm {
        Algorithm::Test1 => "chromaprint-test1",
        Algorithm::Test2 => "chromaprint-test2",
        Algorithm::Test3 => "chromaprint-test3",
        Algorithm::Test4 => "chromaprint-test4",
        Algorithm::Test5 => "chromaprint-test5",
    }
    .to_string()
}

fn f32_to_i16_interleaved(samples: &[f32]) -> Vec<i16> {
    samples
        .iter()
        .map(|&s| {
            let clamped = if s.is_finite() {
                s.clamp(-1.0, 1.0)
            } else {
                0.0
            };
            (clamped * 32767.0).round() as i16
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    /// Deterministic 6-second "music-like" mono signal (44.1 kHz): a moving
    /// three-partial chord with slow amplitude modulation and a repeating
    /// 4 Hz pulse. Any change to the generator changes the golden vector.
    fn deterministic_signal(sample_rate: u32, seconds: f32) -> Vec<i16> {
        let frames = (sample_rate as f32 * seconds) as usize;
        let mut out = Vec::with_capacity(frames);
        for i in 0..frames {
            let t = i as f32 / sample_rate as f32;
            let phrase = 1.0 + 0.15 * (t * 0.5 * std::f32::consts::TAU).sin();
            let pulse = 0.75 + 0.25 * (t * 4.0 * std::f32::consts::TAU).sin();
            let f1 = 220.0 * phrase;
            let f2 = 330.0 * phrase + 40.0 * (t * 0.7).sin();
            let f3 = 660.0 * phrase;
            let v = 0.35 * (t * f1 * std::f32::consts::TAU).sin()
                + 0.22 * (t * f2 * std::f32::consts::TAU).sin()
                + 0.15 * (t * f3 * std::f32::consts::TAU).sin();
            let v = (v * pulse).clamp(-1.0, 1.0);
            out.push((v * 30000.0).round() as i16);
        }
        out
    }

    fn write_wav_pcm16(path: &Path, samples: &[i16], channels: u16, rate: u32) {
        let mut data = Vec::with_capacity(samples.len() * 2);
        for &s in samples {
            data.extend_from_slice(&s.to_le_bytes());
        }
        let data_size = data.len() as u32;
        let mut out = Vec::with_capacity(44 + data.len());
        out.extend_from_slice(b"RIFF");
        out.extend_from_slice(&(36 + data_size).to_le_bytes());
        out.extend_from_slice(b"WAVEfmt ");
        out.extend_from_slice(&16u32.to_le_bytes());
        out.extend_from_slice(&1u16.to_le_bytes());
        out.extend_from_slice(&channels.to_le_bytes());
        out.extend_from_slice(&rate.to_le_bytes());
        out.extend_from_slice(&(rate * channels as u32 * 2).to_le_bytes());
        out.extend_from_slice(&(channels * 2).to_le_bytes());
        out.extend_from_slice(&16u16.to_le_bytes());
        out.extend_from_slice(b"data");
        out.extend_from_slice(&data_size.to_le_bytes());
        out.extend_from_slice(&data);
        fs::write(path, out).unwrap();
    }

    #[test]
    fn golden_vector_for_deterministic_pcm() {
        // Captured from the first run of this test on 2026-12-31 with
        // chromaprint-next 0.1.0, Algorithm::Test2 (default), 44.1 kHz mono,
        // 6 seconds generated by `deterministic_signal`. The crate claims
        // bit-identical output to the C Chromaprint reference.
        const GOLDEN: &str = "AQAAG4m0UUmSJFGCO0KzFfUlQMvKHtPxHtIyvfiSGfGTjZiOxk3wjEc_NDf-EKH2B1o2LfiGtkMz7Yh-XMenXsIVNcN7AEQIN0AR4pgRikgAiGEACiEAIQA";
        let samples = deterministic_signal(44_100, 6.0);
        let fp = fingerprint_pcm_i16(&samples, 44_100).unwrap();
        assert!(!fp.is_empty());
        // Chromaprint's compressed encoding is URL-safe base64 (no padding).
        assert!(
            fp.bytes().all(|b| b.is_ascii_alphanumeric()
                || matches!(b, b'+' | b'/' | b'=' | b'-' | b'_')),
            "fingerprint is not base64: {fp}"
        );
        let fp_again = fingerprint_pcm_i16(&samples, 44_100).unwrap();
        assert_eq!(fp, fp_again, "fingerprinting must be deterministic");
        assert_eq!(fp, GOLDEN, "golden Chromaprint vector changed: {fp}");
    }

    #[test]
    fn fingerprint_file_matches_format_and_supports_similarity() {
        let dir = tempfile::tempdir().unwrap();
        let rate = 44_100u32;
        let mono = deterministic_signal(rate, 6.0);
        let wav = dir.path().join("golden.wav");
        write_wav_pcm16(&wav, &mono, 1, rate);
        let from_file = fingerprint_file(&wav).unwrap();
        assert_eq!(from_file, fingerprint_file(&wav).unwrap());
        let meta = fingerprint_file_with_meta(&wav).unwrap();
        assert_eq!(meta.fingerprint, from_file);
        assert_eq!(meta.duration_s, 6);
        assert_eq!(meta.algorithm, "chromaprint-test2");
        assert!(meta.raw_len > 10, "raw_len {}", meta.raw_len);

        // Different signal -> valid but different fingerprint; similarity low.
        let other = deterministic_signal(rate, 6.0)
            .into_iter()
            .enumerate()
            .map(|(i, s)| {
                let t = i as f32 / rate as f32;
                let shift = (t * 1234.0 * std::f32::consts::TAU).sin() * 6000.0;
                ((s as f32 * 0.5) + shift).clamp(-32767.0, 32767.0) as i16
            })
            .collect::<Vec<_>>();
        let other_fp = fingerprint_pcm_i16(&other, rate).unwrap();
        assert_ne!(other_fp, from_file);
        let self_match = match_fingerprints(&from_file, &from_file).unwrap();
        assert_eq!(self_match.similarity, 1.0);
        assert_eq!(self_match.bit_error_rate, 0.0);
        assert!(self_match.is_match);
        let diff_match = match_fingerprints(&from_file, &other_fp).unwrap();
        assert!(diff_match.similarity < 0.9);
        assert!(match_fingerprints("not a fingerprint", "also bad").is_err());
        assert!(fingerprint_pcm_i16(&[], rate).is_err());
        assert!(fingerprint_pcm_i16(&mono, 0).is_err());
        assert!(fingerprint_pcm_i16_channels(&mono, rate, 3).is_err());
    }

    #[test]
    fn fingerprint_short_and_opus_inputs_work_or_fail_cleanly() {
        let dir = tempfile::tempdir().unwrap();
        let rate = 44_100u32;
        let mono = deterministic_signal(rate, 6.0);
        let wav = dir.path().join("song.wav");
        write_wav_pcm16(&wav, &mono, 1, rate);
        // WAV -> Opus via the built-in transcoder, then fingerprint the Opus file.
        let opus = dir.path().join("song.opus");
        transcode::compress_flac_to_opus(&wav, &opus, 128, None).unwrap();
        let opus_fp = fingerprint_file(&opus).unwrap();
        assert!(!opus_fp.is_empty());
        let similarity = match_fingerprints(&fingerprint_file(&wav).unwrap(), &opus_fp).unwrap();
        assert!(
            similarity.similarity > 0.5,
            "lossy re-encode should keep the fingerprint close: {}",
            similarity.similarity
        );
        // Very short audio fails cleanly instead of returning an empty string.
        let tiny = dir.path().join("tiny.wav");
        let short = deterministic_signal(rate, 0.1);
        write_wav_pcm16(&tiny, &short, 1, rate);
        match fingerprint_file(&tiny) {
            Ok(fp) => assert!(!fp.is_empty()),
            Err(err) => assert!(err.contains("too short")),
        }
    }
}
