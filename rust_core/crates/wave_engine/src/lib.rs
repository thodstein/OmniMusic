//! Autonomous «My Wave» engine: local taste weighting, hybrid ranking, harmonic BPM/Camelot
//! automix helpers, Local Wrapped analytics, Smart Playlists and Global Ban List filtering.

use std::collections::{HashMap, HashSet};

use core_models::{
    normalize_for_match, CanonicalTrack, PlaybackHistoryEvent, TasteProfile, TrackFeatures,
    VocalMode, WaveConfig, WaveMood, WavePlan, WrappedItem, WrappedStats,
};
use serde::{Deserialize, Serialize};

pub const WEIGHT_COMPLETED: f64 = 2.0;
pub const WEIGHT_LIKE: f64 = 5.0;
pub const WEIGHT_REPEAT: f64 = 3.0;
pub const WEIGHT_PLAYLIST_ADD: f64 = 4.0;
pub const WEIGHT_EARLY_SKIP: f64 = -3.0;
pub const WEIGHT_DISLIKE: f64 = -100.0;
pub const BAN_THRESHOLD: f64 = -50.0;

/// Time-of-day cluster used to separate taste vectors.
pub fn time_bucket_for_hour(hour: u8) -> &'static str {
    match hour {
        5..=11 => "morning",
        12..=16 => "day",
        17..=22 => "evening",
        _ => "night",
    }
}

/// Weight delta for a playback event: completion >80% (+2), early skip <15s (-3), otherwise 0.
pub fn event_weight(event: &PlaybackHistoryEvent, duration_ms: u64) -> f64 {
    if (event.skipped_early || event.context != "repeat")
        && event.ms_played < 15_000
        && !event.completed
    {
        return WEIGHT_EARLY_SKIP;
    }
    if event.completed || (duration_ms > 0 && event.ms_played as f64 / duration_ms as f64 >= 0.8) {
        return WEIGHT_COMPLETED;
    }
    0.0
}

/// Applies a playback event to the in-memory taste profile (track + artist keys).
pub fn apply_playback_event(
    profile: &mut TasteProfile,
    event: &PlaybackHistoryEvent,
    duration_ms: u64,
    artist: Option<&str>,
) -> f64 {
    let delta = event_weight(event, duration_ms);
    if delta == 0.0 {
        return 0.0;
    }
    let track_key = format!("track:{}", event.track_id);
    *profile.weights.entry(track_key).or_insert(0.0) += delta;
    if let Some(artist) = artist.filter(|a| !a.trim().is_empty()) {
        let artist_key = format!("artist:{}", artist.trim().to_lowercase());
        *profile.weights.entry(artist_key).or_insert(0.0) += delta * 0.5;
    }
    profile.updated_at_ms = event.started_at_ms.max(profile.updated_at_ms);
    delta
}

/// Adds a positive or negative taste delta for an entity key (`track:<id>`, `artist:<name>`).
pub fn add_taste_weight(profile: &mut TasteProfile, key: &str, delta: f64, now_ms: i64) -> f64 {
    let entry = profile.weights.entry(key.to_string()).or_insert(0.0);
    *entry = (*entry + delta).clamp(-1000.0, 1000.0);
    profile.updated_at_ms = now_ms;
    *entry
}

fn track_weight(profile: &TasteProfile, track: &CanonicalTrack) -> f64 {
    let mut weight = profile
        .weights
        .get(&format!("track:{}", track.id))
        .copied()
        .unwrap_or(0.0);
    for artist in &track.artists {
        weight += profile
            .weights
            .get(&format!("artist:{}", artist.to_lowercase()))
            .copied()
            .unwrap_or(0.0)
            * 0.5;
    }
    weight
}

