//! Background Discord RPC worker and public client facade.
//!
//! [`DiscordRpcClient`] owns at most one background task. The task discovers the local Discord IPC
//! endpoint, performs the handshake, tracks the `READY` dispatch, forwards `SET_ACTIVITY` updates
//! (debounced and deduplicated), answers `PING` with `PONG`, and reconnects with exponential
//! backoff when Discord is not running. Caller-facing methods never fail: transport and protocol
//! problems stay inside the worker.

use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use serde_json::{json, Value};
use tokio::io::{AsyncReadExt, ReadHalf, WriteHalf};
use tokio::sync::{mpsc, Mutex};
use tokio::task::JoinHandle;
use tokio::time::Instant;

use crate::activity::DiscordActivity;
use crate::ipc_path_candidates;
use crate::protocol::{
    take_buffered_frame, write_frame, Frame, RpcError, OP_CLOSE, OP_FRAME, OP_HANDSHAKE, OP_PING,
    OP_PONG,
};
use crate::transport::Transport;

/// Default first reconnect delay after Discord is unreachable.
const DEFAULT_BACKOFF_MIN: Duration = Duration::from_secs(1);
/// Default reconnect delay ceiling.
const DEFAULT_BACKOFF_MAX: Duration = Duration::from_secs(60);
/// Default coalescing window for rapid activity updates.
const DEFAULT_DEBOUNCE: Duration = Duration::from_millis(250);
/// Smallest usable reconnect delay (protects against zero-delay busy loops).
const MIN_BACKOFF_STEP: Duration = Duration::from_millis(1);
/// Chunk size for cancel-safe reads from the IPC stream.
const READ_CHUNK_SIZE: usize = 4096;

#[derive(Debug, Clone)]
struct ClientConfig {
    client_id: String,
    endpoint_override: Option<PathBuf>,
    backoff_min: Duration,
    backoff_max: Duration,
    debounce: Duration,
}

#[derive(Debug)]
enum Command {
    SetEnabled(bool),
    SetActivity(Option<Box<DiscordActivity>>),
    Shutdown,
}

struct WorkerHandle {
    cmd_tx: mpsc::UnboundedSender<Command>,
    join: JoinHandle<()>,
}

/// Opt-in client for Discord Rich Presence over the local Discord IPC endpoint.
///
/// The client stays idle until [`DiscordRpcClient::set_enabled`] is called with `true`.
pub struct DiscordRpcClient {
    config: ClientConfig,
    ready: Arc<AtomicBool>,
    shutdown: AtomicBool,
    worker: Mutex<Option<WorkerHandle>>,
}

impl DiscordRpcClient {
    /// Creates a disabled client. Builder methods ([`Self::with_endpoint_override`],
    /// [`Self::with_backoff`], [`Self::with_debounce`]) should be called before the first command.
    pub fn new(client_id: impl Into<String>) -> Self {
        Self {
            config: ClientConfig {
                client_id: client_id.into(),
                endpoint_override: None,
                backoff_min: DEFAULT_BACKOFF_MIN,
                backoff_max: DEFAULT_BACKOFF_MAX,
                debounce: DEFAULT_DEBOUNCE,
            },
            ready: Arc::new(AtomicBool::new(false)),
            shutdown: AtomicBool::new(false),
            worker: Mutex::new(None),
        }
    }

    /// Overrides endpoint discovery with a fixed IPC path (tests and diagnostics).
    pub fn with_endpoint_override(mut self, path: PathBuf) -> Self {
        self.config.endpoint_override = Some(path);
        self
    }

    /// Overrides reconnect backoff bounds (default 1s..60s); `min` is clamped to at least 1ms.
    pub fn with_backoff(mut self, min: Duration, max: Duration) -> Self {
        let min = min.max(MIN_BACKOFF_STEP);
        self.config.backoff_min = min;
        self.config.backoff_max = max.max(min);
        self
    }

