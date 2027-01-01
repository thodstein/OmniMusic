mod common;

use common::{fixture_json, spawn_mock, test_network, test_session, CapturedRequest, MockState};
use deezer_full::{
    add_to_playlist_with_endpoints, create_playlist_with_endpoints, deezer_add_to_playlist,
    deezer_create_playlist, deezer_fetch_favorites, deezer_fetch_playlist_tracks,
    deezer_fetch_playlists, deezer_log_listen, deezer_remove_from_playlist, deezer_set_favorite,
    fetch_favorites_with_endpoints, fetch_playlist_tracks_with_endpoints,
    fetch_playlists_with_endpoints, log_listen_with_endpoints, remove_from_playlist_with_endpoints,
    set_favorite_with_endpoints, DeezerEndpoints,
};
use serde_json::{json, Value};

fn endpoints_for(base: &str) -> DeezerEndpoints {
    DeezerEndpoints {
        gw_url: format!("{base}/ajax/gw-light.php"),
        media_url: format!("{base}/v1/get_url"),
        rest_url: base.to_string(),
        user_agent: "OmniMusic-DeezerTest/1.0".to_string(),
    }
}

fn gw_requests(state: &MockState, method: &str) -> Vec<CapturedRequest> {
    state
        .captured()
        .into_iter()
        .filter(|request| request.query_param("method").as_deref() == Some(method))
        .collect()
}

fn track_row(id: &str, title: &str) -> Value {
    json!({
        "SNG_ID": id,
        "SNG_TITLE": title,
        "DURATION": 200,
        "ART_NAME": "Artist",
        "ALB_TITLE": "Album",
        "ALB_PICTURE": "pic",
        "EXPLICIT_LYRICS": 0
    })
}

#[tokio::test]
async fn fetch_favorites_maps_tracks_and_validates() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let session = test_session();
    let gw = endpoints_for(&base);

    state.push_gw(
        "favorite_song.getList",
        200,
        fixture_json("favorites_page.json"),
    );
    let tracks = fetch_favorites_with_endpoints(&network, &session, 10, &gw)
        .await
        .expect("favorites");
    assert_eq!(tracks.len(), 2);
    assert_eq!(
        tracks[0].source_hints.get("deezer").map(String::as_str),
        Some("3135556")
    );
    assert_eq!(tracks[0].title, "Synthetic Track");
    assert_eq!(tracks[0].artists, vec!["Synthetic Artist".to_string()]);
    assert_eq!(tracks[0].album.as_deref(), Some("Synthetic Album"));
    assert_eq!(tracks[0].duration_ms, 245_000);
    assert_eq!(tracks[0].isrc.as_deref(), Some("USXXX0000001"));
    assert!(!tracks[0].is_explicit);
    assert_eq!(
        tracks[1].source_hints.get("deezer").map(String::as_str),
        Some("4200001")
    );
    assert!(tracks[1].is_explicit);
    assert_eq!(tracks[1].duration_ms, 180_000);

    let request = state.last_request();
    assert_eq!(request.method, "POST");
    assert_eq!(request.path, "/ajax/gw-light.php");
    assert_eq!(
        request.query_param("api_token").as_deref(),
        Some(session.api_token.as_str())
    );
    assert_eq!(
        request.header("cookie"),
        Some("arl=synthetic-arl-value; sid=synthetic-sid-value")
    );
    assert_eq!(
        request.json_body(),
        json!({"user_id": "1000001", "nb": 200, "start": 0})
    );

    state.push_gw(
        "favorite_song.getList",
        200,
        fixture_json("favorites_page.json"),
    );
    let capped = fetch_favorites_with_endpoints(&network, &session, 1, &gw)
        .await
        .expect("capped favorites");
    assert_eq!(capped.len(), 1);

    let before = state.captured().len();
    let empty = fetch_favorites_with_endpoints(&network, &session, 0, &gw)
        .await
        .expect("zero limit");
    assert!(empty.is_empty());
    assert_eq!(state.captured().len(), before);

    state.push_gw(
        "favorite_song.getList",
        200,
        json!({"error": [], "results": {}}),
    );
    let err = fetch_favorites_with_endpoints(&network, &session, 5, &gw)
        .await
        .expect_err("missing data must fail");
    assert!(
        err.contains("favorite_song.getList"),
        "unexpected error: {err}"
    );

    let mut bad_session = session.clone();
    bad_session.user_id = "not-a-user".to_string();
    let err = fetch_favorites_with_endpoints(&network, &bad_session, 5, &gw)
        .await
        .expect_err("bad user id");
    assert!(err.contains("id пользователя"), "unexpected error: {err}");
}

