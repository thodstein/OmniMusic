//! YouTube channel Atom feeds.
//!
//! Port of the channel-feed concept from `reference/NouTube` (`lib/feeder.ts`,
//! `lib/youtube-channel.ts`, `lib/video-feed-xml.ts`) to the standard YouTube Atom feed
//! (`https://www.youtube.com/feeds/videos.xml?channel_id=...`) using `quick-xml` events.
//!
//! Only the video id is stored in `CanonicalTrack.source_hints["youtube"]`; watch URLs are never
//! persisted.

use std::sync::OnceLock;

use core_models::CanonicalTrack;
use network::NetworkClient;
use quick_xml::events::{BytesStart, Event};
use quick_xml::Reader;
use regex::Regex;
use serde::{Deserialize, Serialize};

const YOUTUBE_WEB_BASE: &str = "https://www.youtube.com";
const BROWSER_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

/// Channel metadata parsed from the feed-level Atom elements.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct YoutubeChannelInfo {
    pub channel_id: String,
    pub title: String,
    pub author: String,
    pub published: String,
    pub thumbnail_url: Option<String>,
}

#[derive(Debug, Default)]
struct EntryBuilder {
    video_id: String,
    title: String,
    media_title: String,
    published: String,
    updated: String,
    author_name: String,
    channel_id: String,
    thumbnail: Option<String>,
    description: String,
    views: Option<u64>,
}

#[derive(Clone, Copy)]
enum TextField {
    FeedId,
    FeedChannelId,
    FeedTitle,
    FeedPublished,
    FeedAuthorName,
    FeedAuthorUri,
    EntryId,
    EntryChannelId,
    EntryTitle,
    EntryPublished,
    EntryUpdated,
    EntryAuthorName,
    EntryAuthorUri,
    EntryVideoId,
    EntryMediaTitle,
    EntryMediaDescription,
}

impl TextField {
    fn tag(self) -> &'static str {
        match self {
            Self::FeedId | Self::EntryId => "id",
            Self::FeedChannelId | Self::EntryChannelId => "channelId",
            Self::FeedTitle | Self::EntryTitle | Self::EntryMediaTitle => "title",
            Self::FeedPublished | Self::EntryPublished => "published",
            Self::FeedAuthorName | Self::EntryAuthorName => "name",
            Self::FeedAuthorUri | Self::EntryAuthorUri => "uri",
            Self::EntryUpdated => "updated",
            Self::EntryVideoId => "videoId",
            Self::EntryMediaDescription => "description",
        }
    }
}

fn raw_name(raw: &[u8]) -> String {
    String::from_utf8_lossy(raw).to_string()
}

fn local_name(raw: &[u8]) -> String {
    let full = raw_name(raw);
    full.rsplit(':').next().unwrap_or(&full).to_string()
}

