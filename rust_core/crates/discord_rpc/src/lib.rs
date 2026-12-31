//! Opt-in Discord Rich Presence over the local Discord IPC endpoint.
//!
//! The crate speaks the Discord IPC wire protocol directly to a locally running Discord client:
//! op `0` handshake (`{"v":1,"client_id":"..."}`), op `1` frames (`SET_ACTIVITY` commands and
//! `DISPATCH` events such as `READY`), op `2` close, op `3` ping and op `4` pong, all framed as
//! little-endian `u32` opcode + little-endian `u32` payload length + JSON body.
//!
//! Discovery walks `\\.\pipe\discord-ipc-{0..9}` on Windows and
//! `$XDG_RUNTIME_DIR` / `$TMPDIR` / `/tmp` + `discord-ipc-{0..9}` on Unix. Nothing leaves the
//! machine: the only transport is the local IPC endpoint.
//!
//! The integration is strictly opt-in: [`DiscordRpcClient`] does not connect anywhere until
//! [`DiscordRpcClient::set_enabled`] is called with `true`.

#![forbid(unsafe_code)]

pub mod activity;
pub mod client;
pub mod protocol;
pub mod transport;

pub use activity::{
    activity_from_playback, is_https_url, truncate_chars, DiscordActivity, DiscordButton,
    ACTIVITY_TYPE_PLAYING, FALLBACK_DETAILS, MAX_ACTIVITY_TYPE, MAX_BUTTONS,
    MAX_BUTTON_LABEL_CHARS, MAX_TEXT_CHARS, MAX_URL_CHARS, MIN_TEXT_CHARS,
};
pub use client::DiscordRpcClient;
pub use protocol::{
    decode_frame, encode_frame, encode_frame_bytes, read_frame, write_frame, Frame, RpcError,
    HEADER_LEN, MAX_FRAME_LEN, OP_CLOSE, OP_FRAME, OP_HANDSHAKE, OP_PING, OP_PONG,
};
pub use transport::Transport;

use std::path::PathBuf;

/// Number of IPC endpoint candidates Discord advertises (`discord-ipc-0` .. `discord-ipc-9`).
pub const IPC_CANDIDATE_COUNT: u32 = 10;

/// Returns every Discord IPC endpoint candidate in the order Discord itself probes them.
///
/// * Windows: `\\.\pipe\discord-ipc-{0..9}`.
/// * Unix: `$XDG_RUNTIME_DIR`, then `$TMPDIR`, then `/tmp`, each with `discord-ipc-{0..9}`
///   (duplicates are removed when environment variables point at the same directory).
pub fn ipc_path_candidates() -> Vec<PathBuf> {
    #[cfg(windows)]
    {
        (0..IPC_CANDIDATE_COUNT)
            .map(|index| PathBuf::from(format!(r"\\.\pipe\discord-ipc-{index}")))
            .collect()
    }
    #[cfg(unix)]
    {
        let mut directories: Vec<PathBuf> = Vec::new();
        for variable in ["XDG_RUNTIME_DIR", "TMPDIR"] {
            if let Some(value) = std::env::var_os(variable) {
                if !value.is_empty() {
                    let directory = PathBuf::from(value);
                    if !directories.contains(&directory) {
                        directories.push(directory);
                    }
                }
            }
        }
        let default_directory = PathBuf::from("/tmp");
        if !directories.contains(&default_directory) {
            directories.push(default_directory);
        }
        let mut candidates = Vec::with_capacity(directories.len() * IPC_CANDIDATE_COUNT as usize);
        for directory in directories {
            for index in 0..IPC_CANDIDATE_COUNT {
                candidates.push(directory.join(format!("discord-ipc-{index}")));
            }
        }
        candidates
    }
    #[cfg(not(any(windows, unix)))]
    {
        Vec::new()
    }
}

/// Returns the first available Discord IPC endpoint, or `None` when Discord is not running.
pub fn find_ipc_path() -> Option<PathBuf> {
    ipc_path_candidates()
        .into_iter()
        .find(|path| endpoint_available(path))
}

/// `true` when a local Discord IPC endpoint is reachable.
pub fn probe_discord_ipc() -> bool {
    find_ipc_path().is_some()
}

#[cfg(windows)]
fn endpoint_available(path: &std::path::Path) -> bool {
    // Named pipes have no filesystem metadata, so the presence probe opens a client instance.
    std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(path)
        .is_ok()
}

#[cfg(unix)]
fn endpoint_available(path: &std::path::Path) -> bool {
    path.exists()
}

#[cfg(not(any(windows, unix)))]
fn endpoint_available(_path: &std::path::Path) -> bool {
    false
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    fn unique_suffix() -> u64 {
        static COUNTER: AtomicU64 = AtomicU64::new(0);
        let time = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|elapsed| elapsed.as_nanos() as u64)
            .unwrap_or(0);
        time ^ ((std::process::id() as u64) << 32) ^ COUNTER.fetch_add(1, Ordering::Relaxed)
    }

    #[test]
    fn ipc_candidates_follow_discord_layout() {
        let candidates = ipc_path_candidates();
        assert!(!candidates.is_empty());
        assert_eq!(candidates.len() % IPC_CANDIDATE_COUNT as usize, 0);
        for candidate in &candidates {
            let name = candidate
                .file_name()
                .and_then(|name| name.to_str())
                .unwrap_or_default();
            assert!(
                name.starts_with("discord-ipc-"),
                "unexpected candidate: {candidate:?}"
            );
        }

        #[cfg(windows)]
        {
            assert_eq!(candidates.len(), IPC_CANDIDATE_COUNT as usize);
            assert_eq!(candidates[0], PathBuf::from(r"\\.\pipe\discord-ipc-0"));
            assert_eq!(candidates[9], PathBuf::from(r"\\.\pipe\discord-ipc-9"));
        }
        #[cfg(unix)]
        {
            assert!(candidates.contains(&PathBuf::from("/tmp/discord-ipc-0")));
            assert!(candidates.contains(&PathBuf::from("/tmp/discord-ipc-9")));
        }
    }

    #[cfg(unix)]
    #[test]
    fn endpoint_available_detects_unix_socket() {
        let directory = std::env::temp_dir().join(format!(
            "omnimusic-discord-probe-{}-{}",
            std::process::id(),
            unique_suffix()
        ));
        std::fs::create_dir_all(&directory).expect("create probe directory");
        let socket_path = directory.join("discord-ipc-0");
        let missing_path = directory.join("discord-ipc-1");
        {
            let _listener =
                std::os::unix::net::UnixListener::bind(&socket_path).expect("bind socket");
            assert!(endpoint_available(&socket_path));
            assert!(!endpoint_available(&missing_path));
        }
        let _ = std::fs::remove_file(&socket_path);
        let _ = std::fs::remove_dir(&directory);
        assert!(!endpoint_available(&socket_path));
    }

    #[cfg(windows)]
    #[tokio::test]
    async fn endpoint_available_detects_named_pipe() {
        let name = format!(
            r"\\.\pipe\omnimusic-discord-probe-test-{}-{}",
            std::process::id(),
            unique_suffix()
        );
        let listener = tokio::net::windows::named_pipe::ServerOptions::new()
            .first_pipe_instance(true)
            .create(&name)
            .expect("create probe pipe");
        let present = PathBuf::from(&name);
        let missing = PathBuf::from(format!("{name}-missing"));
        assert!(endpoint_available(&present));
        drop(listener);
        assert!(!endpoint_available(&missing));
        // After the probe consumed the single pipe instance (and the listener was dropped) the
        // endpoint no longer exists.
        assert!(!endpoint_available(&present));
    }
}
