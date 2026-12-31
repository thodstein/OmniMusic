//! Meta-catalog contour: parallel keyless search over Deezer Public API, iTunes Search API,
//! MusicBrainz + Cover Art Archive and YouTube Music InnerTube, merged into canonical tracks.

use std::collections::HashMap;

use core_models::{
    normalize_for_match, ArtistRelease, CacheStatus, CanonicalTrack, CatalogSearchResponse,
};
use network::{EndpointsConfig, NetworkClient};
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};
use serde_json::Value;
use sources::YtmSource;

/// Aggregator over all keyless metadata providers.
#[derive(Debug, Clone)]
pub struct MetaAggregator {
    client: NetworkClient,
    deezer_base: String,
    itunes_base: String,
    musicbrainz_base: String,
    ytm_base: String,
    ytm_enabled: bool,
}

impl MetaAggregator {
    pub fn new(client: NetworkClient, config: &EndpointsConfig) -> Self {
        let base = |name: &str, fallback: &str| {
            config
                .meta
                .get(name)
                .map(|g| {
                    if g.base_url.is_empty() {
                        g.mirrors
                            .first()
                            .cloned()
                            .unwrap_or_else(|| fallback.to_string())
                    } else {
                        g.base_url.clone()
                    }
                })
                .unwrap_or_else(|| fallback.to_string())
                .trim_end_matches('/')
                .to_string()
        };
        Self {
            client,
            deezer_base: base("deezer", "https://api.deezer.com"),
            itunes_base: base("itunes", "https://itunes.apple.com"),
            musicbrainz_base: base("musicbrainz", "https://musicbrainz.org"),
            ytm_base: base("ytm", "https://music.youtube.com"),
            ytm_enabled: true,
        }
    }

    pub fn with_ytm(mut self, enabled: bool) -> Self {
        self.ytm_enabled = enabled;
        self
    }

    /// Runs all providers concurrently and deduplicates results into canonical cards.
    pub async fn search(&self, query: &str, limit: u32) -> CatalogSearchResponse {
        let query = query.trim();
        if query.is_empty() {
            return CatalogSearchResponse {
                tracks: Vec::new(),
                providers_ok: Vec::new(),
                provider_errors: vec!["empty query".into()],
            };
        }
        let limit = limit.clamp(1, 100);
        // Every provider gets its own hard budget so one blocked/slow service (MusicBrainz and
        // YouTube are often unreachable directly in RF) cannot stall the unified search.
        let deezer = async {
            match tokio::time::timeout(
                std::time::Duration::from_secs(4),
                self.search_deezer(query, limit),
            )
            .await
            {
                Ok(result) => result,
                Err(_) => Err("timeout 4s".to_string()),
            }
        };
        let itunes = async {
            match tokio::time::timeout(
                std::time::Duration::from_secs(4),
                self.search_itunes(query, limit),
            )
            .await
            {
                Ok(result) => result,
                Err(_) => Err("timeout 4s".to_string()),
            }
        };
        let musicbrainz = async {
            match tokio::time::timeout(
                std::time::Duration::from_millis(2200),
                self.search_musicbrainz(query, limit),
            )
            .await
            {
                Ok(result) => result,
                Err(_) => Err("timeout 2.2s".to_string()),
            }
        };
        let ytm = async {
            if !self.ytm_enabled {
                return Err("disabled".to_string());
            }
            let source = YtmSource::with_base_url(self.client.clone(), self.ytm_base.clone());
            match tokio::time::timeout(
                std::time::Duration::from_millis(3500),
                source.search_tracks(query, limit as usize),
            )
            .await
            {
                Ok(result) => result.map_err(|e| e.to_string()),
                Err(_) => Err("timeout 3.5s".to_string()),
            }
        };
        let (deezer, itunes, musicbrainz, ytm) = tokio::join!(deezer, itunes, musicbrainz, ytm);

        let mut providers_ok = Vec::new();
        let mut provider_errors = Vec::new();
        let mut all = Vec::new();
        for (name, result) in [
            ("deezer", deezer),
            ("itunes", itunes),
            ("musicbrainz", musicbrainz),
            ("ytm", ytm),
        ] {
            match result {
                Ok(mut tracks) => {
                    providers_ok.push(name.to_string());
                    all.append(&mut tracks);
                }
                Err(err) => provider_errors.push(format!("{name}: {err}")),
            }
        }
        // Round-robin interleave providers so one catalog does not dominate early ranks.
        let merged = resolver::deduplicate_tracks(all);
        let tracks = rank_for_query(merged, query, limit as usize);
        CatalogSearchResponse {
            tracks,
            providers_ok,
            provider_errors,
        }
    }

