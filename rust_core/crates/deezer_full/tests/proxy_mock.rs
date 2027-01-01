mod common;

use common::{make_stripe_ciphertext, spawn_cdn, synthetic_plaintext, test_network, CdnState};
use deezer_full::{register_decrypt_route, DeezerStreamPlan};
use reqwest::header::{ACCEPT_RANGES, CONTENT_LENGTH, CONTENT_RANGE, CONTENT_TYPE, RANGE};
use reqwest::StatusCode;

fn encrypted_plan(cdn_url: &str, track_id: &str, format: &str) -> DeezerStreamPlan {
    DeezerStreamPlan {
        cdn_url: cdn_url.to_string(),
        media_track_id: track_id.to_string(),
        format: format.to_string(),
        encrypted: true,
        preview: false,
        gain_db: 0.0,
    }
}

#[tokio::test]
async fn proxy_full_get_returns_decrypted_plaintext_and_headers() {
    let plaintext = synthetic_plaintext();
    let ciphertext = make_stripe_ciphertext("3135556", &plaintext);
    assert_ne!(ciphertext, plaintext);
    let cdn_state = CdnState::new(ciphertext);
    let cdn_url = spawn_cdn(cdn_state.clone()).await;
    let plan = encrypted_plan(&cdn_url, "3135556", "FLAC");
    let url = register_decrypt_route(test_network(), &plan).expect("register route");

    let parsed = url::Url::parse(&url).expect("valid proxy URL");
    assert_eq!(parsed.scheme(), "http");
    assert_eq!(parsed.host_str(), Some("127.0.0.1"));
    assert!(parsed.port().is_some());
    let segments: Vec<&str> = parsed.path_segments().expect("segments").collect();
    assert_eq!(segments.len(), 3);
    assert_eq!(segments[0], "d");
    assert!(
        uuid::Uuid::parse_str(segments[1]).is_ok(),
        "random uuid token"
    );
    assert_eq!(segments[2], "3135556.flac");

    let client = reqwest::Client::new();
    let response = client.get(&url).send().await.expect("proxy GET");
    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(
        response
            .headers()
            .get(ACCEPT_RANGES)
            .and_then(|v| v.to_str().ok()),
        Some("bytes")
    );
    assert_eq!(
        response
            .headers()
            .get(CONTENT_TYPE)
            .and_then(|v| v.to_str().ok()),
        Some("audio/flac")
    );
    let body = response.bytes().await.expect("body");
    assert_eq!(body.as_ref(), plaintext.as_slice());
    assert_eq!(cdn_state.ranges(), vec![None]);
}

#[tokio::test]
async fn proxy_range_inside_encrypted_chunk_is_aligned_upstream() {
    let plaintext = synthetic_plaintext();
    let token = plaintext.len();
    let ciphertext = make_stripe_ciphertext("3135556", &plaintext);
    let cdn_state = CdnState::new(ciphertext);
    let cdn_url = spawn_cdn(cdn_state.clone()).await;
    let plan = encrypted_plan(&cdn_url, "3135556", "FLAC");
    let url = register_decrypt_route(test_network(), &plan).expect("route");

    let client = reqwest::Client::new();
    let response = client
        .get(&url)
        .header(RANGE, "bytes=100-299")
        .send()
        .await
        .expect("range GET");
    assert_eq!(response.status(), StatusCode::PARTIAL_CONTENT);
    assert_eq!(
        response
            .headers()
            .get(CONTENT_RANGE)
            .and_then(|v| v.to_str().ok()),
        Some(format!("bytes 100-299/{token}").as_str())
    );
    assert_eq!(
        response
            .headers()
            .get(CONTENT_LENGTH)
            .and_then(|v| v.to_str().ok()),
        Some("200")
    );
    assert_eq!(
        response
            .headers()
            .get(ACCEPT_RANGES)
            .and_then(|v| v.to_str().ok()),
        Some("bytes")
    );
    let body = response.bytes().await.expect("body");
    assert_eq!(body.as_ref(), &plaintext[100..=299]);
    assert_eq!(cdn_state.ranges(), vec![Some("bytes=0-2047".to_string())]);
}