/// Generates a ranked infinite-stream seed from the candidate pool, applying all Wave filters.
pub fn generate_wave(
    config: &WaveConfig,
    candidates: &[CanonicalTrack],
    profile: &TasteProfile,
    history: &[PlaybackHistoryEvent],
    banned_keys: &[String],
    now_ms: i64,
) -> WavePlan {
    let window_start =
        now_ms.saturating_sub((config.history_window_hours.max(1) as i64) * 3_600_000);
    let recently_played: HashSet<&str> = history
        .iter()
        .filter(|e| e.started_at_ms >= window_start)
        .map(|e| e.track_id.as_str())
        .collect();
    let banned_lower: HashSet<String> = banned_keys.iter().map(|k| k.to_lowercase()).collect();
    let excluded_artists: HashSet<String> = config
        .exclude_artists
        .iter()
        .map(|a| a.trim().to_lowercase())
        .collect();
    let deduped = resolver::deduplicate_tracks(candidates.to_vec());
    let discovery = config.discovery_ratio.clamp(0.0, 1.0) as f64;

    let mut scored: Vec<(CanonicalTrack, f64)> = Vec::new();
    for track in deduped {
        if recently_played.contains(track.id.as_str()) {
            continue;
        }
        let hay = normalize_for_match(&format!(
            "{} {}",
            track.title,
            track.album.clone().unwrap_or_default()
        ));
        let artist_lower: Vec<String> = track.artists.iter().map(|a| a.to_lowercase()).collect();
        if artist_lower.iter().any(|a| {
            excluded_artists.contains(a)
                || banned_lower.contains(&format!("artist:{a}"))
                || banned_lower.contains(a)
        }) {
            continue;
        }
        if banned_lower.contains(&format!("track:{}", track.id))
            || banned_lower.contains(&normalize_for_match(&track.title))
        {
            continue;
        }
        if banned_lower
            .iter()
            .any(|b| b.starts_with("word:") && hay.contains(b.trim_start_matches("word:")))
        {
            continue;
        }
        if !matches_vocal_mode(config.vocal_mode, &track) {
            continue;
        }
        let weight = track_weight(profile, &track);
        if weight <= BAN_THRESHOLD {
            continue;
        }
        let known = profile.weights.contains_key(&format!("track:{}", track.id)) || weight != 0.0;
        let mut score = if known {
            (1.0 - discovery * 0.5) * weight / 5.0 + (1.0 - discovery) * 1.5
        } else {
            discovery * 2.5
        };
        let mood_score = mood_match_score(config.mood, &hay);
        score += if config.mood == WaveMood::Any {
            0.0
        } else if mood_score > 0.0 {
            mood_score * 2.5
        } else {
            -1.5
        };
        if track.local_path.is_some() || track.cache_status == core_models::CacheStatus::Downloaded
        {
            score += 0.4;
        }
        if track.is_explicit {
            score += 0.1;
        }
        scored.push((track, score));
    }
    scored.sort_by(|a, b| {
        b.1.partial_cmp(&a.1)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then_with(|| a.0.id.cmp(&b.0.id))
    });
    // Artist diversity: when the pool has at least four distinct artists, at most two tracks
    // from one artist enter the plan so a single favourite cannot flood the whole wave.
    let distinct_artists: HashSet<String> = scored
        .iter()
        .filter_map(|(t, _)| t.artists.first())
        .map(|name| name.to_lowercase())
        .collect();
    let max_per_artist = if distinct_artists.len() >= 4 {
        2usize
    } else {
        usize::MAX
    };
    let mut artist_counts: HashMap<String, usize> = HashMap::new();
    let mut picked: Vec<(CanonicalTrack, f64)> = Vec::with_capacity(scored.len());
    for (track, score) in scored {
        let key = track
            .artists
            .first()
            .map(|name| name.to_lowercase())
            .unwrap_or_default();
        let count = artist_counts.entry(key).or_insert(0);
        if *count >= max_per_artist {
            continue;
        }
        *count += 1;
        picked.push((track, score));
    }
    let tracks: Vec<CanonicalTrack> = picked.iter().map(|(t, _)| t.clone()).collect();
    let scores: Vec<f64> = picked.iter().map(|(_, s)| *s).collect();
    WavePlan {
        reason: format!(
            "mood={:?}, discovery={:.2}, vocal={:?}, candidates={}, banned={}, recent_window_h={}",
            config.mood,
            discovery,
            config.vocal_mode,
            tracks.len(),
            banned_keys.len(),
            config.history_window_hours
        ),
        tracks,
        scores,
    }
}

fn matches_vocal_mode(mode: VocalMode, track: &CanonicalTrack) -> bool {
    let hay = format!(
        "{} {}",
        track.title.to_lowercase(),
        track.album.clone().unwrap_or_default().to_lowercase()
    );
    let cyrillic = hay.chars().any(|c| ('\u{0400}'..='\u{04ff}').contains(&c));
    let instrumental_marker = [
        "instrumental",
        "минус",
        "karaoke",
        "piano",
        "orchestral",
        "ambient",
        "classical",
    ]
    .iter()
    .any(|m| hay.contains(m));
    match mode {
        VocalMode::Any => true,
        VocalMode::Instrumental => instrumental_marker,
        VocalMode::Russian => cyrillic,
        VocalMode::Foreign => !cyrillic && !instrumental_marker,
    }
}

fn mood_match_score(mood: WaveMood, hay: &str) -> f64 {
    let words = |list: &[&str]| -> f64 {
        if list.iter().any(|w| hay.contains(w)) {
            0.8
        } else {
            0.0
        }
    };
    match mood {
        WaveMood::Any => 0.0,
        WaveMood::Energetic => words(&[
            "dance", "remix", "phonk", "hard", "rock", "energy", "edm", "techno", "house",
        ]),
        WaveMood::Invigorating => words(&[
            "pop", "dance", "electro", "upbeat", "party", "club", "funk", "disco",
        ]),
        WaveMood::Calm => words(&[
            "acoustic", "chill", "lofi", "lo-fi", "piano", "ambient", "slow", "ballad", "soft",
        ]),
        WaveMood::Focus => words(&[
            "ambient",
            "instrumental",
            "focus",
            "classical",
            "study",
            "piano",
            "drone",
        ]),
    }
}

