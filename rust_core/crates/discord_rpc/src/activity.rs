//! Rich Presence activity model, Discord limit sanitization and playback mapping.
//!
//! The Rust-side field names (`large_image`, `start_timestamp_ms`, ...) are mapped onto the exact
//! JSON shape Discord expects for `SET_ACTIVITY` (`assets`, `timestamps`, `type`, ...).

use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Deserializer, Serialize, Serializer};

/// Discord minimum length for `details` and `state` (characters).
pub const MIN_TEXT_CHARS: usize = 2;
/// Discord maximum length for `details`, `state` and asset texts (characters).
pub const MAX_TEXT_CHARS: usize = 128;
/// Discord allows at most two activity buttons.
pub const MAX_BUTTONS: usize = 2;
/// Discord maximum button label length (characters).
pub const MAX_BUTTON_LABEL_CHARS: usize = 32;
/// Discord maximum length for button URLs and external asset URLs (characters).
pub const MAX_URL_CHARS: usize = 512;
/// Highest valid Discord activity type (5 = competing).
pub const MAX_ACTIVITY_TYPE: u8 = 5;
/// Discord activity type for "Playing" (Discord's default when `type` is omitted).
pub const ACTIVITY_TYPE_PLAYING: u8 = 0;
/// Fallback title used when playback metadata has no usable `details` text.
pub const FALLBACK_DETAILS: &str = "Unknown track";

/// A clickable activity button. Only `https://` URLs are ever forwarded to Discord.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DiscordButton {
    pub label: String,
    pub url: String,
}

/// A Discord Rich Presence activity.
///
/// Serializes to the Discord IPC activity object:
/// `{ "details", "state", "type", "assets": {...}, "timestamps": {"start", "end"}, "buttons": [...] }`.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DiscordActivity {
    pub details: String,
    pub state: String,
    pub large_image: Option<String>,
    pub large_text: Option<String>,
    pub small_image: Option<String>,
    pub small_text: Option<String>,
    /// Unix timestamp in milliseconds when the activity started.
    pub start_timestamp_ms: Option<u64>,
    /// Unix timestamp in milliseconds when the activity ends.
    pub end_timestamp_ms: Option<u64>,
    /// At most two buttons with `https://` URLs survive [`DiscordActivity::sanitized`].
    pub buttons: Vec<DiscordButton>,
    /// Discord activity type (`0` = playing, Discord's default when omitted).
    pub activity_type: Option<u8>,
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct AssetsWire {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    large_image: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    large_text: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    small_image: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    small_text: Option<String>,
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct TimestampsWire {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    start: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    end: Option<u64>,
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct ActivityWire {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    details: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    state: Option<String>,
    #[serde(default, rename = "type", skip_serializing_if = "Option::is_none")]
    activity_type: Option<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    assets: Option<AssetsWire>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    timestamps: Option<TimestampsWire>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    buttons: Vec<DiscordButton>,
}

impl From<&DiscordActivity> for ActivityWire {
    fn from(activity: &DiscordActivity) -> Self {
        let has_assets = activity.large_image.is_some()
            || activity.large_text.is_some()
            || activity.small_image.is_some()
            || activity.small_text.is_some();
        let assets = has_assets.then(|| AssetsWire {
            large_image: activity.large_image.clone(),
            large_text: activity.large_text.clone(),
            small_image: activity.small_image.clone(),
            small_text: activity.small_text.clone(),
        });
        let has_timestamps =
            activity.start_timestamp_ms.is_some() || activity.end_timestamp_ms.is_some();
        let timestamps = has_timestamps.then_some(TimestampsWire {
            start: activity.start_timestamp_ms,
            end: activity.end_timestamp_ms,
        });
        ActivityWire {
            details: (!activity.details.is_empty()).then(|| activity.details.clone()),
            state: (!activity.state.is_empty()).then(|| activity.state.clone()),
            activity_type: activity.activity_type,
            assets,
            timestamps,
            buttons: activity.buttons.clone(),
        }
    }
}

impl From<ActivityWire> for DiscordActivity {
    fn from(wire: ActivityWire) -> Self {
        let assets = wire.assets.unwrap_or_default();
        let timestamps = wire.timestamps.unwrap_or_default();
        DiscordActivity {
            details: wire.details.unwrap_or_default(),
            state: wire.state.unwrap_or_default(),
            large_image: assets.large_image,
            large_text: assets.large_text,
            small_image: assets.small_image,
            small_text: assets.small_text,
            start_timestamp_ms: timestamps.start,
            end_timestamp_ms: timestamps.end,
            buttons: wire.buttons,
            activity_type: wire.activity_type,
        }
    }
}

impl Serialize for DiscordActivity {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        ActivityWire::from(self).serialize(serializer)
    }
}

impl<'de> Deserialize<'de> for DiscordActivity {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        ActivityWire::deserialize(deserializer).map(DiscordActivity::from)
    }
}

