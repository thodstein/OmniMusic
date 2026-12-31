use std::net::SocketAddr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use cast::{
    discover_devices, discover_devices_at, parse_ssdp_response, CastDevice, DISCOVERY_ADDR_ENV,
    M_SEARCH_DIAL, M_SEARCH_MEDIA_RENDERER, SSDP_MULTICAST_ADDR,
};
use tokio::net::UdpSocket;
use tokio::task::JoinHandle;

const RESPONSE_RENDERER: &str = "HTTP/1.1 200 OK\r\n\
CACHE-CONTROL: max-age=1800\r\n\
EXT:\r\n\
LOCATION: http://127.0.0.1:49152/desc/renderer.xml\r\n\
SERVER: TestRenderer/1.0 UPnP/1.0\r\n\
ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\
USN: uuid:renderer-1::urn:schemas-upnp-org:device:MediaRenderer:1\r\n\
\r\n";

const RESPONSE_DIAL: &str = "HTTP/1.1 200 OK\r\n\
CACHE-CONTROL: max-age=120\r\n\
EXT:\r\n\
LOCATION: http://127.0.0.1:8008/ssdp/device-desc.xml\r\n\
SERVER: TestDial/1.0\r\n\
ST: urn:dial-multiscreen-org:service:dial:1\r\n\
USN: uuid:dial-1::urn:dial-multiscreen-org:service:dial:1\r\n\
\r\n";

struct MockSsdp {
    addr: SocketAddr,
    stop: Arc<AtomicBool>,
    handle: JoinHandle<Vec<String>>,
}

impl MockSsdp {
    async fn finish(self) -> Vec<String> {
        self.stop.store(true, Ordering::SeqCst);
        self.handle.await.expect("mock ssdp task")
    }
}

async fn start_mock_ssdp(responses: Vec<&'static str>) -> MockSsdp {
    let socket = UdpSocket::bind("127.0.0.1:0")
        .await
        .expect("bind mock ssdp");
    let addr = socket.local_addr().expect("mock ssdp local addr");
    let stop = Arc::new(AtomicBool::new(false));
    let stop_flag = Arc::clone(&stop);
    let handle = tokio::spawn(async move {
        let mut buf = [0u8; 2048];
        let mut requests = Vec::new();
        while !stop_flag.load(Ordering::SeqCst) {
            match tokio::time::timeout(Duration::from_millis(30), socket.recv_from(&mut buf)).await
            {
                Ok(Ok((len, peer))) => {
                    let text = String::from_utf8_lossy(&buf[..len]).to_string();
                    requests.push(text);
                    for response in &responses {
                        let _ = socket.send_to(response.as_bytes(), peer).await;
                    }
                }
                _ => continue,
            }
        }
        requests
    });
    MockSsdp { addr, stop, handle }
}

