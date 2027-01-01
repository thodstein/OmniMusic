//! Loopback decrypting HTTP proxy for Deezer BF_CBC_STRIPE streams.
//!
//! A single axum server is started lazily on `127.0.0.1:0`. Each encrypted
//! `DeezerStreamPlan` registers a random UUID route
//! `http://127.0.0.1:<port>/d/<uuid>/<media_track_id>.<ext>`; GET/HEAD requests
//! stream plaintext to the player/downloader with byte-Range support. Range
//! offsets are identity offsets (cipher is 1:1) and upstream requests are
//! aligned to 2048-byte stripe chunks so decryption always starts at a chunk
//! boundary.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use axum::body::Body;
use axum::extract::{Path, State};
use axum::http::{header, HeaderMap, Method, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::Router;
use network::{NetworkClient, NetworkError};
use tokio::io::AsyncWriteExt;
use tokio_util::io::ReaderStream;

use crate::client::DeezerStreamPlan;
use crate::decrypt::{blowfish_key, decrypt_chunk_cbc, CHUNK_SIZE};

type SharedRoutes = Arc<Mutex<HashMap<String, Arc<ProxyRoute>>>>;

/// Default lifetime of a registered decryption route (matches the 30-minute
/// `AudioStreamResult::expires_at_ms` window).
const ROUTE_TTL_MS: i64 = 30 * 60 * 1000;

/// Hard cap on live routes; expired routes and then the oldest routes are
/// evicted on registration.
const MAX_ROUTES: usize = 256;

struct ProxyRoute {
    network: NetworkClient,
    cdn_url: String,
    content_type: &'static str,
    key: [u8; 16],
    expires_at_ms: i64,
    seq: u64,
}

struct RunningProxy {
    addr: SocketAddr,
    routes: SharedRoutes,
}

static PROXY: OnceLock<Mutex<Option<RunningProxy>>> = OnceLock::new();
static NEXT_ROUTE_SEQ: AtomicU64 = AtomicU64::new(0);

/// Registers a decryption route for an encrypted plan and returns its loopback
/// URL. Unencrypted plans return their CDN URL directly without touching the
/// proxy.
pub fn register_decrypt_route(
    network: NetworkClient,
    plan: &DeezerStreamPlan,
) -> Result<String, String> {
    register_decrypt_route_with_ttl(network, plan, ROUTE_TTL_MS)
}

/// Registers a decryption route with an explicit TTL in milliseconds. Intended
/// for tests and callers that need a shorter retention window.
#[doc(hidden)]
pub fn register_decrypt_route_with_ttl(
    network: NetworkClient,
    plan: &DeezerStreamPlan,
    ttl_ms: i64,
) -> Result<String, String> {
    if plan.cdn_url.trim().is_empty() {
        return Err("Deezer: пустой URL потока".to_string());
    }
    if !plan.encrypted {
        return Ok(plan.cdn_url.clone());
    }
    if plan.media_track_id.trim().is_empty() {
        return Err("Deezer: не указан id трека для расшифровки".to_string());
    }
    let (addr, routes) = ensure_proxy()?;
    let upper = plan.format.to_ascii_uppercase();
    let is_flac = upper.contains("FLAC");
    let ext = if is_flac { "flac" } else { "mp3" };
    let content_type = if is_flac { "audio/flac" } else { "audio/mpeg" };
    let token = uuid::Uuid::new_v4().to_string();
    let now = core_models::now_ms();
    let route = Arc::new(ProxyRoute {
        network,
        cdn_url: plan.cdn_url.clone(),
        content_type,
        key: blowfish_key(&plan.media_track_id),
        expires_at_ms: now.saturating_add(ttl_ms),
        seq: NEXT_ROUTE_SEQ.fetch_add(1, Ordering::Relaxed),
    });
    {
        let mut guard = routes.lock().unwrap_or_else(|e| e.into_inner());
        guard.retain(|_, route| route.expires_at_ms > now);
        while guard.len() >= MAX_ROUTES {
            let oldest = guard
                .iter()
                .min_by_key(|(_, route)| route.seq)
                .map(|(token, _)| token.clone());
            match oldest {
                Some(oldest) => {
                    guard.remove(&oldest);
                }
                None => break,
            }
        }
        guard.insert(token.clone(), route);
    }
    Ok(format!(
        "http://127.0.0.1:{}/d/{}/{}.{}",
        addr.port(),
        token,
        plan.media_track_id,
        ext
    ))
}

/// Removes every registered decryption route without stopping the loopback
/// server. Called by the facade on logout or ARL change.
pub fn clear_decrypt_routes() {
    let routes = PROXY.get().and_then(|cell| {
        cell.lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
            .map(|running| running.routes.clone())
    });
    if let Some(routes) = routes {
        routes.lock().unwrap_or_else(|e| e.into_inner()).clear();
    }
}

fn ensure_proxy() -> Result<(SocketAddr, SharedRoutes), String> {
    let cell = PROXY.get_or_init(|| Mutex::new(None));
    let mut guard = cell.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(running) = guard.as_ref() {
        return Ok((running.addr, running.routes.clone()));
    }
    let routes: SharedRoutes = Arc::new(Mutex::new(HashMap::new()));
    let routes_for_thread = routes.clone();
    let (tx, rx) = std::sync::mpsc::channel::<Result<SocketAddr, String>>();
    std::thread::Builder::new()
        .name("deezer-decrypt-proxy".to_string())
        .spawn(move || {
            let runtime = match tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
            {
                Ok(runtime) => runtime,
                Err(err) => {
                    let _ = tx.send(Err(format!(
                        "Deezer: не удалось запустить runtime локального прокси: {err}"
                    )));
                    return;
                }
            };
            runtime.block_on(async move {
                let listener = match tokio::net::TcpListener::bind(("127.0.0.1", 0)).await {
                    Ok(listener) => listener,
                    Err(err) => {
                        let _ = tx.send(Err(format!(
                            "Deezer: не удалось открыть локальный прокси: {err}"
                        )));
                        return;
                    }
                };
                let addr = match listener.local_addr() {
                    Ok(addr) => addr,
                    Err(err) => {
                        let _ = tx.send(Err(format!(
                            "Deezer: не удалось определить адрес локального прокси: {err}"
                        )));
                        return;
                    }
                };
                if !addr.ip().is_loopback() {
                    let _ = tx.send(Err(
                        "Deezer: локальный прокси обязан слушать только loopback".to_string(),
                    ));
                    return;
                }
                let app = Router::new()
                    .route(
                        "/d/{token}/{file}",
                        get(handle_download).head(handle_download),
                    )
                    .with_state(routes_for_thread);
                let _ = tx.send(Ok(addr));
                let _ = axum::serve(listener, app).await;
            });
        })
        .map_err(|err| format!("Deezer: не удалось запустить поток локального прокси: {err}"))?;
    let addr = match rx.recv_timeout(Duration::from_secs(5)) {
        Ok(Ok(addr)) => addr,
        Ok(Err(err)) => return Err(err),
        Err(_) => return Err("Deezer: локальный прокси не запустился вовремя".to_string()),
    };
    *guard = Some(RunningProxy {
        addr,
        routes: routes.clone(),
    });
    Ok((addr, routes))
}

#[derive(Debug, Clone, Copy)]
struct RequestRange {
    start: u64,
    end: Option<u64>,
}

fn parse_request_range(headers: &HeaderMap) -> Result<Option<RequestRange>, ()> {
    let Some(value) = headers.get(header::RANGE) else {
        return Ok(None);
    };
    let raw = value.to_str().map_err(|_| ())?.trim();
    let Some((unit, rest)) = raw.split_once('=') else {
        // Not a range spec we understand: ignore it and serve the full resource.
        return Ok(None);
    };
    if !unit.trim().eq_ignore_ascii_case("bytes") {
        // Unknown range unit: per HTTP semantics ignore Range and serve 200.
        return Ok(None);
    }
    let rest = rest.trim();
    if rest.contains(',') {
        // Multiple ranges are not supported; serve the full resource instead.
        return Ok(None);
    }
    let (start_raw, end_raw) = rest.split_once('-').ok_or(())?;
    let start_raw = start_raw.trim();
    let end_raw = end_raw.trim();
    if start_raw.is_empty() {
        // Suffix ranges are not used by the player; serve the full resource.
        return Ok(None);
    }
    let start: u64 = start_raw.parse().map_err(|_| ())?;
    if end_raw.is_empty() {
        Ok(Some(RequestRange { start, end: None }))
    } else {
        let end: u64 = end_raw.parse().map_err(|_| ())?;
        if end < start {
            return Err(());
        }
        Ok(Some(RequestRange {
            start,
            end: Some(end),
        }))
    }
}

struct UpstreamContentRange {
    start: u64,
    total: Option<u64>,
}

fn parse_content_range(value: &str) -> Option<UpstreamContentRange> {
    let (unit, rest) = value.trim().split_once(' ')?;
    if !unit.eq_ignore_ascii_case("bytes") {
        return None;
    }
    let (range_part, total_part) = rest.trim().split_once('/')?;
    let (start_part, _end_part) = range_part.trim().split_once('-')?;
    let start = start_part.trim().parse::<u64>().ok()?;
    let total_part = total_part.trim();
    let total = if total_part == "*" {
        None
    } else {
        Some(total_part.parse::<u64>().ok()?)
    };
    Some(UpstreamContentRange { start, total })
}

fn align_up(value: u64, align: u64) -> u64 {
    let align = align.max(1);
    let remainder = value % align;
    if remainder == 0 {
        value
    } else {
        value.saturating_add(align - remainder)
    }
}

fn bad_gateway() -> Response {
    (StatusCode::BAD_GATEWAY, "Deezer CDN upstream unavailable").into_response()
}

fn range_not_satisfiable(total: Option<u64>) -> Response {
    let mut builder = Response::builder()
        .status(StatusCode::RANGE_NOT_SATISFIABLE)
        .header(header::ACCEPT_RANGES, "bytes");
    if let Some(total) = total {
        builder = builder.header(header::CONTENT_RANGE, format!("bytes */{total}"));
    }
    match builder.body(Body::from("range not satisfiable")) {
        Ok(response) => response,
        Err(_) => StatusCode::RANGE_NOT_SATISFIABLE.into_response(),
    }
}

fn build_response(
    status: StatusCode,
    content_type: &str,
    content_range: Option<String>,
    content_length: Option<u64>,
    body: Body,
) -> Response {
    let mut builder = Response::builder()
        .status(status)
        .header(header::ACCEPT_RANGES, "bytes")
        .header(header::CONTENT_TYPE, content_type);
    if let Some(content_range) = content_range {
        builder = builder.header(header::CONTENT_RANGE, content_range);
    }
    if let Some(content_length) = content_length {
        builder = builder.header(header::CONTENT_LENGTH, content_length.to_string());
    }
    match builder.body(body) {
        Ok(response) => response,
        Err(_) => (StatusCode::INTERNAL_SERVER_ERROR, "response error").into_response(),
    }
}

async fn handle_download(
    State(routes): State<SharedRoutes>,
    Path((token, _file)): Path<(String, String)>,
    method: Method,
    headers: HeaderMap,
) -> Response {
    let now = core_models::now_ms();
    let route = {
        let mut guard = routes.lock().unwrap_or_else(|e| e.into_inner());
        match guard.get(&token) {
            Some(route) if route.expires_at_ms > now => Some(route.clone()),
            Some(_) => {
                guard.remove(&token);
                None
            }
            None => None,
        }
    };
    let Some(route) = route else {
        return (StatusCode::NOT_FOUND, "not found").into_response();
    };
    let parsed_range = match parse_request_range(&headers) {
        Ok(range) => range,
        Err(()) => return range_not_satisfiable(None),
    };
    if method == Method::HEAD {
        handle_head(&route, parsed_range).await
    } else {
        handle_get(&route, parsed_range).await
    }
}

async fn request_upstream(
    route: &ProxyRoute,
    range: Option<String>,
) -> Result<reqwest::Response, Response> {
    let mut headers = HashMap::new();
    if let Some(range) = range {
        headers.insert("Range".to_string(), range);
    }
    match route
        .network
        .get_stream_with_headers(&route.cdn_url, &headers)
        .await
    {
        Ok(response) => {
            let status = response.status();
            if status == reqwest::StatusCode::OK || status == reqwest::StatusCode::PARTIAL_CONTENT {
                Ok(response)
            } else {
                Err(bad_gateway())
            }
        }
        Err(NetworkError::HttpStatus(416, _)) => Err(range_not_satisfiable(None)),
        Err(_) => Err(bad_gateway()),
    }
}

fn upstream_start_and_total(
    response: &reqwest::Response,
    requested_aligned_start: u64,
) -> (u64, Option<u64>) {
    let status = response.status();
    let partial = status == reqwest::StatusCode::PARTIAL_CONTENT;
    let mut start = if partial { requested_aligned_start } else { 0 };
    let mut total = None;
    if let Some(content_range) = response
        .headers()
        .get(header::CONTENT_RANGE)
        .and_then(|value| value.to_str().ok())
        .and_then(parse_content_range)
    {
        if partial {
            start = content_range.start;
        }
        total = content_range.total;
    }
    if total.is_none() && !partial {
        total = response.content_length();
    }
    (start, total)
}

async fn handle_get(route: &Arc<ProxyRoute>, parsed_range: Option<RequestRange>) -> Response {
    let want_start = parsed_range.map(|range| range.start).unwrap_or(0);
    let aligned_start = want_start - (want_start % CHUNK_SIZE as u64);
    let upstream_range = match parsed_range {
        Some(RequestRange {
            start: _,
            end: Some(end),
        }) => {
            let aligned_end_excl = align_up(end.saturating_add(1), CHUNK_SIZE as u64);
            Some(format!(
                "bytes={}-{}",
                aligned_start,
                aligned_end_excl.saturating_sub(1)
            ))
        }
        Some(RequestRange { end: None, .. }) => Some(format!("bytes={aligned_start}-")),
        None => None,
    };
    let upstream = match request_upstream(route, upstream_range).await {
        Ok(response) => response,
        Err(response) => return response,
    };
    let upstream_status = upstream.status();
    let (body_start, total) = upstream_start_and_total(&upstream, aligned_start);
    if body_start % CHUNK_SIZE as u64 != 0 || body_start > aligned_start {
        return bad_gateway();
    }

    let (status, content_range, content_length, want_end, stream_want_start) = match parsed_range {
        Some(RequestRange {
            start,
            end: Some(end),
        }) => {
            if let Some(total) = total {
                if start >= total {
                    return range_not_satisfiable(Some(total));
                }
            }
            let effective_end = match total {
                Some(total) => end.min(total.saturating_sub(1)),
                None => end,
            };
            let total_part = total
                .map(|total| total.to_string())
                .unwrap_or_else(|| "*".to_string());
            (
                StatusCode::PARTIAL_CONTENT,
                Some(format!("bytes {start}-{effective_end}/{total_part}")),
                Some(effective_end.saturating_sub(start).saturating_add(1)),
                Some(effective_end),
                want_start,
            )
        }
        Some(RequestRange { start, end: None }) => {
            if upstream_status == reqwest::StatusCode::OK {
                // Upstream ignored the range and returned the full body.
                if let Some(total) = total {
                    if start > 0 {
                        if start >= total {
                            return range_not_satisfiable(Some(total));
                        }
                        // Length is known, so answer the open-ended range with
                        // 206 and skip to `start` while decrypting.
                        (
                            StatusCode::PARTIAL_CONTENT,
                            Some(format!("bytes {start}-{}/{total}", total - 1)),
                            Some(total - start),
                            None,
                            start,
                        )
                    } else {
                        (StatusCode::OK, None, None, None, 0)
                    }
                } else {
                    // Length unknown: only a valid response is the full body
                    // from byte 0 with 200 OK.
                    (StatusCode::OK, None, None, None, 0)
                }
            } else if let Some(total) = total {
                if start >= total {
                    return range_not_satisfiable(Some(total));
                }
                (
                    StatusCode::PARTIAL_CONTENT,
                    Some(format!("bytes {start}-{}/{total}", total - 1)),
                    Some(total - start),
                    None,
                    want_start,
                )
            } else {
                (
                    StatusCode::PARTIAL_CONTENT,
                    Some(format!("bytes {start}-/*")),
                    None,
                    None,
                    want_start,
                )
            }
        }
        None => (StatusCode::OK, None, None, None, want_start),
    };

    let (reader, writer) = tokio::io::duplex(64 * 1024);
    let body = Body::from_stream(ReaderStream::new(reader));
    let key = route.key;
    tokio::spawn(async move {
        stream_decrypted(
            upstream,
            writer,
            key,
            body_start,
            stream_want_start,
            want_end,
        )
        .await;
    });
    build_response(
        status,
        route.content_type,
        content_range,
        content_length,
        body,
    )
}

async fn handle_head(route: &Arc<ProxyRoute>, parsed_range: Option<RequestRange>) -> Response {
    let upstream = match request_upstream(route, Some("bytes=0-0".to_string())).await {
        Ok(response) => response,
        Err(response) => return response,
    };
    let upstream_status = upstream.status();
    let total = upstream
        .headers()
        .get(header::CONTENT_RANGE)
        .and_then(|value| value.to_str().ok())
        .and_then(parse_content_range)
        .and_then(|range| range.total)
        .or_else(|| {
            if upstream_status == reqwest::StatusCode::OK {
                upstream.content_length()
            } else {
                None
            }
        });
    drop(upstream);

    let (status, content_range, content_length) = match parsed_range {
        Some(RequestRange {
            start,
            end: Some(end),
        }) => {
            if let Some(total) = total {
                if start >= total {
                    return range_not_satisfiable(Some(total));
                }
            }
            let effective_end = match total {
                Some(total) => end.min(total.saturating_sub(1)),
                None => end,
            };
            let total_part = total
                .map(|total| total.to_string())
                .unwrap_or_else(|| "*".to_string());
            (
                StatusCode::PARTIAL_CONTENT,
                Some(format!("bytes {start}-{effective_end}/{total_part}")),
                Some(effective_end.saturating_sub(start).saturating_add(1)),
            )
        }
        Some(RequestRange { start, end: None }) => {
            if upstream_status == reqwest::StatusCode::OK && total.is_none() {
                (StatusCode::OK, None, None)
            } else if let Some(total) = total {
                if start >= total {
                    return range_not_satisfiable(Some(total));
                }
                (
                    StatusCode::PARTIAL_CONTENT,
                    Some(format!("bytes {start}-{}/{total}", total - 1)),
                    Some(total - start),
                )
            } else {
                (
                    StatusCode::PARTIAL_CONTENT,
                    Some(format!("bytes {start}-/*")),
                    None,
                )
            }
        }
        None => (StatusCode::OK, None, total),
    };
    build_response(
        status,
        route.content_type,
        content_range,
        content_length,
        Body::empty(),
    )
}

async fn stream_decrypted(
    mut upstream: reqwest::Response,
    mut writer: tokio::io::DuplexStream,
    key: [u8; 16],
    body_start: u64,
    want_start: u64,
    want_end: Option<u64>,
) {
    let mut pending: Vec<u8> = Vec::with_capacity(CHUNK_SIZE);
    let mut chunk_index = body_start / CHUNK_SIZE as u64;
    let mut done = false;
    while !done {
        match upstream.chunk().await {
            Ok(Some(bytes)) => {
                pending.extend_from_slice(&bytes);
                let mut consumed = 0usize;
                while pending.len() - consumed >= CHUNK_SIZE {
                    let chunk = &pending[consumed..consumed + CHUNK_SIZE];
                    let plain = if chunk_index % 3 == 0 {
                        match decrypt_chunk_cbc(&key, chunk) {
                            Ok(plain) => plain,
                            Err(_) => return,
                        }
                    } else {
                        chunk.to_vec()
                    };
                    let absolute = chunk_index.saturating_mul(CHUNK_SIZE as u64);
                    match write_slice(&mut writer, &plain, absolute, want_start, want_end).await {
                        Ok(reached_end) => {
                            if reached_end {
                                done = true;
                                break;
                            }
                        }
                        Err(_) => return,
                    }
                    chunk_index += 1;
                    consumed += CHUNK_SIZE;
                }
                if consumed > 0 {
                    pending.drain(..consumed);
                }
            }
            Ok(None) => {
                if !pending.is_empty() && !done {
                    let absolute = chunk_index.saturating_mul(CHUNK_SIZE as u64);
                    let _ =
                        write_slice(&mut writer, &pending, absolute, want_start, want_end).await;
                }
                break;
            }
            Err(_) => return,
        }
    }
    let _ = writer.shutdown().await;
}

async fn write_slice(
    writer: &mut tokio::io::DuplexStream,
    plain: &[u8],
    absolute_start: u64,
    want_start: u64,
    want_end: Option<u64>,
) -> Result<bool, std::io::Error> {
    if plain.is_empty() {
        return Ok(false);
    }
    let plain_end = absolute_start.saturating_add(plain.len() as u64);
    let emit_start = absolute_start.max(want_start);
    let end_exclusive = match want_end {
        Some(end) => end.saturating_add(1),
        None => u64::MAX,
    };
    let emit_end = plain_end.min(end_exclusive);
    if emit_end > emit_start {
        let from = (emit_start - absolute_start) as usize;
        let to = (emit_end - absolute_start) as usize;
        writer.write_all(&plain[from..to]).await?;
    }
    Ok(want_end.is_some() && plain_end >= end_exclusive)
}
