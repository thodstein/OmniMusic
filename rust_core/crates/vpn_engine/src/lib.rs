//! In-app local SOCKS5 proxy engine backed by the pinned prebuilt `sing-box` sidecar.
//!
//! No TUN, no VpnService, no administrator rights: sing-box listens on `127.0.0.1:<port>` only.

pub mod config;
pub mod nodes;

use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use async_trait::async_trait;
use core_models::{VpnMode, VpnNodeSummary, VpnState, VpnStatus};
use plugin_traits::{VpnError, VpnProvider};
use serde_json::Value;
use tokio::io::AsyncReadExt;
use tokio::process::{Child, Command};
use tokio::time::{sleep, timeout};

pub use config::{
    generate_singbox_config, validate_loopback_only_config, VpnSettings, EMBEDDED_ENDPOINTS,
    LOOPBACK_HOST,
};
pub use nodes::{node_from_outbound, parse_nodes, VpnNode};

const READY_TIMEOUT: Duration = Duration::from_secs(8);
const READY_POLL: Duration = Duration::from_millis(100);
const LATENCY_TIMEOUT: Duration = Duration::from_secs(2);

static TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

struct EngineState {
    child: Option<Child>,
    temp_dir: Option<PathBuf>,
    status: VpnStatus,
    nodes: Vec<VpnNode>,
    preferred_node_id: Option<String>,
    config: Option<Value>,
    clash_port: Option<u16>,
    clash_secret: Option<String>,
}

/// Manages the lifecycle of the in-app sing-box proxy.
pub struct VpnEngine {
    binary: PathBuf,
    settings: VpnSettings,
    lifecycle: tokio::sync::Mutex<()>,
    state: Arc<Mutex<EngineState>>,
}

impl std::fmt::Debug for VpnEngine {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("VpnEngine")
            .field("binary", &self.binary)
            .field("default_port", &self.settings.default_port)
            .finish()
    }
}

impl VpnEngine {
    pub fn new(binary: impl Into<PathBuf>, settings: VpnSettings) -> Self {
        let initial = VpnStatus {
            state: VpnState::Stopped,
            mode: VpnMode::Auto,
            proxy_host: LOOPBACK_HOST.to_string(),
            proxy_port: settings.default_port,
            active_node: None,
            latency_ms: None,
            node_count: 0,
            last_error: None,
        };
        Self {
            binary: binary.into(),
            settings,
            lifecycle: tokio::sync::Mutex::new(()),
            state: Arc::new(Mutex::new(EngineState {
                child: None,
                temp_dir: None,
                status: initial,
                nodes: Vec::new(),
                preferred_node_id: None,
                config: None,
                clash_port: None,
                clash_secret: None,
            })),
        }
    }

    /// Creates an engine using `OMNIMUSIC_SINGBOX_BIN` or repository/bundled binary discovery.
    pub fn discover(settings: VpnSettings) -> Result<Self, VpnError> {
        let binary = resolve_singbox_binary().ok_or_else(|| {
            VpnError::Process(
                "sing-box binary not found (set OMNIMUSIC_SINGBOX_BIN or bundle sing-box next to the app)"
                    .into(),
            )
        })?;
        Ok(Self::new(binary, settings))
    }

    pub fn binary_path(&self) -> &Path {
        &self.binary
    }

    pub fn settings(&self) -> &VpnSettings {
        &self.settings
    }

    /// Replaces the node list from share links or sing-box JSON (without starting the proxy).
    pub fn set_nodes(&self, input: &str) -> Result<Vec<VpnNodeSummary>, VpnError> {
        let parsed = parse_nodes(input)?;
        let summaries = parsed.iter().map(VpnNode::summary).collect();
        let mut st = self.lock_state();
        st.preferred_node_id
            .get_or_insert_with(|| parsed[0].id.clone());
        st.nodes = parsed;
        st.status.node_count = st.nodes.len();
        Ok(summaries)
    }

    pub fn nodes(&self) -> Vec<VpnNodeSummary> {
        self.lock_state()
            .nodes
            .iter()
            .map(VpnNode::summary)
            .collect()
    }