#[tokio::test]
async fn proxy_range_across_chunks_returns_plaintext_window() {
    let plaintext = synthetic_plaintext();
    let total = plaintext.len();
    let ciphertext = make_stripe_ciphertext("3135556", &plaintext);
    let cdn_state = CdnState::new(ciphertext);
    let cdn_url = spawn_cdn(cdn_state.clone()).await;
    let plan = encrypted_plan(&cdn_url, "3135556", "FLAC");
    let url = register_decrypt_route(test_network(), &plan).expect("route");

    let response = reqwest::Client::new()
        .get(&url)
        .header(RANGE, "bytes=2000-4200")
        .send()
        .await
        .expect("cross chunk range");
    assert_eq!(response.status(), StatusCode::PARTIAL_CONTENT);
    assert_eq!(
        response
            .headers()
            .get(CONTENT_RANGE)
            .and_then(|v| v.to_str().ok()),
        Some(format!("bytes 2000-4200/{total}").as_str())
    );
    assert_eq!(
        response
            .headers()
            .get(CONTENT_LENGTH)
            .and_then(|v| v.to_str().ok()),
        Some("2201")
    );
    let body = response.bytes().await.expect("body");
    assert_eq!(body.as_ref(), &plaintext[2000..=4200]);
    assert_eq!(cdn_state.ranges(), vec![Some("bytes=0-6143".to_string())]);
}

#[tokio::test]
async fn proxy_range_inside_plaintext_chunk_starts_at_chunk_boundary() {
    let plaintext = synthetic_plaintext();
    let total = plaintext.len();
    let ciphertext = make_stripe_ciphertext("3135556", &plaintext);
    let cdn_state = CdnState::new(ciphertext);
    let cdn_url = spawn_cdn(cdn_state.clone()).await;
    let plan = encrypted_plan(&cdn_url, "3135556", "FLAC");
    let url = register_decrypt_route(test_network(), &plan).expect("route");

    let response = reqwest::Client::new()
        .get(&url)
        .header(RANGE, "bytes=2500-2600")
        .send()
        .await
        .expect("plaintext chunk range");
    assert_eq!(response.status(), StatusCode::PARTIAL_CONTENT);
    assert_eq!(
        response
            .headers()
            .get(CONTENT_RANGE)
            .and_then(|v| v.to_str().ok()),
        Some(format!("bytes 2500-2600/{total}").as_str())
    );
    let body = response.bytes().await.expect("body");
    assert_eq!(body.as_ref(), &plaintext[2500..=2600]);
    assert_eq!(
        cdn_state.ranges(),
        vec![Some("bytes=2048-4095".to_string())]
    );
}

#[tokio::test]
async fn proxy_range_inside_second_encrypted_chunk() {
    let plaintext = synthetic_plaintext();
    let total = plaintext.len();
    let ciphertext = make_stripe_ciphertext("3135556", &plaintext);
    let cdn_state = CdnState::new(ciphertext);
    let cdn_url = spawn_cdn(cdn_state.clone()).await;
    let plan = encrypted_plan(&cdn_url, "3135556", "FLAC");
    let url = register_decrypt_route(test_network(), &plan).expect("route");

    let response = reqwest::Client::new()
        .get(&url)
        .header(RANGE, "bytes=6200-6300")
        .send()
        .await
        .expect("third chunk range");
    assert_eq!(response.status(), StatusCode::PARTIAL_CONTENT);
    assert_eq!(
        response
            .headers()
            .get(CONTENT_RANGE)
            .and_then(|v| v.to_str().ok()),
        Some(format!("bytes 6200-6300/{total}").as_str())
    );
    let body = response.bytes().await.expect("body");
    assert_eq!(body.as_ref(), &plaintext[6200..=6300]);
    assert_eq!(
        cdn_state.ranges(),
        vec![Some("bytes=6144-8191".to_string())]
    );
}

