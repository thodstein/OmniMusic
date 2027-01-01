mod common;

use common::{fixture, fixture_json, spawn_mock, test_network, test_session, MockState};
use core_models::CacheStatus;
use deezer_full::{
    flow_tracks_with_endpoints, login_with_endpoints, prepare_stream_with_endpoints,
    prepare_stream_with_endpoints_cap, DeezerEndpoints, ARL_INVALID_MESSAGE,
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

fn with_media_url(mut media: Value, url: &str) -> Value {
    media["data"][0]["media"][0]["sources"][0]["url"] = json!(url);
    media
}

fn fixture_song(track_id: &str, token: &str, gain: f64, fallback: Value) -> Value {
    json!({
        "error": {},
        "results": {
            "SNG_ID": track_id,
            "TRACK_TOKEN": token,
            "GAIN": gain,
            "FALLBACK": fallback,
        }
    })
}

#[tokio::test]
async fn login_with_endpoints_parses_session_and_sends_arl_cookie() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);

    let (session, info) = login_with_endpoints(&network, "  synthetic-arl  ", &endpoints)
        .await
        .expect("login should succeed");

    assert_eq!(session.arl, "synthetic-arl");
    assert_eq!(session.sid, "test-session-sid");
    assert_eq!(session.api_token, "synthetic-check-form-token");
    assert_eq!(session.user_id, "1000001");
    assert_eq!(session.license_token, "synthetic-license-token");
    assert_eq!(session.user_name, "Test Listener");
    assert_eq!(session.offer, "Deezer Premium");
    assert!(session.can_hq);
    assert!(session.can_hifi);

    assert_eq!(info.user_id, "1000001");
    assert_eq!(info.name, "Test Listener");
    assert_eq!(info.offer, "Deezer Premium");
    assert!(info.can_hq);
    assert!(info.can_hifi);
    assert!(info.premium);
    assert!(info.logged_in);

    let value = serde_json::to_value(&info).expect("serialize account info");
    assert_eq!(value["premium"], json!(true));
    assert_eq!(value["logged_in"], json!(true));

    let request = state.last_request();
    assert_eq!(request.method, "POST");
    assert_eq!(request.path, "/ajax/gw-light.php");
    assert_eq!(
        request.query_param("method").as_deref(),
        Some("deezer.getUserData")
    );
    assert_eq!(request.query_param("input").as_deref(), Some("3"));
    assert_eq!(request.query_param("api_version").as_deref(), Some("1.0"));
    assert_eq!(request.query_param("api_token").as_deref(), Some(""));
    assert_eq!(request.header("cookie"), Some("arl=synthetic-arl"));
    assert_eq!(
        request.header("user-agent"),
        Some(endpoints.user_agent.as_str())
    );
    assert!(request
        .header("content-type")
        .is_some_and(|v| v.starts_with("application/json")));
    assert_eq!(request.json_body(), json!({}));
}

#[tokio::test]
async fn login_rejects_empty_arl_without_network_call() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);

    for arl in ["", "   ", "\t\n"] {
        let err = login_with_endpoints(&network, arl, &endpoints)
            .await
            .expect_err("empty ARL must fail");
        assert_eq!(err, ARL_INVALID_MESSAGE);
    }
    assert!(state.captured().is_empty());
}

#[tokio::test]
async fn login_maps_anonymous_and_auth_errors_to_invalid_arl() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);

    let anonymous = json!({
        "error": [],
        "results": {
            "checkForm": "",
            "USER": {"USER_ID": 0, "OPTIONS": {}},
            "OFFERS": []
        }
    });
    state.set_login(200, anonymous, None);
    let err = login_with_endpoints(&network, "bad-arl", &endpoints)
        .await
        .expect_err("anonymous session must fail");
    assert_eq!(err, ARL_INVALID_MESSAGE);

    let auth_error = json!({
        "error": {"VALID_TOKEN_REQUIRED": "AUTH"},
        "results": []
    });
    state.set_login(200, auth_error, None);
    let err = login_with_endpoints(&network, "bad-arl", &endpoints)
        .await
        .expect_err("AUTH envelope must fail");
    assert_eq!(err, ARL_INVALID_MESSAGE);
}

