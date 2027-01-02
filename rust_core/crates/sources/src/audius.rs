//! Keyless full-track source backed by the public Audius discovery API (`api.audius.co`).
//!
//! Audius is a decentralized music catalogue: `GET /v1/tracks/search` finds artist-uploaded
//! tracks and `GET /v1/tracks/{id}/stream` answers a 302 redirect to the signed creator-node
//! MP3 URL. Only the short track id is stored in `source_hints["audius"]`; stream URLs are
//! resolved on demand and never persisted. Matches are strict (normalized artist/title and
//! duration ±8 s, unwanted remix/cover variants rejected) so a remix never replaces the
//! original track requested by the user.

use std::collections::HashMap;
use std::time::Duration;

use async_trait::async_trait;
use core_models::{AudioCodec, AudioStreamResult, CanonicalTrack, QualityProfile, SearchFilter};
use network::NetworkClient;
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};
use plugin_traits::{MusicSource, SourceError};
use serde_json::Value;

const DEFAULT_BASE_URL: &str = "https://api.audius.co";
const BROWSER_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const MIN_TRACK_DURATION_MS: u64 = 35_000;
const MAX_RESULTS: usize = 25;
const SEARCH_TIMEOUT: Duration = Duration::from_secs(8);

/// One parsed Audius track from `GET /v1/tracks/search`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AudiusTrack {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub duration_ms: u64,
    pub cover_url: Option<String>,
    pub genre: Option<String>,
}

fn normalized(text: &str) -> String {
    text.to_lowercase()
        .chars()
        .map(|c| if c.is_alphanumeric() { c } else { ' ' })
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

fn variant_markers() -> &'static [&'static str] {
    &[
        "remix",
        "cover",
        "karaoke",
        "nightcore",
        "sped up",
        "slowed",
        "reverb",
        "mashup",
        "instrumental",
        "type beat",
        "bootleg",
        "8d",
    ]
}

fn has_unrequested_variant(title: &str, query: &str) -> bool {
    let title_lower = title.to_lowercase();
    let query_lower = query.to_lowercase();
    variant_markers()
        .iter()
        .any(|marker| title_lower.contains(marker) && !query_lower.contains(marker))
}

/// Parses the `data` array of an Audius track-search response.
pub fn parse_audius_tracks(value: &Value) -> Vec<AudiusTrack> {
    let Some(items) = value.get("data").and_then(Value::as_array) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for item in items {
        if item.get("is_streamable").and_then(Value::as_bool) == Some(false) {
            continue;
        }
        let Some(id) = item
            .get("id")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|id| !id.is_empty())
        else {
            continue;
        };
        let Some(title) = item
            .get("title")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|title| !title.is_empty())
        else {
            continue;
        };
        let artist = item
            .get("user")
            .and_then(|user| user.get("name").or_else(|| user.get("handle")))
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|name| !name.is_empty())
            .unwrap_or("Unknown artist");
        let duration_ms = item
            .get("duration")
            .and_then(Value::as_u64)
            .map(|seconds| seconds.saturating_mul(1000))
            .unwrap_or(0);
        let cover_url = item
            .get("artwork")
            .and_then(|art| {
                art.get("1000x1000")
                    .or_else(|| art.get("480x480"))
                    .or_else(|| art.get("150x150"))
            })
            .and_then(Value::as_str)
            .map(str::to_string);
        let genre = item
            .get("genre")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|genre| !genre.is_empty())
            .map(str::to_string);
        out.push(AudiusTrack {
            id: id.to_string(),
            title: title.to_string(),
            artist: artist.to_string(),
            duration_ms,
            cover_url,
            genre,
        });
        if out.len() >= MAX_RESULTS {
            break;
        }
    }
    out
}

/// Picks the best matching track for a metadata-only request. Only a clean artist/title match
/// with a compatible duration (±8 s) and no unrequested remix/cover marker is accepted.
fn select_best_match<'a>(
    track: &CanonicalTrack,
    entries: &'a [AudiusTrack],
) -> Option<&'a AudiusTrack> {
    let target_title = normalized(&track.title);
    let target_artist = normalized(track.artists.first().map(String::as_str).unwrap_or(""));
    if target_title.is_empty() {
        return None;
    }
    let query = format!("{} {}", target_artist, target_title);
    let mut best: Option<(&AudiusTrack, i32)> = None;
    for entry in entries {
        if entry.duration_ms > 0 && entry.duration_ms < MIN_TRACK_DURATION_MS {
            continue;
        }
        if has_unrequested_variant(&entry.title, &query) {
            continue;
        }
        let title = normalized(&entry.title);
        if title != target_title {
            continue;
        }
        let artist = normalized(&entry.artist);
        if !target_artist.is_empty()
            && artist != target_artist
            && !artist.contains(&target_artist)
            && !target_artist.contains(&artist)
        {
            continue;
        }
        if track.duration_ms > 0
            && entry.duration_ms > 0
            && entry.duration_ms.abs_diff(track.duration_ms) > 8_000
        {
            continue;
        }
        let mut score = 60;
        if !target_artist.is_empty() && artist == target_artist {
            score += 30;
        }
        if track.duration_ms > 0 && entry.duration_ms > 0 {
            let delta = entry.duration_ms.abs_diff(track.duration_ms);
            score += if delta <= 2_000 { 30 } else { 15 };
        }
        if best.is_none_or(|(_, best_score)| score > best_score) {
            best = Some((entry, score));
        }
    }
    best.map(|(entry, _)| entry)
}

