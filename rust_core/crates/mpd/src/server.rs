//! TCP MPD protocol server.

use std::collections::VecDeque;
use std::fmt::Write as _;
use std::net::SocketAddr;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::Duration;

use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::tcp::{OwnedReadHalf, OwnedWriteHalf};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{broadcast, watch};
use tokio::task::JoinSet;

use crate::backend::MpdBackend;
use crate::error::{MpdError, MpdResult};
use crate::model::{MpdState, MpdTrack};
use crate::protocol::{parse_command, IdleSubsystem, MpdCommand};

/// Protocol version advertised in the greeting.
pub const MPD_PROTOCOL_VERSION: &str = "0.23.5";
/// Greeting sent to every client immediately after connect.
pub const MPD_GREETING: &str = "OK MPD 0.23.5\n";

const OK_RESPONSE: &str = "OK\n";
const EVENT_CAPACITY: usize = 256;
const SHUTDOWN_GRACE: Duration = Duration::from_secs(5);

/// Commands advertised by `commands` (authoritative supported set).
pub const SUPPORTED_COMMANDS: &[&str] = &[
    "add",
    "clear",
    "close",
    "commands",
    "consume",
    "currentsong",
    "delete",
    "deleteid",
    "idle",
    "move",
    "next",
    "noidle",
    "notcommands",
    "password",
    "pause",
    "ping",
    "play",
    "playid",
    "playlistinfo",
    "previous",
    "random",
    "repeat",
    "seek",
    "seekid",
    "setvol",
    "shuffle",
    "single",
    "status",
    "stop",
    "swap",
    "update",
    "volume",
];

/// Server limits and timeouts.
#[derive(Debug, Clone)]
pub struct MpdServerConfig {
    /// Maximum accepted command line length in bytes (excluding the newline).
    pub max_line_bytes: usize,
    /// Maximum time a connection may stay idle (waiting for input or inside `idle`).
    pub idle_timeout: Duration,
    /// Maximum time a single response write may block.
    pub write_timeout: Duration,
}

impl Default for MpdServerConfig {
    fn default() -> Self {
        Self {
            max_line_bytes: 1024,
            idle_timeout: Duration::from_secs(300),
            write_timeout: Duration::from_secs(10),
        }
    }
}

/// Cloneable handle used by the host backend to wake `idle` clients.
#[derive(Clone)]
pub struct MpdNotifier {
    events: EventBus,
}

impl MpdNotifier {
    /// Emits a `changed: <subsystem>` event to every idle client subscribed to it.
    pub fn notify(&self, subsystem: IdleSubsystem) {
        self.events.emit(subsystem);
    }

    /// Current playlist version (incremented on every playlist event).
    pub fn playlist_version(&self) -> u64 {
        self.events.playlist_version()
    }
}

impl std::fmt::Debug for MpdNotifier {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("MpdNotifier")
            .field("playlist_version", &self.events.playlist_version())
            .finish()
    }
}

#[derive(Clone)]
struct EventBus {
    tx: broadcast::Sender<IdleSubsystem>,
    playlist_version: Arc<AtomicU64>,
}

impl EventBus {
    fn new() -> Self {
        let (tx, _) = broadcast::channel(EVENT_CAPACITY);
        Self {
            tx,
            playlist_version: Arc::new(AtomicU64::new(1)),
        }
    }

    fn emit(&self, subsystem: IdleSubsystem) {
        if subsystem == IdleSubsystem::Playlist {
            self.playlist_version.fetch_add(1, Ordering::SeqCst);
        }
        let _ = self.tx.send(subsystem);
    }

    fn subscribe(&self) -> broadcast::Receiver<IdleSubsystem> {
        self.tx.subscribe()
    }

    fn playlist_version(&self) -> u64 {
        self.playlist_version.load(Ordering::SeqCst)
    }
}

struct Shared {
    backend: Arc<dyn MpdBackend>,
    events: EventBus,
    config: MpdServerConfig,
    shutdown_tx: watch::Sender<bool>,
    idle_clients: Arc<AtomicUsize>,
}