#[tokio::test]
async fn login_surfaces_non_auth_errors_and_http_failures() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);

    state.set_login(
        200,
        json!({"error": {"GATEWAY_ERROR": "quota exhausted"}, "results": []}),
        None,
    );
    let err = login_with_endpoints(&network, "arl", &endpoints)
        .await
        .expect_err("gateway error must fail");
    assert!(err.contains("quota exhausted"), "unexpected error: {err}");
    assert_ne!(err, ARL_INVALID_MESSAGE);

    state.set_login(500, json!({"error": [], "results": {}}), None);
    let err = login_with_endpoints(&network, "arl", &endpoints)
        .await
        .expect_err("http 500 must fail");
    assert!(err.contains("500"), "unexpected error: {err}");
}

#[tokio::test]
async fn login_offer_fallback_name_and_mobile_entitlements() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);

    let body = json!({
        "error": {},
        "results": {
            "checkForm": "token-mobile",
            "USER": {
                "USER_ID": "2000002",
                "FIRSTNAME": "Mobile Listener",
                "OPTIONS": {
                    "license_token": "license-mobile",
                    "web_hq": false,
                    "web_lossless": false,
                    "mobile_hq": true,
                    "mobile_lossless": true
                }
            },
            "OFFERS": []
        }
    });
    state.set_login(200, body, Some("sid-mobile"));
    let (session, info) = login_with_endpoints(&network, "arl-mobile", &endpoints)
        .await
        .expect("login fallback offer");
    assert_eq!(session.user_name, "Mobile Listener");
    assert_eq!(session.offer, "Deezer (HiFi)");
    assert_eq!(session.sid, "sid-mobile");
    assert!(session.can_hq);
    assert!(session.can_hifi);
    assert!(info.premium);
}

#[tokio::test]
async fn prepare_stream_full_flac_plan_and_request_shapes() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    state.set_song("3135556", fixture_json("song_data.json"));
    state.push_media(
        200,
        with_media_url(
            fixture_json("media_ok.json"),
            "https://cdn.example.test/3135556.flac",
        ),
    );

    let plan = prepare_stream_with_endpoints(&network, &session, "3135556", true, &endpoints)
        .await
        .expect("prepare full stream");
    assert_eq!(plan.cdn_url, "https://cdn.example.test/3135556.flac");
    assert_eq!(plan.media_track_id, "3135556");
    assert_eq!(plan.format, "FLAC");
    assert!(plan.encrypted);
    assert!(!plan.preview);
    assert!(
        (plan.gain_db - (-7.14)).abs() < 1e-6,
        "gain {}",
        plan.gain_db
    );

    let captured = state.captured();
    assert_eq!(captured.len(), 2);
    let song_request = &captured[0];
    assert_eq!(song_request.path, "/ajax/gw-light.php");
    assert_eq!(
        song_request.query_param("method").as_deref(),
        Some("song.getData")
    );
    assert_eq!(
        song_request.query_param("api_token").as_deref(),
        Some(session.api_token.as_str())
    );
    assert_eq!(
        song_request.header("cookie"),
        Some("arl=synthetic-arl-value; sid=synthetic-sid-value")
    );
    assert_eq!(
        song_request.header("user-agent"),
        Some("OmniMusic-DeezerTest/1.0")
    );
    assert_eq!(song_request.json_body(), json!({"sng_id": "3135556"}));

    let media_request = &captured[1];
    assert_eq!(media_request.path, "/v1/get_url");
    assert_eq!(media_request.method, "POST");
    assert!(media_request
        .header("content-type")
        .is_some_and(|v| v.starts_with("application/json")));
    let body = media_request.json_body();
    assert_eq!(body["license_token"], json!(session.license_token));
    assert_eq!(body["track_tokens"], json!(["synthetic-track-token"]));
    assert_eq!(body["media"][0]["type"], json!("FULL"));
    let formats: Vec<&str> = body["media"][0]["formats"]
        .as_array()
        .expect("formats array")
        .iter()
        .map(|entry| {
            assert_eq!(entry["cipher"], json!("BF_CBC_STRIPE"));
            entry["format"].as_str().expect("format string")
        })
        .collect();
    assert_eq!(
        formats,
        vec!["FLAC", "MP3_320", "MP3_128", "MP3_64", "MP3_MISC"]
    );
}

