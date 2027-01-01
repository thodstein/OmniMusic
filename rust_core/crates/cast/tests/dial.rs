use std::net::SocketAddr;
use std::sync::{Arc, Mutex};

use axum::body::Bytes;
use axum::extract::State;
use axum::http::header::CONTENT_TYPE;
use axum::http::{HeaderMap, HeaderValue, Method, StatusCode, Uri};
use axum::response::{IntoResponse, Response};
use axum::Router;
use cast::{
    dial_app_url, dial_apps_url, dial_launch, fetch_dial_apps, is_valid_dial_app_name,
    parse_dial_apps, CastError, DialApp,
};
use tokio::task::JoinHandle;

const APPS_XML: &str = r#"<?xml version="1.0" encoding="utf-8"?>
<service xmlns="urn:dial-multiscreen-org:schemas:dial" dialVer="1.7">
  <name>Dial</name>
  <options allowStop="true"/>
  <app id="YouTube" href="/apps/YouTube">
    <state>stopped</state>
  </app>
  <app id="Netflix"/>
  <app id="YouTube"/>
  <app id=""/>
</service>"#;

#[derive(Clone, Debug)]
struct RecordedRequest {
    method: String,
    path: String,
    content_type: Option<String>,
    body: String,
}

#[derive(Default)]
struct MockState {
    requests: Vec<RecordedRequest>,
    apps_status: u16,
    launch_status: u16,
    apps_body: Option<String>,
}

type SharedState = Arc<Mutex<MockState>>;

struct MockDial {
    addr: SocketAddr,
    state: SharedState,
    handle: JoinHandle<()>,
}

impl MockDial {
    fn location_url(&self) -> String {
        format!("http://{}/ssdp/device-desc.xml", self.addr)
    }

    fn requests(&self) -> Vec<RecordedRequest> {
        self.state.lock().expect("mock dial state").requests.clone()
    }

    fn set_apps_status(&self, status: u16) {
        self.state.lock().expect("mock dial state").apps_status = status;
    }

    fn set_launch_status(&self, status: u16) {
        self.state.lock().expect("mock dial state").launch_status = status;
    }

    fn set_apps_body(&self, body: String) {
        self.state.lock().expect("mock dial state").apps_body = Some(body);
    }
}

impl Drop for MockDial {
    fn drop(&mut self) {
        self.handle.abort();
    }
}

async fn handle(
    State(state): State<SharedState>,
    method: Method,
    uri: Uri,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let mut guard = state.lock().expect("mock dial state");
    guard.requests.push(RecordedRequest {
        method: method.to_string(),
        path: uri.path().to_string(),
        content_type: headers
            .get(CONTENT_TYPE)
            .and_then(|value| value.to_str().ok())
            .map(str::to_string),
        body: String::from_utf8_lossy(&body).to_string(),
    });
    let apps_status = guard.apps_status;
    let launch_status = guard.launch_status;
    let apps_body = guard.apps_body.clone();
    drop(guard);

    if method == Method::GET && uri.path() == "/apps" {
        let status = StatusCode::from_u16(apps_status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
        let body = apps_body.unwrap_or_else(|| APPS_XML.to_string());
        let mut response = (status, body).into_response();
        response
            .headers_mut()
            .insert(CONTENT_TYPE, HeaderValue::from_static("application/xml"));
        return response;
    }
    if method == Method::POST && uri.path().starts_with("/apps/") {
        let status =
            StatusCode::from_u16(launch_status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
        return status.into_response();
    }
    StatusCode::NOT_FOUND.into_response()
}

async fn start_mock_dial() -> MockDial {
    let state: SharedState = Arc::new(Mutex::new(MockState {
        requests: Vec::new(),
        apps_status: 200,
        launch_status: 201,
        apps_body: None,
    }));
    let app = Router::new()
        .fallback(handle)
        .with_state(Arc::clone(&state));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
        .await
        .expect("bind mock dial");
    let addr = listener.local_addr().expect("mock dial addr");
    let handle = tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });
    MockDial {
        addr,
        state,
        handle,
    }
}

