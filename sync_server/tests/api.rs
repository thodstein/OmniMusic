use std::path::PathBuf;

use axum::body::Body;
use axum::http::header::{AUTHORIZATION, CONTENT_TYPE};
use axum::http::{HeaderMap, HeaderValue, Method, Request, StatusCode};
use axum::Router;
use chrono::Utc;
use serde_json::{json, Value};
use tempfile::TempDir;
use tower::ServiceExt;

use omnimusic_sync_server::{build_app, init_db, MAX_BODY_BYTES};

const SESSION_TTL_MS: i64 = 30 * 24 * 60 * 60 * 1000;

struct TestServer {
    app: Router,
    db_path: PathBuf,
    _tempdir: TempDir,
}

impl TestServer {
    fn new() -> Self {
        let tempdir = tempfile::tempdir().expect("tempdir");
        let db_path = tempdir.path().join("sync-test.sqlite3");
        let conn = init_db(&db_path).expect("init db");
        Self {
            app: build_app(conn),
            db_path,
            _tempdir: tempdir,
        }
    }
}

struct TestResponse {
    status: StatusCode,
    headers: HeaderMap,
    content_type: Option<String>,
    body: Vec<u8>,
}

impl TestResponse {
    fn json(&self) -> Value {
        let content_type = self.content_type.as_deref().unwrap_or_default();
        assert!(
            content_type.starts_with("application/json"),
            "expected JSON content type, got {content_type:?}"
        );
        serde_json::from_slice(&self.body).expect("valid JSON body")
    }
}

async fn send(app: &Router, request: Request<Body>) -> TestResponse {
    let response = app.clone().oneshot(request).await.expect("infallible");
    let status = response.status();
    let headers = response.headers().clone();
    let content_type = response
        .headers()
        .get(CONTENT_TYPE)
        .and_then(|value| value.to_str().ok())
        .map(str::to_owned);
    let body = axum::body::to_bytes(response.into_body(), 32 * 1024 * 1024)
        .await
        .expect("read response body")
        .to_vec();
    TestResponse {
        status,
        headers,
        content_type,
        body,
    }
}

fn assert_error(response: &TestResponse, status: StatusCode, message_fragment: &str) {
    assert_eq!(response.status, status);
    let body = response.json();
    let error = body
        .get("error")
        .and_then(Value::as_str)
        .expect("error field must be a string");
    assert!(
        error.contains(message_fragment),
        "expected error containing {message_fragment:?}, got {error:?}"
    );
}

fn hash(seed: char) -> String {
    seed.to_string().repeat(64)
}

fn snapshot(created_at_ms: i64, version: i64) -> Value {
    json!({
        "version": version,
        "nonce_hex": "0123456789abcdef".repeat(3),
        "ciphertext_base64": "Y2lwaGVydGV4dA==",
        "created_at_ms": created_at_ms,
        "device_id": "laptop-1",
    })
}

fn json_request(method: Method, uri: &str, payload: &Value, token: Option<&str>) -> Request<Body> {
    let mut builder = Request::builder()
        .method(method)
        .uri(uri)
        .header(CONTENT_TYPE, "application/json");
    if let Some(token) = token {
        builder = builder.header(AUTHORIZATION, format!("Bearer {token}"));
    }
    builder
        .body(Body::from(payload.to_string()))
        .expect("build JSON request")
}

fn empty_request(method: Method, uri: &str, token: Option<&str>) -> Request<Body> {
    let mut builder = Request::builder().method(method).uri(uri);
    if let Some(token) = token {
        builder = builder.header(AUTHORIZATION, format!("Bearer {token}"));
    }
    builder.body(Body::empty()).expect("build request")
}

fn request_with_authorization(method: Method, uri: &str, authorization: &str) -> Request<Body> {
    Request::builder()
        .method(method)
        .uri(uri)
        .header(AUTHORIZATION, authorization)
        .body(Body::empty())
        .expect("build request")
}