    /// Overrides the coalescing window applied to activity updates (default 250ms).
    pub fn with_debounce(mut self, debounce: Duration) -> Self {
        self.config.debounce = debounce;
        self
    }

    /// `true` while a connection is open and Discord sent the `READY` dispatch.
    pub fn is_ready(&self) -> bool {
        self.ready.load(Ordering::Relaxed)
    }

    async fn dispatch(&self, command: Command) {
        if self.shutdown.load(Ordering::Relaxed) {
            return;
        }
        let mut guard = self.worker.lock().await;
        if guard.is_none() {
            let (cmd_tx, cmd_rx) = mpsc::unbounded_channel();
            let worker = Worker::new(self.config.clone(), Arc::clone(&self.ready));
            let join = tokio::spawn(worker.run(cmd_rx));
            *guard = Some(WorkerHandle { cmd_tx, join });
        }
        if let Some(handle) = guard.as_ref() {
            let _ = handle.cmd_tx.send(command);
        }
    }

    /// Enables Rich Presence (connects and reconnects in the background) or disables it.
    ///
    /// Disabling clears the Discord activity and stops reconnecting; the last requested activity
    /// is remembered and re-applied if the client is enabled again.
    pub async fn set_enabled(&self, enabled: bool) {
        self.dispatch(Command::SetEnabled(enabled)).await;
    }

    /// Sets the displayed activity (`None` clears it).
    ///
    /// Rapid updates are debounced, states equal to the last requested state are ignored, and the
    /// activity is sanitized to Discord's limits before it reaches the wire.
    pub async fn update_activity(&self, activity: Option<DiscordActivity>) {
        self.dispatch(Command::SetActivity(activity.map(Box::new)))
            .await;
    }

    /// Clears the Discord activity (best effort), closes the IPC connection and joins the worker.
    ///
    /// The client is unusable for further commands after shutdown.
    pub async fn shutdown(&self) {
        self.shutdown.store(true, Ordering::Relaxed);
        let handle = self.worker.lock().await.take();
        if let Some(WorkerHandle { cmd_tx, join }) = handle {
            let _ = cmd_tx.send(Command::Shutdown);
            drop(cmd_tx);
            let _ = join.await;
        }
        self.ready.store(false, Ordering::Relaxed);
    }
}

struct Connection {
    reader: ReadHalf<Transport>,
    writer: WriteHalf<Transport>,
    buffer: Vec<u8>,
}

enum Event {
    Command(Option<Command>),
    Read(std::io::Result<usize>),
    Timer,
}

struct Worker {
    config: ClientConfig,
    ready_flag: Arc<AtomicBool>,
    enabled: bool,
    ready: bool,
    desired: Option<DiscordActivity>,
    last_sent: Option<DiscordActivity>,
    connection: Option<Connection>,
    nonce: u64,
    backoff: Duration,
    reconnect_at: Option<Instant>,
    debounce_at: Option<Instant>,
}

impl Worker {
    fn new(config: ClientConfig, ready_flag: Arc<AtomicBool>) -> Self {
        let backoff = config.backoff_min;
        Self {
            config,
            ready_flag,
            enabled: false,
            ready: false,
            desired: None,
            last_sent: None,
            connection: None,
            nonce: 0,
            backoff,
            reconnect_at: None,
            debounce_at: None,
        }
    }

