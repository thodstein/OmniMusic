//! MPD (Music Player Daemon) protocol output server for OmniMusic.
//!
//! The crate implements the MPD TCP line protocol (`OK MPD 0.23.5` greeting, `key: value`
//! responses terminated by `OK`, errors as `ACK [code@list] {command} message`) on top of
//! a host backend ([`MpdBackend`]). An [`InMemoryBackend`] reference implementation keeps
//! the queue and player state in memory and mutates it for every command.
//!
//! Supported commands (`commands`): `add`, `clear`, `close`, `commands`, `consume`,
//! `currentsong`, `delete`, `deleteid`, `idle`, `move`, `next`, `noidle`, `notcommands`,
//! `password`, `pause`, `ping`, `play`, `playid`, `playlistinfo`, `previous`, `random`,
//! `repeat`, `seek`, `seekid`, `setvol`, `shuffle`, `single`, `status`, `stop`, `swap`,
//! `update`, `volume`.
//!
//! Deliberately unsupported (answered with `ACK [5@0] {} unknown command "..."`):
//! `listallinfo`, `lsinfo`, `list`, `find`, `search`, stored playlist commands, audio
//! output / decoder introspection and command lists (`command_list_begin`).
//!
//! Example:
//!
//! ```no_run
//! use std::sync::Arc;
//! use mpd::{InMemoryBackend, MpdServer};
//!
//! # async fn example() -> Result<(), mpd::MpdError> {
//! let backend = Arc::new(InMemoryBackend::empty());
//! let server = Arc::new(MpdServer::bind("127.0.0.1", 6600, backend).await?);
//! let addr = server.local_addr();
//! let run = Arc::clone(&server);
//! let task = tokio::spawn(async move { run.run().await });
//! // ... host updates playback state and calls server.notifier().notify(...) ...
//! server.stop();
//! let _ = task.await;
//! # Ok(())
//! # }
//! ```

mod backend;
mod error;
mod model;
mod protocol;
mod server;

pub use backend::{InMemoryBackend, MpdBackend};
pub use error::{MpdError, MpdResult};
pub use model::{MpdState, MpdTrack, PlaybackState};
pub use protocol::{parse_command, IdleSubsystem, MpdCommand, SeekTarget};
pub use server::{
    MpdNotifier, MpdServer, MpdServerConfig, MPD_GREETING, MPD_PROTOCOL_VERSION, SUPPORTED_COMMANDS,
};
