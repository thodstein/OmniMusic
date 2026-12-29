//! Podcast & audiobook discovery: iTunes Search API + RSS/Atom feed parsing.
//!
//! Episode audio URLs are feed enclosures returned transiently for playback; they are never stored
//! in SQLite (same policy as track stream URLs).

use std::time::Duration;

use core_models::{PodcastEpisode, PodcastFeed, PodcastShow};
use md5::{Digest, Md5};
use network::NetworkClient;
use plugin_traits::SourceError;
use quick_xml::events::{BytesStart, Event};
use quick_xml::Reader;
use serde_json::Value;
use tokio::io::AsyncWriteExt;

pub const ITUNES_DEFAULT_BASE_URL: &str = "https://itunes.apple.com";
const USER_AGENT: &str = "OmniMusic/0.2 (Android/Windows; +https://github.com/thodstein/OmniMusic)";
const MAX_EPISODES: usize = 500;

#[derive(Clone)]
pub struct PodcastClient {
    network: NetworkClient,
    itunes_base: String,
}

impl PodcastClient {
    pub fn new(network: NetworkClient) -> Self {
        Self {
            network,
            itunes_base: ITUNES_DEFAULT_BASE_URL.to_string(),
        }
    }

    pub fn with_itunes_base(mut self, base: impl Into<String>) -> Self {
        self.itunes_base = base.into().trim_end_matches('/').to_string();
        self
    }

    /// Searches podcasts via the public iTunes Search API.
    pub async fn search(&self, query: &str, limit: u32) -> Result<Vec<PodcastShow>, SourceError> {
        let query = query.trim();
        if query.is_empty() {
            return Ok(Vec::new());
        }
        let encoded: String = url::form_urlencoded::byte_serialize(query.as_bytes()).collect();
        let url = format!(
            "{}/search?term={encoded}&media=podcast&entity=podcast&limit={}",
            self.itunes_base,
            limit.clamp(1, 50)
        );
        let value = get_json(&self.network, &url).await?;
        Ok(parse_itunes_podcast_search(&value))
    }

    /// Fetches and parses an RSS/Atom podcast feed.
    pub async fn fetch_feed(&self, feed_url: &str) -> Result<PodcastFeed, SourceError> {
        let feed_url = feed_url.trim();
        if !(feed_url.starts_with("http://") || feed_url.starts_with("https://")) {
            return Err(SourceError::Unsupported(
                "podcast feed URL must start with http(s)://".into(),
            ));
        }
        let (client, _) = self
            .network
            .client_for_url(feed_url)
            .map_err(|err| SourceError::Network(err.to_string()))?;
        let response = client
            .get(feed_url)
            .header(reqwest::header::USER_AGENT, USER_AGENT)
            .timeout(Duration::from_secs(20))
            .send()
            .await
            .map_err(|err| SourceError::Network(err.to_string()))?;
        let status = response.status();
        if !status.is_success() {
            return Err(SourceError::Network(format!(
                "podcast feed HTTP {}",
                status.as_u16()
            )));
        }
        let body = response
            .text()
            .await
            .map_err(|err| SourceError::Network(err.to_string()))?;
        parse_podcast_feed(&body, feed_url)
    }

