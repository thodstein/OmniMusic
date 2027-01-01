//! Centralized HTTP layer: reqwest clients with optional in-app SOCKS5 proxy, split routing,
//! mirror fallbacks and a small circuit breaker.

use std::collections::{BTreeMap, HashMap};
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use core_models::{now_ms, RouteClass, RouteDecision, VpnMode};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use thiserror::Error;

/// Removes query string, fragment and userinfo so credentials/tokens in URLs never reach errors.
pub fn redacted_url(url: &str) -> String {
    let no_fragment = url.split('#').next().unwrap_or(url);
    let no_query = no_fragment.split('?').next().unwrap_or(no_fragment);
    if let Some(scheme_end) = no_query.find("://") {
        let prefix = &no_query[..scheme_end + 3];
        let rest = &no_query[scheme_end + 3..];
        if let Some(at) = rest.find('@') {
            return format!("{prefix}{}", &rest[at + 1..]);
        }
    }
    no_query.to_string()
}

/// Errors produced by the network layer.
#[derive(Debug, Error)]
pub enum NetworkError {
    #[error("proxy is required for {host} ({mode:?}) but the in-app proxy port is not configured")]
    ProxyUnavailable { host: String, mode: VpnMode },
    #[error("invalid endpoint configuration: {0}")]
    InvalidConfig(String),
    #[error("failed to read endpoints config: {0}")]
    ConfigIo(String),
    #[error("failed to build HTTP client: {0}")]
    ClientBuild(String),
    #[error("HTTP request failed: {0}")]
    Request(String),
    #[error("HTTP status {0} from {1}")]
    HttpStatus(u16, String),
    #[error("invalid JSON payload: {0}")]
    Json(String),
    #[error("circuit breaker is open for {0}")]
    CircuitOpen(String),
    #[error("no endpoint candidates were provided")]
    NoCandidates,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct SplitRoutingConfig {
    #[serde(default)]
    pub rf_direct_suffixes: Vec<String>,
    #[serde(default)]
    pub eu_proxy_suffixes: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct VpnEndpoints {
    pub listen_host: String,
    pub default_port: u16,
    pub split_routing: SplitRoutingConfig,
}

/// Endpoint group from `config/endpoints_override.json`. Unknown fields are preserved.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct EndpointGroup {
    #[serde(default)]
    pub base_url: String,
    #[serde(default)]
    pub mirrors: Vec<String>,
    pub route: String,
    #[serde(default)]
    pub timeout_ms: Option<u64>,
    #[serde(flatten)]
    pub extra: BTreeMap<String, Value>,
}

/// Typed view of `config/endpoints_override.json`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct EndpointsConfig {
    pub schema_version: u32,
    pub updated_at: String,
    pub meta: BTreeMap<String, EndpointGroup>,
    pub vpn: VpnEndpoints,
    #[serde(default)]
    pub audio: Value,
    #[serde(default)]
    pub notes: Option<String>,
}

impl EndpointsConfig {
    pub fn from_json(json: &str) -> Result<Self, NetworkError> {
        let cfg: Self =
            serde_json::from_str(json).map_err(|e| NetworkError::InvalidConfig(e.to_string()))?;
        cfg.validate()?;
        Ok(cfg)
    }

    pub fn from_file(path: &Path) -> Result<Self, NetworkError> {
        let raw = std::fs::read_to_string(path)
            .map_err(|e| NetworkError::ConfigIo(format!("{}: {e}", path.display())))?;
        Self::from_json(&raw)
    }

    pub fn validate(&self) -> Result<(), NetworkError> {
        if self.schema_version == 0 {
            return Err(NetworkError::InvalidConfig(
                "schema_version must be >= 1".into(),
            ));
        }
        if self.meta.is_empty() {
            return Err(NetworkError::InvalidConfig(
                "meta endpoint groups must not be empty".into(),
            ));
        }
        for (name, group) in &self.meta {
            if group.base_url.is_empty() && group.mirrors.is_empty() {
                return Err(NetworkError::InvalidConfig(format!(
                    "meta.{name} must define base_url or mirrors"
                )));
            }
            if !group.base_url.is_empty() {
                let valid_base = group.base_url.starts_with("https://")
                    || group.base_url.starts_with("http://127.0.0.1")
                    || group.base_url.starts_with("http://localhost");
                if !valid_base {
                    return Err(NetworkError::InvalidConfig(format!(
                        "meta.{name}.base_url must be https (or loopback http): {}",
                        group.base_url
                    )));
                }
            }
            for mirror in &group.mirrors {
                if !mirror.starts_with("https://") && !mirror.starts_with("http://") {
                    return Err(NetworkError::InvalidConfig(format!(
                        "meta.{name} has an invalid mirror: {mirror}"
                    )));
                }
            }
        }
        if self.vpn.listen_host != "127.0.0.1" && self.vpn.listen_host != "::1" {
            return Err(NetworkError::InvalidConfig(format!(
                "vpn.listen_host must be loopback, got {}",
                self.vpn.listen_host
            )));
        }
        if self.vpn.default_port == 0 {
            return Err(NetworkError::InvalidConfig(
                "vpn.default_port must be non-zero".into(),
            ));
        }
        let split = &self.vpn.split_routing;
        if split.rf_direct_suffixes.is_empty() || split.eu_proxy_suffixes.is_empty() {
            return Err(NetworkError::InvalidConfig(
                "split routing suffix lists must not be empty".into(),
            ));
        }
        for suffix in &split.rf_direct_suffixes {
            if normalize_suffix(suffix).is_empty() {
                return Err(NetworkError::InvalidConfig(
                    "empty RF suffix is not allowed".into(),
                ));
            }
        }
        for suffix in &split.eu_proxy_suffixes {
            let normalized = normalize_suffix(suffix);
            if normalized.is_empty() {
                return Err(NetworkError::InvalidConfig(
                    "empty EU suffix is not allowed".into(),
                ));
            }
            if split
                .rf_direct_suffixes
                .iter()
                .any(|rf| normalize_suffix(rf) == normalized)
            {
                return Err(NetworkError::InvalidConfig(format!(
                    "suffix {normalized} is present in both RF and EU lists"
                )));
            }
        }
        Ok(())
    }

