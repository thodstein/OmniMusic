//! Playlist/album/track importers for external music services.
//!
//! Ported from `reference/metrolist` (commit `5df6158`) playlist importers:
//! `SpotifyUrlPlaylistImporter`, `AppleMusicPlaylistImporter`, `DeezerPlaylistImporter`,
//! `TidalPlaylistImporter`, `AmazonMusicPlaylistImporter` and their desktop fixtures.
//!
//! Only metadata and remote IDs are returned (`source_hints`: `spotify`, `apple`, `deezer`,
//! `tidal`, `amazon`); no stream URLs are ever persisted.

use std::collections::{HashMap, HashSet};
use std::sync::OnceLock;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use core_models::CanonicalTrack;
use network::{NetworkClient, NetworkError};
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

const IMPORT_USER_AGENT: &str = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36";
const MAX_HTML_RESPONSE_BYTES: usize = 4 * 1024 * 1024;
const MAX_JSON_RESPONSE_BYTES: usize = 8 * 1024 * 1024;
const MAX_APPLE_SCRIPT_BYTES: usize = 16 * 1024 * 1024;
const MAX_AMAZON_RESPONSE_BYTES: usize = 32 * 1024 * 1024;
const MAX_IMPORT_TRACKS: usize = 100_000;

const DEFAULT_DEEZER_API: &str = "https://api.deezer.com";
const DEFAULT_DEEZER_WEB: &str = "https://www.deezer.com";
const DEFAULT_DEEZER_PAGE_LINK: &str = "https://deezer.page.link";
const DEFAULT_SPOTIFY_WEB: &str = "https://open.spotify.com";
const DEFAULT_SPOTIFY_TOKEN: &str = "https://clienttoken.spotify.com/v1/clienttoken";
const DEFAULT_SPOTIFY_PATHFINDER: &str = "https://api-partner.spotify.com/pathfinder/v2/query";
const DEFAULT_APPLE_WEB: &str = "https://music.apple.com";
const DEFAULT_APPLE_API: &str = "https://api.music.apple.com";
const DEFAULT_TIDAL_EMBED: &str = "https://embed.tidal.com";

const SPOTIFY_WEB_CLIENT_ID: &str = "d8a5ed958d274c2e8ee717e6a4b0971d";
const SPOTIFY_APP_VERSION: &str = "1.2.96.390.gd46a85db";
const SPOTIFY_PAGE_SIZE: usize = 50;
const SPOTIFY_PLAYLIST_CONTENTS_HASH: &str =
    "e4b2953f160e58e38ac025d79b5a9b3aceee5c4c716598e9830bfceb69faff5f";
const TIDAL_EMBED_TRACK_LIMIT: usize = 50;

const AMAZON_MARKETPLACES: &[(&str, &str)] = &[
    ("music.amazon.com", "US"),
    ("music.amazon.co.uk", "GB"),
    ("music.amazon.de", "DE"),
    ("music.amazon.fr", "FR"),
    ("music.amazon.it", "IT"),
    ("music.amazon.es", "ES"),
    ("music.amazon.co.jp", "JP"),
    ("music.amazon.ca", "CA"),
    ("music.amazon.com.au", "AU"),
    ("music.amazon.com.br", "BR"),
    ("music.amazon.com.mx", "MX"),
    ("music.amazon.ie", "IE"),
    ("music.amazon.in", "IN"),
    ("music.amazon.nl", "NL"),
    ("music.amazon.se", "SE"),
    ("music.amazon.pl", "PL"),
    ("music.amazon.com.tr", "TR"),
    ("music.amazon.ae", "AE"),
    ("music.amazon.sa", "SA"),
    ("music.amazon.sg", "SG"),
    ("music.amazon.co.za", "ZA"),
    ("music.amazon.com.be", "BE"),
    ("music.amazon.com.eg", "EG"),
];

/// External service supported by the playlist importer.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ImportService {
    Spotify,
    AppleMusic,
    Deezer,
    Tidal,
    AmazonMusic,
}

impl ImportService {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Spotify => "spotify",
            Self::AppleMusic => "apple_music",
            Self::Deezer => "deezer",
            Self::Tidal => "tidal",
            Self::AmazonMusic => "amazon_music",
        }
    }

    /// Key used in `CanonicalTrack::source_hints`.
    pub fn hint_key(self) -> &'static str {
        match self {
            Self::Spotify => "spotify",
            Self::AppleMusic => "apple",
            Self::Deezer => "deezer",
            Self::Tidal => "tidal",
            Self::AmazonMusic => "amazon",
        }
    }
}

/// Detected link to a service collection/track.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ServiceLink {
    pub service: ImportService,
    pub kind: String,
    pub id: String,
    pub storefront: Option<String>,
}

/// Result of importing one service playlist/album/track.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ImportedServicePlaylist {
    pub service: ImportService,
    pub kind: String,
    pub id: String,
    pub name: String,
    pub owner: Option<String>,
    pub description: Option<String>,
    pub cover_url: Option<String>,
    pub tracks: Vec<CanonicalTrack>,
}

#[derive(Debug, Clone)]
struct ServiceEndpoints {
    deezer_api: String,
    deezer_web: String,
    deezer_page_link: String,
    spotify_web: String,
    spotify_token_url: String,
    spotify_pathfinder_url: String,
    apple_web: String,
    apple_api: String,
    tidal_embed: String,
    amazon_web_override: Option<String>,
}

