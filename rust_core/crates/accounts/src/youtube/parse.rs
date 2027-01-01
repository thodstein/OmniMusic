//! InnerTube JSON parsing helpers for YouTube Music account pages.
//!
//! Ported from `reference/Free-Music-Player/Sources/Muzify/Core/{YTMusic.swift,YTSync.swift}`:
//! recursive `all(key:in:)`, `runs(_:)`, `thumb(_:size:)`, `seconds(_:)`, `song(row:)` and the
//! library playlist parsing from `remotePlaylists()`.

use core_models::CanonicalTrack;
use serde_json::Value;

use crate::util::json_non_empty_str;
use crate::youtube::{YtPlaylistInfo, YtProfile};

/// Recursively collects every object value stored under `key` (depth-first, matching the donor
/// `all(_:in:)` helper). Object traversal order follows serde_json's map.
pub(crate) fn all_values<'a>(node: &'a Value, key: &str) -> Vec<&'a Value> {
    let mut out = Vec::new();
    collect_all(node, key, &mut out);
    out
}

fn collect_all<'a>(node: &'a Value, key: &str, out: &mut Vec<&'a Value>) {
    match node {
        Value::Object(map) => {
            if let Some(value) = map.get(key) {
                if value.is_object() {
                    out.push(value);
                }
            }
            for value in map.values() {
                collect_all(value, key, out);
            }
        }
        Value::Array(items) => {
            for item in items {
                collect_all(item, key, out);
            }
        }
        _ => {}
    }
}

/// Finds the first string value at `outer_key.inner_key` anywhere in `node`.
pub(crate) fn find_nested_string(node: &Value, outer_key: &str, inner_key: &str) -> Option<String> {
    all_values(node, outer_key)
        .into_iter()
        .find_map(|outer| json_non_empty_str(outer.get(inner_key)).map(str::to_string))
}

/// Continuation token of a browse/next response (`continuationCommand.token` or
/// `nextContinuationData.continuation`).
pub(crate) fn extract_continuation_token(node: &Value) -> Option<String> {
    find_nested_string(node, "continuationCommand", "token")
        .or_else(|| find_nested_string(node, "nextContinuationData", "continuation"))
}

/// Joins the `runs[].text` strings of a text object (falling back to `simpleText`).
pub(crate) fn runs_string(value: Option<&Value>) -> String {
    let Some(value) = value else {
        return String::new();
    };
    if let Some(runs) = value.get("runs").and_then(Value::as_array) {
        let mut text = String::new();
        for run in runs {
            if let Some(part) = run.get("text").and_then(Value::as_str) {
                text.push_str(part);
            }
        }
        return text;
    }
    value
        .get("simpleText")
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_string()
}

fn collect_thumbnail_urls(node: &Value, out: &mut Vec<String>) {
    match node {
        Value::Object(map) => {
            if let Some(thumbnails) = map.get("thumbnails").and_then(Value::as_array) {
                for thumbnail in thumbnails {
                    if let Some(url) = json_non_empty_str(thumbnail.get("url")) {
                        out.push(url.to_string());
                    }
                }
            }
            for value in map.values() {
                collect_thumbnail_urls(value, out);
            }
        }
        Value::Array(items) => {
            for item in items {
                collect_thumbnail_urls(item, out);
            }
        }
        _ => {}
    }
}

fn replace_thumb_size(url: &str, size: u32) -> Option<String> {
    let bytes = url.as_bytes();
    let mut index = 0usize;
    while index + 3 < bytes.len() {
        if bytes.get(index) == Some(&b'=') && bytes.get(index + 1) == Some(&b'w') {
            let mut cursor = index + 2;
            let width_start = cursor;
            while cursor < bytes.len() && bytes[cursor].is_ascii_digit() {
                cursor += 1;
            }
            if cursor > width_start
                && bytes.get(cursor) == Some(&b'-')
                && bytes.get(cursor + 1) == Some(&b'h')
            {
                let mut end = cursor + 2;
                let height_start = end;
                while end < bytes.len() && bytes[end].is_ascii_digit() {
                    end += 1;
                }
                if end > height_start {
                    let mut out = String::with_capacity(url.len() + 12);
                    out.push_str(url.get(..index)?);
                    out.push_str(&format!("=w{size}-h{size}"));
                    out.push_str(url.get(end..)?);
                    return Some(out);
                }
            }
        }
        index += 1;
    }
    for placeholder in ["/hqdefault.jpg", "/mqdefault.jpg", "/sddefault.jpg"] {
        if let Some(position) = url.find(placeholder) {
            let mut out = String::with_capacity(url.len());
            out.push_str(url.get(..position)?);
            out.push_str("/hqdefault.jpg");
            out.push_str(url.get(position + placeholder.len()..)?);
            return Some(out);
        }
    }
    None
}

