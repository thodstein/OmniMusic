//! Error types and MPD `ACK` line formatting.

/// Result alias used across the crate.
pub type MpdResult<T> = std::result::Result<T, MpdError>;

/// Errors produced while parsing MPD commands, executing backend operations or serving clients.
#[derive(Debug, thiserror::Error)]
pub enum MpdError {
    /// The command name is not supported by this server.
    #[error("unknown command \"{0}\"")]
    UnknownCommand(String),
    /// The command was recognised, but its arguments are invalid or out of range.
    #[error("{0}")]
    Argument(String),
    /// The client is not permitted to run the command / subsystem.
    #[error("{0}")]
    Permission(String),
    /// The requested song id or position does not exist.
    #[error("{0}")]
    NoSuchSong(String),
    /// Internal server failure.
    #[error("{0}")]
    System(String),
    /// The host backend failed to execute the operation.
    #[error("{0}")]
    Backend(String),
    /// Socket or listener I/O failure.
    #[error("io error: {0}")]
    Io(#[from] std::io::Error),
}

impl MpdError {
    /// Numeric MPD `ACK` error code (`ACK_ERROR_*`).
    pub fn code(&self) -> u32 {
        match self {
            MpdError::UnknownCommand(_) => 5,
            MpdError::Argument(_) => 2,
            MpdError::Permission(_) => 3,
            MpdError::NoSuchSong(_) => 50,
            MpdError::System(_) | MpdError::Backend(_) | MpdError::Io(_) => 52,
        }
    }

    /// Renders the protocol error line `ACK [code@command_listNum] {command} message\n`.
    ///
    /// `command` is the command name that triggered the error; it is ignored for
    /// [`MpdError::UnknownCommand`], whose `ACK` carries empty braces as MPD requires.
    pub fn ack(&self, command: &str, list_num: u32) -> String {
        let (cmd, message) = match self {
            MpdError::UnknownCommand(name) => ("", format!("unknown command \"{name}\"")),
            MpdError::Argument(message) => (command, message.clone()),
            MpdError::Permission(message) => (command, message.clone()),
            MpdError::NoSuchSong(message) => (command, message.clone()),
            MpdError::System(message) => (command, message.clone()),
            MpdError::Backend(message) => (command, message.clone()),
            MpdError::Io(error) => (command, error.to_string()),
        };
        format!(
            "ACK [{}@{}] {{{}}} {}\n",
            self.code(),
            list_num,
            cmd,
            message
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unknown_command_ack_has_empty_braces() {
        let err = MpdError::UnknownCommand("bogus".to_string());
        assert_eq!(err.code(), 5);
        assert_eq!(
            err.ack("bogus", 0),
            "ACK [5@0] {} unknown command \"bogus\"\n"
        );
    }

    #[test]
    fn argument_ack_names_command() {
        let err = MpdError::Argument("volume must be between 0 and 100".to_string());
        assert_eq!(err.code(), 2);
        assert_eq!(
            err.ack("setvol", 0),
            "ACK [2@0] {setvol} volume must be between 0 and 100\n"
        );
    }

    #[test]
    fn no_such_song_uses_code_50() {
        let err = MpdError::NoSuchSong("No such song".to_string());
        assert_eq!(err.code(), 50);
        assert_eq!(err.ack("playid", 0), "ACK [50@0] {playid} No such song\n");
    }

    #[test]
    fn permission_and_backend_codes() {
        assert_eq!(MpdError::Permission("denied".to_string()).code(), 3);
        assert_eq!(MpdError::Backend("boom".to_string()).code(), 52);
        assert_eq!(MpdError::System("boom".to_string()).code(), 52);
    }
}
