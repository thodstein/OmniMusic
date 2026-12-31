use std::net::SocketAddr;
use std::sync::{Arc, Mutex};

use axum::body::{Body, Bytes};
use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::Router;
use cast::{didl_lite_title, parse_device_description, CastError, DeviceDescription, DlnaRenderer};
use tokio::task::JoinHandle;

const AVT: &str = "urn:schemas-upnp-org:service:AVTransport:1";

#[derive(Clone, Debug)]
struct RecordedRequest {
    soap_action: Option<String>,
    content_type: Option<String>,
    body: String,
}

#[derive(Default)]
struct MockState {
    requests: Vec<RecordedRequest>,
    fail_play: bool,
}

type SharedState = Arc<Mutex<MockState>>;

struct MockRenderer {
    addr: SocketAddr,
    state: SharedState,
    handle: JoinHandle<()>,
}

impl MockRenderer {
    fn description_url(&self) -> String {
        format!("http://{}/description.xml", self.addr)
    }

    fn requests(&self) -> Vec<RecordedRequest> {
        self.state.lock().expect("mock state lock").requests.clone()
    }
}

impl Drop for MockRenderer {
    fn drop(&mut self) {
        self.handle.abort();
    }
}

const DESCRIPTION_XML: &str = r#"<?xml version="1.0"?>
<root xmlns="urn:schemas-upnp-org:device-1-0">
  <specVersion><major>1</major><minor>0</minor></specVersion>
  <device>
    <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
    <friendlyName>Mock Renderer</friendlyName>
    <manufacturer>OmniTest</manufacturer>
    <modelName>MR-1</modelName>
    <UDN>uuid:mock-renderer-1</UDN>
    <serviceList>
      <service>
        <serviceType>urn:schemas-upnp-org:service:ConnectionManager:1</serviceType>
        <serviceId>urn:upnp-org:serviceId:ConnectionManager</serviceId>
        <controlURL>/ctl/cm</controlURL>
        <eventSubURL>/evt/cm</eventSubURL>
      </service>
      <service>
        <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
        <serviceId>urn:upnp-org:serviceId:AVTransport</serviceId>
        <controlURL>avt/control</controlURL>
        <eventSubURL>avt/event</eventSubURL>
      </service>
    </serviceList>
  </device>
</root>"#;

async fn description() -> Response {
    (
        StatusCode::OK,
        [("content-type", "text/xml; charset=\"utf-8\"")],
        DESCRIPTION_XML,
    )
        .into_response()
}

async fn broken_description() -> Response {
    (
        StatusCode::INTERNAL_SERVER_ERROR,
        [("content-type", "text/plain")],
        "broken",
    )
        .into_response()
}

async fn soap_control(
    State(state): State<SharedState>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let soap_action = headers
        .get("SOAPACTION")
        .and_then(|value| value.to_str().ok())
        .map(|value| value.to_string());
    let content_type = headers
        .get("content-type")
        .and_then(|value| value.to_str().ok())
        .map(|value| value.to_string());
    let body_text = String::from_utf8_lossy(&body).to_string();
    let action = soap_action
        .as_deref()
        .and_then(|value| value.rsplit('#').next())
        .map(|value| value.trim_matches('"').to_string())
        .unwrap_or_default();

    let fail_play = {
        let mut guard = state.lock().expect("mock state lock");
        guard.requests.push(RecordedRequest {
            soap_action,
            content_type,
            body: body_text,
        });
        action == "Play" && guard.fail_play
    };
    if fail_play {
        return soap_fault(701, "Transition not available");
    }

    let inner = match action.as_str() {
        "GetTransportInfo" => {
            "<CurrentTransportState>PLAYING</CurrentTransportState>\
             <CurrentTransportStatus>OK</CurrentTransportStatus>\
             <CurrentSpeed>1</CurrentSpeed>"
        }
        "GetMediaInfo" => {
            "<CurrentURI>http://127.0.0.1:4000/tok/media.flac</CurrentURI>\
             <MediaDuration>0:03:45</MediaDuration>"
        }
        "GetVolume" => "<CurrentVolume>42</CurrentVolume>",
        _ => "",
    };
    let xml = ok_response(&action, inner);
    (
        StatusCode::OK,
        [("content-type", "text/xml; charset=\"utf-8\"")],
        xml,
    )
        .into_response()
}