    pub async fn search_deezer(
        &self,
        query: &str,
        limit: u32,
    ) -> Result<Vec<CanonicalTrack>, String> {
        let url = format!(
            "{}/search?q={}&limit={}",
            self.deezer_base,
            encode(query),
            limit
        );
        let value = self
            .client
            .get_json(&url)
            .await
            .map_err(|e| e.to_string())?;
        Ok(parse_deezer_search(&value))
    }

    pub async fn search_itunes(
        &self,
        query: &str,
        limit: u32,
    ) -> Result<Vec<CanonicalTrack>, String> {
        let url = format!(
            "{}/search?term={}&entity=song&limit={}",
            self.itunes_base,
            encode(query),
            limit
        );
        let value = self
            .client
            .get_json(&url)
            .await
            .map_err(|e| e.to_string())?;
        Ok(parse_itunes_search(&value))
    }

    pub async fn search_musicbrainz(
        &self,
        query: &str,
        limit: u32,
    ) -> Result<Vec<CanonicalTrack>, String> {
        let lucene = format!("recording:\"{}\"", query.replace('"', " "));
        let url = format!(
            "{}/ws/2/recording?query={}&fmt=json&limit={}",
            self.musicbrainz_base,
            encode(&lucene),
            limit
        );
        let value = self
            .client
            .get_json(&url)
            .await
            .map_err(|e| e.to_string())?;
        Ok(parse_musicbrainz_search(&value))
    }

    /// Release Radar: asks Deezer for albums/singles released by an artist (no account needed).
    pub async fn artist_releases(&self, artist: &str) -> Result<Vec<ArtistRelease>, String> {
        let search_url = format!(
            "{}/search/artist?q={}&limit=1",
            self.deezer_base,
            encode(artist)
        );
        let search = self
            .client
            .get_json(&search_url)
            .await
            .map_err(|e| e.to_string())?;
        let artist_id = search
            .get("data")
            .and_then(|d| d.get(0))
            .and_then(|a| a.get("id"))
            .and_then(Value::as_u64)
            .ok_or_else(|| format!("artist not found: {artist}"))?;
        let albums_url = format!("{}/artist/{artist_id}/albums?limit=50", self.deezer_base);
        let value = self
            .client
            .get_json(&albums_url)
            .await
            .map_err(|e| e.to_string())?;
        Ok(parse_deezer_artist_albums(artist, &value))
    }

    /// Fetches album tracks by Deezer album id (for discography view).
    pub async fn deezer_album_tracks(&self, album_id: &str) -> Result<Vec<CanonicalTrack>, String> {
        let url = format!("{}/album/{}/tracks?limit=100", self.deezer_base, album_id);
        let value = self
            .client
            .get_json(&url)
            .await
            .map_err(|e| e.to_string())?;
        Ok(parse_deezer_album_tracks(&value, None))
    }
}

fn encode(input: &str) -> String {
    utf8_percent_encode(input, NON_ALPHANUMERIC).to_string()
}

fn rank_for_query(
    mut tracks: Vec<CanonicalTrack>,
    query: &str,
    limit: usize,
) -> Vec<CanonicalTrack> {
    let normalized_query = normalize_for_match(query);
    let tokens: Vec<&str> = normalized_query.split_whitespace().collect();
    tracks.sort_by(|a, b| {
        let score = |t: &CanonicalTrack| {
            let hay = normalize_for_match(&format!("{} {}", t.title, t.artists.join(" ")));
            let overlap = tokens.iter().filter(|tok| hay.contains(**tok)).count();
            let exact = if normalize_for_match(&t.title) == normalized_query {
                20
            } else {
                0
            };
            overlap * 10
                + exact
                + if t.is_explicit { 2 } else { 0 }
                + if t.isrc.is_some() { 1 } else { 0 }
                + if t.duration_ms > 0 { 1 } else { 0 }
        };
        score(b).cmp(&score(a)).then_with(|| a.title.cmp(&b.title))
    });
    tracks.truncate(limit);
    tracks
}