fn attribute(event: &BytesStart<'_>, key: &str) -> Option<String> {
    for attr in event.attributes().flatten() {
        let name = local_name(attr.key.as_ref());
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

fn field_for_start(
    name: &str,
    raw: &str,
    in_entry: bool,
    in_media_group: bool,
) -> Option<TextField> {
    if in_entry {
        match name {
            "id" if raw == "id" || raw.ends_with(":id") => Some(TextField::EntryId),
            "channelId" => Some(TextField::EntryChannelId),
            "title" if in_media_group || raw.contains(':') => Some(TextField::EntryMediaTitle),
            "title" => Some(TextField::EntryTitle),
            "published" => Some(TextField::EntryPublished),
            "updated" => Some(TextField::EntryUpdated),
            "name" => Some(TextField::EntryAuthorName),
            "uri" => Some(TextField::EntryAuthorUri),
            "videoId" => Some(TextField::EntryVideoId),
            "description" if in_media_group || raw.contains(':') => {
                Some(TextField::EntryMediaDescription)
            }
            _ => None,
        }
    } else {
        match name {
            "id" => Some(TextField::FeedId),
            "channelId" => Some(TextField::FeedChannelId),
            "title" => Some(TextField::FeedTitle),
            "published" => Some(TextField::FeedPublished),
            "name" => Some(TextField::FeedAuthorName),
            "uri" => Some(TextField::FeedAuthorUri),
            _ => None,
        }
    }
}

/// Parses a YouTube Atom channel feed into channel metadata and canonical tracks.
///
/// Entries without a `yt:videoId` or title are skipped. A truncated or malformed XML document is
/// rejected with an error.
pub fn parse_youtube_feed(xml: &str) -> Result<(YoutubeChannelInfo, Vec<CanonicalTrack>), String> {
    let mut reader = Reader::from_str(xml);
    reader.config_mut().trim_text(false);

    let mut feed_started = false;
    let mut feed_closed = false;
    let mut feed_id = String::new();
    let mut feed_channel_id = String::new();
    let mut feed_title = String::new();
    let mut feed_published = String::new();
    let mut feed_author_name = String::new();
    let mut feed_author_uri = String::new();
    let mut feed_thumbnail: Option<String> = None;
    let mut entries: Vec<EntryBuilder> = Vec::new();
    let mut current_entry: Option<EntryBuilder> = None;
    let mut in_media_group = false;
    let mut current_field: Option<TextField> = None;
    let mut text_buf = String::new();

    loop {
        let event = reader
            .read_event()
            .map_err(|err| format!("invalid YouTube feed XML: {err}"))?;
        match event {
            Event::Start(start) => {
                let raw = raw_name(start.name().as_ref());
                let name = local_name(start.name().as_ref());
                match name.as_str() {
                    "feed" => {
                        feed_started = true;
                    }
                    "entry" => {
                        current_entry = Some(EntryBuilder::default());
                    }
                    "group" if raw.contains(':') => {
                        in_media_group = true;
                    }
                    "thumbnail" => {
                        if let Some(url) = attribute(&start, "url") {
                            match current_entry.as_mut() {
                                Some(entry) => {
                                    if entry.thumbnail.is_none() {
                                        entry.thumbnail = Some(url);
                                    }
                                }
                                None => {
                                    if feed_thumbnail.is_none() {
                                        feed_thumbnail = Some(url);
                                    }
                                }
                            }
                        }
                    }
                    "statistics" => {
                        if let Some(entry) = current_entry.as_mut() {
                            entry.views = attribute(&start, "views").and_then(|v| v.parse().ok());
                        }
                    }
                    other => {
                        if let Some(field) =
                            field_for_start(other, &raw, current_entry.is_some(), in_media_group)
                        {
                            current_field = Some(field);
                            text_buf.clear();
                        }
                    }
                }
            }
            Event::Empty(start) => {
                let raw = raw_name(start.name().as_ref());
                let name = local_name(start.name().as_ref());
                match name.as_str() {
                    "thumbnail" => {
                        if let Some(url) = attribute(&start, "url") {
                            match current_entry.as_mut() {
                                Some(entry) => {
                                    if entry.thumbnail.is_none() {
                                        entry.thumbnail = Some(url);
                                    }
                                }
                                None => {
                                    if feed_thumbnail.is_none() {
                                        feed_thumbnail = Some(url);
                                    }
                                }
                            }
                        }
                    }
                    "statistics" => {
                        if let Some(entry) = current_entry.as_mut() {
                            entry.views = attribute(&start, "views").and_then(|v| v.parse().ok());
                        }
                    }
                    _ => {
                        let _ = raw;
                    }
                }
            }
            Event::Text(text) => {
                if current_field.is_some() {
                    let decoded = text
                        .unescape()
                        .map(|value| value.into_owned())
                        .unwrap_or_else(|_| String::from_utf8_lossy(text.as_ref()).to_string());
                    text_buf.push_str(&decoded);
                }
            }
            Event::CData(data) => {
                if current_field.is_some() {
                    text_buf.push_str(&String::from_utf8_lossy(data.as_ref()));
                }
            }
            Event::End(end) => {
                let name = local_name(end.name().as_ref());
                if name == "entry" {
                    if let Some(entry) = current_entry.take() {
                        entries.push(entry);
                    }
                    current_field = None;
                    text_buf.clear();
                    in_media_group = false;
                    continue;
                }
                if name == "feed" {
                    feed_closed = true;
                    continue;
                }
                if name == "group" {
                    in_media_group = false;
                    continue;
                }
                if let Some(field) = current_field {
                    if field.tag() == name {
                        let value = text_buf.trim().to_string();
                        text_buf.clear();
                        current_field = None;
                        match field {
                            TextField::FeedId => feed_id = value,
                            TextField::FeedChannelId => feed_channel_id = value,
                            TextField::FeedTitle => feed_title = value,
                            TextField::FeedPublished => feed_published = value,
                            TextField::FeedAuthorName => feed_author_name = value,
                            TextField::FeedAuthorUri => feed_author_uri = value,
                            TextField::EntryId => {
                                if let Some(entry) = current_entry.as_mut() {
                                    if value.starts_with("yt:video:") && entry.video_id.is_empty() {
                                        entry.video_id =
                                            value.trim_start_matches("yt:video:").to_string();
                                    }
                                }
                            }
                            TextField::EntryChannelId => {
                                if let Some(entry) = current_entry.as_mut() {
                                    entry.channel_id = value;
                                }
                            }
                            TextField::EntryTitle => {
                                if let Some(entry) = current_entry.as_mut() {
                                    if !value.is_empty() {
                                        entry.title = value;
                                    }
                                }
                            }
                            TextField::EntryPublished => {
                                if let Some(entry) = current_entry.as_mut() {
                                    entry.published = value;
                                }
                            }
                            TextField::EntryUpdated => {
                                if let Some(entry) = current_entry.as_mut() {
                                    entry.updated = value;
                                }
                            }
                            TextField::EntryAuthorName => {
                                if let Some(entry) = current_entry.as_mut() {
                                    entry.author_name = value;
                                }
                            }
                            TextField::EntryAuthorUri => {}
                            TextField::EntryVideoId => {
                                if let Some(entry) = current_entry.as_mut() {
                                    entry.video_id = value;
                                }
                            }
                            TextField::EntryMediaTitle => {
                                if let Some(entry) = current_entry.as_mut() {
                                    entry.media_title = value;
                                }
                            }
                            TextField::EntryMediaDescription => {
                                if let Some(entry) = current_entry.as_mut() {
                                    entry.description = value;
                                }
                            }
                        }
                    }
                }
            }
            Event::Eof => break,
            _ => {}
        }
    }

    if !feed_started {
        return Err("YouTube feed is not an Atom <feed> document".into());
    }
    if !feed_closed {
        return Err("YouTube feed XML is truncated".into());
    }

    let channel_id = resolve_channel_id(
        &feed_channel_id,
        &feed_id,
        &feed_author_uri,
        entries.iter().map(|entry| entry.channel_id.as_str()),
    )
    .ok_or_else(|| "YouTube feed does not contain a channel id".to_string())?;

    let channel_title = if feed_title.is_empty() {
        if feed_author_name.is_empty() {
            channel_id.clone()
        } else {
            feed_author_name.clone()
        }
    } else {
        feed_title.clone()
    };
    let author = if feed_author_name.is_empty() {
        channel_title.clone()
    } else {
        feed_author_name.clone()
    };

    let mut tracks = Vec::new();
    for entry in entries {
        let video_id = entry.video_id.trim().to_string();
        if video_id.is_empty() {
            continue;
        }
        let track_title = if !entry.title.is_empty() {
            entry.title
        } else if !entry.media_title.is_empty() {
            entry.media_title
        } else {
            continue;
        };
        let artist = if entry.author_name.is_empty() {
            author.clone()
        } else {
            entry.author_name
        };
        let mut track = CanonicalTrack::new(track_title, vec![artist]);
        track.album = Some(channel_title.clone());
        track.cover_url = entry.thumbnail;
        if let Some(ms) = parse_rfc3339_ms(&entry.published) {
            track.added_at_ms = ms;
        }
        let _ = (&entry.updated, &entry.description, entry.views);
        track.source_hints.insert("youtube".into(), video_id);
        tracks.push(track);
    }

    Ok((
        YoutubeChannelInfo {
            channel_id,
            title: channel_title,
            author,
            published: feed_published,
            thumbnail_url: feed_thumbnail,
        },
        tracks,
    ))
}

fn resolve_channel_id<'a>(
    feed_channel_id: &str,
    feed_id: &str,
    feed_author_uri: &str,
    entry_ids: impl Iterator<Item = &'a str>,
) -> Option<String> {
    if !feed_channel_id.trim().is_empty() {
        return Some(feed_channel_id.trim().to_string());
    }
    if let Some(id) = feed_id.trim().strip_prefix("yt:channel:") {
        if !id.is_empty() {
            return Some(id.to_string());
        }
    }
    if let Some(id) = extract_channel_id_from_uri(feed_author_uri) {
        return Some(id);
    }
    for entry_id in entry_ids {
        if !entry_id.trim().is_empty() {
            return Some(entry_id.trim().to_string());
        }
    }
    None
}

fn extract_channel_id_from_uri(uri: &str) -> Option<String> {
    static CHANNEL_PATH_RE: OnceLock<Regex> = OnceLock::new();
    let regex = CHANNEL_PATH_RE.get_or_init(|| {
        Regex::new(r"(?i)/channel/(UC[A-Za-z0-9_-]{22})").expect("valid channel uri regex")
    });
    regex
        .captures(uri)
        .and_then(|captures| captures.get(1))
        .map(|matched| matched.as_str().to_string())
}

fn parse_rfc3339_ms(text: &str) -> Option<i64> {
    let text = text.trim();
    if !text.is_ascii() {
        return None;
    }
    let bytes = text.as_bytes();
    if bytes.len() < 19 || bytes[4] != b'-' || bytes[7] != b'-' || bytes[10] != b'T' {
        return None;
    }
    if bytes[13] != b':' || bytes[16] != b':' {
        return None;
    }
    let year: i64 = text[0..4].parse().ok()?;
    let month: u32 = text[5..7].parse().ok()?;
    let day: u32 = text[8..10].parse().ok()?;
    let hour: i64 = text[11..13].parse().ok()?;
    let minute: i64 = text[14..16].parse().ok()?;
    let second: i64 = text[17..19].parse().ok()?;
    if !(1..=12).contains(&month) || !(1..=31).contains(&day) {
        return None;
    }
    let mut index = 19;
    let mut millis: i64 = 0;
    if bytes.get(index) == Some(&b'.') {
        index += 1;
        let start = index;
        while index < bytes.len() && bytes[index].is_ascii_digit() {
            index += 1;
        }
        let fraction = &text[start..index];
        if fraction.is_empty() {
            return None;
        }
        let mut padded = fraction.chars().take(3).collect::<String>();
        while padded.len() < 3 {
            padded.push('0');
        }
        millis = padded.parse().ok()?;
    }
    let offset_secs = match bytes.get(index) {
        None => 0,
        Some(b'Z') | Some(b'z') => 0,
        Some(sign @ (b'+' | b'-')) => {
            let rest = &text[index + 1..];
            let (hours, minutes) = rest.split_once(':')?;
            let hours: i64 = hours.parse().ok()?;
            let minutes: i64 = minutes.parse().ok()?;
            let offset = hours * 3600 + minutes * 60;
            if *sign == b'+' {
                offset
            } else {
                -offset
            }
        }
        _ => return None,
    };
    let days = days_from_civil(year, month, day);
    let seconds = days * 86_400 + hour * 3600 + minute * 60 + second - offset_secs;
    Some(seconds * 1000 + millis)
}

fn days_from_civil(year: i64, month: u32, day: u32) -> i64 {
    let year = if month <= 2 { year - 1 } else { year };
    let era = if year >= 0 { year } else { year - 399 } / 400;
    let year_of_era = (year - era * 400) as u32;
    let shifted_month = if month > 2 { month - 3 } else { month + 9 };
    let day_of_year = (153 * shifted_month + 2) / 5 + day - 1;
    let day_of_era = year_of_era * 365 + year_of_era / 4 - year_of_era / 100 + day_of_year;
    era * 146_097 + i64::from(day_of_era) - 719_468
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum ChannelInput {
    Id(String),
    Handle(String),
    Path(String),
}

fn parse_channel_input(input: &str) -> Result<ChannelInput, String> {
    let trimmed = input.trim();
    if trimmed.is_empty() {
        return Err("YouTube channel input is empty".into());
    }
    if is_channel_id(trimmed) {
        return Ok(ChannelInput::Id(trimmed.to_string()));
    }
    if let Some(handle) = trimmed.strip_prefix('@') {
        if is_valid_handle(handle) {
            return Ok(ChannelInput::Handle(handle.to_string()));
        }
        return Err(format!("invalid YouTube handle: {input}"));
    }
    let candidate = if trimmed.starts_with("http://") || trimmed.starts_with("https://") {
        trimmed.to_string()
    } else if trimmed.starts_with("youtube.com/")
        || trimmed.starts_with("www.youtube.com/")
        || trimmed.starts_with("m.youtube.com/")
    {
        format!("https://{trimmed}")
    } else {
        return Err(format!("unsupported YouTube channel input: {input}"));
    };
    let url = url::Url::parse(&candidate).map_err(|_| format!("invalid YouTube URL: {input}"))?;
    if !matches!(url.scheme(), "http" | "https") {
        return Err(format!("invalid YouTube URL scheme: {input}"));
    }
    let host = url.host_str().unwrap_or("").to_ascii_lowercase();
    if !matches!(
        host.as_str(),
        "youtube.com" | "www.youtube.com" | "m.youtube.com" | "music.youtube.com"
    ) {
        return Err(format!("not a YouTube channel URL: {input}"));
    }
    if !url.username().is_empty() || url.password().is_some() {
        return Err(format!("YouTube URL must not contain credentials: {input}"));
    }
    let path = url.path();
    if let Some(rest) = path.strip_prefix("/channel/") {
        let id = rest.trim_matches('/').split('/').next().unwrap_or("");
        if is_channel_id(id) {
            return Ok(ChannelInput::Id(id.to_string()));
        }
        return Err(format!("invalid YouTube channel id in URL: {input}"));
    }
    if let Some(rest) = path.strip_prefix("/@") {
        let handle = rest.trim_matches('/').split('/').next().unwrap_or("");
        if is_valid_handle(handle) {
            return Ok(ChannelInput::Handle(handle.to_string()));
        }
        return Err(format!("invalid YouTube handle in URL: {input}"));
    }
    if path.starts_with("/c/") || path.starts_with("/user/") {
        let normalized = path.trim_end_matches('/').to_string();
        if normalized.len() > 3 {
            return Ok(ChannelInput::Path(normalized));
        }
    }
    Err(format!("unsupported YouTube channel URL: {input}"))
}

fn is_channel_id(value: &str) -> bool {
    value.len() == 24
        && value.starts_with("UC")
        && value[2..]
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_' || byte == b'-')
}

fn is_valid_handle(handle: &str) -> bool {
    !handle.is_empty()
        && handle
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-' | b'.'))
}

fn html_headers() -> std::collections::HashMap<String, String> {
    let mut headers = std::collections::HashMap::new();
    headers.insert("User-Agent".into(), BROWSER_UA.into());
    headers.insert("Accept".into(), "text/html,application/xhtml+xml".into());
    headers
}

fn feed_headers() -> std::collections::HashMap<String, String> {
    let mut headers = std::collections::HashMap::new();
    headers.insert("User-Agent".into(), BROWSER_UA.into());
    headers.insert(
        "Accept".into(),
        "application/atom+xml,application/xml,text/xml".into(),
    );
    headers
}

/// Resolves a channel identifier/URL and fetches its latest Atom feed.
///
/// Accepts `UC...` ids, `https://www.youtube.com/channel/UC...`, `https://www.youtube.com/@handle`,
/// `@handle`, and `/c/` or `/user/` vanity URLs. `limit` is clamped to `1..=50` tracks.
pub async fn fetch_youtube_channel(
    network: &NetworkClient,
    input: &str,
    limit: u32,
) -> Result<(YoutubeChannelInfo, Vec<CanonicalTrack>), String> {
    fetch_youtube_channel_with_base(network, input, limit, YOUTUBE_WEB_BASE).await
}

async fn fetch_youtube_channel_with_base(
    network: &NetworkClient,
    input: &str,
    limit: u32,
    web_base: &str,
) -> Result<(YoutubeChannelInfo, Vec<CanonicalTrack>), String> {
    let web_base = web_base.trim_end_matches('/');
    let parsed = parse_channel_input(input)?;
    let channel_id = match parsed {
        ChannelInput::Id(id) => id,
        ChannelInput::Handle(handle) => {
            let url = format!("{web_base}/@{handle}");
            let html = network
                .get_text(&url, &html_headers())
                .await
                .map_err(|err| format!("YouTube channel resolution failed: {err}"))?;
            extract_channel_id_from_html(&html)
                .ok_or_else(|| format!("YouTube channel id not found for handle @{handle}"))?
        }
        ChannelInput::Path(path) => {
            let url = format!("{web_base}{path}");
            let html = network
                .get_text(&url, &html_headers())
                .await
                .map_err(|err| format!("YouTube channel resolution failed: {err}"))?;
            extract_channel_id_from_html(&html)
                .ok_or_else(|| format!("YouTube channel id not found for {path}"))?
        }
    };
    let feed_url = format!("{web_base}/feeds/videos.xml?channel_id={channel_id}");
    let xml = network
        .get_text(&feed_url, &feed_headers())
        .await
        .map_err(|err| format!("YouTube feed request failed: {err}"))?;
    let (info, mut tracks) = parse_youtube_feed(&xml)?;
    let limit = limit.clamp(1, 50) as usize;
    tracks.truncate(limit);
    Ok((info, tracks))
}

fn extract_channel_id_from_html(html: &str) -> Option<String> {
    static PATTERNS: OnceLock<Vec<Regex>> = OnceLock::new();
    let patterns = PATTERNS.get_or_init(|| {
        [
            r#""channelId"\s*:\s*"(UC[A-Za-z0-9_-]{22})""#,
            r#"(?i)<link[^>]*rel=["']canonical["'][^>]*href=["'][^"']*?/channel/(UC[A-Za-z0-9_-]{22})["']"#,
            r#"(?i)<link[^>]*href=["'][^"']*?/channel/(UC[A-Za-z0-9_-]{22})["'][^>]*rel=["']canonical["']"#,
            r#"(?i)<meta[^>]*itemprop=["']identifier["'][^>]*content=["'](UC[A-Za-z0-9_-]{22})["']"#,
            r#"(?i)<meta[^>]*content=["'](UC[A-Za-z0-9_-]{22})["'][^>]*itemprop=["']identifier["']"#,
            r#""externalId"\s*:\s*"(UC[A-Za-z0-9_-]{22})""#,
            r#"(?i)channel_id=(UC[A-Za-z0-9_-]{22})"#,
            r#"(?i)<meta[^>]*property=["']og:url["'][^>]*content=["'][^"']*?/channel/(UC[A-Za-z0-9_-]{22})["']"#,
        ]
        .into_iter()
        .map(|pattern| Regex::new(pattern).expect("valid youtube html regex"))
        .collect()
    });
    for regex in patterns {
        if let Some(captures) = regex.captures(html) {
            if let Some(id) = captures.get(1) {
                return Some(id.as_str().to_string());
            }
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::test_http::{network_client, MockResponse, MockServer};

    const FEED_FIXTURE: &str = include_str!("../tests/fixtures/import/youtube_feed.xml");
    const CHANNEL_HTML: &str = include_str!("../tests/fixtures/import/youtube_channel.html");
    const CHANNEL_JSON_HTML: &str =
        include_str!("../tests/fixtures/import/youtube_channel_json_only.html");

    #[test]
    fn parses_atom_feed_fixture_and_skips_malformed_entry() {
        let (info, tracks) = parse_youtube_feed(FEED_FIXTURE).unwrap();
        assert_eq!(info.channel_id, "UC_x5XG1OV2P6uZZ5FSM9Ttw");
        assert_eq!(info.title, "Example Music Channel");
        assert_eq!(info.author, "Example Music Channel");
        assert_eq!(info.published, "2020-01-02T03:04:05+00:00");
        assert!(info.thumbnail_url.is_none());

        assert_eq!(tracks.len(), 2);
        assert_eq!(tracks[0].title, "First Song & More");
        assert_eq!(tracks[0].artists, vec!["Example Music Channel"]);
        assert_eq!(tracks[0].album.as_deref(), Some("Example Music Channel"));
        assert_eq!(
            tracks[0].cover_url.as_deref(),
            Some("https://i2.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg")
        );
        assert_eq!(tracks[0].source_hints["youtube"], "dQw4w9WgXcQ");
        assert_eq!(tracks[0].added_at_ms, 1_798_711_200_000);

        assert_eq!(tracks[1].title, "Second Song");
        assert_eq!(tracks[1].artists, vec!["Guest Artist"]);
        assert_eq!(tracks[1].source_hints["youtube"], "abcdefghijk");
        assert_eq!(tracks[1].added_at_ms, 1_798_621_200_500);
        assert!(!tracks[0]
            .source_hints
            .values()
            .any(|value| value.contains("://")));
    }

    #[test]
    fn rejects_truncated_and_non_feed_xml() {
        let truncated = "<feed xmlns=\"http://www.w3.org/2005/Atom\"><title>Channel</title>";
        assert!(parse_youtube_feed(truncated).is_err());
        assert!(parse_youtube_feed("<rss></rss>").is_err());
        assert!(parse_youtube_feed("").is_err());

        let no_videos = "<feed xmlns=\"http://www.w3.org/2005/Atom\"><title>Channel</title><yt:channelId xmlns:yt=\"http://www.youtube.com/xml/schemas/2015\">UC_x5XG1OV2P6uZZ5FSM9Ttw</yt:channelId></feed>";
        let (info, tracks) = parse_youtube_feed(no_videos).unwrap();
        assert_eq!(info.channel_id, "UC_x5XG1OV2P6uZZ5FSM9Ttw");
        assert!(tracks.is_empty());
    }

    #[test]
    fn resolves_feed_channel_from_author_uri_when_channel_id_missing() {
        let xml = r#"<feed xmlns="http://www.w3.org/2005/Atom"><title>Name</title><author><name>Author</name><uri>https://www.youtube.com/channel/UC_x5XG1OV2P6uZZ5FSM9Ttw</uri></author></feed>"#;
        let (info, tracks) = parse_youtube_feed(xml).unwrap();
        assert_eq!(info.channel_id, "UC_x5XG1OV2P6uZZ5FSM9Ttw");
        assert_eq!(info.title, "Name");
        assert_eq!(info.author, "Author");
        assert!(tracks.is_empty());
    }

    #[test]
    fn parses_channel_inputs() {
        assert_eq!(
            parse_channel_input("UC_x5XG1OV2P6uZZ5FSM9Ttw").unwrap(),
            ChannelInput::Id("UC_x5XG1OV2P6uZZ5FSM9Ttw".into())
        );
        assert_eq!(
            parse_channel_input("https://www.youtube.com/channel/UC_x5XG1OV2P6uZZ5FSM9Ttw/videos")
                .unwrap(),
            ChannelInput::Id("UC_x5XG1OV2P6uZZ5FSM9Ttw".into())
        );
        assert_eq!(
            parse_channel_input("https://www.youtube.com/@Some.Handle").unwrap(),
            ChannelInput::Handle("Some.Handle".into())
        );
        assert_eq!(
            parse_channel_input("@handle").unwrap(),
            ChannelInput::Handle("handle".into())
        );
        assert_eq!(
            parse_channel_input("https://www.youtube.com/c/ChannelName").unwrap(),
            ChannelInput::Path("/c/ChannelName".into())
        );
        assert_eq!(
            parse_channel_input("youtube.com/user/Name/").unwrap(),
            ChannelInput::Path("/user/Name".into())
        );
        assert!(parse_channel_input("").is_err());
        assert!(parse_channel_input("not a channel").is_err());
        assert!(parse_channel_input("https://example.com/@handle").is_err());
        assert!(parse_channel_input("@bad handle").is_err());
        assert!(parse_channel_input("https://www.youtube.com/watch?v=abc").is_err());
    }

    #[test]
    fn extracts_channel_id_from_page_fallbacks() {
        assert_eq!(
            extract_channel_id_from_html(CHANNEL_HTML).as_deref(),
            Some("UC_x5XG1OV2P6uZZ5FSM9Ttw")
        );
        assert_eq!(
            extract_channel_id_from_html(CHANNEL_JSON_HTML).as_deref(),
            Some("UC_y5XG1OV2P6uZZ5FSM9Ttw")
        );
        let meta = r#"<meta itemprop="identifier" content="UC_z5XG1OV2P6uZZ5FSM9Ttw">"#;
        assert_eq!(
            extract_channel_id_from_html(meta).as_deref(),
            Some("UC_z5XG1OV2P6uZZ5FSM9Ttw")
        );
        assert!(extract_channel_id_from_html("<html></html>").is_none());
    }

    #[tokio::test]
    async fn fetches_feed_directly_from_channel_id_and_applies_limit() {
        let server = MockServer::start(|request| {
            assert_eq!(request.path, "/feeds/videos.xml");
            assert_eq!(
                request.query_param("channel_id").as_deref(),
                Some("UC_x5XG1OV2P6uZZ5FSM9Ttw")
            );
            MockResponse::text(200, "application/atom+xml", FEED_FIXTURE)
        })
        .await;
        let (info, tracks) = fetch_youtube_channel_with_base(
            &network_client(),
            "UC_x5XG1OV2P6uZZ5FSM9Ttw",
            1,
            &server.base_url(),
        )
        .await
        .unwrap();
        assert_eq!(info.title, "Example Music Channel");
        assert_eq!(tracks.len(), 1);
        assert_eq!(tracks[0].title, "First Song & More");
    }

    #[tokio::test]
    async fn resolves_handle_page_then_fetches_feed() {
        let server = MockServer::start(|request| {
            if request.path == "/@ExampleMusic" {
                MockResponse::html(CHANNEL_HTML)
            } else if request.path == "/feeds/videos.xml" {
                MockResponse::text(200, "application/atom+xml", FEED_FIXTURE)
            } else {
                MockResponse::text(404, "text/plain", "not found")
            }
        })
        .await;
        let (info, tracks) = fetch_youtube_channel_with_base(
            &network_client(),
            "https://www.youtube.com/@ExampleMusic",
            10,
            &server.base_url(),
        )
        .await
        .unwrap();
        assert_eq!(info.channel_id, "UC_x5XG1OV2P6uZZ5FSM9Ttw");
        assert_eq!(tracks.len(), 2);
        let requests = server.requests();
        assert_eq!(requests.len(), 2);
        assert_eq!(requests[0].path, "/@ExampleMusic");
        assert_eq!(requests[1].path, "/feeds/videos.xml");
    }

    #[tokio::test]
    async fn handle_without_channel_id_reports_clear_error() {
        let server = MockServer::start(|_| MockResponse::html("<html></html>")).await;
        let err =
            fetch_youtube_channel_with_base(&network_client(), "@missing", 5, &server.base_url())
                .await
                .unwrap_err();
        assert!(err.contains("not found"), "{err}");
    }

    #[tokio::test]
    async fn invalid_input_is_rejected_without_network() {
        let server = MockServer::start(|_| MockResponse::text(500, "text/plain", "boom")).await;
        let err = fetch_youtube_channel_with_base(
            &network_client(),
            "https://example.com/@handle",
            5,
            &server.base_url(),
        )
        .await
        .unwrap_err();
        assert!(err.contains("not a YouTube"), "{err}");
        assert!(server.requests().is_empty());
    }

    #[tokio::test]
    async fn feed_http_error_is_reported() {
        let server = MockServer::start(|_| MockResponse::text(404, "text/plain", "gone")).await;
        let err = fetch_youtube_channel_with_base(
            &network_client(),
            "UC_x5XG1OV2P6uZZ5FSM9Ttw",
            5,
            &server.base_url(),
        )
        .await
        .unwrap_err();
        assert!(err.contains("YouTube feed request failed"), "{err}");
    }
}
