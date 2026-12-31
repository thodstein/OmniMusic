//! Built-in audio transcoding and analysis without external processes.
//!
//! * Decoding uses `symphonia` (FLAC, MP3, AAC/MP4, Ogg Vorbis, WAV/PCM and the other
//!   codecs bundled with Symphonia) and `opus-pure` for Ogg Opus streams.
//! * Resampling uses `rubato`'s FFT resampler.
//! * Opus encoding uses the pure-Rust `opus-pure` encoder with RFC 7845 Ogg
//!   encapsulation (OpusHead/OpusTags, 20 ms frames, exact end granule).
//! * Analysis implements ITU-R BS.1770 / EBU R128 integrated loudness with
//!   K-weighting and gating, 4x oversampled true peak, RMS/energy and an
//!   onset-autocorrelation BPM heuristic.
//!
//! Nothing in this crate spawns `ffmpeg` or any other process and there is no
//! Python or C toolchain dependency (the `opus-pure` backend was chosen over the
//! C `opus`/libopus bindings because it is a real RFC 6716 encoder that needs
//! neither CMake nor a native compiler on Windows/Android while producing
//! standard `.opus` files).

use std::f32::consts::PI;
use std::fs::{self, File};
use std::io::{BufReader, BufWriter, Read, Write};
use std::path::{Path, PathBuf};

use opus_pure::ogg::GRANULE_RATE;
use opus_pure::{
    Application, OggOpusReader, OggOpusWriter, OpusEncoder, OpusHead, OpusTags, Signal,
    MAX_PACKET_BYTES, MAX_PACKET_SAMPLES,
};
use rubato::audioadapter::Adapter;
use rubato::audioadapter_buffers::owned::InterleavedOwned;
use rubato::{Fft, FixedSync, Resampler};
use symphonia::core::codecs::audio::well_known::{
    CODEC_ID_AAC, CODEC_ID_ALAC, CODEC_ID_FLAC, CODEC_ID_MP1, CODEC_ID_MP2, CODEC_ID_MP3,
    CODEC_ID_OPUS, CODEC_ID_VORBIS,
};
use symphonia::core::codecs::audio::{AudioCodecId, AudioDecoderOptions};
use symphonia::core::errors::Error as SymphoniaError;
use symphonia::core::formats::probe::Hint;
use symphonia::core::formats::{FormatOptions, TrackType};
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;

/// Sample rate used for Opus encoding and for [`decode_to_pcm_48k`].
pub const OPUS_RATE: u32 = 48_000;
/// Opus frame duration in milliseconds (20 ms per frame).
pub const OPUS_FRAME_MS: u32 = 20;
/// Opus frame size in samples per channel at 48 kHz.
pub const OPUS_FRAME_SAMPLES: usize = (OPUS_RATE / 1000 * OPUS_FRAME_MS) as usize;
/// Minimum supported Opus target bitrate in kbps.
pub const MIN_OPUS_BITRATE_KBPS: u32 = 64;
/// Maximum supported Opus target bitrate in kbps.
pub const MAX_OPUS_BITRATE_KBPS: u32 = 256;

/// Decoded PCM audio (interleaved `f32` samples in `[-1.0, 1.0]`).
#[derive(Debug, Clone, PartialEq)]
pub struct DecodedAudio {
    /// Interleaved samples (`frames * channels`).
    pub samples: Vec<f32>,
    /// Sample rate in Hz.
    pub sample_rate: u32,
    /// Number of interleaved channels.
    pub channels: u16,
}

impl DecodedAudio {
    /// Number of sample frames (samples per channel).
    pub fn frames(&self) -> usize {
        if self.channels == 0 {
            0
        } else {
            self.samples.len() / self.channels as usize
        }
    }

    /// Duration in milliseconds.
    pub fn duration_ms(&self) -> u64 {
        if self.sample_rate == 0 {
            0
        } else {
            (self.frames() as u64 * 1000) / self.sample_rate as u64
        }
    }

    /// Averages all channels into mono samples.
    pub fn to_mono(&self) -> Vec<f32> {
        let ch = self.channels.max(1) as usize;
        if ch == 1 {
            return self.samples.clone();
        }
        self.samples
            .chunks_exact(ch)
            .map(|frame| frame.iter().sum::<f32>() / ch as f32)
            .collect()
    }

    /// Converts to `target_channels` (1 = mono downmix, 2 = stereo downmix/duplicate).
    pub fn convert_channels(&self, target_channels: u16) -> DecodedAudio {
        DecodedAudio {
            samples: convert_channels(
                &self.samples,
                self.channels.max(1) as usize,
                target_channels.max(1) as usize,
            ),
            sample_rate: self.sample_rate,
            channels: target_channels.max(1),
        }
    }
}

/// Result of [`compress_flac_to_opus`].
#[derive(Debug, Clone, PartialEq)]
pub struct TranscodeReport {
    /// Final output path.
    pub output_path: PathBuf,
    /// Source sample rate in Hz.
    pub input_sample_rate: u32,
    /// Source channel count.
    pub input_channels: u16,
    /// Output (Opus) sample rate, always 48000 Hz.
    pub output_sample_rate: u32,
    /// Encoded channel count (1 or 2).
    pub output_channels: u16,
    /// Audio duration in milliseconds.
    pub duration_ms: u64,
    /// Requested target bitrate in kbps.
    pub bitrate_kbps: u32,
    /// Input file size in bytes.
    pub input_bytes: u64,
    /// Output file size in bytes.
    pub output_bytes: u64,
    /// Number of encoded frames (interleaved sample frames).
    pub frames: u64,
}

/// Result of [`analyze_track`].
#[derive(Debug, Clone, PartialEq)]
pub struct TrackAnalysis {
    /// Detected codec label (`flac`, `mp3`, `aac`, `vorbis`, `opus`, `alac`, `pcm`, ...).
    pub codec: String,
    /// Container sample rate in Hz.
    pub sample_rate: u32,
    /// Channel count.
    pub channels: u16,
    /// Duration in milliseconds.
    pub duration_ms: u64,
    /// EBU R128 integrated loudness in LUFS (BS.1770 K-weighting + gating).
    /// Silence is reported as `-70.0` LUFS.
    pub integrated_lufs: f32,
    /// Estimated true peak in dBTP (4x oversampled windowed-sinc interpolation).
    /// Silence is reported as `-120.0` dBTP.
    pub true_peak_dbfs: f32,
    /// Sample peak in dBFS (no oversampling). Silence is `-120.0`.
    pub sample_peak_dbfs: f32,
    /// RMS level in dBFS. Silence is `-120.0`.
    pub rms_dbfs: f32,
    /// Normalized energy in `0.0..=1.0`: `rms / (1/sqrt(2))`, so a full-scale
    /// sine wave reads `1.0` and full-scale white noise reads about `1.414`
    /// clamped to `1.0`.
    pub energy: f32,
    /// Estimated tempo in BPM from an onset-strength autocorrelation heuristic,
    /// or `None` when the signal has no usable rhythmic onsets (e.g. a steady
    /// tone) or is too short.
    pub bpm: Option<f32>,
}

