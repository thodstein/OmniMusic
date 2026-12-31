//! MPD protocol command parsing.

use serde::{Deserialize, Serialize};

use crate::error::{MpdError, MpdResult};

/// Idle subsystems (`idle` / `noidle` and `changed: <subsystem>` notifications).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum IdleSubsystem {
    /// The music database changed.
    Database,
    /// A database update has started or finished.
    Update,
    /// A stored playlist changed.
    StoredPlaylist,
    /// The playback queue changed.
    Playlist,
    /// Playback state / current song / position changed.
    Player,
    /// Volume changed.
    Mixer,
    /// Audio outputs changed.
    Output,
    /// Player options (repeat, random, single, consume) changed.
    Options,
}

impl IdleSubsystem {
    /// Every subsystem understood by `idle`.
    pub const ALL: [IdleSubsystem; 8] = [
        IdleSubsystem::Database,
        IdleSubsystem::Update,
        IdleSubsystem::StoredPlaylist,
        IdleSubsystem::Playlist,
        IdleSubsystem::Player,
        IdleSubsystem::Mixer,
        IdleSubsystem::Output,
        IdleSubsystem::Options,
    ];

    /// Protocol name of the subsystem.
    pub fn as_str(self) -> &'static str {
        match self {
            IdleSubsystem::Database => "database",
            IdleSubsystem::Update => "update",
            IdleSubsystem::StoredPlaylist => "stored_playlist",
            IdleSubsystem::Playlist => "playlist",
            IdleSubsystem::Player => "player",
            IdleSubsystem::Mixer => "mixer",
            IdleSubsystem::Output => "output",
            IdleSubsystem::Options => "options",
        }
    }

    /// Parses a protocol subsystem name.
    pub fn parse(raw: &str) -> MpdResult<Self> {
        match raw {
            "database" => Ok(IdleSubsystem::Database),
            "update" => Ok(IdleSubsystem::Update),
            "stored_playlist" => Ok(IdleSubsystem::StoredPlaylist),
            "playlist" => Ok(IdleSubsystem::Playlist),
            "player" => Ok(IdleSubsystem::Player),
            "mixer" => Ok(IdleSubsystem::Mixer),
            "output" => Ok(IdleSubsystem::Output),
            "options" => Ok(IdleSubsystem::Options),
            other => Err(MpdError::Argument(format!(
                "unknown idle subsystem: \"{other}\""
            ))),
        }
    }
}

impl std::fmt::Display for IdleSubsystem {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.as_str())
    }
}

/// Seek target: absolute position (seconds) or a `+`/`-` relative offset.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum SeekTarget {
    /// Absolute position in seconds.
    Absolute(f64),
    /// Offset relative to the current elapsed position in seconds.
    Relative(f64),
}

impl SeekTarget {
    /// Parses `TIME` from `seek`/`seekid`.
    pub fn parse(raw: &str) -> MpdResult<Self> {
        let relative = raw.starts_with('+') || raw.starts_with('-');
        let value = raw
            .parse::<f64>()
            .map_err(|_| MpdError::Argument(format!("invalid seek time: \"{raw}\"")))?;
        if !value.is_finite() {
            return Err(MpdError::Argument(format!("invalid seek time: \"{raw}\"")));
        }
        if relative {
            Ok(SeekTarget::Relative(value))
        } else if value < 0.0 {
            Err(MpdError::Argument(format!("invalid seek time: \"{raw}\"")))
        } else {
            Ok(SeekTarget::Absolute(value))
        }
    }

    /// Resolves the target against the current elapsed position; never negative.
    pub fn resolve(self, current_elapsed_s: f64) -> f64 {
        let base = if current_elapsed_s.is_finite() {
            current_elapsed_s.max(0.0)
        } else {
            0.0
        };
        let result = match self {
            SeekTarget::Absolute(seconds) => seconds,
            SeekTarget::Relative(delta) => base + delta,
        };
        if result.is_finite() {
            result.max(0.0)
        } else {
            0.0
        }
    }
}

