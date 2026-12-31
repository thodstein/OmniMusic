use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::body::Body;
use axum::extract::State;
use axum::http::{HeaderMap, StatusCode, Uri};
use axum::response::Response;
use axum::routing::get;
use axum::Router;
use cast::LocalMediaServer;
use reqwest::Client;
use tempfile::{tempdir, TempDir};
use tokio::task::JoinHandle;

fn write_media(dir: &TempDir, file_name: &str, data: &[u8]) -> PathBuf {
    let path = dir.path().join(file_name);
    std::fs::write(&path, data).expect("write media file");
    path
}

fn numbered_payload(len: u8) -> Vec<u8> {
    (0..len).collect()
}

#[tokio::test]
async fn serves_local_file_with_full_range_support() {
    let dir = tempdir().expect("tempdir");
    let data = numbered_payload(100);
    let path = write_media(&dir, "track.mp3", &data);

    let server = LocalMediaServer::loopback(0);
    server.add_file("track.mp3", &path).expect("register file");
    let server = server.start().await.expect("start server");

    let port = server.port();
    assert_ne!(port, 0, "ephemeral port must be resolved");
    assert_eq!(server.token().len(), 32);
    let base = server.base_url();
    assert_eq!(base, format!("http://127.0.0.1:{port}/{}/", server.token()));
    let url = server.base_url_for("track.mp3");
    assert_eq!(url, format!("{base}track.mp3"));

    let client = Client::new();

    // Full body.
    let response = client.get(&url).send().await.expect("GET full");
    assert_eq!(response.status(), 200);
    assert_eq!(
        header(&response, "accept-ranges"),
        Some("bytes".to_string())
    );
    assert_eq!(
        header(&response, "content-type"),
        Some("audio/mpeg".to_string())
    );
    assert_eq!(header(&response, "content-length"), Some("100".to_string()));
    assert_eq!(
        response.bytes().await.expect("full body").as_ref(),
        data.as_slice()
    );

    // HEAD returns headers without body.
    let response = client.head(&url).send().await.expect("HEAD");
    assert_eq!(response.status(), 200);
    assert_eq!(header(&response, "content-length"), Some("100".to_string()));
    assert_eq!(
        header(&response, "accept-ranges"),
        Some("bytes".to_string())
    );
    assert!(response.bytes().await.expect("HEAD body").is_empty());

    // 206 from the start.
    let response = client
        .get(&url)
        .header("range", "bytes=0-9")
        .send()
        .await
        .expect("GET start range");
    assert_eq!(response.status(), 206);
    assert_eq!(
        header(&response, "content-range"),
        Some("bytes 0-9/100".to_string())
    );
    assert_eq!(header(&response, "content-length"), Some("10".to_string()));
    assert_eq!(
        header(&response, "accept-ranges"),
        Some("bytes".to_string())
    );
    assert_eq!(
        response.bytes().await.expect("start body").as_ref(),
        &data[0..=9]
    );

    // 206 from the middle.
    let response = client
        .get(&url)
        .header("range", "bytes=40-59")
        .send()
        .await
        .expect("GET mid range");
    assert_eq!(response.status(), 206);
    assert_eq!(
        header(&response, "content-range"),
        Some("bytes 40-59/100".to_string())
    );
    assert_eq!(header(&response, "content-length"), Some("20".to_string()));
    assert_eq!(
        response.bytes().await.expect("mid body").as_ref(),
        &data[40..=59]
    );

    // 206 suffix range.
    let response = client
        .get(&url)
        .header("range", "bytes=-10")
        .send()
        .await
        .expect("GET suffix range");
    assert_eq!(response.status(), 206);
    assert_eq!(
        header(&response, "content-range"),
        Some("bytes 90-99/100".to_string())
    );
    assert_eq!(
        response.bytes().await.expect("suffix body").as_ref(),
        &data[90..=99]
    );

    // 206 open-ended range.
    let response = client
        .get(&url)
        .header("range", "bytes=90-")
        .send()
        .await
        .expect("GET open range");
    assert_eq!(response.status(), 206);
    assert_eq!(
        header(&response, "content-range"),
        Some("bytes 90-99/100".to_string())
    );
    assert_eq!(
        response.bytes().await.expect("open body").as_ref(),
        &data[90..=99]
    );

    // 206 clamped at end of file.
    let response = client
        .get(&url)
        .header("range", "bytes=90-500")
        .send()
        .await
        .expect("GET clamped range");
    assert_eq!(response.status(), 206);
    assert_eq!(
        header(&response, "content-range"),
        Some("bytes 90-99/100".to_string())
    );
    assert_eq!(
        response.bytes().await.expect("clamped body").as_ref(),
        &data[90..=99]
    );

    // 416 for unsatisfiable ranges.
    let response = client
        .get(&url)
        .header("range", "bytes=100-150")
        .send()
        .await
        .expect("GET unsatisfiable range");
    assert_eq!(response.status(), 416);
    assert_eq!(
        header(&response, "content-range"),
        Some("bytes */100".to_string())
    );

    let response = client
        .get(&url)
        .header("range", "bytes=-0")
        .send()
        .await
        .expect("GET zero suffix range");
    assert_eq!(response.status(), 416);

    // Malformed Range is ignored per RFC.
    let response = client
        .get(&url)
        .header("range", "bytes=abc")
        .send()
        .await
        .expect("GET malformed range");
    assert_eq!(response.status(), 200);
    assert_eq!(
        response.bytes().await.expect("fallback body").as_ref(),
        data.as_slice()
    );

    // Wrong token -> 404.
    let wrong_token = format!("http://127.0.0.1:{port}/deadbeefdeadbeef/track.mp3");
    let response = client
        .get(&wrong_token)
        .send()
        .await
        .expect("GET wrong token");
    assert_eq!(response.status(), 404);
    let response = client
        .head(&wrong_token)
        .send()
        .await
        .expect("HEAD wrong token");
    assert_eq!(response.status(), 404);

    // Unknown name with the right token -> 404.
    let unknown = server.base_url_for("missing.mp3");
    let response = client.get(&unknown).send().await.expect("GET unknown name");
    assert_eq!(response.status(), 404);

    // Registered name whose file is missing on disk -> 404.
    server
        .add_file("ghost.mp3", dir.path().join("ghost.mp3"))
        .expect("register ghost");
    let ghost = server.base_url_for("ghost.mp3");
    assert_eq!(
        client.get(&ghost).send().await.expect("GET ghost").status(),
        404
    );

    server.stop().await.expect("stop server");
}