/// Decodes a supported audio file into native-rate interleaved `f32` PCM.
///
/// Ogg Opus is decoded with `opus-pure` (at 48 kHz); everything else is decoded
/// with Symphonia (FLAC, MP3, AAC/MP4, Ogg Vorbis, WAV/PCM, ALAC, ...).
pub fn decode_to_pcm(path: &Path) -> Result<DecodedAudio, String> {
    decode_with_codec(path).map(|(audio, _)| audio)
}

/// Decodes any supported file, resamples it to 48 kHz and downmixes it to mono
/// or stereo (mono stays mono, everything else becomes stereo).
pub fn decode_to_pcm_48k(path: &Path) -> Result<DecodedAudio, String> {
    let decoded = decode_to_pcm(path)?;
    let channels = if decoded.channels == 1 { 1 } else { 2 };
    let converted = decoded.convert_channels(channels);
    let resampled = resample_interleaved(
        &converted.samples,
        channels as usize,
        converted.sample_rate,
        OPUS_RATE,
    )?;
    Ok(DecodedAudio {
        samples: resampled,
        sample_rate: OPUS_RATE,
        channels,
    })
}

/// Downmixes decoded audio to mono.
pub fn downmix_mono(audio: &DecodedAudio) -> Vec<f32> {
    audio.to_mono()
}

/// Resamples mono `f32` PCM from `from_rate` to `to_rate`.
pub fn resample_mono(samples: &[f32], from_rate: u32, to_rate: u32) -> Result<Vec<f32>, String> {
    resample_interleaved(samples, 1, from_rate, to_rate)
}

/// Decodes any supported audio file to mono PCM at `target_rate`, optionally
/// truncating to `max_samples` (expressed at `target_rate`).
pub fn decode_to_mono_at_rate(
    path: &Path,
    target_rate: u32,
    max_samples: Option<usize>,
) -> Result<(Vec<f32>, u32), String> {
    let decoded = decode_to_pcm(path)?;
    let mono = decoded.to_mono();
    let mut resampled = resample_mono(&mono, decoded.sample_rate, target_rate)?;
    if let Some(max) = max_samples {
        if resampled.len() > max {
            resampled.truncate(max);
        }
    }
    Ok((resampled, target_rate))
}

/// Encodes any supported input file (typically FLAC, but also WAV/MP3/AAC/Vorbis/Opus)
/// to an Ogg Opus file at 48 kHz. `bitrate_kbps` must be within
/// [`MIN_OPUS_BITRATE_KBPS`]`..=`[`MAX_OPUS_BITRATE_KBPS`].
///
/// `progress` receives values in `0.0..=1.0`, monotonically increasing, with a
/// final `1.0` once the output has been flushed. The callback signature carries
/// no cancellation token, so cancellation must be handled by the caller
/// (dropping/ignoring the result); no partial output is left at `output_path`
/// on error because encoding writes to a sibling `.part` file first.
pub fn compress_flac_to_opus(
    input_path: &Path,
    output_path: &Path,
    bitrate_kbps: u32,
    mut progress: Option<&mut dyn FnMut(f32)>,
) -> Result<TranscodeReport, String> {
    if !input_path.is_file() {
        return Err(format!(
            "input audio file not found: {}",
            input_path.display()
        ));
    }
    if !(MIN_OPUS_BITRATE_KBPS..=MAX_OPUS_BITRATE_KBPS).contains(&bitrate_kbps) {
        return Err(format!(
            "opus bitrate {bitrate_kbps} kbps is outside the supported {}..={} kbps range",
            MIN_OPUS_BITRATE_KBPS, MAX_OPUS_BITRATE_KBPS
        ));
    }
    if same_file(input_path, output_path) {
        return Err("output path must differ from input path".into());
    }
    let input_bytes = fs::metadata(input_path).map_err(|e| e.to_string())?.len();
    let decoded = decode_to_pcm(input_path)?;
    if decoded.samples.is_empty() || decoded.sample_rate == 0 {
        return Err("input audio contains no decodable samples".into());
    }
    let output_channels: u16 = if decoded.channels == 1 { 1 } else { 2 };
    let converted = decoded.convert_channels(output_channels);
    let pcm = resample_interleaved(
        &converted.samples,
        output_channels as usize,
        converted.sample_rate,
        OPUS_RATE,
    )?;
    let frames = pcm.len() / output_channels as usize;
    if frames == 0 {
        return Err("input audio is too short to encode".into());
    }
    if let Some(cb) = progress.as_mut() {
        cb(0.0);
    }
    if let Some(parent) = output_path.parent() {
        if !parent.as_os_str().is_empty() {
            fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
    }
    let tmp = temp_output_path(output_path);
    let encode_result = encode_opus_ogg(
        &pcm,
        output_channels as usize,
        bitrate_kbps,
        &tmp,
        frames,
        &mut progress,
    );
    if let Err(err) = encode_result {
        let _ = fs::remove_file(&tmp);
        return Err(err);
    }
    let output_bytes = fs::metadata(&tmp).map_err(|e| e.to_string())?.len();
    fs::rename(&tmp, output_path).map_err(|e| {
        let _ = fs::remove_file(&tmp);
        format!("cannot finalize transcoded file: {e}")
    })?;
    if let Some(cb) = progress.as_mut() {
        cb(1.0);
    }
    Ok(TranscodeReport {
        output_path: output_path.to_path_buf(),
        input_sample_rate: decoded.sample_rate,
        input_channels: decoded.channels,
        output_sample_rate: OPUS_RATE,
        output_channels,
        duration_ms: (frames as u64 * 1000) / OPUS_RATE as u64,
        bitrate_kbps,
        input_bytes,
        output_bytes,
        frames: frames as u64,
    })
}

/// Decodes a track and computes loudness (EBU R128), true peak, RMS/energy,
/// duration and an optional BPM estimate.
pub fn analyze_track(path: &Path) -> Result<TrackAnalysis, String> {
    let (audio, codec) = decode_with_codec(path)?;
    if audio.samples.is_empty() || audio.sample_rate == 0 {
        return Err("input audio contains no decodable samples".into());
    }
    let channels = audio.channels.max(1) as usize;
    let sample_rate = audio.sample_rate;
    let duration_ms = audio.duration_ms();
    let mono = audio.to_mono();
    let integrated_lufs = integrated_lufs_bs1770(&audio);
    let true_peak = true_peak_dbfs(&audio.samples, channels, sample_rate);
    let (sample_peak, rms) = peak_and_rms(&audio.samples);
    let sample_peak_dbfs = to_dbfs(sample_peak);
    let rms_dbfs = to_dbfs(rms);
    let energy = (rms / std::f32::consts::FRAC_1_SQRT_2).clamp(0.0, 1.0);
    let bpm = estimate_bpm(&mono, sample_rate);
    Ok(TrackAnalysis {
        codec,
        sample_rate,
        channels: audio.channels,
        duration_ms,
        integrated_lufs,
        true_peak_dbfs: true_peak,
        sample_peak_dbfs,
        rms_dbfs,
        energy,
        bpm,
    })
}

// ---------------------------------------------------------------------------------------------
// Decoding
// ---------------------------------------------------------------------------------------------

fn decode_with_codec(path: &Path) -> Result<(DecodedAudio, String), String> {
    if !path.is_file() {
        return Err(format!("input audio file not found: {}", path.display()));
    }
    if is_ogg_opus(path) {
        let audio = decode_opus_file(path)?;
        return Ok((audio, "opus".to_string()));
    }
    let file = File::open(path).map_err(|e| format!("cannot open {}: {e}", path.display()))?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());
    let mut hint = Hint::new();
    if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
        hint.with_extension(ext);
    }
    let format_opts = FormatOptions::default();
    let metadata_opts = MetadataOptions::default();
    let mut format = symphonia::default::get_probe()
        .probe(&hint, mss, format_opts, metadata_opts)
        .map_err(|e| format!("unsupported or invalid audio format: {e}"))?;
    let (track_id, params) = {
        let track = format
            .default_track(TrackType::Audio)
            .ok_or_else(|| "audio file has no audio track".to_string())?;
        let params = track
            .codec_params
            .as_ref()
            .and_then(|p| p.audio())
            .cloned()
            .ok_or_else(|| "audio track has no audio codec parameters".to_string())?;
        (track.id, params)
    };
    let codec_name = codec_label(params.codec);
    let mut decoder = symphonia::default::get_codecs()
        .make_audio_decoder(&params, &AudioDecoderOptions::default())
        .map_err(|e| format!("unsupported audio codec ({codec_name}): {e}"))?;
    let mut samples: Vec<f32> = Vec::new();
    let mut sample_rate = 0u32;
    let mut channels = 0usize;
    let mut scratch: Vec<f32> = Vec::new();
    loop {
        let packet = match format.next_packet() {
            Ok(Some(packet)) => packet,
            Ok(None) => break,
            Err(SymphoniaError::ResetRequired) => break,
            Err(SymphoniaError::IoError(_)) => break,
            Err(err) => return Err(format!("audio demux failed: {err}")),
        };
        if packet.track_id != track_id {
            continue;
        }
        match decoder.decode(&packet) {
            Ok(buffer) => {
                let spec = buffer.spec();
                let rate = spec.rate();
                let ch = spec.channels().count();
                if ch == 0 || rate == 0 {
                    continue;
                }
                if sample_rate == 0 {
                    sample_rate = rate;
                    channels = ch;
                } else if rate != sample_rate || ch != channels {
                    return Err(
                        "audio stream changes sample rate or channel count mid-stream".into(),
                    );
                }
                let needed = buffer.samples_interleaved();
                scratch.clear();
                scratch.resize(needed, 0.0f32);
                buffer.copy_to_slice_interleaved(&mut scratch);
                samples.extend_from_slice(&scratch);
            }
            Err(SymphoniaError::DecodeError(_)) => continue,
            Err(SymphoniaError::IoError(_)) => break,
            Err(err) => return Err(format!("audio decode failed: {err}")),
        }
    }
    if samples.is_empty() || sample_rate == 0 || channels == 0 {
        return Err("audio file contains no decodable samples".into());
    }
    Ok((
        DecodedAudio {
            samples,
            sample_rate,
            channels: channels as u16,
        },
        codec_name,
    ))
}

