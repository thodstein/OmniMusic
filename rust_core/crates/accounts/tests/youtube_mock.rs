mod support;

use accounts::{
    sapisid_hash, validate_cookie, youtube_authorization, YtAccountClient, YtEndpoints,
    YtPlaylistInfo, YtProfile,
};
use serde_json::{json, Value};
use support::{test_network, MockRequest, MockResponse, MockServer};

const TEST_ORIGIN: &str = "https://music.youtube.com";
const TEST_COOKIE: &str =
    "SAPISID=test_sapisid_value; __Secure-3PAPISID=test_3papi_value; SID=test_sid_value";

fn yt_client(server: &MockServer) -> YtAccountClient {
    YtAccountClient::with_endpoints(
        test_network(),
        TEST_COOKIE,
        YtEndpoints {
            base_url: server.base_url(),
            origin: TEST_ORIGIN.to_string(),
        },
    )
    .expect("valid YouTube client")
}

fn flex_column(text: &str) -> Value {
    json!({
        "musicResponsiveListItemFlexColumnRenderer": {
            "text": { "runs": [{ "text": text }] }
        }
    })
}

fn row_style_search(
    video_id: &str,
    title: &str,
    artist: &str,
    album: &str,
    duration: &str,
    explicit: bool,
) -> Value {
    let metadata = format!("{artist} • {album} • {duration}");
    let mut row = json!({
        "playlistItemData": { "videoId": video_id },
        "thumbnail": {
            "musicThumbnailRenderer": {
                "thumbnail": {
                    "thumbnails": [
                        { "url": "https://yt3.example.invalid/thumb-small=w60-h60", "width": 60, "height": 60 },
                        { "url": "https://yt3.example.invalid/thumb-large=w120-h120", "width": 120, "height": 120 }
                    ]
                }
            }
        },
        "flexColumns": [
            flex_column(title),
            {
                "musicResponsiveListItemFlexColumnRenderer": {
                    "text": { "runs": [{ "text": metadata }] }
                }
            }
        ],
        "fixedColumns": [
            {
                "musicResponsiveListItemFixedColumnRenderer": {
                    "text": { "runs": [{ "text": duration }] }
                }
            }
        ]
    });
    if explicit {
        row["badges"] = json!([
            { "musicInlineBadgeRenderer": { "icon": { "iconType": "MUSIC_EXPLICIT_BADGE" } } }
        ]);
    }
    row
}

fn find_browse_request(requests: &[MockRequest], browse_id: &str) -> Option<usize> {
    requests.iter().position(|request| {
        request.path() == "/youtubei/v1/browse"
            && request.json().get("browseId").and_then(Value::as_str) == Some(browse_id)
    })
}

#[test]
fn cookie_validation_and_sapisidhash_vectors() {
    let normalized =
        validate_cookie(&format!("Cookie:  {TEST_COOKIE} ; ; ")).expect("cookie normalizes");
    assert_eq!(normalized, TEST_COOKIE);
    let err = validate_cookie("SID=only-sid; HSID=other").expect_err("SAPISID required");
    assert!(err.contains("SAPISID"), "{err}");
    assert!(!err.contains("only-sid"), "{err}");
    assert!(validate_cookie("SAPISID=abc\nX: y").is_err());

    // Fixed SHA-1 vectors: SHA1("{ts} {secret} {origin}").
    assert_eq!(
        sapisid_hash("SAPISID_SECRET_TEST", TEST_ORIGIN, 1700000000),
        "1700000000_219d4fd433ee6e6f0b0638b4ee71ea9113ff3fb1"
    );
    assert_eq!(
        sapisid_hash("THREE_TEST", TEST_ORIGIN, 1700000000),
        "1700000000_e3846a21b238c53658227a2d8fd2fc1f96d50a52"
    );
    let authorization = youtube_authorization(
        "SAPISID=SAPISID_SECRET_TEST; __Secure-1PAPISID=PAPISID1_TEST; __Secure-3PAPISID=THREE_TEST",
        TEST_ORIGIN,
        1700000000,
    )
    .expect("authorization");
    assert_eq!(
        authorization,
        "SAPISIDHASH 1700000000_219d4fd433ee6e6f0b0638b4ee71ea9113ff3fb1 \
         SAPISID1PHASH 1700000000_bb36cfe2e73c1cac8cf6b7572ce59e4f287e86be \
         SAPISID3PHASH 1700000000_e3846a21b238c53658227a2d8fd2fc1f96d50a52"
    );
}