fn ok_response(action: &str, inner: &str) -> String {
    format!(
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>\
         <s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" \
         s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body>\
         <u:{action}Response xmlns:u=\"{AVT}\">{inner}</u:{action}Response>\
         </s:Body></s:Envelope>"
    )
}

fn soap_fault(code: i32, description: &str) -> Response {
    let xml = format!(
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>\
         <s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" \
         s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body><s:Fault>\
         <faultcode>s:Client</faultcode><faultstring>UPnPError</faultstring><detail>\
         <UPnPError xmlns=\"urn:schemas-upnp-org:control-1-0\">\
         <errorCode>{code}</errorCode><errorDescription>{description}</errorDescription>\
         </UPnPError></detail></s:Fault></s:Body></s:Envelope>"
    );
    Response::builder()
        .status(StatusCode::INTERNAL_SERVER_ERROR)
        .header("content-type", "text/xml; charset=\"utf-8\"")
        .body(Body::from(xml))
        .expect("fault response")
}

async fn start_mock_renderer() -> MockRenderer {
    let state: SharedState = Arc::new(Mutex::new(MockState::default()));
    let app = Router::new()
        .route("/description.xml", get(description))
        .route("/broken.xml", get(broken_description))
        .route("/avt/control", post(soap_control))
        .with_state(Arc::clone(&state));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
        .await
        .expect("bind mock renderer");
    let addr = listener.local_addr().expect("mock renderer addr");
    let handle = tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });
    MockRenderer {
        addr,
        state,
        handle,
    }
}

#[tokio::test]
async fn connect_parses_description_and_resolves_relative_control_url() {
    let mock = start_mock_renderer().await;
    let renderer = DlnaRenderer::connect(&mock.description_url(), reqwest::Client::new())
        .await
        .expect("connect to mock renderer");

    assert_eq!(renderer.device.friendly_name, "Mock Renderer");
    assert_eq!(renderer.device.manufacturer, "OmniTest");
    assert_eq!(renderer.device.model_name, "MR-1");
    assert_eq!(renderer.device.udn, "uuid:mock-renderer-1");
    assert_eq!(
        renderer.device.device_type,
        "urn:schemas-upnp-org:device:MediaRenderer:1"
    );
    assert_eq!(renderer.service_type, AVT);
    assert_eq!(
        renderer.control_url,
        format!("http://{}/avt/control", mock.addr)
    );
    assert_eq!(
        renderer.device.location,
        format!("http://{}/description.xml", mock.addr)
    );

    let connection_manager = renderer
        .device
        .services
        .iter()
        .find(|service| service.service_type.contains("ConnectionManager"))
        .expect("ConnectionManager service");
    assert_eq!(
        connection_manager.control_url.as_deref(),
        Some(format!("http://{}/ctl/cm", mock.addr).as_str())
    );
    assert_eq!(
        connection_manager.event_sub_url.as_deref(),
        Some(format!("http://{}/evt/cm", mock.addr).as_str())
    );
    let av_transport = renderer
        .device
        .services
        .iter()
        .find(|service| service.service_type == AVT)
        .expect("AVTransport service");
    assert_eq!(
        av_transport.event_sub_url.as_deref(),
        Some(format!("http://{}/avt/event", mock.addr).as_str())
    );
}