impl Default for ServiceEndpoints {
    fn default() -> Self {
        Self {
            deezer_api: DEFAULT_DEEZER_API.into(),
            deezer_web: DEFAULT_DEEZER_WEB.into(),
            deezer_page_link: DEFAULT_DEEZER_PAGE_LINK.into(),
            spotify_web: DEFAULT_SPOTIFY_WEB.into(),
            spotify_token_url: DEFAULT_SPOTIFY_TOKEN.into(),
            spotify_pathfinder_url: DEFAULT_SPOTIFY_PATHFINDER.into(),
            apple_web: DEFAULT_APPLE_WEB.into(),
            apple_api: DEFAULT_APPLE_API.into(),
            tidal_embed: DEFAULT_TIDAL_EMBED.into(),
            amazon_web_override: None,
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Link detection
// ---------------------------------------------------------------------------------------------

/// Detects a supported service link or identifier without performing network I/O.
///
/// `deezer.page.link` short links cannot be expanded synchronously; they are returned with
/// `kind = "redirect"` and `id` set to the original URL (`import_service_playlist` expands them).
pub fn detect_service_link(input: &str) -> Option<ServiceLink> {
    let trimmed = input.trim();
    if trimmed.is_empty() {
        return None;
    }
    detect_spotify(trimmed)
        .or_else(|| detect_apple_music(trimmed))
        .or_else(|| detect_deezer(trimmed))
        .or_else(|| detect_tidal(trimmed))
        .or_else(|| detect_amazon(trimmed))
}

fn detect_spotify(input: &str) -> Option<ServiceLink> {
    static URL_RE: OnceLock<Regex> = OnceLock::new();
    let url_re = URL_RE.get_or_init(|| {
        Regex::new(
            r"(?i)(?:^|//|\.)spotify\.com/(?:[a-z0-9_-]+/)?(playlist|album|track)/([a-z0-9]+)",
        )
        .expect("valid spotify url regex")
    });
    if let Some(captures) = url_re.captures(input) {
        return Some(ServiceLink {
            service: ImportService::Spotify,
            kind: captures[1].to_ascii_lowercase(),
            id: captures[2].to_string(),
            storefront: None,
        });
    }
    static URI_RE: OnceLock<Regex> = OnceLock::new();
    let uri_re = URI_RE.get_or_init(|| {
        Regex::new(r"(?i)^spotify:(playlist|album|track):([a-z0-9]+)$")
            .expect("valid spotify uri regex")
    });
    if let Some(captures) = uri_re.captures(input.trim()) {
        return Some(ServiceLink {
            service: ImportService::Spotify,
            kind: captures[1].to_ascii_lowercase(),
            id: captures[2].to_string(),
            storefront: None,
        });
    }
    static BARE_RE: OnceLock<Regex> = OnceLock::new();
    let bare_re =
        BARE_RE.get_or_init(|| Regex::new(r"^[A-Za-z0-9]{22}$").expect("valid spotify id regex"));
    if bare_re.is_match(input) {
        return Some(ServiceLink {
            service: ImportService::Spotify,
            kind: "playlist".into(),
            id: input.to_string(),
            storefront: None,
        });
    }
    None
}

fn detect_apple_music(input: &str) -> Option<ServiceLink> {
    static PLAYLIST_RE: OnceLock<Regex> = OnceLock::new();
    let playlist_re = PLAYLIST_RE.get_or_init(|| {
        Regex::new(
            r"(?i)(?:^|//|\.)music\.apple\.com/(?:([a-z]{2})/)?playlist/(?:[^/?#\s]+/)?(pl\.[a-z0-9_-]+)",
        )
        .expect("valid apple playlist regex")
    });
    if let Some(captures) = playlist_re.captures(input) {
        return Some(ServiceLink {
            service: ImportService::AppleMusic,
            kind: "playlist".into(),
            id: captures[2].to_string(),
            storefront: captures
                .get(1)
                .map(|m| m.as_str().to_ascii_lowercase())
                .filter(|code| is_storefront(code)),
        });
    }
    static ALBUM_RE: OnceLock<Regex> = OnceLock::new();
    let album_re = ALBUM_RE.get_or_init(|| {
        Regex::new(r"(?i)(?:^|//|\.)music\.apple\.com/(?:([a-z]{2})/)?album/(?:[^/?#\s]+/)?(\d+)")
            .expect("valid apple album regex")
    });
    if let Some(captures) = album_re.captures(input) {
        let storefront = captures
            .get(1)
            .map(|m| m.as_str().to_ascii_lowercase())
            .filter(|code| is_storefront(code));
        if let Some(track_id) = query_param(input, "i")
            .filter(|value| !value.is_empty() && value.bytes().all(|b| b.is_ascii_digit()))
        {
            return Some(ServiceLink {
                service: ImportService::AppleMusic,
                kind: "track".into(),
                id: track_id,
                storefront,
            });
        }
        return Some(ServiceLink {
            service: ImportService::AppleMusic,
            kind: "album".into(),
            id: captures[2].to_string(),
            storefront,
        });
    }
    static SONG_RE: OnceLock<Regex> = OnceLock::new();
    let song_re = SONG_RE.get_or_init(|| {
        Regex::new(r"(?i)(?:^|//|\.)music\.apple\.com/(?:([a-z]{2})/)?song/(?:[^/?#\s]+/)?(\d+)")
            .expect("valid apple song regex")
    });
    if let Some(captures) = song_re.captures(input) {
        return Some(ServiceLink {
            service: ImportService::AppleMusic,
            kind: "track".into(),
            id: captures[2].to_string(),
            storefront: captures
                .get(1)
                .map(|m| m.as_str().to_ascii_lowercase())
                .filter(|code| is_storefront(code)),
        });
    }
    static BARE_PL_RE: OnceLock<Regex> = OnceLock::new();
    let bare_pl_re = BARE_PL_RE
        .get_or_init(|| Regex::new(r"(?i)^pl\.[a-z0-9_-]+$").expect("valid apple pl regex"));
    if bare_pl_re.is_match(input.trim()) {
        return Some(ServiceLink {
            service: ImportService::AppleMusic,
            kind: "playlist".into(),
            id: input.trim().to_string(),
            storefront: None,
        });
    }
    None
}

fn detect_deezer(input: &str) -> Option<ServiceLink> {
    if let Ok(url) = url::Url::parse(input.trim()) {
        if url.scheme() == "https"
            && url.host_str() == Some("deezer.page.link")
            && url.username().is_empty()
            && url.password().is_none()
        {
            return Some(ServiceLink {
                service: ImportService::Deezer,
                kind: "redirect".into(),
                id: url.to_string(),
                storefront: None,
            });
        }
    }
    static URL_RE: OnceLock<Regex> = OnceLock::new();
    let url_re = URL_RE.get_or_init(|| {
        Regex::new(r"(?i)(?:^|//|\.)deezer\.com(?:/[a-z]{2})?/(playlist|album|track)/(\d+)")
            .expect("valid deezer url regex")
    });
    if let Some(captures) = url_re.captures(input) {
        return Some(ServiceLink {
            service: ImportService::Deezer,
            kind: captures[1].to_ascii_lowercase(),
            id: captures[2].to_string(),
            storefront: None,
        });
    }
    if !input.is_empty() && input.bytes().all(|b| b.is_ascii_digit()) {
        return Some(ServiceLink {
            service: ImportService::Deezer,
            kind: "playlist".into(),
            id: input.to_string(),
            storefront: None,
        });
    }
    None
}

fn detect_tidal(input: &str) -> Option<ServiceLink> {
    static URL_RE: OnceLock<Regex> = OnceLock::new();
    let url_re = URL_RE.get_or_init(|| {
        Regex::new(r"(?i)(?:^|//|\.)tidal\.com(?:/browse)?/(playlist|album|track)/([a-z0-9-]+)")
            .expect("valid tidal url regex")
    });
    let captures = url_re.captures(input)?;
    let kind = captures[1].to_ascii_lowercase();
    let id = captures[2].to_string();
    let valid_id = if kind == "playlist" {
        !id.is_empty() && id.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-')
    } else {
        !id.is_empty() && id.bytes().all(|b| b.is_ascii_digit())
    };
    if !valid_id {
        return None;
    }
    Some(ServiceLink {
        service: ImportService::Tidal,
        kind,
        id,
        storefront: None,
    })
}

#[derive(Debug, Clone)]
struct AmazonParsed {
    kind: String,
    host: String,
    id: String,
    territory: Option<String>,
    curated_playlist: bool,
}

fn detect_amazon(input: &str) -> Option<ServiceLink> {
    let parsed = parse_amazon_link(input)?;
    Some(ServiceLink {
        service: ImportService::AmazonMusic,
        kind: parsed.kind,
        id: parsed.id,
        storefront: None,
    })
}

fn parse_amazon_link(input: &str) -> Option<AmazonParsed> {
    let trimmed = input.trim();
    if trimmed.is_empty() {
        return None;
    }
    static BARE_RE: OnceLock<Regex> = OnceLock::new();
    let bare_re =
        BARE_RE.get_or_init(|| Regex::new(r"(?i)^b0[a-z0-9]{8}$").expect("valid amazon id regex"));
    if bare_re.is_match(trimmed) {
        return Some(AmazonParsed {
            kind: "album".into(),
            host: "music.amazon.com".into(),
            id: trimmed.to_string(),
            territory: None,
            curated_playlist: false,
        });
    }
    let absolute = if trimmed.to_ascii_lowercase().starts_with("music.amazon.") {
        format!("https://{trimmed}")
    } else {
        trimmed.to_string()
    };
    let url = url::Url::parse(&absolute).ok()?;
    if url.scheme() != "https" {
        return None;
    }
    if url.port().is_some_and(|port| port != 443) {
        return None;
    }
    if !url.username().is_empty() || url.password().is_some() {
        return None;
    }
    if url.fragment().is_some_and(|fragment| !fragment.is_empty()) {
        return None;
    }
    let host = url.host_str()?.to_ascii_lowercase();
    if !AMAZON_MARKETPLACES
        .iter()
        .any(|(marketplace, _)| *marketplace == host)
    {
        return None;
    }
    static ROUTE_RE: OnceLock<Regex> = OnceLock::new();
    let route_re = ROUTE_RE.get_or_init(|| {
        Regex::new(r"(?i)^/(user-playlists|userplaylists|playlists|albums|tracks)/([a-z0-9-]+)/?$")
            .expect("valid amazon route regex")
    });
    let captures = route_re.captures(url.path())?;
    let route = captures[1].to_ascii_lowercase();
    let id = captures[2].to_string();
    let kind = match route.as_str() {
        "albums" => "album",
        "tracks" => "track",
        _ => "playlist",
    };
    if kind == "album" && !(id.len() >= 10 && id.bytes().all(|byte| byte.is_ascii_alphanumeric())) {
        return None;
    }
    let territory = url
        .query_pairs()
        .find(|(key, _)| key.eq_ignore_ascii_case("musicTerritory"))
        .map(|(_, value)| value.into_owned())
        .filter(|value| !value.is_empty());
    Some(AmazonParsed {
        kind: kind.into(),
        host,
        id,
        territory,
        curated_playlist: route == "playlists",
    })
}

fn is_storefront(code: &str) -> bool {
    code.len() == 2 && code.bytes().all(|b| b.is_ascii_lowercase())
}

fn query_param(input: &str, key: &str) -> Option<String> {
    let query = input.split_once('?')?.1.split('#').next()?;
    for pair in query.split('&') {
        if let Some((name, value)) = pair.split_once('=') {
            if name.eq_ignore_ascii_case(key) && !value.is_empty() {
                return Some(value.to_string());
            }
        }
    }
    None
}

// ---------------------------------------------------------------------------------------------
// Public entry points
// ---------------------------------------------------------------------------------------------

/// Imports a public playlist, album or track from Spotify, Apple Music, Deezer, Tidal or Amazon
/// Music. `limit` caps the returned track count (`0` means up to the internal hard cap of
/// 100 000 tracks).
pub async fn import_service_playlist(
    network: &NetworkClient,
    input: &str,
    limit: u32,
) -> Result<ImportedServicePlaylist, String> {
    import_service_playlist_with_endpoints(network, input, limit, &ServiceEndpoints::default())
        .await
}

async fn import_service_playlist_with_endpoints(
    network: &NetworkClient,
    input: &str,
    limit: u32,
    endpoints: &ServiceEndpoints,
) -> Result<ImportedServicePlaylist, String> {
    let trimmed = input.trim();
    if trimmed.is_empty() {
        return Err("playlist link is empty".into());
    }
    let mut link = detect_service_link(trimmed)
        .ok_or_else(|| "unrecognized playlist link (supported: Spotify, Apple Music, Deezer, Tidal, Amazon Music)".to_string())?;
    let max_tracks = if limit == 0 {
        MAX_IMPORT_TRACKS
    } else {
        (limit as usize).min(MAX_IMPORT_TRACKS)
    };
    match link.service {
        ImportService::Deezer => {
            if link.kind == "redirect" {
                link = resolve_deezer_redirect(network, &link.id, endpoints).await?;
            }
            import_deezer(network, &link, max_tracks, endpoints).await
        }
        ImportService::Spotify => import_spotify(network, &link, max_tracks, endpoints).await,
        ImportService::AppleMusic => import_apple(network, &link, max_tracks, endpoints).await,
        ImportService::Tidal => import_tidal(network, &link, max_tracks, endpoints).await,
        ImportService::AmazonMusic => {
            import_amazon(network, trimmed, &link, max_tracks, endpoints).await
        }
    }
}

// ---------------------------------------------------------------------------------------------
// HTTP helpers
// ---------------------------------------------------------------------------------------------

#[derive(Debug)]
enum FetchError {
    Status(u16),
    Request(String),
    Json(String),
    TooLarge { limit: usize },
    Encoding,
    Other(String),
}

impl FetchError {
    fn describe(&self) -> String {
        match self {
            Self::Status(code) => format!("HTTP status {code}"),
            Self::Request(message) => format!("request failed: {message}"),
            Self::Json(message) => format!("invalid JSON: {message}"),
            Self::TooLarge { limit } => format!("response exceeds {limit} bytes"),
            Self::Encoding => "response is not valid UTF-8".into(),
            Self::Other(message) => message.clone(),
        }
    }

    fn is_transient(&self) -> bool {
        match self {
            Self::Status(code) => matches!(code, 408 | 429 | 500 | 502 | 503 | 504),
            Self::Request(_) => true,
            _ => false,
        }
    }
}

impl From<NetworkError> for FetchError {
    fn from(error: NetworkError) -> Self {
        match error {
            NetworkError::HttpStatus(code, _) => Self::Status(code),
            NetworkError::Json(message) => Self::Json(message),
            NetworkError::Request(message) => Self::Request(message),
            other => Self::Other(other.to_string()),
        }
    }
}

/// Maximum number of HTTP redirects followed manually for one request.
const MAX_REDIRECT_HOPS: usize = 3;

/// Public hosts (and their subdomains) the importers may contact outside their configured
/// endpoint origins. Used to validate redirect targets; `deezer.page.link` is an exact host.
const ALLOWED_SERVICE_SUFFIXES: &[&str] = &[
    "deezer.com",
    "deezer.page.link",
    "spotify.com",
    "apple.com",
    "tidal.com",
];

fn host_is_service(host: &str) -> bool {
    ALLOWED_SERVICE_SUFFIXES.iter().any(|suffix| {
        host == *suffix
            || host
                .strip_suffix(suffix)
                .is_some_and(|prefix| prefix.ends_with('.'))
    }) || AMAZON_MARKETPLACES
        .iter()
        .any(|(marketplace, _)| *marketplace == host)
}

fn endpoint_origins(endpoints: &ServiceEndpoints) -> Vec<url::Url> {
    let mut bases: Vec<&str> = vec![
        endpoints.deezer_api.as_str(),
        endpoints.deezer_web.as_str(),
        endpoints.deezer_page_link.as_str(),
        endpoints.spotify_web.as_str(),
        endpoints.spotify_token_url.as_str(),
        endpoints.spotify_pathfinder_url.as_str(),
        endpoints.apple_web.as_str(),
        endpoints.apple_api.as_str(),
        endpoints.tidal_embed.as_str(),
    ];
    if let Some(amazon) = endpoints.amazon_web_override.as_deref() {
        bases.push(amazon);
    }
    bases
        .into_iter()
        .filter_map(|base| url::Url::parse(base.trim_end_matches('/')).ok())
        .collect()
}

fn same_origin(target: &url::Url, base: &url::Url) -> bool {
    target.scheme().eq_ignore_ascii_case(base.scheme())
        && target.host_str().map(str::to_ascii_lowercase)
            == base.host_str().map(str::to_ascii_lowercase)
        && target.port_or_known_default() == base.port_or_known_default()
}

/// Validates a URL the importer is about to request — an initial page, a continuation page or a
/// redirect target — *before* any network I/O happens.
///
/// Only the exact origins of the configured endpoint bases (the production
/// Spotify/Apple/Deezer/Tidal/Amazon hosts, or a local mock server in tests) and the public hosts
/// of the supported music services are accepted. Loopback/private/link-local targets (unless they
/// are a configured endpoint origin), embedded credentials, non-http(s) schemes and unknown hosts
/// are rejected, so a malicious `Location` header or continuation URL cannot turn the importer
/// into an SSRF proxy.
fn validate_target_url(
    target: &url::Url,
    endpoints: &ServiceEndpoints,
    context: &str,
) -> Result<(), String> {
    if !target.username().is_empty() || target.password().is_some() {
        return Err(format!("{context} URL must not contain credentials"));
    }
    if !matches!(target.scheme(), "http" | "https") {
        return Err(format!("{context} URL must use http or https"));
    }
    let raw_host = target
        .host_str()
        .map(|host| host.trim_end_matches('.').to_ascii_lowercase())
        .filter(|host| !host.is_empty())
        .ok_or_else(|| format!("{context} URL has no host"))?;
    if endpoint_origins(endpoints)
        .iter()
        .any(|base| same_origin(target, base))
    {
        return Ok(());
    }
    let host = raw_host.trim_start_matches('[').trim_end_matches(']');
    if network::SplitRouter::is_local_host(host) {
        return Err(format!(
            "{context} URL must not target the local host {host}"
        ));
    }
    if !host_is_service(host) {
        return Err(format!(
            "{context} URL host {host} is not an allowed music service"
        ));
    }
    if target.scheme() != "https" {
        return Err(format!("{context} URL to {host} must use https"));
    }
    Ok(())
}

fn is_redirect_status(status: u16) -> bool {
    matches!(status, 301 | 302 | 303 | 307 | 308)
}

fn too_many_redirects() -> FetchError {
    FetchError::Other(format!("too many redirects (limit {MAX_REDIRECT_HOPS})"))
}

/// Resolves the `Location` header of a redirect response against the URL that produced it.
fn redirect_target(
    current: &url::Url,
    response: &reqwest::Response,
) -> Result<url::Url, FetchError> {
    let location = response
        .headers()
        .get(reqwest::header::LOCATION)
        .and_then(|value| value.to_str().ok())
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(ToOwned::to_owned)
        .ok_or_else(|| FetchError::Other("redirect response has no Location header".to_string()))?;
    current
        .join(&location)
        .map_err(|_| FetchError::Other("invalid redirect target URL".to_string()))
}

/// Performs a GET with manual redirect handling. The initial URL and every resolved `Location`
/// are validated by [`validate_target_url`] *before* the next request is issued, so a blocked
/// redirect never reaches its target. Returns the final (2xx) response and the URL that produced
/// it. Only `2xx` responses are returned; other statuses become [`FetchError::Status`].
async fn get_following_validated_redirects(
    network: &NetworkClient,
    url: &str,
    headers: &HashMap<String, String>,
    endpoints: &ServiceEndpoints,
) -> Result<(url::Url, reqwest::Response), FetchError> {
    let mut current =
        url::Url::parse(url).map_err(|_| FetchError::Other("invalid request URL".to_string()))?;
    validate_target_url(&current, endpoints, "request").map_err(FetchError::Other)?;
    for hop in 0..=MAX_REDIRECT_HOPS {
        let response = network
            .get_no_redirect_with_headers(current.as_str(), headers)
            .await
            .map_err(FetchError::from)?;
        let status = response.status().as_u16();
        if !is_redirect_status(status) {
            if !(200..300).contains(&status) {
                return Err(FetchError::Status(status));
            }
            return Ok((current, response));
        }
        if hop == MAX_REDIRECT_HOPS {
            return Err(too_many_redirects());
        }
        let next = redirect_target(&current, &response)?;
        validate_target_url(&next, endpoints, "redirect").map_err(FetchError::Other)?;
        current = next;
    }
    Err(too_many_redirects())
}

async fn get_text_bounded(
    network: &NetworkClient,
    url: &str,
    headers: &HashMap<String, String>,
    max_bytes: usize,
    endpoints: &ServiceEndpoints,
) -> Result<String, FetchError> {
    let (_final_url, response) =
        get_following_validated_redirects(network, url, headers, endpoints).await?;
    if let Some(length) = response.content_length() {
        if length > max_bytes as u64 {
            return Err(FetchError::TooLarge { limit: max_bytes });
        }
    }
    let bytes = response
        .bytes()
        .await
        .map_err(|err| FetchError::Request(err.to_string()))?;
    if bytes.len() > max_bytes {
        return Err(FetchError::TooLarge { limit: max_bytes });
    }
    String::from_utf8(bytes.to_vec()).map_err(|_| FetchError::Encoding)
}

async fn get_text_retry(
    network: &NetworkClient,
    url: &str,
    headers: &HashMap<String, String>,
    max_bytes: usize,
    endpoints: &ServiceEndpoints,
) -> Result<String, FetchError> {
    let mut attempt = 1;
    loop {
        match get_text_bounded(network, url, headers, max_bytes, endpoints).await {
            Ok(text) => return Ok(text),
            Err(error) if error.is_transient() && attempt < 3 => {
                tokio::time::sleep(Duration::from_millis(100 * attempt as u64)).await;
                attempt += 1;
            }
            Err(error) => return Err(error),
        }
    }
}

async fn post_json_retry(
    network: &NetworkClient,
    url: &str,
    body: &Value,
    headers: &HashMap<String, String>,
) -> Result<Value, FetchError> {
    let mut attempt = 1;
    loop {
        match network.post_json_headers(url, body, headers).await {
            Ok(value) => return Ok(value),
            Err(error) => {
                let error = FetchError::from(error);
                if error.is_transient() && attempt < 3 {
                    tokio::time::sleep(Duration::from_millis(100 * attempt as u64)).await;
                    attempt += 1;
                    continue;
                }
                return Err(error);
            }
        }
    }
}

fn resolve_service_url(value: &str, base: &str, service: &str) -> Result<String, String> {
    let base_trimmed = base.trim_end_matches('/');
    let candidate = if value.starts_with('/') {
        format!("{base_trimmed}{value}")
    } else {
        value.to_string()
    };
    let url =
        url::Url::parse(&candidate).map_err(|_| format!("{service}: invalid continuation URL"))?;
    if !url.username().is_empty() || url.password().is_some() {
        return Err(format!(
            "{service}: continuation URL must not contain credentials"
        ));
    }
    let base_url =
        url::Url::parse(base_trimmed).map_err(|_| format!("{service}: invalid API base URL"))?;
    if url.scheme() != base_url.scheme()
        || url.host_str() != base_url.host_str()
        || url.port_or_known_default() != base_url.port_or_known_default()
    {
        return Err(format!("{service}: unexpected continuation host"));
    }
    Ok(url.to_string())
}

fn browser_headers(accept: &str) -> HashMap<String, String> {
    let mut headers = HashMap::new();
    headers.insert("User-Agent".into(), IMPORT_USER_AGENT.into());
    headers.insert("Accept".into(), accept.into());
    headers
}

// ---------------------------------------------------------------------------------------------
// Small data helpers
// ---------------------------------------------------------------------------------------------

fn json_text(value: &Value, key: &str) -> Option<String> {
    value
        .get(key)
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .map(ToOwned::to_owned)
}

fn json_text_from(value: Option<&Value>, key: &str) -> Option<String> {
    value.and_then(|value| json_text(value, key))
}

fn value_as_i64(value: &Value) -> Option<i64> {
    match value {
        Value::Number(number) => number
            .as_i64()
            .or_else(|| number.as_u64().and_then(|n| i64::try_from(n).ok())),
        Value::String(text) => text.trim().parse::<i64>().ok(),
        _ => None,
    }
}

fn value_as_positive_i64(value: &Value) -> Option<i64> {
    value_as_i64(value).filter(|value| *value > 0)
}

fn value_as_nonnegative_usize(value: &Value) -> Option<usize> {
    value_as_i64(value).and_then(|value| usize::try_from(value).ok())
}

fn value_id_string(value: &Value) -> Option<String> {
    match value {
        Value::String(text) => Some(text.trim().to_string()).filter(|text| !text.is_empty()),
        Value::Number(number) => Some(number.to_string()),
        _ => None,
    }
}

fn json_id_string(value: &Value, key: &str) -> Option<String> {
    value.get(key).and_then(value_id_string)
}

fn split_artist_credit(raw: &str) -> Vec<String> {
    raw.split(", ")
        .map(str::trim)
        .filter(|part| !part.is_empty())
        .map(ToOwned::to_owned)
        .collect()
}

fn html_unescape(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut index = 0;
    while index < input.len() {
        let rest = &input[index..];
        if let Some(stripped) = rest.strip_prefix('&') {
            if let Some(semicolon) = stripped.find(';') {
                if semicolon > 0 && semicolon <= 12 {
                    let entity = &stripped[..semicolon];
                    if let Some(decoded) = decode_html_entity(entity) {
                        out.push_str(&decoded);
                        index += 1 + semicolon + 1;
                        continue;
                    }
                }
            }
        }
        let ch = rest.chars().next().expect("non-empty remainder");
        out.push(ch);
        index += ch.len_utf8();
    }
    out
}

fn decode_html_entity(entity: &str) -> Option<String> {
    match entity {
        "amp" => return Some("&".into()),
        "lt" => return Some("<".into()),
        "gt" => return Some(">".into()),
        "quot" => return Some("\"".into()),
        "apos" => return Some("'".into()),
        "nbsp" => return Some(" ".into()),
        _ => {}
    }
    if let Some(hex) = entity
        .strip_prefix("#x")
        .or_else(|| entity.strip_prefix("#X"))
    {
        let code = u32::from_str_radix(hex, 16).ok()?;
        return char::from_u32(code).map(|ch| ch.to_string());
    }
    if let Some(decimal) = entity.strip_prefix('#') {
        let code = decimal.parse::<u32>().ok()?;
        return char::from_u32(code).map(|ch| ch.to_string());
    }
    None
}

fn strip_tags_and_unescape(fragment: &str) -> String {
    let mut out = String::with_capacity(fragment.len());
    let mut in_tag = false;
    for ch in fragment.chars() {
        match ch {
            '<' => in_tag = true,
            '>' => in_tag = false,
            _ if !in_tag => out.push(ch),
            _ => {}
        }
    }
    html_unescape(&out).trim().to_string()
}

// ---------------------------------------------------------------------------------------------
// Deezer
// ---------------------------------------------------------------------------------------------

fn deezer_headers() -> HashMap<String, String> {
    browser_headers("application/json")
}

fn deezer_error_message(value: &Value) -> Option<String> {
    value.get("error").map(|error| {
        error
            .get("message")
            .and_then(Value::as_str)
            .unwrap_or("Deezer API error")
            .to_string()
    })
}

async fn deezer_get_json(
    network: &NetworkClient,
    url: &str,
    endpoints: &ServiceEndpoints,
) -> Result<Value, String> {
    let text = get_text_retry(
        network,
        url,
        &deezer_headers(),
        MAX_JSON_RESPONSE_BYTES,
        endpoints,
    )
    .await
    .map_err(|err| err.describe())?;
    let value: Value = serde_json::from_str(&text).map_err(|err| format!("invalid JSON: {err}"))?;
    if let Some(message) = deezer_error_message(&value) {
        return Err(format!("Deezer API error: {message}"));
    }
    Ok(value)
}

async fn resolve_deezer_redirect(
    network: &NetworkClient,
    url_spec: &str,
    endpoints: &ServiceEndpoints,
) -> Result<ServiceLink, String> {
    let input_url =
        url::Url::parse(url_spec).map_err(|_| "invalid deezer.page.link URL".to_string())?;
    if input_url.scheme() != "https"
        || input_url.host_str() != Some("deezer.page.link")
        || !input_url.username().is_empty()
        || input_url.password().is_some()
    {
        return Err("invalid deezer.page.link URL".into());
    }
    let page_link_base = endpoints.deezer_page_link.trim_end_matches('/');
    let mut target = format!("{page_link_base}{}", input_url.path());
    if let Some(query) = input_url.query() {
        if !query.is_empty() {
            target.push('?');
            target.push_str(query);
        }
    }
    // Redirects are followed manually: each `Location` is validated (same-origin with a
    // configured endpoint or an allowed public service host, never loopback/private) before the
    // next request is issued.
    let (final_url, _response) =
        get_following_validated_redirects(network, &target, &deezer_headers(), endpoints)
            .await
            .map_err(|err| format!("Deezer short link request failed: {}", err.describe()))?;
    let web_base = url::Url::parse(endpoints.deezer_web.trim_end_matches('/'))
        .map_err(|_| "invalid Deezer web base URL".to_string())?;
    let host = final_url.host_str().unwrap_or("").to_ascii_lowercase();
    let default_web = endpoints.deezer_web.trim_end_matches('/') == DEFAULT_DEEZER_WEB;
    let valid = if default_web {
        final_url.scheme() == "https" && (host == "deezer.com" || host.ends_with(".deezer.com"))
    } else {
        final_url.scheme() == web_base.scheme()
            && host == web_base.host_str().unwrap_or("").to_ascii_lowercase()
            && final_url.port_or_known_default() == web_base.port_or_known_default()
    };
    if !valid {
        return Err("Deezer short link redirected outside deezer.com".into());
    }
    static PATH_RE: OnceLock<Regex> = OnceLock::new();
    let path_re = PATH_RE.get_or_init(|| {
        Regex::new(r"(?i)/(playlist|album|track)/(\d+)").expect("valid deezer redirect path regex")
    });
    let captures = path_re.captures(final_url.path()).ok_or_else(|| {
        "Deezer short link did not resolve to a playlist, album or track".to_string()
    })?;
    Ok(ServiceLink {
        service: ImportService::Deezer,
        kind: captures[1].to_ascii_lowercase(),
        id: captures[2].to_string(),
        storefront: None,
    })
}

fn deezer_artist_credits(item: &Value, album_artist: Option<&str>) -> Vec<String> {
    let artist = item
        .get("artist")
        .and_then(|artist| artist.get("name"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|name| !name.is_empty())
        .map(ToOwned::to_owned);
    let mut main = Vec::new();
    let mut guests = Vec::new();
    if let Some(contributors) = item.get("contributors").and_then(Value::as_array) {
        for contributor in contributors {
            let Some(contributor) = contributor.as_object() else {
                continue;
            };
            let Some(name) = contributor
                .get("name")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|name| !name.is_empty())
            else {
                continue;
            };
            let role = contributor
                .get("role")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|role| !role.is_empty())
                .map(str::to_ascii_lowercase);
            match role.as_deref() {
                Some("main") => main.push(name.to_string()),
                Some("featured") | Some("featuring") | Some("artist") | Some("performer")
                | None => guests.push(name.to_string()),
                _ => {}
            }
        }
    }
    let primary = artist
        .clone()
        .or_else(|| main.first().cloned())
        .or_else(|| album_artist.map(str::to_string));
    let mut out: Vec<String> = Vec::new();
    for name in primary.into_iter().chain(main).chain(guests) {
        let trimmed = name.trim();
        if trimmed.is_empty() {
            continue;
        }
        if !out
            .iter()
            .any(|existing| existing.eq_ignore_ascii_case(trimmed))
        {
            out.push(trimmed.to_string());
        }
    }
    out
}

fn deezer_cover(item: &Value) -> Option<String> {
    [
        "cover_xl",
        "cover_big",
        "cover",
        "picture_xl",
        "picture_big",
        "picture",
    ]
    .iter()
    .find_map(|key| {
        item.get(*key)
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|url| !url.is_empty())
            .map(ToOwned::to_owned)
    })
}

fn deezer_track(
    item: &Value,
    album_default: Option<&str>,
    album_artist: Option<&str>,
) -> Option<CanonicalTrack> {
    let title = json_text(item, "title")?;
    let artists = deezer_artist_credits(item, album_artist);
    let mut track = CanonicalTrack::new(title, artists);
    track.album = item
        .get("album")
        .and_then(|album| album.get("title"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|album| !album.is_empty())
        .map(ToOwned::to_owned)
        .or_else(|| album_default.map(str::to_string));
    track.duration_ms = item
        .get("duration")
        .and_then(value_as_positive_i64)
        .map(|seconds| (seconds as u64).saturating_mul(1000))
        .unwrap_or(0);
    track.is_explicit = item
        .get("explicit_lyrics")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    track.cover_url = item
        .get("album")
        .and_then(deezer_cover)
        .or_else(|| deezer_cover(item));
    if let Some(id) = json_id_string(item, "id")
        .filter(|id| !id.is_empty() && id.bytes().all(|byte| byte.is_ascii_digit()))
    {
        track.source_hints.insert("deezer".into(), id);
    }
    Some(track)
}

async fn import_deezer(
    network: &NetworkClient,
    link: &ServiceLink,
    max_tracks: usize,
    endpoints: &ServiceEndpoints,
) -> Result<ImportedServicePlaylist, String> {
    let api = endpoints.deezer_api.trim_end_matches('/');
    if link.id.is_empty() || !link.id.bytes().all(|byte| byte.is_ascii_digit()) {
        return Err("invalid Deezer id".into());
    }
    match link.kind.as_str() {
        "playlist" => {
            let url = format!("{api}/playlist/{}", link.id);
            let root = deezer_get_json(network, &url, endpoints)
                .await
                .map_err(|err| format!("Deezer playlist not found: {err}"))?;
            let name = json_text(&root, "title").unwrap_or_else(|| "Deezer playlist".into());
            let owner = root
                .pointer("/creator/name")
                .or_else(|| root.pointer("/user/name"))
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|name| !name.is_empty())
                .map(ToOwned::to_owned);
            let description = json_text(&root, "description");
            let cover_url = deezer_cover(&root);
            let mut tracks = Vec::new();
            if let Some(data) = root.pointer("/tracks/data").and_then(Value::as_array) {
                for item in data {
                    if tracks.len() >= max_tracks {
                        break;
                    }
                    if let Some(track) = deezer_track(item, None, None) {
                        tracks.push(track);
                    }
                }
            }
            let mut next = root
                .pointer("/tracks/next")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|value| !value.is_empty())
                .map(ToOwned::to_owned);
            let mut visited = HashSet::new();
            while let Some(next_raw) = next.take() {
                if tracks.len() >= max_tracks {
                    break;
                }
                let page_url = resolve_service_url(&next_raw, &endpoints.deezer_api, "Deezer")?;
                if !visited.insert(page_url.clone()) {
                    return Err("Deezer playlist pagination repeated a page".into());
                }
                let page = deezer_get_json(network, &page_url, endpoints)
                    .await
                    .map_err(|err| format!("Deezer playlist continuation failed: {err}"))?;
                let data = page
                    .get("data")
                    .and_then(Value::as_array)
                    .ok_or_else(|| "Deezer playlist continuation is incomplete".to_string())?;
                if data.is_empty() {
                    return Err("Deezer playlist continuation returned an empty page".into());
                }
                if max_tracks == MAX_IMPORT_TRACKS
                    && data.len() > max_tracks.saturating_sub(tracks.len())
                {
                    return Err("Deezer playlist contains too many tracks".into());
                }
                for item in data {
                    if tracks.len() >= max_tracks {
                        break;
                    }
                    if let Some(track) = deezer_track(item, None, None) {
                        tracks.push(track);
                    }
                }
                next = page
                    .get("next")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|value| !value.is_empty())
                    .map(ToOwned::to_owned);
            }
            if tracks.is_empty() {
                return Err("No tracks found in this Deezer playlist".into());
            }
            Ok(ImportedServicePlaylist {
                service: ImportService::Deezer,
                kind: "playlist".into(),
                id: link.id.clone(),
                name,
                owner,
                description,
                cover_url,
                tracks,
            })
        }
        "album" => {
            let url = format!("{api}/album/{}", link.id);
            let root = deezer_get_json(network, &url, endpoints)
                .await
                .map_err(|err| format!("Deezer album not found: {err}"))?;
            let album_name = json_text(&root, "title");
            let name = album_name.clone().unwrap_or_else(|| "Deezer album".into());
            let album_artist = root
                .pointer("/artist/name")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|artist| !artist.is_empty())
                .map(ToOwned::to_owned);
            let owner = album_artist.clone();
            let cover_url = deezer_cover(&root);
            let mut total_expected = root.get("nb_tracks").and_then(value_as_nonnegative_usize);
            let mut tracks = Vec::new();
            let mut next = Some(format!("{api}/album/{}/tracks", link.id));
            let mut visited = HashSet::new();
            while let Some(next_raw) = next.take() {
                if tracks.len() >= max_tracks {
                    break;
                }
                let page_url = resolve_service_url(&next_raw, &endpoints.deezer_api, "Deezer")?;
                if !visited.insert(page_url.clone()) {
                    return Err("Deezer album pagination repeated a page".into());
                }
                let page = deezer_get_json(network, &page_url, endpoints)
                    .await
                    .map_err(|err| format!("Deezer album continuation failed: {err}"))?;
                let data = page
                    .get("data")
                    .and_then(Value::as_array)
                    .ok_or_else(|| "Deezer album continuation is incomplete".to_string())?;
                if let Some(total) = page.get("total").and_then(value_as_nonnegative_usize) {
                    total_expected = Some(total);
                }
                if max_tracks == MAX_IMPORT_TRACKS
                    && data.len() > max_tracks.saturating_sub(tracks.len())
                {
                    return Err("Deezer album contains too many tracks".into());
                }
                let previous_len = tracks.len();
                for item in data {
                    if tracks.len() >= max_tracks {
                        break;
                    }
                    if let Some(track) =
                        deezer_track(item, album_name.as_deref(), album_artist.as_deref())
                    {
                        tracks.push(track);
                    }
                }
                let has_next = page
                    .get("next")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .is_some_and(|value| !value.is_empty());
                next = page
                    .get("next")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|value| !value.is_empty())
                    .map(ToOwned::to_owned);
                if has_next && tracks.len() == previous_len && tracks.len() < max_tracks {
                    return Err("Deezer album pagination made no progress".into());
                }
                if has_next && tracks.len() >= max_tracks {
                    break;
                }
            }
            if tracks.len() < max_tracks {
                if let Some(expected) = total_expected {
                    if tracks.len() < expected {
                        return Err(format!(
                            "Deezer album is incomplete: expected {expected} tracks, got {}",
                            tracks.len()
                        ));
                    }
                }
            }
            if tracks.is_empty() {
                return Err("No tracks found in this Deezer album".into());
            }
            Ok(ImportedServicePlaylist {
                service: ImportService::Deezer,
                kind: "album".into(),
                id: link.id.clone(),
                name,
                owner,
                description: json_text(&root, "description"),
                cover_url,
                tracks,
            })
        }
        "track" => {
            let url = format!("{api}/track/{}", link.id);
            let root = deezer_get_json(network, &url, endpoints)
                .await
                .map_err(|err| format!("Deezer track not found: {err}"))?;
            let track = deezer_track(&root, None, None)
                .ok_or_else(|| "Deezer track metadata is incomplete".to_string())?;
            let name = track.title.clone();
            let owner = track.artists.first().cloned();
            let cover_url = track.cover_url.clone();
            Ok(ImportedServicePlaylist {
                service: ImportService::Deezer,
                kind: "track".into(),
                id: link.id.clone(),
                name,
                owner,
                description: None,
                cover_url,
                tracks: vec![track],
            })
        }
        other => Err(format!("unsupported Deezer link kind: {other}")),
    }
}

