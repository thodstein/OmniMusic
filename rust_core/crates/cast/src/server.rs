//! Local LAN HTTP media server used to expose audio to DLNA renderers.
//!
//! Every route lives under a random bearer token path prefix (`/<token>/<name>`) so that
//! only URLs explicitly handed to the renderer are retrievable. The server never logs
//! request paths or tokens. Local files are served with full HTTP Range support; remote
//! URLs are streamed through a client configured without an overall request timeout.

use std::collections::HashMap;
use std::io::SeekFrom;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::path::{Path, PathBuf};
use std::sync::{Arc, RwLock};
use std::time::Duration;

use axum::body::Body;
use axum::extract::{Path as AxumPath, State};
use axum::http::{header, HeaderMap, Method, StatusCode};
use axum::response::Response;
use axum::routing::get;
use axum::Router;
use tokio::io::{AsyncReadExt, AsyncSeekExt};
use tokio::net::TcpListener;
use tokio::sync::oneshot;
use tokio::task::JoinHandle;
use tokio_util::io::ReaderStream;
use uuid::Uuid;

use crate::error::CastError;

const READ_CHUNK_BYTES: usize = 64 * 1024;
const PROXY_CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
const SHUTDOWN_TIMEOUT: Duration = Duration::from_secs(5);
const SERVER_USER_AGENT: &str = "OmniMusicCast/0.7";

/// Incoming request headers forwarded to a proxied upstream URL.
const FORWARD_REQUEST_HEADERS: [&str; 5] = [
    "range",
    "if-range",
    "if-modified-since",
    "if-none-match",
    "accept",
];
/// Upstream response headers passed back to the renderer.
const FORWARD_RESPONSE_HEADERS: [&str; 7] = [
    "content-type",
    "content-length",
    "content-range",
    "accept-ranges",
    "last-modified",
    "etag",
    "content-disposition",
];

#[derive(Debug, Clone)]
enum MediaSource {
    File(PathBuf),
    Proxy(String),
}

#[derive(Clone)]
struct ServerState {
    token: String,
    routes: Arc<RwLock<HashMap<String, MediaSource>>>,
    client: reqwest::Client,
}

struct RunningServer {
    port: u16,
    shutdown: Option<oneshot::Sender<()>>,
    handle: JoinHandle<()>,
}

/// Local HTTP server exposing registered files and proxied URLs under a random token path.
///
/// ```no_run
/// use cast::LocalMediaServer;
///
/// # async fn demo() -> Result<(), cast::CastError> {
/// let mut server = LocalMediaServer::new(0);
/// server.add_file("track.mp3", "C:/music/track.mp3")?;
/// let server = server.start().await?;
/// let url = server.base_url_for("track.mp3");
/// server.stop().await?;
/// # let _ = url;
/// # Ok(())
/// # }
/// ```
pub struct LocalMediaServer {
    token: String,
    requested_port: u16,
    bind_addr: IpAddr,
    advertised_host: Option<IpAddr>,
    routes: Arc<RwLock<HashMap<String, MediaSource>>>,
    client: Option<reqwest::Client>,
    running: Option<RunningServer>,
}

impl LocalMediaServer {
    /// Creates a server bound to `0.0.0.0:<port>` (port `0` picks a free port).
    pub fn new(port: u16) -> Self {
        Self::bound_to(port, IpAddr::V4(Ipv4Addr::UNSPECIFIED))
    }

    /// Creates a server bound to `127.0.0.1:<port>`, suitable for loopback tests.
    pub fn loopback(port: u16) -> Self {
        Self::bound_to(port, IpAddr::V4(Ipv4Addr::LOCALHOST))
    }

    fn bound_to(port: u16, bind_addr: IpAddr) -> Self {
        Self {
            token: Uuid::new_v4().simple().to_string(),
            requested_port: port,
            bind_addr,
            advertised_host: None,
            routes: Arc::new(RwLock::new(HashMap::new())),
            client: None,
            running: None,
        }
    }

    /// Overrides the local bind address (default `0.0.0.0`).
    pub fn with_bind_addr(mut self, addr: IpAddr) -> Self {
        self.bind_addr = addr;
        self
    }

    /// Overrides the host advertised in `base_url()` (useful behind NAT or in tests).
    pub fn with_advertised_host(mut self, host: IpAddr) -> Self {
        self.advertised_host = Some(host);
        self
    }

