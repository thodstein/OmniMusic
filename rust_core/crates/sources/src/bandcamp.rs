//! Level 5 source: Bandcamp public web search + track page `data-tralbum` stream extraction.
//! No API key required; HTML may be protected by a client challenge from some networks, in which
//! case the source returns an explicit parse/network error and the cascade falls through.

use std::collections::HashMap;

use async_trait::async_trait;
use core_models::{AudioCodec, AudioStreamResult, CanonicalTrack, QualityProfile, SearchFilter};
use network::NetworkClient;
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};
use plugin_traits::{MusicSource, SourceError};
use serde_json::Value;

const BROWSER_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

#[derive(Debug, Clone)]
pub struct BandcampSource {
    network: NetworkClient,
    base_url: String,
}

impl BandcampSource {
    pub fn new(network: NetworkClient, base_url: impl Into<String>) -> Self {
        Self {
            network,
            base_url: base_url.into().trim_end_matches('/').to_string(),
        }
    }

    fn headers() -> HashMap<String, String> {
        let mut h = HashMap::new();
        h.insert("User-Agent".into(), BROWSER_UA.into());
        h.insert("Accept-Language".into(), "en-US,en;q=0.9".into());
        h
    }
}

#[async_trait]
impl MusicSource for BandcampSource {
    fn source_id(&self) -> &str {
        "bandcamp"
    }

    async fn search(
        &self,
        query: &str,
        filter: &SearchFilter,
    ) -> Result<Vec<CanonicalTrack>, SourceError> {
        if query.trim().is_empty() {
            return Ok(Vec::new());
        }
        let url = format!(
            "{}/search?q={}&item_type=t",
            self.base_url,
            utf8_percent_encode(query.trim(), NON_ALPHANUMERIC)
        );
        let html = self
            .network
            .get_text(&url, &Self::headers())
            .await
            .map_err(|e| SourceError::Network(e.to_string()))?;
        if html.to_lowercase().contains("client challenge") {
            return Err(SourceError::Network(
                "bandcamp returned a client challenge".into(),
            ));
        }
        let mut tracks = parse_bandcamp_search(&html, &self.base_url);
        let limit = if filter.limit == 0 {
            20
        } else {
            filter.limit as usize
        };
        tracks.truncate(limit);
        Ok(tracks)
    }

    async fn resolve_stream(
        &self,
        track: &CanonicalTrack,
        _quality: &QualityProfile,
    ) -> Result<AudioStreamResult, SourceError> {
        let hint = track
            .source_hints
            .get("bandcamp")
            .ok_or_else(|| SourceError::Unsupported("track has no bandcamp hint".into()))?;
        let url = if hint.starts_with("http://") || hint.starts_with("https://") {
            hint.clone()
        } else {
            format!("https://{hint}")
        };
        let html = self
            .network
            .get_text(&url, &Self::headers())
            .await
            .map_err(|e| SourceError::Network(e.to_string()))?;
        let (stream_url, _title, _is_mp3_128) = parse_bandcamp_tralbum(&html)?;
        Ok(AudioStreamResult {
            url_or_path: stream_url,
            codec: AudioCodec::Mp3,
            container: "mp3".into(),
            bitrate_kbps: 128,
            sample_rate_hz: 44_100,
            bit_depth: None,
            replay_gain_db: None,
            source_id: "bandcamp".into(),
            is_lossless: false,
            sponsorblock_skip_ranges: vec![],
            headers: HashMap::new(),
            expires_at_ms: None,
        })
    }
}

/// Parses Bandcamp search result HTML into canonical tracks. `source_hints["bandcamp"]` stores
/// `host/path` without a scheme (never a URL in the database).
pub fn parse_bandcamp_search(html: &str, base_url: &str) -> Vec<CanonicalTrack> {
    let mut out = Vec::new();
    let mut rest = html;
    while let Some(idx) = rest.find("class=\"heading\"") {
        let after = &rest[idx..];
        let block_end = after.find("</li>").unwrap_or(after.len());
        let block = &after[..block_end];
        let Some((href, title)) = find_first_link(block) else {
            rest = &after[block_end..];
            continue;
        };
        let href = html_unescape(&href);
        let title = clean_text(&html_unescape(&title));
        let clean_url = strip_tracking(&href);
        let hint = clean_url
            .trim_start_matches("https://")
            .trim_start_matches("http://")
            .to_string();
        if hint.is_empty() || title.is_empty() {
            rest = &after[block_end..];
            continue;
        }
        let artist = block
            .find("class=\"subhead\"")
            .map(|sub_idx| &block[sub_idx..])
            .and_then(|sub| find_first_link(sub).map(|(_, name)| clean_text(&html_unescape(&name))))
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "Bandcamp artist".into());
        let artist = artist
            .strip_prefix("by ")
            .unwrap_or(&artist)
            .trim()
            .to_string();
        let mut track = CanonicalTrack::new(title, vec![artist]);
        track.source_hints.insert("bandcamp".into(), hint);
        if clean_url.starts_with(base_url) || clean_url.contains("bandcamp.com") {
            out.push(track);
        }
        rest = &after[block_end..];
    }
    out
}