fn is_ogg_opus(path: &Path) -> bool {
    let mut header = [0u8; 512];
    let Ok(mut file) = File::open(path) else {
        return false;
    };
    let Ok(read) = file.read(&mut header) else {
        return false;
    };
    let slice = &header[..read];
    slice.starts_with(b"OggS") && slice.windows(8).any(|w| w == b"OpusHead")
}

fn decode_opus_file(path: &Path) -> Result<DecodedAudio, String> {
    let file = File::open(path).map_err(|e| format!("cannot open {}: {e}", path.display()))?;
    let mut reader = OggOpusReader::new(BufReader::new(file))
        .map_err(|e| format!("invalid Ogg Opus stream: {e}"))?;
    let head = reader.head().clone();
    let channels = head.channel_count as usize;
    if channels == 0 || channels > 2 {
        return Err(format!(
            "unsupported Opus channel count {channels} (only mono/stereo are supported)"
        ));
    }
    let mut decoder = head
        .decoder(OPUS_RATE as i32)
        .map_err(|e| format!("cannot create Opus decoder: {e}"))?;
    let mut trim = opus_pure::Trim::new(&head, OPUS_RATE as i32, channels)
        .map_err(|e| format!("invalid Opus stream header: {e}"))?;
    let mut block = vec![0.0f32; MAX_PACKET_SAMPLES * channels];
    let mut samples: Vec<f32> = Vec::new();
    for packet in reader.packets() {
        let packet = packet.map_err(|e| format!("Opus demux failed: {e}"))?;
        let produced = decoder
            .decode(&packet.data, MAX_PACKET_SAMPLES, &mut block)
            .map_err(|e| format!("Opus decode failed: {e}"))?;
        samples.extend_from_slice(trim.keep(&packet, &block[..produced * channels]));
    }
    if samples.is_empty() {
        return Err("Opus stream contains no audio packets".into());
    }
    Ok(DecodedAudio {
        samples,
        sample_rate: OPUS_RATE,
        channels: channels as u16,
    })
}

fn codec_label(codec: AudioCodecId) -> String {
    if codec == CODEC_ID_FLAC {
        "flac".into()
    } else if codec == CODEC_ID_MP3 {
        "mp3".into()
    } else if codec == CODEC_ID_MP2 {
        "mp2".into()
    } else if codec == CODEC_ID_MP1 {
        "mp1".into()
    } else if codec == CODEC_ID_AAC {
        "aac".into()
    } else if codec == CODEC_ID_ALAC {
        "alac".into()
    } else if codec == CODEC_ID_VORBIS {
        "vorbis".into()
    } else if codec == CODEC_ID_OPUS {
        "opus".into()
    } else {
        "pcm".into()
    }
}

// ---------------------------------------------------------------------------------------------
// Channel conversion / resampling
// ---------------------------------------------------------------------------------------------