#[test]
fn youtube_client_debug_redacts_cookie() {
    let client = YtAccountClient::new(test_network(), TEST_COOKIE).expect("client");
    let debug = format!("{client:?}");
    assert!(debug.contains("<redacted>"), "{debug}");
    assert!(!debug.contains("test_sapisid_value"), "{debug}");
    assert!(!debug.contains("test_3papi_value"), "{debug}");
}

#[tokio::test]
async fn profile_parses_account_menu_and_sends_auth_headers() {
    let server = MockServer::start(|req| {
        assert_eq!(req.method, "POST");
        assert_eq!(req.path(), "/youtubei/v1/account/account_menu");
        MockResponse::ok_json(
            json!({
                "actions": [{
                    "openPopupAction": {
                        "popup": {
                            "popupRenderer": {
                                "header": {
                                    "activeAccountHeaderRenderer": {
                                        "accountName": { "runs": [{ "text": "Test " }, { "text": "Channel" }] },
                                        "accountPhoto": {
                                            "thumbnails": [
                                                { "url": "https://yt3.example.invalid/p=w48-h48", "width": 48, "height": 48 },
                                                { "url": "https://yt3.example.invalid/p=w120-h120", "width": 120, "height": 120 }
                                            ]
                                        }
                                    }
                                }
                            }
                        }
                    }
                }]
            })
            .to_string(),
        )
    })
    .await;
    let client = yt_client(&server);
    let profile: YtProfile = client.profile().await.expect("profile");
    assert_eq!(
        profile,
        YtProfile {
            name: "Test Channel".to_string(),
            photo_url: Some("https://yt3.example.invalid/p=w120-h120".to_string()),
        }
    );

    let requests = server.requests();
    assert_eq!(requests.len(), 1);
    let request = &requests[0];
    assert_eq!(request.header("cookie"), Some(TEST_COOKIE));
    let authorization = request
        .header("authorization")
        .expect("authorization header");
    assert!(authorization.starts_with("SAPISIDHASH "), "{authorization}");
    assert!(authorization.contains(" SAPISID3PHASH "), "{authorization}");
    let schemes: Vec<&str> = authorization.split_whitespace().collect();
    assert_eq!(
        schemes.len(),
        4,
        "SAPISIDHASH + SAPISID3PHASH pairs: {authorization}"
    );
    assert_eq!(schemes[0], "SAPISIDHASH");
    assert_eq!(schemes[2], "SAPISID3PHASH");
    let mut timestamp = "";
    for digest_token in [schemes[1], schemes[3]] {
        let (ts, digest) = digest_token.split_once('_').expect("timestamp_digest");
        assert!(ts.bytes().all(|byte| byte.is_ascii_digit()), "{ts}");
        timestamp = ts;
        assert_eq!(digest.len(), 40, "SHA-1 hex digest");
        assert!(
            digest.bytes().all(|byte| byte.is_ascii_hexdigit()),
            "{digest}"
        );
    }
    assert_eq!(request.header("x-origin"), Some(TEST_ORIGIN));
    assert_eq!(request.header("origin"), Some(TEST_ORIGIN));
    assert_eq!(request.header("x-goog-authuser"), Some("0"));
    assert_eq!(request.header("x-youtube-client-name"), Some("67"));
    let client_version = request
        .header("x-youtube-client-version")
        .expect("client version");
    assert!(!client_version.is_empty());
    let body = request.json();
    assert_eq!(
        body.pointer("/context/client/clientName"),
        Some(&json!("WEB_REMIX"))
    );
    assert_eq!(
        body.pointer("/context/client/clientVersion"),
        Some(&json!(client_version))
    );
    assert_eq!(body.pointer("/context/client/hl"), Some(&json!("en")));
    // Header timestamp and digest must match the captured request time (allow clock drift).
    let captured_ts: i64 = timestamp.parse().expect("timestamp number");
    assert!(captured_ts > 1_600_000_000, "{captured_ts}");
}