#[tokio::test]
async fn fetch_favorites_paginates_until_short_page() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let session = test_session();
    let gw = endpoints_for(&base);

    let rows: Vec<Value> = (0..200)
        .map(|index| track_row(&format!("{}", 10_000 + index), "Row"))
        .collect();
    state.push_gw(
        "favorite_song.getList",
        200,
        json!({"error": [], "results": {"total": 201, "data": rows}}),
    );
    state.push_gw(
        "favorite_song.getList",
        200,
        json!({"error": [], "results": {"total": 201, "data": [track_row("10200", "Last")]}}),
    );
    let tracks = fetch_favorites_with_endpoints(&network, &session, 500, &gw)
        .await
        .expect("paged favorites");
    assert_eq!(tracks.len(), 201);
    assert_eq!(
        tracks
            .last()
            .and_then(|track| track.source_hints.get("deezer"))
            .map(String::as_str),
        Some("10200")
    );
    let requests = gw_requests(&state, "favorite_song.getList");
    assert_eq!(requests.len(), 2);
    assert_eq!(requests[0].json_body()["start"], json!(0));
    assert_eq!(requests[0].json_body()["nb"], json!(200));
    assert_eq!(requests[1].json_body()["start"], json!(200));
}

#[tokio::test]
async fn fetch_playlists_maps_fields_and_paginates() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let session = test_session();
    let gw = endpoints_for(&base);

    state.push_gw(
        "deezer.pageProfile",
        200,
        fixture_json("playlists_page.json"),
    );
    let playlists = fetch_playlists_with_endpoints(&network, &session, &gw)
        .await
        .expect("playlists");
    assert_eq!(playlists.len(), 3);

    assert_eq!(playlists[0].id, "900");
    assert_eq!(playlists[0].title, "My Private Mix");
    assert_eq!(
        playlists[0].description.as_deref(),
        Some("Synthetic description")
    );
    assert_eq!(playlists[0].track_count, Some(3));
    assert_eq!(playlists[0].owner.as_deref(), Some("Test Listener"));
    assert!(!playlists[0].public);

    assert_eq!(playlists[1].id, "901");
    assert_eq!(playlists[1].title, "Shared Mix");
    assert_eq!(playlists[1].description, None);
    assert_eq!(playlists[1].track_count, Some(9));
    assert_eq!(playlists[1].owner.as_deref(), Some("Sam"));
    assert!(playlists[1].public);

    assert_eq!(playlists[2].id, "902");
    assert_eq!(playlists[2].title, "Public Mix");
    assert_eq!(playlists[2].description, None);
    assert_eq!(playlists[2].track_count, Some(0));
    assert_eq!(playlists[2].owner.as_deref(), Some("Test Listener"));
    assert!(playlists[2].public);

    let serialized = serde_json::to_value(&playlists[0]).expect("serialize playlist");
    assert_eq!(serialized["id"], json!("900"));
    assert_eq!(serialized["public"], json!(false));
    assert_eq!(serialized["track_count"], json!(3));

    let request = state.last_request();
    assert_eq!(request.path, "/ajax/gw-light.php");
    assert_eq!(
        request.query_param("method").as_deref(),
        Some("deezer.pageProfile")
    );
    assert_eq!(
        request.json_body(),
        json!({"user_id": 1000001, "tab": "playlists", "nb": 100, "index": 0})
    );

    // Pagination: a full page (100 rows) requires index=100 on the next request.
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let gw = endpoints_for(&base);
    let rows: Vec<Value> = (0..100)
        .map(|index| {
            json!({"PLAYLIST_ID": format!("{}", 5000 + index), "TITLE": "Mix", "STATUS": 0})
        })
        .collect();
    state.push_gw(
        "deezer.pageProfile",
        200,
        json!({"error": [], "results": {"TAB": {"playlists": {"total": "101", "data": rows}}}}),
    );
    state.push_gw(
        "deezer.pageProfile",
        200,
        json!({"error": [], "results": {"TAB": {"playlists": {"total": "101", "data": [{"PLAYLIST_ID": "5100", "TITLE": "Last"}]}}}}),
    );
    let playlists = fetch_playlists_with_endpoints(&network, &session, &gw)
        .await
        .expect("paged playlists");
    assert_eq!(playlists.len(), 101);
    let requests = gw_requests(&state, "deezer.pageProfile");
    assert_eq!(requests.len(), 2);
    assert_eq!(requests[0].json_body()["index"], json!(0));
    assert_eq!(requests[1].json_body()["index"], json!(100));

    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let gw = endpoints_for(&base);
    state.push_gw(
        "deezer.pageProfile",
        200,
        json!({"error": [], "results": {"TAB": {}}}),
    );
    let err = fetch_playlists_with_endpoints(&network, &session, &gw)
        .await
        .expect_err("missing playlist shelf");
    assert!(
        err.contains("deezer.pageProfile"),
        "unexpected error: {err}"
    );

    state.push_gw(
        "deezer.pageProfile",
        200,
        json!({"error": [], "results": {"TAB": {"playlists": {"data": []}}}}),
    );
    let empty = fetch_playlists_with_endpoints(&network, &session, &gw)
        .await
        .expect("empty playlists");
    assert!(empty.is_empty());

    let mut bad_session = session.clone();
    bad_session.user_id.clear();
    let err = fetch_playlists_with_endpoints(&network, &bad_session, &gw)
        .await
        .expect_err("bad user");
    assert!(err.contains("id пользователя"), "unexpected error: {err}");
}