    /// Downloads an episode enclosure to `dest_path` (atomic `.part` rename). Returns bytes written.
    pub async fn download_episode(
        &self,
        audio_url: &str,
        dest_path: &str,
    ) -> Result<u64, SourceError> {
        if !(audio_url.starts_with("http://") || audio_url.starts_with("https://")) {
            return Err(SourceError::Unsupported(
                "episode audio URL must start with http(s)://".into(),
            ));
        }
        if dest_path.trim().is_empty() {
            return Err(SourceError::Unsupported("empty destination path".into()));
        }
        let (client, _) = self
            .network
            .client_for_url(audio_url)
            .map_err(|err| SourceError::Network(err.to_string()))?;
        let mut response = client
            .get(audio_url)
            .header(reqwest::header::USER_AGENT, USER_AGENT)
            .timeout(Duration::from_secs(60))
            .send()
            .await
            .map_err(|err| SourceError::Network(err.to_string()))?;
        let status = response.status();
        if !status.is_success() {
            return Err(SourceError::Network(format!(
                "episode download HTTP {}",
                status.as_u16()
            )));
        }
        let target = std::path::Path::new(dest_path);
        if let Some(parent) = target.parent() {
            tokio::fs::create_dir_all(parent)
                .await
                .map_err(|err| SourceError::Parse(format!("create directory: {err}")))?;
        }
        let part_path = format!("{dest_path}.part");
        let mut file = tokio::fs::File::create(&part_path)
            .await
            .map_err(|err| SourceError::Parse(format!("create episode file: {err}")))?;
        let mut written = 0u64;
        while let Some(chunk) = response
            .chunk()
            .await
            .map_err(|err| SourceError::Network(err.to_string()))?
        {
            file.write_all(&chunk)
                .await
                .map_err(|err| SourceError::Parse(format!("write episode: {err}")))?;
            written += chunk.len() as u64;
        }
        file.flush()
            .await
            .map_err(|err| SourceError::Parse(format!("flush episode: {err}")))?;
        drop(file);
        tokio::fs::rename(&part_path, target)
            .await
            .map_err(|err| SourceError::Parse(format!("finalize episode: {err}")))?;
        Ok(written)
    }
}

async fn get_json(network: &NetworkClient, url: &str) -> Result<Value, SourceError> {
    let (client, _) = network
        .client_for_url(url)
        .map_err(|err| SourceError::Network(err.to_string()))?;
    let response = client
        .get(url)
        .header(reqwest::header::USER_AGENT, USER_AGENT)
        .timeout(Duration::from_secs(15))
        .send()
        .await
        .map_err(|err| SourceError::Network(err.to_string()))?;
    let status = response.status();
    if !status.is_success() {
        return Err(SourceError::Network(format!(
            "podcast search HTTP {}",
            status.as_u16()
        )));
    }
    response
        .json::<Value>()
        .await
        .map_err(|err| SourceError::Parse(format!("podcast search JSON: {err}")))
}

/// Parses iTunes Search API podcast results into show contracts.
pub fn parse_itunes_podcast_search(value: &Value) -> Vec<PodcastShow> {
    let Some(results) = value.get("results").and_then(Value::as_array) else {
        return Vec::new();
    };
    let mut shows = Vec::new();
    for item in results {
        let title = item
            .get("collectionName")
            .and_then(Value::as_str)
            .unwrap_or("")
            .trim()
            .to_string();
        let Some(feed_url) = item
            .get("feedUrl")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|url| url.starts_with("http"))
        else {
            continue;
        };
        if title.is_empty() {
            continue;
        }
        let id = item
            .get("collectionId")
            .and_then(|value| {
                value
                    .as_i64()
                    .map(|id| id.to_string())
                    .or_else(|| value.as_str().map(ToOwned::to_owned))
            })
            .unwrap_or_else(|| format!("podcast-show:{}", md5_hex(feed_url.as_bytes())));
        let artwork_url = item
            .get("artworkUrl600")
            .or_else(|| item.get("artworkUrl100"))
            .and_then(Value::as_str)
            .filter(|url| url.starts_with("http"))
            .map(ToOwned::to_owned);
        shows.push(PodcastShow {
            id: format!("itunes:{id}"),
            title,
            author: item
                .get("artistName")
                .and_then(Value::as_str)
                .unwrap_or("")
                .trim()
                .to_string(),
            feed_url: feed_url.to_string(),
            artwork_url,
            description: String::new(),
            episode_count: item
                .get("trackCount")
                .and_then(Value::as_u64)
                .unwrap_or(0)
                .min(u32::MAX as u64) as u32,
        });
    }
    shows
}

/// Exports podcast subscriptions as OPML 2.0 (for other podcast clients).
pub fn export_opml(shows: &[PodcastShow]) -> String {
    let mut out = String::from(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<opml version=\"2.0\">\n  <head><title>OmniMusic Podcasts</title></head>\n  <body>\n",
    );
    for show in shows {
        out.push_str(&format!(
            "    <outline type=\"rss\" text=\"{}\" title=\"{}\" xmlUrl=\"{}\"",
            xml_escape(&show.title),
            xml_escape(&show.title),
            xml_escape(&show.feed_url)
        ));
        if let Some(artwork) = &show.artwork_url {
            out.push_str(&format!(" image=\"{}\"", xml_escape(artwork)));
        }
        out.push_str("/>\n");
    }
    out.push_str("  </body>\n</opml>\n");
    out
}