    /// Uses a custom HTTP client for proxied remote URLs.
    ///
    /// The default client has only a connect timeout and no overall request timeout so
    /// long live streams are not cut off.
    pub fn with_client(mut self, client: reqwest::Client) -> Self {
        self.client = Some(client);
        self
    }

    /// Registers a local file under `name`.
    pub fn add_file(&self, name: &str, path: impl AsRef<Path>) -> Result<(), CastError> {
        self.insert_route(name, MediaSource::File(path.as_ref().to_path_buf()))
    }

    /// Registers a remote `http`/`https` URL to be streamed under `name`.
    pub fn add_proxy(&self, name: &str, url: impl Into<String>) -> Result<(), CastError> {
        let url = url.into();
        let parsed = url::Url::parse(&url).map_err(|e| CastError::Url(format!("{url}: {e}")))?;
        if !matches!(parsed.scheme(), "http" | "https") {
            return Err(CastError::Url(format!(
                "unsupported proxy scheme: {}",
                parsed.scheme()
            )));
        }
        self.insert_route(name, MediaSource::Proxy(url))
    }

    fn insert_route(&self, name: &str, source: MediaSource) -> Result<(), CastError> {
        let normalized = normalize_name(name)?;
        let mut guard = self
            .routes
            .write()
            .map_err(|_| CastError::Server("route table lock poisoned".to_string()))?;
        guard.insert(normalized, source);
        Ok(())
    }

    /// Random bearer token used as the path prefix.
    pub fn token(&self) -> &str {
        &self.token
    }

    /// Bound port once started, or the requested port before `start()`.
    pub fn port(&self) -> u16 {
        self.running
            .as_ref()
            .map(|running| running.port)
            .unwrap_or(self.requested_port)
    }

    /// Local LAN base URL (`http://<lan-ip>:<port>/<token>`).
    ///
    /// Falls back to `127.0.0.1` when no LAN interface is available or the server is
    /// bound to loopback.
    pub fn base_url(&self) -> String {
        let ip = self.advertised_ip();
        let host = match ip {
            IpAddr::V4(v4) => v4.to_string(),
            IpAddr::V6(v6) => format!("[{v6}]"),
        };
        format!("http://{host}:{}/{}/", self.port(), self.token)
    }

    /// Full URL for a registered media `name`, with path-segment encoding applied.
    pub fn base_url_for(&self, name: &str) -> String {
        format!(
            "{}{}",
            self.base_url(),
            encode_path_segment(name.trim_start_matches('/'))
        )
    }

    fn advertised_ip(&self) -> IpAddr {
        if let Some(host) = self.advertised_host {
            return host;
        }
        if self.bind_addr.is_loopback() {
            return self.bind_addr;
        }
        if !self.bind_addr.is_unspecified() {
            return self.bind_addr;
        }
        detect_lan_ip().unwrap_or(IpAddr::V4(Ipv4Addr::LOCALHOST))
    }

    /// Binds the listener and starts serving in a background tokio task.
    pub async fn start(mut self) -> Result<Self, CastError> {
        let client = match self.client.take() {
            Some(client) => client,
            None => reqwest::Client::builder()
                .connect_timeout(PROXY_CONNECT_TIMEOUT)
                .user_agent(SERVER_USER_AGENT)
                .build()
                .map_err(|e| CastError::Server(format!("failed to build proxy client: {e}")))?,
        };
        let state = ServerState {
            token: self.token.clone(),
            routes: Arc::clone(&self.routes),
            client,
        };
        let router = Router::new()
            .route("/{token}/{*name}", get(handle_media))
            .with_state(state);
        let bind = SocketAddr::new(self.bind_addr, self.requested_port);
        let listener = TcpListener::bind(bind)
            .await
            .map_err(|e| CastError::Server(format!("failed to bind {bind}: {e}")))?;
        let port = listener
            .local_addr()
            .map_err(|e| CastError::Server(format!("failed to read bound address: {e}")))?
            .port();
        let (shutdown_tx, shutdown_rx) = oneshot::channel::<()>();
        let handle = tokio::spawn(async move {
            let server = axum::serve(listener, router).with_graceful_shutdown(async move {
                let _ = shutdown_rx.await;
            });
            let _ = server.await;
        });
        self.running = Some(RunningServer {
            port,
            shutdown: Some(shutdown_tx),
            handle,
        });
        Ok(self)
    }

