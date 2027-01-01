#![allow(dead_code)]

use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, Mutex};

use axum::body::Body;
use axum::body::Bytes;
use axum::extract::{Path, State};
use axum::http::{header, HeaderMap, Method, StatusCode, Uri};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::Router;
use core_models::VpnMode;
use deezer_full::{blowfish_key, encrypt_chunk_cbc, DeezerSession, CHUNK_SIZE};
use network::{NetworkClient, SplitRouter};
use serde_json::{json, Value};
use tokio::io::AsyncWriteExt;
use tokio_util::io::ReaderStream;

pub fn fixture(name: &str) -> String {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join("fixtures")
        .join("deezer")
        .join(name);
    std::fs::read_to_string(&path)
        .unwrap_or_else(|e| panic!("read fixture {}: {e}", path.display()))
}

pub fn fixture_json(name: &str) -> Value {
    serde_json::from_str(&fixture(name)).expect("fixture must be valid JSON")
}

pub fn test_network() -> NetworkClient {
    NetworkClient::new(
        VpnMode::DirectOnly,
        None,
        SplitRouter::new(Vec::new(), Vec::new()),
        "deezer-full-test-network-ua",
    )
    .expect("network client")
}

pub fn test_session() -> DeezerSession {
    DeezerSession {
        arl: "synthetic-arl-value".to_string(),
        sid: "synthetic-sid-value".to_string(),
        api_token: "synthetic-check-form-token".to_string(),
        user_id: "1000001".to_string(),
        license_token: "synthetic-license-token".to_string(),
        user_name: "Test Listener".to_string(),
        offer: "Deezer Premium".to_string(),
        can_hq: true,
        can_hifi: true,
    }
}

#[derive(Clone, Debug)]
pub struct CapturedRequest {
    pub method: String,
    pub path: String,
    pub query: String,
    pub headers: HashMap<String, String>,
    pub body: String,
}

impl CapturedRequest {
    pub fn query_param(&self, name: &str) -> Option<String> {
        url::form_urlencoded::parse(self.query.as_bytes())
            .find(|(key, _)| key == name)
            .map(|(_, value)| value.into_owned())
    }

    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .get(&name.to_ascii_lowercase())
            .map(String::as_str)
    }

    pub fn json_body(&self) -> Value {
        serde_json::from_str(&self.body).expect("captured body must be JSON")
    }
}

pub fn capture_request(
    method: &Method,
    uri: &Uri,
    headers: &HeaderMap,
    body: &Bytes,
) -> CapturedRequest {
    let mut header_map = HashMap::new();
    for (name, value) in headers.iter() {
        let entry = header_map
            .entry(name.as_str().to_ascii_lowercase())
            .or_insert_with(String::new);
        if !entry.is_empty() {
            entry.push_str(", ");
        }
        entry.push_str(&String::from_utf8_lossy(value.as_bytes()));
    }
    CapturedRequest {
        method: method.as_str().to_string(),
        path: uri.path().to_string(),
        query: uri.query().unwrap_or("").to_string(),
        headers: header_map,
        body: String::from_utf8_lossy(body).into_owned(),
    }
}

pub type ResponseQueue = VecDeque<(u16, Value)>;
pub type GwResponseQueues = HashMap<String, ResponseQueue>;

#[derive(Clone)]
pub struct MockState {
    pub captured: Arc<Mutex<Vec<CapturedRequest>>>,
    pub login_body: Arc<Mutex<Value>>,
    pub login_status: Arc<Mutex<u16>>,
    pub login_sid: Arc<Mutex<Option<String>>>,
    pub song_responses: Arc<Mutex<HashMap<String, Value>>>,
    pub media_responses: Arc<Mutex<ResponseQueue>>,
    pub preview_responses: Arc<Mutex<HashMap<String, (u16, Value)>>>,
    pub flow_responses: Arc<Mutex<ResponseQueue>>,
    pub gw_responses: Arc<Mutex<GwResponseQueues>>,
    pub auth_responses: Arc<Mutex<ResponseQueue>>,
    pub pipe_responses: Arc<Mutex<ResponseQueue>>,
}

