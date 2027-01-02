//! Keyless full-track catalog source: Muzofond public search + direct MP3 CDN.
//!
//! The public HTML search (`GET {base}/music/{query}`) lists full-length MP3 tracks; each card
//! carries the numeric track id, title, artist, duration, cover and a transient CDN play URL.
//! Play URLs are never written into `CanonicalTrack.source_hints` (project invariant): only the
//! numeric id is stored in hints, while the play URL is kept in a bounded in-process cache and can
//! always be rediscovered from the track page or a search for the same artist/title.

use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

use async_trait::async_trait;
use core_models::{AudioCodec, AudioStreamResult, CanonicalTrack, QualityProfile, SearchFilter};
use network::NetworkClient;
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};
use plugin_traits::{MusicSource, SourceError};

use crate::jiosaavn::html_decode;

const DEFAULT_BASE_URL: &str = "https://muzofond.fm";
const BROWSER_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const MAX_CACHED_URLS: usize = 512;
const MIN_TRACK_DURATION_MS: u64 = 35_000;
const MAX_RESULTS: usize = 100;

fn stream_url_cache() -> &'static Mutex<HashMap<String, String>> {
    static CACHE: OnceLock<Mutex<HashMap<String, String>>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

fn remember_stream_url(id: &str, url: &str) {
    if !is_allowed_stream_url(url) {
        return;
    }
    let mut cache = stream_url_cache()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if cache.len() >= MAX_CACHED_URLS && !cache.contains_key(id) {
        cache.clear();
    }
    cache.insert(id.to_string(), url.to_string());
}

/// True for HTTPS media URLs hosted on `muzofond.fm` (including its `dl*` CDN subdomains).
pub fn is_allowed_stream_url(url: &str) -> bool {
    let Ok(parsed) = url::Url::parse(url) else {
        return false;
    };
    if parsed.scheme() != "https" {
        return false;
    }
    let Some(host) = parsed.host_str() else {
        return false;
    };
    host.eq_ignore_ascii_case("muzofond.fm") || host.to_ascii_lowercase().ends_with(".muzofond.fm")
}

/// One parsed Muzofond search card.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MuzofondEntry {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub duration_ms: u64,
    pub cover_url: Option<String>,
    pub stream_url: String,
}

fn attribute_after(block: &str, marker: &str) -> Option<String> {
    let start = block.find(marker)? + marker.len();
    let rest = &block[start..];
    let end = rest.find('"')?;
    let value = rest[..end].trim();
    if value.is_empty() {
        None
    } else {
        Some(value.to_string())
    }
}

fn span_text(block: &str, class_name: &str) -> Option<String> {
    let marker = format!("<span class=\"{class_name}\">");
    let start = block.find(&marker)? + marker.len();
    let rest = &block[start..];
    let end = rest.find("</span>")?;
    let text = html_decode(&rest[..end]).trim().to_string();
    if text.is_empty() {
        None
    } else {
        Some(text)
    }
}

/// Parses search-result cards from the Muzofond `/music/{query}` HTML page.
pub fn parse_muzofond_tracks(html: &str, base_url: &str) -> Vec<MuzofondEntry> {
    let base = base_url.trim_end_matches('/');
    let mut out = Vec::new();
    let mut rest = html;
    while let Some(index) = rest.find("<li class=\"item\"") {
        let after = &rest[index..];
        let end = after[1..]
            .find("<li class=\"item\"")
            .map(|position| position + 1)
            .unwrap_or(after.len().min(9000));
        let block = &after[..end];
        rest = &after[block.len().max(1)..];
        let Some(id) = attribute_after(block, "data-id=\"") else {
            continue;
        };
        if !id.bytes().all(|byte| byte.is_ascii_digit()) {
            continue;
        }
        let duration_ms = attribute_after(block, "data-duration=\"")
            .and_then(|seconds| seconds.parse::<u64>().ok())
            .map(|seconds| seconds.saturating_mul(1000))
            .unwrap_or(0);
        let stream_url = block
            .find("class=\"play\"")
            .and_then(|play| attribute_after(&block[play..], "data-url=\""))
            .unwrap_or_default();
        let Some(title) = span_text(block, "track") else {
            continue;
        };
        let artist = span_text(block, "artist").unwrap_or_else(|| "Unknown artist".into());
        let cover_url = attribute_after(block, "data-img=\"").map(|img| {
            if img.starts_with("http://") || img.starts_with("https://") {
                img
            } else if img.starts_with('/') {
                format!("{base}{img}")
            } else {
                format!("{base}/{img}")
            }
        });
        out.push(MuzofondEntry {
            id,
            title,
            artist,
            duration_ms,
            cover_url,
            stream_url,
        });
        if out.len() >= MAX_RESULTS {
            break;
        }
    }
    out
}