/// Parsed MPD client command (`key: value` responses are produced by the server).
#[derive(Debug, Clone, PartialEq)]
pub enum MpdCommand {
    /// `status`
    Status,
    /// `currentsong`
    CurrentSong,
    /// `playlistinfo [start:end]`
    PlaylistInfo {
        /// Inclusive start position (defaults to 0).
        start: Option<usize>,
        /// Exclusive end position (defaults to queue length).
        end: Option<usize>,
    },
    /// `play [pos]`
    Play(Option<usize>),
    /// `playid <id>`
    PlayId(u64),
    /// `pause [1|0]` (`None` toggles).
    Pause(Option<bool>),
    /// `stop`
    Stop,
    /// `next`
    Next,
    /// `previous`
    Previous,
    /// `seek <pos> <time|+/-time>`
    Seek {
        /// Queue position.
        pos: usize,
        /// Absolute or relative target time.
        target: SeekTarget,
    },
    /// `seekid <id> <time|+/-time>`
    SeekId {
        /// Song id.
        id: u64,
        /// Absolute or relative target time.
        target: SeekTarget,
    },
    /// `clear`
    Clear,
    /// `setvol <0..100>`
    SetVol(u8),
    /// `volume <+/-N>` (an unsigned value is accepted as absolute too).
    Volume {
        /// Signed change (or absolute value when `relative` is false).
        delta: i32,
        /// Whether the value carried a leading `+`/`-`.
        relative: bool,
    },
    /// `repeat <0|1>`
    Repeat(bool),
    /// `random <0|1>`
    Random(bool),
    /// `single <0|1>`
    Single(bool),
    /// `consume <0|1>`
    Consume(bool),
    /// `shuffle`
    Shuffle,
    /// `delete <pos>`
    Delete(usize),
    /// `deleteid <id>`
    DeleteId(u64),
    /// `move <from> <to>`
    Move {
        /// Source position.
        from: usize,
        /// Final position after the move.
        to: usize,
    },
    /// `swap <a> <b>`
    Swap {
        /// First position.
        a: usize,
        /// Second position.
        b: usize,
    },
    /// `add <uri>`
    Add(String),
    /// `idle [subsystem...]`
    Idle(Vec<IdleSubsystem>),
    /// `noidle`
    NoIdle,
    /// `close`
    Close,
    /// `commands`
    Commands,
    /// `notcommands`
    NotCommands,
    /// `ping`
    Ping,
    /// `password <password>`
    Password(String),
    /// `update [uri]`
    Update(Option<String>),
}

impl MpdCommand {
    /// Parses one protocol line into a command.
    pub fn parse(line: &str) -> MpdResult<Self> {
        parse_command(line)
    }

    /// Canonical protocol command name, used in `ACK` responses.
    pub fn name(&self) -> &'static str {
        match self {
            MpdCommand::Status => "status",
            MpdCommand::CurrentSong => "currentsong",
            MpdCommand::PlaylistInfo { .. } => "playlistinfo",
            MpdCommand::Play(_) => "play",
            MpdCommand::PlayId(_) => "playid",
            MpdCommand::Pause(_) => "pause",
            MpdCommand::Stop => "stop",
            MpdCommand::Next => "next",
            MpdCommand::Previous => "previous",
            MpdCommand::Seek { .. } => "seek",
            MpdCommand::SeekId { .. } => "seekid",
            MpdCommand::Clear => "clear",
            MpdCommand::SetVol(_) => "setvol",
            MpdCommand::Volume { .. } => "volume",
            MpdCommand::Repeat(_) => "repeat",
            MpdCommand::Random(_) => "random",
            MpdCommand::Single(_) => "single",
            MpdCommand::Consume(_) => "consume",
            MpdCommand::Shuffle => "shuffle",
            MpdCommand::Delete(_) => "delete",
            MpdCommand::DeleteId(_) => "deleteid",
            MpdCommand::Move { .. } => "move",
            MpdCommand::Swap { .. } => "swap",
            MpdCommand::Add(_) => "add",
            MpdCommand::Idle(_) => "idle",
            MpdCommand::NoIdle => "noidle",
            MpdCommand::Close => "close",
            MpdCommand::Commands => "commands",
            MpdCommand::NotCommands => "notcommands",
            MpdCommand::Ping => "ping",
            MpdCommand::Password(_) => "password",
            MpdCommand::Update(_) => "update",
        }
    }
}