/// Parses OPML 2.0 outlines with `xmlUrl` into podcast subscriptions (deduplicated by URL).
pub fn parse_opml(xml: &str) -> Vec<PodcastShow> {
    let mut reader = Reader::from_str(xml);
    reader.config_mut().trim_text(true);
    let mut shows = Vec::new();
    let mut seen = std::collections::HashSet::new();
    loop {
        match reader.read_event() {
            Ok(Event::Start(event)) | Ok(Event::Empty(event)) => {
                if !name_is(&event, "outline") {
                    continue;
                }
                let feed_url = attribute(&event, "xmlUrl")
                    .or_else(|| attribute(&event, "xmlurl"))
                    .or_else(|| attribute(&event, "url"))
                    .unwrap_or_default();
                if !(feed_url.starts_with("http://") || feed_url.starts_with("https://")) {
                    continue;
                }
                if !seen.insert(feed_url.clone()) {
                    continue;
                }
                let title = attribute(&event, "title")
                    .or_else(|| attribute(&event, "text"))
                    .unwrap_or_else(|| "Podcast".to_string());
                let artwork_url = attribute(&event, "image").filter(|url| url.starts_with("http"));
                shows.push(PodcastShow {
                    id: format!("feed:{}", md5_hex(feed_url.as_bytes())),
                    title: title.trim().to_string(),
                    author: String::new(),
                    feed_url,
                    artwork_url,
                    description: String::new(),
                    episode_count: 0,
                });
            }
            Ok(Event::Eof) | Err(_) => break,
            Ok(_) => {}
        }
    }
    shows
}

fn xml_escape(value: &str) -> String {
    value
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
        .replace('\'', "&apos;")
}

#[derive(Default)]
struct EpisodeBuilder {
    title: String,
    description: String,
    audio_url: Option<String>,
    duration_text: String,
    date_text: String,
    guid: String,
    artwork_url: Option<String>,
}

impl EpisodeBuilder {
    fn finish(self, show_title: &str, feed_artwork: &Option<String>) -> Option<PodcastEpisode> {
        let title = clean_text(&self.title);
        let audio_url = self.audio_url?;
        let audio_url = audio_url.trim().to_string();
        if title.is_empty() || !audio_url.starts_with("http") {
            return None;
        }
        let guid = self.guid.trim();
        let id = if guid.is_empty() {
            format!("podcast:{}", md5_hex(audio_url.as_bytes()))
        } else {
            format!("podcast:{}", md5_hex(guid.as_bytes()))
        };
        Some(PodcastEpisode {
            id,
            show_title: show_title.to_string(),
            title,
            description: clean_text(&self.description),
            audio_url,
            duration_ms: parse_duration_ms(&self.duration_text),
            published_at_ms: parse_date_to_ms(&self.date_text),
            artwork_url: self.artwork_url.or_else(|| feed_artwork.clone()),
        })
    }
}