/// Computes Local Wrapped statistics for `[period_start_ms, period_end_ms)`.
pub fn wrapped_stats(
    events: &[PlaybackHistoryEvent],
    tracks: &[CanonicalTrack],
    period_start_ms: i64,
    period_end_ms: i64,
) -> WrappedStats {
    let track_map: HashMap<&str, &CanonicalTrack> =
        tracks.iter().map(|t| (t.id.as_str(), t)).collect();
    let mut total_ms = 0u64;
    let mut play_count = 0u32;
    let mut track_stats: HashMap<String, (u32, u64)> = HashMap::new();
    let mut artist_stats: HashMap<String, (u32, u64)> = HashMap::new();
    let mut album_stats: HashMap<String, (u32, u64)> = HashMap::new();
    let mut hourly_heatmap = vec![0u32; 24];
    let days = (((period_end_ms - period_start_ms).max(0) as f64 / 86_400_000.0).ceil() as usize)
        .clamp(1, 366);
    let mut daily_counts = vec![0u32; days];

    for event in events {
        if event.started_at_ms < period_start_ms || event.started_at_ms >= period_end_ms {
            continue;
        }
        total_ms += event.ms_played;
        play_count += 1;
        let entry = track_stats.entry(event.track_id.clone()).or_default();
        entry.0 += 1;
        entry.1 += event.ms_played;
        if let Some(track) = track_map.get(event.track_id.as_str()) {
            for artist in &track.artists {
                let a = artist_stats.entry(artist.clone()).or_default();
                a.0 += 1;
                a.1 += event.ms_played;
            }
            if let Some(album) = track
                .album
                .as_deref()
                .filter(|album| !album.trim().is_empty())
            {
                let entry = album_stats.entry(album.trim().to_string()).or_default();
                entry.0 += 1;
                entry.1 += event.ms_played;
            }
        }
        let hour = hour_utc_from_ms(event.started_at_ms);
        hourly_heatmap[hour as usize] += 1;
        let day_idx = ((event.started_at_ms - period_start_ms) / 86_400_000)
            .clamp(0, (days - 1) as i64) as usize;
        daily_counts[day_idx] += 1;
    }
    let top_tracks = top_items(track_stats, |id| {
        track_map
            .get(id)
            .map(|t| {
                format!(
                    "{} — {}",
                    t.artists.first().cloned().unwrap_or_default(),
                    t.title
                )
            })
            .unwrap_or_else(|| id.to_string())
    });
    let top_artists = top_items(artist_stats, |a| a.to_string());
    let top_albums = top_items(album_stats, |a| a.to_string());
    WrappedStats {
        period_start_ms,
        period_end_ms,
        total_ms,
        play_count,
        top_tracks,
        top_artists,
        top_albums,
        hourly_heatmap,
        daily_counts,
    }
}

fn hour_utc_from_ms(ms: i64) -> u32 {
    let day_ms = 86_400_000i64;
    let day = ms.div_euclid(day_ms);
    let rem = ms.rem_euclid(day_ms);
    let _ = day;
    // The caller's local timezone offset is applied on the client for heatmap display;
    // this UTC hour keeps the Rust engine deterministic.
    (rem / 3_600_000) as u32
}

fn top_items<F: Fn(&str) -> String>(
    stats: HashMap<String, (u32, u64)>,
    label: F,
) -> Vec<WrappedItem> {
    let mut items: Vec<WrappedItem> = stats
        .into_iter()
        .map(|(key, (play_count, total_ms))| WrappedItem {
            label: label(&key),
            key,
            play_count,
            total_ms,
        })
        .collect();
    items.sort_by(|a, b| {
        b.play_count
            .cmp(&a.play_count)
            .then_with(|| b.total_ms.cmp(&a.total_ms))
            .then_with(|| a.key.cmp(&b.key))
    });
    items.truncate(10);
    items
}

/// Smart playlist rules evaluated locally over tracks/features/history.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SmartPlaylistRules {
    #[serde(default)]
    pub artist: Option<String>,
    #[serde(default)]
    pub only_lossless: bool,
    #[serde(default)]
    pub added_within_days: Option<u32>,
    #[serde(default)]
    pub not_played_within_days: Option<u32>,
    #[serde(default)]
    pub min_bpm: Option<f32>,
    #[serde(default)]
    pub max_bpm: Option<f32>,
    #[serde(default)]
    pub camelot_prefix: Option<String>,
    #[serde(default)]
    pub isrc_present: Option<bool>,
    #[serde(default)]
    pub limit: Option<usize>,
}

