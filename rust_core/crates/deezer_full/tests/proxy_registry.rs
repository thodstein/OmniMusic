mod common;

use common::{make_stripe_ciphertext, spawn_cdn, synthetic_plaintext, test_network, CdnState};
use deezer_full::proxy::register_decrypt_route_with_ttl;
use deezer_full::{clear_decrypt_routes, register_decrypt_route, DeezerStreamPlan};
use reqwest::StatusCode;

fn encrypted_plan(cdn_url: &str) -> DeezerStreamPlan {
    DeezerStreamPlan {
        cdn_url: cdn_url.to_string(),
        media_track_id: "3135556".to_string(),
        format: "FLAC".to_string(),
        encrypted: true,
        preview: false,
        gain_db: 0.0,
    }
}

#[tokio::test]
async fn route_registry_clear_expiry_and_cap() {
    let plaintext = synthetic_plaintext();
    let ciphertext = make_stripe_ciphertext("3135556", &plaintext);
    let cdn_url = spawn_cdn(CdnState::new(ciphertext)).await;
    let plan = encrypted_plan(&cdn_url);
    let client = reqwest::Client::new();

    // clear_decrypt_routes works even before the proxy is started.
    clear_decrypt_routes();

    // A fresh route serves decrypted media, then clear removes it.
    let url = register_decrypt_route(test_network(), &plan).expect("register route");
    let response = client.get(&url).send().await.expect("route GET");
    assert_eq!(response.status(), StatusCode::OK);
    let body = response.bytes().await.expect("body");
    assert_eq!(body.as_ref(), plaintext.as_slice());

    clear_decrypt_routes();
    let response = client.get(&url).send().await.expect("after clear");
    assert_eq!(response.status(), StatusCode::NOT_FOUND);

    // An already-expired route is rejected with 404.
    let expired =
        register_decrypt_route_with_ttl(test_network(), &plan, -1).expect("register expired");
    let response = client.get(&expired).send().await.expect("expired GET");
    assert_eq!(response.status(), StatusCode::NOT_FOUND);

    // Registering beyond the cap evicts the oldest route.
    clear_decrypt_routes();
    let mut urls = Vec::with_capacity(257);
    for _ in 0..257 {
        urls.push(register_decrypt_route(test_network(), &plan).expect("register cap route"));
    }
    let oldest = client.get(&urls[0]).send().await.expect("oldest GET");
    assert_eq!(oldest.status(), StatusCode::NOT_FOUND);
    let newest = client.get(&urls[256]).send().await.expect("newest GET");
    assert_eq!(newest.status(), StatusCode::OK);
    let body = newest.bytes().await.expect("newest body");
    assert_eq!(body.as_ref(), plaintext.as_slice());

    clear_decrypt_routes();
}
