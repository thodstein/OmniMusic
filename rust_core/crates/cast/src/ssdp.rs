//! SSDP discovery of DLNA MediaRenderer and DIAL devices.
//!
//! Sends `M-SEARCH` datagrams to the SSDP multicast group and collects unicast responses.
//! For deterministic tests the target address can be overridden with the
//! `OMNIMUSIC_CAST_DISCOVERY_ADDR` environment variable (for example `127.0.0.1:1900`).

use std::collections::HashSet;
use std::net::SocketAddr;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use tokio::net::UdpSocket;
use tokio::time::{timeout_at, Instant};

use crate::error::CastError;

/// Standard SSDP IPv4 multicast group and port.
pub const SSDP_MULTICAST_ADDR: &str = "239.255.255.250:1900";
/// Environment variable that overrides the discovery target for loopback tests.
pub const DISCOVERY_ADDR_ENV: &str = "OMNIMUSIC_CAST_DISCOVERY_ADDR";
/// Search target for UPnP AVTransport MediaRenderer devices.
pub const M_SEARCH_MEDIA_RENDERER: &str = "urn:schemas-upnp-org:device:MediaRenderer:1";
/// Search target for DIAL multiscreen devices (Chromecast-like).
pub const M_SEARCH_DIAL: &str = "urn:dial-multiscreen-org:service:dial:1";
/// Maximum number of `M-SEARCH` retransmissions inside one discovery window.
pub const SSDP_MAX_SENDS: usize = 3;
/// Delay between `M-SEARCH` retransmissions.
pub const SSDP_RETRANSMIT_INTERVAL: Duration = Duration::from_millis(500);
/// `MX` header value advertised to devices (seconds).
const SSDP_MX_SECONDS: u8 = 2;
const SSDP_RECV_BUFFER: usize = 2048;
const SSDP_USER_AGENT: &str = "OmniMusic/0.7 UPnP/1.1 Cast/1.0";

/// A device discovered over SSDP.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CastDevice {
    /// Unique service name (`USN`), used to deduplicate repeated responses.
    pub usn: String,
    /// Search target (`ST`) advertised by the response.
    pub st: String,
    /// Absolute URL of the device description document (`LOCATION`).
    pub location: String,
    /// Optional `CACHE-CONTROL` header value.
    #[serde(default)]
    pub cache_control: Option<String>,
    /// Optional `SERVER` header value.
    #[serde(default)]
    pub server: Option<String>,
    /// Source socket address of the SSDP responder, when the response came over UDP.
    #[serde(default)]
    pub address: Option<String>,
}

/// Builds an `M-SEARCH` request for the given search target.
pub fn build_msearch_request(st: &str) -> String {
    format!(
        "M-SEARCH * HTTP/1.1\r\n\
         HOST: {SSDP_MULTICAST_ADDR}\r\n\
         MAN: \"ssdp:discover\"\r\n\
         MX: {SSDP_MX_SECONDS}\r\n\
         ST: {st}\r\n\
         USER-AGENT: {SSDP_USER_AGENT}\r\n\
         \r\n"
    )
}

/// Parses a single SSDP response datagram (HTTP-like status line followed by headers).
///
/// Header names are matched case-insensitively. `LOCATION`, `ST` and `USN` are required.
pub fn parse_ssdp_response(raw: &str) -> Result<CastDevice, CastError> {
    parse_ssdp_response_inner(raw, None)
}

/// Same as [`parse_ssdp_response`] but records the responder socket address on the device.
pub fn parse_ssdp_response_from(raw: &str, peer: SocketAddr) -> Result<CastDevice, CastError> {
    parse_ssdp_response_inner(raw, Some(peer))
}

fn parse_ssdp_response_inner(raw: &str, peer: Option<SocketAddr>) -> Result<CastDevice, CastError> {
    let mut lines = raw.lines().map(|line| line.trim_end_matches('\r'));
    let status_line = loop {
        match lines.next() {
            Some(line) if line.trim().is_empty() => continue,
            Some(line) => break line.trim(),
            None => return Err(CastError::Ssdp("empty response".to_string())),
        }
    };
    validate_status_line(status_line)?;

    let mut location: Option<String> = None;
    let mut st: Option<String> = None;
    let mut usn: Option<String> = None;
    let mut cache_control: Option<String> = None;
    let mut server: Option<String> = None;

    for line in lines {
        if line.is_empty() {
            break;
        }
        let Some((name, value)) = line.split_once(':') else {
            continue;
        };
        let name = name.trim();
        let value = value.trim();
        if name.is_empty() || value.is_empty() {
            continue;
        }
        if name.eq_ignore_ascii_case("LOCATION") {
            location = Some(value.to_string());
        } else if name.eq_ignore_ascii_case("ST") {
            st = Some(value.to_string());
        } else if name.eq_ignore_ascii_case("USN") {
            usn = Some(value.to_string());
        } else if name.eq_ignore_ascii_case("CACHE-CONTROL") {
            cache_control = Some(value.to_string());
        } else if name.eq_ignore_ascii_case("SERVER") {
            server = Some(value.to_string());
        }
    }

    let location =
        location.ok_or_else(|| CastError::Ssdp("missing LOCATION header".to_string()))?;
    let st = st.ok_or_else(|| CastError::Ssdp("missing ST header".to_string()))?;
    let usn = usn.ok_or_else(|| CastError::Ssdp("missing USN header".to_string()))?;
    let location = validate_location(&location)?;

    Ok(CastDevice {
        usn,
        st,
        location,
        cache_control,
        server,
        address: peer.map(|addr| addr.to_string()),
    })
}

