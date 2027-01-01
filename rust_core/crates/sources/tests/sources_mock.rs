//! Mock-HTTP integration tests for the built-in JioSaavn / Monochrome / Qobuz sources.
//! Every request goes through the real `network::NetworkClient` into a local raw HTTP
//! responder on 127.0.0.1; no live network access is performed.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::{Arc, Mutex};

use core_models::{AudioCodec, CanonicalTrack, QualityProfile, SearchFilter, VpnMode};
use network::{NetworkClient, SplitRouter};
use plugin_traits::{MusicSource, SourceError};
use serde_json::{json, Value};
use sources::jiosaavn::{
    decrypt_jiosaavn_media_url, parse_jiosaavn_details, parse_jiosaavn_search, JioSaavnSource,
};
use sources::monochrome::{
    normalize_monochrome_servers, parse_flac_streaminfo, parse_monochrome_relay_search,
    parse_monochrome_search, validate_monochrome_session, MonochromeConfig, MonochromeSource,
};
use sources::qobuz::{
    fetch_qobuz_web_credentials, parse_qobuz_search, parse_qobuz_web_credentials,
    qobuz_login_with_password, qobuz_login_with_token, qobuz_sign_file_url, QobuzCredentials,
    QobuzSource, QobuzWebCreds,
};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

const JS_SEARCH: &str = include_str!("fixtures/jiosaavn/search.json");
const JS_DETAILS: &str = include_str!("fixtures/jiosaavn/details.json");
const MONO_SEARCH: &str = include_str!("fixtures/monochrome/search.json");
const MONO_RELAY_SEARCH: &str = include_str!("fixtures/monochrome/relay_search.json");
const FLAC_44100_16: &[u8] = include_bytes!("fixtures/monochrome/flac_44100_16.bin");
const FLAC_96000_24: &[u8] = include_bytes!("fixtures/monochrome/flac_96000_24.bin");
const QOBUZ_SEARCH: &str = include_str!("fixtures/qobuz/search.json");
const QOBUZ_FILE_URL: &str = include_str!("fixtures/qobuz/get_file_url.json");
const QOBUZ_FILE_URL_PREVIEW: &str = include_str!("fixtures/qobuz/get_file_url_preview.json");
const QOBUZ_FILE_URL_RESTRICTED: &str = include_str!("fixtures/qobuz/get_file_url_restricted.json");
const QOBUZ_FILE_URL_MP3: &str = include_str!("fixtures/qobuz/get_file_url_mp3.json");
const QOBUZ_LOGIN: &str = include_str!("fixtures/qobuz/login.json");
const QOBUZ_LOGIN_FREE: &str = include_str!("fixtures/qobuz/login_free.json");
const QOBUZ_USER_GET: &str = include_str!("fixtures/qobuz/user_get.json");
const QOBUZ_USER_GET_FREE: &str = include_str!("fixtures/qobuz/user_get_free.json");
const QOBUZ_USER_GET_ERROR: &str = include_str!("fixtures/qobuz/user_get_error.json");
const QOBUZ_WEB_CREDS_JS: &str = include_str!("fixtures/qobuz/web_creds.js");
const QOBUZ_WEB_INDEX: &str = include_str!("fixtures/qobuz/web_index.html");

const APP_ID: &str = "123456789";
const APP_SECRET: &str = "0123456789abcdef0123456789abcdef";
const PASSWORD_MD5: &str = "5ebe2294ecd0e0f08eab7690d2a6ee69";
const SESSION: &str = "1700000000.abcdefgh.abcdefgh";

#[derive(Debug, Clone)]
struct RecordedRequest {
    method: String,
    path: String,
    query: String,
    headers: HashMap<String, String>,
}

impl RecordedRequest {
    fn query_params(&self) -> HashMap<String, String> {
        url::form_urlencoded::parse(self.query.as_bytes())
            .into_owned()
            .collect()
    }

    fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .get(&name.to_ascii_lowercase())
            .map(String::as_str)
    }
}

#[derive(Debug, Clone)]
struct MockResponse {
    status: u16,
    headers: Vec<(String, String)>,
    body: Vec<u8>,
}

impl MockResponse {
    fn json(status: u16, body: impl Into<String>) -> Self {
        Self {
            status,
            headers: vec![("Content-Type".into(), "application/json".into())],
            body: body.into().into_bytes(),
        }
    }

    fn text(status: u16, content_type: &str, body: impl Into<String>) -> Self {
        Self {
            status,
            headers: vec![("Content-Type".into(), content_type.into())],
            body: body.into().into_bytes(),
        }
    }

    fn html(body: impl Into<String>) -> Self {
        Self::text(200, "text/html; charset=utf-8", body)
    }

    fn bytes(status: u16, body: Vec<u8>) -> Self {
        Self {
            status,
            headers: vec![("Content-Type".into(), "application/octet-stream".into())],
            body,
        }
    }

    fn with_header(mut self, name: &str, value: impl Into<String>) -> Self {
        self.headers.push((name.into(), value.into()));
        self
    }
}

struct MockServer {
    addr: SocketAddr,
    requests: Arc<Mutex<Vec<RecordedRequest>>>,
}

impl MockServer {
    async fn start<F>(handler: F) -> Self
    where
        F: Fn(&RecordedRequest, SocketAddr) -> MockResponse + Send + Sync + 'static,
    {
        let listener = TcpListener::bind("127.0.0.1:0")
            .await
            .expect("bind mock listener");
        let addr = listener.local_addr().expect("mock local_addr");
        let requests = Arc::new(Mutex::new(Vec::new()));
        let shared_requests = requests.clone();
        let handler = Arc::new(handler);
        tokio::spawn(async move {
            loop {
                let Ok((mut stream, _)) = listener.accept().await else {
                    break;
                };
                let handler = handler.clone();
                let requests = shared_requests.clone();
                tokio::spawn(async move {
                    let Some(request) = read_request(&mut stream).await else {
                        return;
                    };
                    requests
                        .lock()
                        .expect("requests mutex")
                        .push(request.clone());
                    let response = handler(&request, addr);
                    let _ = write_response(&mut stream, &response).await;
                });
            }
        });
        Self { addr, requests }
    }

    fn base_url(&self) -> String {
        format!("http://{}", self.addr)
    }

    fn requests(&self) -> Vec<RecordedRequest> {
        self.requests.lock().expect("requests mutex").clone()
    }
}

