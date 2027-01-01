mod common;

use common::{
    fixture_json, make_stripe_ciphertext, spawn_cdn, spawn_mock, synthetic_plaintext, test_network,
    test_session, CdnState, MockState,
};
use core_models::{AudioCodec, CacheStatus, CanonicalTrack, QualityProfile, SearchFilter};
use deezer_full::{DeezerEndpoints, DeezerFullSource, DeezerSession, DeezerStreamPlan};
use plugin_traits::{MusicSource, SourceError};
use serde_json::{json, Value};

fn endpoints_for(base: &str) -> DeezerEndpoints {
    DeezerEndpoints {
        gw_url: format!("{base}/ajax/gw-light.php"),
        media_url: format!("{base}/v1/get_url"),
        rest_url: base.to_string(),
        user_agent: "OmniMusic-DeezerTest/1.0".to_string(),
    }
}

fn with_media_url(mut media: Value, url: &str, format: &str) -> Value {
    media["data"][0]["media"][0]["sources"][0]["url"] = json!(url);
    media["data"][0]["media"][0]["format"] = json!(format);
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

struct Harness {
    mock: MockState,
    cdn: CdnState,
    endpoints: DeezerEndpoints,
    session: DeezerSession,
    plaintext: Vec<u8>,
    cdn_url: String,
}

async fn harness(decrypt_track_id: &str) -> Harness {
    let plaintext = synthetic_plaintext();
    let ciphertext = make_stripe_ciphertext(decrypt_track_id, &plaintext);
    let cdn = CdnState::new(ciphertext);
    let cdn_url = spawn_cdn(cdn.clone()).await;
    let mock = MockState::new();
    let base = spawn_mock(mock.clone()).await;
    let endpoints = endpoints_for(&base);
    let session = test_session();
    Harness {
        mock,
        cdn,
        endpoints,
        session,
        plaintext,
        cdn_url,
    }
}

fn track_with_hint(key: &str, value: &str) -> CanonicalTrack {
    let mut track = CanonicalTrack::new("Synthetic Track", vec!["Synthetic Artist".into()]);
    track
        .source_hints
        .insert(key.to_string(), value.to_string());
    track
}

#[tokio::test]
async fn prepare_stream_and_media_url_serve_decrypted_flac() {
    let h = harness("3135556").await;
    h.mock.set_song("3135556", fixture_json("song_data.json"));
    h.mock.push_media(
        200,
        with_media_url(fixture_json("media_ok.json"), &h.cdn_url, "FLAC"),
    );
    let source =
        DeezerFullSource::with_endpoints(test_network(), h.session.clone(), h.endpoints.clone());

    let plan = source
        .prepare_stream("3135556", true)
        .await
        .expect("prepare stream");
    assert_eq!(plan.media_track_id, "3135556");
    assert_eq!(plan.format, "FLAC");
    assert!(plan.encrypted);
    assert!(!plan.preview);

    let url = source.media_url_for(&plan).expect("media url");
    assert!(url.starts_with("http://127.0.0.1:"), "url: {url}");
    assert!(url.contains("/d/"), "url: {url}");
    assert!(url.ends_with("/3135556.flac"), "url: {url}");

    let response = reqwest::Client::new()
        .get(&url)
        .send()
        .await
        .expect("fetch proxy url");
    assert_eq!(response.status(), reqwest::StatusCode::OK);
    let body = response.bytes().await.expect("body");
    assert_eq!(body.as_ref(), h.plaintext.as_slice());
}

#[tokio::test]
async fn resolve_stream_flac_maps_metadata_and_serves_plaintext() {
    let h = harness("3135556").await;
    h.mock.set_song("3135556", fixture_json("song_data.json"));
    h.mock.push_media(
        200,
        with_media_url(fixture_json("media_ok.json"), &h.cdn_url, "FLAC"),
    );
    let source =
        DeezerFullSource::with_endpoints(test_network(), h.session.clone(), h.endpoints.clone());
    let track = track_with_hint("deezer", "3135556");
    let before = core_models::now_ms();
    let stream = source
        .resolve_stream(&track, &QualityProfile::default())
        .await
        .expect("resolve stream");
    let after = core_models::now_ms();

    assert_eq!(source.source_id(), "deezer");
    assert_eq!(stream.source_id, "deezer");
    assert_eq!(stream.codec, AudioCodec::Flac);
    assert_eq!(stream.container, "flac");
    assert_eq!(stream.bitrate_kbps, 1411);
    assert_eq!(stream.sample_rate_hz, 44100);
    assert_eq!(stream.bit_depth, Some(16));
    assert!(stream.is_lossless);
    assert!(stream.sponsorblock_skip_ranges.is_empty());
    assert!(stream.headers.is_empty());
    assert!(stream
        .replay_gain_db
        .is_some_and(|gain| (gain - (-7.14)).abs() < 1e-3));
    let expires = stream.expires_at_ms.expect("expires");
    assert!(expires >= before + 30 * 60 * 1000);
    assert!(expires <= after + 30 * 60 * 1000);
    assert!(stream.url_or_path.starts_with("http://127.0.0.1:"));
    assert!(stream.url_or_path.ends_with("/3135556.flac"));

    let response = reqwest::Client::new()
        .get(&stream.url_or_path)
        .send()
        .await
        .expect("fetch stream URL");
    assert_eq!(response.status(), reqwest::StatusCode::OK);
    let body = response.bytes().await.expect("body");
    assert_eq!(body.as_ref(), h.plaintext.as_slice());
    assert_eq!(h.cdn.ranges(), vec![None]);
}

#[tokio::test]
async fn resolve_stream_accepts_deezer_full_uri_hint_and_maps_mp3() {
    let h = harness("3135556").await;
    h.mock.set_song("3135556", fixture_json("song_data.json"));
    h.mock.push_media(
        200,
        with_media_url(fixture_json("media_ok.json"), &h.cdn_url, "MP3_320"),
    );
    let source =
        DeezerFullSource::with_endpoints(test_network(), h.session.clone(), h.endpoints.clone());
    let track = track_with_hint("deezer_full", "deezer:track:3135556");
    let stream = source
        .resolve_stream(&track, &QualityProfile::default())
        .await
        .expect("resolve mp3 stream");

    assert_eq!(stream.codec, AudioCodec::Mp3);
    assert_eq!(stream.container, "mp3");
    assert_eq!(stream.bitrate_kbps, 320);
    assert_eq!(stream.sample_rate_hz, 44100);
    assert_eq!(stream.bit_depth, None);
    assert!(!stream.is_lossless);
    assert!(stream.url_or_path.ends_with("/3135556.mp3"));
    let response = reqwest::Client::new()
        .get(&stream.url_or_path)
        .send()
        .await
        .expect("fetch mp3 proxy url");
    let body = response.bytes().await.expect("body");
    assert_eq!(body.as_ref(), h.plaintext.as_slice());
}

#[tokio::test]
async fn resolve_stream_rejects_preview_with_cascade_message() {
    let h = harness("3135556").await;
    h.mock.set_song(
        "3135556",
        fixture_song("3135556", "tok-3135556", 0.0, json!([])),
    );
    h.mock.push_media(200, fixture_json("media_error.json"));
    h.mock
        .set_preview("3135556", 200, fixture_json("preview.json"));
    let source =
        DeezerFullSource::with_endpoints(test_network(), h.session.clone(), h.endpoints.clone());

    let track = track_with_hint("deezer", "3135556");
    let err = source
        .resolve_stream(&track, &QualityProfile::default())
        .await
        .expect_err("preview must not resolve");
    match err {
        SourceError::Unsupported(message) => assert_eq!(
            message,
            "Deezer: доступен только 30-сек превью (нужна подписка или другой трек)"
        ),
        other => panic!("unexpected error variant: {other:?}"),
    }
}

#[tokio::test]
async fn resolve_stream_uses_replacement_id_for_decryption_key() {
    let h = harness("200").await;
    h.mock.set_song(
        "100",
        fixture_song("100", "tok-100", -1.0, json!({"SNG_ID": 200})),
    );
    h.mock
        .set_song("200", fixture_song("200", "tok-200", -2.0, json!([])));
    h.mock.push_media(200, fixture_json("media_error.json"));
    h.mock.push_media(
        200,
        with_media_url(fixture_json("media_ok.json"), &h.cdn_url, "FLAC"),
    );
    let source =
        DeezerFullSource::with_endpoints(test_network(), h.session.clone(), h.endpoints.clone());

    let track = track_with_hint("deezer", "100");
    let stream = source
        .resolve_stream(&track, &QualityProfile::default())
        .await
        .expect("resolve fallback stream");
    assert!(
        stream.url_or_path.ends_with("/200.flac"),
        "url: {}",
        stream.url_or_path
    );
    let response = reqwest::Client::new()
        .get(&stream.url_or_path)
        .send()
        .await
        .expect("fetch fallback proxy url");
    assert_eq!(response.status(), reqwest::StatusCode::OK);
    let body = response.bytes().await.expect("body");
    assert_eq!(body.as_ref(), h.plaintext.as_slice());
    assert!(stream
        .replay_gain_db
        .is_some_and(|gain| (gain - (-2.0)).abs() < 1e-3));
}

#[tokio::test]
async fn search_and_invalid_hints_are_unsupported() {
    let source = DeezerFullSource::new(test_network(), test_session());

    let err = source
        .search("anything", &SearchFilter::default())
        .await
        .expect_err("search is unsupported");
    match err {
        SourceError::Unsupported(message) => {
            assert_eq!(message, "deezer full source resolves existing deezer hints")
        }
        other => panic!("unexpected error variant: {other:?}"),
    }

    let no_hint = CanonicalTrack::new("No Hint", vec!["Artist".into()]);
    let err = source
        .resolve_stream(&no_hint, &QualityProfile::default())
        .await
        .expect_err("missing hint");
    assert!(
        matches!(err, SourceError::Unsupported(message) if message.contains("source_hints.deezer"))
    );

    let bad_hint = track_with_hint("deezer", "not-a-number");
    let err = source
        .resolve_stream(&bad_hint, &QualityProfile::default())
        .await
        .expect_err("invalid hint");
    assert!(
        matches!(err, SourceError::Unsupported(message) if message.contains("некорректный deezer id"))
    );

    let track = CanonicalTrack::new("Track", vec!["Artist".into()]);
    assert_eq!(track.cache_status, CacheStatus::None);
}

#[tokio::test]
async fn media_url_for_unencrypted_plan_returns_cdn_url() {
    let source = DeezerFullSource::new(test_network(), test_session());
    let plan = DeezerStreamPlan {
        cdn_url: "https://cdns-preview.example.invalid/p.mp3".to_string(),
        media_track_id: "1".to_string(),
        format: "MP3_128".to_string(),
        encrypted: false,
        preview: true,
        gain_db: 0.0,
    };
    let url = source.media_url_for(&plan).expect("plain media url");
    assert_eq!(url, plan.cdn_url);
}

fn media_formats(request: &common::CapturedRequest) -> Vec<String> {
    request.json_body()["media"][0]["formats"]
        .as_array()
        .expect("formats array")
        .iter()
        .map(|entry| entry["format"].as_str().unwrap_or_default().to_string())
        .collect()
}

#[tokio::test]
async fn prepare_stream_with_cap_limits_requested_formats() {
    let h = harness("3135556").await;
    h.mock.set_song("3135556", fixture_json("song_data.json"));
    h.mock.push_media(
        200,
        with_media_url(fixture_json("media_ok.json"), &h.cdn_url, "MP3_128"),
    );
    h.mock.push_media(
        200,
        with_media_url(fixture_json("media_ok.json"), &h.cdn_url, "MP3_320"),
    );
    let source =
        DeezerFullSource::with_endpoints(test_network(), h.session.clone(), h.endpoints.clone());

    let plan = source
        .prepare_stream_with_cap("3135556", true, Some(128))
        .await
        .expect("capped prepare");
    assert_eq!(plan.format, "MP3_128");
    let plan_320 = source
        .prepare_stream_with_cap("3135556", true, Some(320))
        .await
        .expect("capped 320 prepare");
    assert_eq!(plan_320.format, "MP3_320");

    let media_calls: Vec<Vec<String>> = h
        .mock
        .captured()
        .into_iter()
        .filter(|request| request.path == "/v1/get_url")
        .map(|request| media_formats(&request))
        .collect();
    assert_eq!(media_calls[0], vec!["MP3_128", "MP3_64"]);
    assert_eq!(media_calls[1], vec!["MP3_320", "MP3_128", "MP3_64"]);
}

#[tokio::test]
async fn resolve_stream_passes_quality_bitrate_cap() {
    let h = harness("3135556").await;
    h.mock.set_song("3135556", fixture_json("song_data.json"));
    h.mock.push_media(
        200,
        with_media_url(fixture_json("media_ok.json"), &h.cdn_url, "MP3_320"),
    );
    let source =
        DeezerFullSource::with_endpoints(test_network(), h.session.clone(), h.endpoints.clone());
    let track = track_with_hint("deezer", "3135556");
    let quality = QualityProfile {
        prefer_lossless: true,
        max_bitrate_kbps: Some(320),
        allow_video_fallback: false,
    };
    let stream = source
        .resolve_stream(&track, &quality)
        .await
        .expect("resolve capped stream");
    assert_eq!(stream.codec, AudioCodec::Mp3);
    assert_eq!(stream.bitrate_kbps, 320);
    assert!(!stream.is_lossless);
    assert!(stream.url_or_path.ends_with("/3135556.mp3"));
    let media_call = h
        .mock
        .captured()
        .into_iter()
        .find(|request| request.path == "/v1/get_url")
        .expect("media call");
    assert_eq!(
        media_formats(&media_call),
        vec!["MP3_320", "MP3_128", "MP3_64"]
    );

    let response = reqwest::Client::new()
        .get(&stream.url_or_path)
        .send()
        .await
        .expect("fetch capped stream");
    assert_eq!(response.status(), reqwest::StatusCode::OK);
    let body = response.bytes().await.expect("body");
    assert_eq!(body.as_ref(), h.plaintext.as_slice());
}

#[tokio::test]
async fn bitrate_cap_below_lowest_tier_is_rejected_without_network() {
    let source = DeezerFullSource::new(test_network(), test_session());
    let err = source
        .prepare_stream_with_cap("3135556", true, Some(0))
        .await
        .expect_err("cap zero");
    assert!(err.contains("лимита битрейта"), "unexpected error: {err}");

    let track = track_with_hint("deezer", "3135556");
    let quality = QualityProfile {
        prefer_lossless: true,
        max_bitrate_kbps: Some(0),
        allow_video_fallback: false,
    };
    let err = source
        .resolve_stream(&track, &quality)
        .await
        .expect_err("cap zero unsupported");
    match err {
        SourceError::Unsupported(message) => {
            assert!(
                message.contains("лимита битрейта"),
                "unexpected message: {message}"
            )
        }
        other => panic!("unexpected error variant: {other:?}"),
    }
}