/// Parses RSS 2.0 or Atom podcast feeds.
pub fn parse_podcast_feed(xml: &str, feed_url: &str) -> Result<PodcastFeed, SourceError> {
    let mut reader = Reader::from_str(xml);
    reader.config_mut().trim_text(true);

    let mut feed_title = String::new();
    let mut feed_author = String::new();
    let mut feed_description = String::new();
    let mut feed_artwork: Option<String> = None;
    let mut in_item = false;
    let mut current_tag = String::new();
    let mut text = String::new();
    let mut item = EpisodeBuilder::default();
    let mut episodes: Vec<PodcastEpisode> = Vec::new();
    let mut saw_feed_element = false;

    loop {
        match reader.read_event() {
            Ok(Event::Start(event)) => {
                let name = tag_name(event.name().as_ref());
                if name == "item" || name == "entry" {
                    in_item = true;
                    item = EpisodeBuilder::default();
                    current_tag.clear();
                } else if name == "channel" || name == "feed" || name == "rss" {
                    saw_feed_element = true;
                    current_tag.clear();
                } else {
                    current_tag = name;
                    text.clear();
                }
            }
            Ok(Event::Empty(event)) => {
                if name_is(&event, "enclosure") || name_is(&event, "link") {
                    maybe_capture_enclosure(&event, &mut item, in_item);
                }
                if name_is(&event, "image") {
                    capture_image_href(&event, &mut feed_artwork, &mut item, in_item, false);
                }
            }
            Ok(Event::Text(event)) => {
                if !current_tag.is_empty() {
                    text.push_str(&String::from_utf8_lossy(event.as_ref()));
                }
            }
            Ok(Event::CData(event)) => {
                if !current_tag.is_empty() {
                    text.push_str(&String::from_utf8_lossy(event.as_ref()));
                }
            }
            Ok(Event::End(event)) => {
                let name = tag_name(event.name().as_ref());
                if name == "item" || name == "entry" {
                    let cleaned_show_title = clean_text(&feed_title);
                    if let Some(episode) =
                        std::mem::take(&mut item).finish(&cleaned_show_title, &feed_artwork)
                    {
                        episodes.push(episode);
                    }
                    in_item = false;
                } else if in_item {
                    match name.as_str() {
                        "title" if item.title.is_empty() => item.title = text.clone(),
                        "description" | "summary" if item.description.is_empty() => {
                            item.description = text.clone()
                        }
                        "encoded" | "content" if item.description.is_empty() => {
                            item.description = text.clone()
                        }
                        "duration" => item.duration_text = text.clone(),
                        "pubdate" | "published" | "updated" | "date" => {
                            if item.date_text.is_empty() {
                                item.date_text = text.clone();
                            }
                        }
                        "guid" | "id" if item.guid.is_empty() => item.guid = text.clone(),
                        _ => {}
                    }
                } else {
                    match name.as_str() {
                        "title" if feed_title.is_empty() => feed_title = text.clone(),
                        "author" | "managingeditor" if feed_author.is_empty() => {
                            feed_author = text.clone()
                        }
                        "creator" if feed_author.is_empty() => feed_author = text.clone(),
                        "description" | "subtitle" | "summary" if feed_description.is_empty() => {
                            feed_description = text.clone()
                        }
                        "url" if feed_artwork.is_none() => {
                            let value = text.trim();
                            if value.starts_with("http") {
                                feed_artwork = Some(value.to_string());
                            }
                        }
                        _ => {}
                    }
                }
                current_tag.clear();
                text.clear();
            }
            Ok(Event::Eof) => break,
            Ok(_) => {}
            Err(err) => {
                return Err(SourceError::Parse(format!("podcast XML: {err}")));
            }
        }
    }

    if !saw_feed_element && episodes.is_empty() {
        return Err(SourceError::Parse(
            "document is not an RSS/Atom podcast feed".into(),
        ));
    }
    if feed_title.trim().is_empty() {
        feed_title = "Podcast".to_string();
    }
    let show_title = clean_text(&feed_title);
    episodes.sort_by_key(|episode| std::cmp::Reverse(episode.published_at_ms));
    episodes.truncate(MAX_EPISODES);
    let show = PodcastShow {
        id: format!("feed:{}", md5_hex(feed_url.as_bytes())),
        title: show_title.clone(),
        author: clean_text(&feed_author),
        feed_url: feed_url.to_string(),
        artwork_url: feed_artwork,
        description: clean_text(&feed_description),
        episode_count: episodes.len().min(u32::MAX as usize) as u32,
    };
    Ok(PodcastFeed { show, episodes })
}

fn tag_name(raw: &[u8]) -> String {
    let full = String::from_utf8_lossy(raw).to_ascii_lowercase();
    full.rsplit(':').next().unwrap_or(&full).to_string()
}

fn name_is(event: &BytesStart<'_>, expected: &str) -> bool {
    tag_name(event.name().as_ref()) == expected.to_ascii_lowercase()
}

fn attribute(event: &BytesStart<'_>, key: &str) -> Option<String> {
    for attr in event.attributes().flatten() {
        let name = String::from_utf8_lossy(attr.key.as_ref());
        if name.eq_ignore_ascii_case(key) {
            return attr
                .unescape_value()
                .ok()
                .map(|value| value.trim().to_string())
                .filter(|value| !value.is_empty());
        }
    }
    None
}

