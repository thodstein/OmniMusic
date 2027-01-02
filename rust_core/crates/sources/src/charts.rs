//! Multi-provider music charts.
//!
//! Providers:
//! * Deezer — public `api.deezer.com/chart/0/tracks` endpoint (hint `deezer` = numeric track id).
//! * Apple Music — Apple Marketing Tools RSS `most-played/{limit}/songs.json` (port of the
//!   chart loader in `reference/Free-Music-Player` `Charts.appleMusic`; hint `apple` = RSS track id).
//!
//! Only metadata and provider remote IDs are stored; no playback URL is ever persisted into
//! `CanonicalTrack.source_hints`.

use std::collections::HashMap;

use core_models::{CacheStatus, CanonicalTrack};
use network::NetworkClient;
use serde_json::Value;

const DEEZER_CHART_BASE: &str = "https://api.deezer.com";
const APPLE_RSS_BASE: &str = "https://rss.marketingtools.apple.com";
const BROWSER_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

/// Supported chart providers.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ChartProvider {
    Deezer,
    AppleMusic,
}

impl ChartProvider {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Deezer => "deezer",
            Self::AppleMusic => "apple",
        }
    }

    #[allow(clippy::should_implement_trait)]
    pub fn from_str(value: &str) -> Option<Self> {
        match value.trim().to_ascii_lowercase().as_str() {
            "deezer" => Some(Self::Deezer),
            "apple" => Some(Self::AppleMusic),
            _ => None,
        }
    }
}

impl std::str::FromStr for ChartProvider {
    type Err = ();

    fn from_str(value: &str) -> Result<Self, Self::Err> {
        match value.trim().to_ascii_lowercase().as_str() {
            "deezer" => Ok(Self::Deezer),
            "apple" => Ok(Self::AppleMusic),
            _ => Err(()),
        }
    }
}

fn chart_headers() -> HashMap<String, String> {
    let mut headers = HashMap::new();
    headers.insert("User-Agent".into(), BROWSER_UA.into());
    headers.insert("Accept".into(), "application/json".into());
    headers
}

/// Fetches the current chart for a provider.
///
/// `limit` is clamped to `1..=100`. Apple Music defaults to the US storefront when `country` is
/// `None`; provided country codes are trimmed and normalised to lowercase, may be given in either
/// case (`"RU"`, `"ru"`, `" US "`), and must be exactly two ASCII letters. The storefront used in
/// the request URL is always lowercase.
pub async fn fetch_charts(
    network: &NetworkClient,
    provider: ChartProvider,
    country: Option<&str>,
    limit: u32,
) -> Result<Vec<CanonicalTrack>, String> {
    fetch_charts_with_bases(
        network,
        provider,
        country,
        limit,
        DEEZER_CHART_BASE,
        APPLE_RSS_BASE,
    )
    .await
}

async fn fetch_charts_with_bases(
    network: &NetworkClient,
    provider: ChartProvider,
    country: Option<&str>,
    limit: u32,
    deezer_base: &str,
    apple_rss_base: &str,
) -> Result<Vec<CanonicalTrack>, String> {
    let limit = limit.clamp(1, 100);
    match provider {
        ChartProvider::Deezer => {
            let url = format!(
                "{}/chart/0/tracks?limit={limit}",
                deezer_base.trim_end_matches('/')
            );
            let value = network
                .get_json_with_headers(&url, &chart_headers())
                .await
                .map_err(|err| format!("Deezer charts: {err}"))?;
            if let Some(error) = value.get("error") {
                let message = error
                    .get("message")
                    .and_then(Value::as_str)
                    .unwrap_or("Deezer API error");
                return Err(format!("Deezer charts: {message}"));
            }
            Ok(parse_deezer_chart(&value, limit))
        }
        ChartProvider::AppleMusic => {
            let storefront = match country {
                None => "us".to_string(),
                Some(raw) => {
                    let normalized = raw.trim().to_ascii_lowercase();
                    if normalized.len() != 2
                        || !normalized.bytes().all(|byte| byte.is_ascii_lowercase())
                    {
                        return Err(format!("invalid Apple Music country code: {raw}"));
                    }
                    normalized
                }
            };
            let url = format!(
                "{}/api/v2/{storefront}/music/most-played/{limit}/songs.json",
                apple_rss_base.trim_end_matches('/')
            );
            let value = network
                .get_json_with_headers(&url, &chart_headers())
                .await
                .map_err(|err| format!("Apple Music charts: {err}"))?;
            Ok(parse_apple_charts(&value, limit))
        }
    }
}

