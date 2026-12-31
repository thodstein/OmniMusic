//! Zero-knowledge encrypted snapshot sync server for OmniMusic.
//!
//! The server only stores:
//! - usernames and client-derived authentication hashes,
//! - random bearer session tokens with expiry,
//! - one opaque encrypted snapshot blob per user (nonce, base64 ciphertext, metadata).
//!
//! It never receives or stores user passwords or plaintext snapshot data.

pub mod tls;

use std::collections::HashMap;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::path::Path;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use axum::extract::rejection::JsonRejection;
use axum::extract::{
    ConnectInfo, DefaultBodyLimit, FromRequest, FromRequestParts, Path as AxumPath, Request, State,
};
use axum::http::header::{
    AUTHORIZATION, CACHE_CONTROL, CONTENT_SECURITY_POLICY, REFERRER_POLICY, RETRY_AFTER,
    STRICT_TRANSPORT_SECURITY, X_CONTENT_TYPE_OPTIONS, X_FRAME_OPTIONS,
};
use axum::http::request::Parts;
use axum::http::{HeaderMap, HeaderValue, StatusCode};
use axum::middleware::{self, Next};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use rusqlite::{params, Connection, ErrorCode, OptionalExtension};
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};

/// Crate/server version reported by `GET /health`.
pub const VERSION: &str = env!("CARGO_PKG_VERSION");

/// Maximum accepted HTTP request body: 20 MiB.
pub const MAX_BODY_BYTES: usize = 20 * 1024 * 1024;

/// Maximum accepted snapshot ciphertext field length: 16 MiB.
pub const MAX_CIPHERTEXT_BYTES: usize = 16 * 1024 * 1024;

/// Session lifetime: 30 days in milliseconds.
const SESSION_TTL_MS: i64 = 30 * 24 * 60 * 60 * 1000;

/// Request timeout for the whole handler pipeline.
const REQUEST_TIMEOUT: Duration = Duration::from_secs(30);

/// Minimum interval between full pruning passes over the rate limiter buckets.
const RATE_LIMIT_PRUNE_INTERVAL: Duration = Duration::from_secs(60);

/// Hard cap on in-memory rate limiter buckets to bound memory use under abuse.
const RATE_LIMIT_MAX_BUCKETS: usize = 16_384;

/// Default per-IP limit for `POST /api/register`: 20 requests per 10 minutes.
pub const DEFAULT_REGISTER_PER_IP_LIMIT: RateLimit = RateLimit::new(20, Duration::from_secs(600));

/// Default per-IP limit for `POST /api/login`: 20 requests per 5 minutes.
pub const DEFAULT_LOGIN_PER_IP_LIMIT: RateLimit = RateLimit::new(20, Duration::from_secs(300));

/// Default per-username limit for `POST /api/login`: 8 attempts per 5 minutes.
pub const DEFAULT_LOGIN_PER_USERNAME_LIMIT: RateLimit = RateLimit::new(8, Duration::from_secs(300));

/// Default per-IP limit for all other `/api/*` routes: 120 requests per minute.
pub const DEFAULT_API_PER_IP_LIMIT: RateLimit = RateLimit::new(120, Duration::from_secs(60));

/// Token-bucket parameters: full burst of `max_requests` refilled over `window`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RateLimit {
    pub max_requests: u32,
    pub window: Duration,
}

impl RateLimit {
    pub const fn new(max_requests: u32, window: Duration) -> Self {
        Self {
            max_requests,
            window,
        }
    }
}

/// Rate limiter configuration. The defaults are conservative and can be overridden
/// with [`build_app_with_config`].
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RateLimitConfig {
    pub register_per_ip: RateLimit,
    pub login_per_ip: RateLimit,
    pub login_per_username: RateLimit,
    pub api_per_ip: RateLimit,
}

