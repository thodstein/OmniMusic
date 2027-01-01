mod support;

use accounts::{
    clear_spotify_auth_cache, clear_spotify_auth_cache_for, encode_canvas_request, generate_totp,
    spotify_login, SpotifyClient, SpotifyEndpoints, SpotifyLyricLine, SpotifyLyrics,
    SpotifyPlaylistInfo, SpotifyProfile,
};
use serde_json::{json, Value};
use support::{test_network, MockRequest, MockResponse, MockServer};

const TEST_SP_DC: &str = "test_sp_dc_value";
const TEST_SP_KEY: &str = "test_sp_key_value";

fn spotify_endpoints(server: &MockServer) -> SpotifyEndpoints {
    let base = server.base_url();
    SpotifyEndpoints {
        gist: format!("{base}/gist"),
        server_time: format!("{base}/server-time"),
        token: format!("{base}/api/token"),
        api_base: format!("{base}/v1"),
        gql: format!("{base}/gql"),
        canvas: format!("{base}/canvases"),
        lyrics: format!("{base}/color-lyrics/v2/track"),
    }
}

fn spotify_client(server: &MockServer, sp_key: Option<&str>) -> SpotifyClient {
    SpotifyClient::with_endpoints(
        test_network(),
        TEST_SP_DC,
        sp_key,
        spotify_endpoints(server),
    )
}

fn shared_cache_spotify_client(server: &MockServer, sp_key: Option<&str>) -> SpotifyClient {
    spotify_client(server, sp_key).with_shared_auth_cache(true)
}

fn gist_request_count(server: &MockServer) -> usize {
    server
        .requests()
        .iter()
        .filter(|request| request.path() == "/gist")
        .count()
}