/// True for an `https://` URL whose host is not a loopback/private literal (the stream
/// redirect of the public discovery API must never point the player at local services).
pub fn is_safe_stream_url(url: &str) -> bool {
    let Ok(parsed) = url::Url::parse(url) else {
        return false;
    };
    if parsed.scheme() != "https" {
        return false;
    }
    let Some(host) = parsed.host_str() else {
        return false;
    };
    let lower = host.to_ascii_lowercase();
    !(lower == "localhost"
        || lower.ends_with(".localhost")
        || lower == "127.0.0.1"
        || lower == "0.0.0.0"
        || lower == "::1"
        || lower.starts_with("10.")
        || lower.starts_with("192.168.")
        || lower.starts_with("169.254."))
}

#[derive(Debug, Clone)]
pub struct AudiusSource {
    network: NetworkClient,
    base_url: String,
}

impl AudiusSource {
    pub fn new(network: NetworkClient, base_url: impl Into<String>) -> Self {
        let base = base_url.into().trim().trim_end_matches('/').to_string();
        Self {
            network,
            base_url: if base.is_empty() {
                DEFAULT_BASE_URL.to_string()
            } else {
                base
            },
        }
    }

    fn headers() -> HashMap<String, String> {
        HashMap::from([
            ("User-Agent".to_string(), BROWSER_UA.to_string()),
            ("Accept".to_string(), "application/json".to_string()),
        ])
    }

    async fn search_tracks(
        &self,
        query: &str,
        limit: usize,
    ) -> Result<Vec<AudiusTrack>, SourceError> {
        let trimmed = query.trim();
        if trimmed.is_empty() {
            return Ok(Vec::new());
        }
        let url = format!(
            "{}/v1/tracks/search?query={}&limit={}&app_name=OmniMusic",
            self.base_url,
            utf8_percent_encode(trimmed, NON_ALPHANUMERIC),
            limit.clamp(1, MAX_RESULTS)
        );
        let body = tokio::time::timeout(
            SEARCH_TIMEOUT,
            self.network.get_text(&url, &Self::headers()),
        )
        .await
        .map_err(|_| {
            SourceError::Network(format!(
                "Audius: таймаут поиска ({} с)",
                SEARCH_TIMEOUT.as_secs()
            ))
        })?
        .map_err(|error| SourceError::Network(format!("Audius: {error}")))?;
        let value: Value = serde_json::from_str(&body)
            .map_err(|error| SourceError::Parse(format!("Audius JSON: {error}")))?;
        Ok(parse_audius_tracks(&value))
    }

    fn stream_endpoint(&self, id: &str) -> String {
        format!(
            "{}/v1/tracks/{}/stream?app_name=OmniMusic",
            self.base_url,
            utf8_percent_encode(id, NON_ALPHANUMERIC)
        )
    }

    /// Resolves the signed MP3 URL for an Audius id by reading the 302 `Location` of the
    /// stream endpoint (no audio is downloaded here).
    async fn resolve_stream_url(&self, id: &str) -> Result<String, SourceError> {
        let endpoint = self.stream_endpoint(id);
        let (client, _) = self
            .network
            .client_for_url_no_redirect(&endpoint)
            .map_err(|error| SourceError::Network(format!("Audius: {error}")))?;
        let response = client
            .get(&endpoint)
            .header(reqwest::header::USER_AGENT, BROWSER_UA)
            .timeout(Duration::from_secs(8))
            .send()
            .await
            .map_err(|error| SourceError::Network(format!("Audius: {}", error.without_url())))?;
        let status = response.status();
        if status.is_redirection() {
            let location = response
                .headers()
                .get(reqwest::header::LOCATION)
                .and_then(|value| value.to_str().ok())
                .map(str::trim)
                .filter(|value| !value.is_empty())
                .ok_or_else(|| SourceError::Parse("Audius: редирект потока без Location".into()))?;
            if !is_safe_stream_url(location) {
                return Err(SourceError::Parse(
                    "Audius: отклонён недопустимый URL потока".into(),
                ));
            }
            return Ok(location.to_string());
        }
        if status.is_success() {
            // Some discovery nodes stream the audio directly instead of redirecting.
            return Ok(endpoint);
        }
        Err(SourceError::NotFound)
    }
}