async fn read_request(stream: &mut TcpStream) -> Option<RecordedRequest> {
    let mut buffer = Vec::new();
    let mut chunk = [0u8; 2048];
    loop {
        let read = stream.read(&mut chunk).await.ok()?;
        if read == 0 {
            break;
        }
        buffer.extend_from_slice(&chunk[..read]);
        if buffer.windows(4).any(|window| window == b"\r\n\r\n") {
            break;
        }
        if buffer.len() > 64 * 1024 {
            break;
        }
    }
    if buffer.is_empty() {
        return None;
    }
    let text = String::from_utf8_lossy(&buffer);
    let head = text.split("\r\n\r\n").next().unwrap_or("");
    let mut lines = head.split("\r\n");
    let request_line = lines.next()?;
    let mut parts = request_line.split_whitespace();
    let method = parts.next()?.to_string();
    let target = parts.next()?.to_string();
    let (path, query) = match target.split_once('?') {
        Some((path, query)) => (path.to_string(), query.to_string()),
        None => (target, String::new()),
    };
    let mut headers = HashMap::new();
    for line in lines {
        if let Some((name, value)) = line.split_once(':') {
            headers.insert(name.trim().to_ascii_lowercase(), value.trim().to_string());
        }
    }
    Some(RecordedRequest {
        method,
        path,
        query,
        headers,
    })
}

async fn write_response(stream: &mut TcpStream, response: &MockResponse) -> std::io::Result<()> {
    let reason = match response.status {
        200 => "OK",
        206 => "Partial Content",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        500 => "Internal Server Error",
        _ => "Status",
    };
    let mut head = format!(
        "HTTP/1.1 {} {}\r\nContent-Length: {}\r\nConnection: close\r\n",
        response.status,
        reason,
        response.body.len()
    );
    for (name, value) in &response.headers {
        head.push_str(&format!("{name}: {value}\r\n"));
    }
    head.push_str("\r\n");
    stream.write_all(head.as_bytes()).await?;
    stream.write_all(&response.body).await?;
    stream.flush().await?;
    Ok(())
}

fn network_client() -> NetworkClient {
    NetworkClient::new(
        VpnMode::DirectOnly,
        None,
        SplitRouter::new(vec![], vec![]),
        "OmniMusic/test",
    )
    .expect("network client")
}

fn track_with_hint(key: &str, id: &str) -> CanonicalTrack {
    let mut track = CanonicalTrack::new("Test Track", vec!["Test Artist".into()]);
    track.source_hints.insert(key.into(), id.into());
    track
}

async fn resolve_with_cap(
    source: &impl MusicSource,
    hint_key: &str,
    hint_id: &str,
    cap: Option<u32>,
) -> Result<core_models::AudioStreamResult, SourceError> {
    let track = track_with_hint(hint_key, hint_id);
    source
        .resolve_stream(
            &track,
            &QualityProfile {
                prefer_lossless: false,
                max_bitrate_kbps: cap,
                allow_video_fallback: false,
            },
        )
        .await
}

fn qobuz_credentials() -> QobuzCredentials {
    QobuzCredentials {
        token: "token-placeholder".into(),
        email: Some("user@example.test".into()),
        app_id: APP_ID.into(),
        app_secret: APP_SECRET.into(),
    }
}

// ---------------------------------------------------------------------------------------------
// JioSaavn
// ---------------------------------------------------------------------------------------------

#[tokio::test]
async fn jiosaavn_mock_search_then_resolve_320() {
    let server = MockServer::start(|request, _| {
        let params = request.query_params();
        match params.get("__call").map(String::as_str) {
            Some("search.getResults") => MockResponse::json(200, JS_SEARCH),
            Some("song.getDetails") => MockResponse::json(200, JS_DETAILS),
            _ => MockResponse::json(404, "{}"),
        }
    })
    .await;
    let source = JioSaavnSource::with_base(network_client(), server.base_url());
    assert_eq!(source.source_id(), "jiosaavn");

    let tracks = source
        .search(
            "Arijit Singh",
            &SearchFilter {
                limit: 2,
                ..Default::default()
            },
        )
        .await
        .expect("jiosaavn search");
    assert_eq!(tracks.len(), 2);
    assert_eq!(tracks[0].title, "Tu Mil Jaaye (From \"KING\")");
    assert_eq!(tracks[0].source_hints["jiosaavn"], "QcfFd62t");

    let search_requests = server.requests();
    assert_eq!(search_requests.len(), 1);
    let search_req = &search_requests[0];
    assert_eq!(search_req.method, "GET");
    assert_eq!(search_req.path, "/api.php");
    let params = search_req.query_params();
    assert_eq!(
        params.get("__call").map(String::as_str),
        Some("search.getResults")
    );
    assert_eq!(params.get("q").map(String::as_str), Some("Arijit Singh"));
    assert_eq!(params.get("n").map(String::as_str), Some("2"));
    assert_eq!(params.get("_format").map(String::as_str), Some("json"));
    assert_eq!(params.get("api_version").map(String::as_str), Some("4"));
    assert_eq!(search_req.header("accept"), Some("application/json"));
    assert_eq!(
        search_req.header("referer"),
        Some("https://www.jiosaavn.com/")
    );
    assert!(search_req.header("user-agent").is_some());

    let stream = source
        .resolve_stream(&tracks[0], &QualityProfile::default())
        .await
        .expect("jiosaavn resolve");
    assert_eq!(stream.codec, AudioCodec::Aac);
    assert_eq!(stream.container, "mp4");
    assert_eq!(stream.bitrate_kbps, 320);
    assert_eq!(stream.sample_rate_hz, 44_100);
    assert_eq!(stream.bit_depth, None);
    assert!(stream.url_or_path.starts_with("https://aac.saavncdn.com/"));
    assert!(
        stream.url_or_path.ends_with("_320.mp4"),
        "{}",
        stream.url_or_path
    );
    assert_eq!(stream.source_id, "jiosaavn");
    assert!(!stream.is_lossless);
    assert!(stream.expires_at_ms.is_none());
    assert!(stream.sponsorblock_skip_ranges.is_empty());
    assert_eq!(
        stream.headers.get("Referer").map(String::as_str),
        Some("https://www.jiosaavn.com/")
    );
    assert!(stream.headers.contains_key("User-Agent"));

    let all = server.requests();
    let details_req = all
        .iter()
        .find(|request| {
            request.query_params().get("__call").map(String::as_str) == Some("song.getDetails")
        })
        .expect("details request");
    let details_params = details_req.query_params();
    assert_eq!(
        details_params.get("pids").map(String::as_str),
        Some("QcfFd62t")
    );
    assert_eq!(details_params.get("cc").map(String::as_str), Some("in"));
    assert_eq!(
        details_params.get("_handlers").map(String::as_str),
        Some("false")
    );
}