/// MPD protocol server bound to a TCP listener.
pub struct MpdServer {
    listener: TcpListener,
    local_addr: SocketAddr,
    shared: Arc<Shared>,
}

impl MpdServer {
    /// Binds an MPD server with default limits (`port` 0 picks a free port).
    pub async fn bind(addr: &str, port: u16, backend: Arc<dyn MpdBackend>) -> MpdResult<Self> {
        Self::bind_with_config(addr, port, backend, MpdServerConfig::default()).await
    }

    /// Binds an MPD server with explicit limits and timeouts.
    pub async fn bind_with_config(
        addr: &str,
        port: u16,
        backend: Arc<dyn MpdBackend>,
        config: MpdServerConfig,
    ) -> MpdResult<Self> {
        let listener = TcpListener::bind((addr, port)).await?;
        let local_addr = listener.local_addr()?;
        let (shutdown_tx, _) = watch::channel(false);
        Ok(Self {
            listener,
            local_addr,
            shared: Arc::new(Shared {
                backend,
                events: EventBus::new(),
                config,
                shutdown_tx,
                idle_clients: Arc::new(AtomicUsize::new(0)),
            }),
        })
    }

    /// The actual bound address (useful with `port` 0).
    pub fn local_addr(&self) -> SocketAddr {
        self.local_addr
    }

    /// Returns a notifier handle that wakes `idle` clients when the host changes state.
    pub fn notifier(&self) -> MpdNotifier {
        MpdNotifier {
            events: self.shared.events.clone(),
        }
    }

    /// Convenience wrapper around [`MpdServer::notifier`] + [`MpdNotifier::notify`].
    pub fn notify(&self, subsystem: IdleSubsystem) {
        self.shared.events.emit(subsystem);
    }

    /// Number of clients currently blocked in `idle`.
    pub fn idle_client_count(&self) -> usize {
        self.shared.idle_clients.load(Ordering::SeqCst)
    }

    /// Requests a graceful shutdown; [`MpdServer::run`] finishes once clients are drained.
    pub fn stop(&self) {
        self.shared.shutdown_tx.send_replace(true);
    }

    /// Serves clients until [`MpdServer::stop`] is called.
    pub async fn run(&self) -> MpdResult<()> {
        let mut accept_shutdown = self.shared.shutdown_tx.subscribe();
        if shutdown_requested(&accept_shutdown) {
            return Ok(());
        }
        let mut clients: JoinSet<()> = JoinSet::new();
        loop {
            tokio::select! {
                biased;
                _ = wait_for_shutdown(&mut accept_shutdown) => break,
                accepted = self.listener.accept() => {
                    while clients.try_join_next().is_some() {}
                    match accepted {
                        Ok((stream, _peer)) => {
                            let shared = Arc::clone(&self.shared);
                            let shutdown_rx = self.shared.shutdown_tx.subscribe();
                            clients.spawn(async move {
                                handle_client(stream, shared, shutdown_rx).await;
                            });
                        }
                        Err(_) => {
                            tokio::task::yield_now().await;
                        }
                    }
                }
            }
        }
        let drain = async { while clients.join_next().await.is_some() {} };
        let _ = tokio::time::timeout(SHUTDOWN_GRACE, drain).await;
        clients.abort_all();
        while clients.join_next().await.is_some() {}
        Ok(())
    }
}

fn shutdown_requested(rx: &watch::Receiver<bool>) -> bool {
    let guard = rx.borrow();
    *guard
}

async fn wait_for_shutdown(rx: &mut watch::Receiver<bool>) {
    loop {
        if shutdown_requested(rx) {
            return;
        }
        if rx.changed().await.is_err() {
            return;
        }
    }
}

enum ReadLine {
    Line(Vec<u8>),
    Eof,
    TooLong,
}

