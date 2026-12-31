//! Audio DSP contract: builds real libmpv/ffmpeg audio filter chains (ReplayGain/LUFS -> AutoEQ/EQ
//! -> DRC -> Vocal Remover -> Skip Silence -> channel balance/mono) plus the offline AutoEQ index
//! (5000+ models, profiles fetched on demand and cached by the client).

use core_models::{
    AudioCodec, AutoEqBand, AutoEqModel, AutoEqPreset, AutoEqProfile, DspConfig, TimeRange,
};
use percent_encoding::{percent_decode_str, utf8_percent_encode, NON_ALPHANUMERIC};

/// 10 graphic equalizer bands in Hz.
pub const EQ_BAND_FREQS_HZ: [f32; 10] = [
    31.0, 62.0, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0,
];

/// AutoEQ results index (jaakkopasanen/AutoEq, MIT-licensed data) bundled offline.
const AUTOEQ_INDEX: &str = include_str!("../data/autoeq_index.md");
const AUTOEQ_RAW_BASE: &str =
    "https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/";

/// Builds the libmpv `af` filter string for the configured DSP chain. Order follows the project
/// DSP skill: ReplayGain/LUFS -> AutoEQ/10-band EQ -> DRC -> Vocal Remover -> Skip Silence ->
/// stereo balance/mono.
pub fn build_mpv_audio_filter(config: &DspConfig) -> String {
    let mut filters: Vec<String> = Vec::new();
    if config.replay_gain_enabled {
        let target = config.target_lufs.clamp(-30.0, -5.0);
        filters.push(format!("loudnorm=I={target:.1}:TP=-1.5:LRA=11"));
    }
    if config.preamp_db.abs() > 0.01 {
        filters.push(format!(
            "volume={:.2}dB",
            config.preamp_db.clamp(-24.0, 24.0)
        ));
    }
    for band in &config.auto_eq_bands {
        let freq = band.freq_hz.clamp(10.0, 24_000.0);
        let gain = band.gain_db.clamp(-24.0, 24.0);
        if gain.abs() <= 0.01 {
            continue;
        }
        match band.kind.to_ascii_uppercase().as_str() {
            "LSC" => filters.push(format!("lowshelf=f={freq:.1}:g={gain:.2}")),
            "HSC" => filters.push(format!("highshelf=f={freq:.1}:g={gain:.2}")),
            _ => {
                let q = band.q.clamp(0.05, 20.0);
                filters.push(format!("equalizer=f={freq:.1}:t=q:w={q:.3}:g={gain:.2}"));
            }
        }
    }
    if config.eq_bands_db.len() == EQ_BAND_FREQS_HZ.len()
        && config.eq_bands_db.iter().any(|g| g.abs() > 0.01)
    {
        for (freq, gain) in EQ_BAND_FREQS_HZ.iter().zip(&config.eq_bands_db) {
            let g = gain.clamp(-15.0, 15.0);
            if g.abs() > 0.01 {
                filters.push(format!("equalizer=f={freq:.0}:t=q:w=1.41:g={g:.2}"));
            }
        }
    }
    if config.drc_enabled {
        let threshold = config.drc_threshold_db.clamp(-60.0, 0.0);
        let ratio = config.drc_ratio.clamp(1.0, 20.0);
        filters.push(format!(
            "acompressor=threshold={threshold:.1}dB:ratio={ratio:.2}:attack=20:release=250:makeup=1"
        ));
    }
    if config.vocal_remover_enabled {
        // Phase-invert the center channel; keeps bass/side content audible.
        filters.push("pan=stereo|c0=0.5*c0-0.5*c1|c1=0.5*c1-0.5*c0".into());
    }
    if config.skip_silence_enabled {
        let threshold = config.silence_threshold_db.clamp(-80.0, -10.0);
        filters.push(format!(
            "silenceremove=start_periods=1:start_duration=0.25:start_threshold={threshold:.1}dB:stop_periods=-1:stop_duration=0.25:stop_threshold={threshold:.1}dB"
        ));
    }
    let balance = config.balance.clamp(-1.0, 1.0);
    if balance.abs() > 0.005 || config.mono_downmix {
        if config.mono_downmix {
            filters.push("pan=mono|c0=0.5*c0+0.5*c1".into());
        } else {
            let left = if balance > 0.0 { 1.0 - balance } else { 1.0 };
            let right = if balance < 0.0 { 1.0 + balance } else { 1.0 };
            filters.push(format!("pan=stereo|c0={left:.3}*c0|c1={right:.3}*c1"));
        }
    }
    if config.pitch_semitones.abs() > 0.01 {
        let ratio = 2f32.powf(config.pitch_semitones.clamp(-12.0, 12.0) / 12.0);
        filters.push(format!("rubberband=pitch={ratio:.4}"));
    }
    if let Some(width) = config.spatial_width {
        let width = width.clamp(0.0, 1.0);
        if width > 0.01 {
            // Stereo widening (spatial/"8D" width): 1.0 = neutral, up to 2.5 = wide.
            filters.push(format!("extrastereo=m={:.2}", 1.0 + width * 1.5));
        }
    }
    if let Some(mix) = config.reverb_mix {
        let mix = mix.clamp(0.0, 1.0);
        if mix > 0.01 {
            let wet = 0.5 * mix;
            filters.push(format!("aecho=0.8:0.85:60|120:{wet:.2}|{:.2}", wet * 0.7));
        }
    }
    filters.join(",")
}