/// Extracts the first playable stream URL from a Bandcamp track/album page (`data-tralbum`).
pub fn parse_bandcamp_tralbum(html: &str) -> Result<(String, Option<String>, bool), SourceError> {
    let marker = "data-tralbum=\"";
    let idx = html
        .find(marker)
        .ok_or_else(|| SourceError::Parse("bandcamp page has no data-tralbum".into()))?;
    let rest = &html[idx + marker.len()..];
    let Some(end) = rest.find('"') else {
        return Err(SourceError::Parse(
            "unterminated data-tralbum attribute".into(),
        ));
    };
    let raw = html_unescape(&rest[..end]);
    let value: Value = serde_json::from_str(&raw)
        .map_err(|e| SourceError::Parse(format!("invalid data-tralbum JSON: {e}")))?;
    let infos = value
        .get("trackinfo")
        .and_then(Value::as_array)
        .ok_or_else(|| SourceError::Parse("data-tralbum has no trackinfo".into()))?;
    for info in infos {
        if let Some(url) = info
            .pointer("/file/mp3-128")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
        {
            let title = info
                .get("title")
                .and_then(Value::as_str)
                .map(ToOwned::to_owned);
            return Ok((url.to_string(), title, true));
        }
    }
    Err(SourceError::NotFound)
}

fn find_first_link(block: &str) -> Option<(String, String)> {
    let a_start = block.find("<a ")?;
    let tag_rest = &block[a_start..];
    let href_idx = tag_rest.find("href=\"")?;
    let href_rest = &tag_rest[href_idx + 6..];
    let href_end = href_rest.find('"')?;
    let href = href_rest[..href_end].to_string();
    let text_start = tag_rest.find('>')? + 1;
    let text_rest = &tag_rest[text_start..];
    let text_end = text_rest.find("</a>")?;
    Some((href, text_rest[..text_end].to_string()))
}

fn clean_text(input: &str) -> String {
    let mut out = String::new();
    let mut in_tag = false;
    for ch in input.chars() {
        match ch {
            '<' => in_tag = true,
            '>' => in_tag = false,
            _ if !in_tag => out.push(ch),
            _ => {}
        }
    }
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn strip_tracking(url: &str) -> String {
    let base = url.split(&['?', '#'][..]).next().unwrap_or(url);
    base.trim_end_matches('/').to_string()
}

fn html_unescape(input: &str) -> String {
    input
        .replace("&amp;", "&")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&nbsp;", " ")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_search_result_blocks_without_url_in_hint() {
        let html = r#"
        <li class="searchresult data-search">
          <div class="result-info">
            <div class="heading"><a class="itemurl" href="https://artist.bandcamp.com/track/song-one?from=search&amp;search_item_id=1">Song One</a></div>
            <div class="subhead">by <a href="https://artist.bandcamp.com">The Artist</a></div>
          </div>
        </li>
        <li class="searchresult data-search">
          <div class="heading"><a href="https://other.bandcamp.com/track/song-two">Song Two</a></div>
          <div class="subhead">by <a href="https://other.bandcamp.com">Other</a></div>
        </li>"#;
        let tracks = parse_bandcamp_search(html, "https://bandcamp.com");
        assert_eq!(tracks.len(), 2);
        assert_eq!(tracks[0].title, "Song One");
        assert_eq!(tracks[0].artists, vec!["The Artist"]);
        assert_eq!(
            tracks[0].source_hints["bandcamp"],
            "artist.bandcamp.com/track/song-one"
        );
        assert!(!tracks[0].source_hints["bandcamp"].contains("://"));
    }

    #[test]
    fn extracts_stream_url_from_data_tralbum_attribute() {
        let tralbum = r#"{"trackinfo":[{"title":"Song One","file":{"mp3-128":"https://p4.bcbits.com/download/track/stream.mp3"}}]}"#;
        let escaped = tralbum.replace('"', "&quot;");
        let html = format!("<html><div data-tralbum=\"{escaped}\"></div></html>");
        let (url, title, is_mp3) = parse_bandcamp_tralbum(&html).unwrap();
        assert_eq!(url, "https://p4.bcbits.com/download/track/stream.mp3");
        assert_eq!(title.as_deref(), Some("Song One"));
        assert!(is_mp3);
        assert!(parse_bandcamp_tralbum("<html></html>").is_err());
    }
}