/// Persistent line reader: bounded by `max_line_bytes` and cancel-safe (partial bytes live
/// in `buffer`, so dropping a pending `read_line` future never loses data).
struct LineReader {
    reader: BufReader<OwnedReadHalf>,
    buffer: Vec<u8>,
}

impl LineReader {
    fn new(stream: OwnedReadHalf) -> Self {
        Self {
            reader: BufReader::new(stream),
            buffer: Vec::new(),
        }
    }

    async fn read_line(&mut self, max_line_bytes: usize) -> std::io::Result<ReadLine> {
        loop {
            let (take, found_newline, too_long) = {
                let available = self.reader.fill_buf().await?;
                if available.is_empty() {
                    self.buffer.clear();
                    return Ok(ReadLine::Eof);
                }
                match available.iter().position(|byte| *byte == b'\n') {
                    Some(position) => {
                        let take = position + 1;
                        if self.buffer.len() + position > max_line_bytes {
                            (take, false, true)
                        } else {
                            self.buffer.extend_from_slice(&available[..take]);
                            (take, true, false)
                        }
                    }
                    None => {
                        let take = available.len();
                        if self.buffer.len() + take > max_line_bytes {
                            (take, false, true)
                        } else {
                            self.buffer.extend_from_slice(available);
                            (take, false, false)
                        }
                    }
                }
            };
            self.reader.consume(take);
            if too_long {
                self.buffer.clear();
                return Ok(ReadLine::TooLong);
            }
            if found_newline {
                let mut line = std::mem::take(&mut self.buffer);
                line.pop();
                if line.last() == Some(&b'\r') {
                    line.pop();
                }
                return Ok(ReadLine::Line(line));
            }
        }
    }
}

enum InputOutcome {
    Line(Vec<u8>),
    Eof,
    TooLong,
    Timeout,
    Shutdown,
    Io,
}

async fn next_input(
    line_reader: &mut LineReader,
    max_line_bytes: usize,
    timeout: Duration,
    shutdown_rx: &mut watch::Receiver<bool>,
) -> InputOutcome {
    tokio::select! {
        biased;
        _ = wait_for_shutdown(shutdown_rx) => InputOutcome::Shutdown,
        outcome = tokio::time::timeout(timeout, line_reader.read_line(max_line_bytes)) => {
            match outcome {
                Err(_elapsed) => InputOutcome::Timeout,
                Ok(Ok(ReadLine::Line(bytes))) => InputOutcome::Line(bytes),
                Ok(Ok(ReadLine::Eof)) => InputOutcome::Eof,
                Ok(Ok(ReadLine::TooLong)) => InputOutcome::TooLong,
                Ok(Err(_)) => InputOutcome::Io,
            }
        }
    }
}

async fn write_response(writer: &mut OwnedWriteHalf, text: &str, timeout: Duration) -> bool {
    let write = async {
        writer.write_all(text.as_bytes()).await?;
        writer.flush().await
    };
    matches!(tokio::time::timeout(timeout, write).await, Ok(Ok(())))
}

struct IdleGuard {
    counter: Arc<AtomicUsize>,
}

impl IdleGuard {
    fn enter(counter: Arc<AtomicUsize>) -> Self {
        counter.fetch_add(1, Ordering::SeqCst);
        Self { counter }
    }
}

impl Drop for IdleGuard {
    fn drop(&mut self) {
        self.counter.fetch_sub(1, Ordering::SeqCst);
    }
}

enum IdleOutcome {
    Done,
    Close,
}