fn convert_channels(samples: &[f32], src: usize, dst: usize) -> Vec<f32> {
    if src == 0 || dst == 0 || src == dst {
        return samples.to_vec();
    }
    match dst {
        1 => samples
            .chunks_exact(src)
            .map(|frame| frame.iter().sum::<f32>() / src as f32)
            .collect(),
        2 => {
            if src == 1 {
                samples.iter().flat_map(|&s| [s, s]).collect()
            } else {
                samples
                    .chunks_exact(src)
                    .flat_map(|frame| {
                        let mut left = 0.0f32;
                        let mut right = 0.0f32;
                        let mut left_n = 0usize;
                        let mut right_n = 0usize;
                        for (i, &s) in frame.iter().enumerate() {
                            if i % 2 == 0 {
                                left += s;
                                left_n += 1;
                            } else {
                                right += s;
                                right_n += 1;
                            }
                        }
                        [
                            if left_n > 0 {
                                left / left_n as f32
                            } else {
                                0.0
                            },
                            if right_n > 0 {
                                right / right_n as f32
                            } else {
                                0.0
                            },
                        ]
                    })
                    .collect()
            }
        }
        _ => samples.to_vec(),
    }
}

fn resample_interleaved(
    samples: &[f32],
    channels: usize,
    from_rate: u32,
    to_rate: u32,
) -> Result<Vec<f32>, String> {
    if channels == 0 || from_rate == 0 || to_rate == 0 {
        return Err("invalid resampling parameters".into());
    }
    if from_rate == to_rate {
        return Ok(samples.to_vec());
    }
    let frames = samples.len() / channels;
    if frames == 0 || samples.len() != frames * channels {
        return Err("invalid PCM buffer for resampling".into());
    }
    let mut resampler = Fft::<f32>::new(
        from_rate as usize,
        to_rate as usize,
        1024,
        channels,
        FixedSync::Both,
    )
    .map_err(|e| format!("cannot create resampler {from_rate}->{to_rate} Hz: {e}"))?;
    let input = InterleavedOwned::<f32>::new_from(samples.to_vec(), channels, frames)
        .map_err(|e| format!("invalid resampler input: {e:?}"))?;
    let output = resampler
        .process_all(&input, frames, None)
        .map_err(|e| format!("resampling {from_rate}->{to_rate} Hz failed: {e}"))?;
    let out_frames = output.frames();
    let mut data = output.take_data();
    data.truncate(out_frames * channels);
    Ok(data)
}

// ---------------------------------------------------------------------------------------------
// Opus encoding
// ---------------------------------------------------------------------------------------------

fn temp_output_path(output_path: &Path) -> PathBuf {
    let mut name = output_path
        .file_name()
        .map(|n| n.to_os_string())
        .unwrap_or_else(|| "output.opus".into());
    name.push(".part");
    output_path.with_file_name(name)
}

fn same_file(a: &Path, b: &Path) -> bool {
    match (fs::canonicalize(a), fs::canonicalize(b)) {
        (Ok(a), Ok(b)) => a == b,
        _ => a == b,
    }
}

fn encode_opus_ogg(
    pcm: &[f32],
    channels: usize,
    bitrate_kbps: u32,
    tmp_path: &Path,
    total_frames: usize,
    progress: &mut Option<&mut dyn FnMut(f32)>,
) -> Result<(), String> {
    let mut encoder = OpusEncoder::new(OPUS_RATE as i32, channels, Application::Audio)
        .map_err(|e| format!("cannot create Opus encoder: {e}"))?;
    encoder.bitrate_bps = (bitrate_kbps * 1000) as i32;
    encoder.signal_type = Some(Signal::Music);
    if channels == 1 {
        encoder.force_channels = Some(1);
    }
    let head = OpusHead::for_encoder(&encoder, OPUS_RATE);
    let mut tags = OpusTags::new();
    tags.push("ENCODER", "OmniMusic built-in transcode (opus-pure)")
        .map_err(|e| format!("cannot build OpusTags: {e}"))?;
    let file =
        File::create(tmp_path).map_err(|e| format!("cannot create {}: {e}", tmp_path.display()))?;
    let mut writer = OggOpusWriter::with_tags(BufWriter::new(file), head, tags)
        .map_err(|e| format!("cannot write Opus headers: {e}"))?;
    let mut packet = vec![0u8; MAX_PACKET_BYTES];
    let granules_per_frame = GRANULE_RATE / (1000 / OPUS_FRAME_MS);
    let frame = OPUS_FRAME_SAMPLES;
    let block = frame * channels;
    let mut chunks = pcm.chunks_exact(block);
    let mut encoded_frames = 0usize;
    for chunk in &mut chunks {
        let n = encoder
            .encode(chunk, frame, &mut packet)
            .map_err(|e| format!("Opus encode failed: {e}"))?;
        writer
            .write_packet_with_duration(&packet[..n], granules_per_frame)
            .map_err(|e| format!("cannot write Opus packet: {e}"))?;
        encoded_frames += frame;
        if let Some(cb) = progress.as_mut() {
            let fraction =
                (encoded_frames.min(total_frames) as f32 / total_frames as f32).clamp(0.0, 1.0);
            cb(fraction);
        }
    }
    let tail = chunks.remainder();
    let tail_frames = tail.len() / channels;
    let lookahead = encoder.lookahead();
    let mut remaining = tail_frames + lookahead;
    let mut padded = vec![0.0f32; block];
    padded[..tail.len()].copy_from_slice(tail);
    let ticks = GRANULE_RATE / OPUS_RATE;
    while remaining > 0 {
        let n = encoder
            .encode(&padded, frame, &mut packet)
            .map_err(|e| format!("Opus tail encode failed: {e}"))?;
        let duration = remaining.min(frame);
        writer
            .write_packet_with_duration(&packet[..n], duration as u32 * ticks)
            .map_err(|e| format!("cannot write Opus tail packet: {e}"))?;
        remaining -= duration;
        if remaining > 0 {
            padded[..tail.len()].fill(0.0);
        }
    }
    let mut buffered = writer
        .finish()
        .map_err(|e| format!("cannot finalize Opus stream: {e}"))?;
    buffered
        .flush()
        .map_err(|e| format!("cannot flush Opus stream: {e}"))?;
    drop(buffered);
    Ok(())
}

// ---------------------------------------------------------------------------------------------
// Analysis: RMS / peak / EBU R128 loudness / true peak / BPM
// ---------------------------------------------------------------------------------------------

fn peak_and_rms(samples: &[f32]) -> (f32, f32) {
    let mut peak = 0.0f32;
    let mut sum_sq = 0.0f64;
    for &s in samples {
        let a = s.abs();
        if a > peak {
            peak = a;
        }
        let v = s as f64;
        sum_sq += v * v;
    }
    let rms = if samples.is_empty() {
        0.0
    } else {
        (sum_sq / samples.len() as f64).sqrt() as f32
    };
    (peak, rms)
}

fn to_dbfs(linear: f32) -> f32 {
    if !linear.is_finite() || linear <= 1e-6 {
        -120.0
    } else {
        (20.0 * linear.log10()).max(-120.0)
    }
}

/// Second-order transposed direct form II biquad (f64 for loudness accuracy).
#[derive(Clone, Copy)]
struct Biquad {
    b0: f64,
    b1: f64,
    b2: f64,
    a1: f64,
    a2: f64,
    z1: f64,
    z2: f64,
}