#[tokio::test]
async fn serves_percent_encoded_unicode_names_with_correct_content_type() {
    let dir = tempdir().expect("tempdir");
    let data = numbered_payload(50);
    let flac_path = write_media(&dir, "song.bin", &data);

    let server = LocalMediaServer::loopback(0);
    server
        .add_file("Песня 01.flac", &flac_path)
        .expect("register unicode name");
    let server = server.start().await.expect("start server");

    let url = server.base_url_for("Песня 01.flac");
    assert!(url.contains("%20"), "space must be percent-encoded: {url}");
    assert!(
        url.contains("%D0%9F"),
        "cyrillic must be percent-encoded: {url}"
    );

    let client = Client::new();
    let response = client.get(&url).send().await.expect("GET unicode name");
    assert_eq!(response.status(), 200);
    assert_eq!(
        header(&response, "content-type"),
        Some("audio/flac".to_string())
    );
    assert_eq!(
        response.bytes().await.expect("flac body").as_ref(),
        data.as_slice()
    );

    let response = client
        .get(&url)
        .header("range", "bytes=10-19")
        .send()
        .await
        .expect("GET unicode range");
    assert_eq!(response.status(), 206);
    assert_eq!(
        header(&response, "content-range"),
        Some("bytes 10-19/50".to_string())
    );
    assert_eq!(
        response.bytes().await.expect("range body").as_ref(),
        &data[10..=19]
    );

    server.stop().await.expect("stop server");
}