impl Default for RateLimitConfig {
    fn default() -> Self {
        Self {
            register_per_ip: DEFAULT_REGISTER_PER_IP_LIMIT,
            login_per_ip: DEFAULT_LOGIN_PER_IP_LIMIT,
            login_per_username: DEFAULT_LOGIN_PER_USERNAME_LIMIT,
            api_per_ip: DEFAULT_API_PER_IP_LIMIT,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
enum BucketKind {
    General,
    Register,
    Login,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
enum BucketKey {
    Ip(IpAddr, BucketKind),
    Username(String),
}

struct TokenBucket {
    tokens: f64,
    capacity: f64,
    last_refill: Instant,
    window: Duration,
}

impl TokenBucket {
    fn new(limit: RateLimit, now: Instant) -> Self {
        let capacity = f64::from(limit.max_requests.max(1));
        Self {
            tokens: capacity,
            capacity,
            last_refill: now,
            window: limit.window,
        }
    }
}

#[derive(Default)]
struct RateLimiterState {
    buckets: HashMap<BucketKey, TokenBucket>,
    last_prune: Option<Instant>,
}

impl RateLimiterState {
    fn check_at(&mut self, key: BucketKey, limit: RateLimit, now: Instant) -> Result<(), Duration> {
        self.prune_if_due(now);
        if !self.buckets.contains_key(&key) {
            if self.buckets.len() >= RATE_LIMIT_MAX_BUCKETS {
                self.evict_oldest();
            }
            self.buckets
                .insert(key.clone(), TokenBucket::new(limit, now));
        }

        let bucket = self
            .buckets
            .get_mut(&key)
            .expect("bucket inserted immediately above");
        let elapsed = now
            .saturating_duration_since(bucket.last_refill)
            .as_secs_f64();
        let window_secs = bucket.window.as_secs_f64().max(f64::EPSILON);
        let refill = elapsed * (bucket.capacity / window_secs);
        bucket.tokens = (bucket.tokens + refill).min(bucket.capacity);
        bucket.last_refill = now;

        if bucket.tokens >= 1.0 {
            bucket.tokens -= 1.0;
            Ok(())
        } else {
            let deficit = 1.0 - bucket.tokens;
            let rate = (bucket.capacity / window_secs).max(f64::EPSILON);
            let wait = Duration::from_secs_f64(deficit / rate);
            Err(wait.max(Duration::from_millis(1)))
        }
    }

    fn reset(&mut self, key: &BucketKey) {
        self.buckets.remove(key);
    }

    fn prune_if_due(&mut self, now: Instant) {
        let due = match self.last_prune {
            Some(last) => now.saturating_duration_since(last) >= RATE_LIMIT_PRUNE_INTERVAL,
            None => true,
        };
        if !due {
            return;
        }
        self.last_prune = Some(now);
        self.buckets
            .retain(|_, bucket| now.saturating_duration_since(bucket.last_refill) < bucket.window);
    }

    fn evict_oldest(&mut self) {
        let oldest = self
            .buckets
            .iter()
            .min_by_key(|(_, bucket)| bucket.last_refill)
            .map(|(key, _)| key.clone());
        if let Some(key) = oldest {
            self.buckets.remove(&key);
        }
    }
}

struct RateLimiter {
    inner: Mutex<RateLimiterState>,
}

impl RateLimiter {
    fn new() -> Self {
        Self {
            inner: Mutex::new(RateLimiterState::default()),
        }
    }

    fn check(&self, key: BucketKey, limit: RateLimit) -> Result<(), Duration> {
        self.with_state(|state| state.check_at(key, limit, Instant::now()))
    }

    fn reset(&self, key: &BucketKey) {
        self.with_state(|state| state.reset(key));
    }

    fn with_state<T>(&self, f: impl FnOnce(&mut RateLimiterState) -> T) -> T {
        let mut guard = self.inner.lock().unwrap_or_else(|err| err.into_inner());
        f(&mut guard)
    }
}

const NONCE_HEX_LEN: usize = 48;
const AUTH_HASH_HEX_LEN: usize = 64;
const TOKEN_RANDOM_BYTES: usize = 32;

const SCHEMA_SQL: &str = r#"
PRAGMA journal_mode = WAL;
PRAGMA foreign_keys = ON;
PRAGMA busy_timeout = 5000;
PRAGMA synchronous = NORMAL;

CREATE TABLE IF NOT EXISTS users (
    username TEXT PRIMARY KEY NOT NULL,
    auth_hash_hex TEXT NOT NULL,
    created_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS sessions (
    token TEXT PRIMARY KEY NOT NULL,
    username TEXT NOT NULL REFERENCES users(username) ON DELETE CASCADE,
    expires_at_ms INTEGER NOT NULL,
    created_at_ms INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_sessions_username ON sessions(username);
CREATE INDEX IF NOT EXISTS idx_sessions_expires_at ON sessions(expires_at_ms);

CREATE TABLE IF NOT EXISTS snapshots (
    username TEXT PRIMARY KEY NOT NULL REFERENCES users(username) ON DELETE CASCADE,
    version INTEGER NOT NULL,
    nonce_hex TEXT NOT NULL,
    ciphertext_base64 TEXT NOT NULL,
    created_at_ms INTEGER NOT NULL,
    device_id TEXT NOT NULL
);
"#;

/// Open the SQLite database (creating it if needed) and initialize/migrate the schema.
///
/// The initialization is idempotent: every table/index uses `CREATE ... IF NOT EXISTS`.
/// WAL journal mode and foreign key enforcement are enabled on the returned connection.
pub fn init_db(path: impl AsRef<Path>) -> rusqlite::Result<Connection> {
    let conn = Connection::open(path)?;
    conn.execute_batch(SCHEMA_SQL)?;
    Ok(conn)
}

/// Build the Axum router backed by an initialized SQLite connection with default limits.
pub fn build_app(conn: Connection) -> Router {
    build_app_with_config(conn, RateLimitConfig::default())
}

/// Build the Axum router backed by an initialized SQLite connection and custom rate limits.
pub fn build_app_with_config(conn: Connection, limits: RateLimitConfig) -> Router {
    build_app_with_config_and_tls(conn, limits, false)
}

/// Build the Axum router with custom rate limits and an explicit TLS flag.
/// When `tls_enabled` is true, responses also carry `Strict-Transport-Security`.
pub fn build_app_with_config_and_tls(
    conn: Connection,
    limits: RateLimitConfig,
    tls_enabled: bool,
) -> Router {
    let state = AppState {
        db: Arc::new(Mutex::new(conn)),
        limiter: Arc::new(RateLimiter::new()),
        limits,
    };

    Router::new()
        .route("/health", get(health))
        .route("/api/register", post(register))
        .route("/api/login", post(login))
        .route("/api/logout", post(logout))
        .route(
            "/api/snapshot/{username}",
            get(get_snapshot).put(put_snapshot).delete(delete_snapshot),
        )
        .route("/api/devices/{username}", get(list_devices))
        .fallback(not_found)
        .method_not_allowed_fallback(method_not_allowed)
        .layer(DefaultBodyLimit::max(MAX_BODY_BYTES))
        .layer(middleware::from_fn_with_state(
            state.clone(),
            rate_limit_middleware,
        ))
        .layer(middleware::from_fn(timeout_middleware))
        .layer(middleware::from_fn_with_state(
            tls_enabled,
            security_headers_middleware,
        ))
        .with_state(state)
}

#[derive(Clone)]
struct AppState {
    db: Arc<Mutex<Connection>>,
    limiter: Arc<RateLimiter>,
    limits: RateLimitConfig,
}

#[derive(Debug, Serialize)]
struct ErrorBody {
    error: String,
}

#[derive(Debug)]
struct ApiError {
    status: StatusCode,
    message: String,
    retry_after_secs: Option<u64>,
}

impl ApiError {
    fn new(status: StatusCode, message: impl Into<String>) -> Self {
        Self {
            status,
            message: message.into(),
            retry_after_secs: None,
        }
    }

    fn rate_limited(retry_after: Duration) -> Self {
        Self {
            status: StatusCode::TOO_MANY_REQUESTS,
            message: "rate limit exceeded".to_owned(),
            retry_after_secs: Some(retry_after_secs(retry_after)),
        }
    }

    fn bad_request(message: impl Into<String>) -> Self {
        Self::new(StatusCode::BAD_REQUEST, message)
    }

    fn unauthorized(message: impl Into<String>) -> Self {
        Self::new(StatusCode::UNAUTHORIZED, message)
    }

    fn forbidden(message: impl Into<String>) -> Self {
        Self::new(StatusCode::FORBIDDEN, message)
    }

    fn not_found(message: impl Into<String>) -> Self {
        Self::new(StatusCode::NOT_FOUND, message)
    }

    fn conflict(message: impl Into<String>) -> Self {
        Self::new(StatusCode::CONFLICT, message)
    }

    fn internal() -> Self {
        Self::new(StatusCode::INTERNAL_SERVER_ERROR, "internal server error")
    }

    fn from_json_rejection(rejection: JsonRejection) -> Self {
        let status = rejection.status();
        match rejection {
            JsonRejection::JsonDataError(_) => Self::bad_request("invalid JSON payload"),
            JsonRejection::JsonSyntaxError(_) => Self::bad_request("invalid JSON syntax"),
            JsonRejection::MissingJsonContentType(_) => Self::new(
                StatusCode::UNSUPPORTED_MEDIA_TYPE,
                "Content-Type must be application/json",
            ),
            _ if status == StatusCode::PAYLOAD_TOO_LARGE => {
                Self::new(StatusCode::PAYLOAD_TOO_LARGE, "request body too large")
            }
            _ => Self::new(status, "invalid request body"),
        }
    }
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        let mut response = (
            self.status,
            Json(ErrorBody {
                error: self.message,
            }),
        )
            .into_response();
        if let Some(secs) = self.retry_after_secs {
            if let Ok(value) = HeaderValue::from_str(&secs.to_string()) {
                response.headers_mut().insert(RETRY_AFTER, value);
            }
        }
        response
    }
}

fn retry_after_secs(wait: Duration) -> u64 {
    // Round up so clients never retry before a token is available.
    let millis = wait.as_millis() as u64;
    millis.div_ceil(1000).max(1)
}

impl From<rusqlite::Error> for ApiError {
    fn from(err: rusqlite::Error) -> Self {
        eprintln!("sync_server database error: {err}");
        Self::internal()
    }
}

/// JSON extractor whose rejections are always JSON `{ "error": ... }` responses.
struct ApiJson<T>(T);

impl<S, T> FromRequest<S> for ApiJson<T>
where
    S: Send + Sync,
    T: DeserializeOwned,
{
    type Rejection = ApiError;

    async fn from_request(req: Request, state: &S) -> Result<Self, Self::Rejection> {
        match Json::<T>::from_request(req, state).await {
            Ok(Json(value)) => Ok(Self(value)),
            Err(rejection) => Err(ApiError::from_json_rejection(rejection)),
        }
    }
}

/// Path extractor whose rejections are always JSON `{ "error": ... }` responses.
struct ApiPath<T>(T);

impl<S, T> FromRequestParts<S> for ApiPath<T>
where
    S: Send + Sync,
    T: DeserializeOwned + Send,
{
    type Rejection = ApiError;

    async fn from_request_parts(parts: &mut Parts, state: &S) -> Result<Self, Self::Rejection> {
        match AxumPath::<T>::from_request_parts(parts, state).await {
            Ok(AxumPath(value)) => Ok(Self(value)),
            Err(_) => Err(ApiError::bad_request("invalid path parameter")),
        }
    }
}

async fn timeout_middleware(request: Request, next: Next) -> Response {
    match tokio::time::timeout(REQUEST_TIMEOUT, next.run(request)).await {
        Ok(response) => response,
        Err(_) => ApiError::new(StatusCode::REQUEST_TIMEOUT, "request timed out").into_response(),
    }
}

async fn security_headers_middleware(
    State(tls_enabled): State<bool>,
    request: Request,
    next: Next,
) -> Response {
    let mut response = next.run(request).await;
    let headers = response.headers_mut();
    headers.insert(X_CONTENT_TYPE_OPTIONS, HeaderValue::from_static("nosniff"));
    headers.insert(X_FRAME_OPTIONS, HeaderValue::from_static("DENY"));
    headers.insert(REFERRER_POLICY, HeaderValue::from_static("no-referrer"));
    headers.insert(CACHE_CONTROL, HeaderValue::from_static("no-store"));
    headers.insert(
        CONTENT_SECURITY_POLICY,
        HeaderValue::from_static("default-src 'none'; frame-ancestors 'none'"),
    );
    if tls_enabled {
        headers.insert(
            STRICT_TRANSPORT_SECURITY,
            HeaderValue::from_static("max-age=31536000; includeSubDomains"),
        );
    }
    response
}

fn client_ip(request: &Request) -> IpAddr {
    request
        .extensions()
        .get::<ConnectInfo<SocketAddr>>()
        .map(|info| info.0.ip())
        // Direct `oneshot` tests and unusual servers without connect info share one
        // fallback bucket; deployments should serve with connect info (see `main.rs`).
        .unwrap_or(IpAddr::V4(Ipv4Addr::UNSPECIFIED))
}

async fn rate_limit_middleware(
    State(state): State<AppState>,
    request: Request,
    next: Next,
) -> Response {
    let path = request.uri().path();
    if path.starts_with("/api/") {
        let ip = client_ip(&request);
        if let Err(wait) = state.limiter.check(
            BucketKey::Ip(ip, BucketKind::General),
            state.limits.api_per_ip,
        ) {
            return ApiError::rate_limited(wait).into_response();
        }

        let stricter = if path == "/api/register" {
            Some((BucketKind::Register, state.limits.register_per_ip))
        } else if path == "/api/login" {
            Some((BucketKind::Login, state.limits.login_per_ip))
        } else {
            None
        };
        if let Some((kind, limit)) = stricter {
            if let Err(wait) = state.limiter.check(BucketKey::Ip(ip, kind), limit) {
                return ApiError::rate_limited(wait).into_response();
            }
        }
    }

    next.run(request).await
}

async fn not_found() -> ApiError {
    ApiError::not_found("not found")
}

async fn method_not_allowed() -> ApiError {
    ApiError::new(StatusCode::METHOD_NOT_ALLOWED, "method not allowed")
}

fn lock_db(state: &AppState) -> Result<MutexGuard<'_, Connection>, ApiError> {
    state.db.lock().map_err(|_| {
        eprintln!("sync_server database mutex poisoned");
        ApiError::internal()
    })
}

fn now_ms() -> i64 {
    chrono::Utc::now().timestamp_millis()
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

fn is_lower_hex_64(value: &str) -> bool {
    value.len() == AUTH_HASH_HEX_LEN
        && value
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

fn validate_username(username: &str) -> Result<(), ApiError> {
    let valid_len = (3..=64).contains(&username.len());
    let valid_chars = username
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'-'));
    if valid_len && valid_chars {
        Ok(())
    } else {
        Err(ApiError::bad_request(
            "username must be 3-64 characters of [a-zA-Z0-9_.-]",
        ))
    }
}

fn validate_auth_hash(auth_hash_hex: &str) -> Result<(), ApiError> {
    if is_lower_hex_64(auth_hash_hex) {
        Ok(())
    } else {
        Err(ApiError::bad_request(
            "auth_hash_hex must be 64 lowercase hex characters",
        ))
    }
}

fn validate_snapshot(snapshot: &Snapshot) -> Result<(), ApiError> {
    if snapshot.version < 1 {
        return Err(ApiError::bad_request("version must be >= 1"));
    }
    if snapshot.created_at_ms < 0 {
        return Err(ApiError::bad_request("created_at_ms must be non-negative"));
    }
    if snapshot.nonce_hex.len() != NONCE_HEX_LEN
        || !snapshot.nonce_hex.bytes().all(|b| b.is_ascii_hexdigit())
    {
        return Err(ApiError::bad_request(
            "nonce_hex must be 48 hex characters (24 bytes)",
        ));
    }
    if snapshot.ciphertext_base64.is_empty() {
        return Err(ApiError::bad_request("ciphertext_base64 must not be empty"));
    }
    if snapshot.ciphertext_base64.len() > MAX_CIPHERTEXT_BYTES {
        return Err(ApiError::bad_request(
            "ciphertext_base64 exceeds 16 MiB limit",
        ));
    }
    Ok(())
}

fn generate_token() -> Result<String, ApiError> {
    let mut bytes = [0u8; TOKEN_RANDOM_BYTES];
    getrandom::fill(&mut bytes).map_err(|err| {
        eprintln!("sync_server token generation error: {err}");
        ApiError::internal()
    })?;
    Ok(hex::encode(bytes))
}

fn bearer_token(headers: &HeaderMap) -> Result<&str, ApiError> {
    let value = headers
        .get(AUTHORIZATION)
        .ok_or_else(|| ApiError::unauthorized("missing bearer token"))?
        .to_str()
        .map_err(|_| ApiError::unauthorized("invalid authorization header"))?;

    let mut parts = value.split_whitespace();
    let scheme = parts
        .next()
        .ok_or_else(|| ApiError::unauthorized("missing bearer token"))?;
    if !scheme.eq_ignore_ascii_case("bearer") {
        return Err(ApiError::unauthorized(
            "authorization scheme must be Bearer",
        ));
    }
    let token = parts
        .next()
        .ok_or_else(|| ApiError::unauthorized("missing bearer token"))?;
    if parts.next().is_some() || !is_lower_hex_64(token) {
        return Err(ApiError::unauthorized("invalid bearer token"));
    }
    Ok(token)
}

fn authenticate(
    conn: &Connection,
    headers: &HeaderMap,
    target_username: &str,
    now_ms: i64,
) -> Result<(), ApiError> {
    let token = bearer_token(headers)?;
    let session_username: Option<String> = conn
        .query_row(
            "SELECT username FROM sessions WHERE token = ?1 AND expires_at_ms > ?2",
            params![token, now_ms],
            |row| row.get(0),
        )
        .optional()?;

    match session_username {
        Some(username) if username == target_username => Ok(()),
        Some(_) => Err(ApiError::forbidden("session does not belong to this user")),
        None => Err(ApiError::unauthorized("invalid or expired session")),
    }
}

#[derive(Serialize)]
struct HealthResponse {
    status: &'static str,
    version: &'static str,
}

async fn health() -> Json<HealthResponse> {
    Json(HealthResponse {
        status: "ok",
        version: VERSION,
    })
}

#[derive(Deserialize)]
struct RegisterRequest {
    username: String,
    auth_hash_hex: String,
}

#[derive(Serialize)]
struct RegisterResponse {
    username: String,
}

async fn register(
    State(state): State<AppState>,
    ApiJson(payload): ApiJson<RegisterRequest>,
) -> Result<(StatusCode, Json<RegisterResponse>), ApiError> {
    validate_username(&payload.username)?;
    validate_auth_hash(&payload.auth_hash_hex)?;

    let conn = lock_db(&state)?;
    let created_at_ms = now_ms();
    let inserted = conn.execute(
        "INSERT INTO users (username, auth_hash_hex, created_at_ms) VALUES (?1, ?2, ?3)",
        params![&payload.username, &payload.auth_hash_hex, created_at_ms],
    );

    match inserted {
        Ok(_) => Ok((
            StatusCode::CREATED,
            Json(RegisterResponse {
                username: payload.username,
            }),
        )),
        Err(rusqlite::Error::SqliteFailure(err, _))
            if err.code == ErrorCode::ConstraintViolation =>
        {
            Err(ApiError::conflict("username already exists"))
        }
        Err(err) => Err(err.into()),
    }
}

#[derive(Deserialize)]
struct LoginRequest {
    username: String,
    auth_hash_hex: String,
}

#[derive(Serialize)]
struct LoginResponse {
    token: String,
    expires_at_ms: i64,
}

async fn login(
    State(state): State<AppState>,
    ApiJson(payload): ApiJson<LoginRequest>,
) -> Result<Json<LoginResponse>, ApiError> {
    validate_username(&payload.username)?;
    validate_auth_hash(&payload.auth_hash_hex)?;

    let username_key = BucketKey::Username(payload.username.clone());
    let conn = lock_db(&state)?;
    let stored_hash: Option<String> = conn
        .query_row(
            "SELECT auth_hash_hex FROM users WHERE username = ?1",
            [&payload.username],
            |row| row.get(0),
        )
        .optional()?;

    // Compare against a same-sized dummy value for unknown users so that both failure
    // paths perform the same comparison work.
    let dummy_hash = [0u8; AUTH_HASH_HEX_LEN];
    let candidate_hash: &[u8] = match stored_hash.as_deref() {
        Some(stored) => stored.as_bytes(),
        None => &dummy_hash,
    };
    let hash_matches = constant_time_eq(candidate_hash, payload.auth_hash_hex.as_bytes());

    if stored_hash.is_none() || !hash_matches {
        // Count only failed attempts per username: a correct password is never blocked by an
        // attacker exhausting the failure budget (prevents username lockout DoS).
        if let Err(wait) = state
            .limiter
            .check(username_key.clone(), state.limits.login_per_username)
        {
            return Err(ApiError::rate_limited(wait));
        }
        return Err(ApiError::unauthorized("invalid credentials"));
    }

    let token = generate_token()?;
    let now = now_ms();
    let expires_at_ms = now + SESSION_TTL_MS;

    conn.execute("DELETE FROM sessions WHERE expires_at_ms <= ?1", [now])?;
    conn.execute(
        "INSERT INTO sessions (token, username, expires_at_ms, created_at_ms) VALUES (?1, ?2, ?3, ?4)",
        params![&token, &payload.username, expires_at_ms, now],
    )?;
    // A successful login clears the per-username failure budget.
    state.limiter.reset(&username_key);

    Ok(Json(LoginResponse {
        token,
        expires_at_ms,
    }))
}

async fn logout(State(state): State<AppState>, headers: HeaderMap) -> Result<StatusCode, ApiError> {
    let token = bearer_token(&headers)?;
    let conn = lock_db(&state)?;
    let deleted = conn.execute(
        "DELETE FROM sessions WHERE token = ?1 AND expires_at_ms > ?2",
        params![token, now_ms()],
    )?;

    if deleted == 0 {
        return Err(ApiError::unauthorized("invalid or expired session"));
    }
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Debug, Serialize, Deserialize, PartialEq, Eq)]
struct Snapshot {
    version: i64,
    nonce_hex: String,
    ciphertext_base64: String,
    created_at_ms: i64,
    device_id: String,
}

#[derive(Serialize)]
struct PutSnapshotResponse {
    version: i64,
    saved: bool,
}

async fn get_snapshot(
    State(state): State<AppState>,
    ApiPath(username): ApiPath<String>,
    headers: HeaderMap,
) -> Result<Json<Snapshot>, ApiError> {
    let conn = lock_db(&state)?;
    authenticate(&conn, &headers, &username, now_ms())?;

    let snapshot = conn
        .query_row(
            "SELECT version, nonce_hex, ciphertext_base64, created_at_ms, device_id
             FROM snapshots WHERE username = ?1",
            [&username],
            |row| {
                Ok(Snapshot {
                    version: row.get(0)?,
                    nonce_hex: row.get(1)?,
                    ciphertext_base64: row.get(2)?,
                    created_at_ms: row.get(3)?,
                    device_id: row.get(4)?,
                })
            },
        )
        .optional()?;

    match snapshot {
        Some(snapshot) => Ok(Json(snapshot)),
        None => Err(ApiError::not_found("snapshot not found")),
    }
}

async fn put_snapshot(
    State(state): State<AppState>,
    ApiPath(username): ApiPath<String>,
    headers: HeaderMap,
    payload: Result<ApiJson<Snapshot>, ApiError>,
) -> Result<Json<PutSnapshotResponse>, ApiError> {
    let mut conn = lock_db(&state)?;
    authenticate(&conn, &headers, &username, now_ms())?;
    let ApiJson(payload) = payload?;
    validate_snapshot(&payload)?;

    let saved_version = payload.version;
    let tx = conn.transaction()?;
    let existing_created_at_ms: Option<i64> = tx
        .query_row(
            "SELECT created_at_ms FROM snapshots WHERE username = ?1",
            [&username],
            |row| row.get(0),
        )
        .optional()?;

    if let Some(existing) = existing_created_at_ms {
        if payload.created_at_ms < existing {
            return Err(ApiError::conflict("stale snapshot"));
        }
    }

    tx.execute(
        "INSERT INTO snapshots (username, version, nonce_hex, ciphertext_base64, created_at_ms, device_id)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6)
         ON CONFLICT(username) DO UPDATE SET
             version = excluded.version,
             nonce_hex = excluded.nonce_hex,
             ciphertext_base64 = excluded.ciphertext_base64,
             created_at_ms = excluded.created_at_ms,
             device_id = excluded.device_id",
        params![
            &username,
            payload.version,
            &payload.nonce_hex,
            &payload.ciphertext_base64,
            payload.created_at_ms,
            &payload.device_id
        ],
    )?;
    tx.commit()?;

    Ok(Json(PutSnapshotResponse {
        version: saved_version,
        saved: true,
    }))
}

async fn delete_snapshot(
    State(state): State<AppState>,
    ApiPath(username): ApiPath<String>,
    headers: HeaderMap,
) -> Result<StatusCode, ApiError> {
    let conn = lock_db(&state)?;
    authenticate(&conn, &headers, &username, now_ms())?;
    conn.execute("DELETE FROM snapshots WHERE username = ?1", [&username])?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Debug, Serialize)]
struct DeviceEntry {
    device_id: String,
    created_at_ms: i64,
}

async fn list_devices(
    State(state): State<AppState>,
    ApiPath(username): ApiPath<String>,
    headers: HeaderMap,
) -> Result<Json<Vec<DeviceEntry>>, ApiError> {
    let conn = lock_db(&state)?;
    authenticate(&conn, &headers, &username, now_ms())?;

    let mut stmt = conn.prepare(
        "SELECT DISTINCT device_id, created_at_ms
         FROM snapshots
         WHERE username = ?1
         ORDER BY created_at_ms DESC, device_id ASC",
    )?;
    let devices = stmt
        .query_map([&username], |row| {
            Ok(DeviceEntry {
                device_id: row.get(0)?,
                created_at_ms: row.get(1)?,
            })
        })?
        .collect::<Result<Vec<_>, _>>()?;

    Ok(Json(devices))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn constant_time_eq_matches_only_equal_inputs() {
        assert!(constant_time_eq(b"abcdef", b"abcdef"));
        assert!(!constant_time_eq(b"abcdef", b"abcdeg"));
        assert!(!constant_time_eq(b"abc", b"abcd"));
        assert!(constant_time_eq(b"", b""));
    }

    #[test]
    fn validation_helpers_enforce_contracts() {
        assert!(validate_username("alice").is_ok());
        assert!(validate_username("a.b-c_1").is_ok());
        assert!(validate_username("ab").is_err());
        assert!(validate_username("alice/bob").is_err());
        assert!(validate_username(&"a".repeat(65)).is_err());

        let valid_hash = "0123456789abcdef".repeat(4);
        assert!(validate_auth_hash(&valid_hash).is_ok());
        assert!(validate_auth_hash(&"A".repeat(64)).is_err());
        assert!(validate_auth_hash(&"g".repeat(64)).is_err());
        assert!(validate_auth_hash(&"a".repeat(63)).is_err());

        let mut snapshot = Snapshot {
            version: 1,
            nonce_hex: "0123456789abcdef".repeat(3),
            ciphertext_base64: "Y2lwaGVydGV4dA==".to_owned(),
            created_at_ms: 1,
            device_id: "device-1".to_owned(),
        };
        assert!(validate_snapshot(&snapshot).is_ok());

        snapshot.version = 0;
        assert!(validate_snapshot(&snapshot).is_err());
        snapshot.version = 1;
        snapshot.nonce_hex = "00".repeat(23);
        assert!(validate_snapshot(&snapshot).is_err());
        snapshot.nonce_hex = "zz".repeat(24);
        assert!(validate_snapshot(&snapshot).is_err());
        snapshot.nonce_hex = "0123456789abcdef".repeat(3);
        snapshot.ciphertext_base64.clear();
        assert!(validate_snapshot(&snapshot).is_err());
        snapshot.ciphertext_base64 = "A".repeat(MAX_CIPHERTEXT_BYTES + 1);
        assert!(validate_snapshot(&snapshot).is_err());
        snapshot.ciphertext_base64 = "A".repeat(MAX_CIPHERTEXT_BYTES);
        assert!(validate_snapshot(&snapshot).is_ok());
    }

    #[test]
    fn init_db_is_idempotent_and_enables_wal_and_foreign_keys() {
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("test.sqlite3");
        let first = init_db(&path).expect("first init");
        drop(first);
        let second = init_db(&path).expect("second init");

        let journal_mode: String = second
            .query_row("PRAGMA journal_mode", [], |row| row.get(0))
            .expect("journal mode");
        assert_eq!(journal_mode.to_ascii_lowercase(), "wal");

        let foreign_keys: i64 = second
            .query_row("PRAGMA foreign_keys", [], |row| row.get(0))
            .expect("foreign keys");
        assert_eq!(foreign_keys, 1);
    }

    #[test]
    fn token_bucket_limits_burst_and_refills_after_window() {
        let limit = RateLimit::new(3, Duration::from_secs(60));
        let key = || BucketKey::Ip(IpAddr::V4(Ipv4Addr::LOCALHOST), BucketKind::Register);
        let start = Instant::now();
        let mut state = RateLimiterState::default();

        for _ in 0..3 {
            assert!(state.check_at(key(), limit, start).is_ok());
        }
        let wait = state.check_at(key(), limit, start).unwrap_err();
        assert!(wait > Duration::ZERO);
        assert!(wait <= Duration::from_secs(20));

        // After one full window the bucket is refilled.
        let later = start + Duration::from_secs(60);
        assert!(state.check_at(key(), limit, later).is_ok());
    }

    #[test]
    fn rate_limiter_prunes_stale_buckets_and_resets_keys() {
        let limit = RateLimit::new(1, Duration::from_secs(10));
        let ip = IpAddr::V4(Ipv4Addr::LOCALHOST);
        let start = Instant::now();
        let mut state = RateLimiterState::default();

        assert!(state
            .check_at(BucketKey::Ip(ip, BucketKind::General), limit, start)
            .is_ok());
        assert!(state
            .check_at(BucketKey::Ip(ip, BucketKind::General), limit, start)
            .is_err());

        // Advancing past both the window and the prune interval drops the stale bucket.
        let later = start + Duration::from_secs(120);
        assert!(state
            .check_at(BucketKey::Ip(ip, BucketKind::General), limit, later)
            .is_ok());
        assert_eq!(state.buckets.len(), 1);

        state.reset(&BucketKey::Ip(ip, BucketKind::General));
        assert!(state.buckets.is_empty());
    }

    #[test]
    fn retry_after_rounds_up_to_at_least_one_second() {
        assert_eq!(retry_after_secs(Duration::from_millis(1)), 1);
        assert_eq!(retry_after_secs(Duration::from_millis(1000)), 1);
        assert_eq!(retry_after_secs(Duration::from_millis(1001)), 2);
    }
}