impl Biquad {
    fn new(b0: f64, b1: f64, b2: f64, a1: f64, a2: f64) -> Self {
        Self {
            b0,
            b1,
            b2,
            a1,
            a2,
            z1: 0.0,
            z2: 0.0,
        }
    }

    fn process(&mut self, x: f64) -> f64 {
        let y = self.b0 * x + self.z1;
        self.z1 = self.b1 * x - self.a1 * y + self.z2;
        self.z2 = self.b2 * x - self.a2 * y;
        y
    }
}

/// ITU-R BS.1770 K-weighting pre-filter (high shelf) coefficients for any rate.
fn k_weighting_shelf(rate: f64) -> Biquad {
    let fc = 1_681.974_450_955_533;
    let gain_db = 3.999_843_853_973_347;
    let q = 0.707_175_236_955_419_6;
    let k = (PI as f64 * fc / rate).tan();
    let vh = 10f64.powf(gain_db / 20.0);
    let vb = vh.powf(0.499_666_774_154_541_6);
    let a0 = 1.0 + k / q + k * k;
    Biquad::new(
        (vh + vb * k / q + k * k) / a0,
        2.0 * (k * k - vh) / a0,
        (vh - vb * k / q + k * k) / a0,
        2.0 * (k * k - 1.0) / a0,
        (1.0 - k / q + k * k) / a0,
    )
}

/// ITU-R BS.1770 RLB high-pass weighting coefficients for any rate.
fn k_weighting_highpass(rate: f64) -> Biquad {
    let fc = 38.135_470_876_024_44;
    let q = 0.500_327_037_323_877_3;
    let k = (PI as f64 * fc / rate).tan();
    let a0 = 1.0 + k / q + k * k;
    Biquad::new(
        1.0 / a0,
        -2.0 / a0,
        1.0 / a0,
        2.0 * (k * k - 1.0) / a0,
        (1.0 - k / q + k * k) / a0,
    )
}

/// EBU R128 / ITU-R BS.1770 integrated loudness (400 ms blocks, 75% overlap,
/// absolute -70 LUFS gate and relative -10 LU gate).
fn integrated_lufs_bs1770(audio: &DecodedAudio) -> f32 {
    let rate = audio.sample_rate;
    let channels = audio.channels.max(1) as usize;
    if rate == 0 || audio.samples.is_empty() {
        return -70.0;
    }
    let subblock_len = ((rate as f64) * 0.1).round().max(1.0) as usize;
    let mut shelves: Vec<Biquad> = (0..channels)
        .map(|_| k_weighting_shelf(rate as f64))
        .collect();
    let mut highpasses: Vec<Biquad> = (0..channels)
        .map(|_| k_weighting_highpass(rate as f64))
        .collect();
    let mut subblocks: Vec<f64> = Vec::new();
    let mut acc = 0.0f64;
    let mut count = 0usize;
    let mut frames = 0usize;
    for frame in audio.samples.chunks_exact(channels) {
        frames += 1;
        for (ch, &sample) in frame.iter().enumerate() {
            let x = sample as f64;
            let y = highpasses[ch].process(shelves[ch].process(x));
            acc += y * y;
        }
        count += 1;
        if count == subblock_len {
            subblocks.push(acc);
            acc = 0.0;
            count = 0;
        }
    }
    if count > 0 {
        // Tail shorter than 100 ms: include it scaled to the sub-block length.
        subblocks.push(acc * (subblock_len as f64 / count as f64));
    }
    if subblocks.is_empty() || frames == 0 {
        return -70.0;
    }
    let block_energies: Vec<f64> = if subblocks.len() >= 4 {
        subblocks
            .windows(4)
            .map(|w| w.iter().sum::<f64>() / (4 * subblock_len) as f64)
            .collect()
    } else {
        vec![subblocks.iter().sum::<f64>() / frames as f64]
    };
    let loudness = |energy: f64| {
        if energy <= 0.0 {
            f64::NEG_INFINITY
        } else {
            -0.691 + 10.0 * energy.log10()
        }
    };
    let absolute_gated: Vec<f64> = block_energies
        .iter()
        .copied()
        .filter(|&e| loudness(e) > -70.0)
        .collect();
    if absolute_gated.is_empty() {
        return -70.0;
    }
    let mean_abs = absolute_gated.iter().sum::<f64>() / absolute_gated.len() as f64;
    let relative_threshold = loudness(mean_abs) - 10.0;
    let relative_gated: Vec<f64> = absolute_gated
        .iter()
        .copied()
        .filter(|&e| loudness(e) > relative_threshold)
        .collect();
    let final_energy = if relative_gated.is_empty() {
        mean_abs
    } else {
        relative_gated.iter().sum::<f64>() / relative_gated.len() as f64
    };
    let value = loudness(final_energy) as f32;
    if value.is_finite() {
        value.max(-70.0)
    } else {
        -70.0
    }
}

/// 4x oversampled true peak (dBTP) with a normalized polyphase windowed-sinc kernel.
fn true_peak_dbfs(samples: &[f32], channels: usize, _rate: u32) -> f32 {
    if channels == 0 || samples.is_empty() {
        return -120.0;
    }
    const OVERSAMPLE: usize = 4;
    const HALF_TAPS: i32 = 8;
    const TAPS: usize = 16;
    // Precompute 3 fractional phases of a Hann-windowed sinc, normalized to unity DC gain.
    let mut coeffs = [[0.0f32; TAPS]; OVERSAMPLE - 1];
    for (phase_idx, phase) in coeffs.iter_mut().enumerate() {
        let frac = (phase_idx + 1) as f32 / OVERSAMPLE as f32;
        let mut sum = 0.0f32;
        for (tap_idx, slot) in phase.iter_mut().enumerate() {
            let k = tap_idx as i32 - HALF_TAPS + 1; // -7..=8
            let x = frac - k as f32;
            let sinc = if x.abs() < 1e-6 {
                1.0
            } else {
                (PI * x).sin() / (PI * x)
            };
            let window = if x.abs() >= HALF_TAPS as f32 {
                0.0
            } else {
                0.5 * (1.0 + (PI * x / HALF_TAPS as f32).cos())
            };
            *slot = sinc * window;
            sum += *slot;
        }
        if sum.abs() > 1e-9 {
            for slot in phase.iter_mut() {
                *slot /= sum;
            }
        }
    }
    let frames = samples.len() / channels;
    let mut peak = 0.0f32;
    for ch in 0..channels {
        for i in 0..frames {
            let center = samples[i * channels + ch].abs();
            if center > peak {
                peak = center;
            }
        }
        for phase in &coeffs {
            for i in 0..frames {
                let mut acc = 0.0f32;
                for (tap_idx, &coef) in phase.iter().enumerate() {
                    let k = tap_idx as i32 - HALF_TAPS + 1;
                    let idx = i as i32 + k;
                    if idx < 0 || idx >= frames as i32 {
                        continue;
                    }
                    acc += samples[idx as usize * channels + ch] * coef;
                }
                let a = acc.abs();
                if a > peak {
                    peak = a;
                }
            }
        }
    }
    to_dbfs(peak)
}