/// Parses one MPD protocol line (without the trailing newline) into [`MpdCommand`].
pub fn parse_command(line: &str) -> MpdResult<MpdCommand> {
    let tokens = tokenize(line)?;
    let Some((name, args)) = tokens.split_first() else {
        return Err(MpdError::UnknownCommand(String::new()));
    };

    match name.as_str() {
        "status" => {
            expect_no_args(args, "status")?;
            Ok(MpdCommand::Status)
        }
        "currentsong" => {
            expect_no_args(args, "currentsong")?;
            Ok(MpdCommand::CurrentSong)
        }
        "playlistinfo" => match args {
            [] => Ok(MpdCommand::PlaylistInfo {
                start: None,
                end: None,
            }),
            [raw] => {
                let (start, end) = parse_range(raw)?;
                Ok(MpdCommand::PlaylistInfo { start, end })
            }
            _ => Err(wrong_arg_count("playlistinfo")),
        },
        "play" => match args {
            [] => Ok(MpdCommand::Play(None)),
            [raw] => Ok(MpdCommand::Play(Some(parse_usize(raw)?))),
            _ => Err(wrong_arg_count("play")),
        },
        "playid" => {
            let [raw] = args else {
                return Err(wrong_arg_count("playid"));
            };
            Ok(MpdCommand::PlayId(parse_u64(raw)?))
        }
        "pause" => match args {
            [] => Ok(MpdCommand::Pause(None)),
            [raw] => Ok(MpdCommand::Pause(Some(parse_bool(raw)?))),
            _ => Err(wrong_arg_count("pause")),
        },
        "stop" => {
            expect_no_args(args, "stop")?;
            Ok(MpdCommand::Stop)
        }
        "next" => {
            expect_no_args(args, "next")?;
            Ok(MpdCommand::Next)
        }
        "previous" => {
            expect_no_args(args, "previous")?;
            Ok(MpdCommand::Previous)
        }
        "seek" => {
            let [pos, time] = args else {
                return Err(wrong_arg_count("seek"));
            };
            Ok(MpdCommand::Seek {
                pos: parse_usize(pos)?,
                target: SeekTarget::parse(time)?,
            })
        }
        "seekid" => {
            let [id, time] = args else {
                return Err(wrong_arg_count("seekid"));
            };
            Ok(MpdCommand::SeekId {
                id: parse_u64(id)?,
                target: SeekTarget::parse(time)?,
            })
        }
        "clear" => {
            expect_no_args(args, "clear")?;
            Ok(MpdCommand::Clear)
        }
        "setvol" => {
            let [raw] = args else {
                return Err(wrong_arg_count("setvol"));
            };
            let value = parse_i64(raw)?;
            if !(0..=100).contains(&value) {
                return Err(MpdError::Argument(
                    "volume must be between 0 and 100".to_string(),
                ));
            }
            let volume = u8::try_from(value)
                .map_err(|_| MpdError::Argument("volume must be between 0 and 100".to_string()))?;
            Ok(MpdCommand::SetVol(volume))
        }
        "volume" => {
            let [raw] = args else {
                return Err(wrong_arg_count("volume"));
            };
            let relative = raw.starts_with('+') || raw.starts_with('-');
            let delta = raw
                .parse::<i32>()
                .map_err(|_| MpdError::Argument(format!("invalid volume change: \"{raw}\"")))?;
            Ok(MpdCommand::Volume { delta, relative })
        }
        "repeat" => Ok(MpdCommand::Repeat(parse_flag_arg(args, "repeat")?)),
        "random" => Ok(MpdCommand::Random(parse_flag_arg(args, "random")?)),
        "single" => Ok(MpdCommand::Single(parse_flag_arg(args, "single")?)),
        "consume" => Ok(MpdCommand::Consume(parse_flag_arg(args, "consume")?)),
        "shuffle" => {
            expect_no_args(args, "shuffle")?;
            Ok(MpdCommand::Shuffle)
        }
        "delete" => {
            let [raw] = args else {
                return Err(wrong_arg_count("delete"));
            };
            Ok(MpdCommand::Delete(parse_usize(raw)?))
        }
        "deleteid" => {
            let [raw] = args else {
                return Err(wrong_arg_count("deleteid"));
            };
            Ok(MpdCommand::DeleteId(parse_u64(raw)?))
        }
        "move" => {
            let [from, to] = args else {
                return Err(wrong_arg_count("move"));
            };
            Ok(MpdCommand::Move {
                from: parse_usize(from)?,
                to: parse_usize(to)?,
            })
        }
        "swap" => {
            let [a, b] = args else {
                return Err(wrong_arg_count("swap"));
            };
            Ok(MpdCommand::Swap {
                a: parse_usize(a)?,
                b: parse_usize(b)?,
            })
        }
        "add" => {
            let [uri] = args else {
                return Err(wrong_arg_count("add"));
            };
            if uri.is_empty() {
                return Err(MpdError::Argument("empty URI".to_string()));
            }
            Ok(MpdCommand::Add(uri.clone()))
        }
        "idle" => {
            let mut subsystems = Vec::with_capacity(args.len());
            for raw in args {
                subsystems.push(IdleSubsystem::parse(raw)?);
            }
            Ok(MpdCommand::Idle(subsystems))
        }
        "noidle" => {
            expect_no_args(args, "noidle")?;
            Ok(MpdCommand::NoIdle)
        }
        "close" => {
            expect_no_args(args, "close")?;
            Ok(MpdCommand::Close)
        }
        "commands" => {
            expect_no_args(args, "commands")?;
            Ok(MpdCommand::Commands)
        }
        "notcommands" => {
            expect_no_args(args, "notcommands")?;
            Ok(MpdCommand::NotCommands)
        }
        "ping" => {
            expect_no_args(args, "ping")?;
            Ok(MpdCommand::Ping)
        }
        "password" => {
            let [password] = args else {
                return Err(wrong_arg_count("password"));
            };
            Ok(MpdCommand::Password(password.clone()))
        }
        "update" => match args {
            [] => Ok(MpdCommand::Update(None)),
            [uri] => Ok(MpdCommand::Update(Some(uri.clone()))),
            _ => Err(wrong_arg_count("update")),
        },
        other => Err(MpdError::UnknownCommand(other.to_string())),
    }
}