impl MockState {
    pub fn new() -> Self {
        Self {
            captured: Arc::new(Mutex::new(Vec::new())),
            login_body: Arc::new(Mutex::new(fixture_json("get_user_data.json"))),
            login_status: Arc::new(Mutex::new(200)),
            login_sid: Arc::new(Mutex::new(Some("test-session-sid".to_string()))),
            song_responses: Arc::new(Mutex::new(HashMap::new())),
            media_responses: Arc::new(Mutex::new(VecDeque::new())),
            preview_responses: Arc::new(Mutex::new(HashMap::new())),
            flow_responses: Arc::new(Mutex::new(VecDeque::new())),
            gw_responses: Arc::new(Mutex::new(HashMap::new())),
            auth_responses: Arc::new(Mutex::new(VecDeque::new())),
            pipe_responses: Arc::new(Mutex::new(VecDeque::new())),
        }
    }

    pub fn captured(&self) -> Vec<CapturedRequest> {
        self.captured.lock().expect("captured lock").clone()
    }

    pub fn last_request(&self) -> CapturedRequest {
        self.captured()
            .last()
            .cloned()
            .expect("at least one captured request")
    }

    pub fn set_login(&self, status: u16, body: Value, sid: Option<&str>) {
        *self.login_status.lock().expect("login status") = status;
        *self.login_body.lock().expect("login body") = body;
        *self.login_sid.lock().expect("login sid") = sid.map(ToOwned::to_owned);
    }

    pub fn set_song(&self, track_id: &str, body: Value) {
        self.song_responses
            .lock()
            .expect("song responses")
            .insert(track_id.to_string(), body);
    }

    pub fn push_media(&self, status: u16, body: Value) {
        self.media_responses
            .lock()
            .expect("media responses")
            .push_back((status, body));
    }

    pub fn set_preview(&self, track_id: &str, status: u16, body: Value) {
        self.preview_responses
            .lock()
            .expect("preview responses")
            .insert(track_id.to_string(), (status, body));
    }

    pub fn push_flow(&self, status: u16, body: Value) {
        self.flow_responses
            .lock()
            .expect("flow responses")
            .push_back((status, body));
    }

    pub fn push_gw(&self, method: &str, status: u16, body: Value) {
        self.gw_responses
            .lock()
            .expect("gw responses")
            .entry(method.to_string())
            .or_default()
            .push_back((status, body));
    }

    pub fn push_auth(&self, status: u16, body: Value) {
        self.auth_responses
            .lock()
            .expect("auth responses")
            .push_back((status, body));
    }

    pub fn push_pipe(&self, status: u16, body: Value) {
        self.pipe_responses
            .lock()
            .expect("pipe responses")
            .push_back((status, body));
    }
}