#[tokio::test]
async fn proxy_open_ended_range_uses_upstream_total() {
    let plaintext = synthetic_plaintext();
    let total = plaintext.len();
    let ciphertext = make_stripe_ciphertext("3135556", &plaintext);
    let cdn_state = CdnState::new(ciphertext);
    let cdn_url = spawn_cdn(cdn_state.clone()).await;
    let plan = encrypted_plan(&cdn_url, "3135556", "FLAC");
    let url = register_decrypt_route(test_network(), &plan).expect("route");

    let response = reqwest::Client::new()
        .get(&url)
        .header(RANGE, "bytes=3000-")
        .send()
        .await
        .expect("open ended range");
    assert_eq!(response.status(), StatusCode::PARTIAL_CONTENT);
    assert_eq!(
        response
            .headers()
            .get(CONTENT_RANGE)
            .and_then(|v| v.to_str().ok()),
        Some(format!("bytes 3000-{}/{total}", total - 1).as_str())
    );
    assert_eq!(
        response
            .headers()
            .get(CONTENT_LENGTH)
            .and_then(|v| v.to_str().ok()),
        Some((total - 3000).to_string().as_str())
    );
    let body = response.bytes().await.expect("body");
    assert_eq!(body.as_ref(), &plaintext[3000..]);
    assert_eq!(cdn_state.ranges(), vec![Some("bytes=2048-".to_string())]);
}

#[tokio::test]
async fn proxy_head_returns_headers_without_body() {
    let plaintext = synthetic_plaintext();
    let total = plaintext.len();
    let ciphertext = make_stripe_ciphertext("3135556", &plaintext);
    let cdn_state = CdnState::new(ciphertext);
    let cdn_url = spawn_cdn(cdn_state.clone()).await;
    let plan = encrypted_plan(&cdn_url, "3135556", "FLAC");
    let url = register_decrypt_route(test_network(), &plan).expect("route");

    let response = reqwest::Client::new()
        .head(&url)
        .send()
        .await
        .expect("head");
    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(
        response
            .headers()
            .get(ACCEPT_RANGES)
            .and_then(|v| v.to_str().ok()),
        Some("bytes")
    );
    assert_eq!(
        response
            .headers()
            .get(CONTENT_TYPE)
            .and_then(|v| v.to_str().ok()),
        Some("audio/flac")
    );
    assert_eq!(
        response
            .headers()
            .get(CONTENT_LENGTH)
            .and_then(|v| v.to_str().ok()),
        Some(total.to_string().as_str())
    );
    let body = response.bytes().await.expect("head body");
    assert!(body.is_empty());
    assert_eq!(cdn_state.ranges(), vec![Some("bytes=0-0".to_string())]);
}

#[tokio::test]
async fn proxy_handles_upstream_ignoring_range_open_ended() {
    let plaintext = synthetic_plaintext();
    let total = plaintext.len();
    let ciphertext = make_stripe_ciphertext("3135556", &plaintext);
    let mut cdn_state = CdnState::new(ciphertext);
    cdn_state.ignore_range = true;
    let cdn_url = spawn_cdn(cdn_state.clone()).await;
    let plan = encrypted_plan(&cdn_url, "3135556", "FLAC");
    let url = register_decrypt_route(test_network(), &plan).expect("route");

    let response = reqwest::Client::new()
        .get(&url)
        .header(RANGE, "bytes=2100-")
        .send()
        .await
        .expect("upstream ignores range");
    assert_eq!(response.status(), StatusCode::PARTIAL_CONTENT);
    assert_eq!(
        response
            .headers()
            .get(CONTENT_RANGE)
            .and_then(|v| v.to_str().ok()),
        Some(format!("bytes 2100-{}/{total}", total - 1).as_str())
    );
    assert_eq!(
        response
            .headers()
            .get(CONTENT_LENGTH)
            .and_then(|v| v.to_str().ok()),
        Some((total - 2100).to_string().as_str())
    );
    assert_eq!(
        response
            .headers()
            .get(ACCEPT_RANGES)
            .and_then(|v| v.to_str().ok()),
        Some("bytes")
    );
    let body = response.bytes().await.expect("body");
    assert_eq!(body.as_ref(), &plaintext[2100..]);
    assert_eq!(cdn_state.ranges(), vec![Some("bytes=2048-".to_string())]);
}