/// mpv key=value options for speed/pitch handling. `speed` uses pitch correction so tempo changes
/// do not shift pitch; `audio-pitch-correction` is required by mpv.
pub fn build_mpv_property_list(config: &DspConfig) -> Vec<String> {
    let mut props = Vec::new();
    let speed = config.speed.clamp(0.5, 2.0);
    if (speed - 1.0).abs() > 0.005 {
        props.push(format!("speed={speed:.3}"));
        props.push("audio-pitch-correction=yes".into());
    }
    if config.gapless {
        props.push("gapless-audio=yes".into());
    } else {
        props.push("gapless-audio=no".into());
    }
    let filter = build_mpv_audio_filter(config);
    if !filter.is_empty() {
        props.push(format!("af={filter}"));
    }
    if config.bit_perfect {
        // WASAPI exclusive / audio exclusive prevents the OS mixer resampling.
        props.push("audio-exclusive=yes".into());
    }
    props
}

/// Computes a ReplayGain compensation gain with True-Peak-headroom clipping protection.
pub fn loudness_gain_db(source_lufs: f32, target_lufs: f32, true_peak_db: Option<f32>) -> f32 {
    let mut gain = target_lufs - source_lufs;
    if let Some(peak) = true_peak_db {
        let max_gain = -1.0 - peak;
        if gain > max_gain {
            gain = max_gain;
        }
    }
    gain.clamp(-24.0, 24.0)
}

/// Parses an AutoEQ `ParametricEQ.txt` file into a typed profile.
pub fn parse_autoeq_profile(model_id: &str, text: &str) -> AutoEqProfile {
    let mut preamp_db = 0.0f32;
    let mut bands = Vec::new();
    for line in text.lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix("Preamp:") {
            if let Some(num) = rest.split_whitespace().next() {
                preamp_db = num.parse().unwrap_or(0.0);
            }
            continue;
        }
        if !trimmed.starts_with("Filter") {
            continue;
        }
        let tokens: Vec<&str> = trimmed.split_whitespace().collect();
        // Filter N: ON PK Fc 180 Hz Gain -3.3 dB Q 0.57
        let kind = tokens
            .iter()
            .position(|t| *t == "Fc")
            .and_then(|i| i.checked_sub(1))
            .and_then(|i| tokens.get(i).copied())
            .unwrap_or("PK");
        let mut freq = 0.0f32;
        let mut gain = 0.0f32;
        let mut q = 1.0f32;
        for i in 0..tokens.len() {
            match tokens[i] {
                "Fc" => {
                    if let Some(v) = tokens.get(i + 1).and_then(|t| t.parse().ok()) {
                        freq = v;
                    }
                }
                "Gain" => {
                    if let Some(v) = tokens.get(i + 1).and_then(|t| t.parse().ok()) {
                        gain = v;
                    }
                }
                "Q" => {
                    if let Some(v) = tokens.get(i + 1).and_then(|t| t.parse().ok()) {
                        q = v;
                    }
                }
                _ => {}
            }
        }
        if freq > 0.0 {
            bands.push(AutoEqBand {
                freq_hz: freq,
                gain_db: gain,
                q: q.max(0.05),
                kind: kind.to_string(),
            });
        }
    }
    AutoEqProfile {
        model_id: model_id.to_string(),
        preamp_db,
        bands,
        raw: text.to_string(),
    }
}