#[tokio::test]
async fn fetch_playlist_tracks_maps_and_validates() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let session = test_session();
    let gw = endpoints_for(&base);

    state.push_gw(
        "playlist.getSongs",
        200,
        fixture_json("playlist_songs_page.json"),
    );
    let tracks = fetch_playlist_tracks_with_endpoints(&network, &session, "900", 10, &gw)
        .await
        .expect("playlist tracks");
    assert_eq!(tracks.len(), 2);
    assert_eq!(
        tracks[0].source_hints.get("deezer").map(String::as_str),
        Some("3135556")
    );
    assert_eq!(tracks[0].title, "Synthetic Track");
    assert!(tracks[0].is_explicit);
    assert_eq!(
        tracks[1].source_hints.get("deezer").map(String::as_str),
        Some("4200001")
    );
    assert_eq!(tracks[1].title, "Second Track");
    assert!(!tracks[1].is_explicit);
    let request = state.last_request();
    assert_eq!(
        request.json_body(),
        json!({"playlist_id": "900", "nb": 200, "start": 0})
    );
    assert_eq!(
        request.query_param("method").as_deref(),
        Some("playlist.getSongs")
    );

    state.push_gw(
        "playlist.getSongs",
        200,
        fixture_json("playlist_songs_page.json"),
    );
    let capped = fetch_playlist_tracks_with_endpoints(&network, &session, "900", 1, &gw)
        .await
        .expect("capped playlist tracks");
    assert_eq!(capped.len(), 1);

    let before = state.captured().len();
    let empty = fetch_playlist_tracks_with_endpoints(&network, &session, "900", 0, &gw)
        .await
        .expect("zero limit");
    assert!(empty.is_empty());
    for bad in ["", "0", "bad", "-1"] {
        let err = fetch_playlist_tracks_with_endpoints(&network, &session, bad, 5, &gw)
            .await
            .expect_err("invalid playlist id");
        assert!(err.contains("id плейлиста"), "unexpected error: {err}");
    }
    assert_eq!(state.captured().len(), before);
}

#[tokio::test]
async fn favorite_writes_send_expected_methods_and_bodies() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let session = test_session();
    let gw = endpoints_for(&base);

    state.push_gw("favorite_song.add", 200, fixture_json("write_ok.json"));
    set_favorite_with_endpoints(&network, &session, "3135556", true, &gw)
        .await
        .expect("like track");
    let request = state.last_request();
    assert_eq!(
        request.query_param("method").as_deref(),
        Some("favorite_song.add")
    );
    assert_eq!(request.json_body(), json!({"SNG_ID": "3135556"}));

    state.push_gw("favorite_song.remove", 200, fixture_json("write_ok.json"));
    set_favorite_with_endpoints(&network, &session, "-72", false, &gw)
        .await
        .expect("unlike uploaded track");
    let request = state.last_request();
    assert_eq!(
        request.query_param("method").as_deref(),
        Some("favorite_song.remove")
    );
    assert_eq!(request.json_body(), json!({"SNG_ID": "-72"}));

    let before = state.captured().len();
    for bad in ["", "0", "-", "--72", "a", "12a"] {
        let err = set_favorite_with_endpoints(&network, &session, bad, true, &gw)
            .await
            .expect_err("invalid track id");
        assert!(err.contains("id трека"), "unexpected error: {err}");
    }
    assert_eq!(state.captured().len(), before);

    state.push_gw(
        "favorite_song.add",
        200,
        json!({"error": {"PERMISSION": "denied"}, "results": []}),
    );
    let err = set_favorite_with_endpoints(&network, &session, "3135556", true, &gw)
        .await
        .expect_err("gateway refusal");
    assert!(err.contains("favorite_song.add"), "unexpected error: {err}");
    assert!(err.contains("PERMISSION"), "unexpected error: {err}");
}