    /// Gracefully stops the server and awaits the accept loop.
    pub async fn stop(mut self) -> Result<(), CastError> {
        if let Some(mut running) = self.running.take() {
            if let Some(tx) = running.shutdown.take() {
                let _ = tx.send(());
            }
            match tokio::time::timeout(SHUTDOWN_TIMEOUT, running.handle).await {
                Ok(Ok(())) => {}
                Ok(Err(e)) => {
                    return Err(CastError::Server(format!("server task failed: {e}")));
                }
                Err(_) => {
                    return Err(CastError::Server(
                        "server did not shut down in time".to_string(),
                    ));
                }
            }
        }
        Ok(())
    }
}

impl Drop for LocalMediaServer {
    fn drop(&mut self) {
        if let Some(mut running) = self.running.take() {
            if let Some(tx) = running.shutdown.take() {
                let _ = tx.send(());
            }
            running.handle.abort();
        }
    }
}

fn normalize_name(name: &str) -> Result<String, CastError> {
    let trimmed = name.trim().trim_start_matches('/');
    if trimmed.is_empty()
        || trimmed
            .chars()
            .any(|ch| ch.is_control() || ch == '?' || ch == '#')
    {
        return Err(CastError::InvalidName(name.to_string()));
    }
    Ok(trimmed.to_string())
}