#[tokio::test]
async fn fetch_dial_apps_parses_xml_and_resolves_relative_hrefs() {
    let mock = start_mock_dial().await;
    let client = reqwest::Client::new();
    let apps = fetch_dial_apps(&client, &mock.location_url())
        .await
        .expect("apps must parse");
    assert_eq!(
        apps,
        vec![
            DialApp {
                name: "YouTube".into(),
                url: Some(format!("http://{}/apps/YouTube", mock.addr)),
            },
            DialApp {
                name: "Netflix".into(),
                url: None,
            },
        ]
    );
    let requests = mock.requests();
    assert_eq!(requests.len(), 1);
    assert_eq!(requests[0].method, "GET");
    assert_eq!(requests[0].path, "/apps");
    assert_eq!(requests[0].body, "");
}

#[test]
fn parse_dial_apps_handles_relative_href_without_leading_slash() {
    let xml = r#"<service><app id="Alpha" href="Alpha"/><app id="Beta" href="/apps/Beta"/><app id="Gamma" href="http://other.example/apps/Gamma"/></service>"#;
    let apps = parse_dial_apps(xml, "http://192.168.1.20:8008/apps").expect("apps parse");
    assert_eq!(
        apps,
        vec![
            DialApp {
                name: "Alpha".into(),
                url: Some("http://192.168.1.20:8008/apps/Alpha".into()),
            },
            DialApp {
                name: "Beta".into(),
                url: Some("http://192.168.1.20:8008/apps/Beta".into()),
            },
            DialApp {
                name: "Gamma".into(),
                url: Some("http://other.example/apps/Gamma".into()),
            },
        ]
    );
    assert!(parse_dial_apps("<service><app id='x'", "http://host/apps").is_err());
    assert!(matches!(
        parse_dial_apps("<service><app id='x'", "http://host/apps"),
        Err(CastError::Xml(_))
    ));
    assert!(parse_dial_apps("<service/>", "http://host/apps")
        .expect("empty apps")
        .is_empty());
}