fn validate_status_line(line: &str) -> Result<(), CastError> {
    if !line.starts_with("HTTP/") {
        return Err(CastError::Ssdp(format!(
            "response does not start with an HTTP status line: {line}"
        )));
    }
    let code = line
        .split_whitespace()
        .nth(1)
        .ok_or_else(|| CastError::Ssdp(format!("status line has no status code: {line}")))?
        .parse::<u16>()
        .map_err(|_| CastError::Ssdp(format!("invalid status code in line: {line}")))?;
    if code != 200 {
        return Err(CastError::Ssdp(format!(
            "unexpected SSDP status code {code}"
        )));
    }
    Ok(())
}

fn validate_location(location: &str) -> Result<String, CastError> {
    let parsed = url::Url::parse(location)
        .map_err(|e| CastError::Ssdp(format!("invalid LOCATION URL {location}: {e}")))?;
    if parsed.scheme() != "http" && parsed.scheme() != "https" {
        return Err(CastError::Ssdp(format!(
            "unsupported LOCATION scheme {location}"
        )));
    }
    Ok(location.to_string())
}

/// Resolves the discovery target: the `OMNIMUSIC_CAST_DISCOVERY_ADDR` override when set and valid,
/// otherwise the standard SSDP multicast address.
pub fn discovery_target() -> SocketAddr {
    let fallback = SocketAddr::from(([239, 255, 255, 250], 1900));
    match std::env::var(DISCOVERY_ADDR_ENV) {
        Ok(raw) => raw.trim().parse::<SocketAddr>().unwrap_or(fallback),
        Err(_) => fallback,
    }
}

/// Discovers DLNA MediaRenderer and DIAL devices reachable within `timeout`.
///
/// Sends `M-SEARCH` requests for both search targets, retransmits them up to
/// [`SSDP_MAX_SENDS`] times and returns responses deduplicated by `USN` in arrival order.
/// Returns an empty list when no device answers or the socket cannot be bound.
pub async fn discover_devices(timeout: Duration) -> Vec<CastDevice> {
    discover_devices_at(discovery_target(), timeout).await
}

/// Returns whether a discovered device advertises the DIAL search target.
pub fn is_dial_device(device: &CastDevice) -> bool {
    device.st.eq_ignore_ascii_case(M_SEARCH_DIAL)
}

/// Discovers DIAL multiscreen devices over SSDP, filtering out non-DIAL renderers.
pub async fn discover_dial_devices(timeout: Duration) -> Vec<CastDevice> {
    discover_devices(timeout)
        .await
        .into_iter()
        .filter(is_dial_device)
        .collect()
}

