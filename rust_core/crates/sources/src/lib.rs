//! Concrete source adapters for OmniMusic.
//!
//! Level 1: local filesystem scanner with `.cue`. Level 2: configurable lossless relays. Level 3:
//! YouTube Music InnerTube. Level 4: YouTube video-to-audio + SponsorBlock fallback. Level 5:
//! SoundCloud and Bandcamp. Level 6: OpenSubsonic bridge.

pub mod bandcamp;
pub mod bridges;
pub mod cue;
pub mod jiosaavn;
pub mod local_fs;
pub mod monochrome;
pub mod playlist_import;
pub mod podcasts;
pub mod preview;
pub mod qobuz;
pub mod relay;
pub mod soundcloud;
pub mod sponsorblock;
pub mod video_fallback;
pub mod ytm;
pub mod ytm_mirrors;

pub use bandcamp::BandcampSource;
pub use bridges::{parse_bridge_availability, OpenSubsonicSource};
pub use jiosaavn::JioSaavnSource;
pub use local_fs::{is_audio_path, scan_directory};
pub use monochrome::{MonochromeConfig, MonochromeSource};
pub use playlist_import::{
    export_csv, export_json, export_m3u, export_playlist, export_radio_m3u, parse_deep_link,
    parse_import_input, DeepLink,
};
pub use podcasts::{export_opml, parse_opml, parse_podcast_feed, PodcastClient};
pub use preview::PreviewSource;
pub use qobuz::{QobuzCredentials, QobuzSource};
pub use relay::{parse_relay_endpoints, LosslessRelaySource, RelayEndpoint};
pub use soundcloud::SoundCloudSource;
pub use sponsorblock::SponsorBlockClient;
pub use video_fallback::YoutubeVideoFallback;
pub use ytm::{
    parse_player_response, parse_search_response, ytm_diagnostics, YtmDiagnostics, YtmSettings,
    YtmSource,
};
pub use ytm_mirrors::{resolve_via_mirrors, MirrorConfig};

/// Parasite-title filter used by fallback searches (subset of resolver's full filter to avoid a
/// dependency cycle between `sources` and `resolver`).
pub fn is_parasite_title(original_title: &str, candidate_title: &str) -> bool {
    let original = original_title.to_ascii_lowercase();
    let candidate = candidate_title.to_ascii_lowercase();
    [
        "cover",
        "tribute",
        "karaoke",
        "instrumental",
        "slowed",
        "reverb",
        "sped up",
        "nightcore",
        "parody",
        "lullaby",
        "lullabies",
        "originally performed",
        "in the style of",
        "made famous",
        "8-bit",
        "chiptune",
        "music box",
        "piano version",
    ]
    .iter()
    .any(|marker| {
        candidate.contains(marker)
            && !original.contains(marker)
            && (*marker != "cover"
                || candidate
                    .split(|c: char| !c.is_alphanumeric())
                    .any(|word| word == *marker))
    })
}