    /// Starts the local proxy. `node_override` may contain share links / outbound JSON and replaces
    /// the node list. In `Auto` mode without a node a direct loopback proxy is started.
    pub async fn start(
        &self,
        mode: VpnMode,
        port: u16,
        node_override: Option<&str>,
    ) -> Result<VpnStatus, VpnError> {
        let _lifecycle = self.lifecycle.lock().await;
        let port = if port == 0 {
            self.settings.default_port
        } else {
            port
        };
        if port == 0 {
            return Err(VpnError::InvalidConfig("port must be non-zero".into()));
        }
        if mode == VpnMode::DirectOnly {
            self.stop_locked().await?;
            let mut st = self.lock_state();
            st.status.mode = VpnMode::DirectOnly;
            st.status.proxy_port = port;
            return Ok(st.status.clone());
        }
        if !self.binary.is_file() {
            let message = format!("sing-box binary is missing: {}", self.binary.display());
            self.set_error(mode, port, message.clone());
            return Err(VpnError::Process(message));
        }

        self.stop_locked().await?;

        let parsed_override = match node_override.filter(|s| !s.trim().is_empty()) {
            Some(input) => Some(parse_nodes(input)?),
            None => None,
        };

        let mut secret_bytes = [0u8; 16];
        rand::RngCore::fill_bytes(&mut rand::rngs::OsRng, &mut secret_bytes);
        let clash_secret = hex::encode(secret_bytes);
        // Pick a free loopback port for the read-only Clash API (avoid fixed adjacency to the
        // proxy port, which tests or other processes may already occupy).
        let clash_port = TcpListener::bind((LOOPBACK_HOST, 0))
            .ok()
            .and_then(|listener| listener.local_addr().ok())
            .map(|addr| addr.port())
            .filter(|candidate| *candidate != 0 && *candidate != port)
            .unwrap_or_else(|| if port == u16::MAX { 9090 } else { port + 1 });
        let (config, selected_node) = {
            let mut st = self.lock_state();
            if let Some(list) = parsed_override {
                st.nodes = list;
                st.preferred_node_id = st.nodes.first().map(|n| n.id.clone());
                st.status.node_count = st.nodes.len();
            }
            let selected = st
                .preferred_node_id
                .as_ref()
                .and_then(|id| st.nodes.iter().find(|n| &n.id == id))
                .or_else(|| st.nodes.first())
                .cloned();
            let config = config::generate_singbox_config_with_clash(
                mode,
                port,
                selected.as_ref().map(|n| &n.outbound),
                &self.settings.split,
                Some((clash_port, clash_secret.as_str())),
            )?;
            validate_loopback_only_config(&config)?;
            st.clash_port = Some(clash_port);
            st.clash_secret = Some(clash_secret.clone());
            st.status = VpnStatus {
                state: VpnState::Starting,
                mode,
                proxy_host: LOOPBACK_HOST.to_string(),
                proxy_port: port,
                active_node: selected.as_ref().map(|n| n.label.clone()),
                latency_ms: selected.as_ref().and_then(|n| n.latency_ms),
                node_count: st.nodes.len(),
                last_error: None,
            };
            st.config = Some(config.clone());
            (config, selected)
        };

        let temp_dir = create_temp_dir()?;
        let config_path = temp_dir.join("config.json");
        let config_bytes = serde_json::to_vec_pretty(&config)
            .map_err(|e| VpnError::InvalidConfig(e.to_string()))?;
        tokio::fs::write(&config_path, config_bytes)
            .await
            .map_err(|e| VpnError::Process(format!("cannot write sing-box config: {e}")))?;

        let stderr_path = temp_dir.join("sing-box.stderr.log");
        let stderr_file = std::fs::File::create(&stderr_path)
            .map_err(|e| VpnError::Process(format!("cannot create sing-box log: {e}")))?;
        let mut cmd = Command::new(&self.binary);
        cmd.arg("run")
            .arg("-c")
            .arg(&config_path)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::from(stderr_file));
        #[cfg(windows)]
        {
            cmd.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
        }
        let mut child = match cmd.spawn() {
            Ok(child) => child,
            Err(e) => {
                let _ = std::fs::remove_dir_all(&temp_dir);
                self.set_error(mode, port, format!("cannot start sing-box: {e}"));
                return Err(VpnError::Process(format!("cannot start sing-box: {e}")));
            }
        };