/// Converts an AutoEQ profile to an `AutoEqPreset`.
pub fn profile_to_preset(profile: &AutoEqProfile, name: &str) -> AutoEqPreset {
    AutoEqPreset {
        model_id: profile.model_id.clone(),
        name: name.to_string(),
        source: "AutoEQ".into(),
        bands: profile.bands.clone(),
    }
}

/// Parses the bundled AutoEQ `INDEX.md` into searchable model entries.
pub fn parse_autoeq_index(markdown: &str) -> Vec<AutoEqModel> {
    let mut out = Vec::new();
    for line in markdown.lines() {
        let Some(rest) = line.trim().strip_prefix("- [") else {
            continue;
        };
        let Some(close) = rest.find("](") else {
            continue;
        };
        let name = rest[..close].trim().to_string();
        let after = &rest[close + 2..];
        let Some(link_end) = after.find(')') else {
            continue;
        };
        let raw_path = &after[..link_end];
        let path = raw_path.trim_start_matches("./").to_string();
        let tail = after[link_end + 1..].trim();
        let (source, rig) = if let Some(by_rest) = tail.strip_prefix("by ") {
            if let Some((src, rig)) = by_rest.split_once(" on ") {
                (src.trim().to_string(), rig.trim().to_string())
            } else {
                (by_rest.trim().to_string(), String::new())
            }
        } else {
            (String::new(), String::new())
        };
        out.push(AutoEqModel {
            model_id: path.clone(),
            name,
            path,
            source,
            rig,
        });
    }
    out
}

/// Full offline AutoEQ catalog (parsed lazily every call; ~5000 entries is cheap and cached in Dart).
pub fn autoeq_catalog() -> Vec<AutoEqModel> {
    parse_autoeq_index(AUTOEQ_INDEX)
}

/// Case-insensitive substring search across the offline AutoEQ index.
pub fn search_autoeq(query: &str, limit: usize) -> Vec<AutoEqModel> {
    let needle = query.trim().to_lowercase();
    if needle.is_empty() {
        return autoeq_catalog().into_iter().take(limit.max(1)).collect();
    }
    let tokens: Vec<&str> = needle.split_whitespace().collect();
    autoeq_catalog()
        .into_iter()
        .filter(|m| {
            let hay = format!("{} {} {}", m.name, m.source, m.rig).to_lowercase();
            tokens.iter().all(|t| hay.contains(t))
        })
        .take(limit.max(1))
        .collect()
}

/// URL of the model's ParametricEQ.txt in the AutoEQ repository.
pub fn autoeq_profile_url(model_id: &str) -> String {
    let encoded_path = model_id.trim_start_matches("./");
    // File name equals the last path segment + " ParametricEQ.txt"; preserve path '/'.
    let encoded_name = encoded_path.rsplit('/').next().unwrap_or(encoded_path);
    let decoded_name = percent_decode_str(encoded_name).decode_utf8_lossy();
    let file_segment = format!("{decoded_name} ParametricEQ.txt");
    let encoded_file = utf8_percent_encode(&file_segment, NON_ALPHANUMERIC)
        .to_string()
        .replace("%2E", ".");
    // Path segments are already percent-encoded in INDEX.md; only encode spaces defensively.
    let safe_path = encoded_path.replace(' ', "%20");
    format!("{AUTOEQ_RAW_BASE}{safe_path}/{encoded_file}")
}

/// Returns the estimated new rate for a cached FLAC after transcoding to Opus 256 kbps.
pub fn estimated_opus_bytes(flac_bytes: u64, duration_ms: u64) -> u64 {
    let opus = duration_ms.saturating_mul(256_000) / 8_000;
    if opus == 0 {
        flac_bytes / 3
    } else {
        opus.min(flac_bytes)
    }
}