#[tokio::test]
async fn prepare_stream_format_order_respects_preference_and_entitlements() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let mut session = test_session();

    let media_url = "https://cdn.example.test/track.bin";
    state.set_song("42", fixture_song("42", "tok-42", 0.0, json!([])));
    state.push_media(
        200,
        with_media_url(fixture_json("media_ok.json"), media_url),
    );
    state.push_media(
        200,
        with_media_url(fixture_json("media_ok.json"), media_url),
    );
    prepare_stream_with_endpoints(&network, &session, "42", false, &endpoints)
        .await
        .expect("high quality plan");
    let media_calls: Vec<_> = state
        .captured()
        .into_iter()
        .filter(|request| request.path == "/v1/get_url")
        .collect();
    let formats: Vec<String> = media_calls[0].json_body()["media"][0]["formats"]
        .as_array()
        .expect("formats")
        .iter()
        .map(|entry| entry["format"].as_str().unwrap_or_default().to_string())
        .collect();
    assert_eq!(formats, vec!["MP3_320", "MP3_128", "MP3_64", "MP3_MISC"]);

    session.can_hq = false;
    session.can_hifi = false;
    prepare_stream_with_endpoints(&network, &session, "42", true, &endpoints)
        .await
        .expect("free quality plan");
    let media_calls: Vec<_> = state
        .captured()
        .into_iter()
        .filter(|request| request.path == "/v1/get_url")
        .collect();
    let formats: Vec<String> = media_calls[1].json_body()["media"][0]["formats"]
        .as_array()
        .expect("formats")
        .iter()
        .map(|entry| entry["format"].as_str().unwrap_or_default().to_string())
        .collect();
    assert_eq!(formats, vec!["MP3_128", "MP3_64", "MP3_MISC"]);
}

#[tokio::test]
async fn prepare_stream_follows_fallback_replacement_after_media_rejection() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    state.set_song(
        "100",
        fixture_song("100", "tok-100", -1.5, json!({"SNG_ID": 200})),
    );
    state.set_song("200", fixture_song("200", "tok-200", -2.5, json!([])));
    state.push_media(200, fixture_json("media_error.json"));
    state.push_media(
        200,
        with_media_url(
            fixture_json("media_ok.json"),
            "https://cdn.example.test/200.mp3",
        ),
    );

    let plan = prepare_stream_with_endpoints(&network, &session, "100", true, &endpoints)
        .await
        .expect("fallback plan");
    assert_eq!(plan.media_track_id, "200");
    assert_eq!(plan.cdn_url, "https://cdn.example.test/200.mp3");
    assert_eq!(plan.format, "FLAC");
    assert!(plan.encrypted);
    assert!(!plan.preview);
    assert!((plan.gain_db - (-2.5)).abs() < 1e-6);

    let song_ids: Vec<String> = state
        .captured()
        .into_iter()
        .filter(|request| request.query_param("method").as_deref() == Some("song.getData"))
        .map(|request| {
            request.json_body()["sng_id"]
                .as_str()
                .expect("sng_id string")
                .to_string()
        })
        .collect();
    assert_eq!(song_ids, vec!["100", "200"]);
}

#[tokio::test]
async fn prepare_stream_follows_fallback_when_token_is_missing() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    state.set_song(
        "300",
        fixture_song("300", "", 0.0, json!({"SNG_ID": "301"})),
    );
    state.set_song("301", fixture_song("301", "tok-301", 0.0, json!([])));
    state.push_media(
        200,
        with_media_url(
            fixture_json("media_ok.json"),
            "https://cdn.example.test/301.flac",
        ),
    );
    let plan = prepare_stream_with_endpoints(&network, &session, "300", true, &endpoints)
        .await
        .expect("fallback via missing token");
    assert_eq!(plan.media_track_id, "301");
    let media_calls = state
        .captured()
        .into_iter()
        .filter(|request| request.path == "/v1/get_url")
        .count();
    assert_eq!(media_calls, 1);
}

#[tokio::test]
async fn prepare_stream_limits_replacement_hops() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    for id in 1..=5 {
        state.set_song(
            &id.to_string(),
            fixture_song(
                &id.to_string(),
                &format!("tok-{id}"),
                0.0,
                json!({"SNG_ID": id + 1}),
            ),
        );
    }
    for _ in 0..4 {
        state.push_media(200, fixture_json("media_error.json"));
    }
    state.set_preview(
        "1",
        200,
        json!({"id": 1, "preview": "https://cdn.example.test/preview-1.mp3"}),
    );

    let plan = prepare_stream_with_endpoints(&network, &session, "1", true, &endpoints)
        .await
        .expect("preview after hop limit");
    assert!(plan.preview);
    assert!(!plan.encrypted);
    assert_eq!(plan.media_track_id, "1");
    assert_eq!(plan.format, "MP3_128");
    assert_eq!(plan.cdn_url, "https://cdn.example.test/preview-1.mp3");

    let song_ids: Vec<String> = state
        .captured()
        .into_iter()
        .filter(|request| request.query_param("method").as_deref() == Some("song.getData"))
        .map(|request| {
            request.json_body()["sng_id"]
                .as_str()
                .expect("sng_id")
                .to_string()
        })
        .collect();
    assert_eq!(song_ids, vec!["1", "2", "3", "4"]);
}