async fn handle_client(
    stream: TcpStream,
    shared: Arc<Shared>,
    mut shutdown_rx: watch::Receiver<bool>,
) {
    let (read_half, mut writer) = stream.into_split();
    let mut line_reader = LineReader::new(read_half);
    let write_timeout = shared.config.write_timeout;

    if !write_response(&mut writer, MPD_GREETING, write_timeout).await {
        return;
    }

    let mut pending: VecDeque<String> = VecDeque::new();
    loop {
        let raw_line = if let Some(line) = pending.pop_front() {
            line
        } else {
            match next_input(
                &mut line_reader,
                shared.config.max_line_bytes,
                shared.config.idle_timeout,
                &mut shutdown_rx,
            )
            .await
            {
                InputOutcome::Line(bytes) => match String::from_utf8(bytes) {
                    Ok(line) => line,
                    Err(_) => {
                        let ack =
                            MpdError::Argument("invalid UTF-8 in command".to_string()).ack("", 0);
                        if !write_response(&mut writer, &ack, write_timeout).await {
                            break;
                        }
                        continue;
                    }
                },
                InputOutcome::Eof
                | InputOutcome::Timeout
                | InputOutcome::Shutdown
                | InputOutcome::Io => break,
                InputOutcome::TooLong => {
                    let ack = MpdError::Argument("line too long".to_string()).ack("", 0);
                    let _ = write_response(&mut writer, &ack, write_timeout).await;
                    break;
                }
            }
        };

        let command = match parse_command(&raw_line) {
            Ok(command) => command,
            Err(error) => {
                let hint = command_hint(&raw_line);
                let ack = error.ack(&hint, 0);
                if !write_response(&mut writer, &ack, write_timeout).await {
                    break;
                }
                continue;
            }
        };

        match command {
            MpdCommand::Idle(subsystems) => {
                let outcome = run_idle(
                    &mut line_reader,
                    &mut writer,
                    &shared,
                    &mut pending,
                    subsystems,
                    &mut shutdown_rx,
                )
                .await;
                if matches!(outcome, IdleOutcome::Close) {
                    let _ = writer.shutdown().await;
                    break;
                }
            }
            MpdCommand::Close => {
                let _ = writer.shutdown().await;
                break;
            }
            other => {
                let command_name = other.name();
                match execute(&shared, other).await {
                    Ok(response) => {
                        if !write_response(&mut writer, &response, write_timeout).await {
                            break;
                        }
                    }
                    Err(error) => {
                        let ack = error.ack(command_name, 0);
                        if !write_response(&mut writer, &ack, write_timeout).await {
                            break;
                        }
                    }
                }
            }
        }
    }
}

async fn run_idle(
    line_reader: &mut LineReader,
    writer: &mut OwnedWriteHalf,
    shared: &Arc<Shared>,
    pending: &mut VecDeque<String>,
    subsystems: Vec<IdleSubsystem>,
    shutdown_rx: &mut watch::Receiver<bool>,
) -> IdleOutcome {
    let _guard = IdleGuard::enter(Arc::clone(&shared.idle_clients));
    let mut events = shared.events.subscribe();
    let deadline = tokio::time::Instant::now() + shared.config.idle_timeout;
    let write_timeout = shared.config.write_timeout;
    loop {
        tokio::select! {
            biased;
            _ = wait_for_shutdown(shutdown_rx) => return IdleOutcome::Close,
            _ = tokio::time::sleep_until(deadline) => return IdleOutcome::Close,
            event = events.recv() => {
                match event {
                    Ok(subsystem) => {
                        if subsystems.is_empty() || subsystems.contains(&subsystem) {
                            let response = changed_response(subsystem);
                            return if write_response(writer, &response, write_timeout).await {
                                IdleOutcome::Done
                            } else {
                                IdleOutcome::Close
                            };
                        }
                    }
                    Err(broadcast::error::RecvError::Lagged(_)) => {
                        let subsystem = subsystems
                            .first()
                            .copied()
                            .unwrap_or(IdleSubsystem::Player);
                        let response = changed_response(subsystem);
                        return if write_response(writer, &response, write_timeout).await {
                            IdleOutcome::Done
                        } else {
                            IdleOutcome::Close
                        };
                    }
                    Err(broadcast::error::RecvError::Closed) => return IdleOutcome::Close,
                }
            }
            line = line_reader.read_line(shared.config.max_line_bytes) => {
                match line {
                    Ok(ReadLine::Line(bytes)) => match String::from_utf8(bytes) {
                        Ok(raw) => match parse_command(&raw) {
                            Ok(MpdCommand::NoIdle) => {
                                return if write_response(writer, OK_RESPONSE, write_timeout).await {
                                    IdleOutcome::Done
                                } else {
                                    IdleOutcome::Close
                                };
                            }
                            _ => {
                                pending.push_back(raw);
                                return IdleOutcome::Done;
                            }
                        },
                        Err(_) => {
                            let ack = MpdError::Argument("invalid UTF-8 in command".to_string())
                                .ack("", 0);
                            let _ = write_response(writer, &ack, write_timeout).await;
                            return IdleOutcome::Close;
                        }
                    },
                    Ok(ReadLine::Eof) | Err(_) => return IdleOutcome::Close,
                    Ok(ReadLine::TooLong) => {
                        let ack =
                            MpdError::Argument("line too long".to_string()).ack("", 0);
                        let _ = write_response(writer, &ack, write_timeout).await;
                        return IdleOutcome::Close;
                    }
                }
            }
        }
    }
}