/// Applies optional A-B repeat clamping to a position (returns whether to loop).
pub fn ab_loop_should_wrap(ab: Option<TimeRange>, position_ms: u64) -> bool {
    ab.is_some_and(|r| r.end_ms > r.start_ms && position_ms >= r.end_ms)
}

/// Heuristic bitrate/codec label from libmpv decoded params. Never fakes source metadata.
pub fn quality_label(
    codec: Option<&str>,
    bitrate_kbps: Option<u32>,
    sample_rate_hz: Option<u32>,
    bit_depth: Option<u8>,
) -> String {
    let mut parts = Vec::new();
    if let Some(c) = codec.filter(|s| !s.trim().is_empty()) {
        parts.push(c.to_uppercase());
    }
    if let Some(bits) = bit_depth {
        if let Some(sr) = sample_rate_hz.filter(|v| *v > 0) {
            parts.push(format!("{bits}-bit / {:.1} kHz", sr as f32 / 1000.0));
        }
    } else if let Some(sr) = sample_rate_hz.filter(|v| *v > 0) {
        parts.push(format!("{:.1} kHz", sr as f32 / 1000.0));
    }
    if let Some(br) = bitrate_kbps.filter(|v| *v > 0) {
        parts.push(format!("{br} kbps"));
    }
    parts.join(" · ")
}

/// Maps codec string to canonical codec when possible.
pub fn codec_from_label(label: &str) -> Option<AudioCodec> {
    let lower = label.to_lowercase();
    if lower.contains("flac") {
        Some(AudioCodec::Flac)
    } else if lower.contains("opus") {
        Some(AudioCodec::Opus)
    } else if lower.contains("aac") || lower.contains("m4a") {
        Some(AudioCodec::Aac)
    } else if lower.contains("mp3") {
        Some(AudioCodec::Mp3)
    } else if lower.contains("ogg") || lower.contains("vorbis") {
        Some(AudioCodec::Ogg)
    } else if lower.contains("wav") {
        Some(AudioCodec::Wav)
    } else if lower.contains("alac") {
        Some(AudioCodec::Alac)
    } else {
        None
    }
}

/// Computes a Hann-windowed radix-2 FFT and returns magnitudes for bins `0..fft_size/2`.
/// The input is zero-padded (or truncated) to the next power of two not exceeding 4096.
pub fn fft_magnitudes(samples: &[f32], fft_size: usize) -> Vec<f32> {
    let n = fft_size.next_power_of_two().clamp(2, 4096);
    let mut re = vec![0.0f32; n];
    let mut im = vec![0.0f32; n];
    let len = samples.len().min(n);
    for i in 0..len {
        let w = 0.5 - 0.5 * (2.0 * std::f32::consts::PI * i as f32 / (len.max(2) - 1) as f32).cos();
        re[i] = samples[i] * w;
    }
    // Iterative Cooley-Tukey bit reversal.
    let mut j = 0usize;
    for i in 0..n {
        if i < j {
            re.swap(i, j);
            im.swap(i, j);
        }
        let mut bit = n >> 1;
        while j & bit != 0 {
            j ^= bit;
            bit >>= 1;
        }
        j ^= bit;
    }
    let mut size = 2usize;
    while size <= n {
        let angle = -2.0 * std::f32::consts::PI / size as f32;
        let (w_re, w_im) = (angle.cos(), angle.sin());
        let mut start = 0usize;
        while start < n {
            let (mut cur_re, mut cur_im) = (1.0f32, 0.0f32);
            for k in 0..size / 2 {
                let a = start + k;
                let b = a + size / 2;
                let t_re = re[b] * cur_re - im[b] * cur_im;
                let t_im = re[b] * cur_im + im[b] * cur_re;
                re[b] = re[a] - t_re;
                im[b] = im[a] - t_im;
                re[a] += t_re;
                im[a] += t_im;
                let next_re = cur_re * w_re - cur_im * w_im;
                cur_im = cur_re * w_im + cur_im * w_re;
                cur_re = next_re;
            }
            start += size;
        }
        size <<= 1;
    }
    let half = n / 2;
    (0..half)
        .map(|k| (re[k] * re[k] + im[k] * im[k]).sqrt())
        .collect()
}