    /// Candidate URLs for a group: base URL first, then mirrors, de-duplicated, `path` appended.
    pub fn candidate_urls(&self, group: &str, path: &str) -> Result<Vec<String>, NetworkError> {
        let g = self.meta.get(group).ok_or_else(|| {
            NetworkError::InvalidConfig(format!("unknown endpoint group {group}"))
        })?;
        let mut bases = Vec::with_capacity(1 + g.mirrors.len());
        if !g.base_url.is_empty() {
            bases.push(g.base_url.clone());
        }
        bases.extend(g.mirrors.iter().cloned());
        let mut out = Vec::new();
        for base in bases {
            let url = format!(
                "{}/{}",
                base.trim_end_matches('/'),
                path.trim_start_matches('/')
            );
            if !out.contains(&url) {
                out.push(url);
            }
        }
        Ok(out)
    }
}

fn normalize_suffix(suffix: &str) -> String {
    suffix
        .trim()
        .trim_start_matches('.')
        .trim_end_matches('.')
        .to_ascii_lowercase()
}

/// Host classifier implementing the RF-DIRECT / EU-PROXY split.
#[derive(Debug, Clone, Default)]
pub struct SplitRouter {
    rf_suffixes: Vec<String>,
    eu_suffixes: Vec<String>,
}

impl SplitRouter {
    pub fn new(rf_suffixes: Vec<String>, eu_suffixes: Vec<String>) -> Self {
        Self {
            rf_suffixes: rf_suffixes
                .into_iter()
                .map(|s| normalize_suffix(&s))
                .filter(|s| !s.is_empty())
                .collect(),
            eu_suffixes: eu_suffixes
                .into_iter()
                .map(|s| normalize_suffix(&s))
                .filter(|s| !s.is_empty())
                .collect(),
        }
    }

    pub fn from_config(config: &EndpointsConfig) -> Self {
        let split = &config.vpn.split_routing;
        let mut rf = split.rf_direct_suffixes.clone();
        let mut eu = split.eu_proxy_suffixes.clone();
        // Endpoint groups declare their preferred route (`direct_rf` / `eu_proxy`). Their
        // base URLs and mirrors must obey that declaration even when the hot-reloaded config adds
        // a host that is not yet present in the suffix lists.
        for group in config.meta.values() {
            let target = match group.route.as_str() {
                "direct_rf" => &mut rf,
                "eu_proxy" => &mut eu,
                _ => continue,
            };
            for url in std::iter::once(&group.base_url).chain(group.mirrors.iter()) {
                if let Some(host) = Self::host_from_url(url) {
                    if !host.is_empty() && !target.iter().any(|s| normalize_suffix(s) == host) {
                        target.push(host);
                    }
                }
            }
        }
        Self::new(rf, eu)
    }

    /// Loopback / RFC1918 / link-local hosts and LAN names never leave the local network.
    pub fn is_local_host(host: &str) -> bool {
        let host = normalize_suffix(host);
        if host.is_empty() {
            return false;
        }
        if host == "localhost"
            || host.ends_with(".localhost")
            || host.ends_with(".local")
            || host.ends_with(".lan")
        {
            return true;
        }
        if let Ok(ip) = host.parse::<std::net::IpAddr>() {
            return match ip {
                std::net::IpAddr::V4(v4) => {
                    v4.is_loopback() || v4.is_private() || v4.is_link_local()
                }
                std::net::IpAddr::V6(v6) => {
                    v6.is_loopback() || v6.is_unique_local() || v6.is_unicast_link_local()
                }
            };
        }
        false
    }

    /// Returns a clone whose RF-DIRECT suffix list additionally contains the hosts derived from
    /// `entries`. Entries may be bare host names/suffixes or absolute URLs (their host is used).
    /// Empty entries are ignored and duplicates are not repeated; a host that was listed for the
    /// EU proxy is moved to the RF-DIRECT list so the scoped router stays consistent.
    pub fn with_extra_rf_hosts(&self, entries: &[String]) -> Self {
        let mut next = self.clone();
        for raw in entries {
            let host = if raw.contains("://") {
                Self::host_from_url(raw).unwrap_or_default()
            } else {
                normalize_suffix(raw)
            };
            if host.is_empty() {
                continue;
            }
            next.eu_suffixes.retain(|suffix| suffix != &host);
            if !next.rf_suffixes.contains(&host) {
                next.rf_suffixes.push(host);
            }
        }
        next
    }

    pub fn rf_suffixes(&self) -> &[String] {
        &self.rf_suffixes
    }