/// Largest thumbnail URL nested anywhere in `value`, resized to `size` pixels like the donor
/// `YTM.thumb`.
pub(crate) fn thumbnail_url(value: Option<&Value>, size: u32) -> Option<String> {
    let value = value?;
    let mut urls: Vec<String> = Vec::new();
    collect_thumbnail_urls(value, &mut urls);
    let url = urls.pop()?;
    Some(replace_thumb_size(&url, size).unwrap_or(url))
}

/// Splits YouTube Music metadata columns: `Artist • Album • 3:45` (bullet U+2022) and the
/// middle-dot (`·`, U+00B7) variant are both used by InnerTube responses.
pub(crate) fn split_metadata(text: &str) -> Vec<String> {
    text.split(['\u{2022}', '\u{00B7}'])
        .map(str::trim)
        .filter(|part| !part.is_empty())
        .map(str::to_string)
        .collect()
}

/// Parses a `h:mm:ss` / `m:ss` duration token. Tokens without a colon (`2024`) are rejected so
/// years and counters are not mistaken for durations.
pub(crate) fn parse_time_to_seconds(text: &str) -> Option<u64> {
    let trimmed = text.trim();
    let parts: Vec<&str> = trimmed.split(':').collect();
    if parts.len() < 2 || parts.len() > 3 {
        return None;
    }
    let mut total: u64 = 0;
    for (index, part) in parts.iter().enumerate() {
        if part.is_empty() || !part.bytes().all(|byte| byte.is_ascii_digit()) {
            return None;
        }
        if index > 0 && part.len() != 2 {
            return None;
        }
        let value: u64 = part.parse().ok()?;
        total = total.checked_mul(60)?.checked_add(value)?;
    }
    Some(total)
}

fn column_text(column: &Value) -> String {
    let renderer = column
        .get("musicResponsiveListItemFlexColumnRenderer")
        .or_else(|| column.get("musicResponsiveListItemFixedColumnRenderer"));
    runs_string(renderer.and_then(|renderer| renderer.get("text")))
}

fn fixed_column_text(column: &Value) -> String {
    let renderer = column
        .get("musicResponsiveListItemFixedColumnRenderer")
        .or_else(|| column.get("musicResponsiveListItemFlexColumnRenderer"));
    runs_string(renderer.and_then(|renderer| renderer.get("text")))
}

fn row_video_id(row: &Value) -> Option<String> {
    if let Some(id) = json_non_empty_str(row.pointer("/playlistItemData/videoId")) {
        return Some(id.to_string());
    }
    all_values(row, "watchEndpoint")
        .into_iter()
        .find_map(|endpoint| json_non_empty_str(endpoint.get("videoId")).map(str::to_string))
}

fn row_is_explicit(row: &Value) -> bool {
    row.get("badges")
        .and_then(Value::as_array)
        .is_some_and(|badges| {
            badges.iter().any(|badge| {
                badge
                    .pointer("/musicInlineBadgeRenderer/icon/iconType")
                    .and_then(Value::as_str)
                    == Some("MUSIC_EXPLICIT_BADGE")
            })
        })
}