#[tokio::test]
async fn prepare_stream_stops_on_fallback_cycle() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    state.set_song("1", fixture_song("1", "tok-1", 0.0, json!({"SNG_ID": 2})));
    state.set_song("2", fixture_song("2", "tok-2", 0.0, json!({"SNG_ID": 1})));
    state.push_media(200, fixture_json("media_error.json"));
    state.push_media(200, fixture_json("media_error.json"));
    state.set_preview(
        "2",
        200,
        json!({"id": 2, "preview": "https://cdn.example.test/preview-2.mp3"}),
    );

    let plan = prepare_stream_with_endpoints(&network, &session, "1", true, &endpoints)
        .await
        .expect("cycle stops at preview");
    assert!(plan.preview);
    assert_eq!(plan.media_track_id, "2");
    let song_calls = state
        .captured()
        .into_iter()
        .filter(|request| request.query_param("method").as_deref() == Some("song.getData"))
        .count();
    assert_eq!(song_calls, 2);
}

#[tokio::test]
async fn prepare_stream_falls_back_to_plain_preview_url() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    state.set_song("9", fixture_song("9", "tok-9", -3.25, json!([])));
    state.push_media(200, fixture_json("media_error.json"));
    state.set_preview("9", 200, fixture_json("preview.json"));

    let plan = prepare_stream_with_endpoints(&network, &session, "9", true, &endpoints)
        .await
        .expect("preview plan");
    assert!(plan.preview);
    assert!(!plan.encrypted);
    assert_eq!(plan.media_track_id, "9");
    assert_eq!(plan.format, "MP3_128");
    assert_eq!(
        plan.cdn_url,
        "https://cdn.example.invalid/preview/3135556.mp3"
    );
    assert!((plan.gain_db - (-3.25)).abs() < 1e-6);

    let captured = state.captured();
    let preview_request = captured
        .iter()
        .find(|request| request.path == "/track/9")
        .expect("REST preview request");
    assert_eq!(preview_request.method, "GET");
}

#[tokio::test]
async fn prepare_stream_returns_unavailable_when_no_media_or_preview() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    state.set_song("10", fixture_song("10", "tok-10", 0.0, json!([])));
    state.push_media(200, fixture_json("media_error.json"));

    let err = prepare_stream_with_endpoints(&network, &session, "10", true, &endpoints)
        .await
        .expect_err("no media and no preview");
    assert_eq!(
        err,
        "Deezer: ошибка получения потока: Track not entitled (code 2002)"
    );
}

#[tokio::test]
async fn prepare_stream_preserves_song_data_root_error() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    let err = prepare_stream_with_endpoints(&network, &session, "999", true, &endpoints)
        .await
        .expect_err("missing song data must fail");
    assert!(err.contains("DATA_ERROR"), "unexpected error: {err}");
    assert!(err.contains("song.getData"), "unexpected error: {err}");
    assert!(state
        .captured()
        .iter()
        .any(|request| request.path == "/track/999"));
}

#[tokio::test]
async fn prepare_stream_preserves_preview_rest_error() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    state.set_song("77", fixture_song("77", "", 0.0, json!([])));
    let err = prepare_stream_with_endpoints(&network, &session, "77", true, &endpoints)
        .await
        .expect_err("preview REST failure must be reported");
    assert!(err.contains("/track/77"), "unexpected error: {err}");
    assert!(err.contains("404"), "unexpected error: {err}");
}

