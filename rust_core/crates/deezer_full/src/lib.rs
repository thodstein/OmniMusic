//! Deezer full-track streaming: ARL session login, stream planning, Blowfish
//! BF_CBC_STRIPE decryption, loopback decrypt proxy for the player/downloader,
//! Flow radio + tuners, user library reads/writes and listen logging.
//!
//! Ported from OpenDeezer (`internal/deezer/client.go`, `decrypt.go`,
//! `download.go`, `flow.go`, `flow_tuner.go`, `library.go`, `shelves.go`,
//! `models.go`, `graphql.go`, `pipe/pipe.go`) at commit `0e89f86` and ReFreezer
//! (`lib/api/deezer.dart::logListen`) at commit `2bb8009` (AGPL-3.0; copied with
//! explicit user permission into this GPL-3.0-or-later project). The protocol
//! behaviour is reused, while networking goes through `network::NetworkClient`
//! and public types use `core_models` / `plugin_traits`.

pub mod client;
pub mod decrypt;
pub mod library;
pub mod pipe;
pub mod proxy;
pub mod source;

pub use client::{
    deezer_flow_tracks, deezer_flow_tracks_with_tuner, deezer_flow_tuners,
    deezer_flow_tuners_with_endpoints, deezer_login, flow_tracks_with_endpoints,
    flow_tracks_with_tuner_and_endpoints, login_with_endpoints, prepare_stream_with_endpoints,
    prepare_stream_with_endpoints_cap, track_id_of, DeezerAccountInfo, DeezerEndpoints,
    DeezerFlowTuner, DeezerSession, DeezerStreamPlan, ARL_INVALID_MESSAGE,
};
pub use core_models::{
    AudioCodec, AudioStreamResult, CanonicalTrack, QualityProfile, SearchFilter,
};
pub use decrypt::{
    blowfish_key, decrypt_chunk_cbc, decrypt_track, encrypt_chunk_cbc, StripeDecryptor, CHUNK_SIZE,
    STRIPE_IV,
};
pub use library::{
    add_to_playlist_with_endpoints, create_playlist_with_endpoints, deezer_add_to_playlist,
    deezer_create_playlist, deezer_fetch_favorites, deezer_fetch_playlist_tracks,
    deezer_fetch_playlists, deezer_log_listen, deezer_remove_from_playlist, deezer_set_favorite,
    fetch_favorites_with_endpoints, fetch_playlist_tracks_with_endpoints,
    fetch_playlists_with_endpoints, log_listen_with_endpoints, remove_from_playlist_with_endpoints,
    set_favorite_with_endpoints, DeezerPlaylistInfo,
};
pub use network::NetworkClient;
pub use pipe::DeezerGraphQLEndpoints;
pub use plugin_traits::{MusicSource, SourceError};
pub use proxy::{clear_decrypt_routes, register_decrypt_route};
pub use source::DeezerFullSource;