    async fn run(mut self, mut cmd_rx: mpsc::UnboundedReceiver<Command>) {
        loop {
            // Drain frames that arrived in the previous read before waiting for new events.
            let buffered = match self.connection.as_mut() {
                Some(connection) => take_buffered_frame(&mut connection.buffer),
                None => Ok(None),
            };
            match buffered {
                Ok(Some(frame)) => {
                    self.handle_frame(frame).await;
                    continue;
                }
                Ok(None) => {}
                Err(_) => self.disconnect(Instant::now()),
            }

            let deadline = match (self.debounce_at, self.reconnect_at) {
                (Some(debounce), Some(reconnect)) => Some(debounce.min(reconnect)),
                (debounce, reconnect) => debounce.or(reconnect),
            };
            let event = {
                let read_future = async {
                    match self.connection.as_mut() {
                        Some(connection) => {
                            let mut chunk = [0u8; READ_CHUNK_SIZE];
                            match connection.reader.read(&mut chunk).await {
                                Ok(count) => {
                                    if count > 0 {
                                        connection.buffer.extend_from_slice(&chunk[..count]);
                                    }
                                    Ok(count)
                                }
                                Err(error) => Err(error),
                            }
                        }
                        None => std::future::pending::<std::io::Result<usize>>().await,
                    }
                };
                let timer_future = async {
                    match deadline {
                        Some(at) => tokio::time::sleep_until(at).await,
                        None => std::future::pending::<()>().await,
                    }
                };
                tokio::select! {
                    command = cmd_rx.recv() => Event::Command(command),
                    read = read_future => Event::Read(read),
                    () = timer_future => Event::Timer,
                }
            };
            match event {
                Event::Command(None) | Event::Command(Some(Command::Shutdown)) => {
                    self.shutdown_worker().await;
                    break;
                }
                Event::Command(Some(command)) => self.handle_command(command).await,
                Event::Read(Ok(0)) => self.disconnect(Instant::now()),
                Event::Read(Ok(_)) => {}
                Event::Read(Err(_)) => self.disconnect(Instant::now()),
                Event::Timer => self.handle_timer().await,
            }
        }
    }

    async fn handle_command(&mut self, command: Command) {
        match command {
            Command::SetEnabled(true) => {
                if self.enabled {
                    return;
                }
                self.enabled = true;
                self.backoff = self.config.backoff_min;
                if self.connection.is_none() {
                    self.reconnect_at = Some(Instant::now());
                }
            }
            Command::SetEnabled(false) => {
                self.enabled = false;
                self.clear_activity_best_effort().await;
                self.drop_connection();
                self.reconnect_at = None;
            }
            Command::SetActivity(activity) => {
                let sanitized = activity
                    .as_deref()
                    .and_then(|activity| activity.sanitized());
                if sanitized == self.desired {
                    return;
                }
                self.desired = sanitized;
                if self.ready {
                    self.debounce_at = Some(Instant::now() + self.config.debounce);
                }
            }
            Command::Shutdown => {}
        }
    }

    async fn handle_timer(&mut self) {
        let now = Instant::now();
        if self.debounce_at.is_some_and(|at| now >= at) {
            self.debounce_at = None;
            if self.ready && self.send_current_activity().await.is_err() {
                self.disconnect(now);
                return;
            }
        }
        if self.reconnect_at.is_some_and(|at| now >= at) {
            self.reconnect_at = None;
            if self.enabled && self.connection.is_none() {
                self.connect(now).await;
            }
        }
    }

    async fn connect(&mut self, now: Instant) {
        let candidates = match &self.config.endpoint_override {
            Some(path) => vec![path.clone()],
            None => ipc_path_candidates(),
        };
        let mut established = None;
        for path in candidates {
            if let Ok(transport) = Transport::connect_path(&path).await {
                established = Some(transport);
                break;
            }
        }
        let Some(transport) = established else {
            self.schedule_reconnect(now);
            return;
        };
        let (reader, mut writer) = tokio::io::split(transport);
        let handshake = Frame {
            op: OP_HANDSHAKE,
            payload: json!({ "v": 1, "client_id": self.config.client_id }),
        };
        if write_frame(&mut writer, &handshake).await.is_err() {
            self.schedule_reconnect(now);
            return;
        }
        self.connection = Some(Connection {
            reader,
            writer,
            buffer: Vec::new(),
        });
        self.ready = false;
        self.ready_flag.store(false, Ordering::Relaxed);
        self.last_sent = None;
        self.debounce_at = None;
        self.backoff = self.config.backoff_min;
    }

