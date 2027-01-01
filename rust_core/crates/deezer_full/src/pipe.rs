//! Deezer GraphQL pipe support: ARL cookie → JWT exchange (`pipe.Renew`) and
//! named GraphQL operations (`pipe.Do`).
//!
//! Ported from OpenDeezer commit `0e89f86`
//! (`internal/deezer/pipe/pipe.go`, `internal/deezer/graphql.go`).
//! The pipe cookie never goes to the GraphQL endpoint and redirects are never
//! followed, so the ARL/SID cookie cannot leak to another origin. A cached
//! bearer is renewed once on HTTP 401 before an operation is retried.

use std::time::Duration;

use network::NetworkClient;
use reqwest::redirect::Policy;
use serde_json::{json, Value};

use crate::client::DeezerSession;

const DEFAULT_PIPE_AUTH_URL: &str = "https://auth.deezer.com/login/arl?jo=p&rto=c&i=c";
const DEFAULT_PIPE_API_URL: &str = "https://pipe.deezer.com/api";

const AUTH_RESPONSE_LIMIT: usize = 64 * 1024;
const API_RESPONSE_LIMIT: usize = 16 * 1024 * 1024;

/// Endpoint overrides for Deezer's GraphQL authentication and pipe API.
#[derive(Debug, Clone)]
pub struct DeezerGraphQLEndpoints {
    pub auth_url: String,
    pub api_url: String,
}

impl Default for DeezerGraphQLEndpoints {
    fn default() -> Self {
        Self {
            auth_url: DEFAULT_PIPE_AUTH_URL.to_string(),
            api_url: DEFAULT_PIPE_API_URL.to_string(),
        }
    }
}

#[derive(Debug, thiserror::Error)]
enum PipeError {
    #[error("Deezer: GraphQL-авторизация истекла — войдите заново")]
    Unauthorized,
    #[error("Deezer: GraphQL-сервис недоступен")]
    Unavailable,
    #[error("Deezer: некорректный ответ GraphQL")]
    Invalid,
    #[error("Deezer: операция GraphQL не подтверждена")]
    Operation,
}

pub(crate) struct PipeRequest {
    pub(crate) operation_name: String,
    pub(crate) query: String,
    pub(crate) variables: Value,
}

impl PipeRequest {
    pub(crate) fn new(operation_name: &str, query: &str, variables: Value) -> Self {
        Self {
            operation_name: operation_name.to_string(),
            query: query.to_string(),
            variables,
        }
    }
}

/// One GraphQL call session holding a cached bearer token. The token lives only
/// for this session (one public operation) and is renewed at most once after an
/// Unauthorized response.
pub(crate) struct PipeSession<'a> {
    network: &'a NetworkClient,
    user_agent: &'a str,
    auth_url: &'a str,
    api_url: &'a str,
    cookie: String,
    token: Option<String>,
}

impl<'a> PipeSession<'a> {
    pub(crate) fn new(
        network: &'a NetworkClient,
        session: &DeezerSession,
        user_agent: &'a str,
        endpoints: &'a DeezerGraphQLEndpoints,
    ) -> Result<Self, String> {
        if session.arl.trim().is_empty()
            || session.sid.trim().is_empty()
            || session.api_token.trim().is_empty()
            || session.user_id.trim().is_empty()
        {
            return Err(
                "Deezer: GraphQL недоступен без активной сессии ARL (нужны ARL, sid, api_token и user_id)"
                    .to_string(),
            );
        }
        Ok(Self {
            network,
            user_agent,
            auth_url: endpoints.auth_url.as_str(),
            api_url: endpoints.api_url.as_str(),
            cookie: format!("arl={}; sid={}", session.arl.trim(), session.sid.trim()),
            token: None,
        })
    }

    /// Runs a named GraphQL operation, renewing the cached bearer once when the
    /// pipe answers HTTP 401.
    pub(crate) async fn execute(&mut self, op: &PipeRequest) -> Result<Value, String> {
        if op.operation_name.trim().is_empty() || op.query.trim().is_empty() {
            return Err(PipeError::Operation.to_string());
        }
        let variables = if op.variables.is_null() {
            json!({})
        } else {
            op.variables.clone()
        };
        let body = json!({
            "operationName": op.operation_name,
            "query": op.query,
            "variables": variables,
        });
        for attempt in 0..2 {
            let token = match &self.token {
                Some(token) => token.clone(),
                None => {
                    let fresh = self.renew().await.map_err(|e| e.to_string())?;
                    self.token = Some(fresh.clone());
                    fresh
                }
            };
            match self.do_operation(&token, &body).await {
                Ok(data) => return Ok(data),
                Err(PipeError::Unauthorized) if attempt == 0 => {
                    self.token = None;
                }
                Err(err) => {
                    if matches!(err, PipeError::Unauthorized | PipeError::Operation) {
                        self.token = None;
                    }
                    return Err(err.to_string());
                }
            }
        }
        Err(PipeError::Unauthorized.to_string())
    }