#[tokio::test]
async fn prepare_stream_retries_transient_media_failures() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    state.set_song("55", fixture_song("55", "tok-55", 0.0, json!([])));
    state.push_media(503, json!({"message": "upstream down"}));
    state.push_media(429, json!({"message": "slow down"}));
    state.push_media(
        200,
        with_media_url(
            fixture_json("media_ok.json"),
            "https://cdn.example.test/55.flac",
        ),
    );

    let plan = prepare_stream_with_endpoints(&network, &session, "55", true, &endpoints)
        .await
        .expect("retry succeeds on third attempt");
    assert_eq!(plan.cdn_url, "https://cdn.example.test/55.flac");
    let media_calls = state
        .captured()
        .into_iter()
        .filter(|request| request.path == "/v1/get_url")
        .count();
    assert_eq!(media_calls, 3);
}

#[tokio::test]
async fn prepare_stream_fails_after_exhausting_transient_retries() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    state.set_song("56", fixture_song("56", "tok-56", 0.0, json!([])));
    for _ in 0..3 {
        state.push_media(503, json!({"message": "upstream down"}));
    }
    let err = prepare_stream_with_endpoints(&network, &session, "56", true, &endpoints)
        .await
        .expect_err("transient exhaustion must fail");
    assert!(err.contains("HTTP 503"), "unexpected error: {err}");
    let media_calls = state
        .captured()
        .into_iter()
        .filter(|request| request.path == "/v1/get_url")
        .count();
    assert_eq!(media_calls, 3);
}

#[tokio::test]
async fn prepare_stream_validates_inputs() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    let err = prepare_stream_with_endpoints(&network, &session, "not-an-id", true, &endpoints)
        .await
        .expect_err("bad id");
    assert!(err.contains("id трека"), "unexpected error: {err}");

    let mut unauthenticated = session.clone();
    unauthenticated.api_token.clear();
    let err = prepare_stream_with_endpoints(&network, &unauthenticated, "123", true, &endpoints)
        .await
        .expect_err("unauthenticated");
    assert!(err.contains("не авторизована"), "unexpected error: {err}");
    assert!(state.captured().is_empty());
}

#[tokio::test]
async fn prepare_stream_accepts_uri_form_track_id() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    state.set_song("123", fixture_song("123", "tok-123", 0.0, json!([])));
    state.push_media(
        200,
        with_media_url(
            fixture_json("media_ok.json"),
            "https://cdn.example.test/123.flac",
        ),
    );
    let plan =
        prepare_stream_with_endpoints(&network, &session, "deezer:track:123", true, &endpoints)
            .await
            .expect("uri form accepted");
    assert_eq!(plan.media_track_id, "123");
}

#[tokio::test]
async fn flow_tracks_maps_filters_dedupes_and_caps() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    state.push_flow(200, fixture_json("flow.json"));
    state.push_flow(200, fixture_json("flow.json"));
    state.push_flow(200, fixture_json("flow_bare_array.json"));

    let tracks = flow_tracks_with_endpoints(&network, &session, 10, &endpoints)
        .await
        .expect("flow tracks");
    assert_eq!(tracks.len(), 2);

    let first = &tracks[0];
    assert_eq!(
        first.source_hints.get("deezer").map(String::as_str),
        Some("3135556")
    );
    assert_eq!(first.title, "Synthetic Track");
    assert_eq!(first.artists, vec!["Synthetic Artist".to_string()]);
    assert_eq!(first.album.as_deref(), Some("Synthetic Album"));
    assert_eq!(first.duration_ms, 245_000);
    assert_eq!(
        first.cover_url.as_deref(),
        Some("https://e-cdns-images.dzcdn.net/images/cover/0123456789abcdef0123456789abcdef/500x500-000000-80-0-0.jpg")
    );
    assert_eq!(first.isrc.as_deref(), Some("USXXX0000001"));
    assert!(first.is_explicit);
    assert_eq!(first.cache_status, CacheStatus::Metadata);

    let second = &tracks[1];
    assert_eq!(
        second.source_hints.get("deezer").map(String::as_str),
        Some("4200001")
    );
    assert_eq!(second.title, "Second Track");
    assert_eq!(second.artists, vec!["Other Artist".to_string()]);
    assert_eq!(second.album.as_deref(), Some("Other Album"));
    assert_eq!(second.duration_ms, 180_000);
    assert_eq!(second.cover_url, None);
    assert_eq!(second.isrc, None);
    assert!(!second.is_explicit);

    let request = state.last_request();
    assert_eq!(request.method, "POST");
    assert_eq!(request.path, "/ajax/gw-light.php");
    assert_eq!(
        request.query_param("method").as_deref(),
        Some("radio.getUserRadio")
    );
    assert_eq!(
        request.query_param("api_token").as_deref(),
        Some(session.api_token.as_str())
    );
    assert_eq!(
        request.header("cookie"),
        Some("arl=synthetic-arl-value; sid=synthetic-sid-value")
    );
    assert_eq!(request.json_body(), json!({"user_id": "1000001"}));

    let capped = flow_tracks_with_endpoints(&network, &session, 1, &endpoints)
        .await
        .expect("capped flow tracks");
    assert_eq!(capped.len(), 1);
    assert_eq!(capped[0].title, "Synthetic Track");

    let captured_before = state.captured().len();
    let empty = flow_tracks_with_endpoints(&network, &session, 0, &endpoints)
        .await
        .expect("zero limit");
    assert!(empty.is_empty());
    assert_eq!(state.captured().len(), captured_before);

    let bare = flow_tracks_with_endpoints(&network, &session, 5, &endpoints)
        .await
        .expect("bare array results");
    assert_eq!(bare.len(), 1);
    assert_eq!(bare[0].title, "Bare Array Track");
    assert_eq!(
        bare[0].source_hints.get("deezer").map(String::as_str),
        Some("777")
    );
}