#[async_trait]
impl MusicSource for AudiusSource {
    fn source_id(&self) -> &str {
        "audius"
    }

    async fn search(
        &self,
        query: &str,
        _filter: &SearchFilter,
    ) -> Result<Vec<CanonicalTrack>, SourceError> {
        let entries = self.search_tracks(query, MAX_RESULTS).await?;
        let mut tracks = Vec::new();
        for entry in entries {
            // Never expose snippets/short clips as full tracks.
            if entry.duration_ms > 0 && entry.duration_ms < MIN_TRACK_DURATION_MS {
                continue;
            }
            let mut track = CanonicalTrack::new(entry.title, vec![entry.artist]);
            track.duration_ms = entry.duration_ms;
            track.cover_url = entry.cover_url;
            track.source_hints.insert("audius".into(), entry.id);
            tracks.push(track);
        }
        Ok(tracks)
    }

    async fn resolve_stream(
        &self,
        track: &CanonicalTrack,
        _quality: &QualityProfile,
    ) -> Result<AudioStreamResult, SourceError> {
        let hinted_id = track
            .source_hints
            .get("audius")
            .map(String::as_str)
            .map(str::trim)
            .filter(|id| !id.is_empty())
            .map(ToOwned::to_owned);
        let id = match hinted_id {
            Some(id) => id,
            None => {
                let artist = track
                    .artists
                    .first()
                    .map(|value| value.trim())
                    .unwrap_or_default();
                let query = format!("{artist} {}", track.title.trim());
                let entries = self.search_tracks(&query, MAX_RESULTS).await?;
                select_best_match(track, &entries)
                    .ok_or(SourceError::NotFound)?
                    .id
                    .clone()
            }
        };
        let stream_url = self.resolve_stream_url(&id).await?;
        Ok(AudioStreamResult {
            url_or_path: stream_url,
            codec: AudioCodec::Mp3,
            container: "mp3".into(),
            bitrate_kbps: 128,
            sample_rate_hz: 44_100,
            bit_depth: None,
            replay_gain_db: None,
            source_id: "audius".into(),
            is_lossless: false,
            sponsorblock_skip_ranges: Vec::new(),
            headers: HashMap::from([("User-Agent".to_string(), BROWSER_UA.to_string())]),
            expires_at_ms: None,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::test_http::{network_client, MockResponse, MockServer};
    use serde_json::json;

    fn search_fixture() -> Value {
        json!({
            "data": [
                {
                    "id": "o6QQR",
                    "title": "Daft Punk - One More Time (Remix)",
                    "duration": 332,
                    "is_streamable": true,
                    "user": {"name": "Sury Have Dubz", "handle": "sury"},
                    "artwork": {"480x480": "https://audius-creator-6.example.test/a.jpg"},
                    "genre": "Dubstep"
                },
                {
                    "id": "aB3dE",
                    "title": "Get Lucky",
                    "duration": 248,
                    "is_streamable": true,
                    "user": {"name": "Daft Punk"},
                    "artwork": {"1000x1000": "https://audius-creator-6.example.test/b.jpg"},
                    "genre": "Electronic"
                },
                {
                    "id": "short1",
                    "title": "Snippet",
                    "duration": 12,
                    "is_streamable": true,
                    "user": {"name": "Someone"}
                },
                {
                    "id": "hidden",
                    "title": "Not Streamable",
                    "duration": 200,
                    "is_streamable": false,
                    "user": {"name": "Someone"}
                }
            ]
        })
    }

    #[test]
    fn parses_search_payload_and_skips_unstreamable() {
        let entries = parse_audius_tracks(&search_fixture());
        assert_eq!(entries.len(), 3);
        assert_eq!(entries[0].id, "o6QQR");
        assert_eq!(entries[0].artist, "Sury Have Dubz");
        assert_eq!(entries[0].duration_ms, 332_000);
        assert_eq!(entries[1].artist, "Daft Punk");
        assert_eq!(
            entries[1].cover_url.as_deref(),
            Some("https://audius-creator-6.example.test/b.jpg")
        );
        assert_eq!(entries[1].genre.as_deref(), Some("Electronic"));
        assert!(parse_audius_tracks(&json!({})).is_empty());
    }

    #[test]
    fn metadata_match_requires_exact_title_artist_duration_and_no_remix() {
        let entries = parse_audius_tracks(&search_fixture());
        let mut target = CanonicalTrack::new("Get Lucky", vec!["Daft Punk".into()]);
        target.duration_ms = 249_000;
        let matched = select_best_match(&target, &entries).expect("exact match");
        assert_eq!(matched.id, "aB3dE");

        // The remix entry is never accepted for the clean title even if the artist matches.
        let mut remix_target =
            CanonicalTrack::new("One More Time (Remix)", vec!["Sury Have Dubz".into()]);
        remix_target.duration_ms = 332_000;
        let entries_for_remix = vec![AudiusTrack {
            id: "r1".into(),
            title: "One More Time (Remix)".into(),
            artist: "Sury Have Dubz".into(),
            duration_ms: 332_000,
            cover_url: None,
            genre: None,
        }];
        let mut clean_target = CanonicalTrack::new("One More Time", vec!["Sury Have Dubz".into()]);
        clean_target.duration_ms = 332_000;
        assert!(select_best_match(&clean_target, &entries_for_remix).is_none());
        assert!(select_best_match(&remix_target, &entries_for_remix).is_some());

        let mut wrong_duration = CanonicalTrack::new("Get Lucky", vec!["Daft Punk".into()]);
        wrong_duration.duration_ms = 400_000;
        assert!(select_best_match(&wrong_duration, &entries).is_none());
        let mut wrong_artist = CanonicalTrack::new("Get Lucky", vec!["Other Artist".into()]);
        wrong_artist.duration_ms = 249_000;
        assert!(select_best_match(&wrong_artist, &entries).is_none());
    }

    #[test]
    fn validates_stream_redirect_hosts() {
        assert!(is_safe_stream_url(
            "https://creatornode.audius.co/tracks/cidstream/Qm123?signature=x"
        ));
        assert!(!is_safe_stream_url("http://creatornode.audius.co/x"));
        assert!(!is_safe_stream_url("https://127.0.0.1/x.mp3"));
        assert!(!is_safe_stream_url("https://192.168.0.10/x.mp3"));
        assert!(!is_safe_stream_url("https://localhost/x.mp3"));
        assert!(!is_safe_stream_url("not a url"));
    }

    #[tokio::test]
    async fn resolves_stream_through_redirect_and_metadata_match() {
        let server = MockServer::start(|request| {
            if request.path.starts_with("/v1/tracks/search") {
                MockResponse::json(200, search_fixture().to_string())
            } else if request.path.starts_with("/v1/tracks/aB3dE/stream") {
                MockResponse::redirect(
                    "https://creatornode.audius.co/tracks/cidstream/QmAbc?signature=s",
                )
            } else {
                MockResponse::text(404, "text/plain", "")
            }
        })
        .await;
        let source = AudiusSource::new(network_client(), server.base_url());
        let filter = SearchFilter {
            limit: 10,
            include_explicit: true,
            country: None,
        };
        let tracks = source.search("Daft Punk Get Lucky", &filter).await.unwrap();
        // The 12-second snippet is dropped; the remix and the exact track remain.
        assert_eq!(tracks.len(), 2, "{tracks:?}");
        let exact = tracks
            .iter()
            .find(|t| t.title == "Get Lucky")
            .expect("exact track");
        assert_eq!(exact.source_hints["audius"], "aB3dE");
        let stream = source
            .resolve_stream(exact, &QualityProfile::default())
            .await
            .unwrap();
        assert_eq!(stream.source_id, "audius");
        assert_eq!(stream.codec, AudioCodec::Mp3);
        assert_eq!(
            stream.url_or_path,
            "https://creatornode.audius.co/tracks/cidstream/QmAbc?signature=s"
        );

        // Metadata-only track resolves through the search + strict matcher.
        let mut metadata_only = CanonicalTrack::new("Get Lucky", vec!["Daft Punk".into()]);
        metadata_only.duration_ms = 248_000;
        let stream = source
            .resolve_stream(&metadata_only, &QualityProfile::default())
            .await
            .unwrap();
        assert_eq!(
            stream.url_or_path,
            "https://creatornode.audius.co/tracks/cidstream/QmAbc?signature=s"
        );

        // Unknown title is rejected instead of returning some remix.
        let unknown = CanonicalTrack::new("Unknown Song", vec!["Nobody".into()]);
        let err = source
            .resolve_stream(&unknown, &QualityProfile::default())
            .await
            .unwrap_err();
        assert!(matches!(err, SourceError::NotFound), "{err}");
    }
}