/// Filters tracks by Smart Playlist rules (BPM/Camelot, FLAC-only, freshness, "forgotten favorites").
pub fn filter_smart_playlist(
    tracks: &[CanonicalTrack],
    rules_json: &str,
    features: &[TrackFeatures],
    feature_ids: &[String],
    history: &[PlaybackHistoryEvent],
    now_ms: i64,
) -> Vec<CanonicalTrack> {
    let rules: SmartPlaylistRules = serde_json::from_str(rules_json).unwrap_or_default();
    let feature_map: HashMap<&str, &TrackFeatures> = feature_ids
        .iter()
        .map(String::as_str)
        .zip(features.iter())
        .collect();
    let last_played: HashMap<&str, i64> = history.iter().fold(HashMap::new(), |mut acc, event| {
        acc.entry(event.track_id.as_str())
            .and_modify(|t: &mut i64| *t = (*t).max(event.started_at_ms))
            .or_insert(event.started_at_ms);
        acc
    });
    let mut out: Vec<CanonicalTrack> = tracks
        .iter()
        .filter(|track| {
            if let Some(artist) = &rules.artist {
                let needle = artist.to_lowercase();
                if !track
                    .artists
                    .iter()
                    .any(|a| a.to_lowercase().contains(&needle))
                {
                    return false;
                }
            }
            if rules.only_lossless {
                let lossless = track.codec.is_some_and(|c| c.is_lossless())
                    || track
                        .local_path
                        .as_deref()
                        .is_some_and(|p| p.to_lowercase().ends_with(".flac"));
                if !lossless {
                    return false;
                }
            }
            if let Some(days) = rules.added_within_days {
                if track.added_at_ms < now_ms.saturating_sub(days as i64 * 86_400_000) {
                    return false;
                }
            }
            if let Some(days) = rules.not_played_within_days {
                let cutoff = now_ms.saturating_sub(days as i64 * 86_400_000);
                if last_played
                    .get(track.id.as_str())
                    .is_some_and(|last| *last > cutoff)
                {
                    return false;
                }
            }
            if rules.isrc_present == Some(true) && track.isrc.is_none() {
                return false;
            }
            if let Some(feat) = feature_map.get(track.id.as_str()) {
                if let Some(min_bpm) = rules.min_bpm {
                    if feat.bpm.is_none_or(|b| b < min_bpm) {
                        return false;
                    }
                }
                if let Some(max_bpm) = rules.max_bpm {
                    if feat.bpm.is_none_or(|b| b > max_bpm) {
                        return false;
                    }
                }
                if let Some(prefix) = &rules.camelot_prefix {
                    if !feat
                        .camelot
                        .as_deref()
                        .is_some_and(|c| c.starts_with(prefix))
                    {
                        return false;
                    }
                }
            } else if rules.min_bpm.is_some()
                || rules.max_bpm.is_some()
                || rules.camelot_prefix.is_some()
            {
                return false;
            }
            true
        })
        .cloned()
        .collect();
    if let Some(limit) = rules.limit {
        out.truncate(limit);
    }
    out
}

/// Converts a musical key (`C`, `Am`, `F#m`, `Bb`, ...) or Camelot code to Camelot notation.
pub fn camelot_from_key(key: &str) -> Option<String> {
    let raw = key.trim();
    if raw.len() >= 2 && raw.len() <= 3 {
        let (num_part, letter_part) = raw.split_at(raw.len() - 1);
        if matches!(letter_part, "A" | "B" | "a" | "b") {
            if let Ok(n) = num_part.parse::<u8>() {
                if (1..=12).contains(&n) {
                    return Some(format!("{n}{}", letter_part.to_uppercase()));
                }
            }
        }
    }
    let (root, minor) =
        if let Some(stripped) = raw.strip_suffix('m').or_else(|| raw.strip_suffix('M')) {
            (stripped, stripped != raw && raw.ends_with('m'))
        } else {
            (raw, false)
        };
    let root_norm = root.replace('♯', "#").replace('♭', "b").trim().to_string();
    let (num, letter) = match (root_norm.as_str(), minor) {
        ("Ab" | "G#", true) => (1, "A"),
        ("B" | "Cb", false) => (1, "B"),
        ("Eb" | "D#", true) => (2, "A"),
        ("F#" | "Gb", false) => (2, "B"),
        ("Bb" | "A#", true) => (3, "A"),
        ("Db" | "C#", false) => (3, "B"),
        ("F", true) => (4, "A"),
        ("Ab" | "G#", false) => (4, "B"),
        ("C", true) => (5, "A"),
        ("Eb" | "D#", false) => (5, "B"),
        ("G", true) => (6, "A"),
        ("Bb" | "A#", false) => (6, "B"),
        ("D", true) => (7, "A"),
        ("F", false) => (7, "B"),
        ("A", true) => (8, "A"),
        ("C", false) => (8, "B"),
        ("E", true) => (9, "A"),
        ("G", false) => (9, "B"),
        ("B", true) => (10, "A"),
        ("D", false) => (10, "B"),
        ("F#" | "Gb", true) => (11, "A"),
        ("A", false) => (11, "B"),
        ("C#" | "Db", true) => (12, "A"),
        ("E", false) => (12, "B"),
        _ => return None,
    };
    Some(format!("{num}{letter}"))
}

/// Harmonic compatibility score between two Camelot codes (1.0 identical, 0.9 adjacent, ...).
pub fn harmonic_compatibility(a: &str, b: &str) -> f32 {
    let parse = |code: &str| -> Option<(i32, char)> {
        if code.len() < 2 {
            return None;
        }
        let (num, letter) = code.split_at(code.len() - 1);
        let n = num.parse::<i32>().ok()?;
        let l = letter.chars().next()?.to_ascii_uppercase();
        if !(1..=12).contains(&n) || !matches!(l, 'A' | 'B') {
            return None;
        }
        Some((n, l))
    };
    let (Some((na, la)), Some((nb, lb))) = (parse(a), parse(b)) else {
        return 0.0;
    };
    if na == nb && la == lb {
        return 1.0;
    }
    let diff = (na - nb).abs();
    let circular = diff.min(12 - diff);
    if la == lb && circular == 1 {
        return 0.9;
    }
    if na == nb && la != lb {
        return 0.85;
    }
    if circular == 1 && la != lb {
        return 0.7;
    }
    if circular == 2 && la == lb {
        return 0.5;
    }
    0.1
}