/// Splits a mono sample window into logarithmically spaced spectrum bands normalised to `0..1`.
/// Band edges span `20 Hz .. min(20 kHz, sample_rate/2)`; output length equals `bands`.
pub fn spectrum_bands(samples: &[f32], sample_rate: u32, bands: usize) -> Vec<f32> {
    let bands = bands.clamp(1, 256);
    let fft_size = samples.len().next_power_of_two().clamp(64, 4096);
    let mags = fft_magnitudes(samples, fft_size);
    let nyquist = sample_rate.max(1) as f32 / 2.0;
    let f_min: f32 = 20.0;
    let f_max = 20_000.0f32.min(nyquist);
    if f_max <= f_min * 1.01 {
        return vec![0.0; bands];
    }
    let bin_hz = sample_rate.max(1) as f32 / fft_size as f32;
    let mut out = vec![0.0f32; bands];
    let mut energy = vec![0.0f32; bands];
    for (bin, mag) in mags.iter().enumerate().skip(1) {
        let freq = bin as f32 * bin_hz;
        if freq < f_min || freq > f_max {
            continue;
        }
        let ratio = (freq / f_min).ln() / (f_max / f_min).ln();
        let idx = ((ratio * bands as f32).floor() as usize).min(bands - 1);
        energy[idx] += mag * mag;
    }
    let peak = energy.iter().copied().fold(0.0f32, f32::max).max(1e-9);
    for (i, value) in energy.iter().enumerate() {
        out[i] = (value / peak).sqrt().clamp(0.0, 1.0);
    }
    if out.iter().all(|v| *v == 0.0) {
        return vec![0.0; bands];
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fft_spectrum_band_peaks_at_sine_frequency() {
        let rate = 8000u32;
        let samples: Vec<f32> = (0..2048)
            .map(|i| (2.0 * std::f32::consts::PI * 1000.0 * i as f32 / rate as f32).sin())
            .collect();
        let mags = fft_magnitudes(&samples, 2048);
        assert_eq!(mags.len(), 1024);
        let peak_bin = mags
            .iter()
            .enumerate()
            .max_by(|a, b| a.1.partial_cmp(b.1).unwrap())
            .unwrap()
            .0;
        // Bin width = 8000/2048 = 3.90625 Hz; 1000 Hz -> bin 256.
        assert!((peak_bin as i32 - 256).abs() <= 2, "peak bin {peak_bin}");
        let bands = spectrum_bands(&samples, rate, 32);
        assert_eq!(bands.len(), 32);
        let peak_band = bands
            .iter()
            .enumerate()
            .max_by(|a, b| a.1.partial_cmp(b.1).unwrap())
            .unwrap()
            .0;
        let band_hz =
            |idx: usize| 20.0 * (20_000.0f32.min(rate as f32 / 2.0) / 20.0).powf(idx as f32 / 32.0);
        assert!(1000.0 >= band_hz(peak_band) * 0.8 && 1000.0 <= band_hz(peak_band + 1) * 1.25);
        assert!(spectrum_bands(&[0.0; 512], rate, 16)
            .iter()
            .all(|v| *v == 0.0));
    }

    #[test]
    fn filter_chain_follows_expected_order_and_skips_zero_eq() {
        let mut cfg = DspConfig::default();
        assert_eq!(build_mpv_audio_filter(&cfg), "");
        cfg.replay_gain_enabled = true;
        cfg.eq_bands_db[0] = 3.0;
        cfg.drc_enabled = true;
        cfg.vocal_remover_enabled = true;
        cfg.skip_silence_enabled = true;
        cfg.mono_downmix = true;
        let filter = build_mpv_audio_filter(&cfg);
        let loudnorm = filter.find("loudnorm=").unwrap();
        let eq = filter.find("equalizer=f=31").unwrap();
        let drc = filter.find("acompressor=").unwrap();
        let vocal = filter.find("pan=stereo").unwrap();
        let silence = filter.find("silenceremove=").unwrap();
        let mono = filter.find("pan=mono").unwrap();
        assert!(loudnorm < eq && eq < drc && drc < vocal && vocal < silence && silence < mono);
    }

    #[test]
    fn balance_and_pitch_produce_real_filters() {
        let mut cfg = DspConfig {
            balance: -0.5,
            pitch_semitones: 12.0,
            ..DspConfig::default()
        };
        let filter = build_mpv_audio_filter(&cfg);
        assert!(filter.contains("pan=stereo|c0=1.000*c0|c1=0.500*c1"));
        assert!(filter.contains("rubberband=pitch=2.0000"));
        cfg.speed = 1.25;
        let props = build_mpv_property_list(&cfg);
        assert!(props.iter().any(|p| p == "speed=1.250"));
        assert!(props.iter().any(|p| p == "audio-pitch-correction=yes"));
    }

    #[test]
    fn spatial_width_and_reverb_emit_bounded_filters() {
        let mut cfg = DspConfig {
            spatial_width: Some(0.4),
            reverb_mix: Some(0.5),
            ..DspConfig::default()
        };
        let filter = build_mpv_audio_filter(&cfg);
        assert!(filter.contains("extrastereo=m=1.60"), "got {filter}");
        assert!(
            filter.contains("aecho=0.8:0.85:60|120:0.25|0.17"),
            "got {filter}"
        );
        cfg.spatial_width = Some(5.0);
        cfg.reverb_mix = Some(-2.0);
        let extreme = build_mpv_audio_filter(&cfg);
        assert!(extreme.contains("extrastereo=m=2.50"));
        assert!(!extreme.contains("aecho="));
        cfg.spatial_width = Some(0.0);
        cfg.reverb_mix = Some(0.0);
        assert_eq!(build_mpv_audio_filter(&cfg), "");
    }

    #[test]
    fn loudness_gain_respects_true_peak_headroom() {
        let g = loudness_gain_db(-20.0, -14.0, Some(-2.0));
        assert!((g - 1.0).abs() < 0.001);
        assert_eq!(loudness_gain_db(-20.0, -14.0, None), 6.0);
    }

    #[test]
    fn autoeq_profile_parses_real_parametric_format() {
        let text = "Preamp: -6.0 dB\nFilter 1: ON LSC Fc 105 Hz Gain 5.5 dB Q 0.70\nFilter 2: ON PK Fc 180 Hz Gain -3.3 dB Q 0.57\nFilter 3: ON HSC Fc 10000 Hz Gain -1.1 dB Q 0.70\n";
        let profile = parse_autoeq_profile("crinacle/711 in-ear/1Custom SA02", text);
        assert_eq!(profile.preamp_db, -6.0);
        assert_eq!(profile.bands.len(), 3);
        assert_eq!(profile.bands[0].kind, "LSC");
        assert_eq!(profile.bands[1].freq_hz, 180.0);
        assert_eq!(profile.bands[1].gain_db, -3.3);
        assert_eq!(profile.bands[2].kind, "HSC");
        assert_eq!(profile.bands[2].freq_hz, 10000.0);
    }

    #[test]
    fn bundled_autoeq_index_has_over_5000_models_and_search_works() {
        let catalog = autoeq_catalog();
        assert!(catalog.len() > 5000, "got {}", catalog.len());
        let hits = search_autoeq("Sony WH-1000XM5", 5);
        assert!(!hits.is_empty());
        let url = autoeq_profile_url(&hits[0].model_id);
        assert!(url
            .starts_with("https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/"));
        assert!(url.ends_with("ParametricEQ.txt"));
    }

    #[test]
    fn autoeq_url_matches_real_repository_layout() {
        let url = autoeq_profile_url("crinacle/711%20in-ear/1Custom%20SA02");
        assert_eq!(
            url,
            "https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/crinacle/711%20in-ear/1Custom%20SA02/1Custom%20SA02%20ParametricEQ.txt"
        );
    }

    #[test]
    fn ab_loop_and_quality_label() {
        let range = Some(TimeRange {
            start_ms: 1_000,
            end_ms: 5_000,
        });
        assert!(!ab_loop_should_wrap(range, 4_999));
        assert!(ab_loop_should_wrap(range, 5_000));
        assert_eq!(
            quality_label(Some("flac"), Some(2840), Some(96000), Some(24)),
            "FLAC · 24-bit / 96.0 kHz · 2840 kbps"
        );
        assert_eq!(codec_from_label("FLAC"), Some(AudioCodec::Flac));
    }
}