#[tokio::test]
async fn jiosaavn_quality_caps_and_unavailable_320_are_respected() {
    let mut details_160: Value = serde_json::from_str(JS_DETAILS).unwrap();
    details_160["QcfFd62t"]["more_info"]["320kbps"] = json!("false");
    let details_160 = details_160.to_string();
    let server = MockServer::start(move |request, _| {
        let params = request.query_params();
        if params.get("__call").map(String::as_str) == Some("song.getDetails") {
            match params.get("pids").map(String::as_str) {
                Some("QcfFd62t") => MockResponse::json(200, JS_DETAILS),
                Some("kbps160") => MockResponse::json(200, details_160.clone()),
                _ => MockResponse::json(200, "{}"),
            }
        } else {
            MockResponse::json(200, JS_SEARCH)
        }
    })
    .await;
    let source = JioSaavnSource::with_base(network_client(), server.base_url());

    // Available 320: highest quality below the cap, never above it.
    let stream = resolve_with_cap(&source, "jiosaavn", "QcfFd62t", None)
        .await
        .unwrap();
    assert_eq!(stream.bitrate_kbps, 320);
    assert!(stream.url_or_path.ends_with("_320.mp4"));
    let stream = resolve_with_cap(&source, "jiosaavn", "QcfFd62t", Some(320))
        .await
        .unwrap();
    assert_eq!(stream.bitrate_kbps, 320);
    assert!(stream.url_or_path.ends_with("_320.mp4"));
    let stream = resolve_with_cap(&source, "jiosaavn", "QcfFd62t", Some(128))
        .await
        .unwrap();
    assert_eq!(stream.bitrate_kbps, 96);
    assert!(stream.url_or_path.ends_with("_96.mp4"));
    let stream = resolve_with_cap(&source, "jiosaavn", "QcfFd62t", Some(96))
        .await
        .unwrap();
    assert_eq!(stream.bitrate_kbps, 96);
    assert!(stream.url_or_path.ends_with("_96.mp4"));
    let err = resolve_with_cap(&source, "jiosaavn", "QcfFd62t", Some(64))
        .await
        .unwrap_err();
    assert!(
        matches!(&err, SourceError::Unsupported(m) if m.contains("96") && m.contains("64")),
        "{err}"
    );

    // Track without 320: must never request 320 even when the cap allows it.
    let stream = resolve_with_cap(&source, "jiosaavn", "kbps160", None)
        .await
        .unwrap();
    assert_eq!(stream.bitrate_kbps, 160);
    assert!(stream.url_or_path.ends_with("_160.mp4"));
    let stream = resolve_with_cap(&source, "jiosaavn", "kbps160", Some(320))
        .await
        .unwrap();
    assert_eq!(stream.bitrate_kbps, 160);
    assert!(stream.url_or_path.ends_with("_160.mp4"));
    let stream = resolve_with_cap(&source, "jiosaavn", "kbps160", Some(128))
        .await
        .unwrap();
    assert_eq!(stream.bitrate_kbps, 96);
    assert!(stream.url_or_path.ends_with("_96.mp4"));
    let stream = resolve_with_cap(&source, "jiosaavn", "kbps160", Some(96))
        .await
        .unwrap();
    assert_eq!(stream.bitrate_kbps, 96);
    assert!(stream.url_or_path.ends_with("_96.mp4"));
    let err = resolve_with_cap(&source, "jiosaavn", "kbps160", Some(64))
        .await
        .unwrap_err();
    assert!(matches!(err, SourceError::Unsupported(_)), "{err}");
}

#[tokio::test]
async fn jiosaavn_search_limit_is_clamped() {
    let server = MockServer::start(|_, _| MockResponse::json(200, JS_SEARCH)).await;
    let source = JioSaavnSource::with_base(network_client(), server.base_url());
    source
        .search(
            "Arijit Singh",
            &SearchFilter {
                limit: 500,
                ..Default::default()
            },
        )
        .await
        .unwrap();
    let high = server
        .requests()
        .into_iter()
        .next_back()
        .unwrap()
        .query_params();
    assert_eq!(high.get("n").map(String::as_str), Some("100"));
    source
        .search("Arijit Singh", &SearchFilter::default())
        .await
        .unwrap();
    let default_limit = server
        .requests()
        .into_iter()
        .next_back()
        .unwrap()
        .query_params();
    assert_eq!(default_limit.get("n").map(String::as_str), Some("20"));
}

#[tokio::test]
async fn jiosaavn_resolve_without_hint_is_unsupported() {
    let source = JioSaavnSource::new(network_client());
    let track = CanonicalTrack::new("No hint", vec!["Artist".into()]);
    let err = source
        .resolve_stream(&track, &QualityProfile::default())
        .await
        .unwrap_err();
    assert!(matches!(err, SourceError::Unsupported(_)), "{err}");
}

// ---------------------------------------------------------------------------------------------
// Monochrome
// ---------------------------------------------------------------------------------------------

#[tokio::test]
async fn monochrome_mock_streamer_search_and_session_resolve() {
    let server = MockServer::start(|request, _| match request.path.as_str() {
        "/search/tracks" => MockResponse::json(200, MONO_SEARCH),
        "/track/155143832910958592" => MockResponse::bytes(200, FLAC_44100_16.to_vec()),
        _ => MockResponse::json(404, "{}"),
    })
    .await;
    let source = MonochromeSource::new(
        network_client(),
        MonochromeConfig::new(server.base_url()).with_session(SESSION),
    );
    assert_eq!(source.source_id(), "monochrome");

    let tracks = source
        .search(
            "Daft Punk Around the World",
            &SearchFilter {
                limit: 2,
                ..Default::default()
            },
        )
        .await
        .expect("monochrome search");
    assert_eq!(tracks.len(), 2);
    assert_eq!(tracks[0].title, "Around the World");
    assert_eq!(tracks[0].source_hints["monochrome"], "155143832910958592");

    let search_req = &server.requests()[0];
    assert_eq!(search_req.path, "/search/tracks");
    let params = search_req.query_params();
    assert_eq!(
        params.get("q").map(String::as_str),
        Some("Daft Punk Around the World")
    );
    assert_eq!(params.get("limit").map(String::as_str), Some("2"));
    assert_eq!(search_req.header("accept"), Some("application/json"));
    assert!(search_req.header("user-agent").is_some());

    let stream = source
        .resolve_stream(&tracks[0], &QualityProfile::default())
        .await
        .expect("monochrome resolve");
    assert_eq!(stream.codec, AudioCodec::Flac);
    assert_eq!(stream.container, "flac");
    assert_eq!(stream.bitrate_kbps, 1411);
    assert_eq!(stream.sample_rate_hz, 44_100);
    assert_eq!(stream.bit_depth, Some(16));
    assert!(stream.is_lossless);
    assert_eq!(stream.source_id, "monochrome");
    assert!(stream.expires_at_ms.is_some());
    assert!(stream.expires_at_ms.unwrap() > core_models::now_ms());
    assert!(stream.sponsorblock_skip_ranges.is_empty());
    assert!(stream.headers.contains_key("User-Agent"));
    assert_eq!(
        stream.url_or_path,
        format!("{}/track/155143832910958592?s={SESSION}", server.base_url())
    );

    let resolve_req = server
        .requests()
        .into_iter()
        .find(|request| request.path == "/track/155143832910958592")
        .expect("streamer resolve request");
    assert_eq!(resolve_req.header("range"), Some("bytes=0-41"));
    let params = resolve_req.query_params();
    assert_eq!(params.get("s").map(String::as_str), Some(SESSION));
}