impl DiscordActivity {
    /// Builds a bare activity (prefer [`activity_from_playback`] for player integration).
    pub fn new(details: impl Into<String>, state: impl Into<String>) -> Self {
        Self {
            details: details.into(),
            state: state.into(),
            ..Self::default()
        }
    }

    /// Returns a copy that satisfies Discord's limits, or `None` when it cannot be made valid
    /// (`details` shorter than two characters after cleaning).
    ///
    /// Rules applied:
    /// * `details`/`state` are trimmed, stripped of control characters and cut to 128 characters;
    ///   `details` is mandatory (2..=128), `state` is dropped when it ends up below 2 characters.
    /// * Asset images and button URLs must be credential-free `https://` URLs; anything else
    ///   (local paths, `http://`, `javascript:`, ...) is dropped so no secrets leave the app.
    /// * Asset texts and button labels are cleaned and truncated to Discord's limits, buttons are
    ///   capped at two, and invalid buttons are skipped instead of failing the whole activity.
    /// * Timestamps must form a positive window (`end` is dropped unless `start < end`).
    pub fn sanitized(&self) -> Option<DiscordActivity> {
        let details = text_field(&self.details, MIN_TEXT_CHARS, MAX_TEXT_CHARS);
        if details.is_empty() {
            return None;
        }
        let state = text_field(&self.state, MIN_TEXT_CHARS, MAX_TEXT_CHARS);
        let large_image = self.large_image.as_deref().and_then(optional_https_url);
        let large_text = self
            .large_text
            .as_deref()
            .and_then(|text| optional_text(text, MAX_TEXT_CHARS));
        let small_image = self.small_image.as_deref().and_then(optional_https_url);
        let small_text = self
            .small_text
            .as_deref()
            .and_then(|text| optional_text(text, MAX_TEXT_CHARS));

        let start_timestamp_ms = self.start_timestamp_ms.filter(|value| *value > 0);
        let mut end_timestamp_ms = self.end_timestamp_ms.filter(|value| *value > 0);
        if start_timestamp_ms.is_none() {
            end_timestamp_ms = None;
        }
        if let (Some(start), Some(end)) = (start_timestamp_ms, end_timestamp_ms) {
            if end <= start {
                end_timestamp_ms = None;
            }
        }

        let buttons = sanitize_buttons(&self.buttons);
        let activity_type = self
            .activity_type
            .filter(|value| *value <= MAX_ACTIVITY_TYPE);

        Some(DiscordActivity {
            details,
            state,
            large_image,
            large_text,
            small_image,
            small_text,
            start_timestamp_ms,
            end_timestamp_ms,
            buttons,
            activity_type,
        })
    }

    /// `true` when the activity already satisfies every Discord limit unchanged.
    pub fn is_valid(&self) -> bool {
        self.sanitized().as_ref() == Some(self)
    }
}

/// Truncates `value` to at most `max_chars` Unicode scalar values without splitting a character.
pub fn truncate_chars(value: &str, max_chars: usize) -> String {
    if value.chars().count() <= max_chars {
        value.to_string()
    } else {
        value.chars().take(max_chars).collect()
    }
}

/// `true` for absolute `https://` URLs without whitespace, control characters or user info.
pub fn is_https_url(candidate: &str) -> bool {
    let url = candidate.trim();
    if url.is_empty() || url.chars().count() > MAX_URL_CHARS {
        return false;
    }
    if url.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return false;
    }
    let Some(rest) = url.strip_prefix("https://") else {
        return false;
    };
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    if authority.is_empty() || authority.contains('@') {
        return false;
    }
    let host = authority.split(':').next().unwrap_or("");
    !host.is_empty()
}