    pub fn eu_suffixes(&self) -> &[String] {
        &self.eu_suffixes
    }

    /// Extracts and normalizes the host from an absolute URL.
    pub fn host_from_url(url: &str) -> Option<String> {
        let parsed = url::Url::parse(url).ok()?;
        let host = parsed
            .host_str()?
            .trim_end_matches('.')
            .to_ascii_lowercase();
        Some(
            host.trim_start_matches('[')
                .trim_end_matches(']')
                .to_string(),
        )
    }

    /// Classifies a host. RF suffixes win over EU suffixes; unknown hosts are DirectGlobal.
    pub fn classify_host(&self, host: &str) -> RouteClass {
        let host = normalize_suffix(host);
        if host.is_empty() {
            return RouteClass::DirectGlobal;
        }
        if self.matches(&host, &self.rf_suffixes) {
            return RouteClass::RfDirect;
        }
        if self.matches(&host, &self.eu_suffixes) {
            return RouteClass::EuProxy;
        }
        RouteClass::DirectGlobal
    }

    fn matches(&self, host: &str, suffixes: &[String]) -> bool {
        suffixes.iter().any(|suffix| {
            if host == suffix {
                return true;
            }
            // IP addresses and port-like strings cannot suffix-match domains.
            host.strip_suffix(suffix.as_str())
                .is_some_and(|prefix| prefix.ends_with('.'))
        })
    }

    /// Full routing decision for a URL or raw host under the selected VPN mode.
    pub fn decide(&self, host_or_url: &str, mode: VpnMode) -> RouteDecision {
        let host = if host_or_url.contains("://") {
            Self::host_from_url(host_or_url)
                .unwrap_or_else(|| host_or_url.trim().to_ascii_lowercase())
        } else {
            normalize_suffix(host_or_url)
        };
        let class = self.classify_host(&host);
        let (via_proxy, reason) = match mode {
            VpnMode::DirectOnly => (false, "direct-only mode".to_string()),
            VpnMode::VpnOnly => (true, "all traffic through in-app SOCKS5 proxy".to_string()),
            VpnMode::Auto => match class {
                RouteClass::RfDirect => (
                    false,
                    "RF suffix: direct route to avoid geo-blocking".to_string(),
                ),
                RouteClass::EuProxy => (
                    true,
                    "EU/world suffix: route through in-app SOCKS5 proxy".to_string(),
                ),
                RouteClass::DirectGlobal => {
                    if Self::is_local_host(&host) {
                        (false, "local/LAN host: direct".to_string())
                    } else {
                        (
                            true,
                            "unknown host: route through in-app SOCKS5 proxy (fail-safe)"
                                .to_string(),
                        )
                    }
                }
            },
        };
        RouteDecision {
            host,
            route_class: class,
            via_proxy,
            reason,
        }
    }
}

/// Simple consecutive-failure circuit breaker per host.
#[derive(Debug, Clone)]
pub struct CircuitBreaker {
    threshold: u32,
    open_for_ms: i64,
    state: Arc<Mutex<HashMap<String, BreakerEntry>>>,
}

#[derive(Debug, Clone, Copy, Default)]
struct BreakerEntry {
    failures: u32,
    open_until_ms: i64,
}

impl CircuitBreaker {
    pub fn new(threshold: u32, open_for_ms: i64) -> Self {
        Self {
            threshold: threshold.max(1),
            open_for_ms: open_for_ms.max(1),
            state: Arc::new(Mutex::new(HashMap::new())),
        }
    }

    /// Returns true when a request to `host` is allowed at `now`.
    pub fn allow(&self, host: &str, now: i64) -> bool {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        let entry = guard.entry(host.to_string()).or_default();
        if entry.open_until_ms == 0 {
            return true;
        }
        if now >= entry.open_until_ms {
            *entry = BreakerEntry::default();
            return true;
        }
        false
    }

    pub fn record_failure(&self, host: &str, now: i64) {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        let entry = guard.entry(host.to_string()).or_default();
        entry.failures = entry.failures.saturating_add(1);
        if entry.failures >= self.threshold {
            entry.open_until_ms = now.saturating_add(self.open_for_ms);
        }
    }

    pub fn record_success(&self, host: &str) {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        guard.remove(host);
    }

    pub fn failure_count(&self, host: &str) -> u32 {
        let guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        guard.get(host).map(|e| e.failures).unwrap_or(0)
    }
}

/// Central HTTP client factory used by all Rust adapters.
#[derive(Clone)]
pub struct NetworkClient {
    mode: VpnMode,
    socks_port: Option<u16>,
    direct: reqwest::Client,
    proxied: Option<reqwest::Client>,
    direct_no_redirect: reqwest::Client,
    proxied_no_redirect: Option<reqwest::Client>,
    router: SplitRouter,
    breaker: CircuitBreaker,
    user_agent: String,
}

impl std::fmt::Debug for NetworkClient {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("NetworkClient")
            .field("mode", &self.mode)
            .field("socks_port", &self.socks_port)
            .field("has_proxied_client", &self.proxied.is_some())
            .finish()
    }
}