fn spotify_auth(req: &MockRequest) -> Option<MockResponse> {
    match (req.method.as_str(), req.path()) {
        // Two nuances; v61 (the RFC 6238 test secret) must win. serverTime=59 gives TOTP 287082.
        ("GET", "/gist") => Some(MockResponse::ok_json(
            json!({
                "files": {
                    "nuances.json": {
                        "content": "[{\"s\":\"JBSWY3DPEHPK3PXP\",\"v\":60},{\"s\":\"GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ\",\"v\":61}]"
                    }
                }
            })
            .to_string(),
        )),
        ("GET", "/server-time") => Some(MockResponse::ok_json(r#"{"serverTime":59}"#)),
        ("GET", "/api/token") => Some(MockResponse::ok_json(
            r#"{"accessToken":"test-access-token","accessTokenExpirationTimestampMs":4102444800000,"isAnonymous":false,"clientId":"test-client-id"}"#,
        )),
        _ => None,
    }
}

fn gql_track_wrapper(
    uri: &str,
    name: &str,
    artist: &str,
    album: &str,
    duration_ms: u64,
    explicit: bool,
) -> Value {
    let rating = if explicit { "EXPLICIT" } else { "NONE" };
    json!({
        "_uri": uri,
        "data": {
            "__typename": "Track",
            "name": name,
            "duration": { "totalMilliseconds": duration_ms },
            "contentRating": { "label": rating },
            "artists": {
                "items": [
                    { "uri": "spotify:artist:a1", "profile": { "name": artist } }
                ]
            },
            "albumOfTrack": {
                "uri": "spotify:album:alb1",
                "name": album,
                "coverArt": {
                    "sources": [
                        { "url": format!("https://i.scdn.co/{name}-small"), "width": 64, "height": 64 },
                        { "url": format!("https://i.scdn.co/{name}-large"), "width": 640, "height": 640 }
                    ]
                }
            }
        }
    })
}

fn rest_track(
    id: &str,
    name: &str,
    artist: &str,
    album: &str,
    duration_ms: u64,
    isrc: &str,
) -> Value {
    json!({
        "id": id,
        "name": name,
        "duration_ms": duration_ms,
        "explicit": true,
        "is_local": false,
        "external_ids": { "isrc": isrc },
        "artists": [{ "name": artist }],
        "album": {
            "name": album,
            "images": [
                { "url": format!("https://i.scdn.co/{id}-300"), "width": 300, "height": 300 },
                { "url": format!("https://i.scdn.co/{id}-640"), "width": 640, "height": 640 }
            ]
        }
    })
}

#[tokio::test]
async fn token_request_uses_totp_nuance_and_cookie_headers() {
    let server =
        MockServer::start(|req| spotify_auth(req).unwrap_or_else(|| MockResponse::empty(404)))
            .await;
    let client = spotify_client(&server, Some(TEST_SP_KEY));

    let debug = format!("{client:?}");
    assert!(debug.contains("<redacted>"), "{debug}");
    assert!(!debug.contains(TEST_SP_DC), "{debug}");
    assert!(!debug.contains(TEST_SP_KEY), "{debug}");

    let first = client.ensure_token().await.expect("token");
    let second = client.ensure_token().await.expect("cached token");
    assert_eq!(first, "test-access-token");
    assert_eq!(second, "test-access-token");

    let requests = server.requests();
    assert_eq!(requests.len(), 3, "gist + server-time + token only once");
    assert_eq!(requests[0].method, "GET");
    assert_eq!(requests[0].path(), "/gist");
    assert_eq!(requests[1].path(), "/server-time");

    let token_request = &requests[2];
    assert_eq!(token_request.path(), "/api/token");
    assert_eq!(
        token_request.query(),
        "reason=transport&productType=web-player&totp=287082&totpServer=287082&totpVer=61"
    );
    assert_eq!(
        token_request.header("cookie"),
        Some("sp_dc=test_sp_dc_value; sp_key=test_sp_key_value")
    );
    let user_agent = token_request.header("user-agent").unwrap_or("");
    assert!(user_agent.contains("Chrome/131"), "{user_agent}");
    let accept = token_request.header("accept").unwrap_or("");
    assert!(accept.contains("application/json"), "{accept}");
    assert_eq!(token_request.header("accept-language"), Some("en"));
    assert_eq!(
        generate_totp("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ", 59),
        "287082"
    );
}

#[tokio::test]
async fn token_request_omits_absent_sp_key_and_rejects_anonymous_token() {
    let server =
        MockServer::start(|req| spotify_auth(req).unwrap_or_else(|| MockResponse::empty(404)))
            .await;
    let client = spotify_client(&server, None);
    assert_eq!(
        client.ensure_token().await.expect("token"),
        "test-access-token"
    );
    let requests = server.requests();
    let token_request = requests.last().expect("token request");
    assert_eq!(
        token_request.header("cookie"),
        Some("sp_dc=test_sp_dc_value"),
        "no sp_key part when not provided"
    );

    let anon_server = MockServer::start(|req| match (req.method.as_str(), req.path()) {
        ("GET", "/gist") => spotify_auth(req).unwrap_or_else(|| MockResponse::empty(404)),
        ("GET", "/server-time") => spotify_auth(req).unwrap_or_else(|| MockResponse::empty(404)),
        ("GET", "/api/token") => MockResponse::ok_json(
            r#"{"accessToken":"anon-token","accessTokenExpirationTimestampMs":4102444800000,"isAnonymous":true}"#,
        ),
        _ => MockResponse::empty(404),
    })
    .await;
    let anon_client = spotify_client(&anon_server, None);
    let err = anon_client
        .ensure_token()
        .await
        .expect_err("anonymous token");
    assert!(err.contains("anonymous"), "{err}");
    assert!(!err.contains("anon-token"), "{err}");
    let err = anon_client
        .ensure_token()
        .await
        .expect_err("anonymous token again");
    assert!(err.contains("anonymous"), "{err}");
    let gist_requests = anon_server
        .requests()
        .iter()
        .filter(|request| request.path() == "/gist")
        .count();
    assert_eq!(
        gist_requests, 2,
        "nuance cache is cleared after a failed login"
    );
}

#[tokio::test]
async fn spotify_login_rejects_empty_cookie_without_network() {
    let err = spotify_login(&test_network(), "   ", None)
        .await
        .expect_err("empty sp_dc must fail");
    assert!(err.contains("sp_dc"), "{err}");
}

#[tokio::test]
async fn profile_parses_gql_profile_and_checks_gql_headers() {
    let server = MockServer::start(|req| {
        if let Some(auth) = spotify_auth(req) {
            return auth;
        }
        match (req.method.as_str(), req.path()) {
            ("POST", "/gql") => {
                let body = req.json();
                let operation = body
                    .get("operationName")
                    .and_then(Value::as_str)
                    .unwrap_or("");
                let hash = body
                    .pointer("/extensions/persistedQuery/sha256Hash")
                    .and_then(Value::as_str)
                    .unwrap_or("");
                if operation == "profileAttributes"
                    && hash == "53bcb064f6cd18c23f752bc324a791194d20df612d8e1239c735144ab0399ced"
                    && req.header("authorization") == Some("Bearer test-access-token")
                {
                    return MockResponse::ok_json(
                        json!({
                            "data": {
                                "me": {
                                    "profile": {
                                        "uri": "spotify:user:user123",
                                        "name": "Test User",
                                        "avatar": {
                                            "sources": [
                                                { "url": "https://i.scdn.co/avatar-small", "width": 64, "height": 64 },
                                                { "url": "https://i.scdn.co/avatar-large", "width": 300, "height": 300 }
                                            ]
                                        }
                                    }
                                }
                            }
                        })
                        .to_string(),
                    );
                }
                MockResponse::json(500, r#"{"error":"gql unavailable"}"#)
            }
            _ => MockResponse::empty(404),
        }
    })
    .await;
    let client = spotify_client(&server, None);
    let profile: SpotifyProfile = client.profile().await.expect("profile");
    assert_eq!(
        profile,
        SpotifyProfile {
            id: "user123".to_string(),
            display_name: Some("Test User".to_string()),
            email: None,
            image_url: Some("https://i.scdn.co/avatar-large".to_string()),
        }
    );

    let requests = server.requests();
    let gql_request = requests
        .iter()
        .find(|request| request.path() == "/gql")
        .expect("gql request");
    assert_eq!(gql_request.method, "POST");
    assert_eq!(gql_request.header("app-platform"), Some("WebPlayer"));
    assert_eq!(
        gql_request.header("origin"),
        Some("https://open.spotify.com")
    );
    assert_eq!(
        gql_request.header("referer"),
        Some("https://open.spotify.com/")
    );
    assert_eq!(
        gql_request.header("authorization"),
        Some("Bearer test-access-token")
    );
    let body = gql_request.json();
    assert_eq!(
        body.get("variables"),
        Some(&json!({})),
        "profileAttributes has no variables"
    );
    assert_eq!(
        body.pointer("/extensions/persistedQuery/version"),
        Some(&json!(1))
    );
}

#[tokio::test]
async fn profile_falls_back_to_rest_when_gql_fails() {
    let server = MockServer::start(|req| {
        if let Some(auth) = spotify_auth(req) {
            return auth;
        }
        match (req.method.as_str(), req.path()) {
            ("POST", "/gql") => MockResponse::json(500, r#"{"error":"boom"}"#),
            ("GET", "/v1/me") => MockResponse::ok_json(
                json!({
                    "id": "user-rest",
                    "display_name": "Rest User",
                    "email": "rest@example.invalid",
                    "images": [{ "url": "https://i.scdn.co/rest-avatar", "width": 640, "height": 640 }]
                })
                .to_string(),
            ),
            _ => MockResponse::empty(404),
        }
    })
    .await;
    let client = spotify_client(&server, None);
    let profile = client.profile().await.expect("profile fallback");
    assert_eq!(profile.id, "user-rest");
    assert_eq!(profile.display_name.as_deref(), Some("Rest User"));
    assert_eq!(profile.email.as_deref(), Some("rest@example.invalid"));
    assert_eq!(
        profile.image_url.as_deref(),
        Some("https://i.scdn.co/rest-avatar")
    );
    let paths: Vec<String> = server
        .requests()
        .into_iter()
        .map(|request| format!("{} {}", request.method, request.path()))
        .collect();
    let gql_index = paths
        .iter()
        .position(|entry| entry == "POST /gql")
        .expect("gql attempted");
    let rest_index = paths
        .iter()
        .position(|entry| entry == "GET /v1/me")
        .expect("rest fallback requested");
    assert!(gql_index < rest_index);
}

#[tokio::test]
async fn saved_tracks_parse_gql_pages_into_canonical_tracks() {
    let server = MockServer::start(|req| {
        if let Some(auth) = spotify_auth(req) {
            return auth;
        }
        match (req.method.as_str(), req.path()) {
            ("POST", "/gql") => {
                let body = req.json();
                if body.get("operationName").and_then(Value::as_str) != Some("fetchLibraryTracks") {
                    return MockResponse::json(500, r#"{"error":"unexpected operation"}"#);
                }
                let offset = body
                    .pointer("/variables/offset")
                    .and_then(Value::as_u64)
                    .unwrap_or(0);
                let synthetic = match offset {
                    0 => json!({
                        "totalCount": 3,
                        "items": [
                            { "track": gql_track_wrapper("spotify:track:t1", "First Song", "Artist One", "Album One", 201000, true) },
                            { "track": gql_track_wrapper("spotify:track:t2", "Second Song", "Artist Two", "Album Two", 180000, false) }
                        ]
                    }),
                    2 => json!({
                        "totalCount": 3,
                        "items": [
                            { "track": gql_track_wrapper("spotify:track:t3", "Third Song", "Artist Three", "Album Three", 240000, false) }
                        ]
                    }),
                    _ => json!({ "totalCount": 3, "items": [] }),
                };
                MockResponse::ok_json(
                    json!({
                        "data": { "me": { "library": { "tracks": synthetic } } }
                    })
                    .to_string(),
                )
            }
            _ => MockResponse::empty(404),
        }
    })
    .await;
    let client = spotify_client(&server, None);
    let tracks = client.saved_tracks(5).await.expect("saved tracks");
    assert_eq!(tracks.len(), 3);

    let first = &tracks[0];
    assert_eq!(first.title, "First Song");
    assert_eq!(first.artists, vec!["Artist One"]);
    assert_eq!(first.album.as_deref(), Some("Album One"));
    assert_eq!(first.duration_ms, 201_000);
    assert!(first.is_explicit);
    assert_eq!(first.isrc, None);
    assert_eq!(
        first.cover_url.as_deref(),
        Some("https://i.scdn.co/First Song-large")
    );
    assert_eq!(
        first.source_hints.get("spotify").map(String::as_str),
        Some("t1")
    );
    assert!(first.added_at_ms > 0);
    for track in &tracks {
        for remote_id in track.source_hints.values() {
            assert!(!remote_id.contains("://"), "{remote_id}");
        }
    }
    assert_eq!(
        tracks[2].source_hints.get("spotify").map(String::as_str),
        Some("t3")
    );
    assert!(!tracks[1].is_explicit);

    let gql_requests: Vec<_> = server
        .requests()
        .into_iter()
        .filter(|request| request.path() == "/gql")
        .collect();
    assert_eq!(gql_requests.len(), 2, "two pages fetched");
    assert_eq!(
        gql_requests[0].json().pointer("/variables/limit"),
        Some(&json!(5))
    );
    assert_eq!(
        gql_requests[0].json().pointer("/variables/offset"),
        Some(&json!(0))
    );
    assert_eq!(
        gql_requests[1].json().pointer("/variables/offset"),
        Some(&json!(2))
    );
    assert_eq!(
        gql_requests[0]
            .json()
            .pointer("/extensions/persistedQuery/sha256Hash"),
        Some(&json!(
            "087278b20b743578a6262c2b0b4bcd20d879c503cc359a2285baf083ef944240"
        ))
    );
    assert_eq!(
        gql_requests[0].header("authorization"),
        Some("Bearer test-access-token")
    );
}

#[tokio::test]
async fn saved_tracks_fall_back_to_rest_me_tracks() {
    let server = MockServer::start(|req| {
        if let Some(auth) = spotify_auth(req) {
            return auth;
        }
        match (req.method.as_str(), req.path()) {
            ("POST", "/gql") => MockResponse::json(500, r#"{"error":"boom"}"#),
            ("GET", "/v1/me/tracks") => {
                assert_eq!(req.query(), "limit=2&offset=0");
                MockResponse::ok_json(
                    json!({
                        "total": 2,
                        "items": [
                            { "added_at": "2024-01-01T00:00:00Z", "track": rest_track("r1", "Rest One", "Rest Artist", "Rest Album", 190000, "USABC1234567") },
                            { "track": { "id": "r2", "name": "Local", "is_local": true } }
                        ]
                    })
                    .to_string(),
                )
            }
            _ => MockResponse::empty(404),
        }
    })
    .await;
    let client = spotify_client(&server, None);
    let tracks = client.saved_tracks(2).await.expect("rest saved tracks");
    assert_eq!(tracks.len(), 1);
    assert_eq!(tracks[0].title, "Rest One");
    assert_eq!(tracks[0].artists, vec!["Rest Artist"]);
    assert_eq!(tracks[0].album.as_deref(), Some("Rest Album"));
    assert_eq!(tracks[0].isrc.as_deref(), Some("USABC1234567"));
    assert_eq!(tracks[0].duration_ms, 190_000);
    assert!(tracks[0].is_explicit);
    assert_eq!(
        tracks[0].cover_url.as_deref(),
        Some("https://i.scdn.co/r1-640")
    );
    assert_eq!(
        tracks[0].source_hints.get("spotify").map(String::as_str),
        Some("r1")
    );
}

#[tokio::test]
async fn playlists_parse_gql_library_v3_wrappers() {
    let server = MockServer::start(|req| {
        if let Some(auth) = spotify_auth(req) {
            return auth;
        }
        match (req.method.as_str(), req.path()) {
            ("POST", "/gql") => {
                let body = req.json();
                assert_eq!(
                    body.get("operationName").and_then(Value::as_str),
                    Some("libraryV3")
                );
                assert_eq!(body.pointer("/variables/flatten"), Some(&json!(true)));
                assert_eq!(
                    body.pointer("/variables/filters"),
                    Some(&json!(["Playlists"]))
                );
                assert_eq!(body.pointer("/variables/includeFoldersWhenFlattening"), Some(&json!(false)));
                MockResponse::ok_json(
                    json!({
                        "data": {
                            "me": {
                                "libraryV3": {
                                    "totalCount": 3,
                                    "pagingInfo": { "limit": 10, "offset": 0 },
                                    "items": [
                                        {
                                            "item": {
                                                "__typename": "PlaylistResponseWrapper",
                                                "_uri": "spotify:playlist:pl1",
                                                "data": {
                                                    "__typename": "Playlist",
                                                    "name": "Morning Mix",
                                                    "description": "Start the day",
                                                    "ownerV2": { "data": { "uri": "spotify:user:owner1", "name": "Owner One" } },
                                                    "images": {
                                                        "items": [
                                                            { "sources": [
                                                                { "url": "https://i.scdn.co/pl1-small", "width": 64, "height": 64 },
                                                                { "url": "https://i.scdn.co/pl1-large", "width": 300, "height": 300 }
                                                            ] }
                                                        ]
                                                    },
                                                    "content": { "totalCount": 12 }
                                                }
                                            }
                                        },
                                        {
                                            "item": {
                                                "__typename": "FolderResponseWrapper",
                                                "data": { "__typename": "Folder", "name": "Ignored Folder" }
                                            }
                                        },
                                        {
                                            "item": {
                                                "__typename": "CollaborativePlaylistResponseWrapper",
                                                "_uri": "spotify:playlist:pl2",
                                                "data": {
                                                    "__typename": "Playlist",
                                                    "name": "Shared Mix",
                                                    "ownerV2": { "data": { "uri": "spotify:user:owner2", "name": "Owner Two" } },
                                                    "content": { "totalCount": 4 }
                                                }
                                            }
                                        }
                                    ]
                                }
                            }
                        }
                    })
                    .to_string(),
                )
            }
            _ => MockResponse::empty(404),
        }
    })
    .await;
    let client = spotify_client(&server, None);
    let playlists: Vec<SpotifyPlaylistInfo> = client.playlists(10).await.expect("playlists");
    assert_eq!(playlists.len(), 2);
    assert_eq!(
        playlists[0],
        SpotifyPlaylistInfo {
            id: "pl1".to_string(),
            name: "Morning Mix".to_string(),
            description: Some("Start the day".to_string()),
            track_count: 12,
            owner: Some("Owner One".to_string()),
            cover_url: Some("https://i.scdn.co/pl1-large".to_string()),
        }
    );
    assert_eq!(playlists[1].id, "pl2");
    assert_eq!(playlists[1].name, "Shared Mix");
    assert_eq!(playlists[1].description, None);
    assert_eq!(playlists[1].track_count, 4);
    assert_eq!(playlists[1].owner.as_deref(), Some("Owner Two"));
    assert_eq!(playlists[1].cover_url, None);
}

#[tokio::test]
async fn playlists_fall_back_to_rest_me_playlists() {
    let server = MockServer::start(|req| {
        if let Some(auth) = spotify_auth(req) {
            return auth;
        }
        match (req.method.as_str(), req.path()) {
            ("POST", "/gql") => MockResponse::json(500, r#"{"error":"boom"}"#),
            ("GET", "/v1/me/playlists") => {
                assert_eq!(req.query(), "limit=5&offset=0");
                MockResponse::ok_json(
                    json!({
                        "total": 1,
                        "items": [{
                            "id": "plr1",
                            "name": "Rest Playlist",
                            "description": "From REST",
                            "owner": { "display_name": "Rest Owner", "id": "owner-id" },
                            "tracks": { "total": 7 },
                            "images": [{ "url": "https://i.scdn.co/plr1", "width": 300, "height": 300 }]
                        }]
                    })
                    .to_string(),
                )
            }
            _ => MockResponse::empty(404),
        }
    })
    .await;
    let client = spotify_client(&server, None);
    let playlists = client.playlists(5).await.expect("rest playlists");
    assert_eq!(playlists.len(), 1);
    assert_eq!(
        playlists[0],
        SpotifyPlaylistInfo {
            id: "plr1".to_string(),
            name: "Rest Playlist".to_string(),
            description: Some("From REST".to_string()),
            track_count: 7,
            owner: Some("Rest Owner".to_string()),
            cover_url: Some("https://i.scdn.co/plr1".to_string()),
        }
    );
}

#[tokio::test]
async fn playlist_tracks_parse_fetch_playlist_and_skip_episodes() {
    let server = MockServer::start(|req| {
        if let Some(auth) = spotify_auth(req) {
            return auth;
        }
        match (req.method.as_str(), req.path()) {
            ("POST", "/gql") => {
                let body = req.json();
                assert_eq!(
                    body.get("operationName").and_then(Value::as_str),
                    Some("fetchPlaylist")
                );
                assert_eq!(
                    body.pointer("/variables/uri"),
                    Some(&json!("spotify:playlist:pl1"))
                );
                assert_eq!(
                    body.pointer("/variables/enableWatchFeedEntrypoint"),
                    Some(&json!(false))
                );
                let mut first = gql_track_wrapper("spotify:track:unused", "Playlist Song", "Playlist Artist", "Playlist Album", 150000, false);
                // The track id comes from the wrapper `_uri` when `data` has no own uri.
                if let Some(data) = first.get_mut("data").and_then(Value::as_object_mut) {
                    data.remove("uri");
                }
                first["_uri"] = json!("spotify:track:pt1");
                MockResponse::ok_json(
                    json!({
                        "data": {
                            "playlistV2": {
                                "content": {
                                    "totalCount": 2,
                                    "items": [
                                        { "uid": "u1", "itemV2": first },
                                        {
                                            "uid": "u2",
                                            "itemV2": {
                                                "_uri": "spotify:episode:ep1",
                                                "data": { "__typename": "Episode", "name": "Episode One" }
                                            }
                                        },
                                        {
                                            "uid": "u3",
                                            "itemV2": gql_track_wrapper("spotify:track:pt2", "Second Track", "Second Artist", "Second Album", 210000, true)
                                        }
                                    ]
                                }
                            }
                        }
                    })
                    .to_string(),
                )
            }
            _ => MockResponse::empty(404),
        }
    })
    .await;
    let client = spotify_client(&server, None);
    let tracks = client
        .playlist_tracks(" spotify:playlist:pl1 ", 10)
        .await
        .expect("playlist tracks");
    assert_eq!(tracks.len(), 2, "episode is skipped");
    assert_eq!(tracks[0].title, "Playlist Song");
    assert_eq!(
        tracks[0].source_hints.get("spotify").map(String::as_str),
        Some("pt1")
    );
    assert_eq!(tracks[1].title, "Second Track");
    assert!(tracks[1].is_explicit);
    assert_eq!(
        tracks[1].source_hints.get("spotify").map(String::as_str),
        Some("pt2")
    );
}

#[tokio::test]
async fn playlist_tracks_fall_back_to_rest_and_truncate_to_limit() {
    let server = MockServer::start(|req| {
        if let Some(auth) = spotify_auth(req) {
            return auth;
        }
        match (req.method.as_str(), req.path()) {
            ("POST", "/gql") => MockResponse::json(500, r#"{"error":"boom"}"#),
            ("GET", "/v1/playlists/pl1/tracks") => {
                assert_eq!(req.query(), "limit=1&offset=0&market=from_token");
                MockResponse::ok_json(
                    json!({
                        "total": 2,
                        "items": [
                            { "track": rest_track("rt1", "Rest Track One", "Artist", "Album", 111000, "ISRC111") },
                            { "track": rest_track("rt2", "Rest Track Two", "Artist", "Album", 222000, "ISRC222") }
                        ]
                    })
                    .to_string(),
                )
            }
            _ => MockResponse::empty(404),
        }
    })
    .await;
    let client = spotify_client(&server, None);
    let tracks = client.playlist_tracks("pl1", 1).await.expect("rest tracks");
    assert_eq!(tracks.len(), 1, "limit truncates REST results");
    assert_eq!(tracks[0].title, "Rest Track One");
    assert_eq!(tracks[0].isrc.as_deref(), Some("ISRC111"));
}

#[tokio::test]
async fn recommendations_use_rest_seed_query_and_parse_tracks() {
    let server = MockServer::start(|req| {
        if let Some(auth) = spotify_auth(req) {
            return auth;
        }
        match (req.method.as_str(), req.path()) {
            ("GET", "/v1/recommendations") => {
                assert_eq!(
                    req.query(),
                    "seed_tracks=t1%2Ct2&seed_artists=a1&limit=10"
                );
                assert_eq!(
                    req.header("authorization"),
                    Some("Bearer test-access-token")
                );
                MockResponse::ok_json(
                    json!({
                        "tracks": [
                            rest_track("rec1", "Recommended One", "Rec Artist", "Rec Album", 200000, "RECISRC1"),
                            null,
                            rest_track("rec2", "Recommended Two", "Rec Artist", "Rec Album", 210000, "RECISRC2")
                        ],
                        "seeds": [{ "id": "t1", "type": "TRACK" }]
                    })
                    .to_string(),
                )
            }
            _ => MockResponse::empty(404),
        }
    })
    .await;
    let client = spotify_client(&server, None);
    let tracks = client
        .recommendations(
            &["t1".to_string(), "t2".to_string()],
            &["a1".to_string()],
            10,
        )
        .await
        .expect("recommendations");
    assert_eq!(tracks.len(), 2);
    assert_eq!(tracks[0].title, "Recommended One");
    assert_eq!(tracks[0].isrc.as_deref(), Some("RECISRC1"));
    assert_eq!(
        tracks[0].source_hints.get("spotify").map(String::as_str),
        Some("rec1")
    );
    assert_eq!(tracks[1].title, "Recommended Two");

    let err = client
        .recommendations(&[], &[], 10)
        .await
        .expect_err("seeds required");
    assert!(err.contains("seed"), "{err}");
    let requests_before = server.request_count();
    assert!(client
        .recommendations(&[], &[], 0)
        .await
        .expect("zero limit")
        .is_empty());
    assert_eq!(
        server.request_count(),
        requests_before,
        "zero limit makes no request"
    );
}

#[tokio::test]
async fn canvas_uses_gql_first_then_protobuf_endpoint() {
    let canvas_url = "https://canvas.example/c1.mp4";
    let mut canvaz = support::proto_len_field(2, canvas_url.as_bytes());
    canvaz.extend(support::proto_len_field(5, b"spotify:track:ct1"));
    let protobuf_response = support::proto_len_field(1, &canvaz);

    let server = MockServer::start(move |req| {
        if let Some(auth) = spotify_auth(req) {
            return auth;
        }
        match (req.method.as_str(), req.path()) {
            ("POST", "/gql") => {
                let body = req.json();
                if body.get("operationName").and_then(Value::as_str) == Some("canvas") {
                    assert_eq!(
                        body.pointer("/variables/trackUri"),
                        Some(&json!("spotify:track:ct1"))
                    );
                    return MockResponse::ok_json(
                        json!({ "data": { "trackUnion": { "canvas": null } } }).to_string(),
                    );
                }
                MockResponse::json(500, r#"{"error":"unexpected"}"#)
            }
            ("POST", "/canvases") => {
                assert_eq!(
                    req.header("authorization"),
                    Some("Bearer test-access-token")
                );
                assert_eq!(req.header("accept"), Some("application/protobuf"));
                assert_eq!(req.header("content-type"), Some("application/protobuf"));
                let expected = encode_canvas_request("spotify:track:ct1");
                assert_eq!(req.body, expected);
                assert_eq!(
                    &req.body[..4],
                    &[0x0A, 0x13, 0x0A, 0x11],
                    "protobuf request prefix"
                );
                MockResponse::protobuf(protobuf_response.clone())
            }
            _ => MockResponse::empty(404),
        }
    })
    .await;
    let client = spotify_client(&server, None);
    let url = client.canvas_url("ct1").await.expect("canvas request");
    assert_eq!(url.as_deref(), Some(canvas_url));
    let canvas_requests = server
        .requests()
        .into_iter()
        .filter(|request| request.path() == "/canvases")
        .count();
    assert_eq!(canvas_requests, 1);

    // GQL-provided URL short-circuits the protobuf call.
    let gql_server = MockServer::start(|req| {
        if let Some(auth) = spotify_auth(req) {
            return auth;
        }
        match (req.method.as_str(), req.path()) {
            ("POST", "/gql") => MockResponse::ok_json(
                json!({
                    "data": { "trackUnion": { "canvas": { "url": "https://canvas.example/gql.mp4" } } }
                })
                .to_string(),
            ),
            _ => MockResponse::empty(404),
        }
    })
    .await;
    let gql_client = spotify_client(&gql_server, None);
    let url = gql_client.canvas_url("ct2").await.expect("canvas gql");
    assert_eq!(url.as_deref(), Some("https://canvas.example/gql.mp4"));
    assert!(gql_server
        .requests()
        .iter()
        .all(|request| request.path() != "/canvases"));
}

#[tokio::test]
async fn lyrics_parse_synced_lines_and_handle_missing_tracks() {
    let server = MockServer::start(|req| {
        if let Some(auth) = spotify_auth(req) {
            return auth;
        }
        match (req.method.as_str(), req.path()) {
            ("GET", "/color-lyrics/v2/track/lt1") => {
                assert_eq!(
                    req.query(),
                    "format=json&vocalRemoval=false&market=from_token"
                );
                assert_eq!(
                    req.header("authorization"),
                    Some("Bearer test-access-token")
                );
                MockResponse::ok_json(
                    json!({
                        "lyrics": {
                            "syncType": "LINE_SYNCED",
                            "language": "en",
                            "lines": [
                                { "startTimeMs": "1000", "words": "Hello" },
                                { "startTimeMs": "2000", "words": "♪" },
                                { "startTimeMs": 3000, "words": "World" }
                            ]
                        }
                    })
                    .to_string(),
                )
            }
            ("GET", "/color-lyrics/v2/track/missing") => MockResponse::empty(404),
            ("GET", "/color-lyrics/v2/track/empty") => MockResponse::ok_json(
                json!({ "lyrics": { "syncType": "UNSYNCED", "lines": [{ "startTimeMs": "0", "words": " " }] } })
                    .to_string(),
            ),
            ("GET", "/color-lyrics/v2/track/broken") => MockResponse::empty(500),
            _ => MockResponse::empty(404),
        }
    })
    .await;
    let client = spotify_client(&server, None);
    let lyrics = client.lyrics("lt1").await.expect("lyrics").expect("some");
    assert_eq!(
        lyrics,
        SpotifyLyrics {
            synced: true,
            sync_type: Some("LINE_SYNCED".to_string()),
            lines: vec![
                SpotifyLyricLine {
                    start_ms: 1000,
                    words: "Hello".to_string(),
                },
                SpotifyLyricLine {
                    start_ms: 3000,
                    words: "World".to_string(),
                },
            ],
            language: Some("en".to_string()),
        }
    );
    assert!(client
        .lyrics("missing")
        .await
        .expect("404 is none")
        .is_none());
    assert!(client
        .lyrics("empty")
        .await
        .expect("empty is none")
        .is_none());
    assert!(client.lyrics("").await.expect("blank id").is_none());
    let err = client.lyrics("broken").await.expect_err("500 is error");
    assert!(err.contains("color-lyrics HTTP 500"), "{err}");
    let token_requests = server
        .requests()
        .iter()
        .filter(|request| request.path() == "/api/token")
        .count();
    assert_eq!(token_requests, 1, "token is cached across calls");
}

#[tokio::test]
async fn set_saved_uses_gql_mutations_and_falls_back_to_rest() {
    let server = MockServer::start(|req| {
        if let Some(auth) = spotify_auth(req) {
            return auth;
        }
        match (req.method.as_str(), req.path()) {
            ("POST", "/gql") => {
                let body = req.json();
                let operation = body
                    .get("operationName")
                    .and_then(Value::as_str)
                    .unwrap_or("");
                let uris = body.pointer("/variables/libraryItemUris");
                if operation == "addToLibrary" {
                    assert_eq!(uris, Some(&json!(["spotify:track:st1"])));
                    assert_eq!(
                        body.pointer("/extensions/persistedQuery/sha256Hash"),
                        Some(&json!(
                            "7c5a69420e2bfae3da5cc4e14cbc8bb3f6090f80afc00ffc179177f19be3f33d"
                        ))
                    );
                    return MockResponse::ok_json(r#"{"data":{"addToLibrary":true}}"#);
                }
                if operation == "removeFromLibrary" {
                    assert_eq!(uris, Some(&json!(["spotify:track:st2"])));
                    return MockResponse::ok_json(r#"{"data":{"removeFromLibrary":true}}"#);
                }
                MockResponse::json(500, r#"{"error":"unexpected operation"}"#)
            }
            _ => MockResponse::empty(404),
        }
    })
    .await;
    let client = spotify_client(&server, None);
    client.set_saved("st1", true).await.expect("like track");
    client.set_saved("st2", false).await.expect("unlike track");
    assert!(server
        .requests()
        .iter()
        .all(|request| request.path() != "/v1/me/tracks"));

    let fallback_server = MockServer::start(|req| {
        if let Some(auth) = spotify_auth(req) {
            return auth;
        }
        match (req.method.as_str(), req.path()) {
            ("POST", "/gql") => MockResponse::json(500, r#"{"error":"boom"}"#),
            ("PUT", "/v1/me/tracks") => {
                assert_eq!(req.query(), "ids=st3");
                assert_eq!(req.json(), json!({ "ids": ["st3"] }));
                MockResponse::empty(200)
            }
            ("DELETE", "/v1/me/tracks") => {
                assert_eq!(req.query(), "ids=st4");
                assert_eq!(req.json(), json!({ "ids": ["st4"] }));
                MockResponse::empty(200)
            }
            _ => MockResponse::empty(404),
        }
    })
    .await;
    let fallback_client = spotify_client(&fallback_server, None);
    fallback_client
        .set_saved("st3", true)
        .await
        .expect("rest like");
    fallback_client
        .set_saved("st4", false)
        .await
        .expect("rest unlike");
    let methods: Vec<(String, String)> = fallback_server
        .requests()
        .into_iter()
        .filter(|request| request.path() == "/v1/me/tracks")
        .map(|request| (request.method.clone(), request.query().to_string()))
        .collect();
    assert_eq!(
        methods,
        vec![
            ("PUT".to_string(), "ids=st3".to_string()),
            ("DELETE".to_string(), "ids=st4".to_string())
        ]
    );
}

/// Serializes tests that mutate the process-wide Spotify shared auth cache: the cache is a
/// global singleton, so an unrelated test calling `clear_spotify_auth_cache()` concurrently would
/// invalidate the entries and request counters this test asserts on.
async fn shared_auth_cache_test_lock() -> tokio::sync::MutexGuard<'static, ()> {
    static LOCK: std::sync::OnceLock<tokio::sync::Mutex<()>> = std::sync::OnceLock::new();
    LOCK.get_or_init(|| tokio::sync::Mutex::new(()))
        .lock()
        .await
}

#[tokio::test]
async fn shared_auth_cache_reuses_nuance_and_token_for_the_same_credentials() {
    let _guard = shared_auth_cache_test_lock().await;
    let server =
        MockServer::start(|req| spotify_auth(req).unwrap_or_else(|| MockResponse::empty(404)))
            .await;
    clear_spotify_auth_cache();

    let first = shared_cache_spotify_client(&server, Some(TEST_SP_KEY));
    let debug = format!("{first:?}");
    assert!(debug.contains("<redacted>"), "{debug}");
    assert!(!debug.contains(TEST_SP_DC), "{debug}");
    assert!(!debug.contains(TEST_SP_KEY), "{debug}");
    assert_eq!(
        first.ensure_token().await.expect("token"),
        "test-access-token"
    );
    assert_eq!(server.request_count(), 3, "gist + server-time + token once");
    assert_eq!(gist_request_count(&server), 1);

    // A second client (the app creates a fresh `SpotifyClient` per Canvas/lyrics call) reuses
    // the shared token without touching the gist, server-time or token endpoints again.
    let second = shared_cache_spotify_client(&server, Some(TEST_SP_KEY));
    assert_eq!(
        second.ensure_token().await.expect("shared token"),
        "test-access-token"
    );
    assert_eq!(
        server.request_count(),
        3,
        "the shared auth cache serves the second client"
    );

    // A forced refresh reuses the shared TOTP secret (no second gist request) but asks the
    // server-time and token endpoints again.
    let session = second.fetch_session().await.expect("forced refresh");
    assert_eq!(session.access_token(), "test-access-token");
    assert_eq!(
        server.request_count(),
        5,
        "server-time + token only for a forced refresh"
    );
    assert_eq!(gist_request_count(&server), 1, "shared nuance is reused");

    // Clearing another account's cache entry must not drop this session.
    clear_spotify_auth_cache_for("some_other_sp_dc");
    let still_cached = shared_cache_spotify_client(&server, Some(TEST_SP_KEY));
    assert_eq!(
        still_cached.ensure_token().await.expect("still cached"),
        "test-access-token"
    );
    assert_eq!(
        server.request_count(),
        5,
        "unrelated account does not clear the cached session"
    );

    // A full clear forces the next client to fetch nuance and token again.
    clear_spotify_auth_cache();
    let third = shared_cache_spotify_client(&server, Some(TEST_SP_KEY));
    assert_eq!(
        third.ensure_token().await.expect("token after clear"),
        "test-access-token"
    );
    assert_eq!(
        server.request_count(),
        8,
        "gist + server-time + token after a full cache clear"
    );
    assert_eq!(gist_request_count(&server), 2);

    // Clients with the shared cache disabled (mock-server default) keep their own state.
    clear_spotify_auth_cache();
    let isolated = spotify_client(&server, Some(TEST_SP_KEY));
    assert_eq!(
        isolated.ensure_token().await.expect("isolated token"),
        "test-access-token"
    );
    assert_eq!(
        server.request_count(),
        11,
        "isolated client fetched its own"
    );
    let shared_after_isolated = shared_cache_spotify_client(&server, Some(TEST_SP_KEY));
    assert_eq!(
        shared_after_isolated
            .ensure_token()
            .await
            .expect("shared token after isolated client"),
        "test-access-token"
    );
    assert_eq!(
        server.request_count(),
        14,
        "the isolated client did not populate the shared cache"
    );

    clear_spotify_auth_cache();
}

#[tokio::test]
async fn shared_auth_cache_clears_nuance_after_a_failed_session() {
    let _guard = shared_auth_cache_test_lock().await;
    let server = MockServer::start(|req| match (req.method.as_str(), req.path()) {
        ("GET", "/gist") => spotify_auth(req).unwrap_or_else(|| MockResponse::empty(404)),
        ("GET", "/server-time") => spotify_auth(req).unwrap_or_else(|| MockResponse::empty(404)),
        ("GET", "/api/token") => MockResponse::ok_json(
            r#"{"accessToken":"anon-token","accessTokenExpirationTimestampMs":4102444800000,"isAnonymous":true}"#,
        ),
        _ => MockResponse::empty(404),
    })
    .await;
    clear_spotify_auth_cache();

    let endpoints = spotify_endpoints(&server);
    for _ in 0..2 {
        let client = SpotifyClient::with_endpoints(
            test_network(),
            "anon_shared_sp_dc",
            None,
            endpoints.clone(),
        )
        .with_shared_auth_cache(true);
        let err = client.ensure_token().await.expect_err("anonymous token");
        assert!(err.contains("anonymous"), "{err}");
    }
    assert_eq!(
        gist_request_count(&server),
        2,
        "a failed session clears the shared nuance cache as well"
    );
    clear_spotify_auth_cache();
}