#[tokio::test]
async fn proxy_handles_upstream_ignoring_range_open_ended_without_length() {
    let plaintext = synthetic_plaintext();
    let ciphertext = make_stripe_ciphertext("3135556", &plaintext);
    let mut cdn_state = CdnState::new(ciphertext);
    cdn_state.ignore_range = true;
    cdn_state.omit_content_length = true;
    let cdn_url = spawn_cdn(cdn_state.clone()).await;
    let plan = encrypted_plan(&cdn_url, "3135556", "FLAC");
    let url = register_decrypt_route(test_network(), &plan).expect("route");

    let response = reqwest::Client::new()
        .get(&url)
        .header(RANGE, "bytes=2100-")
        .send()
        .await
        .expect("upstream ignores range without length");
    assert_eq!(response.status(), StatusCode::OK);
    assert!(response.headers().get(CONTENT_RANGE).is_none());
    assert!(response.headers().get(CONTENT_LENGTH).is_none());
    assert_eq!(
        response
            .headers()
            .get(ACCEPT_RANGES)
            .and_then(|v| v.to_str().ok()),
        Some("bytes")
    );
    let body = response.bytes().await.expect("body");
    assert_eq!(body.as_ref(), plaintext.as_slice());
    assert_eq!(cdn_state.ranges(), vec![Some("bytes=2048-".to_string())]);
}

#[tokio::test]
async fn proxy_ignores_unknown_range_unit() {
    let plaintext = synthetic_plaintext();
    let ciphertext = make_stripe_ciphertext("3135556", &plaintext);
    let cdn_state = CdnState::new(ciphertext);
    let cdn_url = spawn_cdn(cdn_state.clone()).await;
    let plan = encrypted_plan(&cdn_url, "3135556", "FLAC");
    let url = register_decrypt_route(test_network(), &plan).expect("route");

    let response = reqwest::Client::new()
        .get(&url)
        .header(RANGE, "items=0-1")
        .send()
        .await
        .expect("unknown range unit");
    assert_eq!(response.status(), StatusCode::OK);
    assert!(response.headers().get(CONTENT_RANGE).is_none());
    let body = response.bytes().await.expect("body");
    assert_eq!(body.as_ref(), plaintext.as_slice());
    assert_eq!(cdn_state.ranges(), vec![None]);
}

#[tokio::test]
async fn proxy_handles_upstream_ignoring_range_closed() {
    let plaintext = synthetic_plaintext();
    let total = plaintext.len();
    let ciphertext = make_stripe_ciphertext("3135556", &plaintext);
    let mut cdn_state = CdnState::new(ciphertext);
    cdn_state.ignore_range = true;
    let cdn_url = spawn_cdn(cdn_state.clone()).await;
    let plan = encrypted_plan(&cdn_url, "3135556", "FLAC");
    let url = register_decrypt_route(test_network(), &plan).expect("route");

    let response = reqwest::Client::new()
        .get(&url)
        .header(RANGE, "bytes=2100-2200")
        .send()
        .await
        .expect("closed range ignored");
    assert_eq!(response.status(), StatusCode::PARTIAL_CONTENT);
    assert_eq!(
        response
            .headers()
            .get(CONTENT_RANGE)
            .and_then(|v| v.to_str().ok()),
        Some(format!("bytes 2100-2200/{total}").as_str())
    );
    assert_eq!(
        response
            .headers()
            .get(CONTENT_LENGTH)
            .and_then(|v| v.to_str().ok()),
        Some("101")
    );
    let body = response.bytes().await.expect("body");
    assert_eq!(body.as_ref(), &plaintext[2100..=2200]);
}