    fn schedule_reconnect(&mut self, now: Instant) {
        let delay = self.backoff;
        self.reconnect_at = Some(now + delay);
        self.backoff = self
            .backoff
            .saturating_mul(2)
            .min(self.config.backoff_max)
            .max(self.config.backoff_min);
    }

    fn disconnect(&mut self, now: Instant) {
        let was_enabled = self.enabled;
        self.drop_connection();
        if was_enabled {
            self.schedule_reconnect(now);
        } else {
            self.reconnect_at = None;
        }
    }

    fn drop_connection(&mut self) {
        self.connection = None;
        self.ready = false;
        self.ready_flag.store(false, Ordering::Relaxed);
        self.last_sent = None;
        self.debounce_at = None;
    }

    async fn shutdown_worker(&mut self) {
        self.clear_activity_best_effort().await;
        self.enabled = false;
        self.drop_connection();
        self.reconnect_at = None;
    }

    async fn handle_frame(&mut self, frame: Frame) {
        let now = Instant::now();
        match frame.op {
            OP_PING => {
                let pong = Frame {
                    op: OP_PONG,
                    payload: frame.payload,
                };
                let write_result = match self.connection.as_mut() {
                    Some(connection) => write_frame(&mut connection.writer, &pong).await,
                    None => return,
                };
                if write_result.is_err() {
                    self.disconnect(now);
                }
            }
            OP_FRAME => {
                if is_ready_dispatch(&frame.payload) {
                    self.ready = true;
                    self.ready_flag.store(true, Ordering::Relaxed);
                    self.backoff = self.config.backoff_min;
                    self.last_sent = None;
                    self.debounce_at = None;
                    if self.send_current_activity().await.is_err() {
                        self.disconnect(now);
                    }
                }
            }
            OP_CLOSE => self.disconnect(now),
            OP_PONG => {}
            _ => {}
        }
    }

    async fn send_current_activity(&mut self) -> Result<(), RpcError> {
        if !self.ready || self.last_sent == self.desired {
            return Ok(());
        }
        self.nonce += 1;
        let frame = set_activity_frame(self.desired.as_ref(), &self.nonce.to_string())?;
        let Some(connection) = self.connection.as_mut() else {
            return Ok(());
        };
        write_frame(&mut connection.writer, &frame).await?;
        self.last_sent = self.desired.clone();
        Ok(())
    }

    async fn clear_activity_best_effort(&mut self) {
        if self.last_sent.is_none() {
            return;
        }
        let Some(connection) = self.connection.as_mut() else {
            self.last_sent = None;
            return;
        };
        self.nonce += 1;
        let frame = match set_activity_frame(None, &self.nonce.to_string()) {
            Ok(frame) => frame,
            Err(_) => return,
        };
        if write_frame(&mut connection.writer, &frame).await.is_ok() {
            self.last_sent = None;
        }
    }
}

fn is_ready_dispatch(payload: &Value) -> bool {
    payload.get("cmd").and_then(Value::as_str) == Some("DISPATCH")
        && payload.get("evt").and_then(Value::as_str) == Some("READY")
}