impl NetworkClient {
    /// Builds a reqwest client with the shared UA/timeouts/pool settings. `no_redirect` disables
    /// automatic redirect following so callers can validate every `Location` themselves.
    fn build_http_client(
        user_agent: &str,
        proxy: Option<reqwest::Proxy>,
        no_redirect: bool,
    ) -> Result<reqwest::Client, NetworkError> {
        let mut builder = reqwest::Client::builder()
            .user_agent(user_agent)
            .timeout(Duration::from_secs(15))
            .connect_timeout(Duration::from_secs(8))
            .pool_max_idle_per_host(8);
        if let Some(proxy) = proxy {
            builder = builder.proxy(proxy);
        }
        if no_redirect {
            builder = builder.redirect(reqwest::redirect::Policy::none());
        }
        builder
            .build()
            .map_err(|e| NetworkError::ClientBuild(e.to_string()))
    }

    /// Builds direct and (when needed) SOCKS5-proxied clients (plus `no-redirect` twins used by
    /// callers that must validate redirect targets before following them). The proxy always
    /// points at loopback.
    pub fn new(
        mode: VpnMode,
        socks_port: Option<u16>,
        router: SplitRouter,
        user_agent: &str,
    ) -> Result<Self, NetworkError> {
        let direct = Self::build_http_client(user_agent, None, false)?;
        let direct_no_redirect = Self::build_http_client(user_agent, None, true)?;

        let (proxied, proxied_no_redirect) = match (mode, socks_port) {
            (VpnMode::DirectOnly, _) | (_, None) => (None, None),
            (_, Some(port)) => {
                let proxy_url = format!("socks5h://127.0.0.1:{port}");
                let proxy = reqwest::Proxy::all(&proxy_url)
                    .map_err(|e| NetworkError::ClientBuild(e.to_string()))?;
                let proxy_no_redirect = reqwest::Proxy::all(&proxy_url)
                    .map_err(|e| NetworkError::ClientBuild(e.to_string()))?;
                (
                    Some(Self::build_http_client(user_agent, Some(proxy), false)?),
                    Some(Self::build_http_client(
                        user_agent,
                        Some(proxy_no_redirect),
                        true,
                    )?),
                )
            }
        };

        Ok(Self {
            mode,
            socks_port,
            direct,
            proxied,
            direct_no_redirect,
            proxied_no_redirect,
            router,
            breaker: CircuitBreaker::new(3, 60_000),
            user_agent: user_agent.to_string(),
        })
    }

    /// Builds a client from the JSON text of `endpoints_override.json`.
    pub fn from_config_json(
        config_json: &str,
        mode: VpnMode,
        socks_port: Option<u16>,
        user_agent: &str,
    ) -> Result<Self, NetworkError> {
        let cfg = EndpointsConfig::from_json(config_json)?;
        let router = SplitRouter::from_config(&cfg);
        Self::new(mode, socks_port, router, user_agent)
    }

    pub fn mode(&self) -> VpnMode {
        self.mode
    }

    pub fn router(&self) -> &SplitRouter {
        &self.router
    }

    /// Returns a clone of this client that routes the given hosts (bare hosts or URLs) DIRECT
    /// even when the global split router would send unknown hosts through the proxy. Mode, SOCKS
    /// port, user agent, timeouts and the shared circuit breaker are preserved.
    pub fn with_extra_rf_suffixes(&self, hosts: &[String]) -> Self {
        Self {
            router: self.router.with_extra_rf_hosts(hosts),
            ..self.clone()
        }
    }

    pub fn breaker(&self) -> &CircuitBreaker {
        &self.breaker
    }

    /// Returns the loopback SOCKS port when `url` must go through the in-app proxy, `None` when
    /// the route is direct, or `ProxyUnavailable` when the route needs a proxy that is not running.
    pub fn proxy_port_for_url(&self, url: &str) -> Result<Option<u16>, NetworkError> {
        let decision = self.router.decide(url, self.mode);
        if !decision.via_proxy {
            return Ok(None);
        }
        match self.socks_port {
            Some(port) => Ok(Some(port)),
            None => Err(NetworkError::ProxyUnavailable {
                host: decision.host,
                mode: self.mode,
            }),
        }
    }

    /// Returns the routing decision and the correct reqwest client for a URL.
    /// Foreign traffic in Auto/VpnOnly fails closed when no proxy port is available.
    pub fn client_for_url(
        &self,
        url: &str,
    ) -> Result<(reqwest::Client, RouteDecision), NetworkError> {
        let decision = self.router.decide(url, self.mode);
        if decision.via_proxy {
            match &self.proxied {
                Some(client) => Ok((client.clone(), decision)),
                None => Err(NetworkError::ProxyUnavailable {
                    host: decision.host,
                    mode: self.mode,
                }),
            }
        } else {
            Ok((self.direct.clone(), decision))
        }
    }

    /// Same routing/proxy decision as [`NetworkClient::client_for_url`], but the returned client
    /// never follows HTTP redirects automatically (see [`NetworkClient::get_no_redirect_with_headers`]).
    pub fn client_for_url_no_redirect(
        &self,
        url: &str,
    ) -> Result<(reqwest::Client, RouteDecision), NetworkError> {
        let decision = self.router.decide(url, self.mode);
        if decision.via_proxy {
            match &self.proxied_no_redirect {
                Some(client) => Ok((client.clone(), decision)),
                None => Err(NetworkError::ProxyUnavailable {
                    host: decision.host,
                    mode: self.mode,
                }),
            }
        } else {
            Ok((self.direct_no_redirect.clone(), decision))
        }
    }