/// Orders tracks for harmonic automix (greedy nearest BPM + compatible Camelot key).
pub fn harmonic_automix_order(
    tracks: &[CanonicalTrack],
    features: &[TrackFeatures],
    feature_ids: &[String],
) -> Vec<CanonicalTrack> {
    if tracks.len() <= 1 {
        return tracks.to_vec();
    }
    let feature_map: HashMap<&str, &TrackFeatures> = feature_ids
        .iter()
        .map(String::as_str)
        .zip(features.iter())
        .collect();
    let mut remaining: Vec<usize> = (0..tracks.len()).collect();
    let mut ordered = Vec::with_capacity(tracks.len());
    let mut current = 0usize;
    remaining.retain(|i| *i != current);
    ordered.push(tracks[current].clone());
    while !remaining.is_empty() {
        let cur_feat = feature_map.get(tracks[current].id.as_str()).copied();
        let next_pos = remaining
            .iter()
            .enumerate()
            .max_by(|(_, a), (_, b)| {
                let score = |idx: &&usize| -> f32 {
                    let f = feature_map.get(tracks[**idx].id.as_str()).copied();
                    match (cur_feat, f) {
                        (Some(c), Some(n)) => {
                            let key_score = match (&c.camelot, &n.camelot) {
                                (Some(a), Some(b)) => harmonic_compatibility(a, b),
                                _ => 0.5,
                            };
                            let bpm_score = match (c.bpm, n.bpm) {
                                (Some(a), Some(b)) if a > 0.0 && b > 0.0 => {
                                    let diff = (a - b).abs();
                                    (1.0 - diff / 20.0).max(0.0)
                                }
                                _ => 0.5,
                            };
                            key_score * 0.6 + bpm_score * 0.4
                        }
                        _ => 0.5,
                    }
                };
                score(a)
                    .partial_cmp(&score(b))
                    .unwrap_or(std::cmp::Ordering::Equal)
            })
            .map(|(pos, _)| pos)
            .unwrap_or(0);
        let idx = remaining.remove(next_pos);
        ordered.push(tracks[idx].clone());
        current = idx;
    }
    ordered
}

/// Incognito Mode: events must not be persisted while `now_ms < until_ms`.
pub fn incognito_should_record(until_ms: Option<i64>, now_ms: i64) -> bool {
    !until_ms.is_some_and(|until| now_ms < until)
}

// ---------------------------------------------------------------------------------------------
// Offline audio analysis: energy, tempo (BPM) and tonal key (Camelot) from mono PCM samples.
// ---------------------------------------------------------------------------------------------

fn goertzel_power(samples: &[f32], sample_rate: u32, freq_hz: f32) -> f32 {
    if samples.is_empty() || sample_rate == 0 || freq_hz <= 0.0 {
        return 0.0;
    }
    let omega = 2.0 * std::f32::consts::PI * freq_hz / sample_rate as f32;
    let coeff = 2.0 * omega.cos();
    let (mut s1, mut s2) = (0.0f32, 0.0f32);
    for &sample in samples {
        let s0 = sample + coeff * s1 - s2;
        s2 = s1;
        s1 = s0;
    }
    s1 * s1 + s2 * s2 - coeff * s1 * s2
}

const KRUMHANSL_MAJOR: [f32; 12] = [
    6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88,
];
const KRUMHANSL_MINOR: [f32; 12] = [
    6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17,
];
const PITCH_CLASSES: [&str; 12] = [
    "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B",
];

fn pearson(a: &[f32; 12], b: &[f32; 12]) -> f32 {
    let mean_a = a.iter().sum::<f32>() / 12.0;
    let mean_b = b.iter().sum::<f32>() / 12.0;
    let mut num = 0.0f32;
    let mut den_a = 0.0f32;
    let mut den_b = 0.0f32;
    for i in 0..12 {
        let da = a[i] - mean_a;
        let db = b[i] - mean_b;
        num += da * db;
        den_a += da * da;
        den_b += db * db;
    }
    if den_a <= 1e-12 || den_b <= 1e-12 {
        0.0
    } else {
        num / (den_a.sqrt() * den_b.sqrt())
    }
}