// ---------------------------------------------------------------------------------------------
// Spotify
// ---------------------------------------------------------------------------------------------

fn spotify_track_text(value: &Value, key: &str) -> Option<String> {
    json_text(value, key)
}

fn spotify_embed_state(value: &Value) -> Option<&Value> {
    value
        .pointer("/props/pageProps/state")
        .filter(|state| state.is_object())
}

fn parse_spotify_next_data(html: &str) -> Result<Value, String> {
    static NEXT_DATA_RE: OnceLock<Regex> = OnceLock::new();
    let regex = NEXT_DATA_RE.get_or_init(|| {
        Regex::new(r#"(?s)<script id="__NEXT_DATA__"[^>]*>(.*?)</script>"#)
            .expect("valid spotify next data regex")
    });
    let captures = regex
        .captures(html)
        .ok_or_else(|| "Could not parse Spotify embed payload".to_string())?;
    serde_json::from_str::<Value>(&captures[1])
        .map_err(|err| format!("Could not parse Spotify embed payload: {err}"))
}

fn spotify_duration_ms(value: &Value) -> Option<u64> {
    fn read(value: &Value, key: &str) -> Option<u64> {
        let field = value.get(key)?;
        let inner = match field {
            Value::Object(object) => object.get("totalMilliseconds")?,
            other => other,
        };
        let parsed = match inner {
            Value::Number(number) => number
                .as_i64()
                .or_else(|| number.as_u64().and_then(|n| i64::try_from(n).ok())),
            Value::String(text) => text.trim().parse::<i64>().ok(),
            _ => None,
        }?;
        u64::try_from(parsed).ok().filter(|value| *value > 0)
    }
    read(value, "duration")
        .or_else(|| read(value, "trackDuration"))
        .or_else(|| read(value, "durationMs"))
}

fn spotify_is_explicit(value: &Value) -> bool {
    if let Some(flag) = value.get("isExplicit").and_then(Value::as_bool) {
        return flag;
    }
    value
        .pointer("/contentRating/label")
        .and_then(Value::as_str)
        .is_some_and(|label| label.eq_ignore_ascii_case("EXPLICIT"))
}

fn spotify_album_value(value: &Value, album_default: Option<&str>) -> Option<String> {
    let nested = |key: &str| -> Option<String> {
        value
            .get(key)
            .and_then(Value::as_object)
            .and_then(|object| {
                object
                    .get("name")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|name| !name.is_empty())
                    .map(ToOwned::to_owned)
            })
    };
    nested("albumOfTrack")
        .or_else(|| nested("album"))
        .or_else(|| json_text(value, "album"))
        .or_else(|| json_text(value, "albumName"))
        .or_else(|| album_default.map(str::to_string))
}

fn spotify_extract_track_id(uri: &str) -> Option<String> {
    let id = uri.trim().strip_prefix("spotify:track:")?;
    if id.is_empty() {
        return None;
    }
    if uri.starts_with("spotify:local:") {
        return None;
    }
    if id
        .bytes()
        .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_' || byte == b'-')
    {
        Some(id.to_string())
    } else {
        None
    }
}

fn spotify_embed_track(item: &Value, album_default: Option<&str>) -> Option<CanonicalTrack> {
    let title = spotify_track_text(item, "title")?;
    let artist_raw = item
        .get("subtitle")
        .and_then(Value::as_str)
        .unwrap_or("")
        .replace('\u{00A0}', " ");
    let artists = split_artist_credit(&artist_raw);
    let mut track = CanonicalTrack::new(title, artists);
    track.album = spotify_album_value(item, album_default);
    track.duration_ms = spotify_duration_ms(item).unwrap_or(0);
    track.is_explicit = spotify_is_explicit(item);
    let uri = item
        .get("uri")
        .or_else(|| item.get("_uri"))
        .and_then(Value::as_str)
        .unwrap_or("");
    if let Some(id) = spotify_extract_track_id(uri) {
        track.source_hints.insert("spotify".into(), id);
    }
    Some(track)
}

fn spotify_pathfinder_track(entry: &Value) -> Option<CanonicalTrack> {
    if !entry.is_object() {
        return None;
    }
    let wrapper = entry
        .get("itemV2")
        .filter(|value| value.is_object())
        .or_else(|| entry.get("track").filter(|value| value.is_object()))
        .unwrap_or(entry);
    let track_value = wrapper
        .get("data")
        .filter(|value| value.is_object())
        .unwrap_or(wrapper);
    let title = spotify_track_text(track_value, "name")?;
    let uri = track_value
        .get("uri")
        .and_then(Value::as_str)
        .or_else(|| wrapper.get("_uri").and_then(Value::as_str))
        .or_else(|| wrapper.get("uri").and_then(Value::as_str))
        .unwrap_or("");
    let artist_raw = track_value
        .pointer("/artists/items")
        .and_then(Value::as_array)
        .map(|items| {
            items
                .iter()
                .filter_map(|artist| {
                    artist
                        .pointer("/profile/name")
                        .and_then(Value::as_str)
                        .map(str::trim)
                        .filter(|name| !name.is_empty())
                })
                .collect::<Vec<_>>()
                .join(", ")
        })
        .unwrap_or_default()
        .replace('\u{00A0}', " ");
    let artists = split_artist_credit(&artist_raw);
    let mut track = CanonicalTrack::new(title, artists);
    track.album = spotify_album_value(track_value, None);
    track.duration_ms = spotify_duration_ms(track_value).unwrap_or(0);
    track.is_explicit = spotify_is_explicit(track_value);
    if !uri.starts_with("spotify:local:") {
        if let Some(id) = spotify_extract_track_id(uri) {
            track.source_hints.insert("spotify".into(), id);
        }
    }
    Some(track)
}

async fn spotify_client_token(
    network: &NetworkClient,
    endpoints: &ServiceEndpoints,
) -> Result<String, String> {
    let body = json!({
        "client_data": {
            "client_version": SPOTIFY_APP_VERSION,
            "client_id": SPOTIFY_WEB_CLIENT_ID,
            "js_sdk_data": {
                "device_brand": "unknown",
                "device_model": "unknown",
                "os": "android",
                "os_version": "unknown",
                "device_id": uuid::Uuid::new_v4().to_string(),
                "device_type": "computer"
            }
        }
    });
    let mut headers = HashMap::new();
    headers.insert("User-Agent".into(), IMPORT_USER_AGENT.into());
    headers.insert("Accept".into(), "application/json".into());
    headers.insert("Origin".into(), "https://open.spotify.com".into());
    headers.insert("Referer".into(), "https://open.spotify.com/".into());
    let response = post_json_retry(network, &endpoints.spotify_token_url, &body, &headers)
        .await
        .map_err(|err| format!("Spotify client token request failed: {}", err.describe()))?;
    response
        .pointer("/granted_token/token")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|token| !token.is_empty())
        .map(ToOwned::to_owned)
        .ok_or_else(|| "Spotify client token response did not include a token".to_string())
}

#[allow(clippy::too_many_arguments)]
async fn spotify_paginate_playlist(
    network: &NetworkClient,
    playlist_id: &str,
    access_token: &str,
    initial_offset: usize,
    tracks: &mut Vec<CanonicalTrack>,
    max_tracks: usize,
    endpoints: &ServiceEndpoints,
) -> Result<(), String> {
    let client_token = spotify_client_token(network, endpoints).await?;
    let mut offset = initial_offset;
    let mut expected_total: Option<usize> = None;
    loop {
        if tracks.len() >= max_tracks {
            return Ok(());
        }
        let request_body = json!({
            "operationName": "fetchPlaylistContents",
            "variables": {
                "uri": format!("spotify:playlist:{playlist_id}"),
                "offset": offset,
                "limit": SPOTIFY_PAGE_SIZE,
                "includeEpisodeContentRatingsV2": true
            },
            "extensions": {
                "persistedQuery": {
                    "version": 1,
                    "sha256Hash": SPOTIFY_PLAYLIST_CONTENTS_HASH
                }
            }
        });
        let mut headers = HashMap::new();
        headers.insert("Authorization".into(), format!("Bearer {access_token}"));
        headers.insert("client-token".into(), client_token.clone());
        headers.insert("Accept".into(), "application/json".into());
        headers.insert("Origin".into(), "https://open.spotify.com".into());
        headers.insert("Referer".into(), "https://open.spotify.com/".into());
        headers.insert("app-platform".into(), "WebPlayer".into());
        headers.insert("spotify-app-version".into(), SPOTIFY_APP_VERSION.into());
        headers.insert("User-Agent".into(), IMPORT_USER_AGENT.into());
        let response = post_json_retry(
            network,
            &endpoints.spotify_pathfinder_url,
            &request_body,
            &headers,
        )
        .await
        .map_err(|err| format!("Spotify playlist continuation failed: {}", err.describe()))?;
        let content = response
            .pointer("/data/playlistV2/content")
            .filter(|value| value.is_object())
            .ok_or_else(|| "Spotify playlist continuation is incomplete".to_string())?;
        let items = content
            .get("items")
            .and_then(Value::as_array)
            .ok_or_else(|| "Spotify playlist continuation is incomplete".to_string())?;
        let total_count = content
            .get("totalCount")
            .and_then(value_as_nonnegative_usize)
            .ok_or_else(|| "Spotify playlist continuation is incomplete".to_string())?;
        if let Some(expected) = expected_total {
            if total_count != expected || total_count < offset {
                return Err("Spotify playlist continuation is inconsistent".into());
            }
        } else if total_count < offset {
            return Err("Spotify playlist continuation is inconsistent".into());
        }
        expected_total = Some(total_count);
        if offset == total_count {
            if items.is_empty() {
                return Ok(());
            }
            return Err("Spotify playlist continuation is inconsistent".into());
        }
        if items.is_empty() {
            return Err("Spotify playlist continuation returned an empty page".into());
        }
        for entry in items {
            if tracks.len() >= max_tracks {
                break;
            }
            if let Some(track) = spotify_pathfinder_track(entry) {
                tracks.push(track);
            }
        }
        offset += items.len();
        if offset >= total_count {
            return Ok(());
        }
    }
}

async fn import_spotify(
    network: &NetworkClient,
    link: &ServiceLink,
    max_tracks: usize,
    endpoints: &ServiceEndpoints,
) -> Result<ImportedServicePlaylist, String> {
    let kind = link.kind.as_str();
    if !matches!(kind, "playlist" | "album" | "track") {
        return Err(format!("unsupported Spotify link kind: {kind}"));
    }
    let embed_url = format!(
        "{}/embed/{kind}/{}",
        endpoints.spotify_web.trim_end_matches('/'),
        link.id
    );
    let html = get_text_retry(
        network,
        &embed_url,
        &browser_headers("text/html"),
        MAX_HTML_RESPONSE_BYTES,
        endpoints,
    )
    .await
    .map_err(|err| format!("Spotify {kind} not found ({})", err.describe()))?;
    let next_data = parse_spotify_next_data(&html)?;
    let state = spotify_embed_state(&next_data)
        .ok_or_else(|| "Spotify metadata not found in embed".to_string())?;
    let entity = state
        .pointer("/data/entity")
        .filter(|value| value.is_object())
        .ok_or_else(|| "Spotify metadata not found in embed".to_string())?;
    let entity_title =
        spotify_track_text(entity, "name").or_else(|| spotify_track_text(entity, "title"));
    let entity_type = spotify_track_text(entity, "type");
    let album_title = if kind == "album"
        && entity_type
            .as_deref()
            .unwrap_or(kind)
            .eq_ignore_ascii_case("album")
    {
        entity_title.clone()
    } else {
        None
    };
    let name = entity_title.unwrap_or_else(|| match kind {
        "playlist" => "Spotify playlist".into(),
        "album" => "Spotify album".into(),
        _ => "Spotify track".into(),
    });
    let cover_url = entity
        .pointer("/coverArt/sources")
        .and_then(Value::as_array)
        .and_then(|sources| sources.first())
        .and_then(|source| source.get("url"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|url| !url.is_empty())
        .map(ToOwned::to_owned);
    let owner = ["/owner/name", "/owner/displayName", "/owner/username"]
        .iter()
        .find_map(|pointer| {
            entity
                .pointer(pointer)
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|value| !value.is_empty())
                .map(ToOwned::to_owned)
        });
    let description = spotify_track_text(entity, "description");
    let track_list = entity
        .get("trackList")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    let mut tracks = Vec::new();
    for item in &track_list {
        if tracks.len() >= max_tracks {
            break;
        }
        if let Some(track) = spotify_embed_track(item, album_title.as_deref()) {
            tracks.push(track);
        }
    }
    if kind == "track" && track_list.is_empty() {
        if let Some(track) = spotify_track_from_entity(entity, link.id.as_str()) {
            tracks.push(track);
        }
    }
    if kind == "playlist" && track_list.len() >= 100 {
        let access_token = state
            .pointer("/settings/session/accessToken")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|token| !token.is_empty())
            .ok_or_else(|| {
                "Spotify playlist is incomplete: missing session access token".to_string()
            })?;
        spotify_paginate_playlist(
            network,
            &link.id,
            access_token,
            track_list.len(),
            &mut tracks,
            max_tracks,
            endpoints,
        )
        .await?;
    }
    if tracks.is_empty() {
        return Err(format!("No playable tracks found in this Spotify {kind}"));
    }
    tracks.truncate(max_tracks);
    Ok(ImportedServicePlaylist {
        service: ImportService::Spotify,
        kind: kind.into(),
        id: link.id.clone(),
        name,
        owner,
        description,
        cover_url,
        tracks,
    })
}