fn expect_no_args(args: &[String], command: &str) -> MpdResult<()> {
    if args.is_empty() {
        Ok(())
    } else {
        Err(MpdError::Argument(format!(
            "command \"{command}\" takes no arguments"
        )))
    }
}

fn wrong_arg_count(command: &str) -> MpdError {
    MpdError::Argument(format!("wrong number of arguments for \"{command}\""))
}

fn parse_flag_arg(args: &[String], command: &str) -> MpdResult<bool> {
    let [raw] = args else {
        return Err(wrong_arg_count(command));
    };
    parse_bool(raw)
}

fn parse_bool(raw: &str) -> MpdResult<bool> {
    match raw {
        "0" => Ok(false),
        "1" => Ok(true),
        _ => Err(MpdError::Argument(format!(
            "invalid boolean value: \"{raw}\""
        ))),
    }
}

fn parse_usize(raw: &str) -> MpdResult<usize> {
    raw.parse::<usize>()
        .map_err(|_| MpdError::Argument(format!("invalid integer: \"{raw}\"")))
}

fn parse_u64(raw: &str) -> MpdResult<u64> {
    raw.parse::<u64>()
        .map_err(|_| MpdError::Argument(format!("invalid integer: \"{raw}\"")))
}

fn parse_i64(raw: &str) -> MpdResult<i64> {
    raw.parse::<i64>()
        .map_err(|_| MpdError::Argument(format!("invalid integer: \"{raw}\"")))
}

