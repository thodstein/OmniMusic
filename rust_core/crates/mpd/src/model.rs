//! Shared data model exposed over the MPD protocol.

use serde::{Deserialize, Serialize};

/// Playback state reported by `status` and stored in [`MpdState`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
#[serde(rename_all = "lowercase")]
pub enum PlaybackState {
    /// A song is playing.
    Play,
    /// Playback is paused.
    Pause,
    /// Playback is stopped.
    #[default]
    Stop,
}

impl PlaybackState {
    /// Protocol string used in `status` (`play`, `pause`, `stop`).
    pub fn as_str(self) -> &'static str {
        match self {
            PlaybackState::Play => "play",
            PlaybackState::Pause => "pause",
            PlaybackState::Stop => "stop",
        }
    }
}

impl std::fmt::Display for PlaybackState {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.as_str())
    }
}

/// A single song in the playback queue.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MpdTrack {
    /// Stable song id (MPD `Id` / `songid`).
    pub id: u64,
    /// Track URI / path (MPD `file`).
    pub file: String,
    /// Optional title (MPD `Title`).
    pub title: Option<String>,
    /// Optional artist (MPD `Artist`).
    pub artist: Option<String>,
    /// Optional album (MPD `Album`).
    pub album: Option<String>,
    /// Optional duration in whole seconds (MPD `Time`).
    pub duration_s: Option<u64>,
    /// Optional track number (MPD `Track`).
    pub track: Option<u32>,
}

impl MpdTrack {
    /// Creates a track with only id and file set.
    pub fn new(id: u64, file: impl Into<String>) -> Self {
        Self {
            id,
            file: file.into(),
            title: None,
            artist: None,
            album: None,
            duration_s: None,
            track: None,
        }
    }
}

/// Snapshot of the player and its queue.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MpdState {
    /// Current playback state.
    pub state: PlaybackState,
    /// Output volume in the range 0..=100.
    pub volume: u8,
    /// Repeat flag.
    pub repeat: bool,
    /// Random flag.
    pub random: bool,
    /// Single flag.
    pub single: bool,
    /// Consume flag.
    pub consume: bool,
    /// Index into `queue` of the current song, if any.
    pub current_index: Option<usize>,
    /// Elapsed playback position of the current song in seconds.
    pub elapsed_s: f64,
    /// Playback queue.
    pub queue: Vec<MpdTrack>,
}

impl Default for MpdState {
    fn default() -> Self {
        Self {
            state: PlaybackState::Stop,
            volume: 50,
            repeat: false,
            random: false,
            single: false,
            consume: false,
            current_index: None,
            elapsed_s: 0.0,
            queue: Vec::new(),
        }
    }
}

impl MpdState {
    /// Returns the current song index and track when `current_index` points into the queue.
    pub fn current_track(&self) -> Option<(usize, &MpdTrack)> {
        let index = self.current_index?;
        self.queue.get(index).map(|track| (index, track))
    }

    /// Serializes the state snapshot to a JSON string (for IPC / debugging helpers).
    pub fn to_json_string(&self) -> Result<String, serde_json::Error> {
        serde_json::to_string(self)
    }

    /// Parses a state snapshot from JSON.
    pub fn from_json_str(json: &str) -> Result<Self, serde_json::Error> {
        serde_json::from_str(json)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_state() -> MpdState {
        MpdState {
            state: PlaybackState::Pause,
            volume: 55,
            repeat: true,
            random: false,
            single: true,
            consume: false,
            current_index: Some(1),
            elapsed_s: 12.5,
            queue: vec![
                MpdTrack {
                    id: 1,
                    file: "local://a.flac".to_string(),
                    title: Some("Alpha".to_string()),
                    artist: Some("Artist".to_string()),
                    album: Some("Album".to_string()),
                    duration_s: Some(180),
                    track: Some(2),
                },
                MpdTrack::new(7, "local://b.mp3"),
            ],
        }
    }

    #[test]
    fn state_round_trips_through_json() {
        let state = sample_state();
        let json = serde_json::to_string(&state).expect("serialize");
        let decoded: MpdState = serde_json::from_str(&json).expect("deserialize");
        assert_eq!(state, decoded);
    }

    #[test]
    fn json_helpers_round_trip_state() {
        let state = sample_state();
        let json = state.to_json_string().expect("to json");
        let parsed = MpdState::from_json_str(&json).expect("from json");
        assert_eq!(state, parsed);
        assert!(MpdState::from_json_str("{not json").is_err());
    }

    #[test]
    fn playback_state_serde_is_lowercase() {
        assert_eq!(
            serde_json::to_string(&PlaybackState::Play).expect("serialize"),
            "\"play\""
        );
        assert_eq!(
            serde_json::to_string(&PlaybackState::Pause).expect("serialize"),
            "\"pause\""
        );
        assert_eq!(
            serde_json::to_string(&PlaybackState::Stop).expect("serialize"),
            "\"stop\""
        );
        let parsed: PlaybackState = serde_json::from_str("\"pause\"").expect("deserialize");
        assert_eq!(parsed, PlaybackState::Pause);
    }

    #[test]
    fn json_fields_match_contract() {
        let value = serde_json::to_value(sample_state()).expect("to value");
        let object = value.as_object().expect("object");
        for key in [
            "state",
            "volume",
            "repeat",
            "random",
            "single",
            "consume",
            "current_index",
            "elapsed_s",
            "queue",
        ] {
            assert!(object.contains_key(key), "missing key {key}");
        }
        let track = value["queue"][0].as_object().expect("track object");
        for key in [
            "id",
            "file",
            "title",
            "artist",
            "album",
            "duration_s",
            "track",
        ] {
            assert!(track.contains_key(key), "missing track key {key}");
        }
    }

    #[test]
    fn current_track_resolves_index_and_ignores_out_of_range() {
        let state = sample_state();
        let (index, track) = state.current_track().expect("current track");
        assert_eq!(index, 1);
        assert_eq!(track.id, 7);

        let mut broken = state;
        broken.current_index = Some(99);
        assert!(broken.current_track().is_none());
    }
}