    /// Builds a client for long-lived streaming downloads (radio recording, track/podcast
    /// downloads). Unlike the JSON clients it has no total request timeout — only a connect
    /// timeout — so a multi-minute audio stream is not aborted mid-body. It still honours the
    /// same split routing / loopback proxy rules.
    pub fn streaming_client_for_url(
        &self,
        url: &str,
    ) -> Result<(reqwest::Client, RouteDecision), NetworkError> {
        let decision = self.router.decide(url, self.mode);
        let mut builder = reqwest::Client::builder()
            .user_agent(&self.user_agent)
            .connect_timeout(Duration::from_secs(10))
            .pool_max_idle_per_host(4);
        if decision.via_proxy {
            let Some(port) = self.socks_port else {
                return Err(NetworkError::ProxyUnavailable {
                    host: decision.host,
                    mode: self.mode,
                });
            };
            let proxy = reqwest::Proxy::all(format!("socks5h://127.0.0.1:{port}"))
                .map_err(|e| NetworkError::ClientBuild(e.to_string()))?;
            builder = builder.proxy(proxy);
        }
        let client = builder
            .build()
            .map_err(|e| NetworkError::ClientBuild(e.to_string()))?;
        Ok((client, decision))
    }

    /// Performs a streaming GET (no total body timeout) through the correct route.
    pub async fn get_stream_with_headers(
        &self,
        url: &str,
        headers: &HashMap<String, String>,
    ) -> Result<reqwest::Response, NetworkError> {
        let (client, decision) = self.streaming_client_for_url(url)?;
        let host_for_log = redacted_url(url);
        if !self.breaker.allow(&decision.host, now_ms()) {
            return Err(NetworkError::CircuitOpen(decision.host));
        }
        let mut request = client.get(url);
        for (key, value) in headers {
            request = request.header(key, value);
        }
        let response = request
            .send()
            .await
            .map_err(|e| NetworkError::Request(format!("{host_for_log}: {}", e.without_url())))?;
        let status = response.status();
        if status.is_server_error() || status.as_u16() == 429 {
            self.breaker.record_failure(&decision.host, now_ms());
        } else {
            self.breaker.record_success(&decision.host);
        }
        if !status.is_success() {
            return Err(NetworkError::HttpStatus(status.as_u16(), host_for_log));
        }
        Ok(response)
    }

    /// Performs a GET request through the correct route.
    pub async fn get(&self, url: &str) -> Result<reqwest::Response, NetworkError> {
        self.get_with_headers(url, &HashMap::new()).await
    }

    /// Performs a GET request with extra session headers through the correct route.
    pub async fn get_with_headers(
        &self,
        url: &str,
        headers: &HashMap<String, String>,
    ) -> Result<reqwest::Response, NetworkError> {
        let (client, decision) = self.client_for_url(url)?;
        let host_for_log = redacted_url(url);
        if !self.breaker.allow(&decision.host, now_ms()) {
            return Err(NetworkError::CircuitOpen(decision.host));
        }
        let mut request = client.get(url);
        for (key, value) in headers {
            request = request.header(key, value);
        }
        let response = request
            .send()
            .await
            .map_err(|e| NetworkError::Request(format!("{host_for_log}: {}", e.without_url())))?;
        let status = response.status();
        if status.is_server_error() || status.as_u16() == 429 {
            self.breaker.record_failure(&decision.host, now_ms());
        } else {
            self.breaker.record_success(&decision.host);
        }
        if !status.is_success() {
            return Err(NetworkError::HttpStatus(status.as_u16(), host_for_log));
        }
        Ok(response)
    }

    /// Performs a GET request through the correct route **without following redirects**.
    ///
    /// Returns the raw response — including `3xx` statuses and their `Location` header — so the
    /// caller can validate every redirect target (scheme, host, SSRF rules) before issuing the
    /// next request. Proxy routing, timeouts, shared circuit breaker accounting and session
    /// headers are identical to [`NetworkClient::get_with_headers`], except that non-success
    /// statuses are returned instead of converted into an error.
    pub async fn get_no_redirect_with_headers(
        &self,
        url: &str,
        headers: &HashMap<String, String>,
    ) -> Result<reqwest::Response, NetworkError> {
        let (client, decision) = self.client_for_url_no_redirect(url)?;
        let host_for_log = redacted_url(url);
        if !self.breaker.allow(&decision.host, now_ms()) {
            return Err(NetworkError::CircuitOpen(decision.host));
        }
        let mut request = client.get(url);
        for (key, value) in headers {
            request = request.header(key, value);
        }
        let response = request
            .send()
            .await
            .map_err(|e| NetworkError::Request(format!("{host_for_log}: {}", e.without_url())))?;
        let status = response.status();
        if status.is_server_error() || status.as_u16() == 429 {
            self.breaker.record_failure(&decision.host, now_ms());
        } else {
            self.breaker.record_success(&decision.host);
        }
        Ok(response)
    }

    /// GET JSON with optional session headers (authenticated sync / bridge APIs).
    pub async fn get_json_with_headers(
        &self,
        url: &str,
        headers: &HashMap<String, String>,
    ) -> Result<Value, NetworkError> {
        let response = self.get_with_headers(url, headers).await?;
        response
            .json::<Value>()
            .await
            .map_err(|e| NetworkError::Json(e.to_string()))
    }