#[tokio::test]
async fn discover_devices_uses_env_override_and_deduplicates() {
    let mock = start_mock_ssdp(vec![RESPONSE_RENDERER, RESPONSE_DIAL, RESPONSE_RENDERER]).await;
    let previous = std::env::var(DISCOVERY_ADDR_ENV).ok();
    std::env::set_var(DISCOVERY_ADDR_ENV, mock.addr.to_string());
    let devices = discover_devices(Duration::from_millis(700)).await;
    match previous {
        Some(value) => std::env::set_var(DISCOVERY_ADDR_ENV, value),
        None => std::env::remove_var(DISCOVERY_ADDR_ENV),
    }
    let mock_addr = mock.addr;
    let requests = mock.finish().await;

    assert!(
        requests
            .iter()
            .any(|request| request.contains(&format!("ST: {M_SEARCH_MEDIA_RENDERER}"))),
        "MediaRenderer M-SEARCH not received: {requests:?}"
    );
    assert!(
        requests
            .iter()
            .any(|request| request.contains(&format!("ST: {M_SEARCH_DIAL}"))),
        "DIAL M-SEARCH not received: {requests:?}"
    );
    assert!(requests.iter().all(|request| {
        request.starts_with("M-SEARCH * HTTP/1.1\r\n")
            && request.contains(&format!("HOST: {SSDP_MULTICAST_ADDR}\r\n"))
            && request.contains("MAN: \"ssdp:discover\"\r\n")
            && request.contains("MX: 2\r\n")
            && request.ends_with("\r\n\r\n")
    }));

    assert_eq!(
        devices.len(),
        2,
        "duplicate USN must be collapsed: {devices:?}"
    );
    let renderer = devices
        .iter()
        .find(|device| device.usn.starts_with("uuid:renderer-1"))
        .expect("renderer response collected");
    assert_eq!(
        renderer.location,
        "http://127.0.0.1:49152/desc/renderer.xml"
    );
    assert_eq!(renderer.st, M_SEARCH_MEDIA_RENDERER);
    assert_eq!(renderer.cache_control.as_deref(), Some("max-age=1800"));
    assert_eq!(
        renderer.server.as_deref(),
        Some("TestRenderer/1.0 UPnP/1.0")
    );
    assert_eq!(
        renderer.address.as_deref(),
        Some(mock_addr.to_string().as_str())
    );

    let dial = devices
        .iter()
        .find(|device| device.usn.starts_with("uuid:dial-1"))
        .expect("dial response collected");
    assert_eq!(dial.location, "http://127.0.0.1:8008/ssdp/device-desc.xml");
    assert_eq!(dial.st, M_SEARCH_DIAL);
    assert_eq!(dial.cache_control.as_deref(), Some("max-age=120"));
    assert_eq!(dial.server.as_deref(), Some("TestDial/1.0"));

    let json = serde_json::to_string(&devices).expect("serialize devices");
    let restored: Vec<CastDevice> = serde_json::from_str(&json).expect("deserialize devices");
    assert_eq!(restored, devices);
}

#[tokio::test]
async fn discover_devices_at_loopback_collects_responses() {
    let mock = start_mock_ssdp(vec![RESPONSE_RENDERER]).await;
    let mock_addr = mock.addr;
    let devices = discover_devices_at(mock_addr, Duration::from_millis(300)).await;
    let requests = mock.finish().await;
    assert!(!requests.is_empty());
    assert_eq!(devices.len(), 1);
    assert_eq!(
        devices[0].usn,
        "uuid:renderer-1::urn:schemas-upnp-org:device:MediaRenderer:1"
    );
    assert_eq!(
        devices[0].address.as_deref(),
        Some(mock_addr.to_string().as_str())
    );
}

#[tokio::test]
async fn discover_devices_at_empty_when_nobody_answers() {
    let socket = UdpSocket::bind("127.0.0.1:0")
        .await
        .expect("bind unused port");
    let addr = socket.local_addr().expect("unused addr");
    drop(socket);
    let started = Instant::now();
    let devices = discover_devices_at(addr, Duration::from_millis(150)).await;
    let elapsed = started.elapsed();
    assert!(devices.is_empty(), "unexpected devices: {devices:?}");
    assert!(
        elapsed >= Duration::from_millis(140),
        "returned too early: {elapsed:?}"
    );
    assert!(
        elapsed < Duration::from_secs(2),
        "discovery exceeded window: {elapsed:?}"
    );
}

#[test]
fn parse_ssdp_response_accepts_trimmed_headers_and_rejects_junk() {
    let raw = "\r\nHTTP/1.1 200 OK\r\nlocation:   http://192.168.0.9:9999/d.xml  \r\nst: urn:schemas-upnp-org:device:MediaRenderer:1\r\nusn: uuid:abc\r\n\r\n";
    let device = parse_ssdp_response(raw).expect("trimmed response parses");
    assert_eq!(device.location, "http://192.168.0.9:9999/d.xml");
    assert_eq!(device.cache_control, None);
    assert_eq!(device.server, None);

    assert!(parse_ssdp_response("").is_err());
    assert!(parse_ssdp_response("HTTP/1.1 200 OK\r\n\r\n").is_err());
    assert!(parse_ssdp_response(
        "HTTP/1.1 500 Boom\r\nLOCATION: http://1.1.1.1/d\r\nST: x\r\nUSN: y\r\n\r\n"
    )
    .is_err());
    assert!(parse_ssdp_response(
        "HTTP/1.1 200 OK\r\nLOCATION: ftp://1.1.1.1/d\r\nST: x\r\nUSN: y\r\n\r\n"
    )
    .is_err());
}
