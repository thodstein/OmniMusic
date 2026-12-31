//! Sandboxed JavaScript runtime for plugin operations.
//!
//! Every operation runs the plugin entry source in a **fresh** `boa_engine::Context`. Boa is a
//! pure-Rust ECMAScript engine with no filesystem, process, network or module loader access, so
//! the sandbox has no host capabilities other than the explicitly registered `omni` object:
//!
//! * `omni.fetch(url, options?)` — host-mediated HTTP(S) with capability, host allowlist, scheme,
//!   redirect, count, size and time bounds (see [`MAX_FETCHES_PER_CALL`] etc.).
//! * `omni.log(message)` — bounded log collection (retrievable via
//!   [`PluginRuntime::call_operation_with_logs`]).
//! * `omni.version()` — host plugin runtime version string.
//!
//! ## Bounded execution
//!
//! * Boa `RuntimeLimits`: `loop_iteration_limit` ([`MAX_LOOP_ITERATIONS`]), `recursion_limit`
//!   ([`MAX_RECURSION_DEPTH`]), `stack_size_limit` ([`MAX_VM_STACK_SIZE`]) and `backtrace_limit`.
//!   Exceeding a limit aborts evaluation with an engine `RuntimeLimitError` that JavaScript cannot
//!   catch — this is what stops `while (true) {}` and unbounded recursion.
//! * Wall-clock budget ([`CALL_TIMEOUT_MS`]): checked before and after every phase and before every
//!   host fetch; each fetch timeout is clamped to the remaining budget. JavaScript hosts have no
//!   timers (`setTimeout`/`setInterval` are absent), so the only long-running host call is
//!   `omni.fetch`, which is bounded by the remaining budget. A call that finishes after the
//!   deadline fails with a timeout error.
//! * Output size ([`MAX_OUTPUT_BYTES`]), argument size ([`MAX_ARGS_BYTES`]), entry size
//!   ([`MAX_ENTRY_BYTES`]) and log buffers are capped.

use std::future::Future;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use boa_engine::error::{EngineError, TryNativeError};
use boa_engine::object::{FunctionObjectBuilder, ObjectInitializer};
use boa_engine::property::{Attribute, PropertyKey};
use boa_engine::{
    js_string, Context, JsError, JsNativeError, JsObject, JsResult, JsString, JsValue,
    NativeFunction, Source,
};
use network::NetworkClient;
use serde_json::{Map, Value};
use url::Url;

use crate::error::PluginError;
use crate::manifest::{
    host_matches_allowed, Capability, PluginOperation, CURRENT_PLUGIN_API_VERSION,
};
use crate::util::{host_from_url, now_ms, truncate_utf8, validate_outbound_url};

/// Wall-clock budget of a single plugin operation (milliseconds).
pub const CALL_TIMEOUT_MS: u64 = 5_000;
/// Per-`omni.fetch` timeout (milliseconds); clamped to the remaining call budget.
pub const FETCH_TIMEOUT_MS: u64 = 10_000;
/// Maximum number of `omni.fetch` calls per plugin operation.
pub const MAX_FETCHES_PER_CALL: u32 = 20;
/// Maximum response body accepted from `omni.fetch` (bytes).
pub const MAX_FETCH_RESPONSE_BYTES: usize = 2 * 1024 * 1024;
/// Maximum redirect hops followed by `omni.fetch`.
pub const MAX_REDIRECTS: usize = 3;
/// Maximum request headers accepted from `options.headers`.
pub const MAX_REQUEST_HEADERS: usize = 16;
/// Maximum `options.body` length (bytes).
pub const MAX_REQUEST_BODY_BYTES: usize = 64 * 1024;
/// Maximum number of response headers exposed to the plugin.
pub const MAX_RESPONSE_HEADERS: usize = 64;
/// Maximum log entries kept per call.
pub const MAX_LOG_ENTRIES: usize = 100;
/// Maximum UTF-8 bytes of a single log line.
pub const MAX_LOG_ENTRY_BYTES: usize = 512;
/// Maximum total bytes of collected logs.
pub const MAX_LOG_TOTAL_BYTES: usize = 16 * 1024;
/// Maximum loop iterations per plugin call (`RuntimeLimits::loop_iteration_limit`).
pub const MAX_LOOP_ITERATIONS: u64 = 2_000_000;
/// Maximum JavaScript call recursion depth.
pub const MAX_RECURSION_DEPTH: usize = 64;
/// Maximum Boa VM stack size.
pub const MAX_VM_STACK_SIZE: usize = 10 * 1024;
/// Maximum serialized JSON output produced by a plugin operation (bytes).
pub const MAX_OUTPUT_BYTES: usize = 1024 * 1024;
/// Maximum serialized JSON argument input accepted by a plugin operation (bytes).
pub const MAX_ARGS_BYTES: usize = 1024 * 1024;
/// Maximum plugin entry source size (bytes) loaded by the manager.
pub const MAX_ENTRY_BYTES: usize = 256 * 1024;
/// Maximum `manifest.json` size (bytes) loaded by the manager.
pub const MAX_MANIFEST_BYTES: usize = 64 * 1024;

const MAX_SEARCH_RESULTS: usize = 200;
const MAX_IMPORT_ENTRIES: usize = 10_000;
const MAX_HEADER_VALUE_BYTES: usize = 1024;
const MAX_ERROR_MESSAGE_CHARS: usize = 512;

/// Static configuration of one [`PluginRuntime`].
#[derive(Debug, Clone)]
pub struct RuntimeConfig {
    pub plugin_id: String,
    pub plugin_version: String,
    pub capabilities: Vec<Capability>,
    pub allowed_hosts: Vec<String>,
    pub entry_source: String,
}

/// Sandboxed executor for one plugin. Safe to reuse: every operation gets a fresh JS context.
pub struct PluginRuntime {
    config: RuntimeConfig,
    network: Option<NetworkClient>,
    transport: Option<Arc<FetchTransport>>,
    tokio_rt: Option<Arc<tokio::runtime::Runtime>>,
}