    /// GET text with optional session headers (HTML/playlist/LRC bodies, bounded by caller).
    pub async fn get_text(
        &self,
        url: &str,
        headers: &HashMap<String, String>,
    ) -> Result<String, NetworkError> {
        let response = self.get_with_headers(url, headers).await?;
        response.text().await.map_err(|e| {
            NetworkError::Request(format!("{}: {}", redacted_url(url), e.without_url()))
        })
    }

    /// POST JSON with extra headers (for authenticated sync / bridge APIs).
    pub async fn post_json_headers(
        &self,
        url: &str,
        body: &Value,
        headers: &HashMap<String, String>,
    ) -> Result<Value, NetworkError> {
        let (client, decision) = self.client_for_url(url)?;
        if !self.breaker.allow(&decision.host, now_ms()) {
            return Err(NetworkError::CircuitOpen(decision.host));
        }
        let mut request = client.post(url).json(body);
        for (key, value) in headers {
            request = request.header(key, value);
        }
        let response = request
            .send()
            .await
            .map_err(|e| NetworkError::Request(format!("{url}: {e}")))?;
        let status = response.status();
        if status.is_server_error() || status.as_u16() == 429 {
            self.breaker.record_failure(&decision.host, now_ms());
        } else {
            self.breaker.record_success(&decision.host);
        }
        if !status.is_success() {
            return Err(NetworkError::HttpStatus(status.as_u16(), url.to_string()));
        }
        let text = response.text().await.unwrap_or_default();
        if text.trim().is_empty() {
            Ok(Value::Null)
        } else {
            serde_json::from_str(&text).map_err(|e| NetworkError::Json(e.to_string()))
        }
    }

    /// PUT JSON with extra headers (WebDAV / zero-server sync).
    pub async fn put_json_headers(
        &self,
        url: &str,
        body: &Value,
        headers: &HashMap<String, String>,
    ) -> Result<Value, NetworkError> {
        let (client, decision) = self.client_for_url(url)?;
        if !self.breaker.allow(&decision.host, now_ms()) {
            return Err(NetworkError::CircuitOpen(decision.host));
        }
        let mut request = client.put(url).json(body);
        for (key, value) in headers {
            request = request.header(key, value);
        }
        let response = request
            .send()
            .await
            .map_err(|e| NetworkError::Request(format!("{url}: {e}")))?;
        let status = response.status();
        if status.is_server_error() || status.as_u16() == 429 {
            self.breaker.record_failure(&decision.host, now_ms());
        } else {
            self.breaker.record_success(&decision.host);
        }
        if !status.is_success() {
            return Err(NetworkError::HttpStatus(status.as_u16(), url.to_string()));
        }
        let text = response.text().await.unwrap_or_default();
        if text.trim().is_empty() {
            Ok(Value::Null)
        } else {
            serde_json::from_str(&text).map_err(|e| NetworkError::Json(e.to_string()))
        }
    }

    /// GET JSON through the correct route with circuit breaker accounting.
    pub async fn get_json(&self, url: &str) -> Result<Value, NetworkError> {
        let response = self.get(url).await?;
        response
            .json::<Value>()
            .await
            .map_err(|e| NetworkError::Json(e.to_string()))
    }

    /// POST JSON through the correct route.
    pub async fn post_json(&self, url: &str, body: &Value) -> Result<Value, NetworkError> {
        let (client, decision) = self.client_for_url(url)?;
        if !self.breaker.allow(&decision.host, now_ms()) {
            return Err(NetworkError::CircuitOpen(decision.host));
        }
        let response = client
            .post(url)
            .json(body)
            .send()
            .await
            .map_err(|e| NetworkError::Request(format!("{url}: {e}")))?;
        let status = response.status();
        if status.is_server_error() || status.as_u16() == 429 {
            self.breaker.record_failure(&decision.host, now_ms());
        } else {
            self.breaker.record_success(&decision.host);
        }
        if !status.is_success() {
            return Err(NetworkError::HttpStatus(status.as_u16(), url.to_string()));
        }
        let text = response.text().await.unwrap_or_default();
        if text.trim().is_empty() {
            Ok(Value::Null)
        } else {
            serde_json::from_str(&text).map_err(|e| NetworkError::Json(e.to_string()))
        }
    }