/// Parses a Deezer `/chart/0/tracks` payload into canonical tracks (hint `deezer`).
pub fn parse_deezer_chart(value: &Value, limit: u32) -> Vec<CanonicalTrack> {
    let Some(items) = value.get("data").and_then(Value::as_array) else {
        return Vec::new();
    };
    let limit = limit.clamp(1, 100) as usize;
    let mut out = Vec::new();
    for item in items {
        if out.len() >= limit {
            break;
        }
        let Some(title) = item
            .get("title")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|title| !title.is_empty())
        else {
            continue;
        };
        let id = item.get("id").and_then(|id| {
            id.as_u64()
                .map(|n| n.to_string())
                .or_else(|| id.as_str().map(|s| s.trim().to_string()))
        });
        let Some(id) = id.filter(|id| !id.is_empty() && id.bytes().all(|b| b.is_ascii_digit()))
        else {
            continue;
        };
        let artist = item
            .pointer("/artist/name")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|name| !name.is_empty())
            .unwrap_or("Unknown artist");
        let mut track = CanonicalTrack::new(title, vec![artist.to_string()]);
        track.album = item
            .pointer("/album/title")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|album| !album.is_empty())
            .map(ToOwned::to_owned);
        track.cover_url = ["cover_xl", "cover_big", "cover"].iter().find_map(|key| {
            item.pointer(&format!("/album/{key}"))
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|url| !url.is_empty())
                .map(ToOwned::to_owned)
        });
        track.duration_ms = item
            .get("duration")
            .and_then(Value::as_u64)
            .map(|seconds| seconds.saturating_mul(1000))
            .unwrap_or(0);
        track.is_explicit = item
            .get("explicit_lyrics")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        track.cache_status = CacheStatus::Metadata;
        track.source_hints.insert("deezer".into(), id);
        out.push(track);
    }
    out
}

/// Parses an Apple Marketing Tools `most-played` RSS payload into canonical tracks (hint
/// `apple` = RSS track id). The `100x100` artwork placeholder is upgraded to `600x600`.
pub fn parse_apple_charts(value: &Value, limit: u32) -> Vec<CanonicalTrack> {
    let Some(items) = value.pointer("/feed/results").and_then(Value::as_array) else {
        return Vec::new();
    };
    let limit = limit.clamp(1, 100) as usize;
    let mut out = Vec::new();
    for item in items {
        if out.len() >= limit {
            break;
        }
        let Some(title) = item
            .get("name")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|title| !title.is_empty())
        else {
            continue;
        };
        let Some(artist) = item
            .get("artistName")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|artist| !artist.is_empty())
        else {
            continue;
        };
        let mut track = CanonicalTrack::new(title, vec![artist.to_string()]);
        track.cover_url = item
            .get("artworkUrl100")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|url| !url.is_empty())
            .map(|url| url.replace("100x100", "600x600"));
        let id = item
            .get("id")
            .and_then(|id| {
                id.as_str()
                    .map(ToOwned::to_owned)
                    .or_else(|| id.as_u64().map(|n| n.to_string()))
            })
            .map(|id| id.trim().to_string())
            .filter(|id| !id.is_empty());
        if let Some(id) = id {
            // Apple RSS storefront ids are iTunes track ids, so both hints point at the same
            // lookup-capable id (PreviewSource/iTunes enrichment read `itunes`).
            track.source_hints.insert("apple".into(), id.clone());
            track.source_hints.insert("itunes".into(), id);
        }
        track.cache_status = CacheStatus::Metadata;
        out.push(track);
    }
    out
}