fn spotify_track_from_entity(entity: &Value, fallback_id: &str) -> Option<CanonicalTrack> {
    let title =
        spotify_track_text(entity, "name").or_else(|| spotify_track_text(entity, "title"))?;
    let artist_raw = spotify_track_text(entity, "subtitle")
        .or_else(|| {
            entity
                .pointer("/artists/items")
                .and_then(Value::as_array)
                .map(|items| {
                    items
                        .iter()
                        .filter_map(|artist| {
                            artist
                                .pointer("/profile/name")
                                .or_else(|| artist.get("name"))
                                .and_then(Value::as_str)
                                .map(str::trim)
                                .filter(|name| !name.is_empty())
                        })
                        .collect::<Vec<_>>()
                        .join(", ")
                })
                .filter(|value| !value.is_empty())
        })
        .unwrap_or_default();
    let artists = split_artist_credit(&artist_raw.replace('\u{00A0}', " "));
    let mut track = CanonicalTrack::new(title, artists);
    track.album = spotify_album_value(entity, None);
    track.duration_ms = spotify_duration_ms(entity).unwrap_or(0);
    track.is_explicit = spotify_is_explicit(entity);
    if !fallback_id.is_empty() {
        track
            .source_hints
            .insert("spotify".into(), fallback_id.to_string());
    }
    Some(track)
}

// ---------------------------------------------------------------------------------------------
// Apple Music
// ---------------------------------------------------------------------------------------------

fn apple_headers(token: &str) -> HashMap<String, String> {
    let mut headers = HashMap::new();
    headers.insert("Authorization".into(), format!("Bearer {token}"));
    headers.insert("Origin".into(), "https://music.apple.com".into());
    headers.insert("User-Agent".into(), IMPORT_USER_AGENT.into());
    headers
}

fn upgrade_artwork_url(url: &str, size: &str) -> String {
    url.replace("{w}", size)
        .replace("{h}", size)
        .replace("100x100", &format!("{size}x{size}"))
}

fn base64url_decode(input: &str) -> Option<Vec<u8>> {
    let mut buffer: u32 = 0;
    let mut bits: u32 = 0;
    let mut out = Vec::new();
    for byte in input.bytes() {
        if byte == b'=' {
            break;
        }
        let value = match byte {
            b'A'..=b'Z' => byte - b'A',
            b'a'..=b'z' => byte - b'a' + 26,
            b'0'..=b'9' => byte - b'0' + 52,
            b'-' => 62,
            b'_' => 63,
            _ => return None,
        };
        buffer = (buffer << 6) | u32::from(value);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push(((buffer >> bits) & 0xFF) as u8);
        }
    }
    Some(out)
}

fn now_epoch_seconds() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_secs() as i64)
        .unwrap_or(0)
}

async fn apple_dev_token(
    network: &NetworkClient,
    endpoints: &ServiceEndpoints,
) -> Result<String, String> {
    let web = endpoints.apple_web.trim_end_matches('/');
    let browse_url = format!("{web}/browse");
    let browse = get_text_retry(
        network,
        &browse_url,
        &browser_headers("text/html"),
        MAX_HTML_RESPONSE_BYTES,
        endpoints,
    )
    .await
    .map_err(|err| {
        format!(
            "Could not authenticate with Apple Music: {}",
            err.describe()
        )
    })?;
    static BUNDLE_RE: OnceLock<Regex> = OnceLock::new();
    let bundle_re = BUNDLE_RE.get_or_init(|| {
        Regex::new(r#"/assets/index[^"'\s]*\.js"#).expect("valid apple bundle regex")
    });
    let bundle_path = bundle_re
        .find(&browse)
        .map(|matched| matched.as_str().to_string())
        .ok_or_else(|| {
            "Could not authenticate with Apple Music: web bundle not found".to_string()
        })?;
    let js_url = format!("{web}{bundle_path}");
    let script = get_text_retry(
        network,
        &js_url,
        &browser_headers("*/*"),
        MAX_APPLE_SCRIPT_BYTES,
        endpoints,
    )
    .await
    .map_err(|err| {
        format!(
            "Could not authenticate with Apple Music: {}",
            err.describe()
        )
    })?;
    static JWT_RE: OnceLock<Regex> = OnceLock::new();
    let jwt_re = JWT_RE.get_or_init(|| {
        Regex::new(r"eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+")
            .expect("valid jwt regex")
    });
    let token = jwt_re
        .find(&script)
        .map(|matched| matched.as_str().to_string())
        .ok_or_else(|| {
            "Could not authenticate with Apple Music: developer token not found".to_string()
        })?;
    if let Some(payload) = token.split('.').nth(1) {
        if let Some(decoded) = base64url_decode(payload) {
            if let Ok(payload_value) = serde_json::from_slice::<Value>(&decoded) {
                if let Some(exp) = payload_value.get("exp").and_then(value_as_i64) {
                    if exp <= now_epoch_seconds() {
                        return Err(
                            "Could not authenticate with Apple Music: developer token expired"
                                .to_string(),
                        );
                    }
                }
            }
        }
    }
    Ok(token)
}

async fn apple_fetch_page(
    network: &NetworkClient,
    url: &str,
    token: &str,
    endpoints: &ServiceEndpoints,
) -> Result<Value, String> {
    let resolved = resolve_service_url(url, &endpoints.apple_api, "Apple Music")?;
    let text = get_text_retry(
        network,
        &resolved,
        &apple_headers(token),
        MAX_JSON_RESPONSE_BYTES,
        endpoints,
    )
    .await
    .map_err(|err| err.describe())?;
    serde_json::from_str::<Value>(&text).map_err(|err| format!("invalid JSON: {err}"))
}

fn apple_artwork(attributes: Option<&Value>) -> Option<String> {
    attributes
        .and_then(|attributes| attributes.pointer("/artwork/url"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|url| !url.is_empty())
        .map(ToOwned::to_owned)
}

fn apple_description(attributes: Option<&Value>) -> Option<String> {
    let description = attributes.and_then(|attributes| attributes.get("description"))?;
    description
        .as_str()
        .or_else(|| description.get("standard").and_then(Value::as_str))
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .map(ToOwned::to_owned)
}

fn apple_track(
    item: &Value,
    album_default: Option<&str>,
    album_artist_default: Option<&str>,
) -> Option<CanonicalTrack> {
    let attributes = item.get("attributes")?;
    if !attributes.is_object() {
        return None;
    }
    let title = json_text(attributes, "name")?;
    let artist_raw = json_text(attributes, "artistName")
        .or_else(|| album_artist_default.map(str::to_string))
        .unwrap_or_default();
    let artists = split_artist_credit(&artist_raw);
    let album = json_text(attributes, "albumName").or_else(|| album_default.map(str::to_string));
    let mut track = CanonicalTrack::new(title, artists);
    track.album = album;
    track.duration_ms = attributes
        .get("durationInMillis")
        .and_then(value_as_positive_i64)
        .map(|millis| millis as u64)
        .unwrap_or(0);
    track.is_explicit = json_text(attributes, "contentRating")
        .is_some_and(|rating| rating.eq_ignore_ascii_case("explicit"));
    track.isrc = json_text(attributes, "isrc");
    track.cover_url = apple_artwork(Some(attributes)).map(|url| upgrade_artwork_url(&url, "600"));
    if let Some(id) = json_id_string(item, "id").or_else(|| {
        attributes
            .pointer("/playParams/id")
            .and_then(value_id_string)
    }) {
        track.source_hints.insert("apple".into(), id);
    }
    Some(track)
}

async fn import_apple(
    network: &NetworkClient,
    link: &ServiceLink,
    max_tracks: usize,
    endpoints: &ServiceEndpoints,
) -> Result<ImportedServicePlaylist, String> {
    let storefront = link
        .storefront
        .as_deref()
        .map(str::to_ascii_lowercase)
        .filter(|code| is_storefront(code))
        .unwrap_or_else(|| "us".to_string());
    if link.id.is_empty() {
        return Err("invalid Apple Music id".into());
    }
    let token = apple_dev_token(network, endpoints).await?;
    let api = endpoints.apple_api.trim_end_matches('/');
    match link.kind.as_str() {
        "playlist" => {
            let meta_url = format!("{api}/v1/catalog/{storefront}/playlists/{}", link.id);
            let meta = apple_fetch_page(network, &meta_url, &token, endpoints)
                .await
                .map_err(|err| format!("Apple Music playlist not found: {err}"))?;
            let playlist_item = meta
                .get("data")
                .and_then(Value::as_array)
                .and_then(|items| items.first())
                .filter(|item| item.is_object())
                .ok_or_else(|| "Apple Music playlist data is empty".to_string())?;
            let attributes = playlist_item.get("attributes");
            let name =
                json_text_from(attributes, "name").unwrap_or_else(|| "Apple Music playlist".into());
            let owner = json_text_from(attributes, "curatorName")
                .or_else(|| json_text_from(attributes, "artistName"));
            let description = apple_description(attributes);
            let cover_url = apple_artwork(attributes).map(|url| upgrade_artwork_url(&url, "1000"));
            let taken_count = attributes
                .and_then(|attributes| attributes.get("trackCount"))
                .and_then(value_as_nonnegative_usize);
            let mut tracks = Vec::new();
            let mut next = Some(format!(
                "{api}/v1/catalog/{storefront}/playlists/{}/tracks?limit=100",
                link.id
            ));
            let mut visited = HashSet::new();
            while let Some(next_url) = next.take() {
                if tracks.len() >= max_tracks {
                    break;
                }
                let resolved = resolve_service_url(&next_url, &endpoints.apple_api, "Apple Music")?;
                if !visited.insert(resolved.clone()) {
                    return Err("Apple Music playlist pagination repeated a page".into());
                }
                let page = apple_fetch_page(network, &resolved, &token, endpoints)
                    .await
                    .map_err(|err| format!("Apple Music playlist continuation failed: {err}"))?;
                let data = page
                    .get("data")
                    .and_then(Value::as_array)
                    .ok_or_else(|| "Apple Music playlist response is incomplete".to_string())?;
                let next_raw = page.get("next").and_then(Value::as_str);
                let has_next = next_raw.is_some_and(|value| !value.trim().is_empty());
                if data.is_empty() && has_next {
                    return Err("Apple Music playlist continuation returned an empty page".into());
                }
                if max_tracks == MAX_IMPORT_TRACKS
                    && data.len() > MAX_IMPORT_TRACKS.saturating_sub(tracks.len())
                {
                    return Err("Apple Music playlist contains too many tracks".into());
                }
                for item in data {
                    if tracks.len() >= max_tracks {
                        break;
                    }
                    if let Some(track) = apple_track(item, None, None) {
                        tracks.push(track);
                    }
                }
                next = next_raw
                    .map(str::trim)
                    .filter(|value| !value.is_empty())
                    .map(ToOwned::to_owned);
            }
            let _ = taken_count;
            if tracks.is_empty() {
                return Err("No tracks could be retrieved from this Apple Music playlist".into());
            }
            tracks.truncate(max_tracks);
            Ok(ImportedServicePlaylist {
                service: ImportService::AppleMusic,
                kind: "playlist".into(),
                id: link.id.clone(),
                name,
                owner,
                description,
                cover_url,
                tracks,
            })
        }
        "album" => {
            let meta_url = format!("{api}/v1/catalog/{storefront}/albums/{}", link.id);
            let meta = apple_fetch_page(network, &meta_url, &token, endpoints)
                .await
                .map_err(|err| format!("Apple Music album not found: {err}"))?;
            let album_item = meta
                .get("data")
                .and_then(Value::as_array)
                .and_then(|items| items.first())
                .filter(|item| item.is_object())
                .ok_or_else(|| "Apple Music album data is empty".to_string())?;
            let attributes = album_item.get("attributes");
            let name =
                json_text_from(attributes, "name").unwrap_or_else(|| "Apple Music album".into());
            let album_artist = json_text_from(attributes, "artistName");
            let owner = album_artist.clone();
            let description = apple_description(attributes);
            let cover_url = apple_artwork(attributes).map(|url| upgrade_artwork_url(&url, "1000"));
            let expected_count = attributes
                .and_then(|attributes| attributes.get("trackCount"))
                .and_then(value_as_nonnegative_usize);
            let mut page = album_item
                .get("relationships")
                .and_then(|relationships| relationships.get("tracks"))
                .filter(|tracks| tracks.is_object())
                .cloned()
                .ok_or_else(|| "Apple Music album tracks are missing".to_string())?;
            let mut tracks = Vec::new();
            let mut visited = HashSet::new();
            let meta_resolved =
                resolve_service_url(&meta_url, &endpoints.apple_api, "Apple Music")?;
            visited.insert(meta_resolved);
            loop {
                if tracks.len() >= max_tracks {
                    break;
                }
                let items = page
                    .get("data")
                    .and_then(Value::as_array)
                    .ok_or_else(|| "Apple Music album response is incomplete".to_string())?
                    .clone();
                let next = match page.get("next") {
                    None | Some(Value::Null) => None,
                    Some(Value::String(text)) if text.trim().is_empty() => {
                        return Err("Apple Music album pagination is incomplete".into());
                    }
                    Some(Value::String(text)) => Some(text.clone()),
                    Some(_) => {
                        return Err("Apple Music album pagination is incomplete".into());
                    }
                };
                if items.is_empty() && (next.is_some() || !tracks.is_empty()) {
                    return Err("Apple Music album pagination is incomplete".into());
                }
                if max_tracks == MAX_IMPORT_TRACKS
                    && items.len() > MAX_IMPORT_TRACKS.saturating_sub(tracks.len())
                {
                    return Err("Apple Music album contains too many tracks".into());
                }
                for item in &items {
                    if tracks.len() >= max_tracks {
                        break;
                    }
                    let track = apple_track(item, Some(name.as_str()), album_artist.as_deref())
                        .ok_or_else(|| "Apple Music album response is incomplete".to_string())?;
                    tracks.push(track);
                }
                if let Some(expected) = expected_count {
                    if tracks.len() > expected {
                        return Err("Apple Music album response is incomplete".into());
                    }
                }
                match next {
                    None => break,
                    Some(next_url) => {
                        if tracks.len() >= max_tracks && max_tracks < MAX_IMPORT_TRACKS {
                            break;
                        }
                        if tracks.len() == MAX_IMPORT_TRACKS {
                            return Err("Apple Music album contains too many tracks".into());
                        }
                        let resolved =
                            resolve_service_url(&next_url, &endpoints.apple_api, "Apple Music")?;
                        if !visited.insert(resolved.clone()) {
                            return Err("Apple Music album pagination repeated a page".into());
                        }
                        page = apple_fetch_page(network, &resolved, &token, endpoints)
                            .await
                            .map_err(|err| {
                                format!("Apple Music album continuation failed: {err}")
                            })?;
                    }
                }
            }
            if let Some(expected) = expected_count {
                if tracks.len() > expected {
                    return Err("Apple Music album response is incomplete".into());
                }
                if tracks.len() != expected && tracks.len() < max_tracks {
                    return Err(format!(
                        "Apple Music album is incomplete: expected {expected} tracks, got {}",
                        tracks.len()
                    ));
                }
            }
            if tracks.is_empty() {
                return Err("No tracks found in this Apple Music album".into());
            }
            tracks.truncate(max_tracks);
            Ok(ImportedServicePlaylist {
                service: ImportService::AppleMusic,
                kind: "album".into(),
                id: link.id.clone(),
                name,
                owner,
                description,
                cover_url,
                tracks,
            })
        }
        "track" => {
            let url = format!("{api}/v1/catalog/{storefront}/songs/{}", link.id);
            let meta = apple_fetch_page(network, &url, &token, endpoints)
                .await
                .map_err(|err| format!("Apple Music song not found: {err}"))?;
            let item = meta
                .get("data")
                .and_then(Value::as_array)
                .and_then(|items| items.first())
                .filter(|item| item.is_object())
                .ok_or_else(|| "Apple Music song data is empty".to_string())?;
            let track = apple_track(item, None, None)
                .ok_or_else(|| "Apple Music song metadata is incomplete".to_string())?;
            let name = track.title.clone();
            let owner = track.artists.first().cloned();
            let cover_url = track.cover_url.clone();
            Ok(ImportedServicePlaylist {
                service: ImportService::AppleMusic,
                kind: "track".into(),
                id: link.id.clone(),
                name,
                owner,
                description: None,
                cover_url,
                tracks: vec![track],
            })
        }
        other => Err(format!("unsupported Apple Music link kind: {other}")),
    }
}

// ---------------------------------------------------------------------------------------------
// Tidal
// ---------------------------------------------------------------------------------------------

async fn tidal_fetch_html(
    network: &NetworkClient,
    path: &str,
    id: &str,
    label: &str,
    endpoints: &ServiceEndpoints,
) -> Result<String, String> {
    let url = format!(
        "{}/{path}/{id}",
        endpoints.tidal_embed.trim_end_matches('/')
    );
    get_text_retry(
        network,
        &url,
        &browser_headers("text/html"),
        MAX_HTML_RESPONSE_BYTES,
        endpoints,
    )
    .await
    .map_err(|err| format!("Tidal {label} not found: {}", err.describe()))
}

fn extract_tidal_metadata(html: &str) -> Result<Option<Value>, String> {
    static ASSIGN_RE: OnceLock<Regex> = OnceLock::new();
    let assign_re = ASSIGN_RE.get_or_init(|| {
        Regex::new(r"window\.tidalMediaSessionMetadata\s*=\s*")
            .expect("valid tidal metadata assignment regex")
    });
    let Some(assignment) = assign_re.find(html) else {
        return Ok(None);
    };
    let start = assignment.end();
    if !html[start..].starts_with('{') {
        return Err("Tidal embed metadata is malformed".into());
    }
    let mut depth = 0i32;
    let mut quoted = false;
    let mut escaped = false;
    for (offset, ch) in html[start..].char_indices() {
        if quoted {
            if escaped {
                escaped = false;
            } else if ch == '\\' {
                escaped = true;
            } else if ch == '"' {
                quoted = false;
            }
            continue;
        }
        match ch {
            '"' => quoted = true,
            '{' => depth += 1,
            '}' => {
                depth -= 1;
                if depth == 0 {
                    let end = start + offset + ch.len_utf8();
                    let value: Value = serde_json::from_str(&html[start..end])
                        .map_err(|_| "Tidal embed metadata is malformed".to_string())?;
                    if !value.is_object() {
                        return Err("Tidal embed metadata is malformed".into());
                    }
                    return Ok(Some(value));
                }
            }
            _ => {}
        }
    }
    Err("Tidal embed metadata is malformed".into())
}

fn tidal_meta_content(html: &str, property: &str) -> Option<String> {
    let patterns = [
        format!(
            r#"(?is)<meta\b[^>]*\bproperty\s*=\s*["']og:{property}["'][^>]*\bcontent\s*=\s*["']([^"']*)["']"#
        ),
        format!(
            r#"(?is)<meta\b[^>]*\bcontent\s*=\s*["']([^"']*)["'][^>]*\bproperty\s*=\s*["']og:{property}["']"#
        ),
    ];
    for pattern in patterns {
        if let Ok(regex) = Regex::new(&pattern) {
            if let Some(captures) = regex.captures(html) {
                let value = html_unescape(&captures[1]).trim().to_string();
                if !value.is_empty() {
                    return Some(value);
                }
            }
        }
    }
    None
}

fn tidal_attr_value(attributes: &str, key: &str) -> Option<String> {
    let pattern = format!(r#"(?i)(?:^|\s){key}\s*=\s*(?:"([^"]*)"|'([^']*)')"#);
    let regex = Regex::new(&pattern).ok()?;
    let captures = regex.captures(attributes)?;
    captures
        .get(1)
        .or_else(|| captures.get(2))
        .map(|matched| matched.as_str().to_string())
}

fn tidal_track_artwork(value: &Value) -> Option<String> {
    let artworks = value.get("artwork").and_then(Value::as_array)?;
    let mut best: Option<(u64, String)> = None;
    for artwork in artworks {
        let Some(src) = artwork
            .get("src")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|src| !src.is_empty())
        else {
            continue;
        };
        let size = artwork
            .get("sizes")
            .and_then(Value::as_str)
            .and_then(|sizes| sizes.split('x').next())
            .and_then(|width| width.parse::<u64>().ok())
            .unwrap_or(0);
        if best
            .as_ref()
            .is_none_or(|(best_size, _)| size >= *best_size)
        {
            best = Some((size, src.to_string()));
        }
    }
    best.map(|(_, src)| src)
}

fn tidal_track(
    value: &Value,
    album_default: Option<&str>,
    id_hint: Option<&str>,
) -> Option<CanonicalTrack> {
    if !value.is_object() {
        return None;
    }
    let title = json_text(value, "title")?;
    let mut artists = Vec::new();
    if let Some(items) = value.get("artists").and_then(Value::as_array) {
        for item in items {
            if let Some(item) = item.as_object() {
                if let Some(name) = item
                    .get("name")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|name| !name.is_empty())
                {
                    artists.push(name.to_string());
                }
            }
        }
    }
    if artists.is_empty() {
        if let Some(artist) = value.get("artist") {
            if let Some(name) = artist
                .as_str()
                .map(str::trim)
                .filter(|name| !name.is_empty())
            {
                artists = split_artist_credit(name);
            } else if let Some(name) = artist
                .as_object()
                .and_then(|object| object.get("name"))
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|name| !name.is_empty())
            {
                artists.push(name.to_string());
            }
        }
        if artists.is_empty() {
            if let Some(name) = json_text(value, "artist") {
                artists = split_artist_credit(&name);
            }
        }
    }
    let mut track = CanonicalTrack::new(title, artists);
    track.album = value
        .get("album")
        .and_then(|album| {
            if let Some(text) = album.as_str() {
                Some(text.trim().to_string()).filter(|text| !text.is_empty())
            } else if let Some(object) = album.as_object() {
                object
                    .get("title")
                    .or_else(|| object.get("name"))
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|text| !text.is_empty())
                    .map(ToOwned::to_owned)
            } else {
                None
            }
        })
        .or_else(|| json_text(value, "album"))
        .or_else(|| album_default.map(str::to_string));
    track.duration_ms = value
        .get("duration")
        .and_then(value_as_positive_i64)
        .map(|seconds| (seconds as u64).saturating_mul(1000))
        .unwrap_or(0);
    track.is_explicit = value
        .get("explicit")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    track.cover_url = tidal_track_artwork(value);
    if let Some(id) = id_hint
        .map(str::trim)
        .filter(|id| !id.is_empty())
        .map(ToOwned::to_owned)
        .or_else(|| json_id_string(value, "id"))
    {
        track.source_hints.insert("tidal".into(), id);
    }
    Some(track)
}

