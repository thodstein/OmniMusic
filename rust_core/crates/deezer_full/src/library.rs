//! Deezer user library reads, playlist/track write operations and listen-log
//! reporting.
//!
//! Reads and writes port OpenDeezer commit `0e89f86`
//! (`internal/deezer/client.go`, `shelves.go`, `library.go`); listen logging
//! ports ReFreezer commit `2bb8009` (`lib/api/deezer.dart::logListen`).

use std::collections::HashSet;

use core_models::CanonicalTrack;
use network::NetworkClient;
use serde::Serialize;
use serde_json::{json, Map, Value};

use crate::client::{
    gw_post, gw_track_to_canonical, is_positive_library_id, json_id_string, json_u64_lenient,
    DeezerEndpoints, DeezerSession,
};

/// Per-request page size for gw track lists (`favorite_song.getList`,
/// `playlist.getSongs`).
const TRACK_PAGE_SIZE: usize = 200;

/// Per-request page size for `deezer.pageProfile` shelves.
const PROFILE_PAGE_SIZE: usize = 100;

/// Upper bound for any paginated library read.
const MAX_LIBRARY_ITEMS: usize = 5000;

/// Playlist summary returned by [`deezer_fetch_playlists`].
#[derive(Debug, Clone, Serialize)]
pub struct DeezerPlaylistInfo {
    pub id: String,
    pub title: String,
    pub description: Option<String>,
    pub track_count: Option<u32>,
    pub owner: Option<String>,
    /// `true` for public (`STATUS` 0) or collaborative (`STATUS` 2) playlists;
    /// private playlists (`STATUS` 1 or unknown) are `false`.
    pub public: bool,
}

fn valid_track_id(id: &str) -> bool {
    let digits = id.strip_prefix('-').unwrap_or(id);
    is_positive_library_id(digits)
}

fn validate_track_ids(track_ids: &[String]) -> Result<(), String> {
    if track_ids.iter().any(|id| !valid_track_id(id)) {
        return Err("Deezer: некорректный id трека".to_string());
    }
    Ok(())
}

fn validate_playlist_id(playlist_id: &str) -> Result<(), String> {
    if !is_positive_library_id(playlist_id) {
        return Err("Deezer: некорректный id плейлиста".to_string());
    }
    Ok(())
}

fn json_optional_u64(value: Option<&Value>) -> Option<u64> {
    match value {
        Some(Value::Number(number)) => number
            .as_u64()
            .or_else(|| number.as_i64().and_then(|n| u64::try_from(n).ok())),
        Some(Value::String(text)) => text.trim().parse::<u64>().ok(),
        _ => None,
    }
}

fn json_optional_u32(value: Option<&Value>) -> Option<u32> {
    json_optional_u64(value).and_then(|value| u32::try_from(value).ok())
}

fn songs_payload(track_ids: &[String]) -> Value {
    Value::Array(
        track_ids
            .iter()
            .map(|id| json!([id, 0]))
            .collect::<Vec<Value>>(),
    )
}

fn playlist_info_from_gw(row: &Value) -> Option<DeezerPlaylistInfo> {
    let id = json_id_string(row.get("PLAYLIST_ID"));
    if !is_positive_library_id(&id) {
        return None;
    }
    let title = row
        .get("TITLE")
        .and_then(Value::as_str)
        .map(str::trim)
        .unwrap_or("")
        .to_string();
    let description = row
        .get("DESCRIPTION")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .map(ToOwned::to_owned);
    let track_count = json_optional_u32(row.get("NB_SONG"));
    let owner = row
        .get("PARENT_USERNAME")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|name| !name.is_empty())
        .map(ToOwned::to_owned);
    let status = json_id_string(row.get("STATUS"));
    let public = matches!(status.as_str(), "0" | "2");
    Some(DeezerPlaylistInfo {
        id,
        title,
        description,
        track_count,
        owner,
        public,
    })
}