#[tokio::test]
async fn playlist_writes_send_expected_methods_and_validate() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let session = test_session();
    let gw = endpoints_for(&base);

    state.push_gw("playlist.create", 200, fixture_json("playlist_create.json"));
    let id = create_playlist_with_endpoints(
        &network,
        &session,
        "Road Trip",
        &["3135556".to_string(), "-72".to_string()],
        &gw,
    )
    .await
    .expect("create playlist");
    assert_eq!(id, "9001");
    let request = state.last_request();
    assert_eq!(
        request.query_param("method").as_deref(),
        Some("playlist.create")
    );
    assert_eq!(
        request.json_body(),
        json!({
            "title": "Road Trip",
            "description": "",
            "songs": [["3135556", 0], ["-72", 0]],
            "status": 0
        })
    );

    let err = create_playlist_with_endpoints(&network, &session, "   ", &[], &gw)
        .await
        .expect_err("empty title rejected");
    assert!(err.contains("название"), "unexpected error: {err}");
    let err =
        create_playlist_with_endpoints(&network, &session, "Bad Track", &["bad".to_string()], &gw)
            .await
            .expect_err("invalid track rejected");
    assert!(err.contains("id трека"), "unexpected error: {err}");

    state.push_gw(
        "playlist.create",
        200,
        json!({"error": [], "results": "9002"}),
    );
    let id = create_playlist_with_endpoints(&network, &session, "String Id", &[], &gw)
        .await
        .expect("string id");
    assert_eq!(id, "9002");

    state.push_gw(
        "playlist.create",
        200,
        json!({"error": [], "results": null}),
    );
    let err = create_playlist_with_endpoints(&network, &session, "No Id", &[], &gw)
        .await
        .expect_err("missing id");
    assert!(err.contains("id плейлиста"), "unexpected error: {err}");

    state.push_gw(
        "playlist.create",
        200,
        json!({"error": [], "results": {"PLAYLIST_ID": "9003"}}),
    );
    let id = create_playlist_with_endpoints(&network, &session, "Object Id", &[], &gw)
        .await
        .expect("object id");
    assert_eq!(id, "9003");

    state.push_gw("playlist.addSongs", 200, fixture_json("write_ok.json"));
    add_to_playlist_with_endpoints(
        &network,
        &session,
        "900",
        &["111".to_string(), "222".to_string()],
        &gw,
    )
    .await
    .expect("add tracks");
    let request = state.last_request();
    assert_eq!(
        request.query_param("method").as_deref(),
        Some("playlist.addSongs")
    );
    assert_eq!(
        request.json_body(),
        json!({"playlist_id": "900", "songs": [["111", 0], ["222", 0]]})
    );

    state.push_gw("playlist.deleteSongs", 200, fixture_json("write_ok.json"));
    remove_from_playlist_with_endpoints(&network, &session, "900", &["111".to_string()], &gw)
        .await
        .expect("remove track");
    let request = state.last_request();
    assert_eq!(
        request.query_param("method").as_deref(),
        Some("playlist.deleteSongs")
    );
    assert_eq!(
        request.json_body(),
        json!({"playlist_id": "900", "songs": [["111", 0]]})
    );

    let before = state.captured().len();
    add_to_playlist_with_endpoints(&network, &session, "900", &[], &gw)
        .await
        .expect("empty add no-op");
    remove_from_playlist_with_endpoints(&network, &session, "900", &[], &gw)
        .await
        .expect("empty remove no-op");
    for bad_playlist in ["", "0", "bad", "-1"] {
        let err =
            add_to_playlist_with_endpoints(&network, &session, bad_playlist, &["111".into()], &gw)
                .await
                .expect_err("bad playlist id");
        assert!(err.contains("id плейлиста"), "unexpected error: {err}");
    }
    let err = add_to_playlist_with_endpoints(&network, &session, "900", &["bad".into()], &gw)
        .await
        .expect_err("bad track id");
    assert!(err.contains("id трека"), "unexpected error: {err}");
    let err = remove_from_playlist_with_endpoints(&network, &session, "900", &["0".into()], &gw)
        .await
        .expect_err("bad track id");
    assert!(err.contains("id трека"), "unexpected error: {err}");
    assert_eq!(state.captured().len(), before);

    state.push_gw(
        "playlist.addSongs",
        200,
        json!({"error": {"PERMISSION": "readonly"}, "results": []}),
    );
    let err = add_to_playlist_with_endpoints(&network, &session, "900", &["111".into()], &gw)
        .await
        .expect_err("write refusal");
    assert!(err.contains("playlist.addSongs"), "unexpected error: {err}");
    assert!(err.contains("PERMISSION"), "unexpected error: {err}");
}