async fn register_user(app: &Router, username: &str, auth_hash_hex: &str) -> TestResponse {
    send(
        app,
        json_request(
            Method::POST,
            "/api/register",
            &json!({
                "username": username,
                "auth_hash_hex": auth_hash_hex,
            }),
            None,
        ),
    )
    .await
}

async fn login_user(app: &Router, username: &str, auth_hash_hex: &str) -> TestResponse {
    send(
        app,
        json_request(
            Method::POST,
            "/api/login",
            &json!({
                "username": username,
                "auth_hash_hex": auth_hash_hex,
            }),
            None,
        ),
    )
    .await
}

async fn register_and_login(app: &Router, username: &str, auth_hash_hex: &str) -> String {
    let registered = register_user(app, username, auth_hash_hex).await;
    assert_eq!(registered.status, StatusCode::CREATED);
    let logged_in = login_user(app, username, auth_hash_hex).await;
    assert_eq!(logged_in.status, StatusCode::OK);
    logged_in.json()["token"]
        .as_str()
        .expect("token string")
        .to_owned()
}

#[tokio::test]
async fn health_returns_status_and_version() {
    let server = TestServer::new();
    let response = send(&server.app, empty_request(Method::GET, "/health", None)).await;

    assert_eq!(response.status, StatusCode::OK);
    assert_eq!(
        response.json(),
        json!({ "status": "ok", "version": "0.1.0" })
    );
}

#[tokio::test]
async fn register_validates_input_and_rejects_duplicates() {
    let server = TestServer::new();
    let alice_hash = hash('a');

    let created = register_user(&server.app, "alice", &alice_hash).await;
    assert_eq!(created.status, StatusCode::CREATED);
    assert_eq!(created.json(), json!({ "username": "alice" }));

    let duplicate = register_user(&server.app, "alice", &alice_hash).await;
    assert_error(&duplicate, StatusCode::CONFLICT, "already exists");

    for bad_username in ["ab", "bad name", "alice/bob", &"a".repeat(65)] {
        let response = register_user(&server.app, bad_username, &alice_hash).await;
        assert_error(&response, StatusCode::BAD_REQUEST, "username");
    }

    for bad_hash in [
        "A".repeat(64),
        "a".repeat(63),
        "a".repeat(65),
        "g".repeat(64),
    ] {
        let response = register_user(&server.app, "charlie", &bad_hash).await;
        assert_error(&response, StatusCode::BAD_REQUEST, "auth_hash_hex");
    }

    let max_len_name = "a".repeat(64);
    let created_max = register_user(&server.app, &max_len_name, &hash('b')).await;
    assert_eq!(created_max.status, StatusCode::CREATED);
}