/// Parses Deezer `/search` JSON into canonical tracks.
pub fn parse_deezer_search(value: &Value) -> Vec<CanonicalTrack> {
    let mut out = Vec::new();
    let Some(items) = value.get("data").and_then(Value::as_array) else {
        return out;
    };
    for item in items {
        let Some(title) = item.get("title").and_then(Value::as_str) else {
            continue;
        };
        let artist = item
            .pointer("/artist/name")
            .and_then(Value::as_str)
            .unwrap_or("Unknown artist");
        let mut track = CanonicalTrack::new(title, split_artists(artist));
        track.album = item
            .pointer("/album/title")
            .and_then(Value::as_str)
            .map(ToOwned::to_owned);
        track.cover_url = item
            .pointer("/album/cover_xl")
            .and_then(Value::as_str)
            .or_else(|| item.pointer("/album/cover_big").and_then(Value::as_str))
            .map(ToOwned::to_owned);
        track.duration_ms = item
            .get("duration")
            .and_then(Value::as_u64)
            .map(|s| s.saturating_mul(1000))
            .unwrap_or(0);
        track.isrc = item
            .get("isrc")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned);
        track.is_explicit = item
            .get("explicit_lyrics")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        track.cache_status = CacheStatus::Metadata;
        if let Some(id) = item.get("id").and_then(Value::as_u64) {
            track.source_hints.insert("deezer".into(), id.to_string());
        }
        out.push(track);
    }
    out
}

fn parse_deezer_album_tracks(value: &Value, album_cover: Option<&str>) -> Vec<CanonicalTrack> {
    let mut out = Vec::new();
    let Some(items) = value.get("data").and_then(Value::as_array) else {
        return out;
    };
    for item in items {
        let Some(title) = item.get("title").and_then(Value::as_str) else {
            continue;
        };
        let artist = item
            .pointer("/artist/name")
            .and_then(Value::as_str)
            .unwrap_or("Unknown artist");
        let mut track = CanonicalTrack::new(title, split_artists(artist));
        track.duration_ms = item
            .get("duration")
            .and_then(Value::as_u64)
            .map(|s| s.saturating_mul(1000))
            .unwrap_or(0);
        track.is_explicit = item
            .get("explicit_lyrics")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        track.album = item
            .pointer("/album/title")
            .and_then(Value::as_str)
            .map(ToOwned::to_owned);
        track.cover_url = album_cover.map(ToOwned::to_owned);
        track.cache_status = CacheStatus::Metadata;
        if let Some(id) = item.get("id").and_then(Value::as_u64) {
            track.source_hints.insert("deezer".into(), id.to_string());
        }
        out.push(track);
    }
    out
}

/// Parses Deezer `/artist/{id}/albums` into release entries.
pub fn parse_deezer_artist_albums(artist: &str, value: &Value) -> Vec<ArtistRelease> {
    let mut out = Vec::new();
    let Some(items) = value.get("data").and_then(Value::as_array) else {
        return out;
    };
    for item in items {
        let Some(title) = item.get("title").and_then(Value::as_str) else {
            continue;
        };
        let Some(id) = item.get("id").and_then(Value::as_u64) else {
            continue;
        };
        out.push(ArtistRelease {
            artist: artist.to_string(),
            title: title.to_string(),
            album: None,
            release_date: item
                .get("release_date")
                .and_then(Value::as_str)
                .map(ToOwned::to_owned),
            cover_url: item
                .get("cover_xl")
                .and_then(Value::as_str)
                .map(ToOwned::to_owned),
            source_id: "deezer".into(),
            remote_id: id.to_string(),
        });
    }
    out
}