fn tidal_find_heading(html: &str) -> Option<String> {
    static HEADING_RE: OnceLock<Regex> = OnceLock::new();
    let regex = HEADING_RE.get_or_init(|| {
        Regex::new(r"(?is)<h1\b[^>]*>.*?</h1\s*>").expect("valid tidal heading regex")
    });
    let matches: Vec<_> = regex.find_iter(html).collect();
    if matches.len() != 1 {
        return None;
    }
    let heading = strip_tags_and_unescape(matches[0].as_str());
    if heading.is_empty() {
        None
    } else {
        Some(heading)
    }
}

fn tidal_current_collection(
    html: &str,
    metadata: &Value,
    kind: &str,
    collection_key: &str,
) -> Result<(String, Vec<CanonicalTrack>), String> {
    static LIST_RE: OnceLock<Regex> = OnceLock::new();
    let list_re = LIST_RE.get_or_init(|| {
        Regex::new(r"(?is)<media-item-list\b[^>]*>(.*?)</media-item-list\s*>")
            .expect("valid tidal item list regex")
    });
    let lists: Vec<_> = list_re.find_iter(html).collect();
    if lists.len() != 1 {
        return Err("Tidal embed has no track list".into());
    }
    let list_html = list_re
        .captures(html)
        .and_then(|captures| captures.get(1))
        .map(|matched| matched.as_str().to_string())
        .ok_or_else(|| "Tidal embed has no track list".to_string())?;
    static ITEM_RE: OnceLock<Regex> = OnceLock::new();
    let item_re = ITEM_RE.get_or_init(|| {
        Regex::new(r"(?i)<list-item\b([^>]*)>").expect("valid tidal list item regex")
    });
    static CLOSE_RE: OnceLock<Regex> = OnceLock::new();
    let close_re = CLOSE_RE.get_or_init(|| {
        Regex::new(r"(?i)</list-item\s*>").expect("valid tidal list item close regex")
    });
    let entries: Vec<_> = item_re.captures_iter(&list_html).collect();
    if entries.len() >= TIDAL_EMBED_TRACK_LIMIT {
        return Err("Tidal embed is truncated at 50 tracks".into());
    }
    let close_count = close_re.find_iter(&list_html).count();
    if entries.is_empty() || close_count != entries.len() {
        return Err("Tidal embed track list is incomplete".into());
    }
    let mut ids = Vec::new();
    for entry in &entries {
        let attributes = entry.get(1).map(|matched| matched.as_str()).unwrap_or("");
        if tidal_attr_value(attributes, "product-type").as_deref() != Some("track") {
            return Err("Tidal embed contains unsupported playlist entries".into());
        }
        let product_id = tidal_attr_value(attributes, "product-id")
            .map(|id| id.trim().to_string())
            .filter(|id| !id.is_empty() && id.bytes().all(|byte| byte.is_ascii_digit()))
            .ok_or_else(|| "Tidal embed track list is incomplete".to_string())?;
        ids.push(product_id);
    }
    let metadata_object = metadata
        .as_object()
        .ok_or_else(|| "Tidal embed metadata is malformed".to_string())?;
    let metadata_keys: HashSet<String> = metadata_object.keys().cloned().collect();
    let id_set: HashSet<String> = ids.iter().cloned().collect();
    if metadata_keys != id_set {
        return Err("Tidal embed metadata does not match its track list".into());
    }
    let title = tidal_find_heading(html)
        .ok_or_else(|| "Tidal embed has no collection title".to_string())?;
    let album_name = if kind == "album" {
        Some(title.as_str())
    } else {
        None
    };
    let mut tracks = Vec::with_capacity(ids.len());
    for id in &ids {
        let track_value = metadata
            .get(id)
            .ok_or_else(|| "Tidal embed metadata is incomplete".to_string())?;
        let track = tidal_track(track_value, album_name, Some(id))
            .ok_or_else(|| "Tidal embed metadata is incomplete".to_string())?;
        tracks.push(track);
    }
    let _ = collection_key;
    Ok((title, tracks))
}

fn tidal_next_data_tracks(
    html: &str,
    collection_key: &str,
    album_name: Option<&str>,
) -> Result<Vec<CanonicalTrack>, String> {
    static NEXT_DATA_RE: OnceLock<Regex> = OnceLock::new();
    let next_data_re = NEXT_DATA_RE.get_or_init(|| {
        Regex::new(r#"(?is)<script id="__NEXT_DATA__"[^>]*>(.*?)</script>"#)
            .expect("valid tidal next data regex")
    });
    let Some(captures) = next_data_re.captures(html) else {
        return Ok(Vec::new());
    };
    let value: Value = serde_json::from_str(&captures[1])
        .map_err(|_| "Tidal embed page data is malformed".to_string())?;
    let Some(page_props) = value.pointer("/props/pageProps").and_then(Value::as_object) else {
        return Ok(Vec::new());
    };
    let track_list = page_props
        .get(collection_key)
        .and_then(|collection| collection.get("tracks"))
        .and_then(Value::as_array)
        .or_else(|| page_props.get("tracks").and_then(Value::as_array));
    let Some(track_list) = track_list else {
        return Ok(Vec::new());
    };
    Ok(track_list
        .iter()
        .filter_map(|item| tidal_track(item, album_name, None))
        .collect())
}

fn tidal_html_title(html: &str) -> Option<String> {
    static TITLE_RE: OnceLock<Regex> = OnceLock::new();
    let title_re = TITLE_RE.get_or_init(|| {
        Regex::new(r"(?is)<title\b[^>]*>(.*?)</title\s*>").expect("valid title regex")
    });
    let captures = title_re.captures(html)?;
    let raw = strip_tags_and_unescape(&captures[1]);
    let trimmed = raw.trim().trim_end_matches("| TIDAL").trim().to_string();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed)
    }
}

async fn import_tidal(
    network: &NetworkClient,
    link: &ServiceLink,
    max_tracks: usize,
    endpoints: &ServiceEndpoints,
) -> Result<ImportedServicePlaylist, String> {
    match link.kind.as_str() {
        "playlist" => {
            let html =
                tidal_fetch_html(network, "playlists", &link.id, "playlist", endpoints).await?;
            let metadata = extract_tidal_metadata(&html)?;
            let (name, cover_url, tracks) = if let Some(metadata) = metadata {
                let (title, tracks) =
                    tidal_current_collection(&html, &metadata, "playlist", "playlist")?;
                (title, tidal_meta_content(&html, "image"), tracks)
            } else {
                let name = tidal_meta_content(&html, "title")
                    .or_else(|| tidal_html_title(&html))
                    .unwrap_or_else(|| "Tidal playlist".into());
                let cover_url = tidal_meta_content(&html, "image");
                let tracks = tidal_next_data_tracks(&html, "playlist", None)?;
                if tracks.is_empty() {
                    return Err("No tracks could be retrieved from this Tidal playlist".into());
                }
                (name, cover_url, tracks)
            };
            let tracks: Vec<_> = tracks.into_iter().take(max_tracks).collect();
            if tracks.is_empty() {
                return Err("No tracks could be retrieved from this Tidal playlist".into());
            }
            Ok(ImportedServicePlaylist {
                service: ImportService::Tidal,
                kind: "playlist".into(),
                id: link.id.clone(),
                name,
                owner: None,
                description: None,
                cover_url,
                tracks,
            })
        }
        "album" => {
            let html = tidal_fetch_html(network, "albums", &link.id, "album", endpoints).await?;
            let metadata = extract_tidal_metadata(&html)?;
            let (name, cover_url, tracks) = if let Some(metadata) = metadata {
                let (title, tracks) = tidal_current_collection(&html, &metadata, "album", "album")?;
                (title, tidal_meta_content(&html, "image"), tracks)
            } else {
                let meta_title = tidal_meta_content(&html, "title");
                let name = meta_title
                    .clone()
                    .or_else(|| tidal_html_title(&html))
                    .unwrap_or_else(|| "Tidal album".into());
                let cover_url = tidal_meta_content(&html, "image");
                let tracks = tidal_next_data_tracks(&html, "album", meta_title.as_deref())?;
                if tracks.is_empty() {
                    return Err("No tracks could be retrieved from this Tidal album".into());
                }
                (name, cover_url, tracks)
            };
            let tracks: Vec<_> = tracks.into_iter().take(max_tracks).collect();
            if tracks.is_empty() {
                return Err("No tracks could be retrieved from this Tidal album".into());
            }
            Ok(ImportedServicePlaylist {
                service: ImportService::Tidal,
                kind: "album".into(),
                id: link.id.clone(),
                name,
                owner: None,
                description: None,
                cover_url,
                tracks,
            })
        }
        "track" => {
            let html = tidal_fetch_html(network, "tracks", &link.id, "track", endpoints).await?;
            let metadata = extract_tidal_metadata(&html)?;
            let track = if let Some(metadata) = metadata.as_ref() {
                let value = metadata
                    .get(&link.id)
                    .ok_or_else(|| "Tidal track metadata was not found".to_string())?;
                tidal_track(value, None, Some(&link.id))
                    .ok_or_else(|| "Tidal track metadata is incomplete".to_string())?
            } else {
                let title = tidal_meta_content(&html, "title")
                    .map(|value| value.trim().to_string())
                    .filter(|value| !value.is_empty())
                    .ok_or_else(|| "Tidal track could not be recognized".to_string())?;
                let artist = tidal_meta_content(&html, "description").unwrap_or_default();
                let mut track = CanonicalTrack::new(title, split_artist_credit(&artist));
                track.source_hints.insert("tidal".into(), link.id.clone());
                track
            };
            let name = track.title.clone();
            let owner = track.artists.first().cloned();
            let cover_url = track.cover_url.clone();
            Ok(ImportedServicePlaylist {
                service: ImportService::Tidal,
                kind: "track".into(),
                id: link.id.clone(),
                name,
                owner,
                description: None,
                cover_url,
                tracks: vec![track],
            })
        }
        other => Err(format!("unsupported Tidal link kind: {other}")),
    }
}

// ---------------------------------------------------------------------------------------------
// Amazon Music
// ---------------------------------------------------------------------------------------------

fn amazon_unavailable_message(kind: &str) -> String {
    if kind == "album" {
        "Amazon Music album tracks are unavailable".into()
    } else {
        "Amazon Music playlist tracks are unavailable".into()
    }
}

fn amazon_marketplace_territory(host: &str) -> Option<String> {
    AMAZON_MARKETPLACES
        .iter()
        .find(|(marketplace, _)| *marketplace == host)
        .map(|(_, territory)| (*territory).to_string())
}

async fn amazon_fetch_embed(
    network: &NetworkClient,
    parsed: &AmazonParsed,
    territory: Option<&str>,
    endpoints: &ServiceEndpoints,
) -> Result<Option<String>, String> {
    let base = match &endpoints.amazon_web_override {
        Some(base) => base.trim_end_matches('/').to_string(),
        None => format!("https://{}", parsed.host),
    };
    let mut url = url::Url::parse(&format!("{base}/embed/{}", parsed.id))
        .map_err(|_| "invalid Amazon Music embed URL".to_string())?;
    if let Some(territory) = territory {
        url.query_pairs_mut()
            .append_pair("musicTerritory", territory);
    }
    match get_text_retry(
        network,
        url.as_str(),
        &browser_headers("text/html"),
        MAX_AMAZON_RESPONSE_BYTES,
        endpoints,
    )
    .await
    {
        Ok(body) => Ok(Some(body)),
        Err(FetchError::Status(code)) if !matches!(code, 408 | 429 | 500 | 502 | 503 | 504) => {
            Ok(None)
        }
        Err(error) => Err(format!(
            "Amazon Music embed request failed: {}",
            error.describe()
        )),
    }
}

fn amazon_regex_text_in(pattern: &Regex, html: &str) -> Option<String> {
    let captures = pattern.captures(html)?;
    let value = html_unescape(&captures[1]).trim().to_string();
    if value.is_empty() {
        None
    } else {
        Some(value)
    }
}

fn amazon_without_rating(title: &str) -> String {
    static RATING_RE: OnceLock<Regex> = OnceLock::new();
    let rating_re = RATING_RE.get_or_init(|| {
        Regex::new(r"(?i)\s*\[(Explicit|Clean)\]\s*$").expect("valid amazon rating regex")
    });
    if let Some(matched) = rating_re.find(title) {
        let stripped = &title[..matched.start()];
        if stripped.is_empty() {
            title.to_string()
        } else {
            stripped.to_string()
        }
    } else {
        title.to_string()
    }
}

fn amazon_rating(title: &str) -> Option<String> {
    static RATING_RE: OnceLock<Regex> = OnceLock::new();
    let rating_re = RATING_RE.get_or_init(|| {
        Regex::new(r"(?i)\s*\[(Explicit|Clean)\]\s*$").expect("valid amazon rating regex")
    });
    rating_re
        .captures(title)
        .and_then(|captures| captures.get(1))
        .map(|matched| matched.as_str().to_string())
}