#[tokio::test]
async fn empty_file_is_served_with_zero_length() {
    let dir = tempdir().expect("tempdir");
    let path = write_media(&dir, "empty.wav", &[]);

    let server = LocalMediaServer::loopback(0);
    server.add_file("empty.wav", &path).expect("register empty");
    let server = server.start().await.expect("start server");
    let client = Client::new();
    let url = server.base_url_for("empty.wav");

    let response = client.get(&url).send().await.expect("GET empty");
    assert_eq!(response.status(), 200);
    assert_eq!(
        header(&response, "content-type"),
        Some("audio/wav".to_string())
    );
    assert_eq!(header(&response, "content-length"), Some("0".to_string()));
    assert!(response.bytes().await.expect("empty body").is_empty());

    let response = client
        .get(&url)
        .header("range", "bytes=0-10")
        .send()
        .await
        .expect("GET range on empty");
    assert_eq!(response.status(), 416);
    assert_eq!(
        header(&response, "content-range"),
        Some("bytes */0".to_string())
    );

    server.stop().await.expect("stop server");
}

#[derive(Clone, Debug)]
struct SeenRequest {
    path: String,
    range: Option<String>,
    accept: Option<String>,
}

type SeenLog = Arc<Mutex<Vec<SeenRequest>>>;

async fn remote_media(State(seen): State<SeenLog>, uri: Uri, headers: HeaderMap) -> Response {
    let range = headers
        .get("range")
        .and_then(|value| value.to_str().ok())
        .map(str::to_string);
    let accept = headers
        .get("accept")
        .and_then(|value| value.to_str().ok())
        .map(str::to_string);
    seen.lock().expect("seen lock").push(SeenRequest {
        path: uri.path().to_string(),
        range: range.clone(),
        accept,
    });
    let data = numbered_payload(40);
    match range.as_deref() {
        Some("bytes=0-3") => Response::builder()
            .status(StatusCode::PARTIAL_CONTENT)
            .header("content-type", "audio/flac")
            .header("content-range", "bytes 0-3/40")
            .header("accept-ranges", "bytes")
            .header("etag", "\"remote-etag\"")
            .body(Body::from(data[0..=3].to_vec()))
            .expect("partial response"),
        Some(_) => Response::builder()
            .status(StatusCode::RANGE_NOT_SATISFIABLE)
            .header("content-range", "bytes */40")
            .body(Body::empty())
            .expect("range error response"),
        None => Response::builder()
            .status(StatusCode::OK)
            .header("content-type", "audio/flac")
            .header("content-length", "40")
            .header("accept-ranges", "bytes")
            .header("etag", "\"remote-etag\"")
            .body(Body::from(data))
            .expect("full response"),
    }
}

async fn start_remote() -> (SocketAddr, SeenLog, JoinHandle<()>) {
    let seen: SeenLog = Arc::new(Mutex::new(Vec::new()));
    let app = Router::new()
        .route("/remote.flac", get(remote_media))
        .with_state(Arc::clone(&seen));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
        .await
        .expect("bind remote");
    let addr = listener.local_addr().expect("remote addr");
    let handle = tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });
    (addr, seen, handle)
}