#[tokio::test]
async fn flow_tracks_handles_errors_and_empty_results() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    state.push_flow(
        200,
        json!({"error": {"GATEWAY_ERROR": "flow boom"}, "results": []}),
    );
    let err = flow_tracks_with_endpoints(&network, &session, 5, &endpoints)
        .await
        .expect_err("gateway error");
    assert!(err.contains("flow boom"), "unexpected error: {err}");

    state.push_flow(200, json!({"error": [], "results": {"data": []}}));
    let tracks = flow_tracks_with_endpoints(&network, &session, 5, &endpoints)
        .await
        .expect("empty flow");
    assert!(tracks.is_empty());

    let mut unauthenticated = session.clone();
    unauthenticated.api_token.clear();
    let err = flow_tracks_with_endpoints(&network, &unauthenticated, 5, &endpoints)
        .await
        .expect_err("unauthenticated flow");
    assert!(err.contains("не авторизована"), "unexpected error: {err}");
}

#[tokio::test]
async fn flow_fixture_file_is_loaded() {
    let raw = fixture("flow.json");
    assert!(raw.contains("Synthetic Track"));
}

fn renewed_login_fixture() -> Value {
    let mut body = fixture_json("get_user_data.json");
    body["results"]["checkForm"] = json!("renewed-api-token");
    body["results"]["USER"]["OPTIONS"]["license_token"] = json!("renewed-license-token");
    body
}

fn media_formats_of(request: &common::CapturedRequest) -> Vec<String> {
    request.json_body()["media"][0]["formats"]
        .as_array()
        .expect("formats array")
        .iter()
        .map(|entry| entry["format"].as_str().unwrap_or_default().to_string())
        .collect()
}

#[tokio::test]
async fn prepare_stream_respects_bitrate_cap() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    state.set_song("700", fixture_song("700", "tok-700", 0.0, json!([])));
    for _ in 0..5 {
        state.push_media(
            200,
            with_media_url(
                fixture_json("media_ok.json"),
                "https://cdn.example.test/700.flac",
            ),
        );
    }
    for cap in [Some(1411), Some(320), Some(128), Some(64)] {
        prepare_stream_with_endpoints_cap(&network, &session, "700", true, cap, &endpoints)
            .await
            .expect("capped plan");
    }
    let mut free = session.clone();
    free.can_hq = false;
    free.can_hifi = false;
    prepare_stream_with_endpoints_cap(&network, &free, "700", true, Some(128), &endpoints)
        .await
        .expect("free capped plan");

    let media_calls: Vec<Vec<String>> = state
        .captured()
        .into_iter()
        .filter(|request| request.path == "/v1/get_url")
        .map(|request| media_formats_of(&request))
        .collect();
    assert_eq!(media_calls[0], vec!["FLAC", "MP3_320", "MP3_128", "MP3_64"]);
    assert_eq!(media_calls[1], vec!["MP3_320", "MP3_128", "MP3_64"]);
    assert_eq!(media_calls[2], vec!["MP3_128", "MP3_64"]);
    assert_eq!(media_calls[3], vec!["MP3_64"]);
    assert_eq!(media_calls[4], vec!["MP3_128", "MP3_64"]);

    let captured_before = state.captured().len();
    let err =
        prepare_stream_with_endpoints_cap(&network, &session, "700", true, Some(0), &endpoints)
            .await
            .expect_err("cap below lowest tier");
    assert!(err.contains("лимита битрейта"), "unexpected error: {err}");
    assert_eq!(state.captured().len(), captured_before);
}