#[tokio::test]
async fn monochrome_streamer_requires_session_error_is_explicit() {
    let server =
        MockServer::start(|_, _| MockResponse::json(401, r#"{"error":"SESSION_REQUIRED"}"#)).await;
    let source = MonochromeSource::new(network_client(), MonochromeConfig::new(server.base_url()));
    let track = track_with_hint("monochrome", "155143832910958592");
    let err = source
        .resolve_stream(&track, &QualityProfile::default())
        .await
        .unwrap_err();
    match err {
        SourceError::Unsupported(message) => assert_eq!(
            message,
            "Monochrome: нужна сессия (токен из браузера) или свой relay-сервер"
        ),
        other => panic!("expected Unsupported, got {other:?}"),
    }
    assert!(
        server.requests().is_empty(),
        "no network call allowed without session or relays"
    );
}

#[tokio::test]
async fn monochrome_relay_only_skips_streamer_and_requires_base_path_prefix() {
    let relay = MockServer::start(|request, addr| match request.path.as_str() {
        "/api/s/relay-9" => MockResponse::bytes(200, FLAC_44100_16.to_vec()).with_header(
            "X-Relay-Stream",
            format!("http://{addr}/api/stream/relay-9.flac"),
        ),
        "/api/s/bad-link" => MockResponse::bytes(200, FLAC_44100_16.to_vec())
            .with_header("X-Relay-Stream", format!("http://{addr}/other/stream.flac")),
        _ => MockResponse::json(404, "{}"),
    })
    .await;
    let streamer = MockServer::start(|_, _| MockResponse::bytes(200, FLAC_44100_16.to_vec())).await;
    let config = MonochromeConfig::new(streamer.base_url())
        .with_relay_servers(vec![format!("{}/api", relay.base_url())]);
    let source = MonochromeSource::new(network_client(), config);

    let track = track_with_hint("monochrome", "relay-9");
    let stream = source
        .resolve_stream(&track, &QualityProfile::default())
        .await
        .expect("relay-only resolve");
    assert_eq!(
        stream.url_or_path,
        format!("http://{}/api/stream/relay-9.flac", relay.addr)
    );
    assert!(
        streamer.requests().is_empty(),
        "streamer must be skipped without session"
    );

    let bad_track = track_with_hint("monochrome", "bad-link");
    let err = source
        .resolve_stream(&bad_track, &QualityProfile::default())
        .await
        .unwrap_err();
    assert!(matches!(err, SourceError::Network(_)), "{err}");
    assert!(streamer.requests().is_empty());
}

#[tokio::test]
async fn monochrome_relay_fallback_and_relay_search() {
    let relay = MockServer::start(|request, addr| match request.path.as_str() {
        "/s/155143832910958592" => {
            let params = request.query_params();
            if params.get("q").map(String::as_str) != Some("flac")
                || request.header("x-relay-client") != Some("relay/2")
                || request.header("range") != Some("bytes=0-41")
            {
                return MockResponse::json(400, "{}");
            }
            MockResponse::bytes(200, FLAC_96000_24.to_vec()).with_header(
                "X-Relay-Stream",
                format!("http://{addr}/stream/155143832910958592.flac"),
            )
        }
        "/search" => MockResponse::json(200, MONO_RELAY_SEARCH),
        _ => MockResponse::json(404, "{}"),
    })
    .await;
    let streamer = MockServer::start(|request, _| match request.path.as_str() {
        "/track/155143832910958592" => MockResponse::json(401, r#"{"error":"SESSION_REQUIRED"}"#),
        "/search/tracks" => MockResponse::json(500, r#"{"error":"down"}"#),
        _ => MockResponse::json(404, "{}"),
    })
    .await;
    let config = MonochromeConfig::new(streamer.base_url())
        .with_session(SESSION)
        .with_relay_servers(vec![relay.base_url()]);
    let source = MonochromeSource::new(network_client(), config);

    let track = track_with_hint("monochrome", "155143832910958592");
    let stream = source
        .resolve_stream(&track, &QualityProfile::default())
        .await
        .expect("relay resolve");
    assert_eq!(stream.codec, AudioCodec::Flac);
    assert_eq!(stream.container, "flac");
    assert_eq!(stream.sample_rate_hz, 96_000);
    assert_eq!(stream.bit_depth, Some(24));
    assert_eq!(stream.bitrate_kbps, 1411);
    assert!(stream.is_lossless);
    assert_eq!(stream.source_id, "monochrome");
    assert_eq!(
        stream.url_or_path,
        format!("http://{}/stream/155143832910958592.flac", relay.addr)
    );
    assert!(stream.headers.contains_key("User-Agent"));
    assert_eq!(
        stream.headers.get("X-Relay-Client").map(String::as_str),
        Some("relay/2")
    );

    let relay_resolve = relay
        .requests()
        .into_iter()
        .find(|request| request.path == "/s/155143832910958592")
        .expect("relay resolve request");
    assert_eq!(relay_resolve.header("range"), Some("bytes=0-41"));
    assert_eq!(relay_resolve.header("x-relay-client"), Some("relay/2"));

    let tracks = source
        .search(
            "Daft Punk",
            &SearchFilter {
                limit: 1,
                ..Default::default()
            },
        )
        .await
        .expect("relay search fallback");
    assert_eq!(tracks.len(), 1);
    assert_eq!(tracks[0].title, "Around the World");
    assert_eq!(tracks[0].source_hints["monochrome"], "relay-1");

    let relay_search = relay
        .requests()
        .into_iter()
        .find(|request| request.path == "/search")
        .expect("relay search request");
    let params = relay_search.query_params();
    assert_eq!(params.get("q").map(String::as_str), Some("Daft Punk"));
    assert_eq!(params.get("n").map(String::as_str), Some("1"));
    assert_eq!(relay_search.header("x-relay-client"), Some("relay/2"));
    assert_eq!(relay_search.header("accept"), Some("application/json"));
}

#[tokio::test]
async fn monochrome_relay_rejects_foreign_stream_link_and_never_leaks_session() {
    let relay = MockServer::start(|_, _| {
        MockResponse::bytes(200, FLAC_44100_16.to_vec())
            .with_header("X-Relay-Stream", "https://evil.example/stream.flac")
    })
    .await;
    let streamer =
        MockServer::start(|_, _| MockResponse::json(401, r#"{"error":"SESSION_REQUIRED"}"#)).await;
    let session = "1700000000.secretsecret.aaaabbbb";
    let config = MonochromeConfig::new(streamer.base_url())
        .with_session(session)
        .with_relay_servers(vec![relay.base_url()]);
    let source = MonochromeSource::new(network_client(), config);
    let track = track_with_hint("monochrome", "track-1");
    let err = source
        .resolve_stream(&track, &QualityProfile::default())
        .await
        .unwrap_err();
    let message = err.to_string();
    assert!(!message.contains("secretsecret"), "{message}");
    assert!(!message.contains("1700000000"), "{message}");
    assert!(matches!(err, SourceError::Network(_)), "{err}");
}

// ---------------------------------------------------------------------------------------------
// Qobuz
// ---------------------------------------------------------------------------------------------

fn qobuz_web_routes(request: &RecordedRequest) -> Option<MockResponse> {
    match request.path.as_str() {
        "/" => Some(MockResponse::html(QOBUZ_WEB_INDEX)),
        "/resources/app.js" => Some(MockResponse::text(
            200,
            "application/javascript",
            QOBUZ_WEB_CREDS_JS,
        )),
        _ => None,
    }
}

#[tokio::test]
async fn qobuz_login_password_success_hashes_password_and_returns_credentials() {
    let server = MockServer::start(|request, _| {
        if let Some(response) = qobuz_web_routes(request) {
            return response;
        }
        match request.path.as_str() {
            "/api.json/0.2/user/login" => MockResponse::json(200, QOBUZ_LOGIN),
            _ => MockResponse::json(404, "{}"),
        }
    })
    .await;
    let client = network_client();
    let base = server.base_url();
    let creds = qobuz_login_with_password(&client, &base, &base, " user@example.test ", "secret")
        .await
        .expect("password login");
    assert_eq!(creds.token, "token-placeholder");
    assert_eq!(creds.email.as_deref(), Some("user@example.test"));
    assert_eq!(creds.app_id, APP_ID);
    assert_eq!(creds.app_secret, APP_SECRET);

    let requests = server.requests();
    assert!(requests
        .iter()
        .any(|request| request.path == "/resources/app.js"));
    let login = requests
        .iter()
        .find(|request| request.path == "/api.json/0.2/user/login")
        .expect("login request");
    let params = login.query_params();
    assert_eq!(
        params.get("email").map(String::as_str),
        Some("user@example.test")
    );
    assert_eq!(
        params.get("password").map(String::as_str),
        Some(PASSWORD_MD5)
    );
    assert_eq!(params.get("app_id").map(String::as_str), Some(APP_ID));
    assert!(
        !login.query.contains("secret\""),
        "raw password must not be sent"
    );
    assert_eq!(login.header("x-app-id"), Some(APP_ID));
    assert_eq!(login.header("accept"), Some("application/json"));
    assert!(login.header("user-agent").is_some());
}

#[tokio::test]
async fn qobuz_login_password_invalid_and_free() {
    let invalid_server = MockServer::start(|request, _| {
        if let Some(response) = qobuz_web_routes(request) {
            return response;
        }
        match request.path.as_str() {
            "/api.json/0.2/user/login" => MockResponse::json(401, r#"{"message":"bad"}"#),
            _ => MockResponse::json(404, "{}"),
        }
    })
    .await;
    let client = network_client();
    let base = invalid_server.base_url();
    let err = qobuz_login_with_password(&client, &base, &base, "user@example.test", "wrong")
        .await
        .unwrap_err();
    assert!(
        matches!(&err, SourceError::Unsupported(m) if m == "Qobuz: неверный email или пароль"),
        "{err}"
    );

    let free_server = MockServer::start(|request, _| {
        if let Some(response) = qobuz_web_routes(request) {
            return response;
        }
        match request.path.as_str() {
            "/api.json/0.2/user/login" => MockResponse::json(200, QOBUZ_LOGIN_FREE),
            _ => MockResponse::json(404, "{}"),
        }
    })
    .await;
    let free_base = free_server.base_url();
    let err = qobuz_login_with_password(
        &client,
        &free_base,
        &free_base,
        "free@example.test",
        "secret",
    )
    .await
    .unwrap_err();
    assert!(
        matches!(&err, SourceError::Unsupported(m) if m.contains("аккаунт без подписки")),
        "{err}"
    );
}

#[tokio::test]
async fn qobuz_login_token_success_and_wrapped_response() {
    let server = MockServer::start(|request, _| {
        if let Some(response) = qobuz_web_routes(request) {
            return response;
        }
        match request.path.as_str() {
            "/api.json/0.2/user/get" => MockResponse::json(200, QOBUZ_USER_GET),
            _ => MockResponse::json(404, "{}"),
        }
    })
    .await;
    let client = network_client();
    let base = server.base_url();
    let creds = qobuz_login_with_token(&client, &base, &base, "  token-placeholder  ")
        .await
        .expect("token login");
    assert_eq!(creds.token, "token-placeholder");
    assert_eq!(creds.email.as_deref(), Some("user@example.test"));
    assert_eq!(creds.app_id, APP_ID);
    assert_eq!(creds.app_secret, APP_SECRET);

    let user_get = server
        .requests()
        .into_iter()
        .find(|request| request.path == "/api.json/0.2/user/get")
        .expect("user/get request");
    assert_eq!(user_get.header("x-app-id"), Some(APP_ID));
    assert_eq!(
        user_get.header("x-user-auth-token"),
        Some("token-placeholder")
    );
    assert_eq!(user_get.header("accept"), Some("application/json"));
    assert_eq!(
        user_get.query_params().get("app_id").map(String::as_str),
        Some(APP_ID)
    );
}

#[tokio::test]
async fn qobuz_login_token_free_and_invalid() {
    let client = network_client();
    let invalid_format = qobuz_login_with_token(
        &client,
        "http://127.0.0.1:1",
        "http://127.0.0.1:1",
        "bad token",
    )
    .await
    .unwrap_err();
    assert!(
        matches!(&invalid_format, SourceError::Unsupported(m) if m == "Qobuz: токен недействителен или истёк"),
        "{invalid_format}"
    );

    let free_server = MockServer::start(|request, _| {
        if let Some(response) = qobuz_web_routes(request) {
            return response;
        }
        match request.path.as_str() {
            "/api.json/0.2/user/get" => MockResponse::json(200, QOBUZ_USER_GET_FREE),
            _ => MockResponse::json(404, "{}"),
        }
    })
    .await;
    let free_base = free_server.base_url();
    let err = qobuz_login_with_token(&client, &free_base, &free_base, "token-placeholder")
        .await
        .unwrap_err();
    assert!(
        matches!(&err, SourceError::Unsupported(m) if m.contains("аккаунт без подписки")),
        "{err}"
    );

    let invalid_server = MockServer::start(|request, _| {
        if let Some(response) = qobuz_web_routes(request) {
            return response;
        }
        match request.path.as_str() {
            "/api.json/0.2/user/get" => MockResponse::json(401, r#"{"message":"expired"}"#),
            _ => MockResponse::json(404, "{}"),
        }
    })
    .await;
    let invalid_base = invalid_server.base_url();
    let err = qobuz_login_with_token(&client, &invalid_base, &invalid_base, "token-placeholder")
        .await
        .unwrap_err();
    assert!(
        matches!(&err, SourceError::Unsupported(m) if m == "Qobuz: токен недействителен или истёк"),
        "{err}"
    );

    // A 200 response carrying an error envelope must be rejected, never classified as a free account.
    let envelope_server = MockServer::start(|request, _| {
        if let Some(response) = qobuz_web_routes(request) {
            return response;
        }
        match request.path.as_str() {
            "/api.json/0.2/user/get" => MockResponse::json(200, QOBUZ_USER_GET_ERROR),
            _ => MockResponse::json(404, "{}"),
        }
    })
    .await;
    let envelope_base = envelope_server.base_url();
    let err = qobuz_login_with_token(&client, &envelope_base, &envelope_base, "token-placeholder")
        .await
        .unwrap_err();
    assert!(
        matches!(&err, SourceError::Unsupported(m) if m.contains("токен отклонён")),
        "{err}"
    );
    assert!(!err.to_string().contains("подписки"), "{err}");
}

#[tokio::test]
async fn qobuz_fetch_web_credentials_supports_script_src_and_reports_missing() {
    let script_src_server = MockServer::start(|request, _| match request.path.as_str() {
        "/" => MockResponse::html(
            r#"<html><head><script src="/assets/player.js"></script></head></html>"#,
        ),
        "/assets/player.js" => {
            MockResponse::text(200, "application/javascript", QOBUZ_WEB_CREDS_JS)
        }
        _ => MockResponse::json(404, "{}"),
    })
    .await;
    let client = network_client();
    let creds = fetch_qobuz_web_credentials(&client, &script_src_server.base_url())
        .await
        .expect("script src credentials");
    assert_eq!(creds.app_id, APP_ID);
    assert_eq!(creds.app_secret, APP_SECRET);

    let missing_server = MockServer::start(|request, _| match request.path.as_str() {
        "/" => MockResponse::html(r#"<html><script src="/assets/app.js"></script></html>"#),
        "/assets/app.js" => MockResponse::text(200, "application/javascript", "var x = 1;"),
        _ => MockResponse::json(404, "{}"),
    })
    .await;
    let err = fetch_qobuz_web_credentials(&client, &missing_server.base_url())
        .await
        .unwrap_err();
    assert!(
        matches!(&err, SourceError::Unsupported(m) if m.contains("web-credentials")),
        "{err}"
    );
}

#[tokio::test]
async fn qobuz_mock_search_and_signed_resolve_flac() {
    let server = MockServer::start(|request, _| match request.path.as_str() {
        "/api.json/0.2/catalog/search" => MockResponse::json(200, QOBUZ_SEARCH),
        "/api.json/0.2/track/getFileUrl" => {
            let params = request.query_params();
            let ts = params
                .get("request_ts")
                .and_then(|value| value.parse::<i64>().ok());
            let track_id = params
                .get("track_id")
                .and_then(|value| value.parse::<i64>().ok());
            let format_id = params
                .get("format_id")
                .and_then(|value| value.parse::<u32>().ok());
            let sig = params.get("request_sig").map(String::as_str);
            let expected = match (ts, track_id, format_id) {
                (Some(ts), Some(track_id), Some(format_id)) => {
                    Some(qobuz_sign_file_url(ts, track_id, format_id, APP_SECRET))
                }
                _ => None,
            };
            if expected.as_deref() != sig
                || params.get("app_id").map(String::as_str) != Some(APP_ID)
                || params.get("intent").map(String::as_str) != Some("stream")
            {
                return MockResponse::json(400, r#"{"message":"invalid request_sig"}"#);
            }
            MockResponse::json(200, QOBUZ_FILE_URL)
        }
        _ => MockResponse::json(404, "{}"),
    })
    .await;
    let source = QobuzSource::new(network_client(), server.base_url(), qobuz_credentials());
    assert_eq!(source.source_id(), "qobuz");

    let tracks = source
        .search(
            "Daft Punk",
            &SearchFilter {
                limit: 2,
                ..Default::default()
            },
        )
        .await
        .expect("qobuz search");
    assert_eq!(tracks.len(), 1);
    assert_eq!(tracks[0].title, "Around the World");
    assert_eq!(tracks[0].source_hints["qobuz"], "123456789");

    let stream = source
        .resolve_stream(&tracks[0], &QualityProfile::default())
        .await
        .expect("qobuz resolve");
    assert_eq!(stream.codec, AudioCodec::Flac);
    assert_eq!(stream.container, "flac");
    assert_eq!(stream.bit_depth, Some(24));
    assert_eq!(stream.sample_rate_hz, 96_000);
    assert_eq!(stream.bitrate_kbps, 4608);
    assert!(stream.is_lossless);
    assert_eq!(stream.source_id, "qobuz");
    assert_eq!(
        stream.url_or_path,
        "https://cdns-preview.h.qobuz.com/stream/abc123.flac"
    );
    assert!(stream.headers.contains_key("User-Agent"));
    assert!(stream.expires_at_ms.is_some());
    assert!(stream.expires_at_ms.unwrap() > core_models::now_ms());
    assert!(stream.sponsorblock_skip_ranges.is_empty());

    let requests = server.requests();
    let search = requests
        .iter()
        .find(|request| request.path == "/api.json/0.2/catalog/search")
        .expect("search request");
    let search_params = search.query_params();
    assert_eq!(
        search_params.get("query").map(String::as_str),
        Some("Daft Punk")
    );
    assert_eq!(
        search_params.get("type").map(String::as_str),
        Some("tracks")
    );
    assert_eq!(search_params.get("limit").map(String::as_str), Some("2"));
    assert_eq!(
        search_params.get("app_id").map(String::as_str),
        Some(APP_ID)
    );
    assert_eq!(search.header("x-app-id"), Some(APP_ID));
    assert_eq!(
        search.header("x-user-auth-token"),
        Some("token-placeholder")
    );

    let get_file = requests
        .iter()
        .find(|request| request.path == "/api.json/0.2/track/getFileUrl")
        .expect("getFileUrl request");
    let params = get_file.query_params();
    assert_eq!(
        params.get("track_id").map(String::as_str),
        Some("123456789")
    );
    assert_eq!(params.get("format_id").map(String::as_str), Some("27"));
    assert_eq!(params.get("app_id").map(String::as_str), Some(APP_ID));
    assert_eq!(params.get("intent").map(String::as_str), Some("stream"));
    assert_eq!(
        get_file.header("x-user-auth-token"),
        Some("token-placeholder")
    );
    let ts = params.get("request_ts").unwrap().parse::<i64>().unwrap();
    assert_eq!(
        params.get("request_sig").map(String::as_str),
        Some(qobuz_sign_file_url(ts, 123_456_789, 27, APP_SECRET).as_str())
    );
}

#[tokio::test]
async fn qobuz_resolve_retries_next_format_on_http_error() {
    let fallback_body = json!({
        "url": "https://cdns-preview.h.qobuz.com/stream/format7.flac",
        "format_id": 7,
        "bit_depth": 24,
        "sampling_rate": 96.0,
        "sample": false,
        "restrictions": []
    })
    .to_string();
    let server = MockServer::start(move |request, _| match request.path.as_str() {
        "/api.json/0.2/track/getFileUrl" => {
            let params = request.query_params();
            match params.get("format_id").map(String::as_str) {
                Some("27") => MockResponse::json(400, r#"{"message":"invalid format"}"#),
                Some("7") => MockResponse::json(200, fallback_body.clone()),
                _ => MockResponse::json(400, r#"{"message":"invalid format"}"#),
            }
        }
        _ => MockResponse::json(404, "{}"),
    })
    .await;
    let source = QobuzSource::new(network_client(), server.base_url(), qobuz_credentials());
    let track = track_with_hint("qobuz", "123456789");
    let stream = source
        .resolve_stream(&track, &QualityProfile::default())
        .await
        .expect("fallback format");
    assert_eq!(stream.codec, AudioCodec::Flac);
    assert_eq!(
        stream.url_or_path,
        "https://cdns-preview.h.qobuz.com/stream/format7.flac"
    );
    assert_eq!(stream.bit_depth, Some(24));
    assert_eq!(stream.sample_rate_hz, 96_000);
    let formats: Vec<String> = server
        .requests()
        .into_iter()
        .filter(|request| request.path == "/api.json/0.2/track/getFileUrl")
        .filter_map(|request| request.query_params().get("format_id").cloned())
        .collect();
    assert_eq!(formats, vec!["27".to_string(), "7".to_string()]);
}

#[tokio::test]
async fn qobuz_lossy_cap_rejects_320_above_cap_and_allows_at_cap() {
    let server = MockServer::start(|request, _| {
        if request.path == "/api.json/0.2/track/getFileUrl" {
            MockResponse::json(200, QOBUZ_FILE_URL_MP3)
        } else {
            MockResponse::json(404, "{}")
        }
    })
    .await;
    let source = QobuzSource::new(network_client(), server.base_url(), qobuz_credentials());
    let track = track_with_hint("qobuz", "123456789");

    let capped = QualityProfile {
        prefer_lossless: false,
        max_bitrate_kbps: Some(192),
        allow_video_fallback: true,
    };
    let err = source.resolve_stream(&track, &capped).await.unwrap_err();
    assert!(
        matches!(&err, SourceError::Unsupported(m) if m.contains("320") && m.contains("192")),
        "{err}"
    );
    assert_eq!(
        server
            .requests()
            .iter()
            .filter(|request| request.path == "/api.json/0.2/track/getFileUrl")
            .count(),
        1,
        "lossy cap rejection must not retry other formats"
    );

    let exact_cap = QualityProfile {
        prefer_lossless: false,
        max_bitrate_kbps: Some(320),
        allow_video_fallback: true,
    };
    let stream = source
        .resolve_stream(&track, &exact_cap)
        .await
        .expect("320 kbps mp3 allowed at exact cap");
    assert_eq!(stream.codec, AudioCodec::Mp3);
    assert_eq!(stream.bitrate_kbps, 320);
}

#[tokio::test]
async fn qobuz_lossless_cap_skips_higher_formats_and_rejects_below_1411() {
    let format7 = json!({
        "url": "https://cdns-preview.h.qobuz.com/stream/format7.flac",
        "format_id": 7,
        "bit_depth": 24,
        "sampling_rate": 96.0,
        "sample": false,
        "restrictions": []
    })
    .to_string();
    let format6 = json!({
        "url": "https://cdns-preview.h.qobuz.com/stream/format6.flac",
        "format_id": 6,
        "bit_depth": 16,
        "sampling_rate": 44.1,
        "sample": false,
        "restrictions": []
    })
    .to_string();
    let server = MockServer::start(move |request, _| {
        if request.path != "/api.json/0.2/track/getFileUrl" {
            return MockResponse::json(404, "{}");
        }
        let params = request.query_params();
        match params.get("format_id").map(String::as_str) {
            Some("27") => MockResponse::json(200, QOBUZ_FILE_URL),
            Some("7") => MockResponse::json(200, format7.clone()),
            Some("6") => MockResponse::json(200, format6.clone()),
            _ => MockResponse::json(400, r#"{"message":"invalid format"}"#),
        }
    })
    .await;
    let source = QobuzSource::new(network_client(), server.base_url(), qobuz_credentials());
    let track = track_with_hint("qobuz", "123456789");

    // Cap 2000: 4608 (fmt27) and 2304 (fmt7) exceed the cap, fmt6 (1411) fits.
    let cap_2000 = QualityProfile {
        prefer_lossless: true,
        max_bitrate_kbps: Some(2000),
        allow_video_fallback: false,
    };
    let stream = source
        .resolve_stream(&track, &cap_2000)
        .await
        .expect("lower lossless format selected under cap");
    assert_eq!(stream.codec, AudioCodec::Flac);
    assert_eq!(stream.bitrate_kbps, 1411);
    assert_eq!(stream.bit_depth, Some(16));
    assert_eq!(stream.sample_rate_hz, 44_100);
    assert_eq!(
        stream.url_or_path,
        "https://cdns-preview.h.qobuz.com/stream/format6.flac"
    );
    let attempts: Vec<String> = server
        .requests()
        .into_iter()
        .filter(|request| request.path == "/api.json/0.2/track/getFileUrl")
        .filter_map(|request| request.query_params().get("format_id").cloned())
        .collect();
    assert_eq!(attempts, vec!["27", "7", "6"]);

    // Cap below the lowest lossless bitrate (1411): every format exceeds it.
    let cap_1000 = QualityProfile {
        prefer_lossless: true,
        max_bitrate_kbps: Some(1000),
        allow_video_fallback: false,
    };
    let before = server
        .requests()
        .iter()
        .filter(|request| request.path == "/api.json/0.2/track/getFileUrl")
        .count();
    let err = source.resolve_stream(&track, &cap_1000).await.unwrap_err();
    assert!(
        matches!(&err, SourceError::Unsupported(m) if m.contains("FLAC") && m.contains("1411") && m.contains("1000")),
        "{err}"
    );
    let after = server
        .requests()
        .iter()
        .filter(|request| request.path == "/api.json/0.2/track/getFileUrl")
        .count();
    assert_eq!(after - before, 3, "all lossless formats exceeded the cap");
}

#[tokio::test]
async fn debug_output_redacts_monochrome_and_qobuz_secrets() {
    let config = MonochromeConfig::new("https://tracks.monochrome.st")
        .with_session("1700000000.sessionsecret.aaaabbbb")
        .with_relay_servers(vec!["https://relay.example".into()]);
    let mono = MonochromeSource::new(network_client(), config);
    let rendered = format!("{mono:?}");
    assert!(rendered.contains("MonochromeSource"));
    assert!(rendered.contains("<redacted>"));
    assert!(!rendered.contains("sessionsecret"));
    assert!(!rendered.contains("1700000000"));

    let qobuz = QobuzSource::new(
        network_client(),
        "https://www.qobuz.com",
        QobuzCredentials {
            token: "qobuz-secret-token".into(),
            email: Some("private@example.test".into()),
            app_id: APP_ID.into(),
            app_secret: "secret-app-secret-value".into(),
        },
    );
    let rendered = format!("{qobuz:?}");
    assert!(rendered.contains("QobuzSource"));
    assert!(rendered.contains("<redacted>"));
    assert!(!rendered.contains("qobuz-secret-token"));
    assert!(!rendered.contains("secret-app-secret-value"));
    assert!(!rendered.contains("private@example.test"));

    let web = QobuzWebCreds {
        app_id: APP_ID.into(),
        app_secret: "secret-app-secret-value".into(),
    };
    let rendered = format!("{web:?}");
    assert!(!rendered.contains("secret-app-secret-value"));
}

#[tokio::test]
async fn qobuz_resolve_preview_and_restrictions_are_fatal_without_retry() {
    let preview_server = MockServer::start(|request, _| {
        if request.path == "/api.json/0.2/track/getFileUrl" {
            MockResponse::json(200, QOBUZ_FILE_URL_PREVIEW)
        } else {
            MockResponse::json(404, "{}")
        }
    })
    .await;
    let source = QobuzSource::new(
        network_client(),
        preview_server.base_url(),
        qobuz_credentials(),
    );
    let track = track_with_hint("qobuz", "123456789");
    let err = source
        .resolve_stream(&track, &QualityProfile::default())
        .await
        .unwrap_err();
    assert!(
        matches!(&err, SourceError::Unsupported(m) if m.contains("preview")),
        "{err}"
    );
    assert_eq!(
        preview_server
            .requests()
            .iter()
            .filter(|request| request.path == "/api.json/0.2/track/getFileUrl")
            .count(),
        1
    );

    let restricted_server = MockServer::start(|request, _| {
        if request.path == "/api.json/0.2/track/getFileUrl" {
            MockResponse::json(200, QOBUZ_FILE_URL_RESTRICTED)
        } else {
            MockResponse::json(404, "{}")
        }
    })
    .await;
    let source = QobuzSource::new(
        network_client(),
        restricted_server.base_url(),
        qobuz_credentials(),
    );
    let err = source
        .resolve_stream(&track, &QualityProfile::default())
        .await
        .unwrap_err();
    assert!(
        matches!(&err, SourceError::Unsupported(m) if m.contains("подписке") && m.contains("UserSubscription")),
        "{err}"
    );
    assert_eq!(
        restricted_server
            .requests()
            .iter()
            .filter(|request| request.path == "/api.json/0.2/track/getFileUrl")
            .count(),
        1
    );
}

#[tokio::test]
async fn qobuz_resolve_format_below_6_fatal_and_mp3_when_lossy_allowed() {
    let server = MockServer::start(|request, _| {
        if request.path == "/api.json/0.2/track/getFileUrl" {
            MockResponse::json(200, QOBUZ_FILE_URL_MP3)
        } else {
            MockResponse::json(404, "{}")
        }
    })
    .await;
    let source = QobuzSource::new(network_client(), server.base_url(), qobuz_credentials());
    let track = track_with_hint("qobuz", "123456789");

    let err = source
        .resolve_stream(&track, &QualityProfile::default())
        .await
        .unwrap_err();
    assert!(
        matches!(&err, SourceError::Unsupported(m) if m.contains("формат 5")),
        "{err}"
    );
    assert_eq!(
        server
            .requests()
            .iter()
            .filter(|request| request.path == "/api.json/0.2/track/getFileUrl")
            .count(),
        1
    );

    let lossy = QualityProfile {
        prefer_lossless: false,
        max_bitrate_kbps: None,
        allow_video_fallback: true,
    };
    let stream = source
        .resolve_stream(&track, &lossy)
        .await
        .expect("mp3 format allowed when lossy preference");
    assert_eq!(stream.codec, AudioCodec::Mp3);
    assert_eq!(stream.container, "mp3");
    assert_eq!(stream.bitrate_kbps, 320);
    assert!(!stream.is_lossless);
    assert_eq!(stream.bit_depth, None);
    assert_eq!(stream.sample_rate_hz, 44_100);
    assert_eq!(
        stream.url_or_path,
        "https://cdns-preview.h.qobuz.com/stream/abc123.mp3"
    );
    let last = server
        .requests()
        .into_iter()
        .filter(|request| request.path == "/api.json/0.2/track/getFileUrl")
        .filter_map(|request| request.query_params().get("format_id").cloned())
        .next_back();
    assert_eq!(last.as_deref(), Some("5"));
}

#[tokio::test]
async fn qobuz_search_401_returns_token_rejected_message() {
    let server = MockServer::start(|request, _| {
        if request.path == "/api.json/0.2/catalog/search" {
            MockResponse::json(401, r#"{"message":"Unauthorized"}"#)
        } else {
            MockResponse::json(404, "{}")
        }
    })
    .await;
    let source = QobuzSource::new(network_client(), server.base_url(), qobuz_credentials());
    let err = source
        .search("Daft Punk", &SearchFilter::default())
        .await
        .unwrap_err();
    assert!(
        matches!(&err, SourceError::Unsupported(m) if m == "Qobuz: токен отклонён (401) — обновите вход"),
        "{err}"
    );
}

// Compile-time and fixture sanity checks that do not touch the network.
#[test]
fn fixture_parsers_and_validators_expose_expected_shapes() {
    let js_search: Value = serde_json::from_str(JS_SEARCH).unwrap();
    assert_eq!(parse_jiosaavn_search(&js_search).len(), 2);
    let js_details: Value = serde_json::from_str(JS_DETAILS).unwrap();
    let media = parse_jiosaavn_details(&js_details, "QcfFd62t").unwrap();
    assert!(decrypt_jiosaavn_media_url(&media.encrypted_media_url, true)
        .unwrap()
        .ends_with("_320.mp4"));
    let mono_search: Value = serde_json::from_str(MONO_SEARCH).unwrap();
    assert_eq!(parse_monochrome_search(&mono_search).len(), 2);
    let relay_search: Value = serde_json::from_str(MONO_RELAY_SEARCH).unwrap();
    assert_eq!(parse_monochrome_relay_search(&relay_search).len(), 2);
    assert_eq!(parse_flac_streaminfo(FLAC_44100_16), Some((44_100, 16)));
    assert_eq!(parse_flac_streaminfo(FLAC_96000_24), Some((96_000, 24)));
    assert!(validate_monochrome_session(SESSION).is_ok());
    assert_eq!(
        normalize_monochrome_servers(&["https://relay.example/".into()]).unwrap(),
        vec!["https://relay.example"]
    );
    let creds = parse_qobuz_web_credentials(QOBUZ_WEB_CREDS_JS).unwrap();
    assert_eq!(creds.app_id, APP_ID);
    assert_eq!(creds.app_secret, APP_SECRET);
    let qobuz_search: Value = serde_json::from_str(QOBUZ_SEARCH).unwrap();
    assert_eq!(parse_qobuz_search(&qobuz_search).len(), 1);
}