fn changed_response(subsystem: IdleSubsystem) -> String {
    format!("changed: {}\n{}", subsystem.as_str(), OK_RESPONSE)
}

fn command_hint(line: &str) -> String {
    line.split_whitespace()
        .next()
        .unwrap_or("")
        .trim_matches('"')
        .to_string()
}

struct PlaybackFlags {
    repeat: bool,
    random: bool,
    single: bool,
    consume: bool,
}

async fn apply_flags(
    shared: &Shared,
    mutate: impl FnOnce(&mut PlaybackFlags),
) -> MpdResult<String> {
    let state = shared.backend.state().await;
    let mut flags = PlaybackFlags {
        repeat: state.repeat,
        random: state.random,
        single: state.single,
        consume: state.consume,
    };
    mutate(&mut flags);
    shared
        .backend
        .set_flags(flags.repeat, flags.random, flags.single, flags.consume)
        .await?;
    shared.events.emit(IdleSubsystem::Options);
    Ok(OK_RESPONSE.to_string())
}

fn ok_response() -> String {
    OK_RESPONSE.to_string()
}

async fn execute(shared: &Shared, command: MpdCommand) -> MpdResult<String> {
    let backend = &shared.backend;
    let events = &shared.events;
    match command {
        MpdCommand::Status => {
            let state = backend.state().await;
            Ok(format_status(
                &state,
                events.playlist_version(),
                backend.bitrate_kbps(),
            ))
        }
        MpdCommand::CurrentSong => {
            let state = backend.state().await;
            Ok(format_currentsong(&state))
        }
        MpdCommand::PlaylistInfo { start, end } => {
            let state = backend.state().await;
            Ok(format_playlistinfo(&state, start, end))
        }
        MpdCommand::Play(pos) => {
            backend.play_index(pos).await?;
            events.emit(IdleSubsystem::Player);
            Ok(ok_response())
        }
        MpdCommand::PlayId(id) => {
            backend.play_id(id).await?;
            events.emit(IdleSubsystem::Player);
            Ok(ok_response())
        }
        MpdCommand::Pause(flag) => {
            backend.pause(flag).await?;
            events.emit(IdleSubsystem::Player);
            Ok(ok_response())
        }
        MpdCommand::Stop => {
            backend.stop().await?;
            events.emit(IdleSubsystem::Player);
            Ok(ok_response())
        }
        MpdCommand::Next => {
            backend.next().await?;
            events.emit(IdleSubsystem::Player);
            Ok(ok_response())
        }
        MpdCommand::Previous => {
            backend.previous().await?;
            events.emit(IdleSubsystem::Player);
            Ok(ok_response())
        }
        MpdCommand::Seek { pos, target } => {
            let state = backend.state().await;
            backend.seek(pos, target.resolve(state.elapsed_s)).await?;
            events.emit(IdleSubsystem::Player);
            Ok(ok_response())
        }
        MpdCommand::SeekId { id, target } => {
            let state = backend.state().await;
            backend.seek_id(id, target.resolve(state.elapsed_s)).await?;
            events.emit(IdleSubsystem::Player);
            Ok(ok_response())
        }
        MpdCommand::Clear => {
            backend.clear().await?;
            events.emit(IdleSubsystem::Playlist);
            Ok(ok_response())
        }
        MpdCommand::SetVol(volume) => {
            backend.set_volume(volume).await?;
            events.emit(IdleSubsystem::Mixer);
            Ok(ok_response())
        }
        MpdCommand::Volume { delta, relative } => {
            let state = backend.state().await;
            let target = if relative {
                i32::from(state.volume).saturating_add(delta)
            } else {
                delta
            };
            let volume = target.clamp(0, 100) as u8;
            backend.set_volume(volume).await?;
            events.emit(IdleSubsystem::Mixer);
            Ok(ok_response())
        }
        MpdCommand::Repeat(flag) => apply_flags(shared, |flags| flags.repeat = flag).await,
        MpdCommand::Random(flag) => apply_flags(shared, |flags| flags.random = flag).await,
        MpdCommand::Single(flag) => apply_flags(shared, |flags| flags.single = flag).await,
        MpdCommand::Consume(flag) => apply_flags(shared, |flags| flags.consume = flag).await,
        MpdCommand::Shuffle => {
            backend.shuffle().await?;
            events.emit(IdleSubsystem::Playlist);
            Ok(ok_response())
        }
        MpdCommand::Delete(pos) => {
            backend.remove(pos).await?;
            events.emit(IdleSubsystem::Playlist);
            Ok(ok_response())
        }
        MpdCommand::DeleteId(id) => {
            backend.remove_id(id).await?;
            events.emit(IdleSubsystem::Playlist);
            Ok(ok_response())
        }
        MpdCommand::Move { from, to } => {
            backend.move_pos(from, to).await?;
            events.emit(IdleSubsystem::Playlist);
            Ok(ok_response())
        }
        MpdCommand::Swap { a, b } => {
            backend.swap(a, b).await?;
            events.emit(IdleSubsystem::Playlist);
            Ok(ok_response())
        }
        MpdCommand::Add(uri) => {
            let _ = backend.add(&uri).await?;
            events.emit(IdleSubsystem::Playlist);
            Ok(ok_response())
        }
        MpdCommand::Idle(_) | MpdCommand::NoIdle => Ok(ok_response()),
        MpdCommand::Close => Ok(ok_response()),
        MpdCommand::Commands => Ok(format_commands()),
        MpdCommand::NotCommands | MpdCommand::Ping | MpdCommand::Password(_) => Ok(ok_response()),
        MpdCommand::Update(_) => {
            backend.scan().await?;
            events.emit(IdleSubsystem::Update);
            events.emit(IdleSubsystem::Database);
            Ok(ok_response())
        }
    }
}