fn parse_range(raw: &str) -> MpdResult<(Option<usize>, Option<usize>)> {
    match raw.split_once(':') {
        Some((start, end)) => {
            let start = if start.is_empty() {
                None
            } else {
                Some(parse_usize(start)?)
            };
            let end = if end.is_empty() {
                None
            } else {
                Some(parse_usize(end)?)
            };
            Ok((start, end))
        }
        None => Ok((Some(parse_usize(raw)?), None)),
    }
}

fn tokenize(line: &str) -> MpdResult<Vec<String>> {
    let mut tokens = Vec::new();
    let mut chars = line.chars().peekable();
    loop {
        while matches!(chars.peek(), Some(c) if c.is_whitespace()) {
            chars.next();
        }
        let Some(&first) = chars.peek() else {
            break;
        };
        if first == '"' || first == '\'' {
            let quote = first;
            chars.next();
            let mut token = String::new();
            let mut closed = false;
            while let Some(c) = chars.next() {
                if c == '\\' {
                    match chars.next() {
                        Some(escaped) => token.push(escaped),
                        None => {
                            return Err(MpdError::Argument(
                                "unterminated escape sequence".to_string(),
                            ))
                        }
                    }
                } else if c == quote {
                    closed = true;
                    break;
                } else {
                    token.push(c);
                }
            }
            if !closed {
                return Err(MpdError::Argument("unterminated quoted string".to_string()));
            }
            if let Some(&next) = chars.peek() {
                if !next.is_whitespace() {
                    return Err(MpdError::Argument(
                        "unexpected character after closing quote".to_string(),
                    ));
                }
            }
            tokens.push(token);
        } else {
            let mut token = String::new();
            while let Some(&c) = chars.peek() {
                if c.is_whitespace() {
                    break;
                }
                chars.next();
                token.push(c);
            }
            tokens.push(token);
        }
    }
    Ok(tokens)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(line: &str) -> MpdCommand {
        parse_command(line).expect("command should parse")
    }

    #[test]
    fn parses_simple_commands() {
        assert_eq!(parse("status"), MpdCommand::Status);
        assert_eq!(parse("currentsong"), MpdCommand::CurrentSong);
        assert_eq!(parse("stop"), MpdCommand::Stop);
        assert_eq!(parse("next"), MpdCommand::Next);
        assert_eq!(parse("previous"), MpdCommand::Previous);
        assert_eq!(parse("clear"), MpdCommand::Clear);
        assert_eq!(parse("shuffle"), MpdCommand::Shuffle);
        assert_eq!(parse("noidle"), MpdCommand::NoIdle);
        assert_eq!(parse("close"), MpdCommand::Close);
        assert_eq!(parse("commands"), MpdCommand::Commands);
        assert_eq!(parse("notcommands"), MpdCommand::NotCommands);
        assert_eq!(parse("ping"), MpdCommand::Ping);
        assert_eq!(parse("  status  "), MpdCommand::Status);
    }

    #[test]
    fn parses_transport_and_seek() {
        assert_eq!(parse("play"), MpdCommand::Play(None));
        assert_eq!(parse("play 3"), MpdCommand::Play(Some(3)));
        assert_eq!(parse("playid 42"), MpdCommand::PlayId(42));
        assert_eq!(parse("pause"), MpdCommand::Pause(None));
        assert_eq!(parse("pause 1"), MpdCommand::Pause(Some(true)));
        assert_eq!(parse("pause 0"), MpdCommand::Pause(Some(false)));
        assert_eq!(
            parse("seek 2 30"),
            MpdCommand::Seek {
                pos: 2,
                target: SeekTarget::Absolute(30.0)
            }
        );
        assert_eq!(
            parse("seek 2 +5.5"),
            MpdCommand::Seek {
                pos: 2,
                target: SeekTarget::Relative(5.5)
            }
        );
        assert_eq!(
            parse("seekid 9 -3"),
            MpdCommand::SeekId {
                id: 9,
                target: SeekTarget::Relative(-3.0)
            }
        );
    }

    #[test]
    fn parses_volume_and_flags() {
        assert_eq!(parse("setvol 0"), MpdCommand::SetVol(0));
        assert_eq!(parse("setvol 100"), MpdCommand::SetVol(100));
        assert_eq!(
            parse("volume +5"),
            MpdCommand::Volume {
                delta: 5,
                relative: true
            }
        );
        assert_eq!(
            parse("volume -5"),
            MpdCommand::Volume {
                delta: -5,
                relative: true
            }
        );
        assert_eq!(
            parse("volume 42"),
            MpdCommand::Volume {
                delta: 42,
                relative: false
            }
        );
        assert_eq!(parse("repeat 1"), MpdCommand::Repeat(true));
        assert_eq!(parse("random 0"), MpdCommand::Random(false));
        assert_eq!(parse("single 1"), MpdCommand::Single(true));
        assert_eq!(parse("consume 1"), MpdCommand::Consume(true));
    }

    #[test]
    fn parses_queue_commands_and_quoted_uris() {
        assert_eq!(parse("delete 1"), MpdCommand::Delete(1));
        assert_eq!(parse("deleteid 77"), MpdCommand::DeleteId(77));
        assert_eq!(parse("move 0 2"), MpdCommand::Move { from: 0, to: 2 });
        assert_eq!(parse("swap 1 3"), MpdCommand::Swap { a: 1, b: 3 });
        assert_eq!(
            parse("add \"youtube://watch?v=a b\""),
            MpdCommand::Add("youtube://watch?v=a b".to_string())
        );
        assert_eq!(parse("add 'local://it\\'s.flac'").name(), "add");
        assert_eq!(
            parse("add \"say \\\"hi\\\"\""),
            MpdCommand::Add("say \"hi\"".to_string())
        );
    }

    #[test]
    fn parses_playlistinfo_ranges() {
        assert_eq!(
            parse("playlistinfo"),
            MpdCommand::PlaylistInfo {
                start: None,
                end: None
            }
        );
        assert_eq!(
            parse("playlistinfo 2:5"),
            MpdCommand::PlaylistInfo {
                start: Some(2),
                end: Some(5)
            }
        );
        assert_eq!(
            parse("playlistinfo 3"),
            MpdCommand::PlaylistInfo {
                start: Some(3),
                end: None
            }
        );
        assert_eq!(
            parse("playlistinfo :4"),
            MpdCommand::PlaylistInfo {
                start: None,
                end: Some(4)
            }
        );
        assert_eq!(
            parse("playlistinfo 2:"),
            MpdCommand::PlaylistInfo {
                start: Some(2),
                end: None
            }
        );
        assert!(parse_command("playlistinfo x:y").is_err());
        assert!(parse_command("playlistinfo 1:2:3").is_err());
    }

    #[test]
    fn parses_idle_password_update() {
        assert_eq!(parse("idle"), MpdCommand::Idle(Vec::new()));
        assert_eq!(
            parse("idle player playlist mixer"),
            MpdCommand::Idle(vec![
                IdleSubsystem::Player,
                IdleSubsystem::Playlist,
                IdleSubsystem::Mixer
            ])
        );
        assert_eq!(
            parse("password \"secret phrase\""),
            MpdCommand::Password("secret phrase".to_string())
        );
        assert_eq!(parse("update"), MpdCommand::Update(None));
        assert_eq!(
            parse("update /music"),
            MpdCommand::Update(Some("/music".to_string()))
        );
    }

    #[test]
    fn rejects_invalid_arguments() {
        assert!(matches!(
            parse_command("play x"),
            Err(MpdError::Argument(_))
        ));
        assert!(matches!(
            parse_command("pause yes"),
            Err(MpdError::Argument(_))
        ));
        assert!(matches!(
            parse_command("setvol 101"),
            Err(MpdError::Argument(_))
        ));
        assert!(matches!(
            parse_command("setvol -1"),
            Err(MpdError::Argument(_))
        ));
        assert!(matches!(
            parse_command("setvol abc"),
            Err(MpdError::Argument(_))
        ));
        assert!(matches!(
            parse_command("repeat 2"),
            Err(MpdError::Argument(_))
        ));
        assert!(matches!(
            parse_command("seek 0"),
            Err(MpdError::Argument(_))
        ));
        assert!(matches!(
            parse_command("seek 0 abc"),
            Err(MpdError::Argument(_))
        ));
        assert!(matches!(
            parse_command("seek 0 -"),
            Err(MpdError::Argument(_))
        ));
        assert!(matches!(
            parse_command("move 1"),
            Err(MpdError::Argument(_))
        ));
        assert!(matches!(parse_command("add"), Err(MpdError::Argument(_))));
        assert!(matches!(
            parse_command("add \"\""),
            Err(MpdError::Argument(_))
        ));
        assert!(matches!(
            parse_command("add \"unterminated"),
            Err(MpdError::Argument(_))
        ));
        assert!(matches!(
            parse_command("status extra"),
            Err(MpdError::Argument(_))
        ));
        assert!(matches!(
            parse_command("idle bogus"),
            Err(MpdError::Argument(_))
        ));
    }

    #[test]
    fn unknown_commands_are_reported_with_name() {
        match parse_command("listallinfo") {
            Err(MpdError::UnknownCommand(name)) => assert_eq!(name, "listallinfo"),
            other => panic!("expected unknown command, got {other:?}"),
        }
        match parse_command("lsinfo") {
            Err(MpdError::UnknownCommand(name)) => assert_eq!(name, "lsinfo"),
            other => panic!("expected unknown command, got {other:?}"),
        }
        match parse_command("") {
            Err(MpdError::UnknownCommand(name)) => assert!(name.is_empty()),
            other => panic!("expected unknown command, got {other:?}"),
        }
    }

    #[test]
    fn ack_from_parse_error_matches_mpd_format() {
        let err = parse_command("frobnicate").expect_err("unknown");
        assert_eq!(
            err.ack("frobnicate", 0),
            "ACK [5@0] {} unknown command \"frobnicate\"\n"
        );
        let err = parse_command("setvol 200").expect_err("out of range");
        assert_eq!(
            err.ack("setvol", 0),
            "ACK [2@0] {setvol} volume must be between 0 and 100\n"
        );
    }

    #[test]
    fn seek_target_resolution() {
        assert_eq!(SeekTarget::Absolute(30.0).resolve(12.0), 30.0);
        assert_eq!(SeekTarget::Relative(5.0).resolve(12.0), 17.0);
        assert_eq!(SeekTarget::Relative(-50.0).resolve(12.0), 0.0);
        assert_eq!(SeekTarget::Relative(5.0).resolve(f64::NAN), 5.0);
        assert_eq!(
            SeekTarget::parse("12.5").expect("parse"),
            SeekTarget::Absolute(12.5)
        );
        assert_eq!(
            SeekTarget::parse("+2.5").expect("parse"),
            SeekTarget::Relative(2.5)
        );
        assert_eq!(
            SeekTarget::parse("-2.5").expect("parse"),
            SeekTarget::Relative(-2.5)
        );
        assert!(SeekTarget::parse("nan").is_err());
        assert!(SeekTarget::parse("inf").is_err());
    }

    #[test]
    fn idle_subsystem_round_trips() {
        for subsystem in IdleSubsystem::ALL {
            assert_eq!(
                IdleSubsystem::parse(subsystem.as_str()).expect("parse"),
                subsystem
            );
        }
        assert_eq!(
            IdleSubsystem::parse("stored_playlist").expect("parse"),
            IdleSubsystem::StoredPlaylist
        );
        assert!(IdleSubsystem::parse("nope").is_err());
    }

    #[test]
    fn command_names_are_stable() {
        assert_eq!(parse("play").name(), "play");
        assert_eq!(parse("playid 1").name(), "playid");
        assert_eq!(parse("playlistinfo 0:1").name(), "playlistinfo");
        assert_eq!(parse("seek 0 1").name(), "seek");
        assert_eq!(parse("seekid 1 1").name(), "seekid");
        assert_eq!(parse("volume +1").name(), "volume");
        assert_eq!(parse("deleteid 1").name(), "deleteid");
        assert_eq!(parse("idle player").name(), "idle");
    }
}