async fn fetch_track_pages(
    network: &NetworkClient,
    session: &DeezerSession,
    endpoints: &DeezerEndpoints,
    method: &str,
    base: Map<String, Value>,
    limit: usize,
) -> Result<Vec<CanonicalTrack>, String> {
    let limit = limit.min(MAX_LIBRARY_ITEMS);
    if limit == 0 {
        return Ok(Vec::new());
    }
    let mut out: Vec<CanonicalTrack> = Vec::new();
    let mut start = 0usize;
    while start < MAX_LIBRARY_ITEMS && out.len() < limit {
        let mut body = base.clone();
        body.insert("nb".to_string(), json!(TRACK_PAGE_SIZE));
        body.insert("start".to_string(), json!(start));
        let results = gw_post(network, session, endpoints, method, &Value::Object(body)).await?;
        let data = results
            .get("data")
            .and_then(Value::as_array)
            .ok_or_else(|| format!("Deezer: {method}: в ответе нет списка треков"))?;
        let page_len = data.len();
        for item in data {
            if out.len() >= limit {
                break;
            }
            if let Some(track) = gw_track_to_canonical(item) {
                out.push(track);
            }
        }
        start += TRACK_PAGE_SIZE;
        if page_len < TRACK_PAGE_SIZE {
            break;
        }
        if let Some(total) = json_optional_u64(results.get("total")) {
            if total > 0 && start >= total as usize {
                break;
            }
        }
    }
    Ok(out)
}

/// Fetches the user's favorite/liked songs via `favorite_song.getList`.
pub async fn deezer_fetch_favorites(
    network: &NetworkClient,
    session: &DeezerSession,
    limit: usize,
) -> Result<Vec<CanonicalTrack>, String> {
    fetch_favorites_with_endpoints(network, session, limit, &DeezerEndpoints::default()).await
}

/// [`deezer_fetch_favorites`] with endpoint overrides for tests.
pub async fn fetch_favorites_with_endpoints(
    network: &NetworkClient,
    session: &DeezerSession,
    limit: usize,
    endpoints: &DeezerEndpoints,
) -> Result<Vec<CanonicalTrack>, String> {
    if !is_positive_library_id(&session.user_id) {
        return Err("Deezer: некорректный id пользователя в сессии".to_string());
    }
    if limit == 0 {
        return Ok(Vec::new());
    }
    let mut base = Map::new();
    base.insert("user_id".to_string(), json!(session.user_id));
    fetch_track_pages(
        network,
        session,
        endpoints,
        "favorite_song.getList",
        base,
        limit,
    )
    .await
}

/// Fetches the signed-in user's playlists via `deezer.pageProfile` (`tab =
/// playlists`), following the same paging and dedupe rules as OpenDeezer.
pub async fn deezer_fetch_playlists(
    network: &NetworkClient,
    session: &DeezerSession,
) -> Result<Vec<DeezerPlaylistInfo>, String> {
    fetch_playlists_with_endpoints(network, session, &DeezerEndpoints::default()).await
}

/// [`deezer_fetch_playlists`] with endpoint overrides for tests.
pub async fn fetch_playlists_with_endpoints(
    network: &NetworkClient,
    session: &DeezerSession,
    endpoints: &DeezerEndpoints,
) -> Result<Vec<DeezerPlaylistInfo>, String> {
    if !is_positive_library_id(&session.user_id) {
        return Err("Deezer: некорректный id пользователя в сессии".to_string());
    }
    let user_id_number = session
        .user_id
        .parse::<u64>()
        .map_err(|_| "Deezer: некорректный id пользователя в сессии".to_string())?;
    let mut out: Vec<DeezerPlaylistInfo> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    let mut index = 0usize;
    let mut previous_page: Option<String> = None;
    loop {
        if index >= MAX_LIBRARY_ITEMS {
            return Err("Deezer: список плейлистов превышает лимит".to_string());
        }
        let body = json!({
            "user_id": user_id_number,
            "tab": "playlists",
            "nb": PROFILE_PAGE_SIZE,
            "index": index,
        });
        let results = gw_post(network, session, endpoints, "deezer.pageProfile", &body).await?;
        let tab = results
            .get("TAB")
            .and_then(|tabs| tabs.get("playlists"))
            .ok_or_else(|| "Deezer: в ответе deezer.pageProfile нет плейлистов".to_string())?;
        let data_value = tab
            .get("data")
            .filter(|value| !value.is_null())
            .ok_or_else(|| "Deezer: в ответе deezer.pageProfile нет плейлистов".to_string())?;
        let rows = data_value
            .as_array()
            .ok_or_else(|| "Deezer: некорректная страница плейлистов".to_string())?;
        let serialized = serde_json::to_string(data_value).unwrap_or_default();
        if !rows.is_empty() && previous_page.as_deref() == Some(serialized.as_str()) {
            return Err("Deezer: deezer.pageProfile вернул повторяющуюся страницу".to_string());
        }
        previous_page = Some(serialized);
        for row in rows {
            if let Some(info) = playlist_info_from_gw(row) {
                if seen.insert(info.id.clone()) {
                    out.push(info);
                }
            }
        }
        index += rows.len();
        let total = tab
            .get("total")
            .map(|value| json_u64_lenient(Some(value)))
            .unwrap_or(0) as usize;
        if rows.is_empty() && index < total {
            return Err("Deezer: неполный список плейлистов".to_string());
        }
        if (total > 0 && index >= total) || (total == 0 && rows.len() < PROFILE_PAGE_SIZE) {
            break;
        }
    }
    Ok(out)
}