    /// Tries candidate URLs in order with mirror fallback and per-host circuit breaker.
    pub async fn get_json_mirrors(&self, candidates: &[String]) -> Result<Value, NetworkError> {
        if candidates.is_empty() {
            return Err(NetworkError::NoCandidates);
        }
        let mut last_err: Option<NetworkError> = None;
        for url in candidates {
            match self.get_json(url).await {
                Ok(value) => return Ok(value),
                Err(err) => last_err = Some(err),
            }
        }
        Err(last_err.unwrap_or(NetworkError::NoCandidates))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_config() -> EndpointsConfig {
        let raw = include_str!("../../../../config/endpoints_override.json");
        EndpointsConfig::from_json(raw).expect("repository endpoints config must be valid")
    }

    #[test]
    fn repository_config_is_valid_and_candidates_unique() {
        let cfg = sample_config();
        assert_eq!(cfg.schema_version, 1);
        let candidates = cfg
            .candidate_urls("radio_browser", "/json/stations")
            .unwrap();
        assert_eq!(candidates.len(), 3);
        assert_eq!(cfg.vpn.listen_host, "127.0.0.1");
        let unique: std::collections::BTreeSet<_> = candidates.iter().collect();
        assert_eq!(unique.len(), candidates.len());
    }

    #[test]
    fn rf_hosts_stay_direct_in_auto_mode() {
        let router = SplitRouter::from_config(&sample_config());
        for url in [
            "https://music.yandex.ru/track/1",
            "https://vk.com/audio",
            "https://radiorecord.hostingradio.ru/rr_main96.aacp",
            "https://ekb.promodj.com/track",
        ] {
            let d = router.decide(url, VpnMode::Auto);
            assert_eq!(d.route_class, RouteClass::RfDirect, "{url}");
            assert!(!d.via_proxy, "{url}");
        }
    }

    #[test]
    fn eu_hosts_use_proxy_in_auto_mode() {
        let router = SplitRouter::from_config(&sample_config());
        for url in [
            "https://music.youtube.com/youtubei/v1/search",
            "https://rr1---sn.googlevideo.com/watch",
            "https://api.deezer.com/search",
            "https://lrclib.net/api/search",
            "https://github.com/thodstein/OmniMusic",
        ] {
            let d = router.decide(url, VpnMode::Auto);
            assert_eq!(d.route_class, RouteClass::EuProxy, "{url}");
            assert!(d.via_proxy, "{url}");
        }
    }

    #[test]
    fn suffix_matching_respects_label_boundary() {
        let router = SplitRouter::new(vec!["ru".into()], vec!["youtube.com".into()]);
        assert_eq!(router.classify_host("example.ru"), RouteClass::RfDirect);
        assert_eq!(
            router.classify_host("notru.example"),
            RouteClass::DirectGlobal
        );
        // A lookalike suffix must not match without a dot boundary.
        assert_eq!(
            router.classify_host("evilyoutube.com"),
            RouteClass::DirectGlobal
        );
        assert_eq!(
            router.classify_host("music.youtube.com"),
            RouteClass::EuProxy
        );
    }

    #[test]
    fn mode_overrides_are_respected() {
        let router = SplitRouter::from_config(&sample_config());
        let direct = router.decide("https://music.youtube.com", VpnMode::DirectOnly);
        assert!(!direct.via_proxy);
        let rf_in_vpn_only = router.decide("https://vk.com", VpnMode::VpnOnly);
        assert!(rf_in_vpn_only.via_proxy);
        // Unknown foreign hosts fail safe through the proxy in Auto mode; local/LAN stay direct.
        let unknown = router.decide("https://example.org", VpnMode::Auto);
        assert_eq!(unknown.route_class, RouteClass::DirectGlobal);
        assert!(unknown.via_proxy);
        for local in [
            "http://127.0.0.1:8080/status",
            "http://localhost:9000/api",
            "http://192.168.1.20:8787/",
            "http://[::1]:8787/",
            "http://omnimusic.local/state",
            "http://10.0.0.5/jam",
        ] {
            let d = router.decide(local, VpnMode::Auto);
            assert!(!d.via_proxy, "{local}");
        }
    }

    #[test]
    fn endpoint_group_routes_extend_split_suffixes() {
        let router = SplitRouter::from_config(&sample_config());
        // `chords` declares `direct_rf`; `amdm.ru` is therefore direct even though it is not in
        // the hand-written RF suffix list.
        let chords = router.decide("https://amdm.ru/akkordi/daft_punk/", VpnMode::Auto);
        assert_eq!(chords.route_class, RouteClass::RfDirect);
        assert!(!chords.via_proxy);
        // A lookalike that merely ends with the same characters must not match.
        assert_eq!(
            router.classify_host("notamdm.ru.evil.com"),
            RouteClass::DirectGlobal
        );
    }

    #[test]
    fn invalid_configs_are_rejected() {
        let raw = include_str!("../../../../config/endpoints_override.json");
        let overlap = raw.replace("\"ru\",", "\"youtube.com\",\n        \"ru\",");
        let err = EndpointsConfig::from_json(&overlap).unwrap_err();
        assert!(matches!(err, NetworkError::InvalidConfig(_)));
        let mut cfg = sample_config();
        cfg.vpn.listen_host = "0.0.0.0".into();
        assert!(cfg.validate().is_err());
    }

    #[test]
    fn circuit_breaker_opens_and_recovers() {
        let breaker = CircuitBreaker::new(3, 1_000);
        let host = "music.youtube.com";
        assert!(breaker.allow(host, 0));
        breaker.record_failure(host, 10);
        breaker.record_failure(host, 20);
        assert!(breaker.allow(host, 30));
        breaker.record_failure(host, 30);
        assert!(!breaker.allow(host, 40));
        assert!(!breaker.allow(host, 1_029));
        assert!(breaker.allow(host, 1_031));
        assert_eq!(breaker.failure_count(host), 0);
    }

    #[test]
    fn proxied_client_is_required_for_eu_in_auto() {
        let cfg = sample_config();
        let router = SplitRouter::from_config(&cfg);
        let client =
            NetworkClient::new(VpnMode::Auto, None, router.clone(), "OmniMusic/test").unwrap();
        let err = client
            .client_for_url("https://music.youtube.com")
            .unwrap_err();
        assert!(matches!(err, NetworkError::ProxyUnavailable { .. }));
        let direct = client.client_for_url("https://vk.com").unwrap();
        assert!(!direct.1.via_proxy);
        let with_proxy =
            NetworkClient::new(VpnMode::Auto, Some(10808), router, "OmniMusic/test").unwrap();
        let proxied = with_proxy
            .client_for_url("https://music.youtube.com")
            .unwrap();
        assert!(proxied.1.via_proxy);
    }

    #[test]
    fn extra_rf_suffixes_route_custom_relay_hosts_direct() {
        let cfg = sample_config();
        let router = SplitRouter::from_config(&cfg);
        let client =
            NetworkClient::new(VpnMode::Auto, Some(10808), router, "OmniMusic/test").unwrap();
        // Unknown foreign hosts need the proxy in Auto mode.
        assert!(
            client
                .client_for_url("https://relay.example.org/s/abc")
                .unwrap()
                .1
                .via_proxy
        );
        let scoped = client.with_extra_rf_suffixes(&[
            "https://relay.example.org/prefix".to_string(),
            "relay2.example.net".to_string(),
            "   ".to_string(),
        ]);
        assert_eq!(scoped.mode(), VpnMode::Auto);
        let direct = scoped
            .client_for_url("https://relay.example.org/s/abc")
            .unwrap()
            .1;
        assert_eq!(direct.route_class, RouteClass::RfDirect);
        assert!(!direct.via_proxy);
        let relay2 = scoped
            .client_for_url("https://relay2.example.net/search")
            .unwrap()
            .1;
        assert_eq!(relay2.route_class, RouteClass::RfDirect);
        assert!(scoped
            .router()
            .rf_suffixes()
            .contains(&"relay.example.org".to_string()));
        assert!(scoped
            .router()
            .rf_suffixes()
            .contains(&"relay2.example.net".to_string()));
        // The original client must not be mutated by the scoped clone.
        assert!(!client
            .router()
            .rf_suffixes()
            .contains(&"relay.example.org".to_string()));
        // EU-proxy hosts stay proxied in the scoped client.
        let youtube = scoped
            .client_for_url("https://music.youtube.com/youtubei/v1/search")
            .unwrap()
            .1;
        assert_eq!(youtube.route_class, RouteClass::EuProxy);
        assert!(youtube.via_proxy);
        // A host that was explicitly in the EU list moves to RF-DIRECT for the scoped clone.
        let moved = client.with_extra_rf_suffixes(&["api.deezer.com".to_string()]);
        assert_eq!(
            moved.router().classify_host("api.deezer.com"),
            RouteClass::RfDirect
        );
        assert!(!moved
            .router()
            .eu_suffixes()
            .contains(&"api.deezer.com".to_string()));
    }

    #[tokio::test]
    async fn no_redirect_get_returns_3xx_without_following_the_location() {
        use std::sync::atomic::{AtomicUsize, Ordering};

        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
            .await
            .expect("bind redirect server");
        let addr = listener.local_addr().expect("redirect server address");
        let hits = Arc::new(AtomicUsize::new(0));
        let hits_task = Arc::clone(&hits);
        let handle = tokio::spawn(async move {
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                let hits = Arc::clone(&hits_task);
                tokio::spawn(async move {
                    let mut head = Vec::new();
                    let mut chunk = [0u8; 1024];
                    while !head.windows(4).any(|window| window == b"\r\n\r\n") {
                        let read = socket.read(&mut chunk).await.unwrap_or(0);
                        if read == 0 {
                            return;
                        }
                        head.extend_from_slice(&chunk[..read]);
                        if head.len() > 64 * 1024 {
                            return;
                        }
                    }
                    hits.fetch_add(1, Ordering::SeqCst);
                    let head_text = String::from_utf8_lossy(&head);
                    let target = head_text
                        .lines()
                        .next()
                        .and_then(|line| line.split_whitespace().nth(1))
                        .unwrap_or("")
                        .to_string();
                    let response = if target.starts_with("/start") {
                        "HTTP/1.1 302 Found\r\nLocation: /secret\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".to_string()
                    } else {
                        "HTTP/1.1 200 OK\r\nContent-Length: 11\r\nConnection: close\r\n\r\nsecret-body".to_string()
                    };
                    let _ = socket.write_all(response.as_bytes()).await;
                    let _ = socket.shutdown().await;
                });
            }
        });

        let client = NetworkClient::new(
            VpnMode::DirectOnly,
            None,
            SplitRouter::default(),
            "OmniMusic/test",
        )
        .expect("network client");
        let start = format!("http://{addr}/start");
        let response = client
            .get_no_redirect_with_headers(&start, &HashMap::new())
            .await
            .expect("raw redirect response");
        assert_eq!(response.status().as_u16(), 302);
        assert_eq!(
            response
                .headers()
                .get("location")
                .and_then(|value| value.to_str().ok()),
            Some("/secret")
        );
        assert_eq!(
            hits.load(Ordering::SeqCst),
            1,
            "the redirect target must not be requested automatically"
        );

        // The regular GET client keeps following redirects (existing behaviour).
        let followed = client
            .get_with_headers(&start, &HashMap::new())
            .await
            .expect("followed redirect");
        assert_eq!(followed.status().as_u16(), 200);
        assert_eq!(followed.text().await.expect("body"), "secret-body");
        assert_eq!(hits.load(Ordering::SeqCst), 3, "302 + followed target");

        handle.abort();
    }

    #[test]
    fn redacted_url_strips_query_fragment_and_userinfo() {
        assert_eq!(
            redacted_url("https://user:pass@example.org/path?client=SECRET&fingerprint=abc#frag"),
            "https://example.org/path"
        );
        assert_eq!(
            redacted_url("https://example.org/path"),
            "https://example.org/path"
        );
    }
}