/// Parses a play URL from a Muzofond track page body.
pub fn parse_track_page_stream_url(html: &str) -> Option<String> {
    let mut rest = html;
    while let Some(index) = rest.find("data-url=\"https://") {
        let start = index + "data-url=\"".len();
        let tail = &rest[start..];
        let end = tail.find('"')?;
        let url = &tail[..end];
        if is_allowed_stream_url(url) {
            return Some(url.to_string());
        }
        rest = &tail[end..];
    }
    None
}

#[derive(Debug, Clone)]
pub struct MuzofondSource {
    network: NetworkClient,
    base_url: String,
}

impl MuzofondSource {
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
        let mut headers = HashMap::new();
        headers.insert("User-Agent".into(), BROWSER_UA.into());
        headers.insert("Accept".into(), "text/html,application/xhtml+xml".into());
        headers.insert("Accept-Language".into(), "ru-RU,ru;q=0.9".into());
        headers.insert("Referer".into(), "https://muzofond.fm/".into());
        headers
    }

    async fn fetch_html(&self, url: &str) -> Result<String, SourceError> {
        self.network
            .get_text(url, &Self::headers())
            .await
            .map_err(|error| SourceError::Network(format!("Muzofond: {error}")))
    }

    fn search_url(&self, query: &str) -> String {
        format!(
            "{}/music/{}",
            self.base_url,
            utf8_percent_encode(query.trim(), NON_ALPHANUMERIC)
        )
    }

    async fn lookup_stream_url(
        &self,
        id: &str,
        track: &CanonicalTrack,
    ) -> Result<String, SourceError> {
        // 1. Track page (may be served with a 404 wrapper but still embeds the play button).
        let track_url = format!("{}/track/{}", self.base_url, id);
        if let Ok(html) = self.fetch_html(&track_url).await {
            if let Some(url) = parse_track_page_stream_url(&html) {
                remember_stream_url(id, &url);
                return Ok(url);
            }
        }
        // 2. Rediscover through a search for the same artist + title.
        let query = format!(
            "{} {}",
            track.artists.first().cloned().unwrap_or_default(),
            track.title
        );
        let entries = self.search_entries(query.trim()).await?;
        if let Some(entry) = entries.iter().find(|entry| entry.id == id) {
            remember_stream_url(id, &entry.stream_url);
            return Ok(entry.stream_url.clone());
        }
        let title_stem: String = track
            .title
            .chars()
            .take(24)
            .collect::<String>()
            .to_lowercase();
        let matched = entries.iter().find(|entry| {
            let duration_ok = track.duration_ms == 0
                || entry.duration_ms == 0
                || entry.duration_ms.abs_diff(track.duration_ms) <= 5_000;
            duration_ok && entry.title.to_lowercase().contains(&title_stem)
        });
        if let Some(entry) = matched {
            remember_stream_url(id, &entry.stream_url);
            return Ok(entry.stream_url.clone());
        }
        Err(SourceError::Unsupported(format!(
            "Muzofond: не удалось получить ссылку на трек {id}"
        )))
    }

    async fn search_entries(&self, query: &str) -> Result<Vec<MuzofondEntry>, SourceError> {
        let trimmed = query.trim();
        if trimmed.is_empty() {
            return Ok(Vec::new());
        }
        let tokens: Vec<&str> = trimmed.split_whitespace().collect();
        let mut attempts: Vec<String> = vec![trimmed.to_string()];
        if tokens.len() > 2 {
            attempts.push(tokens[..2].join(" "));
        }
        if tokens.len() > 1 {
            attempts.push(tokens[0].to_string());
        }
        let mut last_error: Option<SourceError> = None;
        let mut saw_success = false;
        for attempt in attempts {
            let url = self.search_url(&attempt);
            match tokio::time::timeout(Duration::from_secs(8), self.fetch_html(&url)).await {
                Ok(Ok(html)) => {
                    saw_success = true;
                    let entries = parse_muzofond_tracks(&html, &self.base_url);
                    if !entries.is_empty() {
                        return Ok(entries);
                    }
                }
                Ok(Err(error)) => last_error = Some(error),
                Err(_) => {
                    last_error = Some(SourceError::Network(
                        "Muzofond: таймаут поиска (8 с)".into(),
                    ))
                }
            }
        }
        if saw_success {
            Ok(Vec::new())
        } else {
            Err(last_error
                .unwrap_or_else(|| SourceError::Network("Muzofond: поиск недоступен".into())))
        }
    }
}