#[tokio::test]
async fn proxy_maps_cdn_auth_failure_to_bad_gateway() {
    let plaintext = synthetic_plaintext();
    let ciphertext = make_stripe_ciphertext("3135556", &plaintext);
    let mut cdn_state = CdnState::new(ciphertext);
    cdn_state.force_status = Some(403);
    let cdn_url = spawn_cdn(cdn_state).await;
    let plan = encrypted_plan(&cdn_url, "3135556", "FLAC");
    let url = register_decrypt_route(test_network(), &plan).expect("route");

    let response = reqwest::Client::new()
        .get(&url)
        .send()
        .await
        .expect("proxy response");
    assert_eq!(response.status(), StatusCode::BAD_GATEWAY);
    let body = response.text().await.expect("text");
    assert!(body.contains("upstream unavailable"), "body: {body}");
}

#[tokio::test]
async fn proxy_mp3_plan_uses_mp3_extension_and_content_type() {
    let plaintext = synthetic_plaintext();
    let ciphertext = make_stripe_ciphertext("3135556", &plaintext);
    let cdn_state = CdnState::new(ciphertext);
    let cdn_url = spawn_cdn(cdn_state).await;
    let plan = encrypted_plan(&cdn_url, "3135556", "MP3_320");
    let url = register_decrypt_route(test_network(), &plan).expect("route");
    assert!(url.ends_with("/3135556.mp3"), "url: {url}");

    let response = reqwest::Client::new()
        .get(&url)
        .send()
        .await
        .expect("mp3 GET");
    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(
        response
            .headers()
            .get(CONTENT_TYPE)
            .and_then(|v| v.to_str().ok()),
        Some("audio/mpeg")
    );
    let body = response.bytes().await.expect("body");
    assert_eq!(body.as_ref(), plaintext.as_slice());
}

#[tokio::test]
async fn register_returns_cdn_url_directly_for_unencrypted_plans() {
    let plan = DeezerStreamPlan {
        cdn_url: "https://cdns-preview.example.invalid/preview.mp3".to_string(),
        media_track_id: "3135556".to_string(),
        format: "MP3_128".to_string(),
        encrypted: false,
        preview: true,
        gain_db: 0.0,
    };
    let url = register_decrypt_route(test_network(), &plan).expect("plain plan");
    assert_eq!(url, plan.cdn_url);
}

#[tokio::test]
async fn proxy_unknown_token_returns_not_found() {
    let plaintext = synthetic_plaintext();
    let ciphertext = make_stripe_ciphertext("3135556", &plaintext);
    let cdn_state = CdnState::new(ciphertext);
    let cdn_url = spawn_cdn(cdn_state).await;
    let plan = encrypted_plan(&cdn_url, "3135556", "FLAC");
    let url = register_decrypt_route(test_network(), &plan).expect("route");
    let parsed = url::Url::parse(&url).expect("url");
    let unknown = format!(
        "http://127.0.0.1:{}/d/{}/3135556.flac",
        parsed.port().expect("port"),
        uuid::Uuid::new_v4()
    );

    let response = reqwest::Client::new()
        .get(&unknown)
        .send()
        .await
        .expect("unknown token");
    assert_eq!(response.status(), StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn proxy_rejects_invalid_range() {
    let plaintext = synthetic_plaintext();
    let ciphertext = make_stripe_ciphertext("3135556", &plaintext);
    let cdn_state = CdnState::new(ciphertext);
    let cdn_url = spawn_cdn(cdn_state).await;
    let plan = encrypted_plan(&cdn_url, "3135556", "FLAC");
    let url = register_decrypt_route(test_network(), &plan).expect("route");

    let response = reqwest::Client::new()
        .get(&url)
        .header(RANGE, "bytes=400-100")
        .send()
        .await
        .expect("invalid range");
    assert_eq!(response.status(), StatusCode::RANGE_NOT_SATISFIABLE);
}