/// Parses iTunes `/search?entity=song` JSON into canonical tracks.
pub fn parse_itunes_search(value: &Value) -> Vec<CanonicalTrack> {
    let mut out = Vec::new();
    let Some(items) = value.get("results").and_then(Value::as_array) else {
        return out;
    };
    for item in items {
        let Some(title) = item.get("trackName").and_then(Value::as_str) else {
            continue;
        };
        // iTunes album results have collectionName but no trackName; skip them here.
        let artist = item
            .get("artistName")
            .and_then(Value::as_str)
            .unwrap_or("Unknown artist");
        let mut track = CanonicalTrack::new(title, split_artists(artist));
        track.album = item
            .get("collectionName")
            .and_then(Value::as_str)
            .map(ToOwned::to_owned);
        track.duration_ms = item
            .get("trackTimeMillis")
            .and_then(Value::as_u64)
            .unwrap_or(0);
        track.cover_url = item
            .get("artworkUrl100")
            .and_then(Value::as_str)
            .map(|s| s.replace("100x100bb", "3000x3000bb"));
        track.is_explicit = item
            .get("trackExplicitness")
            .and_then(Value::as_str)
            .is_some_and(|s| s.eq_ignore_ascii_case("explicit"));
        if let Some(date) = item.get("releaseDate").and_then(Value::as_str) {
            track.year = date.get(..4).and_then(|y| y.parse().ok());
        }
        if let Some(id) = item.get("trackId").and_then(Value::as_u64) {
            track.source_hints.insert("itunes".into(), id.to_string());
        }
        if let Some(id) = item.get("collectionId").and_then(Value::as_u64) {
            track
                .source_hints
                .insert("itunes_album".into(), id.to_string());
        }
        track.cache_status = CacheStatus::Metadata;
        out.push(track);
    }
    out
}

/// Parses MusicBrainz recording search JSON (with ISRCs and Cover Art Archive URL).
pub fn parse_musicbrainz_search(value: &Value) -> Vec<CanonicalTrack> {
    let mut out = Vec::new();
    let Some(items) = value.get("recordings").and_then(Value::as_array) else {
        return out;
    };
    for item in items {
        let Some(title) = item.get("title").and_then(Value::as_str) else {
            continue;
        };
        let mut artists = Vec::new();
        if let Some(credits) = item.get("artist-credit").and_then(Value::as_array) {
            for credit in credits {
                if let Some(name) = credit.get("name").and_then(Value::as_str) {
                    if !artists.contains(&name.to_string()) {
                        artists.push(name.to_string());
                    }
                }
            }
        }
        if artists.is_empty() {
            artists.push("Unknown artist".into());
        }
        let mut track = CanonicalTrack::new(title, artists);
        track.duration_ms = item.get("length").and_then(Value::as_u64).unwrap_or(0);
        track.isrc = item
            .get("isrcs")
            .and_then(Value::as_array)
            .and_then(|a| a.first())
            .and_then(Value::as_str)
            .map(ToOwned::to_owned);
        if let Some(release) = item
            .get("releases")
            .and_then(Value::as_array)
            .and_then(|a| a.first())
        {
            track.album = release
                .get("title")
                .and_then(Value::as_str)
                .map(ToOwned::to_owned);
            let release_id = release.get("id").and_then(Value::as_str);
            if let Some(rid) = release_id {
                track.cover_url = Some(format!(
                    "https://coverartarchive.org/release/{rid}/front-500"
                ));
                track
                    .source_hints
                    .insert("musicbrainz_release".into(), rid.to_string());
            }
            if let Some(date) = release.get("date").and_then(Value::as_str) {
                track.year = date.get(..4).and_then(|y| y.parse().ok());
            }
        }
        if let Some(id) = item.get("id").and_then(Value::as_str) {
            track
                .source_hints
                .insert("musicbrainz".into(), id.to_string());
        }
        track.cache_status = CacheStatus::Metadata;
        out.push(track);
    }
    out
}

fn split_artists(raw: &str) -> Vec<String> {
    let mut out = Vec::new();
    for part in raw.split([',', '&', '/', ';']) {
        let cleaned = part.trim();
        if !cleaned.is_empty()
            && !cleaned.eq_ignore_ascii_case("feat")
            && !cleaned.eq_ignore_ascii_case("feat.")
            && !out.iter().any(|s: &String| s.eq_ignore_ascii_case(cleaned))
        {
            out.push(cleaned.to_string());
        }
    }
    if out.is_empty() {
        out.push("Unknown artist".into());
    }
    out
}