fn maybe_capture_enclosure(event: &BytesStart<'_>, item: &mut EpisodeBuilder, in_item: bool) {
    if !in_item || item.audio_url.is_some() {
        return;
    }
    let kind = attribute(event, "type")
        .unwrap_or_default()
        .to_ascii_lowercase();
    let url = attribute(event, "url")
        .or_else(|| attribute(event, "href"))
        .filter(|url| url.starts_with("http"));
    if let Some(url) = url {
        if kind.is_empty()
            || kind.starts_with("audio")
            || kind.contains("octet-stream")
            || kind.contains("mpeg")
        {
            item.audio_url = Some(url);
        }
    }
}

fn capture_image_href(
    event: &BytesStart<'_>,
    feed_artwork: &mut Option<String>,
    item: &mut EpisodeBuilder,
    in_item: bool,
    itunes: bool,
) {
    let href = attribute(event, "href")
        .or_else(|| attribute(event, "url"))
        .filter(|url| url.starts_with("http"));
    let Some(href) = href else { return };
    if in_item {
        if item.artwork_url.is_none() {
            item.artwork_url = Some(href);
        }
    } else if itunes || feed_artwork.is_none() {
        *feed_artwork = Some(href);
    }
}

fn md5_hex(bytes: &[u8]) -> String {
    let mut hasher = Md5::new();
    hasher.update(bytes);
    format!("{:x}", hasher.finalize())
}

/// Parses `itunes:duration` in seconds or `HH:MM:SS` form.
pub fn parse_duration_ms(text: &str) -> u64 {
    let text = text.trim();
    if text.is_empty() {
        return 0;
    }
    if text.contains(':') {
        let mut total = 0u64;
        for part in text.split(':') {
            total = total
                .saturating_mul(60)
                .saturating_add(part.trim().parse::<u64>().unwrap_or(0));
        }
        return total.saturating_mul(1000);
    }
    text.parse::<f64>()
        .ok()
        .filter(|value| value.is_finite() && *value > 0.0)
        .map(|seconds| (seconds * 1000.0) as u64)
        .unwrap_or(0)
}

/// Parses RFC 2822 / ISO-8601-ish feed dates into epoch milliseconds.
pub fn parse_date_to_ms(text: &str) -> Option<i64> {
    let text = text.trim();
    if text.is_empty() {
        return None;
    }
    // ISO-8601: 2024-05-01T12:30:00Z or with offset.
    if text.len() >= 19
        && text.as_bytes().get(4) == Some(&b'-')
        && text.as_bytes().get(10) == Some(&b'T')
    {
        let year = text.get(0..4)?.parse::<i64>().ok()?;
        let month = text.get(5..7)?.parse::<i64>().ok()?;
        let day = text.get(8..10)?.parse::<i64>().ok()?;
        let hour = text.get(11..13)?.parse::<i64>().ok()?;
        let minute = text.get(14..16)?.parse::<i64>().ok()?;
        let second = text.get(17..19)?.parse::<i64>().ok()?;
        let base = days_from_civil(year, month, day) * 86_400 + hour * 3600 + minute * 60 + second;
        let offset = parse_offset_seconds(text.get(19..).unwrap_or(""));
        return Some((base - offset) * 1000);
    }
    // RFC 2822: [Day,] DD Mon YYYY HH:MM:SS [TZ]
    let tokens: Vec<&str> = text.split_whitespace().collect();
    let month_index = tokens
        .iter()
        .position(|token| month_from_name(token).is_some())?;
    if month_index == 0 || month_index + 2 >= tokens.len() {
        return None;
    }
    let day = tokens[month_index - 1]
        .trim_matches(',')
        .parse::<i64>()
        .ok()?;
    let month = month_from_name(tokens[month_index])?;
    let year = tokens[month_index + 1].parse::<i64>().ok()?;
    let time_token = tokens.get(month_index + 2)?;
    let mut parts = time_token.split(':');
    let hour = parts.next()?.parse::<i64>().ok()?;
    let minute = parts.next()?.parse::<i64>().ok()?;
    let second = parts
        .next()
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(0);
    let offset = tokens
        .get(month_index + 3)
        .map(|tz| parse_offset_seconds(tz))
        .unwrap_or(0);
    let seconds =
        days_from_civil(year, month, day) * 86_400 + hour * 3600 + minute * 60 + second - offset;
    Some(seconds * 1000)
}