fn push_tag(out: &mut String, key: &str, value: &str) {
    let sanitized = value.replace(['\r', '\n'], " ");
    let _ = writeln!(out, "{key}: {sanitized}");
}

fn push_song(out: &mut String, track: &MpdTrack, pos: usize) {
    push_tag(out, "file", &track.file);
    let duration = track.duration_s.unwrap_or(0);
    push_tag(out, "Time", &duration.to_string());
    push_tag(out, "duration", &format!("{:.3}", duration as f64));
    if let Some(artist) = &track.artist {
        push_tag(out, "Artist", artist);
    }
    if let Some(album) = &track.album {
        push_tag(out, "Album", album);
    }
    if let Some(title) = &track.title {
        push_tag(out, "Title", title);
    }
    if let Some(number) = track.track {
        push_tag(out, "Track", &number.to_string());
    }
    push_tag(out, "Pos", &pos.to_string());
    push_tag(out, "Id", &track.id.to_string());
}

fn bool_flag(value: bool) -> &'static str {
    if value {
        "1"
    } else {
        "0"
    }
}

fn format_status(state: &MpdState, playlist_version: u64, bitrate: Option<u32>) -> String {
    let mut out = String::new();
    push_tag(&mut out, "state", state.state.as_str());
    push_tag(&mut out, "volume", &state.volume.to_string());
    push_tag(&mut out, "repeat", bool_flag(state.repeat));
    push_tag(&mut out, "random", bool_flag(state.random));
    push_tag(&mut out, "single", bool_flag(state.single));
    push_tag(&mut out, "consume", bool_flag(state.consume));
    push_tag(&mut out, "playlist", &playlist_version.to_string());
    push_tag(&mut out, "playlistlength", &state.queue.len().to_string());

    let elapsed = if state.elapsed_s.is_finite() {
        state.elapsed_s.max(0.0)
    } else {
        0.0
    };
    let current = state.current_track();
    let duration_s = current.and_then(|(_, track)| track.duration_s).unwrap_or(0);
    if let Some((index, track)) = current {
        push_tag(&mut out, "song", &index.to_string());
        push_tag(&mut out, "songid", &track.id.to_string());
    }
    push_tag(&mut out, "elapsed", &format!("{elapsed:.3}"));
    push_tag(
        &mut out,
        "time",
        &format!("{}:{duration_s}", elapsed.floor() as u64),
    );
    if let Some((_, track)) = current {
        if let Some(duration) = track.duration_s {
            push_tag(&mut out, "duration", &format!("{:.3}", duration as f64));
        }
    }
    push_tag(&mut out, "audio", "44100:16:2");
    if let Some(kbps) = bitrate {
        push_tag(&mut out, "bitrate", &kbps.to_string());
    }
    out.push_str(OK_RESPONSE);
    out
}