/// Fills Apple RSS chart tracks with iTunes lookup metadata (album, duration, year, ISRC,
/// high-res artwork) keyed by the storefront track id. Unknown ids are left untouched; the
/// function never invents values, so missing lookup results keep the RSS fields.
pub fn merge_itunes_lookup(tracks: &mut [CanonicalTrack], lookup: &Value) {
    let Some(results) = lookup.get("results").and_then(Value::as_array) else {
        return;
    };
    let mut by_id: HashMap<String, &Value> = HashMap::new();
    for item in results {
        if let Some(id) = item.get("trackId").and_then(|id| {
            id.as_u64()
                .map(|n| n.to_string())
                .or_else(|| id.as_str().map(str::trim).map(ToOwned::to_owned))
        }) {
            by_id.entry(id).or_insert(item);
        }
    }
    for track in tracks.iter_mut() {
        let Some(id) = track
            .source_hints
            .get("apple")
            .or_else(|| track.source_hints.get("itunes"))
            .cloned()
        else {
            continue;
        };
        let Some(item) = by_id.get(&id) else {
            continue;
        };
        if let Some(ms) = item.get("trackTimeMillis").and_then(Value::as_u64) {
            if track.duration_ms == 0 && ms > 0 {
                track.duration_ms = ms;
            }
        }
        if track.album.is_none() {
            track.album = item
                .get("collectionName")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|album| !album.is_empty())
                .map(ToOwned::to_owned);
        }
        if track.year.is_none() {
            track.year = item
                .get("releaseDate")
                .and_then(Value::as_str)
                .and_then(|date| date.get(0..4))
                .and_then(|year| year.parse::<u16>().ok());
        }
        if track.isrc.is_none() {
            track.isrc = item
                .get("isrc")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|isrc| !isrc.is_empty())
                .map(ToOwned::to_owned);
        }
        if track.cover_url.is_none() {
            track.cover_url = item
                .get("artworkUrl100")
                .and_then(Value::as_str)
                .map(|url| url.replace("100x100", "600x600"));
        }
        track.source_hints.insert("itunes".into(), id);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::test_http::{network_client, MockResponse, MockServer};
    use serde_json::json;

    const APPLE_FIXTURE: &str = include_str!("../tests/fixtures/import/apple_chart.json");
    const DEEZER_FIXTURE: &str = include_str!("../tests/fixtures/import/deezer_chart.json");

    fn client() -> NetworkClient {
        network_client()
    }

    #[test]
    fn provider_string_round_trips() {
        assert_eq!(ChartProvider::Deezer.as_str(), "deezer");
        assert_eq!(ChartProvider::AppleMusic.as_str(), "apple");
        assert_eq!(
            ChartProvider::from_str("deezer"),
            Some(ChartProvider::Deezer)
        );
        assert_eq!(
            ChartProvider::from_str(" APPLE "),
            Some(ChartProvider::AppleMusic)
        );
        assert_eq!(ChartProvider::from_str("spotify"), None);
    }

    #[test]
    fn parses_deezer_chart_fixture() {
        let value: Value = serde_json::from_str(DEEZER_FIXTURE).unwrap();
        let tracks = parse_deezer_chart(&value, 10);
        assert_eq!(tracks.len(), 2);
        assert_eq!(tracks[0].title, "One More Time");
        assert_eq!(tracks[0].artists, vec!["Daft Punk"]);
        assert_eq!(tracks[0].album.as_deref(), Some("Discovery"));
        assert_eq!(tracks[0].duration_ms, 320_000);
        assert_eq!(
            tracks[0].cover_url.as_deref(),
            Some("https://api.deezer.com/album/302127/image?size=xl")
        );
        assert_eq!(tracks[0].source_hints["deezer"], "3135556");
        assert!(!tracks[0].is_explicit);
        assert!(tracks[1].is_explicit);
        assert_eq!(tracks[1].duration_ms, 185_000);

        let limited = parse_deezer_chart(&value, 1);
        assert_eq!(limited.len(), 1);
    }

    #[test]
    fn parses_apple_chart_fixture() {
        let value: Value = serde_json::from_str(APPLE_FIXTURE).unwrap();
        let tracks = parse_apple_charts(&value, 10);
        assert_eq!(tracks.len(), 2);
        assert_eq!(tracks[0].title, "One More Time");
        assert_eq!(tracks[0].artists, vec!["Daft Punk"]);
        assert_eq!(
            tracks[0].cover_url.as_deref(),
            Some("https://is1-ssl.mzstatic.com/image/thumb/Music115/v4/example/600x600bb.jpg")
        );
        assert_eq!(tracks[0].source_hints["apple"], "1440833098");
        assert_eq!(tracks[0].source_hints["itunes"], "1440833098");
        assert!(tracks[0].album.is_none());
        assert_eq!(tracks[0].duration_ms, 0);

        let limited = parse_apple_charts(&value, 1);
        assert_eq!(limited.len(), 1);
    }

    #[test]
    fn itunes_lookup_enriches_apple_chart_tracks() {
        let chart = serde_json::from_str::<Value>(APPLE_FIXTURE).unwrap();
        let mut tracks = parse_apple_charts(&chart, 10);
        assert_eq!(tracks[0].duration_ms, 0);
        let lookup = json!({
            "resultCount": 1,
            "results": [{
                "trackId": 1440833098,
                "trackName": "One More Time",
                "artistName": "Daft Punk",
                "collectionName": "Discovery",
                "trackTimeMillis": 320357,
                "releaseDate": "2001-03-12T08:00:00Z",
                "isrc": "GBDUW0000059",
                "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/x/100x100bb.jpg"
            }]
        });
        merge_itunes_lookup(&mut tracks, &lookup);
        assert_eq!(tracks[0].duration_ms, 320_357);
        assert_eq!(tracks[0].album.as_deref(), Some("Discovery"));
        assert_eq!(tracks[0].year, Some(2001));
        assert_eq!(tracks[0].isrc.as_deref(), Some("GBDUW0000059"));
        // Existing RSS artwork is kept (already upgraded to 600x600).
        assert!(tracks[0]
            .cover_url
            .as_deref()
            .unwrap()
            .contains("600x600bb.jpg"));
        // The second fixture track has no lookup entry and stays unchanged.
        assert_eq!(tracks[1].duration_ms, 0);
        // Malformed payloads are ignored without panicking.
        merge_itunes_lookup(&mut tracks, &json!({"results": "nope"}));
        merge_itunes_lookup(&mut tracks, &json!({}));
    }

    #[test]
    fn malformed_chart_shapes_return_empty() {
        assert!(parse_apple_charts(&json!({}), 10).is_empty());
        assert!(parse_apple_charts(&json!({"feed": {"results": "nope"}}), 10).is_empty());
        assert!(parse_deezer_chart(&json!({"data": null}), 10).is_empty());
    }

    #[tokio::test]
    async fn fetch_deezer_chart_hits_expected_endpoint_and_applies_limit() {
        let server = MockServer::start(|request| {
            assert_eq!(request.path, "/chart/0/tracks");
            assert_eq!(request.query_param("limit").as_deref(), Some("2"));
            MockResponse::json(200, DEEZER_FIXTURE)
        })
        .await;
        let tracks = fetch_charts_with_bases(
            &client(),
            ChartProvider::Deezer,
            None,
            2,
            &server.base_url(),
            "http://127.0.0.1:1",
        )
        .await
        .unwrap();
        assert_eq!(tracks.len(), 2);
        assert_eq!(tracks[0].source_hints["deezer"], "3135556");
        assert_eq!(server.requests().len(), 1);
    }

    #[tokio::test]
    async fn fetch_apple_chart_defaults_to_us_and_clamps_limit() {
        let server = MockServer::start(|request| {
            assert_eq!(request.path, "/api/v2/us/music/most-played/100/songs.json");
            MockResponse::json(200, APPLE_FIXTURE)
        })
        .await;
        let tracks = fetch_charts_with_bases(
            &client(),
            ChartProvider::AppleMusic,
            None,
            500,
            "http://127.0.0.1:1",
            &server.base_url(),
        )
        .await
        .unwrap();
        assert_eq!(tracks.len(), 2);
        assert_eq!(tracks[0].source_hints["apple"], "1440833098");
    }

    #[tokio::test]
    async fn fetch_apple_chart_uses_validated_country() {
        let server = MockServer::start(|request| {
            assert_eq!(request.path, "/api/v2/gb/music/most-played/1/songs.json");
            MockResponse::json(200, APPLE_FIXTURE)
        })
        .await;
        let tracks = fetch_charts_with_bases(
            &client(),
            ChartProvider::AppleMusic,
            Some(" gb "),
            0,
            "http://127.0.0.1:1",
            &server.base_url(),
        )
        .await
        .unwrap();
        assert_eq!(tracks.len(), 1);
    }

    #[tokio::test]
    async fn uppercase_and_padded_country_codes_are_normalized_to_storefronts() {
        for (input, storefront) in [("RU", "ru"), (" US ", "us"), ("Gb", "gb"), ("fr", "fr")] {
            let server = MockServer::start(move |request| {
                assert_eq!(
                    request.path,
                    format!("/api/v2/{storefront}/music/most-played/1/songs.json")
                );
                MockResponse::json(200, APPLE_FIXTURE)
            })
            .await;
            let tracks = fetch_charts_with_bases(
                &client(),
                ChartProvider::AppleMusic,
                Some(input),
                1,
                "http://127.0.0.1:1",
                &server.base_url(),
            )
            .await
            .unwrap_or_else(|err| panic!("country {input:?} must be accepted: {err}"));
            assert_eq!(tracks.len(), 1, "country {input:?}");
            assert_eq!(tracks[0].source_hints["apple"], "1440833098");
            assert_eq!(server.requests().len(), 1, "country {input:?}");
        }
    }

    #[tokio::test]
    async fn invalid_country_is_rejected_before_network() {
        for country in ["usa", "12", "", "u", "RUS", "U1", "  ", "р"] {
            let err = fetch_charts(&client(), ChartProvider::AppleMusic, Some(country), 10)
                .await
                .unwrap_err();
            assert!(err.contains("country"), "{err}");
        }
    }

    #[tokio::test]
    async fn malformed_json_and_http_errors_are_reported() {
        let malformed = MockServer::start(|_| MockResponse::json(200, "not json")).await;
        let err = fetch_charts_with_bases(
            &client(),
            ChartProvider::Deezer,
            None,
            10,
            &malformed.base_url(),
            "http://127.0.0.1:1",
        )
        .await
        .unwrap_err();
        assert!(err.contains("Deezer charts"), "{err}");

        let failing = MockServer::start(|_| MockResponse::json(500, "{}")).await;
        let err = fetch_charts_with_bases(
            &client(),
            ChartProvider::AppleMusic,
            None,
            10,
            "http://127.0.0.1:1",
            &failing.base_url(),
        )
        .await
        .unwrap_err();
        assert!(err.contains("Apple Music charts"), "{err}");
    }

    #[tokio::test]
    async fn deezer_error_payload_is_reported() {
        let server = MockServer::start(|_| {
            MockResponse::json(
                200,
                r#"{"error":{"type":"DataException","message":"no data"}}"#,
            )
        })
        .await;
        let err = fetch_charts_with_bases(
            &client(),
            ChartProvider::Deezer,
            None,
            10,
            &server.base_url(),
            "http://127.0.0.1:1",
        )
        .await
        .unwrap_err();
        assert!(err.contains("no data"), "{err}");
    }
}