#[tokio::test]
async fn soap_sequence_has_proper_headers_actions_and_bodies() {
    let mock = start_mock_renderer().await;
    let renderer = DlnaRenderer::connect(&mock.description_url(), reqwest::Client::new())
        .await
        .expect("connect to mock renderer");

    let track_url = "http://192.168.1.7:3456/tok/track%20one.flac";
    let metadata = didl_lite_title("Rock & Roll", "audio/flac", track_url);
    renderer
        .set_av_transport_uri(track_url, Some(&metadata))
        .await
        .expect("set uri");
    renderer.play("1").await.expect("play");
    renderer.pause().await.expect("pause");
    renderer.stop().await.expect("stop");
    renderer.seek_abs_time(125).await.expect("seek");
    renderer.set_volume(55).await.expect("set volume");
    renderer.play_normal().await.expect("play normal");

    let requests = mock.requests();
    assert_eq!(requests.len(), 7);
    let expected_actions = [
        "SetAVTransportURI",
        "Play",
        "Pause",
        "Stop",
        "Seek",
        "SetVolume",
        "Play",
    ];
    for (recorded, action) in requests.iter().zip(expected_actions) {
        let expected_header = format!("\"{AVT}#{action}\"");
        assert_eq!(
            recorded.soap_action.as_deref(),
            Some(expected_header.as_str()),
            "SOAPACTION header for {action}"
        );
        assert_eq!(
            recorded.content_type.as_deref(),
            Some("text/xml; charset=\"utf-8\""),
            "Content-Type for {action}"
        );
        assert!(
            recorded
                .body
                .contains(&format!("<u:{action} xmlns:u=\"{AVT}\">")),
            "action element for {action}: {}",
            recorded.body
        );
        assert!(recorded.body.contains("<InstanceID>0</InstanceID>"));
    }

    let set_uri = &requests[0].body;
    assert!(set_uri.contains(&format!("<CurrentURI>{track_url}</CurrentURI>")));
    assert!(set_uri.contains("&lt;DIDL-Lite"));
    assert!(
        !set_uri.contains("<DIDL-Lite"),
        "metadata must be XML-escaped in the envelope"
    );
    assert_eq!(
        cast::extract_soap_value(set_uri, "CurrentURIMetaData").as_deref(),
        Some(metadata.as_str()),
        "envelope must unescape back to the original DIDL-Lite metadata"
    );
    assert!(metadata.contains("<dc:title>Rock &amp; Roll</dc:title>"));

    assert!(requests[1].body.contains("<Speed>1</Speed>"));
    assert!(requests[6].body.contains("<Speed>1</Speed>"));
    assert!(requests[2].body.contains("u:Pause"));
    assert!(requests[3].body.contains("u:Stop"));
    assert!(requests[4].body.contains("<Unit>REL_TIME</Unit>"));
    assert!(requests[4].body.contains("<Target>00:02:05</Target>"));
    assert!(requests[5].body.contains("<Channel>Master</Channel>"));
    assert!(requests[5]
        .body
        .contains("<DesiredVolume>55</DesiredVolume>"));
}

#[tokio::test]
async fn get_transport_info_and_volume_parse_soap_responses() {
    let mock = start_mock_renderer().await;
    let renderer = DlnaRenderer::connect(&mock.description_url(), reqwest::Client::new())
        .await
        .expect("connect to mock renderer");

    let info = renderer.get_transport_info().await.expect("transport info");
    assert_eq!(info.state, "PLAYING");
    assert_eq!(info.status, "OK");
    assert_eq!(
        info.current_uri.as_deref(),
        Some("http://127.0.0.1:4000/tok/media.flac")
    );
    assert_eq!(info.media_duration.as_deref(), Some("0:03:45"));

    let info_json = serde_json::to_value(&info).expect("serialize transport info");
    assert_eq!(
        info_json.get("state").and_then(|v| v.as_str()),
        Some("PLAYING")
    );

    let actions: Vec<String> = mock
        .requests()
        .iter()
        .filter_map(|request| request.soap_action.clone())
        .collect();
    assert!(actions
        .iter()
        .any(|header| header.ends_with("#GetTransportInfo\"")));
    assert!(actions
        .iter()
        .any(|header| header.ends_with("#GetMediaInfo\"")));

    assert_eq!(renderer.get_volume().await.expect("volume"), 42);
    let last = mock.requests().pop().expect("recorded volume request");
    assert!(last.body.contains("<Channel>Master</Channel>"));
    assert!(last.body.contains("u:GetVolume"));
}

