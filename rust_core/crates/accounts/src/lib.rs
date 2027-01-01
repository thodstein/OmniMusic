//! Optional user accounts: Spotify (web-player token via sp_dc + TOTP, recommendations,
//! saved tracks, playlists, Canvas, color-lyrics) and YouTube (SAPISID cookie, InnerTube
//! profile/liked/playlists/history). Ported from `reference/Spotui` and
//! `reference/Free-Music-Player`; provenance is recorded in `THIRD_PARTY_NOTICES.md`.
//!
//! Both clients never persist credentials, never log cookies/tokens and implement `Debug`
//! with redacted secrets. Access tokens and cookies live only in memory for the lifetime of the
//! client (the mobile/desktop clients keep them in `flutter_secure_storage`).

mod http;
pub mod spotify;
mod util;
pub mod youtube;

pub use spotify::{
    base32_decode, clear_spotify_auth_cache, clear_spotify_auth_cache_for, decode_first_canvas_url,
    encode_canvas_request, generate_totp, spotify_login, SpotifyClient, SpotifyEndpoints,
    SpotifyLyricLine, SpotifyLyrics, SpotifyPlaylistInfo, SpotifyProfile, SpotifySession,
};
pub use youtube::{
    sapisid_hash, validate_cookie, youtube_auth_headers, youtube_authorization, YtAccountClient,
    YtEndpoints, YtPlaylistInfo, YtProfile,
};