fn set_activity_frame(activity: Option<&DiscordActivity>, nonce: &str) -> Result<Frame, RpcError> {
    let activity_value = match activity {
        Some(activity) => serde_json::to_value(activity)?,
        None => Value::Null,
    };
    let payload = json!({
        "cmd": "SET_ACTIVITY",
        "args": {
            "pid": std::process::id(),
            "activity": activity_value,
        },
        "nonce": nonce,
    });
    Ok(Frame {
        op: OP_FRAME,
        payload,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::activity::DiscordButton;
    use crate::protocol::read_frame;
    use std::sync::atomic::AtomicU64;
    use std::time::Duration;
    use tokio::io::{AsyncRead, AsyncWrite};

    const TEST_CLIENT_ID: &str = "123456789012345678";

    fn test_debounce() -> Duration {
        Duration::from_millis(10)
    }

    fn test_backoff() -> (Duration, Duration) {
        (Duration::from_millis(50), Duration::from_millis(200))
    }

    /// Fake Discord IPC endpoint: a named pipe on Windows, a Unix socket elsewhere.
    #[cfg(windows)]
    mod fake_server {
        use super::*;
        use tokio::net::windows::named_pipe::{NamedPipeServer, ServerOptions};

        pub struct FakeServer {
            name: String,
            listening: Option<NamedPipeServer>,
        }

        impl FakeServer {
            pub fn new(tag: &str) -> Self {
                static COUNTER: AtomicU64 = AtomicU64::new(0);
                let index = COUNTER.fetch_add(1, Ordering::Relaxed);
                let name = format!(
                    r"\\.\pipe\omnimusic-discord-rpc-test-{}-{tag}-{index}",
                    std::process::id()
                );
                let listening = ServerOptions::new()
                    .first_pipe_instance(true)
                    .create(&name)
                    .expect("create first pipe instance");
                Self {
                    name,
                    listening: Some(listening),
                }
            }

            pub fn path(&self) -> PathBuf {
                PathBuf::from(&self.name)
            }

            pub async fn accept(&mut self) -> NamedPipeServer {
                // `connect` is cancel safe and takes `&self`, so a timed-out accept keeps the
                // listening instance usable for the next attempt.
                let listening = self.listening.as_ref().expect("pipe instance to accept on");
                listening.connect().await.expect("client connected to pipe");
                let connected = self.listening.take().expect("connected pipe instance");
                // Keep a fresh listening instance so the client can reconnect after a drop.
                self.listening = Some(
                    ServerOptions::new()
                        .create(&self.name)
                        .expect("create next pipe instance"),
                );
                connected
            }
        }
    }

    #[cfg(unix)]
    mod fake_server {
        use super::*;
        use tokio::net::{UnixListener, UnixStream};

        pub struct FakeServer {
            path: PathBuf,
            directory: PathBuf,
            listener: UnixListener,
        }

        impl FakeServer {
            pub fn new(tag: &str) -> Self {
                static COUNTER: AtomicU64 = AtomicU64::new(0);
                let index = COUNTER.fetch_add(1, Ordering::Relaxed);
                let directory = std::env::temp_dir().join(format!(
                    "omnimusic-discord-rpc-test-{}-{tag}-{index}",
                    std::process::id()
                ));
                std::fs::create_dir_all(&directory).expect("create temp directory");
                let path = directory.join("discord-ipc-0");
                let listener = UnixListener::bind(&path).expect("bind unix listener");
                Self {
                    path,
                    directory,
                    listener,
                }
            }

            pub fn path(&self) -> PathBuf {
                self.path.clone()
            }

            pub async fn accept(&mut self) -> UnixStream {
                self.listener.accept().await.expect("accept unix client").0
            }
        }

        impl Drop for FakeServer {
            fn drop(&mut self) {
                let _ = std::fs::remove_file(&self.path);
                let _ = std::fs::remove_dir(&self.directory);
            }
        }
    }

    use fake_server::FakeServer;

    async fn server_read<S: AsyncRead + Unpin>(stream: &mut S) -> Frame {
        tokio::time::timeout(Duration::from_secs(3), read_frame(stream))
            .await
            .expect("frame within timeout")
            .expect("valid frame")
    }

    async fn server_write<S: AsyncWrite + Unpin>(stream: &mut S, op: u32, payload: Value) {
        tokio::time::timeout(
            Duration::from_secs(3),
            write_frame(stream, &Frame { op, payload }),
        )
        .await
        .expect("write within timeout")
        .expect("frame written");
    }

    async fn expect_no_frame<S: AsyncRead + Unpin>(stream: &mut S, wait: Duration) {
        let result = tokio::time::timeout(wait, read_frame(stream)).await;
        assert!(
            result.is_err(),
            "server unexpectedly received a frame: {result:?}"
        );
    }

    async fn server_handshake<S: AsyncRead + Unpin>(stream: &mut S) {
        let frame = server_read(stream).await;
        assert_eq!(frame.op, OP_HANDSHAKE);
        assert_eq!(frame.payload["v"], json!(1));
        assert_eq!(frame.payload["client_id"], json!(TEST_CLIENT_ID));
    }

    async fn server_send_ready<S: AsyncWrite + Unpin>(stream: &mut S) {
        server_write(
            stream,
            OP_FRAME,
            json!({
                "cmd": "DISPATCH",
                "evt": "READY",
                "data": { "v": 1, "user": { "id": "1", "username": "tester" } }
            }),
        )
        .await;
    }

    async fn wait_for_ready(client: &DiscordRpcClient) {
        let deadline = Instant::now() + Duration::from_secs(3);
        while Instant::now() < deadline {
            if client.is_ready() {
                return;
            }
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
        panic!("client did not become ready within timeout");
    }

    fn sample_activity() -> DiscordActivity {
        DiscordActivity {
            details: "Midnight City".to_string(),
            state: "M83 — Hurry Up, We're Dreaming".to_string(),
            large_image: Some("https://cdn.example.com/art.png".to_string()),
            large_text: Some("Hurry Up, We're Dreaming".to_string()),
            small_image: None,
            small_text: None,
            start_timestamp_ms: Some(1_700_000_000_000),
            end_timestamp_ms: Some(1_700_000_244_000),
            buttons: vec![DiscordButton {
                label: "Open in OmniMusic".to_string(),
                url: "https://example.com/track/1".to_string(),
            }],
            activity_type: Some(0),
        }
    }

    fn test_client(server: &FakeServer) -> DiscordRpcClient {
        let (min, max) = test_backoff();
        DiscordRpcClient::new(TEST_CLIENT_ID)
            .with_endpoint_override(server.path())
            .with_backoff(min, max)
            .with_debounce(test_debounce())
    }

    #[tokio::test]
    async fn handshake_ready_set_activity_and_clear() {
        let mut server = FakeServer::new("activity");
        let client = test_client(&server);

        client.set_enabled(true).await;
        let mut stream = server.accept().await;
        server_handshake(&mut stream).await;
        server_send_ready(&mut stream).await;
        wait_for_ready(&client).await;

        let activity = sample_activity();
        client.update_activity(Some(activity.clone())).await;

        let frame = server_read(&mut stream).await;
        assert_eq!(frame.op, OP_FRAME);
        assert_eq!(frame.payload["cmd"], json!("SET_ACTIVITY"));
        assert_eq!(frame.payload["args"]["pid"], json!(std::process::id()));
        assert_eq!(frame.payload["nonce"], json!("1"));
        assert_eq!(
            frame.payload["args"]["activity"],
            json!({
                "details": "Midnight City",
                "state": "M83 — Hurry Up, We're Dreaming",
                "type": 0,
                "assets": {
                    "large_image": "https://cdn.example.com/art.png",
                    "large_text": "Hurry Up, We're Dreaming"
                },
                "timestamps": { "start": 1_700_000_000_000u64, "end": 1_700_000_244_000u64 },
                "buttons": [{ "label": "Open in OmniMusic", "url": "https://example.com/track/1" }]
            })
        );

        // Updating with the same state must not produce another frame.
        client.update_activity(Some(activity)).await;
        expect_no_frame(&mut stream, Duration::from_millis(150)).await;

        // Clearing sends `activity: null` and consumes the next nonce.
        client.update_activity(None).await;
        let frame = server_read(&mut stream).await;
        assert_eq!(frame.op, OP_FRAME);
        assert_eq!(frame.payload["cmd"], json!("SET_ACTIVITY"));
        assert_eq!(frame.payload["args"]["pid"], json!(std::process::id()));
        assert!(frame.payload["args"]["activity"].is_null());
        assert_eq!(frame.payload["nonce"], json!("2"));

        client.shutdown().await;
    }

    #[tokio::test]
    async fn ping_is_answered_with_pong_carrying_same_payload() {
        let mut server = FakeServer::new("ping");
        let client = test_client(&server);

        client.set_enabled(true).await;
        let mut stream = server.accept().await;
        server_handshake(&mut stream).await;
        server_send_ready(&mut stream).await;
        wait_for_ready(&client).await;

        let ping_payload = json!({ "nonce": "ping-1", "ts": 1712345678 });
        server_write(&mut stream, OP_PING, ping_payload.clone()).await;

        let pong = server_read(&mut stream).await;
        assert_eq!(pong.op, OP_PONG);
        assert_eq!(pong.payload, ping_payload);

        client.shutdown().await;
    }

    #[tokio::test]
    async fn debounces_burst_activity_updates() {
        let mut server = FakeServer::new("debounce");
        let client = test_client(&server);

        client.set_enabled(true).await;
        let mut stream = server.accept().await;
        server_handshake(&mut stream).await;
        server_send_ready(&mut stream).await;
        wait_for_ready(&client).await;

        // Burst of updates inside a single debounce window: only the last one should be sent.
        client
            .update_activity(Some(DiscordActivity::new("Track one", "Artist one")))
            .await;
        client
            .update_activity(Some(DiscordActivity::new("Track two", "Artist two")))
            .await;
        client
            .update_activity(Some(DiscordActivity::new("Final title", "Final state")))
            .await;

        let frame = server_read(&mut stream).await;
        assert_eq!(
            frame.payload["args"]["activity"]["details"],
            json!("Final title")
        );
        assert_eq!(
            frame.payload["args"]["activity"]["state"],
            json!("Final state")
        );
        assert_eq!(frame.payload["nonce"], json!("1"));

        expect_no_frame(&mut stream, Duration::from_millis(150)).await;
        client.shutdown().await;
    }

    #[tokio::test]
    async fn reconnect_after_server_closes_restores_activity() {
        let mut server = FakeServer::new("reconnect");
        let client = test_client(&server);

        client.set_enabled(true).await;
        let mut first_stream = server.accept().await;
        server_handshake(&mut first_stream).await;
        server_send_ready(&mut first_stream).await;
        wait_for_ready(&client).await;

        client.update_activity(Some(sample_activity())).await;
        let frame = server_read(&mut first_stream).await;
        assert_eq!(
            frame.payload["args"]["activity"]["details"],
            json!("Midnight City")
        );
        assert_eq!(frame.payload["nonce"], json!("1"));

        // Discord goes away: the worker must reconnect without surfacing an error to the caller.
        drop(first_stream);

        let mut second_stream = server.accept().await;
        server_handshake(&mut second_stream).await;
        server_send_ready(&mut second_stream).await;
        wait_for_ready(&client).await;

        // The retained activity is re-sent on the new connection with a fresh nonce.
        let frame = server_read(&mut second_stream).await;
        assert_eq!(frame.op, OP_FRAME);
        assert_eq!(frame.payload["cmd"], json!("SET_ACTIVITY"));
        assert_eq!(
            frame.payload["args"]["activity"]["details"],
            json!("Midnight City")
        );
        assert_eq!(frame.payload["nonce"], json!("2"));

        client.shutdown().await;
    }

    #[tokio::test]
    async fn opt_in_requires_enable_before_connecting() {
        let mut server = FakeServer::new("optin");
        let client = test_client(&server);
        let activity = DiscordActivity::new("Deferred track", "Deferred artist");

        // Updating before enabling stores the desired state without touching the endpoint.
        client.update_activity(Some(activity)).await;
        let accept = tokio::time::timeout(Duration::from_millis(150), server.accept()).await;
        assert!(
            accept.is_err(),
            "disabled client must not connect to Discord"
        );
        assert!(!client.is_ready());

        client.set_enabled(true).await;
        let mut stream = server.accept().await;
        server_handshake(&mut stream).await;
        server_send_ready(&mut stream).await;
        wait_for_ready(&client).await;

        let frame = server_read(&mut stream).await;
        assert_eq!(frame.payload["cmd"], json!("SET_ACTIVITY"));
        assert_eq!(
            frame.payload["args"]["activity"]["details"],
            json!("Deferred track")
        );
        assert_eq!(frame.payload["nonce"], json!("1"));

        client.shutdown().await;
    }

    #[tokio::test]
    async fn disable_clears_activity_and_stops_reconnecting() {
        let mut server = FakeServer::new("disable");
        let client = test_client(&server);

        client.set_enabled(true).await;
        let mut stream = server.accept().await;
        server_handshake(&mut stream).await;
        server_send_ready(&mut stream).await;
        wait_for_ready(&client).await;

        client.update_activity(Some(sample_activity())).await;
        let frame = server_read(&mut stream).await;
        assert_eq!(frame.payload["nonce"], json!("1"));

        client.set_enabled(false).await;
        let frame = server_read(&mut stream).await;
        assert_eq!(frame.payload["cmd"], json!("SET_ACTIVITY"));
        assert!(frame.payload["args"]["activity"].is_null());
        assert_eq!(frame.payload["nonce"], json!("2"));

        // Connection is closed: the fake server observes EOF.
        let eof = tokio::time::timeout(Duration::from_secs(3), read_frame(&mut stream)).await;
        assert!(
            matches!(eof, Ok(Err(RpcError::Io(_)))),
            "expected io error after client closed the connection, got {eof:?}"
        );
        assert!(!client.is_ready());

        // No reconnect attempts while disabled.
        let reconnect = tokio::time::timeout(Duration::from_millis(200), server.accept()).await;
        assert!(reconnect.is_err(), "disabled client must stay disconnected");

        client.shutdown().await;
    }

    #[tokio::test]
    async fn missing_discord_endpoint_is_retried_without_errors() {
        let unique = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|elapsed| elapsed.as_nanos())
            .unwrap_or(0);
        let path = std::env::temp_dir().join(format!(
            "omnimusic-discord-rpc-missing-{}-{unique}",
            std::process::id()
        ));
        let (min, max) = test_backoff();
        let client = DiscordRpcClient::new(TEST_CLIENT_ID)
            .with_endpoint_override(path)
            .with_backoff(min, max)
            .with_debounce(test_debounce());

        client.set_enabled(true).await;
        client
            .update_activity(Some(DiscordActivity::new(
                "Offline track",
                "Offline artist",
            )))
            .await;
        tokio::time::sleep(Duration::from_millis(150)).await;

        assert!(!client.is_ready());
        client.shutdown().await;
    }

    #[test]
    fn set_activity_frame_uses_process_pid_and_null_for_clear() {
        let frame = set_activity_frame(None, "7").expect("clear frame");
        assert_eq!(frame.op, OP_FRAME);
        assert_eq!(
            frame.payload,
            json!({
                "cmd": "SET_ACTIVITY",
                "args": { "pid": std::process::id(), "activity": null },
                "nonce": "7"
            })
        );

        let activity = DiscordActivity::new("Title", "Artist");
        let frame = set_activity_frame(Some(&activity), "8").expect("activity frame");
        assert_eq!(frame.payload["args"]["activity"]["details"], json!("Title"));
        assert_eq!(frame.payload["args"]["activity"]["state"], json!("Artist"));
        assert_eq!(frame.payload["nonce"], json!("8"));
    }
}