/// Lowercases and strips punctuation so punctuation/parentheses/case differences do not break
/// artist/title matching (`Get lucky` vs `Get Lucky (Radio Edit)`).
fn normalize_match_text(text: &str) -> String {
    text.to_lowercase()
        .chars()
        .map(|c| if c.is_alphanumeric() { c } else { ' ' })
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

/// Picks the best matching full-length card for a metadata-only track (no `muzofond` hint),
/// requiring title similarity and duration agreement so a wrong song is never played.
fn select_best_entry<'a>(
    track: &CanonicalTrack,
    entries: &'a [MuzofondEntry],
) -> Option<&'a MuzofondEntry> {
    let target_title = normalize_match_text(&track.title);
    if target_title.is_empty() {
        return None;
    }
    let stem: String = target_title.chars().take(24).collect();
    let target_artist =
        normalize_match_text(track.artists.first().map(String::as_str).unwrap_or(""));
    let mut best: Option<(&MuzofondEntry, i32)> = None;
    for entry in entries {
        if !is_allowed_stream_url(&entry.stream_url) {
            continue;
        }
        if entry.duration_ms < MIN_TRACK_DURATION_MS {
            continue;
        }
        let title = normalize_match_text(&entry.title);
        let title_ok = title == target_title
            || title.contains(&stem)
            || (title.len() >= 6 && target_title.contains(&title));
        if !title_ok {
            continue;
        }
        if track.duration_ms > 0
            && entry.duration_ms > 0
            && entry.duration_ms.abs_diff(track.duration_ms) > 12_000
        {
            continue;
        }
        let mut score = if title == target_title { 80 } else { 40 };
        if !target_artist.is_empty() {
            let artist = normalize_match_text(&entry.artist);
            if artist == target_artist {
                score += 25;
            } else if artist.contains(&target_artist) || target_artist.contains(&artist) {
                score += 12;
            }
        }
        if track.duration_ms > 0 && entry.duration_ms > 0 {
            let delta = entry.duration_ms.abs_diff(track.duration_ms);
            score += if delta <= 3_000 {
                45
            } else if delta <= 7_000 {
                30
            } else {
                10
            };
        }
        if best.is_none_or(|(_, best_score)| score > best_score) {
            best = Some((entry, score));
        }
    }
    best.map(|(entry, _)| entry)
}

#[async_trait]
impl MusicSource for MuzofondSource {
    fn source_id(&self) -> &str {
        "muzofond"
    }

