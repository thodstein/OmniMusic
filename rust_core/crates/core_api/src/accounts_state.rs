//! Process-memory runtime configuration for optional streaming accounts (Spotify web token
//! pair and YouTube SAPISID cookie). Kept in a private module so the FRB facade does not expose
//! secret-bearing runtime structs to Dart. Credentials live only in memory, are supplied by the
//! client from secure storage and never reach logs, SQLite or error strings.

use accounts::{SpotifyProfile, YtProfile};

#[derive(Clone, Default)]
pub(crate) struct AccountsRuntime {
    pub(crate) spotify_sp_dc: Option<String>,
    pub(crate) spotify_sp_key: Option<String>,
    pub(crate) spotify_profile: Option<SpotifyProfile>,
    pub(crate) spotify_error: Option<String>,
    pub(crate) youtube_cookie: Option<String>,
    pub(crate) yt_profile: Option<YtProfile>,
    pub(crate) yt_error: Option<String>,
}