fn month_from_name(name: &str) -> Option<i64> {
    let name = name.get(0..3)?.to_ascii_lowercase();
    Some(match name.as_str() {
        "jan" => 1,
        "feb" => 2,
        "mar" => 3,
        "apr" => 4,
        "may" => 5,
        "jun" => 6,
        "jul" => 7,
        "aug" => 8,
        "sep" => 9,
        "oct" => 10,
        "nov" => 11,
        "dec" => 12,
        _ => return None,
    })
}

fn parse_offset_seconds(text: &str) -> i64 {
    let text = text.trim();
    if text.is_empty()
        || text.eq_ignore_ascii_case("gmt")
        || text.eq_ignore_ascii_case("utc")
        || text.eq_ignore_ascii_case("z")
    {
        return 0;
    }
    if text.eq_ignore_ascii_case("est") {
        return -5 * 3600;
    }
    if text.eq_ignore_ascii_case("pst") {
        return -8 * 3600;
    }
    let bytes = text.as_bytes();
    if bytes.len() >= 5 && (bytes[0] == b'+' || bytes[0] == b'-') {
        let sign = if bytes[0] == b'+' { 1 } else { -1 };
        if let (Ok(hours), Ok(minutes)) = (
            text.get(1..3).unwrap_or("").parse::<i64>(),
            text.get(3..5).unwrap_or("").parse::<i64>(),
        ) {
            return sign * (hours * 3600 + minutes * 60);
        }
    }
    0
}