/// Fetches a playlist's tracks via `playlist.getSongs`.
pub async fn deezer_fetch_playlist_tracks(
    network: &NetworkClient,
    session: &DeezerSession,
    playlist_id: &str,
    limit: usize,
) -> Result<Vec<CanonicalTrack>, String> {
    fetch_playlist_tracks_with_endpoints(
        network,
        session,
        playlist_id,
        limit,
        &DeezerEndpoints::default(),
    )
    .await
}

/// [`deezer_fetch_playlist_tracks`] with endpoint overrides for tests.
pub async fn fetch_playlist_tracks_with_endpoints(
    network: &NetworkClient,
    session: &DeezerSession,
    playlist_id: &str,
    limit: usize,
    endpoints: &DeezerEndpoints,
) -> Result<Vec<CanonicalTrack>, String> {
    validate_playlist_id(playlist_id)?;
    if limit == 0 {
        return Ok(Vec::new());
    }
    let mut base = Map::new();
    base.insert("playlist_id".to_string(), json!(playlist_id));
    fetch_track_pages(
        network,
        session,
        endpoints,
        "playlist.getSongs",
        base,
        limit,
    )
    .await
}

/// Adds or removes a track from the user's favorites (Liked Songs).
pub async fn deezer_set_favorite(
    network: &NetworkClient,
    session: &DeezerSession,
    track_id: &str,
    liked: bool,
) -> Result<(), String> {
    set_favorite_with_endpoints(
        network,
        session,
        track_id,
        liked,
        &DeezerEndpoints::default(),
    )
    .await
}

/// [`deezer_set_favorite`] with endpoint overrides for tests.
pub async fn set_favorite_with_endpoints(
    network: &NetworkClient,
    session: &DeezerSession,
    track_id: &str,
    liked: bool,
    endpoints: &DeezerEndpoints,
) -> Result<(), String> {
    if !valid_track_id(track_id) {
        return Err("Deezer: некорректный id трека".to_string());
    }
    let method = if liked {
        "favorite_song.add"
    } else {
        "favorite_song.remove"
    };
    gw_post(
        network,
        session,
        endpoints,
        method,
        &json!({"SNG_ID": track_id}),
    )
    .await?;
    Ok(())
}

fn parse_created_playlist_id(results: &Value) -> Result<String, String> {
    let candidate = match results {
        Value::Number(number) => number.to_string(),
        Value::String(text) => text.trim().trim_matches('"').trim().to_string(),
        Value::Object(map) => map
            .get("PLAYLIST_ID")
            .or_else(|| map.get("id"))
            .map(|value| json_id_string(Some(value)))
            .unwrap_or_default(),
        _ => String::new(),
    };
    if candidate.is_empty() || candidate == "null" || !is_positive_library_id(&candidate) {
        return Err("Deezer: playlist.create не вернул корректный id плейлиста".to_string());
    }
    Ok(candidate)
}

/// Creates a playlist (optionally seeded with tracks) via `playlist.create`
/// and returns the new playlist id.
pub async fn deezer_create_playlist(
    network: &NetworkClient,
    session: &DeezerSession,
    title: &str,
    track_ids: &[String],
) -> Result<String, String> {
    create_playlist_with_endpoints(
        network,
        session,
        title,
        track_ids,
        &DeezerEndpoints::default(),
    )
    .await
}