/// Estimates the tonal key as a Camelot code from mono PCM by correlating a Goertzel chroma
/// vector with the Krumhansl-Kessler major/minor profiles.
pub fn estimate_camelot(samples: &[f32], sample_rate: u32) -> Option<String> {
    if samples.len() < 256 || sample_rate == 0 {
        return None;
    }
    let window = &samples[..samples.len().min(16_384)];
    let base_midi: i32 = 48; // C3
    let mut chroma = [0.0f32; 12];
    for midi in base_midi..base_midi + 36 {
        let freq = 440.0 * 2.0f32.powf((midi as f32 - 69.0) / 12.0);
        if freq >= sample_rate as f32 / 2.0 {
            continue;
        }
        let power = goertzel_power(window, sample_rate, freq);
        chroma[(midi % 12) as usize] += power;
    }
    let total: f32 = chroma.iter().sum();
    if total <= 1e-6 {
        return None;
    }
    for c in &mut chroma {
        *c /= total;
    }
    let mut best: Option<(f32, usize, bool)> = None;
    for tonic in 0..12 {
        let mut major = [0.0f32; 12];
        let mut minor = [0.0f32; 12];
        for i in 0..12 {
            major[(i + tonic) % 12] = KRUMHANSL_MAJOR[i];
            minor[(i + tonic) % 12] = KRUMHANSL_MINOR[i];
        }
        for (is_major, profile) in [(true, major), (false, minor)] {
            let score = pearson(&chroma, &profile);
            if best.map(|(s, _, _)| score > s).unwrap_or(true) {
                best = Some((score, tonic, is_major));
            }
        }
    }
    let (score, tonic, is_major) = best?;
    if score < 0.05 {
        return None;
    }
    let root = PITCH_CLASSES[tonic];
    let key = if is_major {
        root.to_string()
    } else {
        format!("{root}m")
    };
    camelot_from_key(&key)
}

/// Estimates tempo (BPM) from a 10 ms RMS onset envelope via autocorrelation over 60..200 BPM.
pub fn estimate_bpm(samples: &[f32], sample_rate: u32) -> Option<f32> {
    if samples.len() < 1024 || sample_rate == 0 {
        return None;
    }
    let frame = ((sample_rate as usize) / 100).max(1); // 10 ms
    let frames: Vec<f32> = samples
        .chunks(frame)
        .map(|chunk| {
            let rms = (chunk.iter().map(|s| s * s).sum::<f32>() / chunk.len() as f32).sqrt();
            rms
        })
        .collect();
    if frames.len() < 100 {
        return None;
    }
    let peak = frames.iter().copied().fold(0.0f32, f32::max);
    if peak < 1e-4 {
        return None;
    }
    let onset: Vec<f32> = frames.windows(2).map(|w| (w[1] - w[0]).max(0.0)).collect();
    let onset_energy: f32 = onset.iter().map(|v| v * v).sum();
    if onset_energy <= 1e-9 {
        return None;
    }
    // Lags 30..=100 frames correspond to 200..60 BPM.
    let mut best_lag = 0usize;
    let mut best_score = 0.0f32;
    for lag in 30..=100 {
        if lag >= onset.len() {
            break;
        }
        let mut score = 0.0f32;
        let mut count = 0usize;
        for i in 0..onset.len() - lag {
            score += onset[i] * onset[i + lag];
            count += 1;
        }
        if count == 0 {
            continue;
        }
        let normalized = score / count as f32;
        if normalized > best_score {
            best_score = normalized;
            best_lag = lag;
        }
    }
    if best_lag == 0 || best_score <= 0.0 {
        return None;
    }
    let confidence = best_score / (onset_energy / onset.len() as f32).max(1e-9);
    if confidence < 0.05 {
        return None;
    }
    let bpm = 6000.0 / best_lag as f32;
    if (40.0..=220.0).contains(&bpm) {
        Some((bpm * 10.0).round() / 10.0)
    } else {
        None
    }
}