#[tokio::test]
async fn prepare_stream_relogins_once_on_media_auth_rejection() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    state.set_login(200, renewed_login_fixture(), Some("renewed-sid"));
    state.set_song("90", fixture_song("90", "tok-90", 0.0, json!([])));
    state.push_media(401, json!({"message": "unauthorized"}));
    state.push_media(
        200,
        with_media_url(
            fixture_json("media_ok.json"),
            "https://cdn.example.test/90.flac",
        ),
    );

    let plan = prepare_stream_with_endpoints(&network, &session, "90", true, &endpoints)
        .await
        .expect("re-login retry succeeds");
    assert_eq!(plan.cdn_url, "https://cdn.example.test/90.flac");

    let captured = state.captured();
    let login_calls: Vec<_> = captured
        .iter()
        .filter(|request| request.query_param("method").as_deref() == Some("deezer.getUserData"))
        .collect();
    assert_eq!(login_calls.len(), 1);
    assert_eq!(
        login_calls[0].header("cookie"),
        Some("arl=synthetic-arl-value")
    );
    let media_calls: Vec<_> = captured
        .iter()
        .filter(|request| request.path == "/v1/get_url")
        .collect();
    assert_eq!(media_calls.len(), 2);
    assert_eq!(
        media_calls[0].json_body()["license_token"],
        json!(session.license_token)
    );
    assert_eq!(
        media_calls[1].json_body()["license_token"],
        json!("renewed-license-token")
    );
    assert_eq!(
        media_calls[1].json_body()["track_tokens"],
        json!(["tok-90"])
    );
}

#[tokio::test]
async fn prepare_stream_relogins_on_media_auth_error_payload() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    state.set_login(200, renewed_login_fixture(), Some("renewed-sid"));
    state.set_song("92", fixture_song("92", "tok-92", 0.0, json!([])));
    state.push_media(
        200,
        json!({
            "data": [{
                "media": [],
                "errors": [{"code": 400, "message": "Invalid license token"}]
            }]
        }),
    );
    state.push_media(
        200,
        with_media_url(
            fixture_json("media_ok.json"),
            "https://cdn.example.test/92.flac",
        ),
    );

    let plan = prepare_stream_with_endpoints(&network, &session, "92", true, &endpoints)
        .await
        .expect("re-login on auth payload");
    assert_eq!(plan.cdn_url, "https://cdn.example.test/92.flac");
    let captured = state.captured();
    assert_eq!(
        captured
            .iter()
            .filter(|request| request.query_param("method").as_deref()
                == Some("deezer.getUserData"))
            .count(),
        1
    );
    let media_calls: Vec<_> = captured
        .iter()
        .filter(|request| request.path == "/v1/get_url")
        .collect();
    assert_eq!(media_calls.len(), 2);
    assert_eq!(
        media_calls[1].json_body()["license_token"],
        json!("renewed-license-token")
    );
}

#[tokio::test]
async fn prepare_stream_returns_original_error_when_relogin_fails() {
    let state = MockState::new();
    let base = spawn_mock(state.clone()).await;
    let network = test_network();
    let endpoints = endpoints_for(&base);
    let session = test_session();

    state.set_login(
        200,
        json!({"error": [], "results": {"checkForm": "", "USER": {"USER_ID": 0}, "OFFERS": []}}),
        None,
    );
    state.set_song("91", fixture_song("91", "tok-91", 0.0, json!([])));
    state.push_media(401, json!({"message": "unauthorized"}));

    let err = prepare_stream_with_endpoints(&network, &session, "91", true, &endpoints)
        .await
        .expect_err("re-login failure keeps media error");
    assert_eq!(err, "Deezer: ошибка получения потока: HTTP 401");
    let captured = state.captured();
    assert_eq!(
        captured
            .iter()
            .filter(|request| request.path == "/v1/get_url")
            .count(),
        1
    );
    assert_eq!(
        captured
            .iter()
            .filter(|request| request.query_param("method").as_deref()
                == Some("deezer.getUserData"))
            .count(),
        1
    );
}