/// Converts one `musicResponsiveListItemRenderer` row into a [`CanonicalTrack`].
///
/// The first flex column is the title, the second carries artists (and, for search-style rows,
/// the album and duration separated by `•`/`·`). Playlist/history rows put the album in their
/// own flex column (index 2, or 3 for history rows), so the album is taken from there first.
pub(crate) fn parse_row_track(row: &Value) -> Option<CanonicalTrack> {
    let video_id = row_video_id(row)?;
    let columns: Vec<String> = row
        .get("flexColumns")
        .and_then(Value::as_array)
        .map(|columns| columns.iter().map(column_text).collect())
        .unwrap_or_default();
    let title = columns.first().map(|text| text.trim())?;
    if title.is_empty() {
        return None;
    }

    let col1 = columns.get(1).map(String::as_str).unwrap_or("");
    let metadata = split_metadata(col1);
    let artists_raw = metadata.first().map(String::as_str).unwrap_or("").trim();

    let mut album: Option<String> = None;
    let album_column = if columns.len() >= 4 {
        columns.get(3)
    } else if columns.len() == 3 {
        columns.get(2)
    } else {
        None
    };
    if let Some(candidate) = album_column {
        let candidate = candidate.trim();
        if !candidate.is_empty() && parse_time_to_seconds(candidate).is_none() {
            album = Some(candidate.to_string());
        }
    }
    if album.is_none() {
        if let Some(second) = metadata.get(1) {
            if parse_time_to_seconds(second).is_none() {
                album = Some(second.clone());
            }
        }
    }

    let mut duration_secs: Option<u64> = row
        .get("fixedColumns")
        .and_then(Value::as_array)
        .and_then(|columns| columns.first())
        .and_then(|column| parse_time_to_seconds(&fixed_column_text(column)));
    if duration_secs.is_none() {
        duration_secs = metadata
            .iter()
            .rev()
            .find_map(|part| parse_time_to_seconds(part));
    }

    let artists = if artists_raw.is_empty() {
        Vec::new()
    } else {
        vec![artists_raw.to_string()]
    };
    let mut track = CanonicalTrack::new(title.to_string(), artists);
    track.album = album;
    track.duration_ms = duration_secs.unwrap_or(0).saturating_mul(1000);
    track.is_explicit = row_is_explicit(row);
    track.cover_url = thumbnail_url(row.get("thumbnail"), 544);
    track.source_hints.insert("youtube".to_string(), video_id);
    Some(track)
}

/// Extracts the signed-in account name/photo from an `account/account_menu` response.
pub(crate) fn parse_account_menu_profile(value: &Value) -> Option<YtProfile> {
    let header = all_values(value, "activeAccountHeaderRenderer")
        .into_iter()
        .next()?;
    let raw_name = runs_string(header.get("accountName"));
    let name = raw_name.trim();
    let name = if name.is_empty() {
        "YouTube".to_string()
    } else {
        name.to_string()
    };
    let photo_url = thumbnail_url(header.get("accountPhoto"), 120);
    Some(YtProfile { name, photo_url })
}

pub(crate) enum TwoRowItem {
    Playlist(YtPlaylistInfo),
    Folder { browse_id: String },
}

fn parse_track_count_from_subtitle(subtitle: &str) -> Option<u32> {
    for part in split_metadata(subtitle) {
        let tokens: Vec<&str> = part.split_whitespace().collect();
        for pair in tokens.windows(2) {
            let number_text = pair[0].trim();
            let unit = pair[1].to_ascii_lowercase();
            if number_text.is_empty() || !number_text.bytes().all(|b| b.is_ascii_digit()) {
                continue;
            }
            let is_track_unit = unit.starts_with("song")
                || unit.starts_with("track")
                || unit.starts_with("video")
                || unit.starts_with("трек")
                || unit.starts_with("песн");
            if is_track_unit {
                if let Ok(count) = number_text.parse::<u32>() {
                    return Some(count);
                }
            }
        }
    }
    None
}