impl PluginRuntime {
    /// Creates a runtime without host networking (`omni.fetch` fails with `network_unavailable`).
    pub fn new(config: RuntimeConfig) -> Self {
        Self {
            config,
            network: None,
            transport: None,
            tokio_rt: None,
        }
    }

    /// Creates a runtime whose `omni.fetch` follows `network`'s routing mode and split-routing
    /// decision. Proxied routes fail closed unless a loopback SOCKS5 port is supplied through
    /// [`PluginRuntime::with_network_and_proxy`].
    pub fn with_network(
        config: RuntimeConfig,
        network: NetworkClient,
        tokio_rt: Arc<tokio::runtime::Runtime>,
    ) -> Result<Self, PluginError> {
        Self::with_network_and_proxy(config, network, None, tokio_rt)
    }

    /// Same as [`PluginRuntime::with_network`], additionally wiring the loopback SOCKS5 port used
    /// by the in-app proxy for proxied routes (`127.0.0.1:<socks_port>`).
    pub fn with_network_and_proxy(
        config: RuntimeConfig,
        network: NetworkClient,
        socks_port: Option<u16>,
        tokio_rt: Arc<tokio::runtime::Runtime>,
    ) -> Result<Self, PluginError> {
        let transport = FetchTransport::build(socks_port).map_err(PluginError::Runtime)?;
        Ok(Self {
            config,
            network: Some(network),
            transport: Some(Arc::new(transport)),
            tokio_rt: Some(tokio_rt),
        })
    }

    pub fn config(&self) -> &RuntimeConfig {
        &self.config
    }

    /// Executes `operation` with JSON `args` and returns the validated JSON result as a string.
    pub fn call_operation(
        &self,
        operation: PluginOperation,
        args: &Value,
    ) -> Result<String, PluginError> {
        self.call_operation_with_logs(operation, args)
            .map(|(json, _logs)| json)
    }

    /// Same as [`PluginRuntime::call_operation`], also returning the bounded `omni.log` lines.
    pub fn call_operation_with_logs(
        &self,
        operation: PluginOperation,
        args: &Value,
    ) -> Result<(String, Vec<String>), PluginError> {
        let required = operation.required_capability();
        if !self.config.capabilities.contains(&required) {
            return Err(PluginError::CapabilityDenied {
                plugin: self.config.plugin_id.clone(),
                capability: required.as_str().to_string(),
            });
        }
        let args_json = serde_json::to_string(args)
            .map_err(|error| PluginError::InvalidArgument(format!("invalid arguments: {error}")))?;
        validate_args(operation, args, args_json.len())?;

        let started = Instant::now();
        let bridge = HostBridge(Arc::new(Mutex::new(HostState {
            plugin_id: self.config.plugin_id.clone(),
            capabilities: self.config.capabilities.clone(),
            allowed_hosts: self.config.allowed_hosts.clone(),
            current_capability: required,
            logs: Vec::new(),
            log_bytes: 0,
            fetch_count: 0,
            deadline: started + Duration::from_millis(CALL_TIMEOUT_MS),
            network: self.network.clone(),
            transport: self.transport.clone(),
            tokio_rt: self.tokio_rt.clone(),
        })));

        let mut context = Context::default();
        context
            .runtime_limits_mut()
            .set_loop_iteration_limit(MAX_LOOP_ITERATIONS);
        context
            .runtime_limits_mut()
            .set_recursion_limit(MAX_RECURSION_DEPTH);
        context
            .runtime_limits_mut()
            .set_stack_size_limit(MAX_VM_STACK_SIZE);
        context.runtime_limits_mut().set_backtrace_limit(10);
        context.insert_data(bridge.clone());
        install_omni(&mut context)
            .map_err(|error| PluginError::Runtime(format!("cannot install host API: {error}")))?;

        let load = context.eval(Source::from_bytes(self.config.entry_source.as_bytes()));
        if let Err(error) = load {
            return Err(self.map_script_error(&mut context, error, "plugin entry", started));
        }
        check_deadline(started, "plugin entry")?;

        let export_probe = format!("typeof {} === \"function\"", operation.exported_function());
        let export_check = context
            .eval(Source::from_bytes(export_probe.as_bytes()))
            .map_err(|error| {
                self.map_script_error(&mut context, error, "plugin export check", started)
            })?;
        if !export_check.to_boolean() {
            return Err(PluginError::InvalidOutput(format!(
                "plugin {} does not export function {}",
                self.config.plugin_id,
                operation.exported_function()
            )));
        }

        let args_literal = serde_json::to_string(&args_json)
            .map_err(|error| PluginError::Json(error.to_string()))?;
        let call_expr = call_expression(operation);
        let wrapper = format!(
            "(function () {{\n  \"use strict\";\n  var __args = JSON.parse({args_literal});\n  var __out = {call_expr};\n  if (__out && typeof __out.then === \"function\") {{ throw new Error(\"async_not_supported: plugin operations must return plain values\"); }}\n  var __json = JSON.stringify(__out === undefined ? null : __out);\n  return __json === undefined ? \"null\" : __json;\n}})()"
        );
        let result_value = context
            .eval(Source::from_bytes(wrapper.as_bytes()))
            .map_err(|error| {
                self.map_script_error(&mut context, error, "plugin operation", started)
            })?;
        check_deadline(started, "plugin operation")?;

        let result_json = extract_result_string(&result_value)?;
        let output: Value = serde_json::from_str(&result_json).map_err(|error| {
            PluginError::InvalidOutput(format!("plugin returned invalid JSON: {error}"))
        })?;
        validate_output(operation, &output)?;
        let normalized = serde_json::to_string(&output).map_err(|error| {
            PluginError::InvalidOutput(format!("cannot serialize output: {error}"))
        })?;
        if normalized.len() > MAX_OUTPUT_BYTES {
            return Err(PluginError::InvalidOutput(format!(
                "output exceeds the {MAX_OUTPUT_BYTES} byte limit"
            )));
        }
        check_deadline(started, "plugin operation")?;

        let logs = bridge.lock().logs.clone();
        Ok((normalized, logs))
    }