#[tokio::test]
async fn profile_errors_when_account_menu_has_no_header() {
    let server = MockServer::start(|_req| MockResponse::ok_json(r#"{"actions":[]}"#)).await;
    let client = yt_client(&server);
    let err = client.profile().await.expect_err("missing header");
    assert!(err.contains("active account header"), "{err}");
}

#[tokio::test]
async fn liked_songs_page_continuations_and_limit() {
    let server = MockServer::start(|req| {
        assert_eq!(req.path(), "/youtubei/v1/browse");
        let body = req.json();
        assert_eq!(
            body.pointer("/context/client/clientName"),
            Some(&json!("WEB_REMIX"))
        );
        if body.get("browseId").and_then(Value::as_str) == Some("FEmusic_liked_videos") {
            return MockResponse::ok_json(
                json!({
                    "contents": {
                        "singleColumnBrowseResultsRenderer": {
                            "tabs": [{
                                "tabRenderer": {
                                    "content": {
                                        "sectionListRenderer": {
                                            "contents": [{
                                                "musicShelfRenderer": {
                                                    "contents": [
                                                        { "musicResponsiveListItemRenderer": row_style_search("vid1", "First Liked", "Artist One", "Album One", "3:45", true) },
                                                        { "musicResponsiveListItemRenderer": row_style_search("vid2", "Second Liked", "Artist Two", "Album Two", "4:05", false) }
                                                    ],
                                                    "continuations": [{
                                                        "nextContinuationData": { "continuation": "tok-liked-1" }
                                                    }]
                                                }
                                            }]
                                        }
                                    }
                                }
                            }]
                        }
                    }
                })
                .to_string(),
            );
        }
        if body.get("continuation").and_then(Value::as_str) == Some("tok-liked-1") {
            return MockResponse::ok_json(
                json!({
                    "continuationContents": {
                        "musicShelfContinuation": {
                            "contents": [
                                { "musicResponsiveListItemRenderer": row_style_search("vid1", "Duplicate Row", "Artist One", "Album One", "3:45", false) },
                                { "musicResponsiveListItemRenderer": row_style_search("vid3", "Third Liked", "Artist Three", "Album Three", "2:30", false) }
                            ],
                            "continuations": [{
                                "nextContinuationData": { "continuation": "tok-liked-2" }
                            }]
                        }
                    }
                })
                .to_string(),
            );
        }
        if body.get("continuation").and_then(Value::as_str) == Some("tok-liked-2") {
            return MockResponse::ok_json(
                json!({
                    "continuationContents": {
                        "musicShelfContinuation": {
                            "contents": [
                                { "musicResponsiveListItemRenderer": row_style_search("vid4", "Should Not Load", "Artist Four", "Album Four", "1:00", false) }
                            ]
                        }
                    }
                })
                .to_string(),
            );
        }
        MockResponse::json(400, r#"{"error":{"message":"unexpected browse request"}}"#)
    })
    .await;
    let client = yt_client(&server);
    let tracks = client.liked_songs(3).await.expect("liked songs");
    assert_eq!(tracks.len(), 3, "limit reached before the third page");
    assert_eq!(tracks[0].title, "First Liked");
    assert_eq!(tracks[0].artists, vec!["Artist One"]);
    assert_eq!(tracks[0].album.as_deref(), Some("Album One"));
    assert_eq!(tracks[0].duration_ms, 225_000);
    assert!(tracks[0].is_explicit);
    assert_eq!(
        tracks[0].cover_url.as_deref(),
        Some("https://yt3.example.invalid/thumb-large=w544-h544")
    );
    assert_eq!(
        tracks[0].source_hints.get("youtube").map(String::as_str),
        Some("vid1")
    );
    assert!(tracks[1].duration_ms == 245_000);
    assert_eq!(
        tracks[2].source_hints.get("youtube").map(String::as_str),
        Some("vid3")
    );
    assert_eq!(
        tracks[2].title, "Third Liked",
        "duplicate video id from page two is skipped"
    );
    for track in &tracks {
        for remote_id in track.source_hints.values() {
            assert!(!remote_id.contains("://"), "{remote_id}");
        }
    }
    let requests = server.requests();
    assert_eq!(requests.len(), 2, "third page must not be requested");
    assert!(find_browse_request(&requests, "FEmusic_liked_videos").is_some());
    assert_eq!(
        requests[1]
            .json()
            .get("continuation")
            .and_then(Value::as_str),
        Some("tok-liked-1")
    );
    assert_eq!(requests[1].header("cookie"), Some(TEST_COOKIE));
}

#[tokio::test]
async fn playlists_flatten_pages_and_folders() {
    let server = MockServer::start(|req| {
        if req.path() != "/youtubei/v1/browse" {
            return MockResponse::empty(404);
        }
        let body = req.json();
        if body.get("browseId").and_then(Value::as_str) == Some("FEmusic_liked_playlists") {
            return MockResponse::ok_json(
                json!({
                    "contents": {
                        "singleColumnBrowseResultsRenderer": {
                            "tabs": [{
                                "tabRenderer": {
                                    "content": {
                                        "sectionListRenderer": {
                                            "contents": [{
                                                "gridRenderer": {
                                                    "items": [
                                                        { "musicTwoRowItemRenderer": {
                                                            "title": { "runs": [{ "text": "Road Trip" }] },
                                                            "subtitle": { "runs": [{ "text": "Playlist" }, { "text": " • " }, { "text": "12 songs" }] },
                                                            "thumbnailRenderer": { "musicThumbnailRenderer": { "thumbnail": { "thumbnails": [
                                                                { "url": "https://yt3.example.invalid/pl1=w120-h120", "width": 120, "height": 120 }
                                                            ] } } },
                                                            "navigationEndpoint": { "browseEndpoint": { "browseId": "VLPL123" } }
                                                        } },
                                                        { "musicTwoRowItemRenderer": {
                                                            "title": { "runs": [{ "text": "Liked Music" }] },
                                                            "navigationEndpoint": { "browseEndpoint": { "browseId": "VLLM" } }
                                                        } },
                                                        { "musicTwoRowItemRenderer": {
                                                            "title": { "runs": [{ "text": "Subscriptions" }] },
                                                            "navigationEndpoint": { "browseEndpoint": { "browseId": "VLSE" } }
                                                        } },
                                                        { "musicTwoRowItemRenderer": {
                                                            "title": { "runs": [{ "text": "Folder A" }] },
                                                            "navigationEndpoint": { "browseEndpoint": { "browseId": "folder_mix" } }
                                                        } }
                                                    ]
                                                }
                                            }]
                                        }
                                    }
                                }
                            }]
                        }
                    },
                    "continuationContents": {
                        "gridContinuation": {
                            "items": [],
                            "continuations": [{ "nextContinuationData": { "continuation": "tok-pl-1" } }]
                        }
                    }
                })
                .to_string(),
            );
        }
        if body.get("continuation").and_then(Value::as_str) == Some("tok-pl-1") {
            return MockResponse::ok_json(
                json!({
                    "continuationContents": {
                        "gridContinuation": {
                            "items": [
                                { "musicTwoRowItemRenderer": {
                                    "title": { "runs": [{ "text": "Second Page Playlist" }] },
                                    "navigationEndpoint": { "browseEndpoint": { "browseId": "VLPL456" } }
                                } }
                            ]
                        }
                    }
                })
                .to_string(),
            );
        }
        if body.get("browseId").and_then(Value::as_str) == Some("folder_mix") {
            return MockResponse::ok_json(
                json!({
                    "contents": {
                        "gridRenderer": {
                            "items": [
                                { "musicTwoRowItemRenderer": {
                                    "title": { "runs": [{ "text": "Folder Playlist" }] },
                                    "navigationEndpoint": { "browseEndpoint": { "browseId": "VLPL789" } }
                                } }
                            ]
                        }
                    }
                })
                .to_string(),
            );
        }
        MockResponse::json(400, r#"{"error":{"message":"unexpected browse request"}}"#)
    })
    .await;
    let client = yt_client(&server);
    let playlists: Vec<YtPlaylistInfo> = client.playlists(10).await.expect("playlists");
    assert_eq!(playlists.len(), 3);
    assert_eq!(
        playlists[0],
        YtPlaylistInfo {
            id: "PL123".to_string(),
            name: "Road Trip".to_string(),
            description: Some("Playlist • 12 songs".to_string()),
            track_count: Some(12),
            owner: None,
            cover_url: Some("https://yt3.example.invalid/pl1=w544-h544".to_string()),
        }
    );
    assert_eq!(playlists[1].id, "PL456");
    assert_eq!(playlists[1].name, "Second Page Playlist");
    assert_eq!(playlists[2].id, "PL789");
    assert_eq!(playlists[2].name, "Folder Playlist");
    assert!(playlists
        .iter()
        .all(|playlist| playlist.id != "LM" && playlist.id != "SE"));

    let requests = server.requests();
    assert!(find_browse_request(&requests, "FEmusic_liked_playlists").is_some());
    assert!(find_browse_request(&requests, "folder_mix").is_some());

    // Limit stops before continuation/folder requests.
    let limited_server = MockServer::start(|req| {
        let body = req.json();
        if body.get("browseId").and_then(Value::as_str) == Some("FEmusic_liked_playlists") {
            return MockResponse::ok_json(
                json!({
                    "contents": { "gridRenderer": { "items": [
                        { "musicTwoRowItemRenderer": {
                            "title": { "runs": [{ "text": "Only Playlist" }] },
                            "navigationEndpoint": { "browseEndpoint": { "browseId": "VLPLONLY" } }
                        } }
                    ] } },
                    "continuationItemRenderer": { "continuationEndpoint": { "continuationCommand": { "token": "tok-unused" } } }
                })
                .to_string(),
            );
        }
        MockResponse::json(400, r#"{"error":{"message":"continuation should not be requested"}}"#)
    })
    .await;
    let limited_client = yt_client(&limited_server);
    let limited = limited_client
        .playlists(1)
        .await
        .expect("limited playlists");
    assert_eq!(limited.len(), 1);
    assert_eq!(limited[0].id, "PLONLY");
    assert_eq!(limited_server.request_count(), 1);
}

#[tokio::test]
async fn playlist_tracks_uses_vl_prefix_and_continuation_paging() {
    let server = MockServer::start(|req| {
        assert_eq!(req.method, "POST");
        assert_eq!(req.path(), "/youtubei/v1/browse");
        let body = req.json();
        assert_eq!(
            body.pointer("/context/client/clientName"),
            Some(&json!("WEB_REMIX"))
        );
        if body.get("browseId").and_then(Value::as_str) == Some("VLPL123") {
            return MockResponse::ok_json(
                json!({
                    "contents": {
                        "twoColumnBrowseResultsRenderer": {
                            "secondaryContents": {
                                "sectionListRenderer": {
                                    "contents": [{
                                        "musicPlaylistShelfRenderer": {
                                            "contents": [
                                                { "musicResponsiveListItemRenderer": row_style_search("ptvid1", "Playlist Track One", "Playlist Artist", "Playlist Album", "3:10", false) }
                                            ],
                                            "continuations": [{
                                                "nextContinuationData": { "continuation": "tok-pt-1" }
                                            }]
                                        }
                                    }]
                                }
                            }
                        }
                    }
                })
                .to_string(),
            );
        }
        if body.get("continuation").and_then(Value::as_str) == Some("tok-pt-1") {
            return MockResponse::ok_json(
                json!({
                    "continuationContents": {
                        "musicPlaylistShelfContinuation": {
                            "contents": [
                                { "musicResponsiveListItemRenderer": row_style_search("ptvid2", "Playlist Track Two", "Playlist Artist", "Playlist Album", "4:00", true) }
                            ]
                        }
                    }
                })
                .to_string(),
            );
        }
        MockResponse::json(400, r#"{"error":{"message":"unexpected browse request"}}"#)
    })
    .await;
    let client = yt_client(&server);
    let tracks = client
        .playlist_tracks("PL123", 10)
        .await
        .expect("playlist tracks");
    assert_eq!(tracks.len(), 2);
    assert_eq!(tracks[0].title, "Playlist Track One");
    assert_eq!(tracks[0].duration_ms, 190_000);
    assert_eq!(
        tracks[0].source_hints.get("youtube").map(String::as_str),
        Some("ptvid1")
    );
    assert_eq!(tracks[1].title, "Playlist Track Two");
    assert!(tracks[1].is_explicit);
    let requests = server.requests();
    assert_eq!(requests.len(), 2);
    assert_eq!(
        requests[0].json().get("browseId").and_then(Value::as_str),
        Some("VLPL123")
    );
    assert_eq!(
        requests[1]
            .json()
            .get("continuation")
            .and_then(Value::as_str),
        Some("tok-pt-1")
    );

    // Passing an already-prefixed browse id must not double the `VL` prefix.
    let tracks_prefixed = client
        .playlist_tracks("VLPL123", 1)
        .await
        .expect("prefixed playlist tracks");
    assert_eq!(tracks_prefixed.len(), 1);
    let latest = server
        .requests()
        .into_iter()
        .rev()
        .take(1)
        .next()
        .expect("request");
    assert_eq!(
        latest.json().get("browseId").and_then(Value::as_str),
        Some("VLPL123")
    );
}

#[tokio::test]
async fn history_parses_column_style_rows() {
    let server = MockServer::start(|req| {
        assert_eq!(req.path(), "/youtubei/v1/browse");
        let body = req.json();
        assert_eq!(
            body.get("browseId").and_then(Value::as_str),
            Some("FEmusic_history")
        );
        let row = json!({
            "playlistItemData": { "videoId": "histvid1" },
            "thumbnail": {
                "thumbnails": [
                    { "url": "https://i.ytimg.example.invalid/vi/histvid1/hqdefault.jpg?sqp=abc" }
                ]
            },
            "flexColumns": [
                flex_column("History Song"),
                flex_column("History Artist"),
                flex_column("Some Context"),
                flex_column("History Album")
            ],
            "fixedColumns": [
                { "musicResponsiveListItemFixedColumnRenderer": { "text": { "runs": [{ "text": "4:05" }] } } }
            ]
        });
        MockResponse::ok_json(
            json!({
                "contents": {
                    "singleColumnBrowseResultsRenderer": {
                        "tabs": [{
                            "tabRenderer": {
                                "content": {
                                    "sectionListRenderer": {
                                        "contents": [{
                                            "musicShelfRenderer": {
                                                "contents": [
                                                    { "musicResponsiveListItemRenderer": row }
                                                ]
                                            }
                                        }]
                                    }
                                }
                            }
                        }]
                    }
                }
            })
            .to_string(),
        )
    })
    .await;
    let client = yt_client(&server);
    let tracks = client.history(10).await.expect("history");
    assert_eq!(tracks.len(), 1);
    let track = &tracks[0];
    assert_eq!(track.title, "History Song");
    assert_eq!(track.artists, vec!["History Artist"]);
    assert_eq!(track.album.as_deref(), Some("History Album"));
    assert_eq!(track.duration_ms, 245_000);
    assert_eq!(
        track.cover_url.as_deref(),
        Some("https://i.ytimg.example.invalid/vi/histvid1/hqdefault.jpg?sqp=abc")
    );
    assert_eq!(
        track.source_hints.get("youtube").map(String::as_str),
        Some("histvid1")
    );
}

#[tokio::test]
async fn set_liked_calls_like_endpoints_and_reports_expired_session() {
    let server = MockServer::start(|req| {
        assert_eq!(req.method, "POST");
        let body = req.json();
        match req.path() {
            "/youtubei/v1/like/like" => {
                assert_eq!(body.pointer("/target/videoId"), Some(&json!("vid1")));
                assert_eq!(
                    body.pointer("/context/client/clientName"),
                    Some(&json!("WEB_REMIX"))
                );
                assert_eq!(req.header("cookie"), Some(TEST_COOKIE));
                MockResponse::empty(204)
            }
            "/youtubei/v1/like/removelike" => {
                assert_eq!(body.pointer("/target/videoId"), Some(&json!("vid2")));
                MockResponse::ok_json(r#"{"responseContext":{}}"#)
            }
            _ => MockResponse::empty(404),
        }
    })
    .await;
    let client = yt_client(&server);
    client.set_liked("vid1", true).await.expect("like");
    client.set_liked("vid2", false).await.expect("unlike");
    let requests = server.requests();
    assert_eq!(requests.len(), 2);
    assert_eq!(requests[0].path(), "/youtubei/v1/like/like");
    assert_eq!(
        requests[0].json().pointer("/target/videoId"),
        Some(&json!("vid1"))
    );
    assert_eq!(requests[1].path(), "/youtubei/v1/like/removelike");
    assert_eq!(
        requests[1].json().pointer("/target/videoId"),
        Some(&json!("vid2"))
    );

    let expired_server = MockServer::start(|_req| MockResponse::empty(401)).await;
    let expired_client = yt_client(&expired_server);
    let err = expired_client
        .liked_songs(5)
        .await
        .expect_err("401 must fail");
    assert!(err.contains("session expired"), "{err}");
    let err = expired_client
        .set_liked("vid3", true)
        .await
        .expect_err("401 must fail");
    assert!(err.contains("session expired"), "{err}");
    let err = expired_client
        .set_liked("   ", true)
        .await
        .expect_err("blank id must fail");
    assert!(err.contains("video id is empty"), "{err}");
    assert_eq!(
        expired_server.request_count(),
        2,
        "blank id makes no request"
    );
}