/// [`deezer_create_playlist`] with endpoint overrides for tests.
pub async fn create_playlist_with_endpoints(
    network: &NetworkClient,
    session: &DeezerSession,
    title: &str,
    track_ids: &[String],
    endpoints: &DeezerEndpoints,
) -> Result<String, String> {
    if title.trim().is_empty() {
        return Err("Deezer: название плейлиста не может быть пустым".to_string());
    }
    validate_track_ids(track_ids)?;
    let body = json!({
        "title": title,
        "description": "",
        "songs": songs_payload(track_ids),
        "status": 0,
    });
    let results = gw_post(network, session, endpoints, "playlist.create", &body).await?;
    parse_created_playlist_id(&results)
}

/// Appends one or more tracks to a playlist via `playlist.addSongs`.
pub async fn deezer_add_to_playlist(
    network: &NetworkClient,
    session: &DeezerSession,
    playlist_id: &str,
    track_ids: &[String],
) -> Result<(), String> {
    add_to_playlist_with_endpoints(
        network,
        session,
        playlist_id,
        track_ids,
        &DeezerEndpoints::default(),
    )
    .await
}

/// [`deezer_add_to_playlist`] with endpoint overrides for tests.
pub async fn add_to_playlist_with_endpoints(
    network: &NetworkClient,
    session: &DeezerSession,
    playlist_id: &str,
    track_ids: &[String],
    endpoints: &DeezerEndpoints,
) -> Result<(), String> {
    validate_playlist_id(playlist_id)?;
    validate_track_ids(track_ids)?;
    if track_ids.is_empty() {
        return Ok(());
    }
    let body = json!({
        "playlist_id": playlist_id,
        "songs": songs_payload(track_ids),
    });
    gw_post(network, session, endpoints, "playlist.addSongs", &body).await?;
    Ok(())
}

/// Removes one or more tracks from a playlist via `playlist.deleteSongs`.
pub async fn deezer_remove_from_playlist(
    network: &NetworkClient,
    session: &DeezerSession,
    playlist_id: &str,
    track_ids: &[String],
) -> Result<(), String> {
    remove_from_playlist_with_endpoints(
        network,
        session,
        playlist_id,
        track_ids,
        &DeezerEndpoints::default(),
    )
    .await
}

/// [`deezer_remove_from_playlist`] with endpoint overrides for tests.
pub async fn remove_from_playlist_with_endpoints(
    network: &NetworkClient,
    session: &DeezerSession,
    playlist_id: &str,
    track_ids: &[String],
    endpoints: &DeezerEndpoints,
) -> Result<(), String> {
    validate_playlist_id(playlist_id)?;
    validate_track_ids(track_ids)?;
    if track_ids.is_empty() {
        return Ok(());
    }
    let body = json!({
        "playlist_id": playlist_id,
        "songs": songs_payload(track_ids),
    });
    gw_post(network, session, endpoints, "playlist.deleteSongs", &body).await?;
    Ok(())
}

/// Reports a listened track to Deezer via gw `log.listen` using the ReFreezer
/// payload shape (`params` with timestamp/stat/media) so Flow keeps working.
pub async fn deezer_log_listen(
    network: &NetworkClient,
    session: &DeezerSession,
    track_id: &str,
) -> Result<(), String> {
    log_listen_with_endpoints(network, session, track_id, &DeezerEndpoints::default()).await
}

/// [`deezer_log_listen`] with endpoint overrides for tests.
pub async fn log_listen_with_endpoints(
    network: &NetworkClient,
    session: &DeezerSession,
    track_id: &str,
    endpoints: &DeezerEndpoints,
) -> Result<(), String> {
    if !valid_track_id(track_id) {
        return Err("Deezer: некорректный id трека".to_string());
    }
    let now = core_models::now_ms();
    let body = json!({
        "params": {
            "timestamp": now,
            "ts_listen": now,
            "type": 1,
            "stat": {"seek": 0, "pause": 0, "sync": 1},
            "media": {"id": track_id, "type": "song", "format": "MP3_128"},
        }
    });
    gw_post(network, session, endpoints, "log.listen", &body).await?;
    Ok(())
}