#[tokio::test]
async fn proxies_remote_url_streaming_headers_without_leaking_token() {
    let (remote_addr, seen, remote_handle) = start_remote().await;
    let remote_url = format!("http://{remote_addr}/remote.flac");

    let server = LocalMediaServer::loopback(0);
    server
        .add_proxy("remote.flac", remote_url.clone())
        .expect("register proxy");
    let server = server.start().await.expect("start server");
    let token = server.token().to_string();
    let url = server.base_url_for("remote.flac");
    let client = Client::new();

    // Full stream: response headers forwarded from upstream.
    let response = client
        .get(&url)
        .header("accept", "audio/*")
        .send()
        .await
        .expect("GET proxied");
    assert_eq!(response.status(), 200);
    assert_eq!(
        header(&response, "content-type"),
        Some("audio/flac".to_string())
    );
    assert_eq!(
        header(&response, "accept-ranges"),
        Some("bytes".to_string())
    );
    assert_eq!(
        header(&response, "etag"),
        Some("\"remote-etag\"".to_string())
    );
    assert_eq!(
        response.bytes().await.expect("proxied body").as_ref(),
        numbered_payload(40).as_slice()
    );

    // Range request is forwarded upstream and the 206 is relayed.
    let response = client
        .get(&url)
        .header("range", "bytes=0-3")
        .send()
        .await
        .expect("GET proxied range");
    assert_eq!(response.status(), 206);
    assert_eq!(
        header(&response, "content-range"),
        Some("bytes 0-3/40".to_string())
    );
    assert_eq!(
        response.bytes().await.expect("proxied range body").as_ref(),
        &[0, 1, 2, 3]
    );

    // Upstream 416 is relayed.
    let response = client
        .get(&url)
        .header("range", "bytes=999-1000")
        .send()
        .await
        .expect("GET proxied unsatisfiable");
    assert_eq!(response.status(), 416);

    let log = seen.lock().expect("seen lock").clone();
    assert_eq!(log.len(), 3);
    assert_eq!(log[0].path, "/remote.flac");
    assert_eq!(log[0].accept.as_deref(), Some("audio/*"));
    assert_eq!(log[0].range, None);
    assert_eq!(log[1].range.as_deref(), Some("bytes=0-3"));
    assert_eq!(log[2].range.as_deref(), Some("bytes=999-1000"));
    for entry in &log {
        assert!(
            !entry.path.contains(&token),
            "local bearer token must never reach the upstream URL: {}",
            entry.path
        );
    }

    server.stop().await.expect("stop server");
    remote_handle.abort();
}

#[tokio::test]
async fn proxy_to_unreachable_upstream_returns_bad_gateway() {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
        .await
        .expect("bind dead port");
    let dead_addr = listener.local_addr().expect("dead addr");
    drop(listener);

    let server = LocalMediaServer::loopback(0);
    server
        .add_proxy("dead.flac", format!("http://{dead_addr}/dead.flac"))
        .expect("register dead proxy");
    let server = server.start().await.expect("start server");
    let url = server.base_url_for("dead.flac");

    let response = Client::new()
        .get(&url)
        .send()
        .await
        .expect("GET dead proxy");
    assert_eq!(response.status(), 502);
    server.stop().await.expect("stop server");
}

#[tokio::test]
async fn stop_releases_the_listener() {
    let server = LocalMediaServer::loopback(0)
        .start()
        .await
        .expect("start server");
    let port = server.port();
    let token = server.token().to_string();
    server.stop().await.expect("stop server");

    let client = Client::builder()
        .timeout(Duration::from_millis(500))
        .build()
        .expect("client");
    let result = client
        .get(format!("http://127.0.0.1:{port}/{token}/missing.mp3"))
        .send()
        .await;
    assert!(result.is_err(), "listener must be closed after stop()");
}

#[tokio::test]
async fn bind_conflict_returns_server_error() {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
        .await
        .expect("hold port");
    let port = listener.local_addr().expect("held addr").port();

    let error = match LocalMediaServer::loopback(port).start().await {
        Ok(_) => panic!("second bind to an occupied port must fail"),
        Err(error) => error,
    };
    assert!(
        matches!(error, cast::CastError::Server(_)),
        "unexpected error: {error:?}"
    );
    drop(listener);
}

#[tokio::test]
async fn accepts_file_registered_after_start() {
    let dir = tempdir().expect("tempdir");
    let data = numbered_payload(32);
    let path = write_media(&dir, "late.ogg", &data);

    let server = LocalMediaServer::loopback(0)
        .start()
        .await
        .expect("start server");
    server
        .add_file("late.ogg", &path)
        .expect("register late file");
    let url = server.base_url_for("late.ogg");

    let response = Client::new().get(&url).send().await.expect("GET late file");
    assert_eq!(response.status(), 200);
    assert_eq!(
        header(&response, "content-type"),
        Some("audio/ogg".to_string())
    );
    assert_eq!(
        response.bytes().await.expect("late body").as_ref(),
        data.as_slice()
    );
    server.stop().await.expect("stop server");
}

fn header(response: &reqwest::Response, name: &str) -> Option<String> {
    response
        .headers()
        .get(name)
        .and_then(|value| value.to_str().ok())
        .map(str::to_string)
}