async fn import_amazon(
    network: &NetworkClient,
    input: &str,
    link: &ServiceLink,
    max_tracks: usize,
    endpoints: &ServiceEndpoints,
) -> Result<ImportedServicePlaylist, String> {
    let parsed = parse_amazon_link(input).ok_or_else(|| "invalid Amazon Music link".to_string())?;
    let territories: Vec<Option<String>> = if parsed.curated_playlist {
        let mut list = Vec::new();
        for candidate in [
            parsed.territory.clone(),
            amazon_marketplace_territory(&parsed.host),
        ]
        .into_iter()
        .flatten()
        {
            let upper = candidate.to_ascii_uppercase();
            if !upper.is_empty() && !list.contains(&upper) {
                list.push(upper);
            }
        }
        list.into_iter().map(Some).collect()
    } else {
        vec![None]
    };
    let mut found = None;
    if territories.is_empty() {
        found = amazon_fetch_embed(network, &parsed, None, endpoints).await?;
    } else {
        for territory in &territories {
            if let Some(html) =
                amazon_fetch_embed(network, &parsed, territory.as_deref(), endpoints).await?
            {
                found = Some(html);
                break;
            }
        }
    }
    let html = found.ok_or_else(|| amazon_unavailable_message(&parsed.kind))?;
    static ITEM_RE: OnceLock<Regex> = OnceLock::new();
    let item_re = ITEM_RE.get_or_init(|| {
        Regex::new(r#"(?s)<li\b[^>]*\bclass="trackItem\b.*?</li>"#)
            .expect("valid amazon track item regex")
    });
    static TOTAL_RE: OnceLock<Regex> = OnceLock::new();
    let total_re = TOTAL_RE
        .get_or_init(|| Regex::new(r#"\baria-setsize="(\d+)""#).expect("valid amazon total regex"));
    let items: Vec<_> = item_re
        .find_iter(&html)
        .map(|matched| matched.as_str())
        .collect();
    let total = items
        .first()
        .and_then(|item| total_re.captures(item))
        .and_then(|captures| captures[1].parse::<usize>().ok())
        .ok_or_else(|| amazon_unavailable_message(&parsed.kind))?;
    if total > MAX_IMPORT_TRACKS {
        return Err("Amazon Music playlist contains too many tracks".into());
    }
    if items.len() != total {
        return Err(format!(
            "Amazon Music embed is incomplete: expected {total} tracks, found {}",
            items.len()
        ));
    }
    static TITLE_RE: OnceLock<Regex> = OnceLock::new();
    let title_re = TITLE_RE.get_or_init(|| {
        Regex::new(r#"(?s)class="trackListTitle\b[^>]*>\s*<a\b[^>]*>([^<]*)</a>"#)
            .expect("valid amazon track title regex")
    });
    static ARTIST_RE: OnceLock<Regex> = OnceLock::new();
    let artist_re = ARTIST_RE.get_or_init(|| {
        Regex::new(r#"(?s)class="trackListArtist\b[^>]*>\s*<a\b[^>]*>([^<]*)</a>"#)
            .expect("valid amazon track artist regex")
    });
    static CONTENT_TITLE_RE: OnceLock<Regex> = OnceLock::new();
    let content_title_re = CONTENT_TITLE_RE.get_or_init(|| {
        Regex::new(r#"(?is)<a\b[^>]*\bid="contentTitle"[^>]*>([^<]*)</a>"#)
            .expect("valid amazon content title regex")
    });
    static COVER_RE: OnceLock<Regex> = OnceLock::new();
    let cover_re = COVER_RE.get_or_init(|| {
        Regex::new(r#"(?is)<img\b[^>]*\bsrc="([^"]+)"[^>]*\balt="Cover Art""#)
            .expect("valid amazon cover regex")
    });
    static LI_ATTRS_RE: OnceLock<Regex> = OnceLock::new();
    let li_attrs_re = LI_ATTRS_RE
        .get_or_init(|| Regex::new(r"(?is)<li\b([^>]*)>").expect("valid amazon li attrs regex"));
    let is_album = parsed.kind == "album";
    let raw_name = amazon_regex_text_in(content_title_re, &html);
    let cover_url = amazon_regex_text_in(cover_re, &html);
    let mut tracks = Vec::new();
    for item in &items {
        if tracks.len() >= max_tracks {
            break;
        }
        let title = amazon_regex_text_in(title_re, item)
            .ok_or_else(|| "Amazon Music embed is incomplete".to_string())?;
        let artist = amazon_regex_text_in(artist_re, item).unwrap_or_default();
        let rating = amazon_rating(&title);
        let mut track = CanonicalTrack::new(amazon_without_rating(&title), {
            if artist.is_empty() {
                Vec::new()
            } else {
                vec![artist]
            }
        });
        track.album = if is_album {
            raw_name.as_deref().map(amazon_without_rating)
        } else {
            None
        };
        track.is_explicit = rating
            .as_deref()
            .is_some_and(|label| label.eq_ignore_ascii_case("Explicit"));
        track.has_clean_version = rating
            .as_deref()
            .is_some_and(|label| label.eq_ignore_ascii_case("Clean"));
        if let Some(attributes) = li_attrs_re
            .captures(item)
            .and_then(|captures| captures.get(1))
        {
            let attributes = attributes.as_str();
            if let Some(id) = tidal_attr_value(attributes, "data-asin")
                .or_else(|| tidal_attr_value(attributes, "data-track-id"))
                .map(|id| id.trim().to_string())
                .filter(|id| !id.is_empty())
            {
                track.source_hints.insert("amazon".into(), id);
            }
        }
        tracks.push(track);
    }
    if tracks.is_empty() {
        return Err(format!(
            "No tracks found in this Amazon Music {}",
            parsed.kind
        ));
    }
    let name = raw_name.unwrap_or_else(|| match parsed.kind.as_str() {
        "album" => "Amazon Music album".into(),
        "track" => "Amazon Music track".into(),
        _ => "Amazon Music playlist".into(),
    });
    let _ = link;
    Ok(ImportedServicePlaylist {
        service: ImportService::AmazonMusic,
        kind: parsed.kind,
        id: parsed.id,
        name,
        owner: None,
        description: None,
        cover_url,
        tracks,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::test_http::{network_client, MockResponse, MockServer};
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;

    const TIDAL_ALBUM_HTML: &str =
        include_str!("../tests/fixtures/import/tidal/album-1550545.html");
    const TIDAL_PLAYLIST_HTML: &str =
        include_str!("../tests/fixtures/import/tidal/playlist-avicii.html");
    const TIDAL_TRACK_HTML: &str =
        include_str!("../tests/fixtures/import/tidal/track-112126943.html");
    const AMAZON_EMBED: &str = include_str!("../tests/fixtures/import/amazon_embed.html");
    const SPOTIFY_EMBED: &str = include_str!("../tests/fixtures/import/spotify_embed.html");
    const APPLE_PLAYLIST_META: &str =
        include_str!("../tests/fixtures/import/apple_playlist_meta.json");
    const APPLE_PLAYLIST_PAGE1: &str =
        include_str!("../tests/fixtures/import/apple_playlist_tracks_page1.json");
    const APPLE_PLAYLIST_PAGE2: &str =
        include_str!("../tests/fixtures/import/apple_playlist_tracks_page2.json");
    const APPLE_ALBUM_META: &str = include_str!("../tests/fixtures/import/apple_album.json");
    const APPLE_ALBUM_PAGE2: &str = include_str!("../tests/fixtures/import/apple_album_page2.json");
    const APPLE_JWT: &str = "eyJaaaaaaaaaaaaaaaaaaaaaaaa.eyJleHAiOjQxMDAwMDAwMDAwfQ.sig";

    fn mock_endpoints(base: &str) -> ServiceEndpoints {
        ServiceEndpoints {
            deezer_api: base.to_string(),
            deezer_web: base.to_string(),
            deezer_page_link: base.to_string(),
            spotify_web: base.to_string(),
            spotify_token_url: format!("{base}/clienttoken"),
            spotify_pathfinder_url: format!("{base}/pathfinder"),
            apple_web: base.to_string(),
            apple_api: base.to_string(),
            tidal_embed: base.to_string(),
            amazon_web_override: Some(base.to_string()),
        }
    }

    fn deezer_playlist_body() -> &'static str {
        r#"{
            "title": "Playlist",
            "nb_tracks": 2,
            "creator": {"name": "Owner"},
            "description": "Desc",
            "picture_xl": "https://cdn.example/cover.jpg",
            "tracks": {
                "data": [{
                    "id": 3135556,
                    "title": "First",
                    "album": {"title": "Record"},
                    "duration": 212,
                    "artist": {"name": "Mira"},
                    "contributors": [
                        {"name": "Rio", "role": "Featured"},
                        {"name": "Mira", "role": "Main"},
                        {"name": "Writer", "role": "Composer"},
                        {"name": " rio "},
                        null,
                        {"name": " "},
                        {"name": "Sol"}
                    ]
                }],
                "next": "/playlist/123/tracks?index=1"
            }
        }"#
    }

    #[test]
    fn detects_links_for_all_services_and_forms() {
        let spotify = detect_service_link(
            "https://open.spotify.com/intl-it/playlist/37i9dQZF1DXbTxeAdrVG2l?si=abc",
        )
        .unwrap();
        assert_eq!(spotify.service, ImportService::Spotify);
        assert_eq!(spotify.kind, "playlist");
        assert_eq!(spotify.id, "37i9dQZF1DXbTxeAdrVG2l");
        assert_eq!(spotify.storefront, None);

        let spotify_album =
            detect_service_link("https://open.spotify.com/album/4m2880jivSbbyEGAKfITCa").unwrap();
        assert_eq!(spotify_album.kind, "album");
        assert_eq!(spotify_album.id, "4m2880jivSbbyEGAKfITCa");
        let spotify_track =
            detect_service_link("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC").unwrap();
        assert_eq!(spotify_track.kind, "track");
        let spotify_uri = detect_service_link("spotify:album:4m2880jivSbbyEGAKfITCa").unwrap();
        assert_eq!(spotify_uri.kind, "album");
        let spotify_bare = detect_service_link("37i9dQZF1DXbTxeAdrVG2l").unwrap();
        assert_eq!(spotify_bare.kind, "playlist");
        assert_eq!(spotify_bare.id, "37i9dQZF1DXbTxeAdrVG2l");
        assert!(detect_service_link("https://music.youtube.com/playlist?list=PL1").is_none());
        assert!(detect_service_link("Some random song list").is_none());

        let apple = detect_service_link(
            "https://music.apple.com/gb/playlist/test/pl.f4d106fed2bd41149aaacabb233eb5eb",
        )
        .unwrap();
        assert_eq!(apple.service, ImportService::AppleMusic);
        assert_eq!(apple.kind, "playlist");
        assert_eq!(apple.id, "pl.f4d106fed2bd41149aaacabb233eb5eb");
        assert_eq!(apple.storefront.as_deref(), Some("gb"));
        let apple_bare = detect_service_link("pl.f4d106fed2bd41149aaacabb233eb5eb").unwrap();
        assert_eq!(apple_bare.kind, "playlist");
        assert_eq!(apple_bare.storefront, None);
        let apple_album_track =
            detect_service_link("https://music.apple.com/us/album/discovery/1550545?i=1550546")
                .unwrap();
        assert_eq!(apple_album_track.kind, "track");
        assert_eq!(apple_album_track.id, "1550546");
        assert_eq!(apple_album_track.storefront.as_deref(), Some("us"));
        let apple_album =
            detect_service_link("https://music.apple.com/us/album/discovery/1550545").unwrap();
        assert_eq!(apple_album.kind, "album");
        assert_eq!(apple_album.id, "1550545");
        let apple_song =
            detect_service_link("https://music.apple.com/us/song/example/12345").unwrap();
        assert_eq!(apple_song.kind, "track");
        assert_eq!(apple_song.id, "12345");

        let deezer = detect_service_link("https://www.deezer.com/fr/playlist/3155776842").unwrap();
        assert_eq!(deezer.service, ImportService::Deezer);
        assert_eq!(deezer.kind, "playlist");
        assert_eq!(deezer.id, "3155776842");
        let deezer_track = detect_service_link("https://www.deezer.com/track/3135556").unwrap();
        assert_eq!(deezer_track.kind, "track");
        let deezer_short = detect_service_link("https://deezer.page.link/abc123").unwrap();
        assert_eq!(deezer_short.service, ImportService::Deezer);
        assert_eq!(deezer_short.kind, "redirect");
        assert_eq!(deezer_short.id, "https://deezer.page.link/abc123");
        let deezer_bare = detect_service_link("3155776842").unwrap();
        assert_eq!(deezer_bare.service, ImportService::Deezer);
        assert_eq!(deezer_bare.kind, "playlist");

        let tidal_playlist = detect_service_link(
            "https://listen.tidal.com/playlist/72d9ce98-87ae-4eea-b470-b72b2f543db0",
        )
        .unwrap();
        assert_eq!(tidal_playlist.service, ImportService::Tidal);
        assert_eq!(tidal_playlist.kind, "playlist");
        let tidal_album = detect_service_link("https://tidal.com/browse/album/1550545").unwrap();
        assert_eq!(tidal_album.kind, "album");
        assert_eq!(tidal_album.id, "1550545");
        let tidal_track = detect_service_link("https://tidal.com/track/112126943").unwrap();
        assert_eq!(tidal_track.kind, "track");
        assert!(detect_service_link("https://tidal.com/album/not-a-number").is_none());

        let amazon_user = detect_service_link(
            "https://music.amazon.com/user-playlists/c7620e5f5d2a45b69af35dff06e3ef4dc2a0",
        )
        .unwrap();
        assert_eq!(amazon_user.service, ImportService::AmazonMusic);
        assert_eq!(amazon_user.kind, "playlist");
        assert_eq!(amazon_user.id, "c7620e5f5d2a45b69af35dff06e3ef4dc2a0");
        let amazon_curated =
            detect_service_link("https://music.amazon.de/playlists/B0DH4YKZRJ?musicTerritory=US")
                .unwrap();
        assert_eq!(amazon_curated.kind, "playlist");
        assert_eq!(amazon_curated.id, "B0DH4YKZRJ");
        let amazon_album =
            detect_service_link("https://music.amazon.com/albums/B0025ZS3YS").unwrap();
        assert_eq!(amazon_album.kind, "album");
        let amazon_bare = detect_service_link("B0025ZS3YS").unwrap();
        assert_eq!(amazon_bare.service, ImportService::AmazonMusic);
        assert_eq!(amazon_bare.kind, "album");
        let amazon_track =
            detect_service_link("https://music.amazon.com/tracks/B0TRACK1234").unwrap();
        assert_eq!(amazon_track.kind, "track");
        assert!(
            detect_service_link("https://music.amazon.com.evil.test/albums/B0025ZS3YS").is_none()
        );
        assert!(detect_service_link("https://www.deezer.com.evil.test/playlist/123").is_none());
        assert!(detect_service_link("https://notdeezer.com/fr/playlist/123").is_none());
        assert!(detect_service_link("https://notspotify.com/playlist/abc").is_none());
        assert!(detect_service_link("https://notmusic.apple.com/us/playlist/x/pl.abc").is_none());
        assert!(detect_service_link("https://nottidal.com/track/123").is_none());
    }

    #[test]
    fn serde_names_and_empty_input_errors_are_stable() {
        assert_eq!(
            serde_json::to_string(&ImportService::AppleMusic).unwrap(),
            "\"apple_music\""
        );
        assert_eq!(
            serde_json::to_string(&ImportService::AmazonMusic).unwrap(),
            "\"amazon_music\""
        );
        assert_eq!(ImportService::AppleMusic.hint_key(), "apple");
        assert_eq!(ImportService::Deezer.hint_key(), "deezer");
        assert!(detect_service_link("   ").is_none());
    }

    #[tokio::test]
    async fn deezer_playlist_paginates_and_maps_credits() {
        let server = MockServer::start(|request| match request.path.as_str() {
            "/playlist/123" => MockResponse::json(200, deezer_playlist_body()),
            "/playlist/123/tracks" => {
                assert_eq!(request.query_param("index").as_deref(), Some("1"));
                MockResponse::json(
                    200,
                    r#"{"data":[{"id":456,"title":"Second","artist":null,"album":null,"duration":0}],"next":null}"#,
                )
            }
            _ => MockResponse::json(404, "{}"),
        })
        .await;
        let result = import_service_playlist_with_endpoints(
            &network_client(),
            "https://www.deezer.com/playlist/123",
            100,
            &mock_endpoints(&server.base_url()),
        )
        .await
        .unwrap();
        assert_eq!(result.service, ImportService::Deezer);
        assert_eq!(result.kind, "playlist");
        assert_eq!(result.id, "123");
        assert_eq!(result.name, "Playlist");
        assert_eq!(result.owner.as_deref(), Some("Owner"));
        assert_eq!(result.description.as_deref(), Some("Desc"));
        assert_eq!(
            result.cover_url.as_deref(),
            Some("https://cdn.example/cover.jpg")
        );
        assert_eq!(result.tracks.len(), 2);
        assert_eq!(result.tracks[0].title, "First");
        assert_eq!(result.tracks[0].artists, vec!["Mira", "Rio", "Sol"]);
        assert_eq!(result.tracks[0].album.as_deref(), Some("Record"));
        assert_eq!(result.tracks[0].duration_ms, 212_000);
        assert_eq!(result.tracks[0].source_hints["deezer"], "3135556");
        assert_eq!(result.tracks[1].title, "Second");
        assert!(result.tracks[1].artists.is_empty());
        assert!(result.tracks[1].album.is_none());
        assert_eq!(result.tracks[1].source_hints["deezer"], "456");
        assert_eq!(server.requests().len(), 2);
    }

    #[tokio::test]
    async fn deezer_album_pages_artist_fallbacks_and_rejects_bad_continuations() {
        let album_preview = r#"{"title":"Album","artist":{"name":"Album artist"},"nb_tracks":2,"cover_xl":"https://cdn.example/album.jpg","tracks":{"data":[{"title":"Preview only"}]}}"#;
        let album_page1 = r#"{"data":[{"title":"First","artist":null,"contributors":[{"name":"Guest","role":"Featured"},{"name":"Track artist","role":"Main"}]}],"total":2,"next":"/album/123/tracks?index=1"}"#;
        let album_page2 = r#"{"data":[{"title":"Second"}],"total":2,"next":null}"#;
        let server = MockServer::start(move |request| match request.path.as_str() {
            "/album/123" => MockResponse::json(200, album_preview),
            "/album/123/tracks" if request.query_param("index").is_some() => {
                MockResponse::json(200, album_page2)
            }
            "/album/123/tracks" => MockResponse::json(200, album_page1),
            _ => MockResponse::json(404, "{}"),
        })
        .await;
        let result = import_service_playlist_with_endpoints(
            &network_client(),
            "https://www.deezer.com/album/123",
            100,
            &mock_endpoints(&server.base_url()),
        )
        .await
        .unwrap();
        assert_eq!(result.kind, "album");
        assert_eq!(result.name, "Album");
        assert_eq!(result.owner.as_deref(), Some("Album artist"));
        assert_eq!(
            result.cover_url.as_deref(),
            Some("https://cdn.example/album.jpg")
        );
        assert_eq!(result.tracks.len(), 2);
        assert_eq!(result.tracks[0].title, "First");
        assert_eq!(result.tracks[0].artists, vec!["Track artist", "Guest"]);
        assert_eq!(result.tracks[0].album.as_deref(), Some("Album"));
        assert_eq!(result.tracks[1].title, "Second");
        assert_eq!(result.tracks[1].artists, vec!["Album artist"]);
        assert_eq!(result.tracks[1].album.as_deref(), Some("Album"));
        assert_eq!(server.requests().len(), 3);

        let failing = MockServer::start(move |request| match request.path.as_str() {
            "/album/123" => MockResponse::json(200, album_preview),
            "/album/123/tracks" if request.query_param("index").is_some() => {
                MockResponse::json(503, "{}")
            }
            "/album/123/tracks" => MockResponse::json(200, album_page1),
            _ => MockResponse::json(404, "{}"),
        })
        .await;
        let err = import_service_playlist_with_endpoints(
            &network_client(),
            "https://www.deezer.com/album/123",
            100,
            &mock_endpoints(&failing.base_url()),
        )
        .await
        .unwrap_err();
        assert!(err.contains("continuation"), "{err}");

        let evil = MockServer::start(move |request| match request.path.as_str() {
            "/album/123" => MockResponse::json(200, album_preview),
            "/album/123/tracks" => MockResponse::json(
                200,
                r#"{"data":[{"title":"First"}],"total":2,"next":"https://example.com/tracks"}"#,
            ),
            _ => MockResponse::json(404, "{}"),
        })
        .await;
        let err = import_service_playlist_with_endpoints(
            &network_client(),
            "https://www.deezer.com/album/123",
            100,
            &mock_endpoints(&evil.base_url()),
        )
        .await
        .unwrap_err();
        assert!(err.contains("unexpected continuation host"), "{err}");
        assert_eq!(evil.requests().len(), 2);
    }

    #[tokio::test]
    async fn deezer_limit_truncates_and_short_links_redirect() {
        let server = MockServer::start(|request| match request.path.as_str() {
            "/abc123" => MockResponse::redirect("/playlist/123"),
            "/playlist/123" => MockResponse::json(200, deezer_playlist_body()),
            "/playlist/123/tracks" => MockResponse::json(
                200,
                r#"{"data":[{"id":456,"title":"Second","artist":null,"album":null,"duration":0}],"next":null}"#,
            ),
            _ => MockResponse::json(404, "{}"),
        })
        .await;
        let endpoints = mock_endpoints(&server.base_url());
        let full = import_service_playlist_with_endpoints(
            &network_client(),
            "https://deezer.page.link/abc123",
            100,
            &endpoints,
        )
        .await
        .unwrap();
        assert_eq!(full.id, "123");
        assert_eq!(full.tracks.len(), 2);
        let paths: Vec<_> = server
            .requests()
            .into_iter()
            .map(|request| request.path)
            .collect();
        assert_eq!(
            paths,
            vec![
                "/abc123",
                "/playlist/123",
                "/playlist/123",
                "/playlist/123/tracks"
            ]
        );

        let limited =
            import_service_playlist_with_endpoints(&network_client(), "123", 1, &endpoints)
                .await
                .unwrap();
        assert_eq!(limited.tracks.len(), 1);
        assert_eq!(limited.tracks[0].title, "First");
    }

    #[tokio::test]
    async fn spotify_embed_parses_playlist_and_limit() {
        let server = MockServer::start(|request| {
            assert_eq!(request.path, "/embed/playlist/test123456789012345678");
            assert!(request.header("user-agent").is_some());
            assert_eq!(request.header("accept"), Some("text/html"));
            MockResponse::html(SPOTIFY_EMBED)
        })
        .await;
        let endpoints = mock_endpoints(&server.base_url());
        let result = import_service_playlist_with_endpoints(
            &network_client(),
            "https://open.spotify.com/playlist/test123456789012345678",
            100,
            &endpoints,
        )
        .await
        .unwrap();
        assert_eq!(result.service, ImportService::Spotify);
        assert_eq!(result.kind, "playlist");
        assert_eq!(result.name, "Test Playlist");
        assert_eq!(result.owner.as_deref(), Some("Owner"));
        assert_eq!(
            result.description.as_deref(),
            Some("Embedded test playlist")
        );
        assert_eq!(
            result.cover_url.as_deref(),
            Some("https://i.scdn.co/image/cover")
        );
        assert_eq!(result.tracks.len(), 2);
        assert_eq!(result.tracks[0].title, "Track 1");
        assert_eq!(result.tracks[0].artists, vec!["Artist 1"]);
        assert_eq!(result.tracks[0].duration_ms, 180_500);
        assert!(result.tracks[0].is_explicit);
        assert_eq!(
            result.tracks[0].source_hints["spotify"],
            "track00000000000000001"
        );
        assert_eq!(result.tracks[1].title, "Track 2");
        assert_eq!(result.tracks[1].duration_ms, 210_000);
        assert!(result.tracks[1].is_explicit);

        let limited = import_service_playlist_with_endpoints(
            &network_client(),
            "https://open.spotify.com/playlist/test123456789012345678",
            1,
            &endpoints,
        )
        .await
        .unwrap();
        assert_eq!(limited.tracks.len(), 1);
    }

    #[test]
    fn spotify_embed_skips_null_and_blank_tracks() {
        let entity = json!({
            "type": "playlist",
            "name": null,
            "title": "Actual playlist",
            "trackList": [
                {"title": null, "subtitle": "Artist"},
                {"subtitle": "Artist"},
                {"title": "   ", "subtitle": "Artist"},
                {"title": "Real track", "subtitle": null, "album": {"name": "Source album"}, "duration": 180500},
                {"title": "null", "subtitle": "null", "album": {"name": null}, "duration": {"totalMilliseconds": []}}
            ]
        });
        let html = format!(
            r#"<html><body><script id="__NEXT_DATA__" type="application/json">{}</script></body></html>"#,
            json!({"props": {"pageProps": {"state": {"data": {"entity": entity}}}}})
        );
        let next = parse_spotify_next_data(&html).unwrap();
        let state = spotify_embed_state(&next).unwrap();
        let entity = state.pointer("/data/entity").unwrap();
        let tracks: Vec<_> = entity
            .get("trackList")
            .and_then(Value::as_array)
            .unwrap()
            .iter()
            .filter_map(|item| spotify_embed_track(item, None))
            .collect();
        assert_eq!(
            tracks
                .iter()
                .map(|track| track.title.as_str())
                .collect::<Vec<_>>(),
            vec!["Real track", "null"]
        );
        assert!(tracks[0].artists.is_empty());
        assert_eq!(tracks[0].album.as_deref(), Some("Source album"));
        assert_eq!(tracks[0].duration_ms, 180_500);
        assert_eq!(tracks[1].artists, vec!["null"]);
        assert!(tracks[1].album.is_none());
        assert_eq!(tracks[1].duration_ms, 0);

        let album_entity = json!({
            "type": "album",
            "name": null,
            "title": "Source album",
            "trackList": [{"title": "Track 1", "subtitle": "Artist 1"}]
        });
        let album_html = format!(
            r#"<script id="__NEXT_DATA__">{}</script>"#,
            json!({"props": {"pageProps": {"state": {"data": {"entity": album_entity}}}}})
        );
        let album_next = parse_spotify_next_data(&album_html).unwrap();
        let album_state = spotify_embed_state(&album_next).unwrap();
        let album_track = spotify_embed_track(
            album_state.pointer("/data/entity/trackList/0").unwrap(),
            Some("Source album"),
        )
        .unwrap();
        assert_eq!(album_track.album.as_deref(), Some("Source album"));
        assert_eq!(album_track.artists, vec!["Artist 1"]);
    }

    fn spotify_embed_with_tracks(track_count: usize, access_token: bool) -> String {
        let tracks: Vec<Value> = (1..=track_count)
            .map(|index| json!({"title": format!("Track {index}"), "subtitle": format!("Artist {index}")}))
            .collect();
        let state = if access_token {
            json!({
                "settings": {"session": {"accessToken": "mock-access-token", "accessTokenExpirationTimestampMs": 9999999999999u64}},
                "data": {"entity": {"type": "playlist", "name": "Test Playlist", "trackList": tracks}}
            })
        } else {
            json!({
                "data": {"entity": {"type": "playlist", "name": "Test Playlist", "trackList": tracks}}
            })
        };
        format!(
            r#"<html><body><script id="__NEXT_DATA__" type="application/json">{}</script></body></html>"#,
            json!({"props": {"pageProps": {"state": state}}})
        )
    }

    #[tokio::test]
    async fn spotify_pathfinder_paginates_retries_rate_limit_and_skips_unavailable() {
        let html = spotify_embed_with_tracks(100, true);
        let pathfinder_calls = Arc::new(AtomicUsize::new(0));
        let calls_for_handler = pathfinder_calls.clone();
        let token_requests = Arc::new(AtomicUsize::new(0));
        let token_for_handler = token_requests.clone();
        let items = vec![
            Value::Null,
            json!("removed"),
            json!({"itemV2": null}),
            json!({"track": {"data": {
                "name": "Track 101",
                "uri": "spotify:track:aaaaaaaaaaaaaaaaaaaaaa",
                "artists": {"items": [{"profile": {"name": "Artist 101"}}]},
                "albumOfTrack": {"name": "Record"},
                "duration": {"totalMilliseconds": 203456}
            }}}),
            json!({"name": "Track 102",
                "artists": {"items": [{"profile": {"name": "Artist 102"}}]},
                "albumOfTrack": null,
                "duration": -5000}),
            json!({"itemV2": {"data": {
                "name": "Track 103",
                "artists": {"items": [{"profile": {"name": "Artist 103"}}]},
                "duration": null,
                "trackDuration": {"totalMilliseconds": "165000"}
            }}}),
        ];
        let pathfinder_body = json!({
            "data": {"playlistV2": {"content": {"totalCount": 103, "items": items}}}
        })
        .to_string();
        let server = MockServer::start(move |request| match request.path.as_str() {
            "/embed/playlist/test" => MockResponse::html(html.clone()),
            "/clienttoken" => {
                token_for_handler.fetch_add(1, Ordering::SeqCst);
                assert_eq!(request.method, "POST");
                assert_eq!(request.header("origin"), Some("https://open.spotify.com"));
                let body: Value = serde_json::from_str(&request.body).unwrap();
                assert_eq!(body["client_data"]["client_id"], SPOTIFY_WEB_CLIENT_ID);
                assert_eq!(body["client_data"]["client_version"], SPOTIFY_APP_VERSION);
                MockResponse::json(
                    200,
                    r#"{"granted_token":{"token":"mock-client-token","expires_after_seconds":3600}}"#,
                )
            }
            "/pathfinder" => {
                let call = calls_for_handler.fetch_add(1, Ordering::SeqCst);
                assert_eq!(request.method, "POST");
                assert_eq!(
                    request.header("authorization"),
                    Some("Bearer mock-access-token")
                );
                assert_eq!(request.header("client-token"), Some("mock-client-token"));
                assert_eq!(request.header("app-platform"), Some("WebPlayer"));
                assert_eq!(request.header("spotify-app-version"), Some(SPOTIFY_APP_VERSION));
                let body: Value = serde_json::from_str(&request.body).unwrap();
                assert_eq!(body["operationName"], "fetchPlaylistContents");
                assert_eq!(body["variables"]["uri"], "spotify:playlist:test");
                assert_eq!(body["variables"]["offset"], 100);
                assert_eq!(body["variables"]["limit"], 50);
                assert_eq!(
                    body["extensions"]["persistedQuery"]["sha256Hash"],
                    SPOTIFY_PLAYLIST_CONTENTS_HASH
                );
                if call == 0 {
                    MockResponse::json(429, "{}").with_header("Retry-After", "1")
                } else {
                    MockResponse::json(200, pathfinder_body.clone())
                }
            }
            _ => MockResponse::json(404, "{}"),
        })
        .await;
        let result = import_service_playlist_with_endpoints(
            &network_client(),
            "spotify:playlist:test",
            1000,
            &mock_endpoints(&server.base_url()),
        )
        .await
        .unwrap();
        assert_eq!(result.tracks.len(), 103);
        assert_eq!(result.tracks[0].title, "Track 1");
        assert_eq!(result.tracks[99].title, "Track 100");
        let tail = &result.tracks[100..];
        assert_eq!(
            tail.iter()
                .map(|track| track.title.as_str())
                .collect::<Vec<_>>(),
            vec!["Track 101", "Track 102", "Track 103"]
        );
        assert_eq!(tail[0].artists, vec!["Artist 101"]);
        assert_eq!(tail[0].album.as_deref(), Some("Record"));
        assert_eq!(tail[0].duration_ms, 203_456);
        assert_eq!(tail[0].source_hints["spotify"], "aaaaaaaaaaaaaaaaaaaaaa");
        assert!(tail[1].album.is_none());
        assert_eq!(tail[1].duration_ms, 0);
        assert_eq!(tail[2].duration_ms, 165_000);
        assert_eq!(pathfinder_calls.load(Ordering::SeqCst), 2);
        assert_eq!(token_requests.load(Ordering::SeqCst), 1);
    }

    #[tokio::test]
    async fn spotify_large_playlist_requires_token_and_reports_truncated_pages() {
        let no_token_html = spotify_embed_with_tracks(100, false);
        let no_token = MockServer::start(move |_| MockResponse::html(no_token_html.clone())).await;
        let err = import_service_playlist_with_endpoints(
            &network_client(),
            "spotify:playlist:test",
            1000,
            &mock_endpoints(&no_token.base_url()),
        )
        .await
        .unwrap_err();
        assert!(err.contains("access token"), "{err}");

        let html = spotify_embed_with_tracks(100, true);
        let truncated = MockServer::start(move |request| match request.path.as_str() {
            "/embed/playlist/test" => MockResponse::html(html.clone()),
            "/clienttoken" => MockResponse::json(
                200,
                r#"{"granted_token":{"token":"mock-client-token","expires_after_seconds":3600}}"#,
            ),
            "/pathfinder" => MockResponse::json(200, "{}"),
            _ => MockResponse::json(404, "{}"),
        })
        .await;
        let err = import_service_playlist_with_endpoints(
            &network_client(),
            "spotify:playlist:test",
            1000,
            &mock_endpoints(&truncated.base_url()),
        )
        .await
        .unwrap_err();
        assert!(err.contains("incomplete"), "{err}");
    }

    #[tokio::test]
    async fn apple_playlist_paginates_with_dev_token_and_upgrades_artwork() {
        let server = MockServer::start(move |request| match request.path.as_str() {
            "/browse" => MockResponse::html(r#"<script src="/assets/index.js"></script>"#),
            "/assets/index.js" => MockResponse::text(200, "application/javascript", APPLE_JWT),
            "/v1/catalog/gb/playlists/pl.test" => MockResponse::json(200, APPLE_PLAYLIST_META),
            "/v1/catalog/gb/playlists/pl.test/tracks" => {
                if request.query_param("offset").as_deref() == Some("1") {
                    MockResponse::json(200, APPLE_PLAYLIST_PAGE2)
                } else {
                    assert_eq!(request.query_param("limit").as_deref(), Some("100"));
                    assert!(request
                        .header("authorization")
                        .is_some_and(|value| value.starts_with("Bearer eyJ")));
                    MockResponse::json(200, APPLE_PLAYLIST_PAGE1)
                }
            }
            _ => MockResponse::json(404, "{}"),
        })
        .await;
        let result = import_service_playlist_with_endpoints(
            &network_client(),
            "https://music.apple.com/gb/playlist/test/pl.test",
            100,
            &mock_endpoints(&server.base_url()),
        )
        .await
        .unwrap();
        assert_eq!(result.service, ImportService::AppleMusic);
        assert_eq!(result.kind, "playlist");
        assert_eq!(result.name, "Test Playlist");
        assert_eq!(result.owner.as_deref(), Some("Apple Music"));
        assert_eq!(result.description.as_deref(), Some("Curated test playlist"));
        assert_eq!(
            result.cover_url.as_deref(),
            Some("https://is1-ssl.mzstatic.com/image/thumb/playlist/1000x1000bb.jpg")
        );
        assert_eq!(result.tracks.len(), 2);
        assert_eq!(result.tracks[0].title, "First");
        assert_eq!(result.tracks[0].artists, vec!["Artist"]);
        assert_eq!(result.tracks[0].album.as_deref(), Some("Record"));
        assert_eq!(result.tracks[0].duration_ms, 201_500);
        assert!(result.tracks[0].is_explicit);
        assert_eq!(result.tracks[0].isrc.as_deref(), Some("USRC17607839"));
        assert_eq!(
            result.tracks[0].cover_url.as_deref(),
            Some("https://is1-ssl.mzstatic.com/image/thumb/track/600x600bb.jpg")
        );
        assert_eq!(result.tracks[0].source_hints["apple"], "first");
        assert_eq!(result.tracks[1].title, "Second");
        assert_eq!(result.tracks[1].artists, vec!["Artist"]);
        assert_eq!(result.tracks[1].duration_ms, 0);
        assert_eq!(server.requests().len(), 5);
    }

    #[tokio::test]
    async fn apple_playlist_continuation_failures_are_reported() {
        for (body, status) in [("{}", 503u16), ("{}", 200u16)] {
            let server = MockServer::start(move |request| match request.path.as_str() {
                "/browse" => MockResponse::html(r#"<script src="/assets/index.js"></script>"#),
                "/assets/index.js" => MockResponse::text(200, "application/javascript", APPLE_JWT),
                "/v1/catalog/gb/playlists/pl.test" => MockResponse::json(200, APPLE_PLAYLIST_META),
                "/v1/catalog/gb/playlists/pl.test/tracks" => {
                    if request.query_param("offset").as_deref() == Some("1") {
                        MockResponse::json(status, body)
                    } else {
                        MockResponse::json(200, APPLE_PLAYLIST_PAGE1)
                    }
                }
                _ => MockResponse::json(404, "{}"),
            })
            .await;
            let err = import_service_playlist_with_endpoints(
                &network_client(),
                "https://music.apple.com/gb/playlist/test/pl.test",
                100,
                &mock_endpoints(&server.base_url()),
            )
            .await
            .unwrap_err();
            assert!(
                err.contains("continuation") || err.contains("incomplete"),
                "{err}"
            );
        }
    }

    #[tokio::test]
    async fn apple_album_pagination_and_song_import() {
        let server = MockServer::start(move |request| match request.path.as_str() {
            "/browse" => MockResponse::html(r#"<script src="/assets/index.js"></script>"#),
            "/assets/index.js" => MockResponse::text(200, "application/javascript", APPLE_JWT),
            "/v1/catalog/gb/albums/1550545" => MockResponse::json(200, APPLE_ALBUM_META),
            "/v1/catalog/gb/albums/1550545/tracks" => {
                assert_eq!(request.query_param("offset").as_deref(), Some("1"));
                MockResponse::json(200, APPLE_ALBUM_PAGE2)
            }
            "/v1/catalog/us/songs/12345" => MockResponse::json(
                200,
                r#"{"data":[{"id":"12345","attributes":{"name":"Song Name","artistName":"Singer","albumName":"Record","durationInMillis":123000,"isrc":"USXYZ1234567","artwork":{"url":"https://example.test/{w}x{h}.jpg"}}}]}"#,
            ),
            _ => MockResponse::json(404, "{}"),
        })
        .await;
        let endpoints = mock_endpoints(&server.base_url());
        let album = import_service_playlist_with_endpoints(
            &network_client(),
            "https://music.apple.com/gb/album/discovery/1550545",
            100,
            &endpoints,
        )
        .await
        .unwrap();
        assert_eq!(album.kind, "album");
        assert_eq!(album.name, "Discovery");
        assert_eq!(album.owner.as_deref(), Some("Daft Punk"));
        assert_eq!(
            album.cover_url.as_deref(),
            Some("https://is1-ssl.mzstatic.com/image/thumb/album/1000x1000bb.jpg")
        );
        assert_eq!(album.tracks.len(), 2);
        assert_eq!(album.tracks[0].title, "One More Time");
        assert_eq!(album.tracks[0].artists, vec!["Daft Punk"]);
        assert_eq!(album.tracks[0].album.as_deref(), Some("Discovery"));
        assert_eq!(album.tracks[0].duration_ms, 320_000);
        assert_eq!(album.tracks[0].source_hints["apple"], "1550546");
        assert_eq!(album.tracks[1].title, "Aerodynamic");
        assert_eq!(album.tracks[1].duration_ms, 212_000);

        let song = import_service_playlist_with_endpoints(
            &network_client(),
            "https://music.apple.com/us/song/example/12345",
            100,
            &endpoints,
        )
        .await
        .unwrap();
        assert_eq!(song.kind, "track");
        assert_eq!(song.name, "Song Name");
        assert_eq!(song.owner.as_deref(), Some("Singer"));
        assert_eq!(song.tracks.len(), 1);
        assert_eq!(song.tracks[0].album.as_deref(), Some("Record"));
        assert_eq!(song.tracks[0].duration_ms, 123_000);
        assert_eq!(song.tracks[0].isrc.as_deref(), Some("USXYZ1234567"));
        assert_eq!(song.tracks[0].source_hints["apple"], "12345");
    }

    #[tokio::test]
    async fn apple_rejects_oversized_browse_page() {
        let oversized = " ".repeat(MAX_HTML_RESPONSE_BYTES);
        let oversized = format!("{oversized}<script src=\"/assets/index.js\"></script>");
        let server = MockServer::start(move |request| match request.path.as_str() {
            "/browse" => MockResponse::html(oversized.clone()),
            _ => MockResponse::json(200, APPLE_PLAYLIST_META),
        })
        .await;
        let err = import_service_playlist_with_endpoints(
            &network_client(),
            "https://music.apple.com/gb/playlist/test/pl.test",
            100,
            &mock_endpoints(&server.base_url()),
        )
        .await
        .unwrap_err();
        assert!(err.contains("exceeds"), "{err}");
        assert_eq!(server.requests().len(), 1);
    }

    #[tokio::test]
    async fn tidal_fixtures_import_album_playlist_and_track() {
        let album = MockServer::start(|_| MockResponse::html(TIDAL_ALBUM_HTML)).await;
        let album_result = import_service_playlist_with_endpoints(
            &network_client(),
            "https://tidal.com/album/1550545",
            100,
            &mock_endpoints(&album.base_url()),
        )
        .await
        .unwrap();
        assert_eq!(album_result.service, ImportService::Tidal);
        assert_eq!(album_result.kind, "album");
        assert_eq!(album_result.name, "Discovery");
        assert_eq!(album_result.tracks.len(), 14);
        assert_eq!(album_result.tracks[0].title, "One More Time");
        assert_eq!(album_result.tracks[0].artists, vec!["Daft Punk"]);
        assert_eq!(album_result.tracks[0].album.as_deref(), Some("Discovery"));
        assert_eq!(album_result.tracks[0].source_hints["tidal"], "1550546");
        assert!(album_result.tracks[0]
            .cover_url
            .as_deref()
            .is_some_and(|url| url.ends_with("/1280x1280.jpg")));
        assert_eq!(album_result.tracks[13].title, "Too Long");
        assert_eq!(album.requests()[0].path, "/albums/1550545");

        let playlist = MockServer::start(|_| MockResponse::html(TIDAL_PLAYLIST_HTML)).await;
        let playlist_result = import_service_playlist_with_endpoints(
            &network_client(),
            "https://tidal.com/playlist/72d9ce98-87ae-4eea-b470-b72b2f543db0",
            100,
            &mock_endpoints(&playlist.base_url()),
        )
        .await
        .unwrap();
        assert_eq!(playlist_result.kind, "playlist");
        assert_eq!(playlist_result.name, "Avicii Essentials");
        assert_eq!(playlist_result.tracks.len(), 25);
        assert_eq!(playlist_result.tracks[0].title, "Levels");
        assert_eq!(playlist_result.tracks[0].album.as_deref(), Some("Levels"));
        assert_eq!(playlist_result.tracks[24].title, "You Make Me");

        let track = MockServer::start(|_| MockResponse::html(TIDAL_TRACK_HTML)).await;
        let track_result = import_service_playlist_with_endpoints(
            &network_client(),
            "https://tidal.com/track/112126943",
            100,
            &mock_endpoints(&track.base_url()),
        )
        .await
        .unwrap();
        assert_eq!(track_result.kind, "track");
        assert_eq!(track_result.name, "Московскому мальчику");
        assert_eq!(track_result.tracks.len(), 1);
        assert_eq!(track_result.tracks[0].artists, vec!["Шура Кузнецова"]);
        assert_eq!(
            track_result.tracks[0].album.as_deref(),
            Some("Московскому мальчику (Audio from video)")
        );
        assert_eq!(track_result.tracks[0].source_hints["tidal"], "112126943");

        let limited = import_service_playlist_with_endpoints(
            &network_client(),
            "https://tidal.com/album/1550545",
            3,
            &mock_endpoints(&album.base_url()),
        )
        .await
        .unwrap();
        assert_eq!(limited.tracks.len(), 3);
    }

    #[tokio::test]
    async fn tidal_legacy_next_data_and_ordering() {
        let legacy_html = r#"<meta property="og:title" content="Legacy">
<script id="__NEXT_DATA__">{"props":{"pageProps":{"tracks":[
{"title":"Song","artists":[{"name":"Artist"},null,{"name":" Guest "}],"album":{"title":"Record"},"duration":211},
{"title":"Other","artists":[{"name":" "}],"artist":{"name":"Fallback"}}
]}}}</script>"#;
        let server = MockServer::start(move |_| MockResponse::html(legacy_html)).await;
        let result = import_service_playlist_with_endpoints(
            &network_client(),
            "https://tidal.com/album/12345",
            100,
            &mock_endpoints(&server.base_url()),
        )
        .await
        .unwrap();
        assert_eq!(result.name, "Legacy");
        assert_eq!(result.tracks.len(), 2);
        assert_eq!(result.tracks[0].title, "Song");
        assert_eq!(result.tracks[0].artists, vec!["Artist", "Guest"]);
        assert_eq!(result.tracks[0].album.as_deref(), Some("Record"));
        assert_eq!(result.tracks[0].duration_ms, 211_000);
        assert_eq!(result.tracks[1].artists, vec!["Fallback"]);

        let ordered_html = r#"<script>window.tidalMediaSessionMetadata={"1":{"title":"First","artist":"A"},"2":{"title":"Second","artist":"B"}};</script>
<h1 class="media-album"><a href="https://tidal.com/playlist/abcd">A &amp; B</a></h1>
<media-item-list><list-item product-id="2" product-type="track"></list-item><list-item product-id="1" product-type="track"></list-item><list-item product-id="2" product-type="track"></list-item></media-item-list>"#;
        let ordered = MockServer::start(move |_| MockResponse::html(ordered_html)).await;
        let result = import_service_playlist_with_endpoints(
            &network_client(),
            "https://tidal.com/playlist/abcd",
            100,
            &mock_endpoints(&ordered.base_url()),
        )
        .await
        .unwrap();
        assert_eq!(result.name, "A & B");
        assert_eq!(
            result
                .tracks
                .iter()
                .map(|track| track.title.as_str())
                .collect::<Vec<_>>(),
            vec!["Second", "First", "Second"]
        );
    }

    fn tidal_collection(ids: &[&str], metadata_ids: &[&str]) -> String {
        let metadata = metadata_ids
            .iter()
            .map(|id| format!(r#""{id}":{{"title":"Song {id}","artist":"Artist"}}"#))
            .collect::<Vec<_>>()
            .join(",");
        let rows = ids
            .iter()
            .map(|id| format!(r#"<list-item product-id="{id}" product-type="track"></list-item>"#))
            .collect::<Vec<_>>()
            .join("");
        format!(
            r#"<script>window.tidalMediaSessionMetadata={{{metadata}}};</script>
<h1 class="media-album">Collection</h1><media-item-list>{rows}</media-item-list>"#
        )
    }

    #[tokio::test]
    async fn tidal_rejects_mismatched_metadata_and_truncated_embed() {
        let variants = [
            tidal_collection(&["1", "2"], &["1"]),
            tidal_collection(&["1"], &["1", "2"]),
            tidal_collection(&["1"], &["1"]).replace("product-id=\"1\"", "product-id=\"\""),
            tidal_collection(&["1"], &["1"]).replace("</list-item>", ""),
            tidal_collection(&["1"], &["1"]).replace("\"title\":\"Song 1\"", "\"title\":null"),
            tidal_collection(&["1", "2"], &["1", "2"]).replace(
                "product-id=\"2\" product-type=\"track\"",
                "product-id=\"2\" product-type=\"video\"",
            ),
        ];
        for html in variants {
            let server = MockServer::start(move |_| MockResponse::html(html.clone())).await;
            let result = import_service_playlist_with_endpoints(
                &network_client(),
                "https://tidal.com/playlist/abcd",
                100,
                &mock_endpoints(&server.base_url()),
            )
            .await;
            assert!(result.is_err());
        }

        let fifty: Vec<String> = (1..=50).map(|id| id.to_string()).collect();
        let refs: Vec<&str> = fifty.iter().map(String::as_str).collect();
        let html = tidal_collection(&refs, &refs);
        let server = MockServer::start(move |_| MockResponse::html(html.clone())).await;
        let err = import_service_playlist_with_endpoints(
            &network_client(),
            "https://tidal.com/playlist/abcd",
            100,
            &mock_endpoints(&server.base_url()),
        )
        .await
        .unwrap_err();
        assert!(err.contains("50"), "{err}");

        let forty_nine: Vec<String> = (1..=49).map(|id| id.to_string()).collect();
        let refs: Vec<&str> = forty_nine.iter().map(String::as_str).collect();
        let html = tidal_collection(&refs, &refs);
        let server = MockServer::start(move |_| MockResponse::html(html.clone())).await;
        let result = import_service_playlist_with_endpoints(
            &network_client(),
            "https://tidal.com/playlist/abcd",
            100,
            &mock_endpoints(&server.base_url()),
        )
        .await
        .unwrap();
        assert_eq!(result.tracks.len(), 49);
    }

    #[tokio::test]
    async fn tidal_track_metadata_parser_is_strict() {
        let good = r#"<script>window.tidalMediaSessionMetadata = {
            "1":{"title":"Not this one","artist":"Other"},
            "112126943":{"title":"A \"quote\" }; { \\ end","artist":"A & B"}
        };window.doNotExecute();</script>"#;
        let server = MockServer::start(move |_| MockResponse::html(good)).await;
        let result = import_service_playlist_with_endpoints(
            &network_client(),
            "https://tidal.com/track/112126943",
            100,
            &mock_endpoints(&server.base_url()),
        )
        .await
        .unwrap();
        assert_eq!(result.tracks[0].title, "A \"quote\" }; { \\ end");
        assert_eq!(result.tracks[0].artists, vec!["A & B"]);

        for metadata in [
            "{}",
            r#"{"1":{"title":"Other"}}"#,
            r#"{"112126943":{"title":null}}"#,
            r#"{"112126943":{"title":false}}"#,
            r#"{"112126943":{"title":"  "}}"#,
            r#"{"112126943":{"title":[]}}"#,
            r#"{"112126943":{"title":"unclosed"}"#,
            "(() => dangerous())()",
        ] {
            let html = format!(
                r#"<meta property="og:title" content="Wrong fallback"><script>window.tidalMediaSessionMetadata={metadata};</script>"#
            );
            let server = MockServer::start(move |_| MockResponse::html(html.clone())).await;
            let result = import_service_playlist_with_endpoints(
                &network_client(),
                "https://tidal.com/track/112126943",
                100,
                &mock_endpoints(&server.base_url()),
            )
            .await;
            assert!(result.is_err(), "metadata {metadata}");
        }

        let legacy = r#"<meta property="og:title" content="Original"><meta property="og:description" content="Artist">"#;
        let server = MockServer::start(move |_| MockResponse::html(legacy)).await;
        let result = import_service_playlist_with_endpoints(
            &network_client(),
            "https://tidal.com/track/112126943",
            100,
            &mock_endpoints(&server.base_url()),
        )
        .await
        .unwrap();
        assert_eq!(result.tracks[0].title, "Original");
        assert_eq!(result.tracks[0].artists, vec!["Artist"]);
    }

    #[tokio::test]
    async fn amazon_user_playlist_and_album_parse_embed_html() {
        let server = MockServer::start(|_| MockResponse::html(AMAZON_EMBED)).await;
        let endpoints = mock_endpoints(&server.base_url());
        let user = import_service_playlist_with_endpoints(
            &network_client(),
            "https://music.amazon.com/user-playlists/c7620e5f5d2a45b69af35dff06e3ef4dc2a0",
            100,
            &endpoints,
        )
        .await
        .unwrap();
        assert_eq!(user.service, ImportService::AmazonMusic);
        assert_eq!(user.kind, "playlist");
        assert_eq!(user.name, "90s HITS | R&B");
        assert_eq!(
            user.cover_url.as_deref(),
            Some("https://m.media-amazon.com/images/I/cover._SY176_.jpg")
        );
        assert_eq!(user.tracks.len(), 2);
        assert_eq!(user.tracks[0].title, "No Scrubs");
        assert_eq!(user.tracks[0].artists, vec!["TLC"]);
        assert!(user.tracks[0].is_explicit);
        assert!(user.tracks[0].album.is_none());
        assert_eq!(user.tracks[0].source_hints["amazon"], "B0");
        assert_eq!(user.tracks[1].title, "Don't Let Go (Love)");
        assert_eq!(user.tracks[1].artists, vec!["En Vogue & Friends"]);
        assert!(!user.tracks[1].is_explicit);
        assert_eq!(user.tracks[1].source_hints["amazon"], "B1");
        let request = &server.requests()[0];
        assert_eq!(request.path, "/embed/c7620e5f5d2a45b69af35dff06e3ef4dc2a0");
        assert!(request.query_param("musicTerritory").is_none());

        let album = import_service_playlist_with_endpoints(
            &network_client(),
            "https://music.amazon.com/albums/B0025ZS3YS",
            1,
            &endpoints,
        )
        .await
        .unwrap();
        assert_eq!(album.kind, "album");
        assert_eq!(album.tracks.len(), 1);
        assert_eq!(album.tracks[0].album.as_deref(), Some("90s HITS | R&B"));
    }

    #[tokio::test]
    async fn amazon_curated_playlist_tries_territories_and_reports_incomplete() {
        let server = MockServer::start(|request| {
            let curated = request.path.contains("B0DH4YKZRJ");
            if curated {
                let territory = request.query_param("musicTerritory");
                if territory.as_deref() != Some("DE") {
                    MockResponse::json(404, "{}")
                } else {
                    MockResponse::html(AMAZON_EMBED)
                }
            } else {
                MockResponse::html(AMAZON_EMBED.replace("aria-setsize=\"2\"", "aria-setsize=\"3\""))
            }
        })
        .await;
        let endpoints = mock_endpoints(&server.base_url());
        let curated = import_service_playlist_with_endpoints(
            &network_client(),
            "https://music.amazon.de/playlists/B0DH4YKZRJ?musicTerritory=US",
            100,
            &endpoints,
        )
        .await
        .unwrap();
        assert_eq!(curated.tracks.len(), 2);
        let curated_requests: Vec<_> = server
            .requests()
            .into_iter()
            .map(|request| request.query_param("musicTerritory"))
            .collect();
        assert_eq!(
            curated_requests,
            vec![Some("US".to_string()), Some("DE".to_string())]
        );

        let err = import_service_playlist_with_endpoints(
            &network_client(),
            "https://music.amazon.com/albums/B0025ZS3YS",
            100,
            &endpoints,
        )
        .await
        .unwrap_err();
        assert!(err.contains("incomplete"), "{err}");

        let unavailable = MockServer::start(|_| MockResponse::json(404, "{}")).await;
        let err = import_service_playlist_with_endpoints(
            &network_client(),
            "https://music.amazon.com/albums/B0025ZS3YS",
            100,
            &mock_endpoints(&unavailable.base_url()),
        )
        .await
        .unwrap_err();
        assert!(err.contains("unavailable"), "{err}");
    }

    #[tokio::test]
    async fn malformed_pages_and_error_statuses_are_reported() {
        let failing = MockServer::start(|_| MockResponse::json(503, "{}")).await;
        let err = import_service_playlist_with_endpoints(
            &network_client(),
            "https://tidal.com/playlist/72d9ce98-87ae-4eea-b470-b72b2f543db0",
            100,
            &mock_endpoints(&failing.base_url()),
        )
        .await
        .unwrap_err();
        assert!(err.contains("not found"), "{err}");

        let malformed_metadata = MockServer::start(|_| {
            MockResponse::html("<script>window.tidalMediaSessionMetadata=oops;</script>")
        })
        .await;
        let err = import_service_playlist_with_endpoints(
            &network_client(),
            "https://tidal.com/track/112126943",
            100,
            &mock_endpoints(&malformed_metadata.base_url()),
        )
        .await
        .unwrap_err();
        assert!(err.contains("malformed"), "{err}");

        let malformed_next_data = MockServer::start(|_| {
            MockResponse::html(r#"<script id="__NEXT_DATA__">{not json}</script>"#)
        })
        .await;
        let err = import_service_playlist_with_endpoints(
            &network_client(),
            "https://tidal.com/album/12345",
            100,
            &mock_endpoints(&malformed_next_data.base_url()),
        )
        .await
        .unwrap_err();
        assert!(err.contains("malformed"), "{err}");

        let malformed_json = MockServer::start(|_| MockResponse::json(200, "{not json")).await;
        let err = import_service_playlist_with_endpoints(
            &network_client(),
            "https://www.deezer.com/album/123",
            100,
            &mock_endpoints(&malformed_json.base_url()),
        )
        .await
        .unwrap_err();
        assert!(err.contains("invalid JSON"), "{err}");
    }

    #[tokio::test]
    async fn redirects_are_validated_before_any_request_is_made() {
        // A "secret" loopback server that must never receive a request from a blocked redirect.
        let secret = MockServer::start(|_| MockResponse::json(200, "{}")).await;
        let secret_url = format!("{}/secret", secret.base_url());

        // Short link redirecting to a *different* loopback origin (another port).
        let loopback_target = secret_url.clone();
        let loopback_server =
            MockServer::start(move |_| MockResponse::redirect(loopback_target.clone())).await;
        let err = import_service_playlist_with_endpoints(
            &network_client(),
            "https://deezer.page.link/abc123",
            100,
            &mock_endpoints(&loopback_server.base_url()),
        )
        .await
        .unwrap_err();
        assert!(err.contains("Deezer short link request failed"), "{err}");
        assert!(err.contains("127.0.0.1"), "{err}");
        assert_eq!(
            loopback_server.requests().len(),
            1,
            "only the initial short-link request may be sent"
        );
        assert_eq!(
            secret.requests().len(),
            0,
            "the loopback redirect target must never be requested"
        );

        // Short link redirecting to an arbitrary third-party host.
        let evil_server =
            MockServer::start(|_| MockResponse::redirect("https://evil.example/playlist/123"))
                .await;
        let err = import_service_playlist_with_endpoints(
            &network_client(),
            "https://deezer.page.link/abc123",
            100,
            &mock_endpoints(&evil_server.base_url()),
        )
        .await
        .unwrap_err();
        assert!(err.contains("is not an allowed music service"), "{err}");
        assert!(err.contains("evil.example"), "{err}");
        assert_eq!(
            evil_server.requests().len(),
            1,
            "the third-party redirect target must never be requested"
        );

        // Redirecting to a private RFC1918 address is rejected without any request either.
        let private_server =
            MockServer::start(|_| MockResponse::redirect("http://10.0.0.5/secret")).await;
        let err = import_service_playlist_with_endpoints(
            &network_client(),
            "https://deezer.page.link/abc123",
            100,
            &mock_endpoints(&private_server.base_url()),
        )
        .await
        .unwrap_err();
        assert!(err.contains("local host 10.0.0.5"), "{err}");
        assert_eq!(private_server.requests().len(), 1);

        // A redirect loop stops after three hops.
        let loop_server = MockServer::start(|request| match request.path.as_str() {
            "/abc123" => MockResponse::redirect("/loop"),
            "/loop" => MockResponse::redirect("/loop"),
            _ => MockResponse::json(404, "{}"),
        })
        .await;
        let err = import_service_playlist_with_endpoints(
            &network_client(),
            "https://deezer.page.link/abc123",
            100,
            &mock_endpoints(&loop_server.base_url()),
        )
        .await
        .unwrap_err();
        assert!(err.contains("too many redirects"), "{err}");
        assert_eq!(
            loop_server.requests().len(),
            4,
            "initial short link plus three followed hops"
        );

        // A playlist continuation that redirects to a loopback target is blocked.
        let continuation_target = secret_url.clone();
        let continuation_server = MockServer::start(move |request| match request.path.as_str() {
            "/playlist/123" => MockResponse::json(200, deezer_playlist_body()),
            "/playlist/123/tracks" => MockResponse::redirect(continuation_target.clone()),
            _ => MockResponse::json(404, "{}"),
        })
        .await;
        let err = import_service_playlist_with_endpoints(
            &network_client(),
            "https://www.deezer.com/playlist/123",
            100,
            &mock_endpoints(&continuation_server.base_url()),
        )
        .await
        .unwrap_err();
        assert!(err.contains("continuation"), "{err}");
        assert!(err.contains("127.0.0.1"), "{err}");
        assert_eq!(
            continuation_server.requests().len(),
            2,
            "playlist root plus the first continuation request"
        );
        assert_eq!(secret.requests().len(), 0);

        // An absolute redirect to the configured endpoint origin is still followed, and the
        // continuation pagination keeps working (both are "allowed" hosts).
        let allowed_server = MockServer::start(|request| match request.path.as_str() {
            "/abc123" => {
                let host = request.header("host").unwrap_or_default().to_string();
                MockResponse::redirect(format!("http://{host}/playlist/123"))
            }
            "/playlist/123" => MockResponse::json(200, deezer_playlist_body()),
            "/playlist/123/tracks" => MockResponse::json(
                200,
                r#"{"data":[{"id":456,"title":"Second","artist":null,"album":null,"duration":0}],"next":null}"#,
            ),
            _ => MockResponse::json(404, "{}"),
        })
        .await;
        let imported = import_service_playlist_with_endpoints(
            &network_client(),
            "https://deezer.page.link/abc123",
            100,
            &mock_endpoints(&allowed_server.base_url()),
        )
        .await
        .unwrap();
        assert_eq!(imported.id, "123");
        assert_eq!(imported.tracks.len(), 2);
        assert_eq!(imported.tracks[1].title, "Second");
        let paths: Vec<_> = allowed_server
            .requests()
            .into_iter()
            .map(|request| request.path)
            .collect();
        assert_eq!(
            paths,
            vec![
                "/abc123",
                "/playlist/123",
                "/playlist/123",
                "/playlist/123/tracks"
            ]
        );
        assert_eq!(secret.requests().len(), 0);
    }

    #[tokio::test]
    async fn unrecognized_links_fail_before_network() {
        let server = MockServer::start(|_| MockResponse::json(500, "{}")).await;
        let endpoints = mock_endpoints(&server.base_url());
        for input in [
            "",
            "   ",
            "https://example.invalid/playlist/1",
            "hello world",
        ] {
            let err =
                import_service_playlist_with_endpoints(&network_client(), input, 10, &endpoints)
                    .await
                    .unwrap_err();
            assert!(!err.is_empty());
        }
        assert!(server.requests().is_empty());
    }
}