fn json_reply(status: u16, body: &Value) -> Response {
    let status = StatusCode::from_u16(status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
    let builder = Response::builder()
        .status(status)
        .header(header::CONTENT_TYPE, "application/json");
    match builder.body(Body::from(body.to_string())) {
        Ok(response) => response,
        Err(_) => StatusCode::INTERNAL_SERVER_ERROR.into_response(),
    }
}

async fn gw_handler(
    State(state): State<MockState>,
    method: Method,
    uri: Uri,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let captured = capture_request(&method, &uri, &headers, &body);
    state
        .captured
        .lock()
        .expect("captured lock")
        .push(captured.clone());
    let query = captured.query.clone();
    let lookup = |name: &str| -> Option<String> {
        url::form_urlencoded::parse(query.as_bytes())
            .find(|(key, _)| key == name)
            .map(|(_, value)| value.into_owned())
    };
    let method_name = lookup("method").unwrap_or_default();
    match method_name.as_str() {
        "deezer.getUserData" => {
            let status = *state.login_status.lock().expect("login status");
            let payload = state.login_body.lock().expect("login body").clone();
            let sid = state.login_sid.lock().expect("login sid").clone();
            let mut builder = Response::builder()
                .status(StatusCode::from_u16(status).unwrap_or(StatusCode::OK))
                .header(header::CONTENT_TYPE, "application/json");
            if let Some(sid) = sid {
                builder =
                    builder.header(header::SET_COOKIE, format!("sid={sid}; Path=/; HttpOnly"));
            }
            match builder.body(Body::from(payload.to_string())) {
                Ok(response) => response,
                Err(_) => StatusCode::INTERNAL_SERVER_ERROR.into_response(),
            }
        }
        "song.getData" => {
            let parsed: Value = serde_json::from_str(&captured.body).unwrap_or(Value::Null);
            let id = parsed
                .get("sng_id")
                .map(|value| match value {
                    Value::String(text) => text.clone(),
                    Value::Number(number) => number.to_string(),
                    _ => String::new(),
                })
                .unwrap_or_default();
            let response = state
                .song_responses
                .lock()
                .expect("song responses")
                .get(&id)
                .cloned()
                .unwrap_or_else(|| json!({"error": {"DATA_ERROR": "no such song"}, "results": {}}));
            json_reply(200, &response)
        }
        "radio.getUserRadio" => {
            let (status, payload) = state
                .flow_responses
                .lock()
                .expect("flow responses")
                .pop_front()
                .unwrap_or_else(|| (200, json!({"error": [], "results": []})));
            json_reply(status, &payload)
        }
        _ => {
            let queued = state
                .gw_responses
                .lock()
                .expect("gw responses")
                .get_mut(&method_name)
                .and_then(|queue| queue.pop_front());
            match queued {
                Some((status, payload)) => json_reply(status, &payload),
                None => json_reply(
                    200,
                    &json!({"error": {"UNEXPECTED_METHOD": method_name}, "results": {}}),
                ),
            }
        }
    }
}

async fn auth_handler(
    State(state): State<MockState>,
    method: Method,
    uri: Uri,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let captured = capture_request(&method, &uri, &headers, &body);
    state.captured.lock().expect("captured lock").push(captured);
    let (status, payload) = state
        .auth_responses
        .lock()
        .expect("auth responses")
        .pop_front()
        .unwrap_or_else(|| (500, json!({"error": "no auth response configured"})));
    json_reply(status, &payload)
}

async fn pipe_handler(
    State(state): State<MockState>,
    method: Method,
    uri: Uri,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let captured = capture_request(&method, &uri, &headers, &body);
    state.captured.lock().expect("captured lock").push(captured);
    let (status, payload) = state
        .pipe_responses
        .lock()
        .expect("pipe responses")
        .pop_front()
        .unwrap_or_else(|| (500, json!({"error": "no pipe response configured"})));
    json_reply(status, &payload)
}

async fn media_handler(
    State(state): State<MockState>,
    method: Method,
    uri: Uri,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let captured = capture_request(&method, &uri, &headers, &body);
    state.captured.lock().expect("captured lock").push(captured);
    let (status, payload) = state
        .media_responses
        .lock()
        .expect("media responses")
        .pop_front()
        .unwrap_or_else(|| (500, json!({"error": "no media response configured"})));
    json_reply(status, &payload)
}

async fn preview_handler(
    State(state): State<MockState>,
    Path(track_id): Path<String>,
    method: Method,
    uri: Uri,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let captured = capture_request(&method, &uri, &headers, &body);
    state.captured.lock().expect("captured lock").push(captured);
    let lookup = state
        .preview_responses
        .lock()
        .expect("preview responses")
        .get(&track_id)
        .cloned();
    match lookup {
        Some((status, payload)) => json_reply(status, &payload),
        None => json_reply(
            404,
            &json!({"error": {"type": "DataException", "message": "no data", "code": 800}}),
        ),
    }
}

pub async fn spawn_mock(state: MockState) -> String {
    let app = Router::new()
        .route("/ajax/gw-light.php", post(gw_handler))
        .route("/v1/get_url", post(media_handler))
        .route("/track/{id}", get(preview_handler))
        .route("/login/arl", post(auth_handler))
        .route("/api", post(pipe_handler))
        .with_state(state);
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", 0))
        .await
        .expect("bind mock server");
    let addr = listener.local_addr().expect("mock server addr");
    tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });
    format!("http://127.0.0.1:{}", addr.port())
}

pub fn make_stripe_ciphertext(track_id: &str, plaintext: &[u8]) -> Vec<u8> {
    let key = blowfish_key(track_id);
    let mut out = Vec::with_capacity(plaintext.len());
    for (index, chunk) in plaintext.chunks(CHUNK_SIZE).enumerate() {
        if index % 3 == 0 && chunk.len() == CHUNK_SIZE {
            out.extend_from_slice(&encrypt_chunk_cbc(&key, chunk).expect("encrypt chunk"));
        } else {
            out.extend_from_slice(chunk);
        }
    }
    out
}

pub fn synthetic_plaintext() -> Vec<u8> {
    let mut plain = Vec::new();
    for chunk in 0..4 {
        plain.extend((0..CHUNK_SIZE).map(|i| ((i + chunk * 17) % 251) as u8));
    }
    plain.extend((0..500).map(|i| ((i * 3 + 11) % 253) as u8));
    plain
}