        let started = Instant::now();
        let mut ready = false;
        while started.elapsed() < READY_TIMEOUT {
            if let Some(exit) = child
                .try_wait()
                .map_err(|e| VpnError::Process(e.to_string()))?
            {
                let log = read_stderr(&stderr_path).await;
                let _ = std::fs::remove_dir_all(&temp_dir);
                let message = format!(
                    "sing-box exited before opening 127.0.0.1:{port} ({exit}): {}",
                    log.trim()
                );
                self.set_error(mode, port, message.clone());
                return Err(VpnError::Process(message));
            }
            if timeout(
                Duration::from_millis(250),
                tokio::net::TcpStream::connect((LOOPBACK_HOST, port)),
            )
            .await
            .is_ok_and(|r| r.is_ok())
            {
                ready = true;
                break;
            }
            sleep(READY_POLL).await;
        }

        if !ready {
            let _ = child.kill().await;
            let log = read_stderr(&stderr_path).await;
            let _ = std::fs::remove_dir_all(&temp_dir);
            let message = format!(
                "sing-box did not listen on 127.0.0.1:{port} within {}s: {}",
                READY_TIMEOUT.as_secs(),
                log.trim()
            );
            self.set_error(mode, port, message.clone());
            return Err(VpnError::Process(message));
        }