    async fn search(
        &self,
        query: &str,
        _filter: &SearchFilter,
    ) -> Result<Vec<CanonicalTrack>, SourceError> {
        let entries = self.search_entries(query).await?;
        let mut tracks = Vec::new();
        for entry in entries {
            // Never expose 30-second snippets/ringtones as full tracks.
            if entry.duration_ms > 0 && entry.duration_ms < MIN_TRACK_DURATION_MS {
                continue;
            }
            remember_stream_url(&entry.id, &entry.stream_url);
            let mut track = CanonicalTrack::new(entry.title, vec![entry.artist]);
            track.duration_ms = entry.duration_ms;
            track.cover_url = entry.cover_url;
            track.source_hints.insert("muzofond".into(), entry.id);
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
            .get("muzofond")
            .map(String::as_str)
            .map(str::trim)
            .filter(|id| !id.is_empty() && id.bytes().all(|byte| byte.is_ascii_digit()))
            .map(ToOwned::to_owned);
        let mut stream_url: Option<String> = None;
        if let Some(id) = hinted_id {
            let cached = stream_url_cache()
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .get(&id)
                .cloned()
                .filter(|url| is_allowed_stream_url(url));
            match cached {
                Some(url) => stream_url = Some(url),
                None => {
                    if let Ok(url) = self.lookup_stream_url(&id, track).await {
                        stream_url = Some(url);
                    }
                }
            }
        }
        if stream_url.is_none() {
            // Metadata-only tracks (e.g. Deezer/iTunes cards without a Muzofond hint) are matched
            // through the public search so the whole library plays full tracks without keys.
            let query = format!(
                "{} {}",
                track
                    .artists
                    .first()
                    .map(|artist| artist.trim())
                    .unwrap_or_default(),
                track.title.trim()
            );
            if let Ok(entries) = self.search_entries(query.trim()).await {
                if let Some(entry) = select_best_entry(track, &entries) {
                    remember_stream_url(&entry.id, &entry.stream_url);
                    stream_url = Some(entry.stream_url.clone());
                }
            }
        }
        let Some(stream_url) = stream_url else {
            return Err(SourceError::NotFound);
        };
        if !is_allowed_stream_url(&stream_url) {
            return Err(SourceError::Parse(
                "Muzofond: отклонён недопустимый URL потока".into(),
            ));
        }
        Ok(AudioStreamResult {
            url_or_path: stream_url,
            codec: AudioCodec::Mp3,
            container: "mp3".into(),
            bitrate_kbps: 320,
            sample_rate_hz: 44_100,
            bit_depth: None,
            replay_gain_db: None,
            source_id: "muzofond".into(),
            is_lossless: false,
            sponsorblock_skip_ranges: Vec::new(),
            headers: HashMap::from([
                ("User-Agent".to_string(), BROWSER_UA.to_string()),
                ("Referer".to_string(), "https://muzofond.fm/".to_string()),
            ]),
            expires_at_ms: None,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SEARCH_HTML: &str = r#"
<ul class="mainSongs unstyled songs">
  <li class="item" data-id="3041734" data-duration="284" data-img="/img/albums/373841_small.jpg">
    <div class="actions"><ul>
      <li class="play" data-id="3041734" data-url="https://dl3s5.muzofond.fm/aHR0cHM6Ly9leGFtcGxl"></li>
    </ul></div>
    <div class="trackTitle">
      <a href="https://muzofond.fm/collections/artists/x"><span class="artist">Кино</span></a> -
      <a href="https://muzofond.fm/track/3041734"><span class="track">Группа крови</span></a>
    </div>
  </li>
  <li class="item" data-id="4427222" data-duration="33" data-img="/img/collections/1_small.jpg">
    <li class="play" data-id="4427222" data-url="https://dl3s5.muzofond.fm/c2hvcnQ="></li>
    <span class="artist">The Weeknd</span>
    <span class="track">Blinding Lights (Remix) &amp; Edit</span>
  </li>
  <li class="item" data-id="999" data-duration="200" data-img="https://cdn.muzofond.fm/x.jpg">
    <li class="play" data-id="999" data-url="https://evil.invalid/x.mp3"></li>
    <span class="artist">A &quot;B&quot;</span>
    <span class="track">Song</span>
  </li>
</ul>"#;

    #[test]
    fn parses_search_cards_and_entities() {
        let entries = parse_muzofond_tracks(SEARCH_HTML, "https://muzofond.fm/");
        assert_eq!(entries.len(), 3);
        assert_eq!(entries[0].id, "3041734");
        assert_eq!(entries[0].title, "Группа крови");
        assert_eq!(entries[0].artist, "Кино");
        assert_eq!(entries[0].duration_ms, 284_000);
        assert_eq!(
            entries[0].cover_url.as_deref(),
            Some("https://muzofond.fm/img/albums/373841_small.jpg")
        );
        assert!(is_allowed_stream_url(&entries[0].stream_url));
        assert_eq!(entries[1].title, "Blinding Lights (Remix) & Edit");
        assert_eq!(entries[2].artist, "A \"B\"");
        assert!(!is_allowed_stream_url(&entries[2].stream_url));
        assert!(parse_muzofond_tracks("<html></html>", "https://muzofond.fm").is_empty());
    }

    #[test]
    fn validates_stream_hosts_and_track_page_urls() {
        assert!(is_allowed_stream_url(
            "https://dl3s5.muzofond.fm/aHR0cHM6Ly9leGFtcGxl"
        ));
        assert!(!is_allowed_stream_url("http://dl3s5.muzofond.fm/x"));
        assert!(!is_allowed_stream_url("https://muzofond.fm.evil.com/x.mp3"));
        assert!(!is_allowed_stream_url("https://evil.invalid/x.mp3"));
        assert_eq!(
            parse_track_page_stream_url(
                r#"<li class="play" data-url="https://evil.invalid/a.mp3"></li><li class="play" data-url="https://dl3s4.muzofond.fm/abc"></li>"#
            )
            .as_deref(),
            Some("https://dl3s4.muzofond.fm/abc")
        );
        assert!(parse_track_page_stream_url("<html></html>").is_none());
    }

    #[tokio::test]
    async fn search_filters_short_previews_and_resolves_cached_stream() {
        let server = crate::test_http::MockServer::start(|request| {
            // The search path is percent-encoded; verify the request path is routed to the mock.
            if request.path.starts_with("/music/") {
                crate::test_http::MockResponse::html(SEARCH_HTML)
            } else {
                crate::test_http::MockResponse::text(404, "text/plain", "")
            }
        })
        .await;
        let client = crate::test_http::network_client();
        let source = MuzofondSource::new(client, server.base_url());
        let filter = SearchFilter {
            limit: 10,
            include_explicit: true,
            country: None,
        };
        let tracks = source.search("Кино Группа крови", &filter).await.unwrap();
        // The 33-second snippet is dropped; the two full entries remain.
        assert_eq!(tracks.len(), 2, "{tracks:?}");
        assert_eq!(tracks[0].title, "Группа крови");
        assert_eq!(tracks[0].duration_ms, 284_000);
        assert_eq!(tracks[0].source_hints["muzofond"], "3041734");
        let stream = source
            .resolve_stream(&tracks[0], &QualityProfile::default())
            .await
            .unwrap();
        assert_eq!(stream.source_id, "muzofond");
        assert_eq!(stream.codec, AudioCodec::Mp3);
        assert!(stream.url_or_path.starts_with("https://dl3s5.muzofond.fm/"));
        // The third entry had a foreign stream URL, so it must not resolve.
        let err = source
            .resolve_stream(&tracks[1], &QualityProfile::default())
            .await
            .unwrap_err();
        assert!(err.to_string().contains("Muzofond"), "{err}");
        let unknown = CanonicalTrack::new("Song", vec!["Artist".into()]);
        let err = source
            .resolve_stream(&unknown, &QualityProfile::default())
            .await
            .unwrap_err();
        assert!(matches!(err, SourceError::NotFound), "{err}");
    }

    #[tokio::test]
    async fn resolves_metadata_only_track_through_search_without_hint() {
        let server = crate::test_http::MockServer::start(|request| {
            if request.path.starts_with("/music/") {
                crate::test_http::MockResponse::html(SEARCH_HTML)
            } else {
                crate::test_http::MockResponse::text(404, "text/plain", "")
            }
        })
        .await;
        let client = crate::test_http::network_client();
        let source = MuzofondSource::new(client, server.base_url());
        let mut track = CanonicalTrack::new("Группа крови", vec!["Кино".into()]);
        track.duration_ms = 285_000;
        let stream = source
            .resolve_stream(&track, &QualityProfile::default())
            .await
            .unwrap();
        assert_eq!(stream.source_id, "muzofond");
        assert_eq!(
            stream.url_or_path,
            "https://dl3s5.muzofond.fm/aHR0cHM6Ly9leGFtcGxl"
        );
        assert_eq!(
            stream.headers.get("Referer").map(String::as_str),
            Some("https://muzofond.fm/")
        );

        // Same title but a duration far outside the ±12 s window must not be accepted.
        let mut long = CanonicalTrack::new("Группа крови", vec!["Кино".into()]);
        long.duration_ms = 420_000;
        let err = source
            .resolve_stream(&long, &QualityProfile::default())
            .await
            .unwrap_err();
        assert!(matches!(err, SourceError::NotFound), "{err}");

        // A different title must never resolve to an unrelated card.
        let other = CanonicalTrack::new("Another Song", vec!["Кино".into()]);
        let err = source
            .resolve_stream(&other, &QualityProfile::default())
            .await
            .unwrap_err();
        assert!(matches!(err, SourceError::NotFound), "{err}");
    }
}