fn clean_text(raw: &str, max_chars: usize) -> String {
    let without_controls: String = raw.chars().filter(|c| !c.is_control()).collect();
    let truncated = truncate_chars(&without_controls, max_chars);
    truncated.trim().to_string()
}

fn text_field(raw: &str, min_chars: usize, max_chars: usize) -> String {
    let cleaned = clean_text(raw, max_chars);
    if cleaned.chars().count() < min_chars {
        String::new()
    } else {
        cleaned
    }
}

fn optional_text(raw: &str, max_chars: usize) -> Option<String> {
    let cleaned = clean_text(raw, max_chars);
    (!cleaned.is_empty()).then_some(cleaned)
}

fn optional_https_url(raw: &str) -> Option<String> {
    let url = raw.trim();
    is_https_url(url).then(|| url.to_string())
}

fn sanitize_buttons(buttons: &[DiscordButton]) -> Vec<DiscordButton> {
    buttons
        .iter()
        .filter_map(|button| {
            let label = text_field(&button.label, 1, MAX_BUTTON_LABEL_CHARS);
            if label.is_empty() {
                return None;
            }
            let url = optional_https_url(&button.url)?;
            Some(DiscordButton { label, url })
        })
        .take(MAX_BUTTONS)
        .collect()
}

fn unix_time_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|elapsed| u64::try_from(elapsed.as_millis()).unwrap_or(u64::MAX))
        .unwrap_or(0)
}