/// Onset-strength autocorrelation BPM heuristic.
///
/// * Frames the mono signal into ~10 ms hops with a 20 ms window and computes
///   log-energy onsets (positive log-energy difference), smoothed with a
///   `[0.25, 0.5, 0.25]` kernel.
/// * Computes normalized autocorrelation for lags corresponding to 60..200 BPM.
/// * Applies a log-normal tempo prior centered at 120 BPM (sigma 0.9 octaves)
///   to resolve octave ambiguity, then refines with parabolic interpolation.
/// * Returns `None` for signals shorter than ~2 beats at the slowest tempo,
///   flat envelopes (steady tones) or weak periodicity (correlation < 0.08).
fn estimate_bpm(mono: &[f32], rate: u32) -> Option<f32> {
    if rate == 0 || mono.is_empty() {
        return None;
    }
    let hop = ((rate as f64 / 100.0).round() as usize).max(64);
    let win = hop * 2;
    let env_rate = rate as f32 / hop as f32;
    let min_bpm = 60.0f32;
    let max_bpm = 200.0f32;
    let min_lag = (env_rate * 60.0 / max_bpm).floor().max(1.0) as usize;
    let max_lag = (env_rate * 60.0 / min_bpm).ceil() as usize;
    if mono.len() < win + max_lag * hop * 2 {
        return None;
    }
    let frame_count = (mono.len() - win) / hop + 1;
    let mut log_energy = Vec::with_capacity(frame_count);
    for i in 0..frame_count {
        let start = i * hop;
        let frame = &mono[start..start + win];
        let energy = frame.iter().map(|&s| s as f64 * s as f64).sum::<f64>() / win as f64;
        log_energy.push((energy + 1e-10).ln() as f32);
    }
    // Steady signals (tones, drones) have a virtually flat log-energy curve;
    // rejecting them avoids locking onto window-alignment ripple.
    let mean_log = log_energy.iter().sum::<f32>() / log_energy.len() as f32;
    let log_std = (log_energy
        .iter()
        .map(|&v| (v - mean_log) * (v - mean_log))
        .sum::<f32>()
        / log_energy.len() as f32)
        .sqrt();
    if log_std < 0.05 {
        return None;
    }
    let mut onset = vec![0.0f32; frame_count];
    for i in 1..frame_count {
        let diff = log_energy[i] - log_energy[i - 1];
        if diff > 0.0 {
            onset[i] = diff;
        }
    }
    let mut smoothed = vec![0.0f32; frame_count];
    for i in 0..frame_count {
        let prev = if i > 0 { onset[i - 1] } else { 0.0 };
        let next = if i + 1 < frame_count {
            onset[i + 1]
        } else {
            0.0
        };
        smoothed[i] = 0.25 * prev + 0.5 * onset[i] + 0.25 * next;
    }
    let mean = smoothed.iter().sum::<f32>() / smoothed.len() as f32;
    for v in &mut smoothed {
        *v -= mean;
    }
    let variance = smoothed.iter().map(|&v| v * v).sum::<f32>() / smoothed.len() as f32;
    if variance < 1e-8 {
        return None;
    }
    let n = smoothed.len();
    let mut best_lag = 0usize;
    let mut best_score = 0.0f32;
    let mut scores = vec![0.0f32; max_lag + 2];
    for lag in min_lag..=max_lag.min(n.saturating_sub(2)) {
        let mut num = 0.0f64;
        let mut a_sq = 0.0f64;
        let mut b_sq = 0.0f64;
        for i in lag..n {
            let a = smoothed[i] as f64;
            let b = smoothed[i - lag] as f64;
            num += a * b;
            a_sq += a * a;
            b_sq += b * b;
        }
        if a_sq <= 0.0 || b_sq <= 0.0 {
            continue;
        }
        let corr = (num / (a_sq.sqrt() * b_sq.sqrt())) as f32;
        let bpm = 60.0 * env_rate / lag as f32;
        let prior_octaves = (bpm / 120.0).log2() / 0.9;
        let prior = (-0.5 * prior_octaves * prior_octaves).exp();
        let score = corr * prior;
        scores[lag] = corr;
        if score > best_score {
            best_score = score;
            best_lag = lag;
        }
    }
    if best_lag == 0 || scores[best_lag] < 0.08 {
        return None;
    }
    // Parabolic interpolation around the best lag on raw correlation.
    let mut refined_lag = best_lag as f32;
    if best_lag > min_lag && best_lag < max_lag.min(n.saturating_sub(2)) {
        let y0 = scores[best_lag - 1];
        let y1 = scores[best_lag];
        let y2 = scores[best_lag + 1];
        let denom = y0 - 2.0 * y1 + y2;
        if denom.abs() > 1e-6 {
            let delta = 0.5 * (y0 - y2) / denom;
            refined_lag += delta.clamp(-0.5, 0.5);
        }
    }
    if refined_lag <= 0.0 {
        return None;
    }
    let bpm = 60.0 * env_rate / refined_lag;
    if bpm.is_finite() && (20.0..=300.0).contains(&bpm) {
        Some((bpm * 10.0).round() / 10.0)
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn write_wav_pcm16(path: &Path, samples: &[f32], channels: u16, rate: u32) {
        let mut data = Vec::with_capacity(samples.len() * 2);
        for &s in samples {
            let v = (s.clamp(-1.0, 1.0) * 32767.0).round() as i16;
            data.extend_from_slice(&v.to_le_bytes());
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

    fn stereo_tone(freq_hz: f32, amp: f32, seconds: f32, rate: u32) -> Vec<f32> {
        let frames = (rate as f32 * seconds) as usize;
        let mut out = Vec::with_capacity(frames * 2);
        for i in 0..frames {
            let t = i as f32 / rate as f32;
            let v = (t * freq_hz * std::f32::consts::TAU).sin() * amp;
            out.push(v);
            out.push(v);
        }
        out
    }

    fn complex_stereo(seconds: f32, rate: u32) -> Vec<f32> {
        let frames = (rate as f32 * seconds) as usize;
        let mut out = Vec::with_capacity(frames * 2);
        let mut state = 0x1234_5678u32;
        for i in 0..frames {
            state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            let noise = ((state >> 8) as f32 / 16_777_216.0 - 0.5) * 0.4;
            let t = i as f32 / rate as f32;
            let left = 0.25 * (t * 440.0 * std::f32::consts::TAU).sin()
                + 0.15 * (t * 1234.0 * std::f32::consts::TAU).sin()
                + noise;
            let right = 0.25 * (t * 554.37 * std::f32::consts::TAU).sin()
                + 0.15 * (t * 2345.0 * std::f32::consts::TAU).sin()
                - noise;
            out.push(left.clamp(-1.0, 1.0));
            out.push(right.clamp(-1.0, 1.0));
        }
        out
    }

    /// Builds a minimal valid FLAC stream: one metadata block (STREAMINFO) and
    /// a single frame with a VERBATIM mono 16-bit subframe.
    fn minimal_flac_bytes(samples: &[i16], rate: u32) -> Vec<u8> {
        assert!(
            samples.len() == 512,
            "fixture uses a 512-sample fixed block"
        );
        let mut out = Vec::new();
        out.extend_from_slice(b"fLaC");
        // STREAMINFO metadata block header: last block, type 0, length 34.
        out.push(0x80);
        out.extend_from_slice(&[0x00, 0x00, 0x22]);
        let mut info = Vec::new();
        info.extend_from_slice(&512u16.to_be_bytes());
        info.extend_from_slice(&512u16.to_be_bytes());
        info.extend_from_slice(&[0, 0, 0]); // min frame size unknown
        info.extend_from_slice(&[0, 0, 0]); // max frame size unknown
                                            // rate:20 bits, channels-1:3 bits (mono = 0), bits-per-sample-1:5 bits (16-bit = 15),
                                            // total samples:36 bits.
        let packed: u64 = ((rate as u64) << 44) | (15u64 << 36) | samples.len() as u64;
        info.extend_from_slice(&packed.to_be_bytes());
        info.extend_from_slice(&[0u8; 16]); // MD5 unset
        assert_eq!(info.len(), 34);
        out.extend_from_slice(&info);
        // Frame header.
        let mut frame = Vec::new();
        frame.extend_from_slice(&[0xFF, 0xF8]);
        // block size code 7 (16-bit blocksize-1), sample rate code 0 (from STREAMINFO)
        frame.push(0x70);
        // mono (0000), 16-bit (100), reserved 0
        frame.push(0x08);
        frame.push(0x00); // frame number 0 (UTF-8)
        frame.extend_from_slice(&511u16.to_be_bytes()); // blocksize - 1 = 511
        let crc8 = crc8(&frame);
        frame.push(crc8);
        // Subframe: VERBATIM (000001), no wasted bits.
        frame.push(0x02);
        for &s in samples {
            frame.extend_from_slice(&s.to_be_bytes());
        }
        let crc16 = crc16(&frame);
        frame.extend_from_slice(&crc16.to_be_bytes());
        out.extend_from_slice(&frame);
        out
    }

    fn crc8(data: &[u8]) -> u8 {
        let mut crc = 0u8;
        for &byte in data {
            crc ^= byte;
            for _ in 0..8 {
                crc = if crc & 0x80 != 0 {
                    (crc << 1) ^ 0x07
                } else {
                    crc << 1
                };
            }
        }
        crc
    }

    fn crc16(data: &[u8]) -> u16 {
        let mut crc = 0u16;
        for &byte in data {
            crc ^= (byte as u16) << 8;
            for _ in 0..8 {
                crc = if crc & 0x8000 != 0 {
                    (crc << 1) ^ 0x8005
                } else {
                    crc << 1
                };
            }
        }
        crc
    }

    #[test]
    fn wav_to_opus_produces_valid_ogg_opus_and_roundtrips() {
        let dir = tempfile::tempdir().unwrap();
        let wav = dir.path().join("tone.wav");
        let pcm = complex_stereo(2.0, 44_100);
        write_wav_pcm16(&wav, &pcm, 2, 44_100);
        let opus = dir.path().join("tone.opus");
        let mut progress_values = Vec::new();
        let mut cb = |v: f32| progress_values.push(v);
        let report =
            compress_flac_to_opus(&wav, &opus, 128, Some(&mut cb)).expect("transcode succeeds");
        assert_eq!(report.output_channels, 2);
        assert_eq!(report.output_sample_rate, 48_000);
        assert_eq!(report.input_sample_rate, 44_100);
        assert_eq!(report.bitrate_kbps, 128);
        assert!(
            report.duration_ms.abs_diff(2000) <= 40,
            "duration {}",
            report.duration_ms
        );
        assert!(report.output_bytes > 1000);
        assert_eq!(report.output_bytes, fs::metadata(&opus).unwrap().len());
        assert!(!progress_values.is_empty());
        assert!(progress_values.iter().all(|v| (0.0..=1.0).contains(v)));
        assert!(progress_values.windows(2).all(|w| w[1] >= w[0]));
        assert_eq!(*progress_values.last().unwrap(), 1.0);
        let bytes = fs::read(&opus).unwrap();
        assert_eq!(&bytes[..4], b"OggS");
        assert!(bytes.windows(8).any(|w| w == b"OpusHead"));
        assert!(bytes.windows(8).any(|w| w == b"OpusTags"));
        // Actual average bitrate should be in the same order of magnitude as the target.
        let actual_kbps =
            report.output_bytes as f32 * 8.0 / (report.duration_ms.max(1) as f32 / 1000.0) / 1000.0;
        assert!(
            actual_kbps > 32.0 && actual_kbps < 320.0,
            "actual bitrate {actual_kbps}"
        );
        // Decode back with our Opus reader and verify duration/loudness survive.
        let decoded = decode_to_pcm(&opus).expect("decode opus");
        assert_eq!(decoded.sample_rate, 48_000);
        assert_eq!(decoded.channels, 2);
        assert!(
            decoded.duration_ms().abs_diff(2000) <= 60,
            "decoded duration {}",
            decoded.duration_ms()
        );
        let analysis = analyze_track(&opus).unwrap();
        assert_eq!(analysis.codec, "opus");
        assert!(analysis.integrated_lufs.is_finite());
        assert!(analysis.integrated_lufs > -40.0 && analysis.integrated_lufs < 0.0);
        assert!(!fs::read_dir(dir.path())
            .unwrap()
            .flatten()
            .any(|e| { e.file_name().to_string_lossy().ends_with(".part") }));
    }

    #[test]
    fn mono_input_encodes_to_mono_opus_and_resampled_pcm_48k() {
        let dir = tempfile::tempdir().unwrap();
        let wav = dir.path().join("mono.wav");
        let rate = 22_050u32;
        let frames = (rate as f32 * 1.0) as usize;
        let pcm: Vec<f32> = (0..frames)
            .map(|i| (i as f32 / rate as f32 * 440.0 * std::f32::consts::TAU).sin() * 0.5)
            .collect();
        write_wav_pcm16(&wav, &pcm, 1, rate);
        let decoded = decode_to_pcm_48k(&wav).unwrap();
        assert_eq!(decoded.sample_rate, 48_000);
        assert_eq!(decoded.channels, 1);
        assert!(
            decoded.frames().abs_diff(48_000) <= 2,
            "resampled frames {}",
            decoded.frames()
        );
        let opus = dir.path().join("mono.opus");
        let report = compress_flac_to_opus(&wav, &opus, 64, None).unwrap();
        assert_eq!(report.output_channels, 1);
        let opus_decoded = decode_to_pcm(&opus).unwrap();
        assert_eq!(opus_decoded.channels, 1);
        assert!(opus_decoded.duration_ms().abs_diff(1000) <= 40);
    }

    #[test]
    fn rejects_invalid_bitrate_missing_input_and_same_path() {
        let dir = tempfile::tempdir().unwrap();
        let wav = dir.path().join("x.wav");
        write_wav_pcm16(&wav, &stereo_tone(440.0, 0.5, 0.5, 44_100), 2, 44_100);
        let out = dir.path().join("x.opus");
        assert!(compress_flac_to_opus(&dir.path().join("missing.flac"), &out, 128, None).is_err());
        let err = compress_flac_to_opus(&wav, &out, 32, None).unwrap_err();
        assert!(err.contains("outside the supported"));
        let err = compress_flac_to_opus(&wav, &out, 512, None).unwrap_err();
        assert!(err.contains("outside the supported"));
        assert!(compress_flac_to_opus(&wav, &wav, 128, None).is_err());
        let bad = dir.path().join("bad.flac");
        fs::write(&bad, b"not audio at all").unwrap();
        assert!(compress_flac_to_opus(&bad, &out, 128, None).is_err());
        assert!(!out.exists());
    }

    #[test]
    fn analyze_track_reports_loudness_peak_rms_and_energy_for_tone() {
        let dir = tempfile::tempdir().unwrap();
        let wav = dir.path().join("tone.wav");
        // 440 Hz stereo sine at amplitude 0.5 for 3 seconds.
        let rate = 44_100u32;
        write_wav_pcm16(&wav, &stereo_tone(440.0, 0.5, 3.0, rate), 2, rate);
        let analysis = analyze_track(&wav).unwrap();
        assert_eq!(analysis.sample_rate, rate);
        assert_eq!(analysis.channels, 2);
        assert_eq!(analysis.codec, "pcm");
        assert!(analysis.duration_ms.abs_diff(3000) <= 15);
        assert!(analysis.integrated_lufs.is_finite());
        // 440 Hz at 0.5 amplitude: RMS -9.03 dBFS, LUFS a bit higher due to K-weighting.
        assert!(
            analysis.integrated_lufs > -12.0 && analysis.integrated_lufs < -1.0,
            "lufs {}",
            analysis.integrated_lufs
        );
        assert!(
            (analysis.rms_dbfs - (-9.03)).abs() < 0.3,
            "rms {}",
            analysis.rms_dbfs
        );
        assert!(
            (analysis.sample_peak_dbfs - (-6.02)).abs() < 0.3,
            "sample peak {}",
            analysis.sample_peak_dbfs
        );
        assert!(
            (analysis.true_peak_dbfs - (-6.02)).abs() < 0.8,
            "true peak {}",
            analysis.true_peak_dbfs
        );
        assert!(
            (analysis.energy - 0.5).abs() < 0.03,
            "energy {}",
            analysis.energy
        );
        // A steady sine has no rhythmic onsets.
        assert_eq!(analysis.bpm, None);
    }

    #[test]
    fn analyze_track_estimates_bpm_from_click_track() {
        let dir = tempfile::tempdir().unwrap();
        let wav = dir.path().join("clicks.wav");
        let rate = 44_100u32;
        let seconds = 8.0f32;
        let frames = (rate as f32 * seconds) as usize;
        let mut samples = vec![0.0f32; frames * 2];
        let click_len = (rate as f32 * 0.02) as usize;
        let period = (rate as f32 * 0.5) as usize; // 120 BPM
        for beat in 0..(frames / period) {
            let start = beat * period;
            for i in 0..click_len.min(frames - start) {
                let env = 1.0 - i as f32 / click_len as f32;
                let v =
                    ((i as f32 / rate as f32) * 1500.0 * std::f32::consts::TAU).sin() * 0.8 * env;
                samples[(start + i) * 2] = v;
                samples[(start + i) * 2 + 1] = v;
            }
        }
        write_wav_pcm16(&wav, &samples, 2, rate);
        let analysis = analyze_track(&wav).unwrap();
        let bpm = analysis.bpm.expect("bpm estimated");
        assert!((bpm - 120.0).abs() <= 4.0, "expected ~120 BPM, got {bpm}");
        assert!(analysis.integrated_lufs.is_finite());
    }

    #[test]
    fn decodes_minimal_flac_fixture_and_transcodes_it() {
        let dir = tempfile::tempdir().unwrap();
        let flac = dir.path().join("fixture.flac");
        let rate = 44_100u32;
        let fixture: Vec<i16> = (0..512)
            .map(|i| {
                let t = i as f32 / rate as f32;
                ((t * 440.0 * std::f32::consts::TAU).sin() * 0.5 * 32767.0) as i16
            })
            .collect();
        fs::write(&flac, minimal_flac_bytes(&fixture, rate)).unwrap();
        let decoded = decode_to_pcm_48k(&flac).expect("symphonia decodes FLAC fixture");
        assert_eq!(decoded.sample_rate, 48_000);
        assert_eq!(decoded.channels, 1);
        let expected_frames = (512.0f64 * 48_000.0 / 44_100.0).round() as usize;
        assert!(
            decoded.frames().abs_diff(expected_frames) <= 32,
            "frames {} vs {}",
            decoded.frames(),
            expected_frames
        );
        let peak = decoded.samples.iter().fold(0.0f32, |a, &s| a.max(s.abs()));
        assert!(peak > 0.3 && peak <= 0.7, "peak {peak}");
        let analysis = analyze_track(&flac).unwrap();
        assert_eq!(analysis.codec, "flac");
        assert_eq!(analysis.sample_rate, rate);
        assert_eq!(analysis.channels, 1);
        assert!(analysis.integrated_lufs.is_finite());
        // FLAC -> Opus works through the same pipeline.
        let opus = dir.path().join("fixture.opus");
        let report = compress_flac_to_opus(&flac, &opus, 96, None).unwrap();
        assert_eq!(report.input_sample_rate, rate);
        assert!(report.output_bytes > 100);
        let decoded_opus = decode_to_pcm(&opus).unwrap();
        assert!(decoded_opus.frames() > 400);
    }

    #[test]
    fn silence_analysis_is_finite() {
        let dir = tempfile::tempdir().unwrap();
        let wav = dir.path().join("silence.wav");
        write_wav_pcm16(&wav, &vec![0.0f32; 44_100 * 2 * 2], 2, 44_100);
        let analysis = analyze_track(&wav).unwrap();
        assert_eq!(analysis.integrated_lufs, -70.0);
        assert_eq!(analysis.true_peak_dbfs, -120.0);
        assert_eq!(analysis.rms_dbfs, -120.0);
        assert_eq!(analysis.energy, 0.0);
        assert_eq!(analysis.bpm, None);
    }
}