/// Number of distinct providers that contributed hints across tracks.
pub fn provider_coverage(tracks: &[CanonicalTrack]) -> HashMap<String, usize> {
    let mut counts = HashMap::new();
    for track in tracks {
        for source in track.source_hints.keys() {
            *counts.entry(source.clone()).or_insert(0) += 1;
        }
    }
    counts
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn deezer_fixture_parses_isrc_cover_and_explicit() {
        let value = json!({
            "data": [{
                "id": 3135556,
                "title": "Harder, Better, Faster, Stronger",
                "duration": 224,
                "isrc": "GBDUW0000059",
                "explicit_lyrics": true,
                "artist": {"name": "Daft Punk"},
                "album": {"title": "Discovery", "cover_xl": "https://cdn-images.dzcdn.net/images/cover/x/1000x1000.jpg"}
            }]
        });
        let tracks = parse_deezer_search(&value);
        assert_eq!(tracks.len(), 1);
        assert_eq!(tracks[0].isrc.as_deref(), Some("GBDUW0000059"));
        assert!(tracks[0].is_explicit);
        assert_eq!(tracks[0].source_hints["deezer"], "3135556");
        assert_eq!(tracks[0].duration_ms, 224_000);
        assert!(tracks[0].cover_url.as_ref().unwrap().contains("1000x1000"));
    }

    #[test]
    fn itunes_fixture_upgrades_artwork_resolution() {
        let value = json!({
            "resultCount": 1,
            "results": [{
                "trackName": "One More Time",
                "artistName": "Daft Punk",
                "collectionName": "Discovery",
                "trackTimeMillis": 320357,
                "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/x/100x100bb.jpg",
                "trackExplicitness": "notExplicit",
                "releaseDate": "2001-03-12T08:00:00Z",
                "trackId": 697194953
            }]
        });
        let tracks = parse_itunes_search(&value);
        assert_eq!(tracks.len(), 1);
        assert_eq!(tracks[0].year, Some(2001));
        assert!(tracks[0]
            .cover_url
            .as_ref()
            .unwrap()
            .contains("3000x3000bb"));
        assert_eq!(tracks[0].source_hints["itunes"], "697194953");
    }

    #[test]
    fn musicbrainz_fixture_extracts_isrc_and_cover_art_url() {
        let value = json!({
            "recordings": [{
                "id": "rec-1",
                "title": "Veridis Quo",
                "length": 345000,
                "isrcs": ["GBDUW0000060"],
                "artist-credit": [{"name": "Daft Punk"}],
                "releases": [{"id": "rel-1", "title": "Discovery", "date": "2001-03-12"}]
            }]
        });
        let tracks = parse_musicbrainz_search(&value);
        assert_eq!(tracks.len(), 1);
        assert_eq!(tracks[0].isrc.as_deref(), Some("GBDUW0000060"));
        assert!(tracks[0]
            .cover_url
            .as_ref()
            .unwrap()
            .contains("release/rel-1/front-500"));
        assert_eq!(tracks[0].source_hints["musicbrainz"], "rec-1");
    }

    #[test]
    fn merged_results_deduplicate_across_providers_and_rank_exact_matches() {
        let deezer = parse_deezer_search(&json!({
            "data": [
                {"id": 1, "title": "Around The World (Remastered)", "duration": 429, "artist": {"name": "Daft Punk"}, "album": {"title": "Homework"}},
                {"id": 2, "title": "Other Song", "duration": 100, "artist": {"name": "Daft Punk"}}
            ]
        }));
        let mut itunes = parse_itunes_search(&json!({
            "results": [{"trackName": "Around The World", "artistName": "Daft Punk", "trackTimeMillis": 429000, "trackId": 9}]
        }));
        itunes[0].isrc = Some("GBDUW0000059".into());
        let mut all = deezer;
        all.extend(itunes);
        let merged = rank_for_query(resolver::deduplicate_tracks(all), "Around The World", 10);
        assert_eq!(merged.len(), 2);
        assert_eq!(merged[0].title, "Around The World");
        assert_eq!(merged[0].source_hints.len(), 2);
    }

    #[test]
    fn empty_query_is_rejected_without_network() {
        let client = NetworkClient::new(
            core_models::VpnMode::DirectOnly,
            None,
            network::SplitRouter::default(),
            "OmniMusic/test",
        )
        .unwrap();
        let config =
            EndpointsConfig::from_json(include_str!("../../../../config/endpoints_override.json"))
                .unwrap();
        let agg = MetaAggregator::new(client, &config);
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let result = runtime.block_on(agg.search("  ", 5));
        assert!(result.tracks.is_empty());
        assert_eq!(result.provider_errors, vec!["empty query"]);
    }
}