    fn map_script_error(
        &self,
        context: &mut Context,
        error: JsError,
        stage: &str,
        started: Instant,
    ) -> PluginError {
        if started.elapsed() > Duration::from_millis(CALL_TIMEOUT_MS) {
            return PluginError::Timeout(format!(
                "{stage} exceeded the {CALL_TIMEOUT_MS} ms budget"
            ));
        }
        match error.try_native(context) {
            Err(TryNativeError::EngineError { source }) => match source {
                EngineError::RuntimeLimit(limit) => {
                    PluginError::ResourceLimit(format!("{stage}: {limit}"))
                }
                EngineError::Panic(panic) => PluginError::Script(format!(
                    "{stage}: engine panic: {}",
                    truncate_utf8(panic.message(), MAX_ERROR_MESSAGE_CHARS)
                )),
            },
            Err(TryNativeError::InvalidMessageEncoding) => {
                PluginError::Script(format!("{stage}: error message is not valid Unicode"))
            }
            Ok(native) => PluginError::Script(format!(
                "{stage}: {}: {}",
                native.kind(),
                truncate_utf8(native.message(), MAX_ERROR_MESSAGE_CHARS)
            )),
            Err(other) => {
                let message = error.into_erased(context).to_string();
                PluginError::Script(format!(
                    "{stage}: {other}: {}",
                    truncate_utf8(&message, MAX_ERROR_MESSAGE_CHARS)
                ))
            }
        }
    }
}

fn check_deadline(started: Instant, stage: &str) -> Result<(), PluginError> {
    if started.elapsed() > Duration::from_millis(CALL_TIMEOUT_MS) {
        return Err(PluginError::Timeout(format!(
            "{stage} exceeded the {CALL_TIMEOUT_MS} ms budget"
        )));
    }
    Ok(())
}

fn call_expression(operation: PluginOperation) -> &'static str {
    match operation {
        PluginOperation::Search => {
            "search(String(__args.query), (__args.opts && typeof __args.opts === \"object\") ? __args.opts : {})"
        }
        PluginOperation::Resolve => {
            "resolve((__args.track && typeof __args.track === \"object\") ? __args.track : {})"
        }
        PluginOperation::FetchLyrics => {
            "fetchLyrics((__args.track && typeof __args.track === \"object\") ? __args.track : {})"
        }
        PluginOperation::FetchChart => "fetchChart(String(__args.id))",
        PluginOperation::ParseImport => "parseImport(String(__args.input))",
    }
}

fn extract_result_string(value: &JsValue) -> Result<String, PluginError> {
    let Some(text) = value.as_string() else {
        return Err(PluginError::InvalidOutput(
            "plugin operation did not return a JSON string".into(),
        ));
    };
    if text.len() > MAX_OUTPUT_BYTES {
        return Err(PluginError::InvalidOutput(format!(
            "output exceeds the {MAX_OUTPUT_BYTES} byte limit"
        )));
    }
    let json = text.to_std_string().map_err(|_| {
        PluginError::InvalidOutput("plugin output contains invalid Unicode surrogates".into())
    })?;
    if json.len() > MAX_OUTPUT_BYTES {
        return Err(PluginError::InvalidOutput(format!(
            "output exceeds the {MAX_OUTPUT_BYTES} byte limit"
        )));
    }
    Ok(json)
}

// ---------------------------------------------------------------------------------------------
// Host state and native `omni` API
// ---------------------------------------------------------------------------------------------

struct HostState {
    plugin_id: String,
    capabilities: Vec<Capability>,
    allowed_hosts: Vec<String>,
    current_capability: Capability,
    logs: Vec<String>,
    log_bytes: usize,
    fetch_count: u32,
    deadline: Instant,
    network: Option<NetworkClient>,
    transport: Option<Arc<FetchTransport>>,
    tokio_rt: Option<Arc<tokio::runtime::Runtime>>,
}

/// HTTP clients used by `omni.fetch`. They deliberately disable automatic redirect following so
/// every redirect hop is re-validated against scheme and `allowed_hosts` rules before it is sent.
/// Routing decisions (RF-direct / EU-proxy) come from the shared [`NetworkClient`] router and
/// circuit breaker so plugin traffic obeys the same split routing and health state.
struct FetchTransport {
    direct: reqwest::Client,
    proxied: Option<reqwest::Client>,
}

impl FetchTransport {
    fn build(socks_port: Option<u16>) -> Result<Self, String> {
        let builder = |user_agent: &str| {
            reqwest::Client::builder()
                .user_agent(user_agent)
                .redirect(reqwest::redirect::Policy::none())
                .connect_timeout(Duration::from_secs(8))
                .pool_max_idle_per_host(4)
        };
        let direct = builder("OmniMusicPlugins/0.7.0")
            .build()
            .map_err(|error| format!("cannot build the direct plugin HTTP client: {error}"))?;
        let proxied = match socks_port {
            Some(port) => {
                let proxy = reqwest::Proxy::all(format!("socks5h://127.0.0.1:{port}")).map_err(
                    |error| format!("cannot configure the plugin SOCKS5 proxy: {error}"),
                )?;
                let client = builder("OmniMusicPlugins/0.7.0")
                    .proxy(proxy)
                    .build()
                    .map_err(|error| {
                        format!("cannot build the proxied plugin HTTP client: {error}")
                    })?;
                Some(client)
            }
            None => None,
        };
        Ok(Self { direct, proxied })
    }

    fn client_for(&self, network: &NetworkClient, url: &str) -> Result<reqwest::Client, String> {
        let decision = network.router().decide(url, network.mode());
        if !network.breaker().allow(&decision.host, now_ms()) {
            return Err(format!("circuit_open: {}", decision.host));
        }
        if decision.via_proxy {
            match &self.proxied {
                Some(client) => Ok(client.clone()),
                None => Err(format!(
                    "proxy_unavailable: route for {} requires the in-app SOCKS5 proxy",
                    decision.host
                )),
            }
        } else {
            Ok(self.direct.clone())
        }
    }