    async fn renew(&self) -> Result<String, PipeError> {
        let headers = [("Cookie", self.cookie.clone())];
        let (status, bytes) = post_raw(
            self.network,
            self.auth_url,
            None,
            self.user_agent,
            &headers,
            AUTH_RESPONSE_LIMIT,
        )
        .await?;
        if status == 401 {
            return Err(PipeError::Unauthorized);
        }
        if status != 200 {
            return Err(PipeError::Unavailable);
        }
        let value: Value = serde_json::from_slice(&bytes).map_err(|_| PipeError::Invalid)?;
        let jwt = value
            .get("jwt")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        if jwt.is_empty()
            || jwt
                .bytes()
                .any(|b| matches!(b, b' ' | b'\r' | b'\n' | b'\t'))
        {
            return Err(PipeError::Invalid);
        }
        Ok(jwt)
    }

    async fn do_operation(&self, token: &str, body: &Value) -> Result<Value, PipeError> {
        if token.is_empty() {
            return Err(PipeError::Unauthorized);
        }
        let headers = [("Authorization", format!("Bearer {token}"))];
        let (status, bytes) = post_raw(
            self.network,
            self.api_url,
            Some(body),
            self.user_agent,
            &headers,
            API_RESPONSE_LIMIT,
        )
        .await?;
        if status == 401 {
            return Err(PipeError::Unauthorized);
        }
        if status != 200 {
            return Err(PipeError::Unavailable);
        }
        let value: Value = serde_json::from_slice(&bytes).map_err(|_| PipeError::Invalid)?;
        if let Some(errors) = value.get("errors") {
            let non_empty = match errors {
                Value::Null => false,
                Value::Array(items) => !items.is_empty(),
                _ => true,
            };
            if non_empty {
                return Err(PipeError::Operation);
            }
        }
        match value.get("data") {
            Some(Value::Object(_)) => Ok(value.get("data").cloned().unwrap_or(Value::Null)),
            _ => Err(PipeError::Invalid),
        }
    }
}

/// Posts to a pipe endpoint without following redirects and through the
/// NetworkClient routing/proxy decision. The graph cookie is only passed on the
/// renew call; the API call only receives the bearer header.
async fn post_raw(
    network: &NetworkClient,
    url: &str,
    body: Option<&Value>,
    user_agent: &str,
    headers: &[(&str, String)],
    max_bytes: usize,
) -> Result<(u16, Vec<u8>), PipeError> {
    let decision = network.router().decide(url, network.mode());
    let now = core_models::now_ms();
    if !network.breaker().allow(&decision.host, now) {
        return Err(PipeError::Unavailable);
    }
    let proxy_port = network
        .proxy_port_for_url(url)
        .map_err(|_| PipeError::Unavailable)?;
    let mut builder = reqwest::Client::builder()
        .connect_timeout(Duration::from_secs(8))
        .timeout(Duration::from_secs(15))
        .redirect(Policy::none());
    if let Some(port) = proxy_port {
        let proxy = reqwest::Proxy::all(format!("socks5h://127.0.0.1:{port}"))
            .map_err(|_| PipeError::Unavailable)?;
        builder = builder.proxy(proxy);
    }
    let client = builder.build().map_err(|_| PipeError::Unavailable)?;
    let mut request = client.post(url).header("User-Agent", user_agent);
    if let Some(body) = body {
        request = request.json(body);
    }
    for (name, value) in headers {
        request = request.header(*name, value);
    }
    let response = request.send().await.map_err(|_| PipeError::Unavailable)?;
    let status = response.status().as_u16();
    if response.status().is_server_error() || status == 429 {
        network.breaker().record_failure(&decision.host, now);
    } else {
        network.breaker().record_success(&decision.host);
    }
    if let Some(length) = response.content_length() {
        if length > max_bytes as u64 {
            return Err(PipeError::Invalid);
        }
    }
    let bytes = response.bytes().await.map_err(|_| PipeError::Unavailable)?;
    if bytes.len() > max_bytes {
        return Err(PipeError::Invalid);
    }
    Ok((status, bytes.to_vec()))
}