/// Builds a Rich Presence activity from player state.
///
/// * `details` is the (cleaned, 128-char max) track title, falling back to [`FALLBACK_DETAILS`].
/// * `state` is `"artist — album"` trimmed down to the parts that exist (dropped when below
///   Discord's two-character minimum).
/// * Timestamps: `start = now - position_ms` and `end = start + duration_ms` so Discord shows both
///   elapsed and remaining time; unknown durations (`duration_ms == 0`) only report elapsed time,
///   and paused playback reports no timestamps because Discord cannot freeze a countdown.
/// * `art_url` is forwarded only when it is a clean `https://` URL; it becomes `large_image` and
///   feeds `large_text` (album, or the title when the album is unknown).
pub fn activity_from_playback(
    title: &str,
    artist: &str,
    album: &str,
    position_ms: u64,
    duration_ms: u64,
    art_url: Option<&str>,
    paused: bool,
) -> DiscordActivity {
    let now_ms = unix_time_ms();

    let cleaned_title = text_field(title, MIN_TEXT_CHARS, MAX_TEXT_CHARS);
    let details = if cleaned_title.is_empty() {
        FALLBACK_DETAILS.to_string()
    } else {
        cleaned_title
    };

    let cleaned_artist = clean_text(artist, MAX_TEXT_CHARS);
    let cleaned_album = clean_text(album, MAX_TEXT_CHARS);
    let state = match (cleaned_artist.is_empty(), cleaned_album.is_empty()) {
        (false, false) => format!("{cleaned_artist} — {cleaned_album}"),
        (false, true) => cleaned_artist.clone(),
        (true, false) => cleaned_album.clone(),
        (true, true) => String::new(),
    };

    let (start_timestamp_ms, end_timestamp_ms) = if paused {
        (None, None)
    } else {
        let start = now_ms.saturating_sub(position_ms);
        let end = (duration_ms > position_ms).then_some(start.saturating_add(duration_ms));
        (Some(start), end)
    };

    let large_image = art_url.and_then(optional_https_url);
    let large_text = large_image.as_ref().and_then(|_| {
        let caption = if cleaned_album.is_empty() {
            details.as_str()
        } else {
            cleaned_album.as_str()
        };
        optional_text(caption, MAX_TEXT_CHARS)
    });

    let raw = DiscordActivity {
        details,
        state,
        large_image,
        large_text,
        small_image: None,
        small_text: None,
        start_timestamp_ms,
        end_timestamp_ms,
        buttons: Vec::new(),
        activity_type: Some(ACTIVITY_TYPE_PLAYING),
    };

    match raw.sanitized() {
        Some(activity) => activity,
        None => DiscordActivity {
            details: FALLBACK_DETAILS.to_string(),
            activity_type: Some(ACTIVITY_TYPE_PLAYING),
            ..DiscordActivity::default()
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn sample_activity() -> DiscordActivity {
        DiscordActivity {
            details: "Midnight City".to_string(),
            state: "M83 — Hurry Up, We're Dreaming".to_string(),
            large_image: Some("https://cdn.example.com/art.png".to_string()),
            large_text: Some("Hurry Up, We're Dreaming".to_string()),
            small_image: None,
            small_text: None,
            start_timestamp_ms: Some(1_700_000_000_000),
            end_timestamp_ms: Some(1_700_000_244_000),
            buttons: vec![DiscordButton {
                label: "Open in OmniMusic".to_string(),
                url: "https://example.com/track/1".to_string(),
            }],
            activity_type: Some(ACTIVITY_TYPE_PLAYING),
        }
    }

    #[test]
    fn serde_uses_discord_activity_shape() {
        let activity = sample_activity();
        let value = serde_json::to_value(&activity).expect("serialize activity");
        assert_eq!(
            value,
            json!({
                "details": "Midnight City",
                "state": "M83 — Hurry Up, We're Dreaming",
                "type": 0,
                "assets": {
                    "large_image": "https://cdn.example.com/art.png",
                    "large_text": "Hurry Up, We're Dreaming"
                },
                "timestamps": { "start": 1_700_000_000_000u64, "end": 1_700_000_244_000u64 },
                "buttons": [{ "label": "Open in OmniMusic", "url": "https://example.com/track/1" }]
            })
        );
        let decoded: DiscordActivity = serde_json::from_value(value).expect("deserialize activity");
        assert_eq!(decoded, activity);
        assert!(decoded.is_valid());
    }

    #[test]
    fn serde_roundtrip_without_optional_sections() {
        let activity = DiscordActivity::new("Title", "");
        let value = serde_json::to_value(&activity).expect("serialize activity");
        assert_eq!(value, json!({ "details": "Title" }));
        let decoded: DiscordActivity = serde_json::from_value(value).expect("deserialize activity");
        assert_eq!(decoded, activity);
        assert_eq!(decoded.activity_type, None);
    }

    #[test]
    fn truncates_details_and_state_to_128_chars() {
        let long_latin = "a".repeat(300);
        let long_cyrillic = "ж".repeat(200);
        let activity = DiscordActivity {
            details: long_latin.clone(),
            state: long_cyrillic.clone(),
            ..DiscordActivity::default()
        };
        let sanitized = activity.sanitized().expect("activity stays valid");
        assert_eq!(sanitized.details.chars().count(), MAX_TEXT_CHARS);
        assert_eq!(sanitized.details, "a".repeat(MAX_TEXT_CHARS));
        assert_eq!(sanitized.state.chars().count(), MAX_TEXT_CHARS);
        assert_eq!(sanitized.state, "ж".repeat(MAX_TEXT_CHARS));
        assert!(sanitized.is_valid());
    }

    #[test]
    fn rejects_details_below_minimum_and_drops_short_state() {
        let too_short = DiscordActivity {
            details: " A ".to_string(),
            state: "ok".to_string(),
            ..DiscordActivity::default()
        };
        assert!(too_short.sanitized().is_none());
        assert!(!too_short.is_valid());

        let only_state_short = DiscordActivity {
            details: "Valid title".to_string(),
            state: "x".to_string(),
            ..DiscordActivity::default()
        };
        let sanitized = only_state_short.sanitized().expect("details are valid");
        assert!(sanitized.state.is_empty());
        assert!(sanitized.is_valid());
    }

    #[test]
    fn strips_control_characters_and_trims() {
        let activity = DiscordActivity {
            details: "  Line\nBreak\tTitle  ".to_string(),
            state: "Artist — Album".to_string(),
            ..DiscordActivity::default()
        };
        let sanitized = activity.sanitized().expect("valid after cleaning");
        assert_eq!(sanitized.details, "LineBreakTitle");
        assert_eq!(sanitized.state, "Artist — Album");
        assert!(sanitized.is_valid());
    }

    #[test]
    fn sanitizes_buttons_https_only_max_two() {
        let activity = DiscordActivity {
            details: "Title".to_string(),
            state: String::new(),
            buttons: vec![
                DiscordButton {
                    label: "Plain http".to_string(),
                    url: "http://example.com/a".to_string(),
                },
                DiscordButton {
                    label: "Script".to_string(),
                    url: "javascript:alert(1)".to_string(),
                },
                DiscordButton {
                    label: "Local".to_string(),
                    url: "file:///C:/secret.txt".to_string(),
                },
                DiscordButton {
                    label: "Credentials".to_string(),
                    url: "https://user:pass@example.com/private".to_string(),
                },
                DiscordButton {
                    label: " First ".to_string(),
                    url: "https://example.com/first".to_string(),
                },
                DiscordButton {
                    label: "L".repeat(80),
                    url: "https://example.com/second".to_string(),
                },
                DiscordButton {
                    label: "Third".to_string(),
                    url: "https://example.com/third".to_string(),
                },
            ],
            ..DiscordActivity::default()
        };
        let sanitized = activity.sanitized().expect("activity stays valid");
        assert_eq!(sanitized.buttons.len(), MAX_BUTTONS);
        assert_eq!(sanitized.buttons[0].label, "First");
        assert_eq!(sanitized.buttons[0].url, "https://example.com/first");
        assert_eq!(
            sanitized.buttons[1].label.chars().count(),
            MAX_BUTTON_LABEL_CHARS
        );
        assert_eq!(sanitized.buttons[1].url, "https://example.com/second");
        assert!(sanitized.is_valid());
    }

    #[test]
    fn sanitizes_asset_urls_and_texts() {
        let activity = DiscordActivity {
            details: "Title".to_string(),
            large_image: Some("C:\\Users\\me\\art.png".to_string()),
            large_text: Some("t".repeat(200)),
            small_image: Some("https://cdn.example.com/small.png".to_string()),
            small_text: Some("Album".to_string()),
            ..DiscordActivity::default()
        };
        let sanitized = activity.sanitized().expect("activity stays valid");
        assert_eq!(sanitized.large_image, None);
        assert_eq!(
            sanitized
                .large_text
                .as_deref()
                .map(|text| text.chars().count()),
            Some(MAX_TEXT_CHARS)
        );
        assert_eq!(
            sanitized.small_image.as_deref(),
            Some("https://cdn.example.com/small.png")
        );
        assert_eq!(sanitized.small_text.as_deref(), Some("Album"));
        assert!(sanitized.is_valid());
    }

    #[test]
    fn sanitizes_timestamps_and_activity_type() {
        let end_before_start = DiscordActivity {
            details: "Title".to_string(),
            start_timestamp_ms: Some(2_000),
            end_timestamp_ms: Some(1_000),
            activity_type: Some(9),
            ..DiscordActivity::default()
        };
        let sanitized = end_before_start.sanitized().expect("activity stays valid");
        assert_eq!(sanitized.start_timestamp_ms, Some(2_000));
        assert_eq!(sanitized.end_timestamp_ms, None);
        assert_eq!(sanitized.activity_type, None);
        assert!(sanitized.is_valid());

        let end_without_start = DiscordActivity {
            details: "Title".to_string(),
            start_timestamp_ms: None,
            end_timestamp_ms: Some(5_000),
            ..DiscordActivity::default()
        };
        let sanitized = end_without_start.sanitized().expect("activity stays valid");
        assert_eq!(sanitized.start_timestamp_ms, None);
        assert_eq!(sanitized.end_timestamp_ms, None);

        let zero_start = DiscordActivity {
            details: "Title".to_string(),
            start_timestamp_ms: Some(0),
            end_timestamp_ms: Some(5_000),
            ..DiscordActivity::default()
        };
        let sanitized = zero_start.sanitized().expect("activity stays valid");
        assert_eq!(sanitized.start_timestamp_ms, None);
        assert_eq!(sanitized.end_timestamp_ms, None);
    }

    #[test]
    fn https_url_validation_rules() {
        assert!(is_https_url("https://example.com"));
        assert!(is_https_url("https://example.com/path?query=1#fragment"));
        assert!(is_https_url("https://cdn.example.com:8443/art.png"));
        assert!(!is_https_url("http://example.com"));
        assert!(!is_https_url("https://"));
        assert!(!is_https_url("https:///path"));
        assert!(!is_https_url("https://:443/path"));
        assert!(!is_https_url("https://user:pass@example.com/"));
        assert!(!is_https_url("https://example.com/has space"));
        assert!(!is_https_url("javascript:alert(1)"));
        assert!(!is_https_url(&format!(
            "https://example.com/{}",
            "a".repeat(600)
        )));
    }

    #[test]
    fn activity_from_playback_builds_expected_activity() {
        let before = unix_time_ms();
        let activity = activity_from_playback(
            "  Midnight City  ",
            "M83",
            "Hurry Up, We're Dreaming",
            30_000,
            180_000,
            Some("https://cdn.example.com/art.png"),
            false,
        );
        let after = unix_time_ms();

        assert_eq!(activity.details, "Midnight City");
        assert_eq!(activity.state, "M83 — Hurry Up, We're Dreaming");
        assert_eq!(
            activity.large_image.as_deref(),
            Some("https://cdn.example.com/art.png")
        );
        assert_eq!(
            activity.large_text.as_deref(),
            Some("Hurry Up, We're Dreaming")
        );
        assert_eq!(activity.activity_type, Some(ACTIVITY_TYPE_PLAYING));
        assert!(activity.buttons.is_empty());

        let start = activity.start_timestamp_ms.expect("start timestamp");
        let end = activity.end_timestamp_ms.expect("end timestamp");
        assert!(start >= before.saturating_sub(30_000));
        assert!(start <= after.saturating_sub(30_000));
        assert_eq!(end - start, 180_000);
        assert!(activity.is_valid());
    }

    #[test]
    fn activity_from_playback_handles_unknown_parts_and_unsafe_art() {
        let activity = activity_from_playback(
            "Single Title",
            "",
            "",
            5_000,
            0,
            Some("http://insecure.example.com/art.png"),
            false,
        );
        assert_eq!(activity.details, "Single Title");
        assert!(activity.state.is_empty());
        assert_eq!(activity.large_image, None);
        assert_eq!(activity.large_text, None);
        let start = activity.start_timestamp_ms.expect("elapsed start");
        assert!(start > 0);
        assert_eq!(activity.end_timestamp_ms, None);
        assert!(activity.is_valid());

        let artist_only = activity_from_playback("Title", "Artist", "", 0, 120_000, None, false);
        assert_eq!(artist_only.state, "Artist");
        let album_only = activity_from_playback("Title", "", "Album", 0, 120_000, None, false);
        assert_eq!(album_only.state, "Album");
    }

    #[test]
    fn activity_from_playback_paused_has_no_timestamps() {
        let activity =
            activity_from_playback("Title", "Artist", "Album", 42_000, 200_000, None, true);
        assert_eq!(activity.start_timestamp_ms, None);
        assert_eq!(activity.end_timestamp_ms, None);
        assert_eq!(activity.details, "Title");
        assert!(activity.is_valid());
    }

    #[test]
    fn activity_from_playback_fallbacks_for_degenerate_titles() {
        let empty = activity_from_playback("   ", "Artist", "Album", 0, 0, None, false);
        assert_eq!(empty.details, FALLBACK_DETAILS);
        assert!(empty.is_valid());

        let long = activity_from_playback(&"t".repeat(400), "Artist", "Album", 0, 0, None, false);
        assert_eq!(long.details.chars().count(), MAX_TEXT_CHARS);
        assert!(long.is_valid());

        let single_char_artist = activity_from_playback("Title", "A", "", 0, 0, None, false);
        assert!(single_char_artist.state.is_empty());
        assert!(single_char_artist.is_valid());

        let single_char_artist_with_album =
            activity_from_playback("Title", "A", "Album", 0, 0, None, false);
        assert_eq!(single_char_artist_with_album.state, "A — Album");
        assert!(single_char_artist_with_album.is_valid());
    }

    #[test]
    fn activity_from_playback_without_album_uses_title_as_large_text() {
        let activity = activity_from_playback(
            "Title",
            "Artist",
            "",
            0,
            60_000,
            Some("https://cdn.example.com/art.png"),
            false,
        );
        assert_eq!(activity.large_text.as_deref(), Some("Title"));
        assert_eq!(activity.state, "Artist");
        assert!(activity.is_valid());
    }
}