/// Days since 1970-01-01 for a proleptic Gregorian date (Howard Hinnant's algorithm).
fn days_from_civil(year: i64, month: i64, day: i64) -> i64 {
    let year = if month <= 2 { year - 1 } else { year };
    let era = if year >= 0 { year } else { year - 399 } / 400;
    let yoe = year - era * 400;
    let mp = (month + 9) % 12;
    let doy = (153 * mp + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

/// Removes HTML tags and decodes common entities from feed descriptions.
pub fn clean_text(input: &str) -> String {
    let decoded = unescape_entities(input);
    let mut without_tags = String::with_capacity(decoded.len());
    let mut in_tag = false;
    for ch in decoded.chars() {
        match ch {
            '<' => in_tag = true,
            '>' => in_tag = false,
            _ if !in_tag => without_tags.push(ch),
            _ => {}
        }
    }
    without_tags
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

fn unescape_entities(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    while let Some(index) = rest.find('&') {
        out.push_str(&rest[..index]);
        let after = &rest[index..];
        let Some(end) = after.find(';').filter(|end| *end <= 10) else {
            out.push_str(after);
            return out;
        };
        let entity = &after[1..end];
        let replacement = match entity {
            "amp" => Some("&".to_string()),
            "lt" => Some("<".to_string()),
            "gt" => Some(">".to_string()),
            "quot" => Some("\"".to_string()),
            "apos" | "#39" => Some("'".to_string()),
            "nbsp" => Some(" ".to_string()),
            _ if entity.starts_with("#x") || entity.starts_with("#X") => {
                u32::from_str_radix(&entity[2..], 16)
                    .ok()
                    .and_then(char::from_u32)
                    .map(|ch| ch.to_string())
            }
            _ if entity.starts_with('#') => entity[1..]
                .parse::<u32>()
                .ok()
                .and_then(char::from_u32)
                .map(|ch| ch.to_string()),
            _ => None,
        };
        match replacement {
            Some(value) => {
                out.push_str(&value);
                rest = &after[end + 1..];
            }
            None => {
                out.push('&');
                rest = &after[1..];
            }
        }
    }
    out.push_str(rest);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn parses_itunes_podcast_search() {
        let value = json!({
            "results": [
                {
                    "collectionId": 12345,
                    "collectionName": "Music History",
                    "artistName": "Alice",
                    "feedUrl": "https://feeds.example.com/music.xml",
                    "artworkUrl600": "https://img/art.jpg",
                    "trackCount": 42
                },
                {
                    "collectionName": "Broken (no feed)",
                    "artistName": "Bob"
                }
            ]
        });
        let shows = parse_itunes_podcast_search(&value);
        assert_eq!(shows.len(), 1);
        assert_eq!(shows[0].id, "itunes:12345");
        assert_eq!(shows[0].title, "Music History");
        assert_eq!(shows[0].feed_url, "https://feeds.example.com/music.xml");
        assert_eq!(shows[0].episode_count, 42);
        assert_eq!(shows[0].artwork_url.as_deref(), Some("https://img/art.jpg"));
    }

    #[test]
    fn parses_rss_feed_with_episodes_and_metadata() {
        let xml = r#"<?xml version="1.0"?>
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd" xmlns:content="http://purl.org/rss/1.0/modules/content/">
          <channel>
            <title>Sound &amp; Stuff</title>
            <itunes:author>Omni Studio</itunes:author>
            <description>Stories about &lt;b&gt;music&lt;/b&gt;.</description>
            <itunes:image href="https://img/show.jpg"/>
            <item>
              <title>Episode 2 &amp; more</title>
              <guid isPermaLink="false">ep-2</guid>
              <description><![CDATA[<p>Second <b>episode</b></p>]]></description>
              <enclosure url="https://cdn.example.com/ep2.mp3" type="audio/mpeg" length="123"/>
              <itunes:duration>1:02:03</itunes:duration>
              <pubDate>Wed, 02 Oct 2024 13:00:00 GMT</pubDate>
            </item>
            <item>
              <title>Episode 1</title>
              <enclosure url="https://cdn.example.com/ep1.mp3" type="audio/mpeg"/>
              <itunes:duration>1800</itunes:duration>
              <pubDate>2024-09-01T10:00:00Z</pubDate>
            </item>
          </channel>
        </rss>"#;
        let feed = parse_podcast_feed(xml, "https://feeds.example.com/podcast.xml").unwrap();
        assert_eq!(feed.show.title, "Sound & Stuff");
        assert_eq!(feed.show.author, "Omni Studio");
        assert_eq!(
            feed.show.artwork_url.as_deref(),
            Some("https://img/show.jpg")
        );
        assert!(feed.show.description.contains("Stories about music."));
        assert_eq!(feed.episodes.len(), 2);
        assert_eq!(feed.episodes[0].title, "Episode 2 & more");
        assert_eq!(feed.episodes[0].duration_ms, 3_723_000);
        assert_eq!(feed.episodes[0].description, "Second episode");
        assert_eq!(feed.episodes[0].published_at_ms, Some(1_727_874_000_000));
        assert_eq!(
            feed.episodes[0].audio_url,
            "https://cdn.example.com/ep2.mp3"
        );
        assert_eq!(feed.episodes[0].show_title, "Sound & Stuff");
        assert_eq!(feed.episodes[1].title, "Episode 1");
        assert_eq!(feed.episodes[1].duration_ms, 1_800_000);
        assert_eq!(feed.episodes[1].published_at_ms, Some(1_725_184_800_000));
        assert!(feed.episodes[1].id.starts_with("podcast:"));
    }

    #[test]
    fn parses_atom_feed_entries() {
        let xml = r#"<?xml version="1.0" encoding="utf-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Atom Cast</title>
          <author><name>Alice</name></author>
          <entry>
            <id>tag:example.com,2024:1</id>
            <title>Atom Episode</title>
            <summary>Summary text</summary>
            <link rel="enclosure" type="audio/mpeg" href="https://cdn.example.com/a.mp3"/>
            <published>2024-01-02T03:04:05Z</published>
          </entry>
        </feed>"#;
        let feed = parse_podcast_feed(xml, "https://example.com/atom.xml").unwrap();
        assert_eq!(feed.show.title, "Atom Cast");
        assert_eq!(feed.episodes.len(), 1);
        assert_eq!(feed.episodes[0].title, "Atom Episode");
        assert_eq!(feed.episodes[0].audio_url, "https://cdn.example.com/a.mp3");
        assert_eq!(feed.episodes[0].published_at_ms, Some(1_704_164_645_000));
    }

    #[test]
    fn rejects_non_feed_xml() {
        let err = parse_podcast_feed("<html><body>hi</body></html>", "https://x/feed").unwrap_err();
        assert!(matches!(err, SourceError::Parse(_)));
    }

    #[test]
    fn duration_and_date_helpers() {
        assert_eq!(parse_duration_ms("90"), 90_000);
        assert_eq!(parse_duration_ms("01:30"), 90_000);
        assert_eq!(parse_duration_ms("1:00:00"), 3_600_000);
        assert_eq!(parse_duration_ms("bad"), 0);
        assert_eq!(parse_date_to_ms("Thu, 01 Jan 1970 00:00:00 GMT"), Some(0));
        assert_eq!(parse_date_to_ms("Thu, 01 Jan 1970 02:00:00 +0200"), Some(0));
        assert_eq!(parse_date_to_ms("not a date"), None);
    }

    #[test]
    fn cleans_html_and_entities() {
        assert_eq!(
            clean_text("<p>Hello &amp; <b>world</b> &#8212; ok&nbsp;now</p>"),
            "Hello & world — ok now"
        );
    }

    #[test]
    fn opml_round_trip_preserves_subscriptions() {
        let shows = vec![
            PodcastShow {
                id: "itunes:1".into(),
                title: "Music & \"Talk\"".into(),
                author: "Alice".into(),
                feed_url: "https://feeds.example.com/a.xml?x=1&y=2".into(),
                artwork_url: Some("https://img/a.jpg".into()),
                description: String::new(),
                episode_count: 3,
            },
            PodcastShow {
                id: "itunes:2".into(),
                title: "Second".into(),
                author: String::new(),
                feed_url: "https://feeds.example.com/b.xml".into(),
                artwork_url: None,
                description: String::new(),
                episode_count: 0,
            },
        ];
        let opml = export_opml(&shows);
        assert!(opml.contains("<opml version=\"2.0\">"));
        assert!(opml.contains("xmlUrl=\"https://feeds.example.com/a.xml?x=1&amp;y=2\""));
        let parsed = parse_opml(&opml);
        assert_eq!(parsed.len(), 2);
        assert_eq!(parsed[0].title, "Music & \"Talk\"");
        assert_eq!(
            parsed[0].feed_url,
            "https://feeds.example.com/a.xml?x=1&y=2"
        );
        assert_eq!(parsed[0].artwork_url.as_deref(), Some("https://img/a.jpg"));
        assert_eq!(parsed[1].title, "Second");
    }

    #[test]
    fn opml_parser_skips_non_feed_outlines_and_duplicates() {
        let opml = r#"<opml version="2.0"><body>
            <outline text="Folder">
              <outline type="rss" text="Show" xmlUrl="https://feeds.example.com/x.xml"/>
              <outline type="rss" text="Dup" xmlUrl="https://feeds.example.com/x.xml"/>
              <outline text="No feed"/>
            </outline>
        </body></opml>"#;
        let parsed = parse_opml(opml);
        assert_eq!(parsed.len(), 1);
        assert_eq!(parsed[0].title, "Show");
    }

    #[tokio::test]
    async fn download_episode_writes_file_atomically() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            let (mut socket, _) = listener.accept().await.unwrap();
            let mut buf = [0u8; 1024];
            let _ = socket.read(&mut buf).await;
            let body = b"ID3-fake-episode-bytes";
            let response = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            socket.write_all(response.as_bytes()).await.unwrap();
            socket.write_all(body).await.unwrap();
        });

        let dir = tempfile::tempdir().unwrap();
        let dest = dir.path().join("podcasts").join("ep1.mp3");
        let network = NetworkClient::new(
            core_models::VpnMode::DirectOnly,
            None,
            network::SplitRouter::default(),
            "OmniMusic/test",
        )
        .unwrap();
        let client = PodcastClient::new(network);
        let written = client
            .download_episode(&format!("http://{addr}/ep1.mp3"), dest.to_str().unwrap())
            .await
            .unwrap();
        server.await.unwrap();
        assert_eq!(written, 22);
        assert_eq!(std::fs::read(&dest).unwrap(), b"ID3-fake-episode-bytes");
        assert!(!dir.path().join("podcasts").join("ep1.mp3.part").exists());
        assert!(client
            .download_episode("file:///etc/passwd", dest.to_str().unwrap())
            .await
            .is_err());
    }
}
