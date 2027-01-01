//! Public Spotify account models. All types are serializable for FFI / profile import.

use std::fmt;

use serde::{Deserialize, Serialize};

/// Spotify web-player user profile (`profileAttributes` GQL or REST `/me`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpotifyProfile {
    pub id: String,
    #[serde(default)]
    pub display_name: Option<String>,
    #[serde(default)]
    pub email: Option<String>,
    #[serde(default)]
    pub image_url: Option<String>,
}

/// Playlist entry from the user's library (`libraryV3` GQL or REST `/me/playlists`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpotifyPlaylistInfo {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub track_count: u32,
    #[serde(default)]
    pub owner: Option<String>,
    #[serde(default)]
    pub cover_url: Option<String>,
}

/// One synced/unsynced lyric line from Spotify's color-lyrics endpoint.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpotifyLyricLine {
    #[serde(default)]
    pub start_ms: u64,
    pub words: String,
}

/// Spotify color-lyrics result (`LINE_SYNCED` or unsynced).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpotifyLyrics {
    /// True when `syncType` is `LINE_SYNCED`.
    pub synced: bool,
    /// Raw Spotify `syncType` value (for example `LINE_SYNCED`), when present.
    #[serde(default)]
    pub sync_type: Option<String>,
    pub lines: Vec<SpotifyLyricLine>,
    #[serde(default)]
    pub language: Option<String>,
}

/// Internal web-player token details. Secrets are redacted from `Debug`.
#[derive(Clone, PartialEq, Eq)]
pub struct SpotifySession {
    pub(crate) access_token: String,
    pub(crate) expires_at_ms: i64,
    pub(crate) is_anonymous: bool,
    pub(crate) client_id: String,
}

impl SpotifySession {
    /// Bearer access token. Never log or persist in plaintext (use `flutter_secure_storage`).
    pub fn access_token(&self) -> &str {
        &self.access_token
    }

    /// Expiry timestamp in epoch milliseconds reported by Spotify (0 when absent).
    pub fn expires_at_ms(&self) -> i64 {
        self.expires_at_ms
    }

    /// Always `false` for a successful login (`isAnonymous` responses are rejected).
    pub fn is_anonymous(&self) -> bool {
        self.is_anonymous
    }

    /// Spotify web client id reported by the token endpoint.
    pub fn client_id(&self) -> &str {
        &self.client_id
    }
}

impl fmt::Debug for SpotifySession {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("SpotifySession")
            .field("access_token", &"<redacted>")
            .field("expires_at_ms", &self.expires_at_ms)
            .field("is_anonymous", &self.is_anonymous)
            .field("client_id", &self.client_id)
            .finish()
    }
}