fn format_currentsong(state: &MpdState) -> String {
    let mut out = String::new();
    if let Some((index, track)) = state.current_track() {
        push_song(&mut out, track, index);
    }
    out.push_str(OK_RESPONSE);
    out
}

fn format_playlistinfo(state: &MpdState, start: Option<usize>, end: Option<usize>) -> String {
    let mut out = String::new();
    let total = state.queue.len();
    let start = start.unwrap_or(0).min(total);
    let end = end.unwrap_or(total).min(total);
    if start <= end {
        if let Some(slice) = state.queue.get(start..end) {
            for (offset, track) in slice.iter().enumerate() {
                push_song(&mut out, track, start + offset);
            }
        }
    }
    out.push_str(OK_RESPONSE);
    out
}

fn format_commands() -> String {
    let mut out = String::new();
    for command in SUPPORTED_COMMANDS {
        push_tag(&mut out, "command", command);
    }
    out.push_str(OK_RESPONSE);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::PlaybackState;

    fn sample_state() -> MpdState {
        MpdState {
            state: PlaybackState::Play,
            volume: 60,
            repeat: true,
            random: false,
            single: true,
            consume: false,
            current_index: Some(0),
            elapsed_s: 12.5,
            queue: vec![
                MpdTrack {
                    id: 101,
                    file: "local://one.flac".to_string(),
                    title: Some("One".to_string()),
                    artist: Some("Artist A".to_string()),
                    album: Some("Album A".to_string()),
                    duration_s: Some(180),
                    track: Some(1),
                },
                MpdTrack {
                    id: 202,
                    file: "local://two.mp3".to_string(),
                    title: Some("Two".to_string()),
                    artist: None,
                    album: None,
                    duration_s: Some(200),
                    track: None,
                },
            ],
        }
    }

    #[test]
    fn status_reports_all_fields() {
        let text = format_status(&sample_state(), 4, Some(320));
        for expected in [
            "state: play\n",
            "volume: 60\n",
            "repeat: 1\n",
            "random: 0\n",
            "single: 1\n",
            "consume: 0\n",
            "playlist: 4\n",
            "playlistlength: 2\n",
            "song: 0\n",
            "songid: 101\n",
            "elapsed: 12.500\n",
            "time: 12:180\n",
            "duration: 180.000\n",
            "audio: 44100:16:2\n",
            "bitrate: 320\n",
        ] {
            assert!(text.contains(expected), "missing {expected:?} in {text:?}");
        }
        assert!(text.ends_with("OK\n"));
    }

    #[test]
    fn status_omits_unknown_song_and_bitrate() {
        let mut state = sample_state();
        state.state = PlaybackState::Stop;
        state.current_index = None;
        let text = format_status(&state, 1, None);
        assert!(text.contains("state: stop\n"));
        assert!(!text.contains("song:"));
        assert!(!text.contains("songid:"));
        assert!(!text.contains("bitrate:"));
        assert!(text.contains("playlistlength: 2\n"));
        assert!(text.ends_with("OK\n"));
    }

    #[test]
    fn currentsong_prints_metadata_and_pos() {
        let text = format_currentsong(&sample_state());
        for expected in [
            "file: local://one.flac\n",
            "Time: 180\n",
            "duration: 180.000\n",
            "Artist: Artist A\n",
            "Album: Album A\n",
            "Title: One\n",
            "Pos: 0\n",
            "Id: 101\n",
        ] {
            assert!(text.contains(expected), "missing {expected:?} in {text:?}");
        }
        assert!(!text.contains("Last-Modified"));
        assert!(text.ends_with("OK\n"));

        let mut stopped = sample_state();
        stopped.current_index = None;
        assert_eq!(format_currentsong(&stopped), "OK\n");
    }

    #[test]
    fn playlistinfo_applies_ranges() {
        let state = sample_state();
        let all = format_playlistinfo(&state, None, None);
        assert!(all.contains("Id: 101\n"));
        assert!(all.contains("Id: 202\n"));
        assert!(all.contains("Pos: 1\n"));

        let only_second = format_playlistinfo(&state, Some(1), Some(2));
        assert!(!only_second.contains("Id: 101\n"));
        assert!(only_second.contains("Id: 202\n"));
        assert!(only_second.contains("Pos: 1\n"));

        assert_eq!(format_playlistinfo(&state, Some(5), Some(1)), "OK\n");
        assert_eq!(format_playlistinfo(&state, Some(10), None), "OK\n");
    }

    #[test]
    fn metadata_newlines_are_sanitized() {
        let state = MpdState {
            state: PlaybackState::Stop,
            volume: 0,
            repeat: false,
            random: false,
            single: false,
            consume: false,
            current_index: Some(0),
            elapsed_s: 0.0,
            queue: vec![MpdTrack {
                id: 1,
                file: "evil\nTitle: injected".to_string(),
                title: Some("bad\r\ntitle".to_string()),
                artist: None,
                album: None,
                duration_s: None,
                track: None,
            }],
        };
        let text = format_currentsong(&state);
        assert!(!text.lines().any(|line| line == "Title: injected"));
        assert!(text.contains("file: evil Title: injected\n"));
        assert!(text.contains("Title: bad  title\n"));
    }

    #[test]
    fn commands_lists_supported_set() {
        let text = format_commands();
        for command in [
            "status",
            "currentsong",
            "playlistinfo",
            "play",
            "idle",
            "noidle",
            "update",
            "seekid",
            "commands",
        ] {
            assert!(text.contains(&format!("command: {command}\n")));
        }
        for unsupported in ["listallinfo", "lsinfo", "list", "find", "search"] {
            assert!(!text.contains(&format!("command: {unsupported}\n")));
        }
        let mut sorted = SUPPORTED_COMMANDS.to_vec();
        sorted.sort_unstable();
        assert_eq!(sorted, SUPPORTED_COMMANDS);
        assert!(text.ends_with("OK\n"));
    }

    #[test]
    fn command_hint_extracts_first_token() {
        assert_eq!(command_hint("setvol abc"), "setvol");
        assert_eq!(command_hint("  status"), "status");
        assert_eq!(command_hint("\"quoted\" x"), "quoted");
        assert_eq!(command_hint("   "), "");
    }
}