/// Analyzes mono PCM samples and returns BPM, Camelot key and normalized energy (`0..1`).
pub fn analyze_samples(samples: &[f32], sample_rate: u32) -> TrackFeatures {
    let energy = if samples.is_empty() {
        0.0
    } else {
        let rms = (samples.iter().map(|s| s * s).sum::<f32>() / samples.len() as f32).sqrt();
        (rms * 2.0).clamp(0.0, 1.0)
    };
    TrackFeatures {
        bpm: estimate_bpm(samples, sample_rate),
        camelot: estimate_camelot(samples, sample_rate),
        energy: Some((energy * 1000.0).round() / 1000.0),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use core_models::{AudioCodec, CacheStatus};

    fn track(id: &str, title: &str, artist: &str) -> CanonicalTrack {
        let mut t = CanonicalTrack::new(title, vec![artist.into()]);
        t.id = id.into();
        t.duration_ms = 200_000;
        t
    }

    fn event(
        track_id: &str,
        started: i64,
        played: u64,
        completed: bool,
        skipped: bool,
    ) -> PlaybackHistoryEvent {
        PlaybackHistoryEvent {
            track_id: track_id.into(),
            started_at_ms: started,
            ms_played: played,
            completed,
            skipped_early: skipped,
            context: "library".into(),
        }
    }

    #[test]
    fn taste_weights_follow_spec_constants() {
        let mut profile = TasteProfile::default();
        let like = add_taste_weight(&mut profile, "track:t1", WEIGHT_LIKE, 1);
        assert_eq!(like, 5.0);
        let d = apply_playback_event(
            &mut profile,
            &event("t1", 100, 180_000, true, false),
            200_000,
            Some("Artist"),
        );
        assert_eq!(d, 2.0);
        assert_eq!(profile.weights["track:t1"], 7.0);
        assert_eq!(profile.weights["artist:artist"], 1.0);
        let skip = apply_playback_event(
            &mut profile,
            &event("t2", 200, 5_000, false, true),
            200_000,
            None,
        );
        assert_eq!(skip, -3.0);
        let ban = add_taste_weight(&mut profile, "artist:bad", WEIGHT_DISLIKE, 300);
        assert_eq!(ban, -100.0);
    }

    #[test]
    fn wave_filters_recent_bans_and_respects_mood_and_discovery() {
        let mut a = track("a", "Happy Pop Dance", "Artist A");
        a.is_explicit = true;
        let b = track("b", "Chill Acoustic Piano", "Artist B");
        let c = track("c", "Recent Hit", "Artist C");
        let mut d = track("d", "Banned Song", "Bad Artist");
        d.album = Some("X".into());
        let mut profile = TasteProfile::default();
        profile.weights.insert("track:a".into(), 8.0);
        let history = vec![event("c", 1_000_000, 180_000, true, false)];
        let now = 2_000_000;
        let config = WaveConfig {
            mood: WaveMood::Any,
            discovery_ratio: 0.2,
            vocal_mode: VocalMode::Any,
            exclude_artists: vec![],
            history_window_hours: 72,
        };
        let plan = generate_wave(
            &config,
            &[a.clone(), b.clone(), c, d],
            &profile,
            &history,
            &["artist:bad artist".into(), "track:bad".into()],
            now,
        );
        assert!(plan.tracks.iter().all(|t| t.id != "c"));
        assert!(plan.tracks.iter().all(|t| t.id != "d"));
        assert_eq!(plan.tracks.first().map(|t| t.id.as_str()), Some("a"));
        assert_eq!(plan.tracks.len(), 2);
        let calm = WaveConfig {
            mood: WaveMood::Calm,
            ..config
        };
        let plan_calm = generate_wave(&calm, &[a, b], &profile, &history, &[], now);
        assert_eq!(plan_calm.tracks[0].id, "b");
    }

    #[test]
    fn wave_caps_tracks_per_artist_when_pool_is_diverse() {
        let config = WaveConfig {
            mood: WaveMood::Any,
            discovery_ratio: 0.3,
            vocal_mode: VocalMode::Any,
            exclude_artists: vec![],
            history_window_hours: 72,
        };
        let profile = TasteProfile::default();
        let diverse = vec![
            track("k1", "Группа крови", "Кино"),
            track("k2", "Кукушка", "Кино"),
            track("k3", "Апрель", "Кино"),
            track("m1", "Шантаж", "Макс Корж"),
            track("d1", "One More Time", "Daft Punk"),
            track("w1", "Blinding Lights", "The Weeknd"),
            track("a1", "Hello", "Adele"),
        ];
        let plan = generate_wave(&config, &diverse, &profile, &[], &[], 2_000_000);
        let kino = plan
            .tracks
            .iter()
            .filter(|t| t.artists.first().map(String::as_str) == Some("Кино"))
            .count();
        assert_eq!(kino, 2);
        // The other four artists keep their tracks: 2 + 4 = 6 of 7 candidates.
        assert_eq!(plan.tracks.len(), 6);
        assert_eq!(plan.scores.len(), 6);

        // Pools with fewer than four distinct artists are not capped.
        let narrow = vec![
            track("k1", "Группа крови", "Кино"),
            track("k2", "Кукушка", "Кино"),
            track("k3", "Апрель", "Кино"),
            track("m1", "Шантаж", "Макс Корж"),
        ];
        let plan_narrow = generate_wave(&config, &narrow, &profile, &[], &[], 2_000_000);
        assert_eq!(plan_narrow.tracks.len(), 4);
    }

    #[test]
    fn wrapped_stats_aggregates_top_tracks_artists_and_heatmap() {
        let mut a = track("a", "Song A", "Artist A");
        a.album = Some("Album One".into());
        let mut b = track("b", "Song B", "Artist B");
        b.album = Some("Album Two".into());
        let events = vec![
            event("a", 3_600_000, 200_000, true, false),
            event("a", 3_700_000, 190_000, true, false),
            event("b", 86_400_000 + 7_200_000, 100_000, false, true),
        ];
        let stats = wrapped_stats(&events, &[a, b], 0, 2 * 86_400_000);
        assert_eq!(stats.play_count, 3);
        assert_eq!(stats.total_ms, 490_000);
        assert_eq!(stats.top_tracks[0].key, "a");
        assert_eq!(stats.top_tracks[0].play_count, 2);
        assert_eq!(stats.top_artists[0].key, "Artist A");
        assert_eq!(stats.top_albums[0].key, "Album One");
        assert_eq!(stats.top_albums[0].play_count, 2);
        assert_eq!(stats.hourly_heatmap[1], 2);
        assert_eq!(stats.daily_counts[1], 1);
    }

    #[test]
    fn camelot_mapping_and_harmonic_compatibility() {
        assert_eq!(camelot_from_key("C").as_deref(), Some("8B"));
        assert_eq!(camelot_from_key("Am").as_deref(), Some("8A"));
        assert_eq!(camelot_from_key("F#m").as_deref(), Some("11A"));
        assert_eq!(camelot_from_key("8B").as_deref(), Some("8B"));
        assert!(camelot_from_key("Hm").is_none());
        assert_eq!(harmonic_compatibility("8A", "8A"), 1.0);
        assert_eq!(harmonic_compatibility("8A", "9A"), 0.9);
        assert_eq!(harmonic_compatibility("8A", "8B"), 0.85);
        assert_eq!(harmonic_compatibility("8A", "7A"), 0.9);
        assert_eq!(harmonic_compatibility("8A", "4A"), 0.1);
    }

    #[test]
    fn smart_playlist_filters_by_lossless_bpm_and_forgotten() {
        let mut a = track("a", "Flac Fast", "Artist A");
        a.codec = Some(AudioCodec::Flac);
        a.isrc = Some("USRC1".into());
        a.added_at_ms = 1000;
        a.cache_status = CacheStatus::Downloaded;
        let mut b = track("b", "Mp3 Slow", "Artist B");
        b.added_at_ms = 1000;
        let rules = r#"{"only_lossless": true, "min_bpm": 120, "not_played_within_days": 60}"#;
        let features = vec![TrackFeatures {
            bpm: Some(128.0),
            camelot: Some("8B".into()),
            energy: Some(0.8),
        }];
        let ids = vec!["a".to_string()];
        let now = 100 * 86_400_000i64;
        let history = vec![event("a", now - 90 * 86_400_000, 10_000, false, true)];
        let result = filter_smart_playlist(&[a, b], rules, &features, &ids, &history, now);
        assert_eq!(result.len(), 1);
        assert_eq!(result[0].id, "a");
    }

    #[test]
    fn harmonic_automix_prefers_compatible_next_track() {
        let a = track("a", "A", "X");
        let b = track("b", "B", "X");
        let c = track("c", "C", "X");
        let tracks = vec![a, c, b];
        let ids = vec!["a".to_string(), "c".to_string(), "b".to_string()];
        let features = vec![
            TrackFeatures {
                bpm: Some(120.0),
                camelot: Some("8A".into()),
                energy: None,
            },
            TrackFeatures {
                bpm: Some(175.0),
                camelot: Some("2B".into()),
                energy: None,
            },
            TrackFeatures {
                bpm: Some(122.0),
                camelot: Some("9A".into()),
                energy: None,
            },
        ];
        let ordered = harmonic_automix_order(&tracks, &features, &ids);
        assert_eq!(ordered[0].id, "a");
        assert_eq!(ordered[1].id, "b");
    }

    #[test]
    fn incognito_window_and_time_buckets() {
        assert!(!incognito_should_record(Some(1000), 999));
        assert!(incognito_should_record(Some(1000), 1000));
        assert!(incognito_should_record(None, 5));
        assert_eq!(time_bucket_for_hour(8), "morning");
        assert_eq!(time_bucket_for_hour(14), "day");
        assert_eq!(time_bucket_for_hour(20), "evening");
        assert_eq!(time_bucket_for_hour(2), "night");
    }

    #[test]
    fn analyze_samples_detects_bpm_key_and_energy() {
        let rate = 22_050u32;
        let mut clicks = vec![0.0f32; rate as usize * 4];
        // 120 BPM click track: 30 ms 1 kHz bursts every 0.5 s.
        for beat in 0..8 {
            let start = (beat as f32 * 0.5 * rate as f32) as usize;
            for i in 0..(rate as usize * 30 / 1000) {
                if start + i < clicks.len() {
                    let t = i as f32 / rate as f32;
                    clicks[start + i] = (2.0 * std::f32::consts::PI * 1000.0 * t).sin() * 0.8;
                }
            }
        }
        let bpm = estimate_bpm(&clicks, rate).expect("bpm detected");
        assert!((bpm - 120.0).abs() <= 2.0, "bpm={bpm}");

        // C major chord: C4 + E4 + G4.
        let chord: Vec<f32> = (0..rate as usize * 2)
            .map(|i| {
                let t = i as f32 / rate as f32;
                let two_pi = 2.0 * std::f32::consts::PI;
                (two_pi * 261.63 * t).sin() * 0.25
                    + (two_pi * 329.63 * t).sin() * 0.25
                    + (two_pi * 392.0 * t).sin() * 0.25
            })
            .collect();
        let camelot = estimate_camelot(&chord, rate).expect("key detected");
        assert_eq!(camelot, "8B");
        let features = analyze_samples(&chord, rate);
        assert!(features.energy.unwrap_or(0.0) > 0.1);
        assert_eq!(features.camelot.as_deref(), Some("8B"));
        let silence = analyze_samples(&[0.0; 2048], rate);
        assert_eq!(silence.bpm, None);
        assert_eq!(silence.camelot, None);
        assert_eq!(silence.energy, Some(0.0));
    }
}
