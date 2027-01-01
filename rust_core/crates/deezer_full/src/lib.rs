//! Deezer full-track streaming: ARL session login, stream planning, Blowfish
//! BF_CBC_STRIPE decryption, loopback decrypt proxy for the player/downloader,
//! and Flow radio.
//!
//! Ported from OpenDeezer (`internal/deezer/client.go`, `decrypt.go`,
//! `download.go`, `flow.go`, `models.go`) at commit `0e89f86` (AGPL-3.0; copied
//! with explicit user permission into this GPL-3.0-or-later project). The
//! protocol behaviour is reused, while networking goes through
//! `network::NetworkClient` and public types use `core_models` / `plugin_traits`.

pub mod client;
pub mod decrypt;
pub mod proxy;
pub mod source;

pub use client::{
    deezer_flow_tracks, deezer_login, flow_tracks_with_endpoints, login_with_endpoints,
    prepare_stream_with_endpoints, prepare_stream_with_endpoints_cap, track_id_of,
    DeezerAccountInfo, DeezerEndpoints, DeezerSession, DeezerStreamPlan, ARL_INVALID_MESSAGE,
};
pub use core_models::{
    AudioCodec, AudioStreamResult, CanonicalTrack, QualityProfile, SearchFilter,
};
pub use decrypt::{
    blowfish_key, decrypt_chunk_cbc, decrypt_track, encrypt_chunk_cbc, StripeDecryptor, CHUNK_SIZE,
    STRIPE_IV,
};
pub use network::NetworkClient;
pub use plugin_traits::{MusicSource, SourceError};
pub use proxy::{clear_decrypt_routes, register_decrypt_route};
pub use source::DeezerFullSource;