        let status = {
            let mut st = self.lock_state();
            let mut status = st.status.clone();
            status.state = VpnState::Running;
            status.active_node = selected_node.map(|n| n.label);
            status.node_count = st.nodes.len();
            status.last_error = None;
            st.child = Some(child);
            st.temp_dir = Some(temp_dir);
            st.status = status.clone();
            status
        };
        Ok(status)
    }

    /// Stops the proxy process and removes the temporary config containing credentials.
    pub async fn stop(&self) -> Result<VpnStatus, VpnError> {
        let _lifecycle = self.lifecycle.lock().await;
        self.stop_locked().await
    }

    async fn stop_locked(&self) -> Result<VpnStatus, VpnError> {
        let (child, temp_dir) = {
            let mut st = self.lock_state();
            (st.child.take(), st.temp_dir.take())
        };
        if let Some(mut child) = child {
            let _ = child.kill().await;
            let _ = child.wait().await;
        }
        if let Some(dir) = temp_dir {
            let _ = tokio::fs::remove_dir_all(dir).await;
        }
        let mut st = self.lock_state();
        st.config = None;
        st.clash_port = None;
        st.clash_secret = None;
        st.status.state = VpnState::Stopped;
        st.status.active_node = None;
        st.status.latency_ms = None;
        st.status.last_error = None;
        st.status.node_count = st.nodes.len();
        Ok(st.status.clone())
    }

    pub fn status(&self) -> VpnStatus {
        let mut st = self.lock_state();
        let exited = st.child.as_mut().and_then(|c| c.try_wait().ok()).flatten();
        if let Some(exit) = exited {
            st.child = None;
            if let Some(dir) = st.temp_dir.take() {
                let _ = std::fs::remove_dir_all(dir);
            }
            st.config = None;
            st.status.state = VpnState::Error;
            st.status.active_node = None;
            st.status.last_error = Some(format!("sing-box exited unexpectedly ({exit})"));
        }
        st.status.clone()
    }

    /// Loopback Clash API base URL + bearer secret for the running proxy (read-only client).
    pub fn clash_api_credentials(&self) -> Option<(String, String)> {
        let st = self.lock_state();
        if !matches!(st.status.state, VpnState::Running) {
            return None;
        }
        match (st.clash_port, st.clash_secret.clone()) {
            (Some(port), Some(secret)) => Some((format!("http://127.0.0.1:{port}"), secret)),
            _ => None,
        }
    }

    async fn clash_get(&self, path: &str) -> Result<Value, VpnError> {
        let (base, secret) = self.clash_api_credentials().ok_or_else(|| {
            VpnError::Network(
                "Clash API is only available while the in-app proxy is running".into(),
            )
        })?;
        let client = reqwest::Client::builder()
            .no_proxy()
            .timeout(Duration::from_secs(4))
            .build()
            .map_err(|e| VpnError::Network(e.to_string()))?;
        let response = client
            .get(format!("{base}{path}"))
            .bearer_auth(secret)
            .send()
            .await
            .map_err(|e| VpnError::Network(format!("Clash API {path}: {e}")))?;
        if !response.status().is_success() {
            return Err(VpnError::Network(format!(
                "Clash API {path} returned HTTP {}",
                response.status().as_u16()
            )));
        }
        response
            .json::<Value>()
            .await
            .map_err(|e| VpnError::Network(format!("Clash API {path} JSON: {e}")))
    }

    /// Read-only Clash API diagnostics snapshot: version, traffic totals, active connections
    /// (bounded to 20 entries) and proxy groups. Never mutates sing-box state.
    pub async fn clash_snapshot_json(&self) -> Result<String, VpnError> {
        let version = self.clash_get("/version").await.unwrap_or(Value::Null);
        let connections = self.clash_get("/connections").await?;
        let proxies = self.clash_get("/proxies").await.unwrap_or(Value::Null);
        let active: Vec<Value> = connections
            .get("connections")
            .and_then(Value::as_array)
            .map(|items| {
                items
                    .iter()
                    .take(20)
                    .map(|item| {
                        serde_json::json!({
                            "id": item.get("id"),
                            "host": item.get("metadata").and_then(|m| m.get("host")),
                            "network": item.get("metadata").and_then(|m| m.get("network")),
                            "type": item.get("metadata").and_then(|m| m.get("type")),
                            "upload": item.get("upload"),
                            "download": item.get("download"),
                            "rule": item.get("rule"),
                            "chains": item.get("chains"),
                        })
                    })
                    .collect()
            })
            .unwrap_or_default();
        let mut groups = Vec::new();
        if let Some(map) = proxies.get("proxies").and_then(Value::as_object) {
            for (name, value) in map {
                let kind = value.get("type").and_then(Value::as_str).unwrap_or("");
                if matches!(kind, "Selector" | "URLTest" | "Fallback" | "LoadBalance") {
                    groups.push(serde_json::json!({
                        "name": name,
                        "type": kind,
                        "now": value.get("now"),
                        "all": value.get("all"),
                    }));
                }
            }
        }
        Ok(serde_json::json!({
            "version": version,
            "download_total": connections.get("downloadTotal"),
            "upload_total": connections.get("uploadTotal"),
            "connections_active": connections
                .get("connections")
                .and_then(Value::as_array)
                .map(Vec::len)
                .unwrap_or(0),
            "connections": active,
            "groups": groups,
        })
        .to_string())
    }

    /// Read-only Clash API delay test for a proxy group (`GET /proxies/<name>/delay`).
    pub async fn clash_proxy_delay_json(
        &self,
        proxy_name: &str,
        test_url: &str,
        timeout_ms: u64,
    ) -> Result<String, VpnError> {
        let name = proxy_name.trim();
        if name.is_empty() || name.len() > 128 {
            return Err(VpnError::InvalidConfig(
                "proxy name must be 1..=128 characters".into(),
            ));
        }
        let url = test_url.trim();
        if !url.starts_with("https://") && !url.starts_with("http://") {
            return Err(VpnError::InvalidConfig(
                "delay test URL must be http(s)".into(),
            ));
        }
        let timeout = timeout_ms.clamp(1000, 10_000);
        let encoded =
            percent_encoding::utf8_percent_encode(name, percent_encoding::NON_ALPHANUMERIC)
                .to_string();
        let encoded_url =
            percent_encoding::utf8_percent_encode(url, percent_encoding::NON_ALPHANUMERIC)
                .to_string();
        let value = self
            .clash_get(&format!(
                "/proxies/{encoded}/delay?url={encoded_url}&timeout={timeout}"
            ))
            .await?;
        Ok(value.to_string())
    }

    /// Downloads a subscription URL and replaces the node list.
    pub async fn refresh_nodes(
        &self,
        subscription_url: &str,
    ) -> Result<Vec<VpnNodeSummary>, VpnError> {
        let client = reqwest::Client::builder()
            .user_agent("OmniMusic/0.1 (sing-box node refresh)")
            .timeout(Duration::from_secs(20))
            .build()
            .map_err(|e| VpnError::Network(e.to_string()))?;
        let response = client
            .get(subscription_url)
            .send()
            .await
            .map_err(|e| VpnError::Network(e.to_string()))?;
        if !response.status().is_success() {
            return Err(VpnError::Network(format!(
                "subscription URL returned HTTP {}",
                response.status().as_u16()
            )));
        }
        let body = response
            .text()
            .await
            .map_err(|e| VpnError::Network(e.to_string()))?;
        self.set_nodes(&body)
    }

    /// Measures TCP latency to every node concurrently and stores the result.
    pub fn probe_nodes(&self) -> Result<Vec<VpnNodeSummary>, VpnError> {
        let snapshot = self.lock_state().nodes.clone();
        if snapshot.is_empty() {
            return Ok(Vec::new());
        }
        let latencies = futures_blocking_probe(&snapshot);
        let mut st = self.lock_state();
        for (i, node) in st.nodes.iter_mut().enumerate() {
            node.latency_ms = latencies.get(&i).copied().flatten();
        }
        Ok(st.nodes.iter().map(VpnNode::summary).collect())
    }

    /// Probes nodes and selects the fastest reachable one for the next start.
    pub fn select_fastest_node(&self) -> Result<Option<VpnNodeSummary>, VpnError> {
        let summaries = self.probe_nodes()?;
        if summaries.is_empty() {
            return Ok(None);
        }
        let fastest = summaries
            .iter()
            .filter(|s| s.latency_ms.is_some())
            .min_by_key(|s| s.latency_ms.unwrap_or(u32::MAX))
            .cloned()
            .ok_or_else(|| VpnError::Network("no VPN node is reachable".into()))?;
        let mut st = self.lock_state();
        st.preferred_node_id = Some(fastest.id.clone());
        Ok(Some(fastest))
    }

    fn set_error(&self, mode: VpnMode, port: u16, message: String) {
        let mut st = self.lock_state();
        st.clash_port = None;
        st.clash_secret = None;
        st.status = VpnStatus {
            state: VpnState::Error,
            mode,
            proxy_host: LOOPBACK_HOST.to_string(),
            proxy_port: port,
            active_node: None,
            latency_ms: None,
            node_count: st.nodes.len(),
            last_error: Some(message),
        };
    }

    fn lock_state(&self) -> std::sync::MutexGuard<'_, EngineState> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }
}