    fn record_status(&self, network: &NetworkClient, host: &str, status: reqwest::StatusCode) {
        if status.is_server_error() || status.as_u16() == 429 {
            network.breaker().record_failure(host, now_ms());
        } else {
            network.breaker().record_success(host);
        }
    }
}

#[derive(Clone)]
struct HostBridge(Arc<Mutex<HostState>>);

impl HostBridge {
    fn lock(&self) -> MutexGuard<'_, HostState> {
        self.0
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum FetchMethod {
    Get,
    Post,
}

#[derive(Debug, Clone)]
struct FetchOptions {
    method: FetchMethod,
    headers: Vec<(String, String)>,
    body: Option<String>,
}

impl Default for FetchOptions {
    fn default() -> Self {
        Self {
            method: FetchMethod::Get,
            headers: Vec::new(),
            body: None,
        }
    }
}

struct FetchResponse {
    ok: bool,
    status: u16,
    url: String,
    headers: Vec<(String, String)>,
    body: String,
}

enum FetchFailure {
    Timeout,
    Message(String),
}

fn host_version() -> String {
    format!(
        "{}+api{}",
        env!("CARGO_PKG_VERSION"),
        CURRENT_PLUGIN_API_VERSION
    )
}

fn install_omni(context: &mut Context) -> JsResult<()> {
    let fetch_fn =
        FunctionObjectBuilder::new(context.realm(), NativeFunction::from_fn_ptr(omni_fetch))
            .name(js_string!("fetch"))
            .length(2)
            .constructor(false)
            .build();
    let log_fn = FunctionObjectBuilder::new(context.realm(), NativeFunction::from_fn_ptr(omni_log))
        .name(js_string!("log"))
        .length(1)
        .constructor(false)
        .build();
    let version_fn =
        FunctionObjectBuilder::new(context.realm(), NativeFunction::from_fn_ptr(omni_version))
            .name(js_string!("version"))
            .length(0)
            .constructor(false)
            .build();
    let read_only = Attribute::default();
    let mut initializer = ObjectInitializer::new(context);
    initializer
        .property(js_string!("fetch"), fetch_fn, read_only)
        .property(js_string!("log"), log_fn, read_only)
        .property(js_string!("version"), version_fn, read_only);
    let omni = initializer.build();
    context.register_global_property(js_string!("omni"), omni, read_only)
}

fn omni_version(_this: &JsValue, _args: &[JsValue], _context: &mut Context) -> JsResult<JsValue> {
    Ok(JsValue::from(JsString::from(host_version())))
}

fn omni_log(_this: &JsValue, args: &[JsValue], context: &mut Context) -> JsResult<JsValue> {
    let Some(bridge) = context.get_data::<HostBridge>().cloned() else {
        return Ok(JsValue::undefined());
    };
    let message = match args.first() {
        None => "undefined".to_string(),
        Some(value) if value.is_undefined() => "undefined".to_string(),
        Some(value) if value.is_null() => "null".to_string(),
        Some(value) => match value.as_string() {
            Some(text) => truncate_utf8(&text.to_std_string_escaped(), MAX_LOG_ENTRY_BYTES),
            None => match value.to_string(context) {
                Ok(rendered) => {
                    truncate_utf8(&rendered.to_std_string_escaped(), MAX_LOG_ENTRY_BYTES)
                }
                Err(_) => "[unprintable]".to_string(),
            },
        },
    };
    let mut state = bridge.lock();
    if state.logs.len() < MAX_LOG_ENTRIES
        && state.log_bytes.saturating_add(message.len()) <= MAX_LOG_TOTAL_BYTES
    {
        state.log_bytes += message.len();
        state.logs.push(message);
    }
    Ok(JsValue::undefined())
}

fn omni_fetch(_this: &JsValue, args: &[JsValue], context: &mut Context) -> JsResult<JsValue> {
    let Some(bridge) = context.get_data::<HostBridge>().cloned() else {
        return Err(JsNativeError::error()
            .with_message("omni.fetch: host_state_unavailable")
            .into());
    };
    let Some(url_text) = args.first().and_then(JsValue::as_string) else {
        return Err(JsNativeError::typ()
            .with_message("omni.fetch: url must be a string")
            .into());
    };
    let url_text = url_text.to_std_string().map_err(|_| {
        JsNativeError::typ().with_message("omni.fetch: url contains invalid Unicode surrogates")
    })?;
    let mut options = FetchOptions::default();
    if let Some(value) = args.get(1) {
        if !value.is_undefined() && !value.is_null() {
            let Some(object) = value.as_object() else {
                return Err(JsNativeError::typ()
                    .with_message("omni.fetch: options must be an object")
                    .into());
            };
            options = parse_fetch_options(&object, context)
                .map_err(|message| JsNativeError::typ().with_message(message))?;
        }
    }
    match perform_fetch(&bridge, &url_text, &options) {
        Ok(response) => fetch_response_to_js(response, context),
        Err(message) => Err(JsNativeError::error().with_message(message).into()),
    }
}

fn parse_fetch_options(object: &JsObject, context: &mut Context) -> Result<FetchOptions, String> {
    let mut options = FetchOptions::default();
    let method_value = object
        .get(js_string!("method"), context)
        .map_err(|error| format!("omni.fetch: cannot read options.method: {error}"))?;
    if !method_value.is_undefined() && !method_value.is_null() {
        let Some(method) = method_value.as_string() else {
            return Err("omni.fetch: options.method must be a string".into());
        };
        let method = method.to_std_string_escaped().to_ascii_uppercase();
        options.method = match method.as_str() {
            "GET" => FetchMethod::Get,
            "POST" => FetchMethod::Post,
            other => {
                return Err(format!(
                    "omni.fetch: unsupported method {other} (GET or POST only)"
                ))
            }
        };
    }
    let headers_value = object
        .get(js_string!("headers"), context)
        .map_err(|error| format!("omni.fetch: cannot read options.headers: {error}"))?;
    if !headers_value.is_undefined() && !headers_value.is_null() {
        let Some(headers_object) = headers_value.as_object() else {
            return Err("omni.fetch: options.headers must be an object".into());
        };
        let keys = headers_object
            .own_property_keys(context)
            .map_err(|error| format!("omni.fetch: cannot enumerate options.headers: {error}"))?;
        if keys.len() > MAX_REQUEST_HEADERS {
            return Err(format!(
                "omni.fetch: at most {MAX_REQUEST_HEADERS} request headers are allowed"
            ));
        }
        for key in keys {
            let name = match &key {
                PropertyKey::String(text) => text.to_std_string_escaped(),
                PropertyKey::Index(index) => index.get().to_string(),
                PropertyKey::Symbol(_) => continue,
            };
            let value = headers_object
                .get(key, context)
                .map_err(|error| format!("omni.fetch: cannot read header {name}: {error}"))?;
            let Some(value) = value.as_string() else {
                return Err(format!("omni.fetch: header {name} must be a string"));
            };
            let value = value.to_std_string_escaped();
            if value.len() > MAX_HEADER_VALUE_BYTES || value.chars().any(char::is_control) {
                return Err(format!(
                    "omni.fetch: header {name} value is too long or contains control characters"
                ));
            }
            options.headers.push((name, value));
        }
    }
    let body_value = object
        .get(js_string!("body"), context)
        .map_err(|error| format!("omni.fetch: cannot read options.body: {error}"))?;
    if !body_value.is_undefined() && !body_value.is_null() {
        let Some(body) = body_value.as_string() else {
            return Err("omni.fetch: options.body must be a string".into());
        };
        let body = body.to_std_string().map_err(|_| {
            "omni.fetch: options.body contains invalid Unicode surrogates".to_string()
        })?;
        if body.len() > MAX_REQUEST_BODY_BYTES {
            return Err(format!(
                "omni.fetch: request body exceeds the {MAX_REQUEST_BODY_BYTES} byte limit"
            ));
        }
        if options.method != FetchMethod::Post {
            return Err("omni.fetch: options.body requires method POST".into());
        }
        options.body = Some(body);
    }
    Ok(options)
}

fn perform_fetch(
    bridge: &HostBridge,
    url_text: &str,
    options: &FetchOptions,
) -> Result<FetchResponse, String> {
    let url = Url::parse(url_text.trim())
        .map_err(|_| "omni.fetch: unsafe_url: invalid URL".to_string())?;
    validate_outbound_url(&url).map_err(|reason| format!("omni.fetch: unsafe_url: {reason}"))?;
    let host =
        host_from_url(&url).ok_or_else(|| "omni.fetch: unsafe_url: URL has no host".to_string())?;

    let (network, transport, tokio_rt, budget, allowed_hosts) = {
        let mut state = bridge.lock();
        if !state.capabilities.contains(&state.current_capability) {
            return Err(format!(
                "omni.fetch: capability_denied: plugin {} lacks capability {}",
                state.plugin_id, state.current_capability
            ));
        }
        if !host_matches_allowed(&host, &state.allowed_hosts) {
            return Err(format!("omni.fetch: host_not_allowed: {host}"));
        }
        let now = Instant::now();
        if now >= state.deadline {
            return Err("omni.fetch: timeout: plugin call deadline exceeded".into());
        }
        if state.fetch_count >= MAX_FETCHES_PER_CALL {
            return Err(format!(
                "omni.fetch: fetch_limit_exceeded: at most {MAX_FETCHES_PER_CALL} requests per call"
            ));
        }
        state.fetch_count += 1;
        let remaining = state.deadline.saturating_duration_since(now);
        let budget = remaining.min(Duration::from_millis(FETCH_TIMEOUT_MS));
        let Some(network) = state.network.clone() else {
            return Err("omni.fetch: network_unavailable: host network is not configured".into());
        };
        let Some(transport) = state.transport.clone() else {
            return Err("omni.fetch: network_unavailable: host transport is not configured".into());
        };
        let Some(tokio_rt) = state.tokio_rt.clone() else {
            return Err("omni.fetch: network_unavailable: host runtime is not configured".into());
        };
        (
            network,
            transport,
            tokio_rt,
            budget,
            state.allowed_hosts.clone(),
        )
    };

    let options = options.clone();
    let outcome = block_on_host_future(&tokio_rt, async move {
        let fetch_deadline = tokio::time::Instant::now() + budget;
        tokio::time::timeout(
            budget,
            fetch_with_redirects(
                &network,
                &transport,
                &allowed_hosts,
                url,
                &options,
                fetch_deadline,
            ),
        )
        .await
    });
    match outcome {
        Err(error) => Err(format!("omni.fetch: internal_error: {error}")),
        Ok(Err(_elapsed)) => Err(format!(
            "omni.fetch: timeout: request exceeded the {} ms budget",
            budget.as_millis()
        )),
        Ok(Ok(Err(FetchFailure::Timeout))) => Err(format!(
            "omni.fetch: timeout: request exceeded the {} ms budget",
            budget.as_millis()
        )),
        Ok(Ok(Err(FetchFailure::Message(message)))) => Err(message),
        Ok(Ok(Ok(response))) => Ok(response),
    }
}

async fn fetch_with_redirects(
    network: &NetworkClient,
    transport: &FetchTransport,
    allowed_hosts: &[String],
    initial: Url,
    options: &FetchOptions,
    fetch_deadline: tokio::time::Instant,
) -> Result<FetchResponse, FetchFailure> {
    let mut current = initial;
    let mut method = options.method;
    let mut body = options.body.clone();
    for hop in 0..=MAX_REDIRECTS {
        validate_outbound_url(&current)
            .map_err(|reason| FetchFailure::Message(format!("omni.fetch: unsafe_url: {reason}")))?;
        let host = host_from_url(&current).ok_or_else(|| {
            FetchFailure::Message("omni.fetch: unsafe_url: URL has no host".into())
        })?;
        if !host_matches_allowed(&host, allowed_hosts) {
            return Err(FetchFailure::Message(format!(
                "omni.fetch: host_not_allowed: {host}"
            )));
        }
        let remaining = fetch_deadline.saturating_duration_since(tokio::time::Instant::now());
        if remaining.is_zero() {
            return Err(FetchFailure::Timeout);
        }
        let client = transport
            .client_for(network, current.as_str())
            .map_err(|reason| {
                FetchFailure::Message(format!("omni.fetch: network_error: {reason}"))
            })?;
        let http_method = match method {
            FetchMethod::Post => reqwest::Method::POST,
            FetchMethod::Get => reqwest::Method::GET,
        };
        let mut builder = client
            .request(http_method.clone(), current.clone())
            .timeout(remaining);
        for (name, value) in &options.headers {
            let header_name =
                reqwest::header::HeaderName::from_bytes(name.as_bytes()).map_err(|_| {
                    FetchFailure::Message(format!("omni.fetch: invalid_request_header: {name}"))
                })?;
            if is_forbidden_request_header(header_name.as_str()) {
                return Err(FetchFailure::Message(format!(
                    "omni.fetch: forbidden_request_header: {name}"
                )));
            }
            let header_value = reqwest::header::HeaderValue::from_str(value).map_err(|_| {
                FetchFailure::Message(format!("omni.fetch: invalid_request_header: {name}"))
            })?;
            builder = builder.header(header_name, header_value);
        }
        if http_method == reqwest::Method::POST {
            if let Some(body) = &body {
                builder = builder.body(body.clone());
            }
        }
        let mut response = builder.send().await.map_err(|error| {
            if error.is_timeout() {
                FetchFailure::Timeout
            } else {
                FetchFailure::Message(format!(
                    "omni.fetch: network_error: {}",
                    error.without_url()
                ))
            }
        })?;
        let status = response.status();
        transport.record_status(network, &host, status);
        if status.is_redirection() {
            let location = response
                .headers()
                .get(reqwest::header::LOCATION)
                .and_then(|value| value.to_str().ok())
                .map(str::to_string);
            let Some(location) = location else {
                return Err(FetchFailure::Message(format!(
                    "omni.fetch: http_error: status {} without Location header",
                    status.as_u16()
                )));
            };
            if hop == MAX_REDIRECTS {
                return Err(FetchFailure::Message(format!(
                    "omni.fetch: too_many_redirects: limit {MAX_REDIRECTS}"
                )));
            }
            current = current.join(&location).map_err(|_| {
                FetchFailure::Message("omni.fetch: invalid_redirect: bad Location header".into())
            })?;
            let switch_to_get = status.as_u16() == 303
                || ((status.as_u16() == 301 || status.as_u16() == 302)
                    && http_method == reqwest::Method::POST);
            if switch_to_get {
                method = FetchMethod::Get;
                body = None;
            }
            continue;
        }
        let mut bytes = Vec::new();
        while let Some(chunk) = response.chunk().await.map_err(|error| {
            if error.is_timeout() {
                FetchFailure::Timeout
            } else {
                FetchFailure::Message(format!(
                    "omni.fetch: network_error: {}",
                    error.without_url()
                ))
            }
        })? {
            if bytes.len().saturating_add(chunk.len()) > MAX_FETCH_RESPONSE_BYTES {
                return Err(FetchFailure::Message(format!(
                    "omni.fetch: response_too_large: limit {MAX_FETCH_RESPONSE_BYTES} bytes"
                )));
            }
            bytes.extend_from_slice(&chunk);
        }
        let headers = collect_response_headers(response.headers());
        let body_text = String::from_utf8_lossy(&bytes).into_owned();
        return Ok(FetchResponse {
            ok: status.is_success(),
            status: status.as_u16(),
            url: current.to_string(),
            headers,
            body: body_text,
        });
    }
    Err(FetchFailure::Message(
        "omni.fetch: too_many_redirects".into(),
    ))
}

fn is_forbidden_request_header(name: &str) -> bool {
    matches!(
        name,
        "host"
            | "connection"
            | "content-length"
            | "transfer-encoding"
            | "upgrade"
            | "proxy-authorization"
            | "cookie"
            | "set-cookie"
            | "te"
            | "trailer"
    )
}

fn collect_response_headers(headers: &reqwest::header::HeaderMap) -> Vec<(String, String)> {
    let mut out: Vec<(String, String)> = Vec::new();
    for (name, value) in headers.iter() {
        if out.len() >= MAX_RESPONSE_HEADERS {
            break;
        }
        let Ok(value) = value.to_str() else {
            continue;
        };
        let key = name.as_str().to_ascii_lowercase();
        if let Some((_, existing)) = out.iter_mut().find(|(candidate, _)| *candidate == key) {
            if existing.len() < MAX_HEADER_VALUE_BYTES {
                existing.push_str(", ");
                existing.push_str(value);
                *existing = truncate_utf8(existing, MAX_HEADER_VALUE_BYTES);
            }
        } else {
            out.push((key, truncate_utf8(value, MAX_HEADER_VALUE_BYTES)));
        }
    }
    out
}

fn fetch_response_to_js(response: FetchResponse, context: &mut Context) -> JsResult<JsValue> {
    let headers_object = {
        let mut initializer = ObjectInitializer::new(context);
        for (name, value) in &response.headers {
            initializer.property(
                JsString::from(name.as_str()),
                JsString::from(value.as_str()),
                Attribute::all(),
            );
        }
        initializer.build()
    };
    let mut initializer = ObjectInitializer::new(context);
    initializer
        .property(js_string!("ok"), response.ok, Attribute::all())
        .property(
            js_string!("status"),
            i32::from(response.status),
            Attribute::all(),
        )
        .property(
            js_string!("url"),
            JsString::from(response.url.as_str()),
            Attribute::all(),
        )
        .property(js_string!("headers"), headers_object, Attribute::all())
        .property(
            js_string!("body"),
            JsString::from(response.body.as_str()),
            Attribute::all(),
        );
    Ok(JsValue::from(initializer.build()))
}

/// Runs `future` on the crate-owned Tokio runtime from a synchronous call site.
///
/// When the caller already runs inside a Tokio runtime (`Handle::try_current()` succeeds),
/// blocking that worker with `Runtime::block_on` would panic, so the future is driven on a
/// scoped OS thread instead. Otherwise the dedicated runtime is blocked directly.
fn block_on_host_future<T, F>(
    runtime: &tokio::runtime::Runtime,
    future: F,
) -> Result<T, PluginError>
where
    T: Send + 'static,
    F: Future<Output = T> + Send + 'static,
{
    if tokio::runtime::Handle::try_current().is_ok() {
        let handle = runtime.handle().clone();
        std::thread::scope(|scope| scope.spawn(move || handle.block_on(future)).join())
            .map_err(|_| PluginError::Runtime("host network worker thread failed".into()))
    } else {
        Ok(runtime.block_on(future))
    }
}

// ---------------------------------------------------------------------------------------------
// Argument and output validation
// ---------------------------------------------------------------------------------------------

fn validate_args(
    operation: PluginOperation,
    args: &Value,
    serialized_len: usize,
) -> Result<(), PluginError> {
    if serialized_len > MAX_ARGS_BYTES {
        return Err(PluginError::InvalidArgument(format!(
            "arguments exceed the {MAX_ARGS_BYTES} byte limit"
        )));
    }
    let object = args
        .as_object()
        .ok_or_else(|| PluginError::InvalidArgument("arguments must be a JSON object".into()))?;
    match operation {
        PluginOperation::Search => {
            let query = object.get("query").and_then(Value::as_str).ok_or_else(|| {
                PluginError::InvalidArgument("search requires a string `query`".into())
            })?;
            if query.len() > 1024 {
                return Err(PluginError::InvalidArgument(
                    "search `query` exceeds 1024 bytes".into(),
                ));
            }
            if let Some(opts) = object.get("opts") {
                if !opts.is_object() && !opts.is_null() {
                    return Err(PluginError::InvalidArgument(
                        "search `opts` must be an object".into(),
                    ));
                }
            }
        }
        PluginOperation::Resolve | PluginOperation::FetchLyrics => {
            if !object.get("track").is_some_and(Value::is_object) {
                return Err(PluginError::InvalidArgument(format!(
                    "{operation} requires a `track` object"
                )));
            }
        }
        PluginOperation::FetchChart => {
            let id = object.get("id").and_then(Value::as_str).ok_or_else(|| {
                PluginError::InvalidArgument("fetchChart requires a string `id`".into())
            })?;
            if id.is_empty() || id.len() > 256 {
                return Err(PluginError::InvalidArgument(
                    "fetchChart `id` must be 1..=256 bytes".into(),
                ));
            }
        }
        PluginOperation::ParseImport => {
            let input = object.get("input").and_then(Value::as_str).ok_or_else(|| {
                PluginError::InvalidArgument("parseImport requires a string `input`".into())
            })?;
            if input.len() > 768 * 1024 {
                return Err(PluginError::InvalidArgument(
                    "parseImport `input` exceeds 768 KiB".into(),
                ));
            }
        }
    }
    Ok(())
}

fn validate_output(operation: PluginOperation, output: &Value) -> Result<(), PluginError> {
    match operation {
        PluginOperation::Search => validate_search_output(output),
        PluginOperation::Resolve => validate_resolve_output(output),
        PluginOperation::FetchLyrics => validate_lyrics_output(output),
        PluginOperation::FetchChart => validate_chart_output(output),
        PluginOperation::ParseImport => validate_import_output(output),
    }
}

fn validate_search_output(output: &Value) -> Result<(), PluginError> {
    let items = output.as_array().ok_or_else(|| {
        PluginError::InvalidOutput("search must return an array of results".into())
    })?;
    if items.len() > MAX_SEARCH_RESULTS {
        return Err(PluginError::InvalidOutput(format!(
            "search returned {} items (limit {MAX_SEARCH_RESULTS})",
            items.len()
        )));
    }
    for (index, item) in items.iter().enumerate() {
        let object = item.as_object().ok_or_else(|| {
            PluginError::InvalidOutput(format!("search result #{index} is not an object"))
        })?;
        require_string_field(object, "id", 256, &format!("search result #{index}"))?;
        require_string_field(object, "title", 512, &format!("search result #{index}"))?;
        let artists = object
            .get("artists")
            .and_then(Value::as_array)
            .ok_or_else(|| {
                PluginError::InvalidOutput(format!(
                    "search result #{index} is missing the `artists` array"
                ))
            })?;
        if artists.is_empty() || artists.len() > 16 {
            return Err(PluginError::InvalidOutput(format!(
                "search result #{index} must have 1..=16 artists"
            )));
        }
        for artist in artists {
            let Some(artist) = artist.as_str() else {
                return Err(PluginError::InvalidOutput(format!(
                    "search result #{index} has a non-string artist"
                )));
            };
            if artist.trim().is_empty() || artist.len() > 256 {
                return Err(PluginError::InvalidOutput(format!(
                    "search result #{index} has an invalid artist name"
                )));
            }
        }
        optional_string_field(object, "album", 512, &format!("search result #{index}"))?;
        optional_string_field(
            object,
            "youtube_id",
            128,
            &format!("search result #{index}"),
        )?;
        optional_string_field(
            object,
            "source_hint",
            256,
            &format!("search result #{index}"),
        )?;
        if let Some(duration) = object.get("duration_ms") {
            if !duration.is_null() {
                let valid = duration
                    .as_u64()
                    .is_some_and(|value| value <= 24 * 60 * 60 * 1000);
                if !valid {
                    return Err(PluginError::InvalidOutput(format!(
                        "search result #{index} has an invalid `duration_ms`"
                    )));
                }
            }
        }
    }
    Ok(())
}

fn validate_resolve_output(output: &Value) -> Result<(), PluginError> {
    let object = output
        .as_object()
        .ok_or_else(|| PluginError::InvalidOutput("resolve must return an object".into()))?;
    let url = require_string_field(object, "url", 2048, "resolve result")?;
    let parsed = Url::parse(url).map_err(|_| {
        PluginError::InvalidOutput("resolve result `url` must be an absolute http(s) URL".into())
    })?;
    if !matches!(parsed.scheme(), "https" | "http") || parsed.host_str().is_none() {
        return Err(PluginError::InvalidOutput(
            "resolve result `url` must use http or https".into(),
        ));
    }
    let codec = require_string_field(object, "codec", 64, "resolve result")?;
    if codec.trim().is_empty() {
        return Err(PluginError::InvalidOutput(
            "resolve result `codec` must not be empty".into(),
        ));
    }
    if let Some(bitrate) = object.get("bitrate_kbps") {
        if !bitrate.is_null() {
            let valid = bitrate
                .as_u64()
                .is_some_and(|value| (1..=10_000).contains(&value));
            if !valid {
                return Err(PluginError::InvalidOutput(
                    "resolve result `bitrate_kbps` must be 1..=10000".into(),
                ));
            }
        }
    }
    if let Some(expires) = object.get("expires_at_ms") {
        if !expires.is_null() && expires.as_i64().is_none() {
            return Err(PluginError::InvalidOutput(
                "resolve result `expires_at_ms` must be an integer".into(),
            ));
        }
    }
    if let Some(headers) = object.get("headers") {
        if !headers.is_null() {
            let headers = headers.as_object().ok_or_else(|| {
                PluginError::InvalidOutput("resolve result `headers` must be an object".into())
            })?;
            if headers.len() > 32 {
                return Err(PluginError::InvalidOutput(
                    "resolve result has too many `headers`".into(),
                ));
            }
            for (name, value) in headers {
                let Some(value) = value.as_str() else {
                    return Err(PluginError::InvalidOutput(format!(
                        "resolve result header {name} is not a string"
                    )));
                };
                if name.is_empty()
                    || name.len() > 128
                    || !name
                        .bytes()
                        .all(|byte| byte.is_ascii_alphanumeric() || b"-_".contains(&byte))
                {
                    return Err(PluginError::InvalidOutput(format!(
                        "resolve result header name {name:?} is invalid"
                    )));
                }
                if value.len() > 1024 || value.chars().any(char::is_control) {
                    return Err(PluginError::InvalidOutput(format!(
                        "resolve result header {name} value is invalid"
                    )));
                }
            }
        }
    }
    Ok(())
}

fn validate_lyrics_output(output: &Value) -> Result<(), PluginError> {
    if output.is_null() {
        return Ok(());
    }
    let object = output.as_object().ok_or_else(|| {
        PluginError::InvalidOutput("fetchLyrics must return null or an object".into())
    })?;
    let text = require_string_field(object, "text", MAX_OUTPUT_BYTES, "fetchLyrics result")?;
    if text.trim().is_empty() {
        return Err(PluginError::InvalidOutput(
            "fetchLyrics result `text` must not be empty".into(),
        ));
    }
    optional_string_field(object, "synced_lrc", MAX_OUTPUT_BYTES, "fetchLyrics result")?;
    Ok(())
}

fn validate_chart_output(output: &Value) -> Result<(), PluginError> {
    if output.is_array() || output.is_object() {
        Ok(())
    } else {
        Err(PluginError::InvalidOutput(
            "fetchChart must return an array or object".into(),
        ))
    }
}

fn validate_import_output(output: &Value) -> Result<(), PluginError> {
    let object = output
        .as_object()
        .ok_or_else(|| PluginError::InvalidOutput("parseImport must return an object".into()))?;
    let entries = object
        .get("entries")
        .and_then(Value::as_array)
        .ok_or_else(|| {
            PluginError::InvalidOutput("parseImport result is missing the `entries` array".into())
        })?;
    if entries.len() > MAX_IMPORT_ENTRIES {
        return Err(PluginError::InvalidOutput(format!(
            "parseImport returned {} entries (limit {MAX_IMPORT_ENTRIES})",
            entries.len()
        )));
    }
    for (index, entry) in entries.iter().enumerate() {
        let entry = entry.as_object().ok_or_else(|| {
            PluginError::InvalidOutput(format!("parseImport entry #{index} is not an object"))
        })?;
        require_string_field(entry, "title", 512, &format!("parseImport entry #{index}"))?;
        optional_string_field(entry, "artist", 256, &format!("parseImport entry #{index}"))?;
        optional_string_field(entry, "album", 512, &format!("parseImport entry #{index}"))?;
    }
    Ok(())
}

fn require_string_field<'a>(
    object: &'a Map<String, Value>,
    field: &str,
    max_len: usize,
    context: &str,
) -> Result<&'a str, PluginError> {
    let value = object.get(field).and_then(Value::as_str).ok_or_else(|| {
        PluginError::InvalidOutput(format!("{context} is missing string `{field}`"))
    })?;
    if value.len() > max_len {
        return Err(PluginError::InvalidOutput(format!(
            "{context} `{field}` exceeds {max_len} bytes"
        )));
    }
    Ok(value)
}

fn optional_string_field(
    object: &Map<String, Value>,
    field: &str,
    max_len: usize,
    context: &str,
) -> Result<(), PluginError> {
    if let Some(value) = object.get(field) {
        if value.is_null() {
            return Ok(());
        }
        let Some(text) = value.as_str() else {
            return Err(PluginError::InvalidOutput(format!(
                "{context} `{field}` must be a string"
            )));
        };
        if text.len() > max_len {
            return Err(PluginError::InvalidOutput(format!(
                "{context} `{field}` exceeds {max_len} bytes"
            )));
        }
    }
    Ok(())
}