#[tokio::test]
async fn dial_launch_posts_app_url_with_optional_payload() {
    let mock = start_mock_dial().await;
    let client = reqwest::Client::new();
    dial_launch(
        &client,
        &mock.location_url(),
        "YouTube",
        Some(r#"{"v":"abc"}"#),
    )
    .await
    .expect("launch with payload");
    dial_launch(&client, &mock.location_url(), "Netflix", None)
        .await
        .expect("launch without payload");
    let requests = mock.requests();
    assert_eq!(requests.len(), 2);
    assert_eq!(requests[0].method, "POST");
    assert_eq!(requests[0].path, "/apps/YouTube");
    assert_eq!(requests[0].body, r#"{"v":"abc"}"#);
    let content_type = requests[0]
        .content_type
        .as_deref()
        .expect("content-type header");
    assert!(
        content_type.starts_with("text/plain"),
        "unexpected content-type: {content_type}"
    );
    assert_eq!(requests[1].method, "POST");
    assert_eq!(requests[1].path, "/apps/Netflix");
    assert_eq!(requests[1].body, "");
}

#[tokio::test]
async fn dial_launch_maps_error_statuses_and_missing_app() {
    let mock = start_mock_dial().await;
    let client = reqwest::Client::new();
    mock.set_launch_status(404);
    let error = dial_launch(&client, &mock.location_url(), "Missing", None)
        .await
        .expect_err("404 must fail");
    match error {
        CastError::HttpStatus { status, target } => {
            assert_eq!(status, 404);
            assert!(target.ends_with("/apps/Missing"), "target: {target}");
        }
        other => panic!("unexpected error: {other:?}"),
    }

    mock.set_apps_status(503);
    let error = fetch_dial_apps(&client, &mock.location_url())
        .await
        .expect_err("503 must fail");
    match error {
        CastError::HttpStatus { status, target } => {
            assert_eq!(status, 503);
            assert!(target.ends_with("/apps"), "target: {target}");
        }
        other => panic!("unexpected error: {other:?}"),
    }
}

/// Accepted DIAL `/apps` bodies are capped at 64 KiB.
const DIAL_MAX_BODY_BYTES: usize = 64 * 1024;

#[tokio::test]
async fn fetch_dial_apps_rejects_oversized_response_body() {
    let mock = start_mock_dial().await;
    let client = reqwest::Client::new();
    let mut body = String::from("<service>");
    let mut index = 0usize;
    while body.len() <= DIAL_MAX_BODY_BYTES {
        body.push_str(&format!("<app id=\"App{index}\"/>"));
        index += 1;
    }
    body.push_str("</service>");
    assert!(body.len() > DIAL_MAX_BODY_BYTES);
    mock.set_apps_body(body);
    let error = fetch_dial_apps(&client, &mock.location_url())
        .await
        .expect_err("oversized /apps body must be rejected");
    assert!(
        matches!(error, CastError::Http(_)),
        "unexpected error: {error:?}"
    );
    assert!(
        error.to_string().contains("exceeds"),
        "unexpected error: {error}"
    );
}

#[tokio::test]
async fn fetch_dial_apps_accepts_large_body_within_cap() {
    let mock = start_mock_dial().await;
    let client = reqwest::Client::new();
    let mut body = String::from("<service>");
    let app_count = 1500usize;
    for index in 0..app_count {
        body.push_str(&format!("<app id=\"App{index}\"/>"));
    }
    body.push_str("</service>");
    assert!(
        body.len() > 16 * 1024 && body.len() <= DIAL_MAX_BODY_BYTES,
        "fixture size {} is not within the expected range",
        body.len()
    );
    mock.set_apps_body(body);
    let apps = fetch_dial_apps(&client, &mock.location_url())
        .await
        .expect("body at or under the cap must parse");
    assert_eq!(apps.len(), app_count);
    assert_eq!(apps.first().map(|app| app.name.as_str()), Some("App0"));
    assert_eq!(apps.last().map(|app| app.name.as_str()), Some("App1499"));
}

#[tokio::test]
async fn dial_rejects_unsafe_app_names_and_bad_locations() {
    let mock = start_mock_dial().await;
    let client = reqwest::Client::new();
    let before = mock.requests().len();
    for bad in [
        "", "   ", "../evil", "a/b", "You Tube", "quote\"", "tab\tapp",
    ] {
        assert!(!is_valid_dial_app_name(bad.trim()) || bad.trim().is_empty());
        let error = dial_launch(&client, &mock.location_url(), bad, None)
            .await
            .expect_err("unsafe app name must be rejected");
        assert!(
            matches!(error, CastError::InvalidName(_)),
            "unexpected error for {bad:?}: {error:?}"
        );
        assert!(matches!(
            dial_app_url(&mock.location_url(), bad),
            Err(CastError::InvalidName(_))
        ));
    }
    let too_long = "a".repeat(65);
    assert!(!is_valid_dial_app_name(&too_long));
    assert!(is_valid_dial_app_name("YouTube"));
    assert!(is_valid_dial_app_name("amazon_instant.video-1"));
    assert_eq!(
        mock.requests().len(),
        before,
        "no request for invalid names"
    );
    assert_eq!(
        dial_app_url(&mock.location_url(), "YouTube")
            .expect("app url")
            .as_str(),
        format!("http://{}/apps/YouTube", mock.addr)
    );
    assert_eq!(
        dial_apps_url(&mock.location_url())
            .expect("apps url")
            .as_str(),
        format!("http://{}/apps", mock.addr)
    );
    assert!(matches!(
        fetch_dial_apps(&client, "ftp://192.168.1.20/desc.xml").await,
        Err(CastError::Url(_))
    ));
    assert!(matches!(
        dial_launch(&client, "not a url", "YouTube", None).await,
        Err(CastError::Url(_))
    ));
}