#[tokio::test]
async fn login_returns_random_hex_token_or_rejects_bad_credentials() {
    let server = TestServer::new();
    let alice_hash = hash('a');
    assert_eq!(
        register_user(&server.app, "alice", &alice_hash)
            .await
            .status,
        StatusCode::CREATED
    );

    let wrong_hash = login_user(&server.app, "alice", &hash('f')).await;
    assert_error(&wrong_hash, StatusCode::UNAUTHORIZED, "invalid credentials");

    let unknown_user = login_user(&server.app, "nobody", &alice_hash).await;
    assert_error(
        &unknown_user,
        StatusCode::UNAUTHORIZED,
        "invalid credentials",
    );

    let malformed_username = login_user(&server.app, "al", &alice_hash).await;
    assert_error(&malformed_username, StatusCode::BAD_REQUEST, "username");

    let malformed_hash = login_user(&server.app, "alice", "not-a-valid-hash").await;
    assert_error(&malformed_hash, StatusCode::BAD_REQUEST, "auth_hash_hex");

    let before = Utc::now().timestamp_millis();
    let first = login_user(&server.app, "alice", &alice_hash).await;
    let after = Utc::now().timestamp_millis();
    assert_eq!(first.status, StatusCode::OK);
    let first_body = first.json();
    let token = first_body["token"].as_str().expect("token string");
    assert_eq!(token.len(), 64);
    assert!(token
        .bytes()
        .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')));
    let expires_at_ms = first_body["expires_at_ms"].as_i64().expect("expiry");
    assert!(expires_at_ms >= before + SESSION_TTL_MS);
    assert!(expires_at_ms <= after + SESSION_TTL_MS);

    let second = login_user(&server.app, "alice", &alice_hash).await;
    assert_eq!(second.status, StatusCode::OK);
    assert_ne!(second.json()["token"], first_body["token"]);
}

#[tokio::test]
async fn logout_revokes_only_the_presented_session() {
    let server = TestServer::new();
    let alice_hash = hash('a');
    let first_token = register_and_login(&server.app, "alice", &alice_hash).await;
    let second_token = login_user(&server.app, "alice", &alice_hash).await.json()["token"]
        .as_str()
        .expect("token string")
        .to_owned();

    let missing = send(
        &server.app,
        empty_request(Method::POST, "/api/logout", None),
    )
    .await;
    assert_error(&missing, StatusCode::UNAUTHORIZED, "bearer");

    let wrong_scheme = send(
        &server.app,
        request_with_authorization(Method::POST, "/api/logout", "Basic abc"),
    )
    .await;
    assert_error(&wrong_scheme, StatusCode::UNAUTHORIZED, "Bearer");

    let unknown_token = send(
        &server.app,
        empty_request(Method::POST, "/api/logout", Some(&hash('0'))),
    )
    .await;
    assert_error(&unknown_token, StatusCode::UNAUTHORIZED, "session");

    let logged_out = send(
        &server.app,
        empty_request(Method::POST, "/api/logout", Some(&first_token)),
    )
    .await;
    assert_eq!(logged_out.status, StatusCode::NO_CONTENT);
    assert!(logged_out.body.is_empty());

    let repeat = send(
        &server.app,
        empty_request(Method::POST, "/api/logout", Some(&first_token)),
    )
    .await;
    assert_error(&repeat, StatusCode::UNAUTHORIZED, "session");

    let revoked_snapshot = send(
        &server.app,
        empty_request(Method::GET, "/api/snapshot/alice", Some(&first_token)),
    )
    .await;
    assert_error(&revoked_snapshot, StatusCode::UNAUTHORIZED, "session");

    let still_valid = send(
        &server.app,
        empty_request(Method::GET, "/api/snapshot/alice", Some(&second_token)),
    )
    .await;
    assert_error(&still_valid, StatusCode::NOT_FOUND, "snapshot not found");
}

#[tokio::test]
async fn snapshot_roundtrip_devices_and_delete() {
    let server = TestServer::new();
    let token = register_and_login(&server.app, "alice", &hash('a')).await;

    let missing = send(
        &server.app,
        empty_request(Method::GET, "/api/snapshot/alice", Some(&token)),
    )
    .await;
    assert_error(&missing, StatusCode::NOT_FOUND, "snapshot not found");

    let payload = snapshot(1_700_000_000_000, 1);
    let put = send(
        &server.app,
        json_request(Method::PUT, "/api/snapshot/alice", &payload, Some(&token)),
    )
    .await;
    assert_eq!(put.status, StatusCode::OK);
    assert_eq!(put.json(), json!({ "version": 1, "saved": true }));

    let fetched = send(
        &server.app,
        empty_request(Method::GET, "/api/snapshot/alice", Some(&token)),
    )
    .await;
    assert_eq!(fetched.status, StatusCode::OK);
    assert_eq!(fetched.json(), payload);

    let devices = send(
        &server.app,
        empty_request(Method::GET, "/api/devices/alice", Some(&token)),
    )
    .await;
    assert_eq!(devices.status, StatusCode::OK);
    assert_eq!(
        devices.json(),
        json!([{ "device_id": "laptop-1", "created_at_ms": 1_700_000_000_000i64 }])
    );

    let deleted = send(
        &server.app,
        empty_request(Method::DELETE, "/api/snapshot/alice", Some(&token)),
    )
    .await;
    assert_eq!(deleted.status, StatusCode::NO_CONTENT);
    assert!(deleted.body.is_empty());

    let gone = send(
        &server.app,
        empty_request(Method::GET, "/api/snapshot/alice", Some(&token)),
    )
    .await;
    assert_error(&gone, StatusCode::NOT_FOUND, "snapshot not found");

    let deleted_again = send(
        &server.app,
        empty_request(Method::DELETE, "/api/snapshot/alice", Some(&token)),
    )
    .await;
    assert_eq!(deleted_again.status, StatusCode::NO_CONTENT);

    let devices_after = send(
        &server.app,
        empty_request(Method::GET, "/api/devices/alice", Some(&token)),
    )
    .await;
    assert_eq!(devices_after.json(), json!([]));
}

#[tokio::test]
async fn snapshot_put_is_last_write_wins_by_created_at_ms() {
    let server = TestServer::new();
    let token = register_and_login(&server.app, "alice", &hash('a')).await;
    let uri = "/api/snapshot/alice";

    let first = snapshot(2_000, 1);
    let first_put = send(
        &server.app,
        json_request(Method::PUT, uri, &first, Some(&token)),
    )
    .await;
    assert_eq!(first_put.status, StatusCode::OK);
    assert_eq!(first_put.json(), json!({ "version": 1, "saved": true }));

    let mut stale = snapshot(1_999, 2);
    stale["ciphertext_base64"] = json!("c3RhbGU=");
    let stale_put = send(
        &server.app,
        json_request(Method::PUT, uri, &stale, Some(&token)),
    )
    .await;
    assert_error(&stale_put, StatusCode::CONFLICT, "stale snapshot");

    let after_stale = send(&server.app, empty_request(Method::GET, uri, Some(&token))).await;
    assert_eq!(after_stale.json(), first);

    let mut equal_timestamp = snapshot(2_000, 2);
    equal_timestamp["ciphertext_base64"] = json!("ZXF1YWw=");
    let equal_put = send(
        &server.app,
        json_request(Method::PUT, uri, &equal_timestamp, Some(&token)),
    )
    .await;
    assert_eq!(equal_put.status, StatusCode::OK);
    assert_eq!(equal_put.json(), json!({ "version": 2, "saved": true }));

    let after_equal = send(&server.app, empty_request(Method::GET, uri, Some(&token))).await;
    assert_eq!(after_equal.json(), equal_timestamp);

    let mut newer = snapshot(3_000, 3);
    newer["device_id"] = json!("desktop-2");
    newer["ciphertext_base64"] = json!("bmV3ZXI=");
    let newer_put = send(
        &server.app,
        json_request(Method::PUT, uri, &newer, Some(&token)),
    )
    .await;
    assert_eq!(newer_put.status, StatusCode::OK);
    assert_eq!(newer_put.json(), json!({ "version": 3, "saved": true }));

    let after_newer = send(&server.app, empty_request(Method::GET, uri, Some(&token))).await;
    assert_eq!(after_newer.json(), newer);
}

#[tokio::test]
async fn snapshot_access_requires_token_and_matching_username() {
    let server = TestServer::new();
    let alice_token = register_and_login(&server.app, "alice", &hash('a')).await;
    let bob_token = register_and_login(&server.app, "bob_2", &hash('b')).await;
    let alice_uri = "/api/snapshot/alice";
    let bob_uri = "/api/snapshot/bob_2";

    let original = snapshot(5_000, 1);
    let created = send(
        &server.app,
        json_request(Method::PUT, alice_uri, &original, Some(&alice_token)),
    )
    .await;
    assert_eq!(created.status, StatusCode::OK);

    let missing_auth = send(&server.app, empty_request(Method::GET, alice_uri, None)).await;
    assert_error(&missing_auth, StatusCode::UNAUTHORIZED, "bearer");

    // Authentication is checked before body validation on PUT.
    let unauthenticated_put = send(
        &server.app,
        Request::builder()
            .method(Method::PUT)
            .uri(alice_uri)
            .header(CONTENT_TYPE, "application/json")
            .body(Body::from("{"))
            .expect("request"),
    )
    .await;
    assert_error(&unauthenticated_put, StatusCode::UNAUTHORIZED, "bearer");

    let bad_scheme = send(
        &server.app,
        request_with_authorization(Method::GET, alice_uri, &format!("Token {alice_token}")),
    )
    .await;
    assert_error(&bad_scheme, StatusCode::UNAUTHORIZED, "Bearer");

    let bogus_token = hash('0');
    let bad_token = send(
        &server.app,
        empty_request(Method::GET, alice_uri, Some(&bogus_token)),
    )
    .await;
    assert_error(&bad_token, StatusCode::UNAUTHORIZED, "session");

    let cross_get = send(
        &server.app,
        empty_request(Method::GET, alice_uri, Some(&bob_token)),
    )
    .await;
    assert_error(&cross_get, StatusCode::FORBIDDEN, "does not belong");

    let mut hostile = snapshot(9_000, 9);
    hostile["ciphertext_base64"] = json!("aG9zdGlsZQ==");
    let cross_put = send(
        &server.app,
        json_request(Method::PUT, alice_uri, &hostile, Some(&bob_token)),
    )
    .await;
    assert_error(&cross_put, StatusCode::FORBIDDEN, "does not belong");

    let cross_delete = send(
        &server.app,
        empty_request(Method::DELETE, alice_uri, Some(&bob_token)),
    )
    .await;
    assert_error(&cross_delete, StatusCode::FORBIDDEN, "does not belong");

    let cross_devices = send(
        &server.app,
        empty_request(Method::GET, "/api/devices/alice", Some(&bob_token)),
    )
    .await;
    assert_error(&cross_devices, StatusCode::FORBIDDEN, "does not belong");

    let cross_missing_user = send(
        &server.app,
        empty_request(Method::GET, "/api/snapshot/ghost", Some(&alice_token)),
    )
    .await;
    assert_error(
        &cross_missing_user,
        StatusCode::FORBIDDEN,
        "does not belong",
    );

    let unchanged = send(
        &server.app,
        empty_request(Method::GET, alice_uri, Some(&alice_token)),
    )
    .await;
    assert_eq!(unchanged.json(), original);

    let mut bob_payload = snapshot(6_000, 1);
    bob_payload["device_id"] = json!("bob-phone");
    let bob_put = send(
        &server.app,
        json_request(Method::PUT, bob_uri, &bob_payload, Some(&bob_token)),
    )
    .await;
    assert_eq!(bob_put.status, StatusCode::OK);

    let bob_cross_get = send(
        &server.app,
        empty_request(Method::GET, bob_uri, Some(&alice_token)),
    )
    .await;
    assert_error(&bob_cross_get, StatusCode::FORBIDDEN, "does not belong");

    // Expire Alice's session directly in SQLite and verify it is rejected.
    let db = rusqlite::Connection::open(&server.db_path).expect("open side connection");
    db.execute(
        "UPDATE sessions SET expires_at_ms = 0 WHERE token = ?1",
        [&alice_token],
    )
    .expect("expire session");

    let expired_get = send(
        &server.app,
        empty_request(Method::GET, alice_uri, Some(&alice_token)),
    )
    .await;
    assert_error(&expired_get, StatusCode::UNAUTHORIZED, "session");

    let expired_logout = send(
        &server.app,
        empty_request(Method::POST, "/api/logout", Some(&alice_token)),
    )
    .await;
    assert_error(&expired_logout, StatusCode::UNAUTHORIZED, "session");
}

#[tokio::test]
async fn snapshot_payload_validation_rejects_bad_fields_without_writing() {
    let server = TestServer::new();
    let token = register_and_login(&server.app, "alice", &hash('a')).await;
    let uri = "/api/snapshot/alice";

    let base = snapshot(1_000, 1);
    let mut cases: Vec<(Value, &str)> = Vec::new();

    let mut short_nonce = base.clone();
    short_nonce["nonce_hex"] = json!("00".repeat(23));
    cases.push((short_nonce, "nonce_hex"));

    let mut long_nonce = base.clone();
    long_nonce["nonce_hex"] = json!("00".repeat(25));
    cases.push((long_nonce, "nonce_hex"));

    let mut non_hex_nonce = base.clone();
    non_hex_nonce["nonce_hex"] = json!("zz".repeat(24));
    cases.push((non_hex_nonce, "nonce_hex"));

    let mut empty_ciphertext = base.clone();
    empty_ciphertext["ciphertext_base64"] = json!("");
    cases.push((empty_ciphertext, "ciphertext_base64"));

    let mut zero_version = base.clone();
    zero_version["version"] = json!(0);
    cases.push((zero_version, "version"));

    let mut negative_version = base.clone();
    negative_version["version"] = json!(-1);
    cases.push((negative_version, "version"));

    let mut negative_timestamp = base.clone();
    negative_timestamp["created_at_ms"] = json!(-1);
    cases.push((negative_timestamp, "created_at_ms"));

    for (payload, fragment) in cases {
        let response = send(
            &server.app,
            json_request(Method::PUT, uri, &payload, Some(&token)),
        )
        .await;
        assert_error(&response, StatusCode::BAD_REQUEST, fragment);
    }

    let mut oversized_ciphertext = base;
    oversized_ciphertext["ciphertext_base64"] =
        json!("A".repeat(omnimusic_sync_server::MAX_CIPHERTEXT_BYTES + 1));
    let oversized = send(
        &server.app,
        json_request(Method::PUT, uri, &oversized_ciphertext, Some(&token)),
    )
    .await;
    assert_error(&oversized, StatusCode::BAD_REQUEST, "ciphertext_base64");

    let still_missing = send(&server.app, empty_request(Method::GET, uri, Some(&token))).await;
    assert_error(&still_missing, StatusCode::NOT_FOUND, "snapshot not found");
}

#[tokio::test]
async fn protocol_errors_are_json() {
    let server = TestServer::new();

    let unknown_route = send(
        &server.app,
        empty_request(Method::GET, "/does-not-exist", None),
    )
    .await;
    assert_error(&unknown_route, StatusCode::NOT_FOUND, "not found");

    let wrong_method = send(&server.app, empty_request(Method::POST, "/health", None)).await;
    assert_error(
        &wrong_method,
        StatusCode::METHOD_NOT_ALLOWED,
        "method not allowed",
    );

    let no_content_type = send(
        &server.app,
        Request::builder()
            .method(Method::POST)
            .uri("/api/register")
            .body(Body::from("{}"))
            .expect("request"),
    )
    .await;
    assert_error(
        &no_content_type,
        StatusCode::UNSUPPORTED_MEDIA_TYPE,
        "Content-Type",
    );

    let syntax_error = send(
        &server.app,
        Request::builder()
            .method(Method::POST)
            .uri("/api/register")
            .header(CONTENT_TYPE, "application/json")
            .body(Body::from("{"))
            .expect("request"),
    )
    .await;
    assert_error(
        &syntax_error,
        StatusCode::BAD_REQUEST,
        "invalid JSON syntax",
    );

    let data_error = send(
        &server.app,
        json_request(
            Method::POST,
            "/api/register",
            &json!({ "username": "alice" }),
            None,
        ),
    )
    .await;
    assert_error(&data_error, StatusCode::BAD_REQUEST, "invalid JSON payload");
}

#[tokio::test]
async fn body_over_20_mib_is_rejected_with_413_json() {
    let server = TestServer::new();
    let oversized_body = format!(
        "{{\"username\":\"alice\",\"auth_hash_hex\":\"{}\",\"padding\":\"{}\"}}",
        hash('a'),
        "x".repeat(MAX_BODY_BYTES)
    );
    assert!(oversized_body.len() > MAX_BODY_BYTES);

    let response = send(
        &server.app,
        Request::builder()
            .method(Method::POST)
            .uri("/api/register")
            .header(CONTENT_TYPE, "application/json")
            .body(Body::from(oversized_body))
            .expect("request"),
    )
    .await;
    assert_error(&response, StatusCode::PAYLOAD_TOO_LARGE, "too large");
}

#[tokio::test]
async fn register_rate_limit_returns_429_after_burst() {
    let server = TestServer::new();
    let limit = omnimusic_sync_server::DEFAULT_REGISTER_PER_IP_LIMIT.max_requests;

    for _ in 0..limit {
        // Invalid username still counts as a request to /api/register.
        let response = register_user(&server.app, "ab", &hash('a')).await;
        assert_error(&response, StatusCode::BAD_REQUEST, "username");
    }

    let limited = register_user(&server.app, "alice", &hash('a')).await;
    assert_error(&limited, StatusCode::TOO_MANY_REQUESTS, "rate limit");
    let retry_after = limited
        .headers
        .get("retry-after")
        .and_then(|value| value.to_str().ok())
        .expect("Retry-After header");
    assert!(retry_after.parse::<u64>().expect("integer seconds") >= 1);
}

#[tokio::test]
async fn login_rate_limit_returns_429_per_ip_and_per_username() {
    let ip_server = TestServer::new();
    let ip_limit = omnimusic_sync_server::DEFAULT_LOGIN_PER_IP_LIMIT.max_requests;
    for index in 0..ip_limit {
        let username = format!("user{index}");
        let response = login_user(&ip_server.app, &username, &hash('a')).await;
        assert_error(&response, StatusCode::UNAUTHORIZED, "invalid credentials");
    }
    let ip_limited = login_user(&ip_server.app, "late-user", &hash('a')).await;
    assert_error(&ip_limited, StatusCode::TOO_MANY_REQUESTS, "rate limit");

    let username_server = TestServer::new();
    let username_limit = omnimusic_sync_server::DEFAULT_LOGIN_PER_USERNAME_LIMIT.max_requests;
    for _ in 0..username_limit {
        let response = login_user(&username_server.app, "victim", &hash('a')).await;
        assert_error(&response, StatusCode::UNAUTHORIZED, "invalid credentials");
    }
    let username_limited = login_user(&username_server.app, "victim", &hash('a')).await;
    assert_error(
        &username_limited,
        StatusCode::TOO_MANY_REQUESTS,
        "rate limit",
    );

    // A different username from the same client IP is still allowed.
    let other = login_user(&username_server.app, "bystander", &hash('a')).await;
    assert_error(&other, StatusCode::UNAUTHORIZED, "invalid credentials");
}

#[tokio::test]
async fn successful_login_resets_username_failure_budget() {
    let server = TestServer::new();
    let alice_hash = hash('a');
    assert_eq!(
        register_user(&server.app, "alice", &alice_hash)
            .await
            .status,
        StatusCode::CREATED
    );
    let limit = omnimusic_sync_server::DEFAULT_LOGIN_PER_USERNAME_LIMIT.max_requests;

    for _ in 0..limit - 1 {
        let wrong = login_user(&server.app, "alice", &hash('f')).await;
        assert_error(&wrong, StatusCode::UNAUTHORIZED, "invalid credentials");
    }
    let success = login_user(&server.app, "alice", &alice_hash).await;
    assert_eq!(success.status, StatusCode::OK);

    // Budget was reset by the successful login.
    for _ in 0..limit - 1 {
        let wrong = login_user(&server.app, "alice", &hash('f')).await;
        assert_error(&wrong, StatusCode::UNAUTHORIZED, "invalid credentials");
    }
    let second_success = login_user(&server.app, "alice", &alice_hash).await;
    assert_eq!(second_success.status, StatusCode::OK);
}

#[tokio::test]
async fn malformed_authorization_headers_are_rejected_with_401_json() {
    let server = TestServer::new();
    let valid_token = register_and_login(&server.app, "alice", &hash('a')).await;
    let uri = "/api/snapshot/alice";

    let cases: Vec<Vec<u8>> = vec![
        b"".to_vec(),
        b"Bearer".to_vec(),
        b"Bearer ".to_vec(),
        b"Basic abc".to_vec(),
        format!("Token {valid_token}").into_bytes(),
        format!("Bearer {}", "A".repeat(64)).into_bytes(),
        format!("Bearer {}", "a".repeat(63)).into_bytes(),
        format!("Bearer {valid_token} extra").into_bytes(),
    ];
    for raw in cases {
        let response = send(
            &server.app,
            Request::builder()
                .method(Method::GET)
                .uri(uri)
                .header(AUTHORIZATION, raw)
                .body(Body::empty())
                .expect("request"),
        )
        .await;
        assert_eq!(response.status, StatusCode::UNAUTHORIZED);
        assert!(response.json().get("error").is_some());
    }

    // Non-UTF-8 header bytes are also rejected as 401 JSON.
    let non_utf8 = send(
        &server.app,
        Request::builder()
            .method(Method::GET)
            .uri(uri)
            .header(AUTHORIZATION, HeaderValue::from_bytes(b"\xff\xfe").unwrap())
            .body(Body::empty())
            .expect("request"),
    )
    .await;
    assert_error(&non_utf8, StatusCode::UNAUTHORIZED, "authorization");

    // The real session still works after all malformed attempts.
    let ok = send(
        &server.app,
        empty_request(Method::GET, uri, Some(&valid_token)),
    )
    .await;
    assert_error(&ok, StatusCode::NOT_FOUND, "snapshot not found");
}

#[tokio::test]
async fn correct_password_is_not_blocked_by_exhausted_username_failures() {
    let server = TestServer::new();
    let alice_hash = hash('a');
    assert_eq!(
        register_user(&server.app, "alice", &alice_hash)
            .await
            .status,
        StatusCode::CREATED
    );
    let limit = omnimusic_sync_server::DEFAULT_LOGIN_PER_USERNAME_LIMIT.max_requests;
    for _ in 0..limit {
        let wrong = login_user(&server.app, "alice", &hash('f')).await;
        assert_error(&wrong, StatusCode::UNAUTHORIZED, "invalid credentials");
    }
    let limited = login_user(&server.app, "alice", &hash('f')).await;
    assert_error(&limited, StatusCode::TOO_MANY_REQUESTS, "rate limit");

    // The legitimate user still logs in with the correct password (no lockout DoS).
    let success = login_user(&server.app, "alice", &alice_hash).await;
    assert_eq!(success.status, StatusCode::OK, "body: {:?}", success.body);
}

#[tokio::test]
async fn responses_include_security_headers() {
    let server = TestServer::new();
    let response = send(&server.app, empty_request(Method::GET, "/health", None)).await;
    assert_eq!(response.status, StatusCode::OK);

    let header = |name: &str| {
        response
            .headers
            .get(name)
            .and_then(|value| value.to_str().ok())
            .unwrap_or_default()
            .to_owned()
    };
    assert_eq!(header("x-content-type-options"), "nosniff");
    assert_eq!(header("x-frame-options"), "DENY");
    assert_eq!(header("referrer-policy"), "no-referrer");
    assert_eq!(header("cache-control"), "no-store");
    assert!(header("content-security-policy").contains("default-src 'none'"));
}