#[tokio::test]
async fn log_listen_sends_refreezer_payload() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let session = test_session();
    let gw = endpoints_for(&base);

    state.push_gw("log.listen", 200, fixture_json("write_ok.json"));
    let before = core_models::now_ms();
    log_listen_with_endpoints(&network, &session, "3135556", &gw)
        .await
        .expect("log listen");
    let after = core_models::now_ms();
    let request = state.last_request();
    assert_eq!(request.query_param("method").as_deref(), Some("log.listen"));
    let body = request.json_body();
    let params = &body["params"];
    let timestamp = params["timestamp"].as_i64().expect("timestamp");
    assert!(timestamp >= before && timestamp <= after);
    assert_eq!(params["ts_listen"], json!(timestamp));
    assert_eq!(params["type"], json!(1));
    assert_eq!(params["stat"], json!({"seek": 0, "pause": 0, "sync": 1}));
    assert_eq!(
        params["media"],
        json!({"id": "3135556", "type": "song", "format": "MP3_128"})
    );

    let before_requests = state.captured().len();
    let err = log_listen_with_endpoints(&network, &session, "bad", &gw)
        .await
        .expect_err("bad track id");
    assert!(err.contains("id трека"), "unexpected error: {err}");
    assert_eq!(state.captured().len(), before_requests);

    state.push_gw(
        "log.listen",
        200,
        json!({"error": {"DATA_ERROR": "unknown song"}, "results": []}),
    );
    let err = log_listen_with_endpoints(&network, &session, "3135556", &gw)
        .await
        .expect_err("gateway refusal");
    assert!(err.contains("log.listen"), "unexpected error: {err}");
    assert!(err.contains("DATA_ERROR"), "unexpected error: {err}");
}

#[tokio::test]
async fn default_wrappers_validate_before_any_network_call() {
    let network = test_network();
    let session = test_session();
    let mut bad_user = session.clone();
    bad_user.user_id = "bad".to_string();

    assert!(deezer_fetch_favorites(&network, &bad_user, 5)
        .await
        .expect_err("bad user")
        .contains("id пользователя"));
    assert!(deezer_fetch_playlists(&network, &bad_user)
        .await
        .expect_err("bad user")
        .contains("id пользователя"));
    assert!(deezer_fetch_playlist_tracks(&network, &session, "bad", 5)
        .await
        .expect_err("bad playlist")
        .contains("id плейлиста"));
    assert!(deezer_set_favorite(&network, &session, "bad", true)
        .await
        .expect_err("bad track")
        .contains("id трека"));
    assert!(deezer_create_playlist(&network, &session, "  ", &[])
        .await
        .expect_err("empty title")
        .contains("название"));
    assert!(deezer_add_to_playlist(&network, &session, "bad", &[])
        .await
        .expect_err("bad playlist")
        .contains("id плейлиста"));
    assert!(
        deezer_remove_from_playlist(&network, &session, "900", &["bad".into()])
            .await
            .expect_err("bad track")
            .contains("id трека")
    );
    assert!(deezer_log_listen(&network, &session, "bad")
        .await
        .expect_err("bad track")
        .contains("id трека"));

    let empty = deezer_fetch_favorites(&network, &session, 0)
        .await
        .expect("zero limit favorites");
    assert!(empty.is_empty());
    let empty = deezer_fetch_playlist_tracks(&network, &session, "900", 0)
        .await
        .expect("zero limit playlist tracks");
    assert!(empty.is_empty());
}