#[derive(Clone)]
pub struct CdnState {
    pub payload: Arc<Vec<u8>>,
    pub captured_ranges: Arc<Mutex<Vec<Option<String>>>>,
    pub ignore_range: bool,
    pub omit_content_length: bool,
    pub force_status: Option<u16>,
}

impl CdnState {
    pub fn new(payload: Vec<u8>) -> Self {
        Self {
            payload: Arc::new(payload),
            captured_ranges: Arc::new(Mutex::new(Vec::new())),
            ignore_range: false,
            omit_content_length: false,
            force_status: None,
        }
    }

    pub fn ranges(&self) -> Vec<Option<String>> {
        self.captured_ranges.lock().expect("ranges lock").clone()
    }
}

async fn cdn_handler(State(state): State<CdnState>, headers: HeaderMap) -> Response {
    let range = headers
        .get(header::RANGE)
        .and_then(|value| value.to_str().ok())
        .map(str::to_string);
    state
        .captured_ranges
        .lock()
        .expect("ranges lock")
        .push(range.clone());
    if let Some(status) = state.force_status {
        let status = StatusCode::from_u16(status).unwrap_or(StatusCode::FORBIDDEN);
        return (status, "upstream error").into_response();
    }
    let payload = state.payload.as_ref();
    let total = payload.len();
    if state.ignore_range {
        if state.omit_content_length {
            let data = payload.to_vec();
            let (reader, mut writer) = tokio::io::duplex(64 * 1024);
            tokio::spawn(async move {
                let _ = writer.write_all(&data).await;
                let _ = writer.shutdown().await;
            });
            return Response::builder()
                .status(StatusCode::OK)
                .header(header::CONTENT_TYPE, "application/octet-stream")
                .header(header::ACCEPT_RANGES, "bytes")
                .body(Body::from_stream(ReaderStream::new(reader)))
                .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response());
        }
        return Response::builder()
            .status(StatusCode::OK)
            .header(header::CONTENT_TYPE, "application/octet-stream")
            .header(header::ACCEPT_RANGES, "bytes")
            .body(Body::from(payload.clone()))
            .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response());
    }
    let Some(range) = range else {
        return Response::builder()
            .status(StatusCode::OK)
            .header(header::CONTENT_TYPE, "application/octet-stream")
            .header(header::ACCEPT_RANGES, "bytes")
            .body(Body::from(payload.clone()))
            .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response());
    };
    let raw = range.trim();
    let Some(rest) = raw.strip_prefix("bytes=") else {
        return StatusCode::RANGE_NOT_SATISFIABLE.into_response();
    };
    let Some((start_raw, end_raw)) = rest.split_once('-') else {
        return StatusCode::RANGE_NOT_SATISFIABLE.into_response();
    };
    let Ok(start) = start_raw.trim().parse::<usize>() else {
        return StatusCode::RANGE_NOT_SATISFIABLE.into_response();
    };
    if start >= total {
        return (StatusCode::RANGE_NOT_SATISFIABLE, "range").into_response();
    }
    let end = if end_raw.trim().is_empty() {
        total - 1
    } else {
        match end_raw.trim().parse::<usize>() {
            Ok(end) => end.min(total - 1),
            Err(_) => return StatusCode::RANGE_NOT_SATISFIABLE.into_response(),
        }
    };
    if end < start {
        return StatusCode::RANGE_NOT_SATISFIABLE.into_response();
    }
    let slice = payload[start..=end].to_vec();
    Response::builder()
        .status(StatusCode::PARTIAL_CONTENT)
        .header(header::CONTENT_TYPE, "application/octet-stream")
        .header(header::ACCEPT_RANGES, "bytes")
        .header(
            header::CONTENT_RANGE,
            format!("bytes {start}-{end}/{total}"),
        )
        .body(Body::from(slice))
        .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
}

pub async fn spawn_cdn(state: CdnState) -> String {
    let app = Router::new()
        .route("/media/{file}", get(cdn_handler))
        .with_state(state);
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", 0))
        .await
        .expect("bind cdn");
    let addr = listener.local_addr().expect("cdn addr");
    tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });
    format!("http://127.0.0.1:{}/media/track.bin", addr.port())
}