#[tokio::test]
async fn get_transport_info_prefers_values_in_transport_response() {
    let state: SharedState = Arc::new(Mutex::new(MockState::default()));

    async fn inline_transport(State(state): State<SharedState>) -> Response {
        state
            .lock()
            .expect("mock state lock")
            .requests
            .push(RecordedRequest {
                soap_action: Some("inline".to_string()),
                content_type: None,
                body: String::new(),
            });
        (
            StatusCode::OK,
            [("content-type", "text/xml; charset=\"utf-8\"")],
            ok_response(
                "GetTransportInfo",
                "<CurrentTransportState>PAUSED_PLAYBACK</CurrentTransportState>\
                 <CurrentTransportStatus>OK</CurrentTransportStatus>\
                 <CurrentTrackDuration>0:01:02</CurrentTrackDuration>\
                 <AVTransportURI>http://10.0.0.5/current.mp3</AVTransportURI>",
            ),
        )
            .into_response()
    }

    let app = Router::new()
        .route("/avt/control", post(inline_transport))
        .with_state(Arc::clone(&state));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
        .await
        .expect("bind inline renderer");
    let addr = listener.local_addr().expect("inline addr");
    let handle = tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });

    let description: DeviceDescription = parse_device_description(
        &DESCRIPTION_XML.replace("avt/control", "/avt/control"),
        &format!("http://{addr}/description.xml"),
    )
    .expect("parse description");
    let renderer = DlnaRenderer::new(description, reqwest::Client::new()).expect("renderer");
    let info = renderer.get_transport_info().await.expect("transport info");
    assert_eq!(info.state, "PAUSED_PLAYBACK");
    assert_eq!(info.status, "OK");
    assert_eq!(info.media_duration.as_deref(), Some("0:01:02"));
    assert_eq!(
        info.current_uri.as_deref(),
        Some("http://10.0.0.5/current.mp3")
    );
    assert_eq!(
        state.lock().expect("mock state lock").requests.len(),
        1,
        "GetMediaInfo must not be called when GetTransportInfo already carries the values"
    );
    handle.abort();
}

#[tokio::test]
async fn soap_fault_maps_to_upnp_error() {
    let mock = start_mock_renderer().await;
    let renderer = DlnaRenderer::connect(&mock.description_url(), reqwest::Client::new())
        .await
        .expect("connect to mock renderer");
    mock.state.lock().expect("mock state lock").fail_play = true;

    let error = renderer.play("1").await.expect_err("play must fail");
    match error {
        CastError::Upnp { code, description } => {
            assert_eq!(code, 701);
            assert_eq!(description, "Transition not available");
        }
        other => panic!("expected UPnP error, got {other:?}"),
    }
}

#[tokio::test]
async fn set_volume_rejects_out_of_range_without_network_call() {
    let mock = start_mock_renderer().await;
    let renderer = DlnaRenderer::connect(&mock.description_url(), reqwest::Client::new())
        .await
        .expect("connect to mock renderer");

    let error = renderer.set_volume(101).await.expect_err("must reject 101");
    assert!(matches!(error, CastError::InvalidVolume(101)));
    assert!(mock.requests().is_empty());

    renderer.set_volume(0).await.expect("volume 0 allowed");
    renderer.set_volume(100).await.expect("volume 100 allowed");
    let requests = mock.requests();
    assert_eq!(requests.len(), 2);
    assert!(requests[0]
        .body
        .contains("<DesiredVolume>0</DesiredVolume>"));
    assert!(requests[1]
        .body
        .contains("<DesiredVolume>100</DesiredVolume>"));
}

#[tokio::test]
async fn missing_av_transport_is_reported() {
    let xml = r#"<root xmlns="urn:schemas-upnp-org:device-1-0"><device>
      <friendlyName>No Transport</friendlyName>
      <UDN>uuid:no-transport</UDN>
      <serviceList><service>
        <serviceType>urn:schemas-upnp-org:service:ConnectionManager:1</serviceType>
        <controlURL>/ctl/cm</controlURL>
      </service></serviceList>
    </device></root>"#;
    let description = parse_device_description(xml, "http://192.168.1.40:1234/d.xml")
        .expect("description parses");
    let error = DlnaRenderer::new(description, reqwest::Client::new())
        .expect_err("no AVTransport must fail");
    assert!(matches!(error, CastError::MissingAvTransport));
}

#[tokio::test]
async fn description_http_error_is_reported() {
    let mock = start_mock_renderer().await;
    let error = DlnaRenderer::connect(
        &format!("http://{}/broken.xml", mock.addr),
        reqwest::Client::new(),
    )
    .await
    .expect_err("broken description must fail");
    match error {
        CastError::HttpStatus { status, target } => {
            assert_eq!(status, 500);
            assert!(target.ends_with("/broken.xml"));
        }
        other => panic!("expected HttpStatus error, got {other:?}"),
    }
}