#[async_trait]
impl VpnProvider for VpnEngine {
    async fn start(
        &self,
        mode: VpnMode,
        port: u16,
        config_override: Option<&str>,
    ) -> Result<VpnStatus, VpnError> {
        VpnEngine::start(self, mode, port, config_override).await
    }

    async fn stop(&self) -> Result<VpnStatus, VpnError> {
        VpnEngine::stop(self).await
    }

    fn status(&self) -> VpnStatus {
        VpnEngine::status(self)
    }

    async fn refresh_nodes(&self, subscription_url: &str) -> Result<Vec<VpnNodeSummary>, VpnError> {
        VpnEngine::refresh_nodes(self, subscription_url).await
    }

    async fn select_fastest_node(&self) -> Result<Option<VpnNodeSummary>, VpnError> {
        VpnEngine::select_fastest_node(self)
    }
}

fn create_temp_dir() -> Result<PathBuf, VpnError> {
    // Android has no writable system temp directory for untrusted apps; the Flutter layer points
    // OMNIMUSIC_TEMP_DIR at the app's private cache directory before VPN start.
    let base = std::env::var_os("OMNIMUSIC_TEMP_DIR")
        .filter(|value| !value.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(std::env::temp_dir);
    create_temp_dir_in(&base)
}

fn create_temp_dir_in(base: &Path) -> Result<PathBuf, VpnError> {
    let nonce = TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let dir = base.join(format!("omnimusic-vpn-{}-{nonce}", std::process::id()));
    std::fs::create_dir_all(&dir)
        .map_err(|e| VpnError::Process(format!("cannot create temp dir: {e}")))?;
    Ok(dir)
}

async fn read_stderr(path: &Path) -> String {
    let mut text = String::new();
    if let Ok(mut file) = tokio::fs::File::open(path).await {
        let mut buf = Vec::new();
        if file.read_to_end(&mut buf).await.is_ok() {
            text = String::from_utf8_lossy(&buf).into_owned();
        }
    }
    if text.len() > 2000 {
        let start = text.len() - 2000;
        text = text[start..].to_string();
    }
    text
}

fn futures_blocking_probe(nodes: &[VpnNode]) -> std::collections::HashMap<usize, Option<u32>> {
    // Small node lists: probe concurrently with a scoped OS thread per node (bounded to 16).
    let mut result = std::collections::HashMap::new();
    let handles: Vec<_> = nodes
        .iter()
        .enumerate()
        .take(16)
        .map(|(i, node)| {
            let host = node.host.clone();
            let port = node.port;
            std::thread::spawn(move || (i, probe_tcp(&host, port)))
        })
        .collect();
    for handle in handles {
        if let Ok((i, latency)) = handle.join() {
            result.insert(i, latency);
        }
    }
    for i in 16..nodes.len() {
        result.insert(i, None);
    }
    result
}

fn probe_tcp(host: &str, port: u16) -> Option<u32> {
    let start = Instant::now();
    let addrs = std::net::ToSocketAddrs::to_socket_addrs(&(host, port)).ok()?;
    for addr in addrs.take(4) {
        if std::net::TcpStream::connect_timeout(&addr, LATENCY_TIMEOUT).is_ok() {
            return Some(start.elapsed().as_millis().min(u32::MAX as u128) as u32);
        }
    }
    None
}

/// Finds a free loopback port for tests / first run.
pub fn find_free_loopback_port() -> Option<u16> {
    TcpListener::bind((LOOPBACK_HOST, 0))
        .ok()
        .and_then(|l| l.local_addr().ok())
        .map(|a| a.port())
}

/// Locates the pinned sing-box binary next to the executable, via env override, or in `third_party/`.
pub fn resolve_singbox_binary() -> Option<PathBuf> {
    if let Some(path) = std::env::var_os("OMNIMUSIC_SINGBOX_BIN") {
        let path = PathBuf::from(path);
        if path.is_file() {
            return Some(path);
        }
    }
    let exe_dir = std::env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(Path::to_path_buf));
    if let Some(dir) = exe_dir {
        for name in bundle_candidates() {
            let candidate = dir.join(name);
            if candidate.is_file() {
                return Some(candidate);
            }
        }
    }
    let manifest_dir = Path::new(env!("CARGO_MANIFEST_DIR"));
    if let Some(repo_root) = manifest_dir.ancestors().nth(3) {
        for rel in [
            "third_party/sing-box/v1.14.11/windows-x64/sing-box.exe",
            "third_party/sing-box/v1.14.11/android-arm64/sing-box",
        ] {
            let candidate = repo_root.join(rel);
            if candidate.is_file() {
                return Some(candidate);
            }
        }
    }
    None
}