/// Percent-encodes a single URL path segment (letters, digits and `-._~` stay literal).
pub fn encode_path_segment(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for byte in input.as_bytes() {
        let unreserved = byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~');
        if unreserved {
            out.push(*byte as char);
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

/// Maps a media file name to its MIME type based on the extension.
pub fn content_type_for_name(name: &str) -> &'static str {
    let extension = match name.rsplit_once('.') {
        Some((_, ext)) => ext.to_ascii_lowercase(),
        None => String::new(),
    };
    match extension.as_str() {
        "mp3" => "audio/mpeg",
        "flac" => "audio/flac",
        "m4a" | "mp4" => "audio/mp4",
        "aac" => "audio/aac",
        "ogg" | "oga" | "opus" => "audio/ogg",
        "wav" => "audio/wav",
        "jpg" | "jpeg" => "image/jpeg",
        "png" => "image/png",
        _ => "application/octet-stream",
    }
}

/// Best-effort discovery of a non-loopback LAN IP address.
///
/// Prefers private IPv4 addresses, then any global IPv4, then non-link-local IPv6.
/// Returns `None` when no suitable interface is present.
pub fn detect_lan_ip() -> Option<IpAddr> {
    let interfaces = if_addrs::get_if_addrs().ok()?;
    let mut fallback_v4: Option<IpAddr> = None;
    let mut fallback_v6: Option<IpAddr> = None;
    for interface in interfaces {
        let ip = interface.ip();
        if ip.is_loopback() || ip.is_unspecified() {
            continue;
        }
        match ip {
            IpAddr::V4(v4) => {
                if v4.is_link_local() {
                    continue;
                }
                if v4.is_private() {
                    return Some(IpAddr::V4(v4));
                }
                if fallback_v4.is_none() {
                    fallback_v4 = Some(IpAddr::V4(v4));
                }
            }
            IpAddr::V6(v6) => {
                if is_ipv6_link_local(v6) {
                    continue;
                }
                if fallback_v6.is_none() {
                    fallback_v6 = Some(IpAddr::V6(v6));
                }
            }
        }
    }
    fallback_v4.or(fallback_v6)
}

fn is_ipv6_link_local(address: Ipv6Addr) -> bool {
    (address.segments()[0] & 0xffc0) == 0xfe80
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum RangeDecision {
    Full,
    Partial { start: u64, end_inclusive: u64 },
    Unsatisfiable,
}

fn parse_range(header: Option<&str>, total: u64) -> RangeDecision {
    let Some(raw) = header else {
        return RangeDecision::Full;
    };
    let Some((unit, specs)) = raw.trim().split_once('=') else {
        return RangeDecision::Full;
    };
    if !unit.trim().eq_ignore_ascii_case("bytes") {
        return RangeDecision::Full;
    }
    let Some(first_spec) = specs
        .split(',')
        .next()
        .map(str::trim)
        .filter(|spec| !spec.is_empty())
    else {
        return RangeDecision::Full;
    };
    let Some((start_part, end_part)) = first_spec.split_once('-') else {
        return RangeDecision::Full;
    };
    let start_part = start_part.trim();
    let end_part = end_part.trim();
    if start_part.is_empty() {
        let Ok(suffix) = end_part.parse::<u64>() else {
            return RangeDecision::Full;
        };
        if suffix == 0 || total == 0 {
            return RangeDecision::Unsatisfiable;
        }
        let start = total.saturating_sub(suffix);
        RangeDecision::Partial {
            start,
            end_inclusive: total - 1,
        }
    } else if end_part.is_empty() {
        let Ok(start) = start_part.parse::<u64>() else {
            return RangeDecision::Full;
        };
        if total == 0 || start >= total {
            return RangeDecision::Unsatisfiable;
        }
        RangeDecision::Partial {
            start,
            end_inclusive: total - 1,
        }
    } else {
        let (Ok(start), Ok(end)) = (start_part.parse::<u64>(), end_part.parse::<u64>()) else {
            return RangeDecision::Full;
        };
        if start > end {
            return RangeDecision::Full;
        }
        if total == 0 || start >= total {
            return RangeDecision::Unsatisfiable;
        }
        RangeDecision::Partial {
            start,
            end_inclusive: end.min(total - 1),
        }
    }
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (left, right) in a.iter().zip(b.iter()) {
        diff |= left ^ right;
    }
    diff == 0
}

async fn handle_media(
    State(state): State<ServerState>,
    AxumPath((token, name)): AxumPath<(String, String)>,
    method: Method,
    headers: HeaderMap,
) -> Response {
    if !constant_time_eq(token.as_bytes(), state.token.as_bytes()) {
        return status_only(StatusCode::NOT_FOUND);
    }
    let source = match state.routes.read() {
        Ok(routes) => routes.get(&name).cloned(),
        Err(_) => return status_only(StatusCode::INTERNAL_SERVER_ERROR),
    };
    let Some(source) = source else {
        return status_only(StatusCode::NOT_FOUND);
    };
    let head = method == Method::HEAD;
    match source {
        MediaSource::File(path) => serve_file(&path, &name, head, &headers).await,
        MediaSource::Proxy(url) => serve_proxy(&state.client, &url, head, &headers).await,
    }
}

async fn serve_file(path: &Path, name: &str, head: bool, headers: &HeaderMap) -> Response {
    let metadata = match tokio::fs::metadata(path).await {
        Ok(metadata) if metadata.is_file() => metadata,
        _ => return status_only(StatusCode::NOT_FOUND),
    };
    let total = metadata.len();
    let content_type = content_type_for_name(name);
    let range_header = headers
        .get(header::RANGE)
        .and_then(|value| value.to_str().ok());
    match parse_range(range_header, total) {
        RangeDecision::Full => {
            let out_headers = file_headers(content_type, total);
            if head {
                return build_response(StatusCode::OK, out_headers, Body::empty());
            }
            match open_stream(path, 0, total).await {
                Ok(body) => build_response(StatusCode::OK, out_headers, body),
                Err(response) => response,
            }
        }
        RangeDecision::Partial {
            start,
            end_inclusive,
        } => {
            let length = end_inclusive - start + 1;
            let mut out_headers = file_headers(content_type, length);
            out_headers.push((
                "content-range",
                format!("bytes {start}-{end_inclusive}/{total}"),
            ));
            if head {
                return build_response(StatusCode::PARTIAL_CONTENT, out_headers, Body::empty());
            }
            match open_stream(path, start, length).await {
                Ok(body) => build_response(StatusCode::PARTIAL_CONTENT, out_headers, body),
                Err(response) => response,
            }
        }
        RangeDecision::Unsatisfiable => range_not_satisfiable(total),
    }
}

fn file_headers(content_type: &str, length: u64) -> Vec<(&'static str, String)> {
    vec![
        ("content-type", content_type.to_string()),
        ("content-length", length.to_string()),
        ("accept-ranges", "bytes".to_string()),
        ("cache-control", "no-store".to_string()),
    ]
}

async fn open_stream(path: &Path, start: u64, length: u64) -> Result<Body, Response> {
    let mut file = tokio::fs::File::open(path).await.map_err(|error| {
        if error.kind() == std::io::ErrorKind::NotFound {
            status_only(StatusCode::NOT_FOUND)
        } else {
            status_only(StatusCode::INTERNAL_SERVER_ERROR)
        }
    })?;
    if start > 0 {
        file.seek(SeekFrom::Start(start))
            .await
            .map_err(|_| status_only(StatusCode::INTERNAL_SERVER_ERROR))?;
    }
    let reader = file.take(length);
    Ok(Body::from_stream(ReaderStream::with_capacity(
        reader,
        READ_CHUNK_BYTES,
    )))
}

async fn serve_proxy(
    client: &reqwest::Client,
    url: &str,
    head: bool,
    headers: &HeaderMap,
) -> Response {
    let mut request = if head {
        client.head(url)
    } else {
        client.get(url)
    };
    for name in FORWARD_REQUEST_HEADERS {
        if let Some(value) = headers.get(name).and_then(|value| value.to_str().ok()) {
            request = request.header(name, value);
        }
    }
    let upstream = match request.send().await {
        Ok(response) => response,
        Err(_) => return status_only(StatusCode::BAD_GATEWAY),
    };
    let status =
        StatusCode::from_u16(upstream.status().as_u16()).unwrap_or(StatusCode::BAD_GATEWAY);
    let mut out_headers: Vec<(&'static str, String)> = Vec::new();
    for name in FORWARD_RESPONSE_HEADERS {
        if let Some(value) = upstream
            .headers()
            .get(name)
            .and_then(|value| value.to_str().ok())
        {
            out_headers.push((name, value.to_string()));
        }
    }
    let body = if head {
        Body::empty()
    } else {
        Body::from_stream(upstream.bytes_stream())
    };
    build_response(status, out_headers, body)
}

fn range_not_satisfiable(total: u64) -> Response {
    build_response(
        StatusCode::RANGE_NOT_SATISFIABLE,
        vec![
            ("content-range", format!("bytes */{total}")),
            ("accept-ranges", "bytes".to_string()),
        ],
        Body::empty(),
    )
}

fn build_response(
    status: StatusCode,
    headers: Vec<(&'static str, String)>,
    body: Body,
) -> Response {
    let mut builder = Response::builder().status(status);
    for (name, value) in headers {
        builder = builder.header(name, value);
    }
    builder
        .body(body)
        .unwrap_or_else(|_| status_only(StatusCode::INTERNAL_SERVER_ERROR))
}

fn status_only(status: StatusCode) -> Response {
    let mut response = Response::new(Body::empty());
    *response.status_mut() = status;
    response
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn range_parsing_covers_all_forms() {
        assert_eq!(parse_range(None, 100), RangeDecision::Full);
        assert_eq!(parse_range(Some("items=0-5"), 100), RangeDecision::Full);
        assert_eq!(
            parse_range(Some("bytes=0-9"), 100),
            RangeDecision::Partial {
                start: 0,
                end_inclusive: 9
            }
        );
        assert_eq!(
            parse_range(Some("bytes=40-59"), 100),
            RangeDecision::Partial {
                start: 40,
                end_inclusive: 59
            }
        );
        assert_eq!(
            parse_range(Some("bytes=90-200"), 100),
            RangeDecision::Partial {
                start: 90,
                end_inclusive: 99
            }
        );
        assert_eq!(
            parse_range(Some("bytes=90-"), 100),
            RangeDecision::Partial {
                start: 90,
                end_inclusive: 99
            }
        );
        assert_eq!(
            parse_range(Some("bytes=-10"), 100),
            RangeDecision::Partial {
                start: 90,
                end_inclusive: 99
            }
        );
        assert_eq!(
            parse_range(Some("bytes=-500"), 100),
            RangeDecision::Partial {
                start: 0,
                end_inclusive: 99
            }
        );
        assert_eq!(
            parse_range(Some("bytes=0-9, 20-29"), 100),
            RangeDecision::Partial {
                start: 0,
                end_inclusive: 9
            }
        );
        assert_eq!(
            parse_range(Some("bytes=100-150"), 100),
            RangeDecision::Unsatisfiable
        );
        assert_eq!(
            parse_range(Some("bytes=100-"), 100),
            RangeDecision::Unsatisfiable
        );
        assert_eq!(
            parse_range(Some("bytes=-0"), 100),
            RangeDecision::Unsatisfiable
        );
        assert_eq!(
            parse_range(Some("bytes=0-5"), 0),
            RangeDecision::Unsatisfiable
        );
        assert_eq!(parse_range(Some("bytes=abc"), 100), RangeDecision::Full);
        assert_eq!(parse_range(Some("bytes=9-3"), 100), RangeDecision::Full);
        assert_eq!(parse_range(Some("bytes="), 100), RangeDecision::Full);
        assert_eq!(parse_range(Some("garbage"), 100), RangeDecision::Full);
    }

    #[test]
    fn content_types_by_extension() {
        assert_eq!(content_type_for_name("track.mp3"), "audio/mpeg");
        assert_eq!(content_type_for_name("track.FLAC"), "audio/flac");
        assert_eq!(content_type_for_name("a.m4a"), "audio/mp4");
        assert_eq!(content_type_for_name("a.aac"), "audio/aac");
        assert_eq!(content_type_for_name("a.ogg"), "audio/ogg");
        assert_eq!(content_type_for_name("a.opus"), "audio/ogg");
        assert_eq!(content_type_for_name("a.wav"), "audio/wav");
        assert_eq!(content_type_for_name("cover.jpg"), "image/jpeg");
        assert_eq!(
            content_type_for_name("noextension"),
            "application/octet-stream"
        );
        assert_eq!(
            content_type_for_name("dir.v1/noextension"),
            "application/octet-stream"
        );
    }

    #[test]
    fn encodes_path_segments() {
        assert_eq!(encode_path_segment("track-01.mp3"), "track-01.mp3");
        assert_eq!(encode_path_segment("My Song.flac"), "My%20Song.flac");
        assert_eq!(encode_path_segment("a/b?c#d"), "a%2Fb%3Fc%23d");
        assert_eq!(
            encode_path_segment("Песня.flac"),
            "%D0%9F%D0%B5%D1%81%D0%BD%D1%8F.flac"
        );
    }

    #[test]
    fn validates_route_names() {
        assert!(normalize_name("track.mp3").is_ok());
        assert_eq!(
            normalize_name("/sub dir/track.mp3").expect("name"),
            "sub dir/track.mp3"
        );
        assert!(matches!(
            normalize_name("   "),
            Err(CastError::InvalidName(_))
        ));
        assert!(matches!(
            normalize_name("a?b"),
            Err(CastError::InvalidName(_))
        ));
        assert!(matches!(
            normalize_name("a#b"),
            Err(CastError::InvalidName(_))
        ));
        assert!(matches!(
            normalize_name("a\nb"),
            Err(CastError::InvalidName(_))
        ));
    }

    #[test]
    fn loopback_server_url_shape() {
        let server = LocalMediaServer::loopback(0);
        assert_eq!(server.token().len(), 32);
        assert_eq!(server.port(), 0);
        assert_eq!(
            server.base_url(),
            format!("http://127.0.0.1:0/{}/", server.token())
        );
        assert_eq!(
            server.base_url_for("My Song.flac"),
            format!("http://127.0.0.1:0/{}/My%20Song.flac", server.token())
        );
    }

    #[test]
    fn advertised_host_overrides_bind_address() {
        let v4 = LocalMediaServer::new(0)
            .with_advertised_host(IpAddr::V4(Ipv4Addr::new(192, 168, 1, 50)));
        assert!(v4.base_url().starts_with("http://192.168.1.50:0/"));
        let v6 =
            LocalMediaServer::loopback(8080).with_advertised_host(IpAddr::V6(Ipv6Addr::LOCALHOST));
        assert_eq!(v6.base_url(), format!("http://[::1]:8080/{}/", v6.token()));
    }

    #[test]
    fn default_server_uses_lan_or_loopback_host() {
        let server = LocalMediaServer::new(4040);
        let url = server.base_url();
        assert!(url.starts_with("http://"), "unexpected url: {url}");
        assert!(url.ends_with(&format!(":4040/{}/", server.token())));
        match detect_lan_ip() {
            Some(ip) if !ip.is_loopback() => {
                let expected_host = match ip {
                    IpAddr::V4(v4) => v4.to_string(),
                    IpAddr::V6(v6) => format!("[{v6}]"),
                };
                assert_eq!(
                    url,
                    format!("http://{expected_host}:4040/{}/", server.token())
                );
            }
            _ => assert!(
                url.starts_with("http://127.0.0.1:4040/"),
                "unexpected url: {url}"
            ),
        }
    }

    #[test]
    fn rejects_non_http_proxy_scheme() {
        let server = LocalMediaServer::loopback(0);
        assert!(matches!(
            server.add_proxy("file", "file:///etc/passwd"),
            Err(CastError::Url(_))
        ));
        assert!(server
            .add_proxy("remote", "http://127.0.0.1:1/live.mp3")
            .is_ok());
    }

    #[test]
    fn token_comparison_is_exact() {
        assert!(constant_time_eq(b"abc", b"abc"));
        assert!(!constant_time_eq(b"abc", b"abd"));
        assert!(!constant_time_eq(b"abc", b"abcd"));
    }
}