/// Same as [`discover_devices`] but sends the `M-SEARCH` requests to an explicit target address.
pub async fn discover_devices_at(target: SocketAddr, timeout: Duration) -> Vec<CastDevice> {
    let bind_addr = if target.ip().is_loopback() {
        SocketAddr::from(([127, 0, 0, 1], 0))
    } else {
        SocketAddr::from(([0, 0, 0, 0], 0))
    };
    let socket = match UdpSocket::bind(bind_addr).await {
        Ok(socket) => socket,
        Err(_) => return Vec::new(),
    };
    let requests = [
        build_msearch_request(M_SEARCH_MEDIA_RENDERER),
        build_msearch_request(M_SEARCH_DIAL),
    ];

    let start = Instant::now();
    let deadline = start + timeout;
    let mut next_send = start;
    let mut sends = 0usize;
    let mut devices: Vec<CastDevice> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    let mut buf = [0u8; SSDP_RECV_BUFFER];

    loop {
        let now = Instant::now();
        if now >= deadline {
            break;
        }
        if sends < SSDP_MAX_SENDS && now >= next_send {
            for request in &requests {
                let _ = socket.send_to(request.as_bytes(), target).await;
            }
            sends += 1;
            next_send = now + SSDP_RETRANSMIT_INTERVAL;
        }
        let wake = if sends < SSDP_MAX_SENDS {
            deadline.min(next_send)
        } else {
            deadline
        };
        match timeout_at(wake, socket.recv_from(&mut buf)).await {
            Ok(Ok((len, peer))) => {
                let Some(chunk) = buf.get(..len) else {
                    continue;
                };
                let text = String::from_utf8_lossy(chunk);
                if let Ok(device) = parse_ssdp_response_inner(&text, Some(peer)) {
                    if seen.insert(device.usn.clone()) {
                        devices.push(device);
                    }
                }
            }
            Ok(Err(_)) => {
                // Transient receive error: back off briefly and keep collecting until the deadline.
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
            Err(_) => {
                // Either the next retransmit is due or the discovery window has elapsed.
            }
        }
    }
    devices
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = "HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=1800\r\nEXT:\r\nLOCATION: http://192.168.1.20:49152/description.xml\r\nSERVER: Linux/5.10 UPnP/1.0 MediaRenderer/1.0\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\nUSN: uuid:0f7f8a1c-1c2e-4a76-9d3d-1a2b3c4d5e6f::urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n";

    #[test]
    fn parses_full_response() {
        let device = parse_ssdp_response(SAMPLE).expect("sample response must parse");
        assert_eq!(device.location, "http://192.168.1.20:49152/description.xml");
        assert_eq!(device.st, M_SEARCH_MEDIA_RENDERER);
        assert_eq!(
            device.usn,
            "uuid:0f7f8a1c-1c2e-4a76-9d3d-1a2b3c4d5e6f::urn:schemas-upnp-org:device:MediaRenderer:1"
        );
        assert_eq!(device.cache_control.as_deref(), Some("max-age=1800"));
        assert_eq!(
            device.server.as_deref(),
            Some("Linux/5.10 UPnP/1.0 MediaRenderer/1.0")
        );
        assert!(device.address.is_none());
        let json = serde_json::to_value(&device).expect("serialize device");
        assert_eq!(
            json.get("usn").and_then(|v| v.as_str()),
            Some(device.usn.as_str())
        );
        assert_eq!(
            json.get("location").and_then(|v| v.as_str()),
            Some("http://192.168.1.20:49152/description.xml")
        );
    }

    #[test]
    fn parses_lowercase_headers_and_peer_address() {
        let raw = "HTTP/1.1 200 OK\r\nlocation: http://10.0.0.5:1234/desc.xml\r\nst: urn:dial-multiscreen-org:service:dial:1\r\nusn: uuid:abc::urn:dial-multiscreen-org:service:dial:1\r\ncache-control: max-age=60\r\nserver: Test/1.0\r\n";
        let peer: SocketAddr = "10.0.0.5:1900".parse().expect("peer address");
        let device = parse_ssdp_response_from(raw, peer).expect("lowercase headers parse");
        assert_eq!(device.location, "http://10.0.0.5:1234/desc.xml");
        assert_eq!(device.st, M_SEARCH_DIAL);
        assert_eq!(
            device.usn,
            "uuid:abc::urn:dial-multiscreen-org:service:dial:1"
        );
        assert_eq!(device.address.as_deref(), Some("10.0.0.5:1900"));
    }

    #[test]
    fn rejects_missing_headers() {
        let no_location = "HTTP/1.1 200 OK\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\nUSN: uuid:1\r\n\r\n";
        assert!(matches!(
            parse_ssdp_response(no_location),
            Err(CastError::Ssdp(_))
        ));

        let no_usn = "HTTP/1.1 200 OK\r\nLOCATION: http://10.0.0.5:1/d.xml\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n";
        assert!(matches!(
            parse_ssdp_response(no_usn),
            Err(CastError::Ssdp(_))
        ));

        let no_st = "HTTP/1.1 200 OK\r\nLOCATION: http://10.0.0.5:1/d.xml\r\nUSN: uuid:1\r\n\r\n";
        assert!(matches!(
            parse_ssdp_response(no_st),
            Err(CastError::Ssdp(_))
        ));
    }

    #[test]
    fn rejects_non_response_and_error_status() {
        let notify = "NOTIFY * HTTP/1.1\r\nLOCATION: http://10.0.0.5:1/d.xml\r\nST: upnp:rootdevice\r\nUSN: uuid:1\r\n\r\n";
        assert!(matches!(
            parse_ssdp_response(notify),
            Err(CastError::Ssdp(_))
        ));

        let not_found = "HTTP/1.1 404 Not Found\r\nLOCATION: http://10.0.0.5:1/d.xml\r\nST: upnp:rootdevice\r\nUSN: uuid:1\r\n\r\n";
        assert!(matches!(
            parse_ssdp_response(not_found),
            Err(CastError::Ssdp(_))
        ));

        let bad_location =
            "HTTP/1.1 200 OK\r\nLOCATION: not a url\r\nST: upnp:rootdevice\r\nUSN: uuid:1\r\n\r\n";
        assert!(matches!(
            parse_ssdp_response(bad_location),
            Err(CastError::Ssdp(_))
        ));
    }

    #[test]
    fn builds_msearch_requests() {
        let request = build_msearch_request(M_SEARCH_MEDIA_RENDERER);
        assert!(request.starts_with("M-SEARCH * HTTP/1.1\r\n"));
        assert!(request.contains("HOST: 239.255.255.250:1900\r\n"));
        assert!(request.contains("MAN: \"ssdp:discover\"\r\n"));
        assert!(request.contains("MX: 2\r\n"));
        assert!(request.contains("ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n"));
        assert!(request.ends_with("\r\n\r\n"));
        assert_eq!(request.matches("\r\n").count(), 7);
    }
}