/// Parses one `musicTwoRowItemRenderer` from the library playlists page. Playlist items carry a
/// `VL...` browse id (`VLLM`/`VLSE` are the Liked Music / subscription pseudo-playlists and are
/// skipped); other library containers are returned as folders to browse.
pub(crate) fn parse_two_row_item(renderer: &Value) -> Option<TwoRowItem> {
    let name = runs_string(renderer.get("title")).trim().to_string();
    if name.is_empty() {
        return None;
    }
    let browse_id =
        json_non_empty_str(renderer.pointer("/navigationEndpoint/browseEndpoint/browseId"))?;
    let cover_url = thumbnail_url(
        renderer
            .get("thumbnailRenderer")
            .or_else(|| renderer.get("thumbnail")),
        544,
    );
    let subtitle_raw = runs_string(renderer.get("subtitle")).trim().to_string();
    let subtitle = if subtitle_raw.is_empty() {
        None
    } else {
        Some(subtitle_raw)
    };

    if let Some(playlist_id) = browse_id.strip_prefix("VL") {
        if playlist_id.is_empty() || playlist_id == "LM" || playlist_id == "SE" {
            return None;
        }
        let track_count = subtitle
            .as_deref()
            .and_then(parse_track_count_from_subtitle);
        return Some(TwoRowItem::Playlist(YtPlaylistInfo {
            id: playlist_id.to_string(),
            name,
            description: subtitle,
            track_count,
            owner: None,
            cover_url,
        }));
    }
    if browse_id.starts_with("MPREb_")
        || browse_id.starts_with("MPLA")
        || browse_id.starts_with("UC")
    {
        // Album or artist entries are not playlists and not playlist folders.
        return None;
    }
    Some(TwoRowItem::Folder {
        browse_id: browse_id.to_string(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn all_values_finds_nested_objects_across_arrays() {
        let doc = json!({
            "a": { "target": { "id": 1 }, "nested": [{ "target": { "id": 2 } }] },
            "b": [{ "target": { "id": 3 } }]
        });
        let found = all_values(&doc, "target");
        assert_eq!(found.len(), 3);
        for target in found {
            assert!(target.get("id").is_some());
        }
    }

    #[test]
    fn thumbnail_url_picks_last_and_resizes() {
        let doc = json!({
            "thumbnail": { "thumbnails": [
                { "url": "https://yt3.example.invalid/a=w48-h48-l90-rj", "width": 48, "height": 48 },
                { "url": "https://yt3.example.invalid/a=w120-h120-l90-rj", "width": 120, "height": 120 }
            ] }
        });
        assert_eq!(
            thumbnail_url(Some(&doc), 544).as_deref(),
            Some("https://yt3.example.invalid/a=w544-h544-l90-rj")
        );
        let legacy = json!({
            "thumbnails": [{ "url": "https://i.ytimg.example.invalid/vi/id/mqdefault.jpg" }]
        });
        assert_eq!(
            thumbnail_url(Some(&legacy), 544).as_deref(),
            Some("https://i.ytimg.example.invalid/vi/id/hqdefault.jpg")
        );
        let plain = json!({ "thumbnails": [{ "url": "https://example.invalid/p.jpg" }] });
        assert_eq!(
            thumbnail_url(Some(&plain), 120).as_deref(),
            Some("https://example.invalid/p.jpg")
        );
        assert_eq!(thumbnail_url(None, 120), None);
        assert_eq!(thumbnail_url(Some(&json!({})), 120), None);
    }

    #[test]
    fn metadata_split_and_duration_parsing() {
        assert_eq!(
            split_metadata("Artist One • Album Two · 3:45"),
            vec!["Artist One", "Album Two", "3:45"]
        );
        assert_eq!(parse_time_to_seconds("3:45"), Some(225));
        assert_eq!(parse_time_to_seconds(" 1:02:03 "), Some(3723));
        assert_eq!(parse_time_to_seconds("0:59"), Some(59));
        assert_eq!(parse_time_to_seconds("2024"), None);
        assert_eq!(parse_time_to_seconds("3:5"), None);
        assert_eq!(parse_time_to_seconds("3:xx"), None);
        assert_eq!(parse_time_to_seconds(""), None);
    }

    #[test]
    fn row_parser_reads_search_style_and_column_style_rows() {
        let search_style = json!({
            "playlistItemData": { "videoId": "vid-search" },
            "flexColumns": [
                { "musicResponsiveListItemFlexColumnRenderer": { "text": { "runs": [{ "text": "Search Song" }] } } },
                { "musicResponsiveListItemFlexColumnRenderer": { "text": { "runs": [
                    { "text": "Search Artist" },
                    { "text": " • " },
                    { "text": "Search Album" },
                    { "text": " • " },
                    { "text": "3:45" }
                ] } } }
            ],
            "thumbnail": { "thumbnails": [{ "url": "https://yt3.example.invalid/s=w60-h60" }] }
        });
        let track = parse_row_track(&search_style).expect("search row parses");
        assert_eq!(track.title, "Search Song");
        assert_eq!(track.artists, vec!["Search Artist"]);
        assert_eq!(track.album.as_deref(), Some("Search Album"));
        assert_eq!(track.duration_ms, 225_000);
        assert_eq!(
            track.cover_url.as_deref(),
            Some("https://yt3.example.invalid/s=w544-h544")
        );
        assert_eq!(
            track.source_hints.get("youtube").map(String::as_str),
            Some("vid-search")
        );

        let column_style = json!({
            "navigationEndpoint": { "watchEndpoint": { "videoId": "vid-col" } },
            "flexColumns": [
                { "musicResponsiveListItemFlexColumnRenderer": { "text": { "runs": [{ "text": "Col Song" }] } } },
                { "musicResponsiveListItemFlexColumnRenderer": { "text": { "runs": [{ "text": "Col Artist" }] } } },
                { "musicResponsiveListItemFlexColumnRenderer": { "text": { "runs": [{ "text": "Col Album" }] } } }
            ],
            "fixedColumns": [
                { "musicResponsiveListItemFixedColumnRenderer": { "text": { "runs": [{ "text": "4:05" }] } } }
            ],
            "badges": [{ "musicInlineBadgeRenderer": { "icon": { "iconType": "MUSIC_EXPLICIT_BADGE" } } }]
        });
        let track = parse_row_track(&column_style).expect("column row parses");
        assert_eq!(track.title, "Col Song");
        assert_eq!(track.artists, vec!["Col Artist"]);
        assert_eq!(track.album.as_deref(), Some("Col Album"));
        assert_eq!(track.duration_ms, 245_000);
        assert!(track.is_explicit);
        assert_eq!(
            track.source_hints.get("youtube").map(String::as_str),
            Some("vid-col")
        );
        // Rows without a video id or a title are ignored.
        assert!(parse_row_track(&json!({ "flexColumns": [] })).is_none());
    }

    #[test]
    fn account_menu_profile_uses_header_or_youtube_fallback_name() {
        let doc = json!({
            "actions": [{ "openPopupAction": { "popup": { "popupRenderer": {
                "header": { "activeAccountHeaderRenderer": {
                    "accountName": { "runs": [{ "text": "Test " }, { "text": "Channel" }] },
                    "accountPhoto": { "thumbnails": [
                        { "url": "https://yt3.example.invalid/p=w48-h48", "width": 48 },
                        { "url": "https://yt3.example.invalid/p=w120-h120", "width": 120 }
                    ] }
                } }
            } } } }]
        });
        let profile = parse_account_menu_profile(&doc).expect("profile");
        assert_eq!(profile.name, "Test Channel");
        assert_eq!(
            profile.photo_url.as_deref(),
            Some("https://yt3.example.invalid/p=w120-h120")
        );

        let empty_name = json!({
            "activeAccountHeaderRenderer": { "accountName": { "runs": [] } }
        });
        let profile = parse_account_menu_profile(&empty_name).expect("fallback profile");
        assert_eq!(profile.name, "YouTube");
        assert_eq!(profile.photo_url, None);

        assert!(parse_account_menu_profile(&json!({ "actions": [] })).is_none());
    }

    #[test]
    fn two_row_parser_handles_playlists_and_folders() {
        let playlist = json!({
            "title": { "runs": [{ "text": "Road Trip" }] },
            "subtitle": { "runs": [{ "text": "Playlist" }, { "text": " • " }, { "text": "12 songs" }] },
            "thumbnailRenderer": { "musicThumbnailRenderer": { "thumbnail": { "thumbnails": [
                { "url": "https://yt3.example.invalid/pl=w120-h120", "width": 120 }
            ] } } },
            "navigationEndpoint": { "browseEndpoint": { "browseId": "VLPL123" } }
        });
        match parse_two_row_item(&playlist) {
            Some(TwoRowItem::Playlist(info)) => {
                assert_eq!(info.id, "PL123");
                assert_eq!(info.name, "Road Trip");
                assert_eq!(info.description.as_deref(), Some("Playlist • 12 songs"));
                assert_eq!(info.track_count, Some(12));
                assert_eq!(info.owner, None);
                assert_eq!(
                    info.cover_url.as_deref(),
                    Some("https://yt3.example.invalid/pl=w544-h544")
                );
            }
            _ => panic!("expected playlist item"),
        }

        for skipped in ["VLLM", "VLSE"] {
            let item = json!({
                "title": { "runs": [{ "text": "Pseudo" }] },
                "navigationEndpoint": { "browseEndpoint": { "browseId": skipped } }
            });
            assert!(parse_two_row_item(&item).is_none());
        }

        let folder = json!({
            "title": { "runs": [{ "text": "Folder A" }] },
            "navigationEndpoint": { "browseEndpoint": { "browseId": "folder_mix" } }
        });
        match parse_two_row_item(&folder) {
            Some(TwoRowItem::Folder { browse_id }) => assert_eq!(browse_id, "folder_mix"),
            _ => panic!("expected folder item"),
        }

        let artist = json!({
            "title": { "runs": [{ "text": "Some Artist" }] },
            "navigationEndpoint": { "browseEndpoint": { "browseId": "UC12345" } }
        });
        assert!(parse_two_row_item(&artist).is_none());
    }
}