fn bundle_candidates() -> &'static [&'static str] {
    #[cfg(target_os = "windows")]
    {
        &[
            "sing-box.exe",
            "sing-box/windows-x64/sing-box.exe",
            "third_party/sing-box/windows-x64/sing-box.exe",
        ]
    }
    #[cfg(not(target_os = "windows"))]
    {
        &["libsingbox.so", "sing-box", "sing-box/sing-box"]
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn finds_committed_singbox_binary() {
        let path = resolve_singbox_binary().expect("pinned sing-box binary must be present");
        assert!(path.is_file(), "{}", path.display());
    }

    #[test]
    fn creates_temp_dir_under_writable_base() {
        let root = std::env::temp_dir().join(format!("omni-vpn-test-{}", std::process::id()));
        let dir = create_temp_dir_in(&root).expect("temp dir");
        assert!(dir.is_dir());
        assert!(dir.starts_with(&root));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn set_nodes_and_parse_errors() {
        let engine = VpnEngine::new("missing-sing-box", VpnSettings::default());
        let nodes = engine
            .set_nodes(
                r#"[
                    {"type":"vless","tag":"A","server":"a.example.org","server_port":443,"uuid":"11111111-1111-1111-1111-111111111111"},
                    {"type":"trojan","tag":"B","server":"b.example.org","server_port":443,"password":"pw"}
                ]"#,
            )
            .unwrap();
        assert_eq!(nodes.len(), 2);
        assert_eq!(engine.nodes().len(), 2);
        assert!(engine.set_nodes("garbage").is_err());
    }

    #[tokio::test]
    async fn missing_binary_fails_cleanly() {
        let mut engine = VpnEngine::new("definitely-missing-sing-box", VpnSettings::default());
        engine.binary = PathBuf::from("/definitely/missing/sing-box");
        let err = engine.start(VpnMode::Auto, 0, None).await.unwrap_err();
        assert!(matches!(err, VpnError::Process(_)));
        assert_eq!(engine.status().state, VpnState::Error);
    }

    #[tokio::test]
    async fn real_singbox_proxies_tcp_without_tun() {
        if !cfg!(target_os = "windows") {
            // The repository pins the official Windows x64 and Android arm64 sing-box builds.
            // The real sidecar test runs on Windows hosts (and is covered by Android device smoke);
            // Linux CI has no runnable pinned binary for this architecture.
            eprintln!("skipping real sing-box sidecar test: host is not Windows and has no pinned sing-box build");
            return;
        }
        let binary = resolve_singbox_binary().expect("pinned sing-box binary");
        let port = find_free_loopback_port().expect("free port");
        let engine = VpnEngine::new(binary, VpnSettings::default());

        // Local target HTTP server reached *through* the sing-box SOCKS5 inbound.
        let target = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let target_addr = target.local_addr().unwrap();
        let server = tokio::spawn(async move {
            let (mut socket, _) = target.accept().await.unwrap();
            let mut buf = [0u8; 1024];
            let _ = socket.read(&mut buf).await;
            use tokio::io::AsyncWriteExt;
            socket
                .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
                .await
                .unwrap();
        });

        let status = engine.start(VpnMode::Auto, port, None).await.unwrap();
        assert_eq!(status.state, VpnState::Running);
        assert_eq!(status.proxy_host, "127.0.0.1");
        assert_eq!(status.proxy_port, port);

        let proxy = reqwest::Proxy::all(format!("socks5h://127.0.0.1:{port}")).unwrap();
        let client = reqwest::Client::builder()
            .proxy(proxy)
            .timeout(Duration::from_secs(8))
            .build()
            .unwrap();
        let body = client
            .get(format!("http://{target_addr}/health"))
            .send()
            .await
            .unwrap()
            .text()
            .await
            .unwrap();
        assert_eq!(body, "ok");
        server.await.unwrap();

        let stopped = engine.stop().await.unwrap();
        assert_eq!(stopped.state, VpnState::Stopped);
        assert!(tokio::net::TcpStream::connect((LOOPBACK_HOST, port))
            .await
            .is_err());
    }

    #[tokio::test]
    async fn direct_only_starts_nothing_and_reports_stopped() {
        let engine = VpnEngine::new("unused", VpnSettings::default());
        let status = engine
            .start(VpnMode::DirectOnly, 10809, None)
            .await
            .unwrap();
        assert_eq!(status.state, VpnState::Stopped);
        assert_eq!(status.mode, VpnMode::DirectOnly);
    }

    #[test]
    fn fastest_local_tcp_node_is_selected() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        std::thread::spawn(move || {
            for stream in listener.incoming().take(3) {
                drop(stream);
            }
        });
        let engine = VpnEngine::new("unused", VpnSettings::default());
        let payload = format!(
            r#"[{{"type":"socks","tag":"local","server":"127.0.0.1","server_port":{port}}}]"#
        );
        engine.set_nodes(&payload).unwrap();
        let fastest = engine.select_fastest_node().unwrap().unwrap();
        assert_eq!(fastest.label, "local");
        assert!(fastest.latency_ms.is_some());
    }

    #[test]
    fn node_override_json_is_valid_outbound() {
        let value = json!({
            "type": "vless", "server": "x.example.org", "server_port": 443,
            "uuid": "11111111-1111-1111-1111-111111111111"
        });
        let node = node_from_outbound(&value).unwrap();
        assert_eq!(node.protocol, "vless");
    }
}
