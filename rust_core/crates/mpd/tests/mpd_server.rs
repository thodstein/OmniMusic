use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use async_trait::async_trait;
use mpd::{
    IdleSubsystem, InMemoryBackend, MpdBackend, MpdError, MpdResult, MpdServer, MpdServerConfig,
    MpdState, MpdTrack, PlaybackState, MPD_GREETING,
};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::tcp::{OwnedReadHalf, OwnedWriteHalf};
use tokio::net::TcpStream;
use tokio::task::JoinHandle;

const IO_TIMEOUT: Duration = Duration::from_secs(5);

struct TestServer {
    server: Arc<MpdServer>,
    backend: Arc<InMemoryBackend>,
    addr: SocketAddr,
    run_task: JoinHandle<()>,
}

impl TestServer {
    async fn start(state: MpdState) -> Self {
        Self::start_with(state, MpdServerConfig::default(), None).await
    }

    async fn start_with(
        state: MpdState,
        config: MpdServerConfig,
        bitrate_kbps: Option<u32>,
    ) -> Self {
        let concrete = match bitrate_kbps {
            Some(kbps) => InMemoryBackend::new(state).with_bitrate_kbps(kbps),
            None => InMemoryBackend::new(state),
        };
        let backend = Arc::new(concrete);
        let backend_trait: Arc<dyn MpdBackend> = backend.clone();
        let server = Arc::new(
            MpdServer::bind_with_config("127.0.0.1", 0, backend_trait, config)
                .await
                .expect("bind server"),
        );
        let addr = server.local_addr();
        assert_ne!(addr.port(), 0);
        let runner = Arc::clone(&server);
        let run_task = tokio::spawn(async move {
            let _ = runner.run().await;
        });
        Self {
            server,
            backend,
            addr,
            run_task,
        }
    }

    async fn stop(self) {
        self.server.stop();
        let joined = tokio::time::timeout(IO_TIMEOUT, self.run_task).await;
        assert!(joined.is_ok(), "server run() did not finish after stop()");
        assert!(joined.expect("join").is_ok(), "server task panicked");
    }
}

struct Client {
    reader: BufReader<OwnedReadHalf>,
    writer: OwnedWriteHalf,
}

impl Client {
    async fn connect(addr: SocketAddr) -> Self {
        let stream = TcpStream::connect(addr).await.expect("connect");
        let _ = stream.set_nodelay(true);
        let (read_half, write_half) = stream.into_split();
        let mut client = Self {
            reader: BufReader::new(read_half),
            writer: write_half,
        };
        let greeting = client.read_line().await.expect("greeting line");
        assert_eq!(greeting, "OK MPD 0.23.5");
        assert_eq!(greeting, MPD_GREETING.trim_end());
        client
    }

    async fn send_raw(&mut self, data: &str) {
        self.writer
            .write_all(data.as_bytes())
            .await
            .expect("write command");
        self.writer.flush().await.expect("flush command");
    }

    async fn send(&mut self, line: &str) {
        self.send_raw(&format!("{line}\n")).await;
    }

    async fn read_line(&mut self) -> Option<String> {
        let mut buf = String::new();
        match tokio::time::timeout(IO_TIMEOUT, self.reader.read_line(&mut buf)).await {
            Err(_) => panic!("timed out waiting for server line"),
            Ok(Err(_)) => None,
            Ok(Ok(0)) => None,
            Ok(Ok(_)) => Some(
                buf.trim_end_matches('\n')
                    .trim_end_matches('\r')
                    .to_string(),
            ),
        }
    }

    async fn read_response(&mut self) -> Vec<String> {
        let mut lines = Vec::new();
        loop {
            let Some(line) = self.read_line().await else {
                panic!("connection closed before response terminator (got {lines:?})");
            };
            if line == "OK" || line.starts_with("ACK ") {
                lines.push(line);
                return lines;
            }
            lines.push(line);
        }
    }

    async fn command(&mut self, line: &str) -> Vec<String> {
        self.send(line).await;
        self.read_response().await
    }

    async fn command_ok(&mut self, line: &str) -> Vec<String> {
        let response = self.command(line).await;
        assert_eq!(
            response.last().map(String::as_str),
            Some("OK"),
            "expected OK for {line}, got {response:?}"
        );
        response
    }

    async fn command_ack(&mut self, line: &str) -> String {
        let response = self.command(line).await;
        let last = response.last().cloned().unwrap_or_default();
        assert!(
            last.starts_with("ACK ["),
            "expected ACK for {line}, got {response:?}"
        );
        last
    }
}

fn track(
    id: u64,
    file: &str,
    title: Option<&str>,
    artist: Option<&str>,
    album: Option<&str>,
    duration_s: Option<u64>,
) -> MpdTrack {
    MpdTrack {
        id,
        file: file.to_string(),
        title: title.map(str::to_string),
        artist: artist.map(str::to_string),
        album: album.map(str::to_string),
        duration_s,
        track: None,
    }
}

fn three_tracks() -> Vec<MpdTrack> {
    vec![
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
            file: "local://two.flac".to_string(),
            title: Some("Two".to_string()),
            artist: Some("Artist B".to_string()),
            album: Some("Album B".to_string()),
            duration_s: Some(240),
            track: Some(2),
        },
        track(303, "local://three.flac", None, None, None, None),
    ]
}

fn base_state(state: PlaybackState) -> MpdState {
    MpdState {
        state,
        volume: 40,
        repeat: false,
        random: false,
        single: false,
        consume: false,
        current_index: None,
        elapsed_s: 0.0,
        queue: three_tracks(),
    }
}

fn field<'a>(response: &'a [String], key: &str) -> Option<&'a str> {
    let prefix = format!("{key}: ");
    response.iter().find_map(|line| line.strip_prefix(&prefix))
}

fn playlist_entries(response: &[String]) -> Vec<HashMap<String, String>> {
    let mut entries: Vec<HashMap<String, String>> = Vec::new();
    for line in response {
        if line == "OK" || line.starts_with("ACK ") {
            break;
        }
        let Some((key, value)) = line.split_once(": ") else {
            continue;
        };
        if key == "file" {
            entries.push(HashMap::new());
        }
        if let Some(last) = entries.last_mut() {
            last.insert(key.to_string(), value.to_string());
        }
    }
    entries
}

fn playlist_ids(response: &[String]) -> Vec<u64> {
    playlist_entries(response)
        .iter()
        .filter_map(|entry| entry.get("Id").and_then(|value| value.parse().ok()))
        .collect()
}

fn playlist_positions(response: &[String]) -> Vec<usize> {
    playlist_entries(response)
        .iter()
        .filter_map(|entry| entry.get("Pos").and_then(|value| value.parse().ok()))
        .collect()
}

async fn wait_idle_count(server: &MpdServer, expected: usize) {
    for _ in 0..600 {
        if server.idle_client_count() == expected {
            return;
        }
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    panic!(
        "idle client count did not reach {expected} (current {})",
        server.idle_client_count()
    );
}

#[tokio::test]
async fn greeting_status_currentsong_playlistinfo() {
    let mut state = base_state(PlaybackState::Play);
    state.single = true;
    state.current_index = Some(0);
    state.elapsed_s = 12.5;
    let server = TestServer::start_with(state, MpdServerConfig::default(), Some(320)).await;
    let mut client = Client::connect(server.addr).await;

    let status = client.command_ok("status").await;
    assert_eq!(field(&status, "state"), Some("play"));
    assert_eq!(field(&status, "volume"), Some("40"));
    assert_eq!(field(&status, "repeat"), Some("0"));
    assert_eq!(field(&status, "random"), Some("0"));
    assert_eq!(field(&status, "single"), Some("1"));
    assert_eq!(field(&status, "consume"), Some("0"));
    assert_eq!(field(&status, "playlist"), Some("1"));
    assert_eq!(field(&status, "playlistlength"), Some("3"));
    assert_eq!(field(&status, "song"), Some("0"));
    assert_eq!(field(&status, "songid"), Some("101"));
    assert_eq!(field(&status, "elapsed"), Some("12.500"));
    assert_eq!(field(&status, "time"), Some("12:180"));
    assert_eq!(field(&status, "duration"), Some("180.000"));
    assert_eq!(field(&status, "audio"), Some("44100:16:2"));
    assert_eq!(field(&status, "bitrate"), Some("320"));

    let current = client.command_ok("currentsong").await;
    assert_eq!(field(&current, "file"), Some("local://one.flac"));
    assert_eq!(field(&current, "Time"), Some("180"));
    assert_eq!(field(&current, "duration"), Some("180.000"));
    assert_eq!(field(&current, "Artist"), Some("Artist A"));
    assert_eq!(field(&current, "Album"), Some("Album A"));
    assert_eq!(field(&current, "Title"), Some("One"));
    assert_eq!(field(&current, "Track"), Some("1"));
    assert_eq!(field(&current, "Pos"), Some("0"));
    assert_eq!(field(&current, "Id"), Some("101"));
    assert!(field(&current, "Last-Modified").is_none());
    assert_eq!(current.last().map(String::as_str), Some("OK"));

    let playlist = client.command_ok("playlistinfo").await;
    let entries = playlist_entries(&playlist);
    assert_eq!(entries.len(), 3);
    assert_eq!(playlist_ids(&playlist), vec![101, 202, 303]);
    assert_eq!(playlist_positions(&playlist), vec![0, 1, 2]);
    assert_eq!(entries[0].get("Pos").map(String::as_str), Some("0"));
    assert_eq!(entries[0].get("Id").map(String::as_str), Some("101"));
    assert_eq!(
        entries[0].get("file").map(String::as_str),
        Some("local://one.flac")
    );
    assert_eq!(entries[0].get("Time").map(String::as_str), Some("180"));
    assert_eq!(
        entries[0].get("duration").map(String::as_str),
        Some("180.000")
    );
    assert_eq!(
        entries[0].get("Artist").map(String::as_str),
        Some("Artist A")
    );
    assert_eq!(entries[0].get("Album").map(String::as_str), Some("Album A"));
    assert_eq!(entries[0].get("Title").map(String::as_str), Some("One"));
    assert_eq!(entries[1].get("Pos").map(String::as_str), Some("1"));
    assert_eq!(entries[1].get("Id").map(String::as_str), Some("202"));
    assert_eq!(
        entries[1].get("duration").map(String::as_str),
        Some("240.000")
    );
    assert_eq!(entries[2].get("Pos").map(String::as_str), Some("2"));
    assert_eq!(entries[2].get("Time").map(String::as_str), Some("0"));
    assert!(!entries[2].contains_key("Artist"));
    assert!(!entries[2].contains_key("Album"));
    assert!(!entries[2].contains_key("Title"));

    let ranged = client.command_ok("playlistinfo 1:3").await;
    assert_eq!(playlist_ids(&ranged), vec![202, 303]);
    assert_eq!(playlist_positions(&ranged), vec![1, 2]);

    let single = client.command_ok("playlistinfo 1").await;
    assert_eq!(playlist_ids(&single), vec![202, 303]);

    let empty = client.command_ok("playlistinfo 5:10").await;
    assert!(playlist_entries(&empty).is_empty());
    assert_eq!(empty, vec!["OK".to_string()]);

    assert_eq!(client.command_ok("ping").await, vec!["OK".to_string()]);
    assert_eq!(
        client.command_ok("password whatever").await,
        vec!["OK".to_string()]
    );
    assert_eq!(
        client.command_ok("notcommands").await,
        vec!["OK".to_string()]
    );

    let commands = client.command_ok("commands").await;
    for command in ["status", "playlistinfo", "play", "idle", "seekid", "update"] {
        assert!(
            commands.contains(&format!("command: {command}")),
            "missing {command} in {commands:?}"
        );
    }
    assert!(!commands.iter().any(|line| line == "command: listallinfo"));

    server.stop().await;
}

#[tokio::test]
async fn transport_commands_mutate_state() {
    let server = TestServer::start(base_state(PlaybackState::Stop)).await;
    let mut client = Client::connect(server.addr).await;

    let initial = client.command_ok("status").await;
    assert_eq!(field(&initial, "state"), Some("stop"));
    assert_eq!(field(&initial, "playlistlength"), Some("3"));
    assert!(field(&initial, "song").is_none());
    assert!(field(&initial, "songid").is_none());
    assert_eq!(field(&initial, "elapsed"), Some("0.000"));
    assert_eq!(
        client.command_ok("currentsong").await,
        vec!["OK".to_string()]
    );

    client.command_ok("play 1").await;
    let status = client.command_ok("status").await;
    assert_eq!(field(&status, "state"), Some("play"));
    assert_eq!(field(&status, "song"), Some("1"));
    assert_eq!(field(&status, "songid"), Some("202"));
    assert_eq!(field(&status, "elapsed"), Some("0.000"));
    assert_eq!(field(&status, "time"), Some("0:240"));

    client.command_ok("pause 1").await;
    assert_eq!(
        field(&client.command_ok("status").await, "state"),
        Some("pause")
    );
    client.command_ok("pause 0").await;
    assert_eq!(
        field(&client.command_ok("status").await, "state"),
        Some("play")
    );
    client.command_ok("pause").await;
    assert_eq!(
        field(&client.command_ok("status").await, "state"),
        Some("pause")
    );
    client.command_ok("pause").await;
    assert_eq!(
        field(&client.command_ok("status").await, "state"),
        Some("play")
    );

    client.command_ok("next").await;
    let status = client.command_ok("status").await;
    assert_eq!(field(&status, "song"), Some("2"));
    assert_eq!(field(&status, "songid"), Some("303"));
    client.command_ok("previous").await;
    let status = client.command_ok("status").await;
    assert_eq!(field(&status, "song"), Some("1"));
    assert_eq!(field(&status, "songid"), Some("202"));

    client.command_ok("seek 2 42").await;
    let status = client.command_ok("status").await;
    assert_eq!(field(&status, "song"), Some("2"));
    assert_eq!(field(&status, "elapsed"), Some("42.000"));

    client.command_ok("seek 1 +5").await;
    let status = client.command_ok("status").await;
    assert_eq!(field(&status, "song"), Some("1"));
    assert_eq!(field(&status, "elapsed"), Some("47.000"));

    client.command_ok("seek 1 -2").await;
    assert_eq!(
        field(&client.command_ok("status").await, "elapsed"),
        Some("45.000")
    );

    client.command_ok("seekid 303 10").await;
    let status = client.command_ok("status").await;
    assert_eq!(field(&status, "song"), Some("2"));
    assert_eq!(field(&status, "elapsed"), Some("10.000"));

    client.command_ok("seekid 303 +2.5").await;
    assert_eq!(
        field(&client.command_ok("status").await, "elapsed"),
        Some("12.500")
    );

    client.command_ok("playid 101").await;
    let status = client.command_ok("status").await;
    assert_eq!(field(&status, "song"), Some("0"));
    assert_eq!(field(&status, "songid"), Some("101"));
    assert_eq!(field(&status, "elapsed"), Some("0.000"));

    client.command_ok("setvol 75").await;
    assert_eq!(
        field(&client.command_ok("status").await, "volume"),
        Some("75")
    );
    client.command_ok("volume -5").await;
    assert_eq!(
        field(&client.command_ok("status").await, "volume"),
        Some("70")
    );
    client.command_ok("volume +10").await;
    assert_eq!(
        field(&client.command_ok("status").await, "volume"),
        Some("80")
    );
    client.command_ok("volume +500").await;
    assert_eq!(
        field(&client.command_ok("status").await, "volume"),
        Some("100")
    );
    client.command_ok("volume -999").await;
    assert_eq!(
        field(&client.command_ok("status").await, "volume"),
        Some("0")
    );
    client.command_ok("setvol 60").await;
    assert_eq!(
        field(&client.command_ok("status").await, "volume"),
        Some("60")
    );

    client.command_ok("stop").await;
    let status = client.command_ok("status").await;
    assert_eq!(field(&status, "state"), Some("stop"));
    assert_eq!(field(&status, "elapsed"), Some("0.000"));

    assert_eq!(
        client.command_ack("playid 999").await,
        "ACK [50@0] {playid} No such song"
    );
    assert_eq!(
        client.command_ack("play 99").await,
        "ACK [2@0] {play} Bad song index"
    );
    assert_eq!(
        client.command_ack("seek 99 1").await,
        "ACK [2@0] {seek} Bad song index"
    );
    assert_eq!(
        client.command_ack("seekid 999 1").await,
        "ACK [50@0] {seekid} No such song"
    );
    assert_eq!(
        client.command_ack("seekid 303 notatime").await,
        "ACK [2@0] {seekid} invalid seek time: \"notatime\""
    );

    let snapshot = server.backend.snapshot().await;
    assert_eq!(snapshot.state, PlaybackState::Stop);
    assert_eq!(snapshot.volume, 60);
    assert_eq!(snapshot.current_index, Some(0));
    assert_eq!(snapshot.queue.len(), 3);

    server.stop().await;
}

#[tokio::test]
async fn flags_queue_add_shuffle_move_swap_delete_clear() {
    let state = MpdState {
        state: PlaybackState::Stop,
        volume: 50,
        repeat: false,
        random: false,
        single: false,
        consume: false,
        current_index: None,
        elapsed_s: 0.0,
        queue: vec![
            track(11, "local://11.flac", None, None, None, Some(100)),
            track(22, "local://22.flac", None, None, None, Some(110)),
            track(33, "local://33.flac", None, None, None, Some(120)),
            track(44, "local://44.flac", None, None, None, Some(130)),
        ],
    };
    let server = TestServer::start(state).await;
    let mut client = Client::connect(server.addr).await;

    client.command_ok("repeat 1").await;
    client.command_ok("random 1").await;
    client.command_ok("single 1").await;
    client.command_ok("consume 1").await;
    let status = client.command_ok("status").await;
    assert_eq!(field(&status, "repeat"), Some("1"));
    assert_eq!(field(&status, "random"), Some("1"));
    assert_eq!(field(&status, "single"), Some("1"));
    assert_eq!(field(&status, "consume"), Some("1"));
    assert_eq!(field(&status, "playlistlength"), Some("4"));

    client.command_ok("repeat 0").await;
    let status = client.command_ok("status").await;
    assert_eq!(field(&status, "repeat"), Some("0"));
    assert_eq!(field(&status, "random"), Some("1"));
    assert_eq!(field(&status, "single"), Some("1"));
    assert_eq!(field(&status, "consume"), Some("1"));

    let before_version = field(&status, "playlist")
        .and_then(|value| value.parse::<u64>().ok())
        .expect("playlist version");

    client.command_ok("add \"youtube://watch?v=a b\"").await;
    let after_add = client.command_ok("status").await;
    assert_eq!(field(&after_add, "playlistlength"), Some("5"));
    let after_version = field(&after_add, "playlist")
        .and_then(|value| value.parse::<u64>().ok())
        .expect("playlist version");
    assert!(after_version > before_version);

    let playlist = client.command_ok("playlistinfo").await;
    let entries = playlist_entries(&playlist);
    assert_eq!(entries.len(), 5);
    assert_eq!(playlist_ids(&playlist), vec![11, 22, 33, 44, 45]);
    assert_eq!(
        entries[4].get("file").map(String::as_str),
        Some("youtube://watch?v=a b")
    );

    client.command_ok("play 0").await;
    let before_shuffle = playlist_ids(&client.command_ok("playlistinfo").await);
    client.command_ok("shuffle").await;
    let after_shuffle_response = client.command_ok("playlistinfo").await;
    let after_shuffle = playlist_ids(&after_shuffle_response);
    assert_ne!(before_shuffle, after_shuffle);
    let mut sorted_before = before_shuffle.clone();
    let mut sorted_after = after_shuffle.clone();
    sorted_before.sort_unstable();
    sorted_after.sort_unstable();
    assert_eq!(sorted_before, sorted_after);
    let status = client.command_ok("status").await;
    assert_eq!(field(&status, "songid"), Some("11"));
    let current_pos: usize = field(&status, "song")
        .and_then(|value| value.parse().ok())
        .expect("song index");
    let entry_at_current = &playlist_entries(&after_shuffle_response)[current_pos];
    assert_eq!(entry_at_current.get("Id").map(String::as_str), Some("11"));

    let mut order = after_shuffle.clone();
    client.command_ok("move 0 2").await;
    let expected: Vec<u64> = vec![order[1], order[2], order[0], order[3], order[4]];
    order = expected.clone();
    let moved = playlist_ids(&client.command_ok("playlistinfo").await);
    assert_eq!(moved, expected);
    assert_eq!(
        field(&client.command_ok("status").await, "songid"),
        Some("11")
    );

    client.command_ok("swap 0 4").await;
    order.swap(0, 4);
    assert_eq!(
        playlist_ids(&client.command_ok("playlistinfo").await),
        order
    );

    client.command_ok("play 0").await;
    let current_id = order[0];
    let current_id_text = current_id.to_string();
    let status = client.command_ok("status").await;
    assert_eq!(field(&status, "song"), Some("0"));
    assert_eq!(field(&status, "songid"), Some(current_id_text.as_str()));

    let removed_at_one = order.remove(1);
    client.command_ok("delete 1").await;
    assert_eq!(
        playlist_ids(&client.command_ok("playlistinfo").await),
        order
    );
    assert!(!order.contains(&removed_at_one));

    let removed_last = order.pop().expect("last id");
    client.command_ok(&format!("deleteid {removed_last}")).await;
    let response = client.command_ok("playlistinfo").await;
    assert_eq!(playlist_ids(&response), order);
    assert_eq!(
        playlist_positions(&response),
        (0..order.len()).collect::<Vec<_>>()
    );
    let status = client.command_ok("status").await;
    assert_eq!(field(&status, "song"), Some("0"));
    assert_eq!(field(&status, "songid"), Some(current_id_text.as_str()));

    assert_eq!(
        client.command_ack("delete 99").await,
        "ACK [2@0] {delete} Bad song index"
    );
    assert_eq!(
        client.command_ack("deleteid 999999").await,
        "ACK [50@0] {deleteid} No such song"
    );
    assert_eq!(
        client.command_ack("move 0 99").await,
        "ACK [2@0] {move} Bad song index"
    );
    assert_eq!(
        client.command_ack("swap 0 99").await,
        "ACK [2@0] {swap} Bad song index"
    );

    client.command_ok("clear").await;
    let cleared = client.command_ok("playlistinfo").await;
    assert!(playlist_entries(&cleared).is_empty());
    let status = client.command_ok("status").await;
    assert_eq!(field(&status, "playlistlength"), Some("0"));
    assert_eq!(field(&status, "state"), Some("stop"));
    assert!(field(&status, "song").is_none());
    assert_eq!(
        client.command_ok("currentsong").await,
        vec!["OK".to_string()]
    );

    client.command_ok("add local://new.flac").await;
    let playlist = client.command_ok("playlistinfo").await;
    assert_eq!(playlist_entries(&playlist).len(), 1);
    let new_id = playlist_ids(&playlist)[0];
    client.command_ok(&format!("playid {new_id}")).await;
    let status = client.command_ok("status").await;
    assert_eq!(field(&status, "state"), Some("play"));
    assert_eq!(field(&status, "song"), Some("0"));
    assert_eq!(field(&status, "songid"), Some(new_id.to_string().as_str()));

    server.stop().await;
}

#[tokio::test]
async fn unknown_and_invalid_commands_return_ack() {
    let server = TestServer::start(base_state(PlaybackState::Stop)).await;
    let mut client = Client::connect(server.addr).await;

    assert_eq!(
        client.command_ack("bogus").await,
        "ACK [5@0] {} unknown command \"bogus\""
    );
    assert_eq!(
        client.command_ack("listallinfo").await,
        "ACK [5@0] {} unknown command \"listallinfo\""
    );
    assert_eq!(
        client.command_ack("lsinfo").await,
        "ACK [5@0] {} unknown command \"lsinfo\""
    );
    assert!(client
        .command_ack("status extra")
        .await
        .starts_with("ACK [2@0] {status} "));
    assert!(client
        .command_ack("setvol abc")
        .await
        .starts_with("ACK [2@0] {setvol} "));
    assert_eq!(
        client.command_ack("setvol 101").await,
        "ACK [2@0] {setvol} volume must be between 0 and 100"
    );
    assert!(client
        .command_ack("add")
        .await
        .starts_with("ACK [2@0] {add} "));
    assert!(client
        .command_ack("seek 0")
        .await
        .starts_with("ACK [2@0] {seek} "));
    assert!(client
        .command_ack("repeat maybe")
        .await
        .starts_with("ACK [2@0] {repeat} "));
    assert!(client
        .command_ack("idle nope")
        .await
        .starts_with("ACK [2@0] {idle} "));
    assert!(client
        .command_ack("add \"unterminated")
        .await
        .starts_with("ACK [2@0] "));

    assert_eq!(client.command_ok("ping").await, vec!["OK".to_string()]);
    assert_eq!(
        field(&client.command_ok("status").await, "state"),
        Some("stop")
    );

    server.stop().await;
}

#[tokio::test]
async fn idle_wakes_on_player_playlist_options_and_notifier() {
    let server = TestServer::start(base_state(PlaybackState::Stop)).await;
    let mut a = Client::connect(server.addr).await;
    let mut b = Client::connect(server.addr).await;

    a.send("idle player").await;
    wait_idle_count(&server.server, 1).await;
    b.command_ok("play 0").await;
    assert_eq!(
        a.read_response().await,
        vec!["changed: player".to_string(), "OK".to_string()]
    );
    wait_idle_count(&server.server, 0).await;

    a.send("idle playlist").await;
    wait_idle_count(&server.server, 1).await;
    b.command_ok("next").await;
    b.command_ok("setvol 33").await;
    assert_eq!(field(&b.command_ok("status").await, "volume"), Some("33"));
    let idle_count = server.server.idle_client_count();
    assert_eq!(
        idle_count, 1,
        "idle client should ignore non-matching events"
    );
    b.command_ok("add local://queued.flac").await;
    assert_eq!(
        a.read_response().await,
        vec!["changed: playlist".to_string(), "OK".to_string()]
    );
    wait_idle_count(&server.server, 0).await;

    a.send("idle mixer").await;
    wait_idle_count(&server.server, 1).await;
    b.command_ok("repeat 1").await;
    assert_eq!(server.server.idle_client_count(), 1);
    b.command_ok("volume +5").await;
    assert_eq!(
        a.read_response().await,
        vec!["changed: mixer".to_string(), "OK".to_string()]
    );
    wait_idle_count(&server.server, 0).await;

    a.send("idle mixer options").await;
    wait_idle_count(&server.server, 1).await;
    b.command_ok("single 1").await;
    assert_eq!(
        a.read_response().await,
        vec!["changed: options".to_string(), "OK".to_string()]
    );

    a.send("idle").await;
    wait_idle_count(&server.server, 1).await;
    b.command_ok("stop").await;
    assert_eq!(
        a.read_response().await,
        vec!["changed: player".to_string(), "OK".to_string()]
    );

    a.send("idle database").await;
    wait_idle_count(&server.server, 1).await;
    b.command_ok("update").await;
    assert_eq!(
        a.read_response().await,
        vec!["changed: database".to_string(), "OK".to_string()]
    );

    a.send("idle player").await;
    wait_idle_count(&server.server, 1).await;
    server.server.notify(IdleSubsystem::Player);
    assert_eq!(
        a.read_response().await,
        vec!["changed: player".to_string(), "OK".to_string()]
    );

    let notifier = server.server.notifier();
    a.send("idle playlist").await;
    wait_idle_count(&server.server, 1).await;
    let version_before = notifier.playlist_version();
    notifier.notify(IdleSubsystem::Playlist);
    assert_eq!(
        a.read_response().await,
        vec!["changed: playlist".to_string(), "OK".to_string()]
    );
    assert!(notifier.playlist_version() > version_before);

    assert_eq!(field(&b.command_ok("status").await, "state"), Some("stop"));

    server.stop().await;
}

#[tokio::test]
async fn idle_noidle_and_queued_command_paths() {
    let server = TestServer::start(base_state(PlaybackState::Stop)).await;
    let mut client = Client::connect(server.addr).await;

    client.send("idle mixer").await;
    wait_idle_count(&server.server, 1).await;
    client.send("noidle").await;
    assert_eq!(client.read_response().await, vec!["OK".to_string()]);
    wait_idle_count(&server.server, 0).await;
    assert_eq!(client.command_ok("ping").await, vec!["OK".to_string()]);

    assert_eq!(
        client.command_ok("noidle").await,
        vec!["OK".to_string()],
        "noidle outside idle answers OK"
    );

    client.send("idle player").await;
    wait_idle_count(&server.server, 1).await;
    client.send("ping").await;
    assert_eq!(client.read_response().await, vec!["OK".to_string()]);
    wait_idle_count(&server.server, 0).await;
    assert_eq!(client.command_ok("ping").await, vec!["OK".to_string()]);

    server.stop().await;
}

#[tokio::test]
async fn multiple_clients_are_independent() {
    let server = TestServer::start(base_state(PlaybackState::Stop)).await;
    let mut first = Client::connect(server.addr).await;
    let mut second = Client::connect(server.addr).await;
    let mut third = Client::connect(server.addr).await;

    let status_first = first.command_ok("status").await;
    let status_second = second.command_ok("status").await;
    let status_third = third.command_ok("status").await;
    assert_eq!(status_first, status_second);
    assert_eq!(status_second, status_third);

    first.command_ok("play 1").await;
    assert_eq!(
        field(&second.command_ok("status").await, "songid"),
        Some("202")
    );
    assert_eq!(
        field(&third.command_ok("currentsong").await, "Id"),
        Some("202")
    );

    first.send("idle player").await;
    wait_idle_count(&server.server, 1).await;
    second.command_ok("pause 1").await;
    assert_eq!(
        first.read_response().await,
        vec!["changed: player".to_string(), "OK".to_string()]
    );
    assert_eq!(
        field(&second.command_ok("status").await, "state"),
        Some("pause")
    );
    assert_eq!(
        field(&third.command_ok("status").await, "state"),
        Some("pause")
    );

    third.send("close").await;
    assert_eq!(
        third.read_line().await,
        None,
        "close must end the connection"
    );
    assert_eq!(first.command_ok("ping").await, vec!["OK".to_string()]);
    assert_eq!(second.command_ok("ping").await, vec!["OK".to_string()]);

    drop(second);
    assert_eq!(
        field(&first.command_ok("status").await, "songid"),
        Some("202")
    );

    let mut fourth = Client::connect(server.addr).await;
    assert_eq!(fourth.command_ok("ping").await, vec!["OK".to_string()]);

    server.stop().await;
}

#[tokio::test]
async fn oversized_line_gets_ack_and_disconnects() {
    let mut state = base_state(PlaybackState::Stop);
    state.queue.clear();
    let server = TestServer::start(state).await;

    let mut normal = Client::connect(server.addr).await;
    let uri = "x".repeat(1020);
    let add_line = format!("add {uri}");
    assert_eq!(add_line.len(), 1024);
    normal.command_ok(&add_line).await;
    let playlist = normal.command_ok("playlistinfo").await;
    assert_eq!(playlist_entries(&playlist).len(), 1);
    assert_eq!(
        playlist_entries(&playlist)[0]
            .get("file")
            .map(String::as_str),
        Some(uri.as_str())
    );

    let mut with_newline = Client::connect(server.addr).await;
    let too_long = format!("{}\n", "a".repeat(2000));
    with_newline.send_raw(&too_long).await;
    let ack = with_newline.read_line().await.expect("ack line");
    assert!(ack.starts_with("ACK [2@0] {} "), "unexpected ack: {ack:?}");
    assert!(ack.contains("line too long"));
    assert_eq!(with_newline.read_line().await, None);

    let mut without_newline = Client::connect(server.addr).await;
    without_newline.send_raw(&"b".repeat(4000)).await;
    let ack = without_newline.read_line().await.expect("ack line");
    assert!(ack.starts_with("ACK [2@0] {} "), "unexpected ack: {ack:?}");
    assert!(ack.contains("line too long"));
    assert_eq!(without_newline.read_line().await, None);

    let mut boundary = Client::connect(server.addr).await;
    let too_long_1025 = format!("add {}\n", "y".repeat(1021));
    boundary.send_raw(&too_long_1025).await;
    let ack = boundary.read_line().await.expect("ack line");
    assert!(ack.contains("line too long"));
    assert_eq!(boundary.read_line().await, None);

    assert_eq!(normal.command_ok("ping").await, vec!["OK".to_string()]);
    assert_eq!(
        field(&normal.command_ok("status").await, "playlistlength"),
        Some("1")
    );

    server.stop().await;
}

#[tokio::test]
async fn idle_timeout_closes_idle_and_silent_connections() {
    let config = MpdServerConfig {
        max_line_bytes: 1024,
        idle_timeout: Duration::from_millis(400),
        write_timeout: Duration::from_secs(5),
    };
    let server = TestServer::start_with(base_state(PlaybackState::Stop), config, None).await;

    let mut active = Client::connect(server.addr).await;
    assert_eq!(active.command_ok("ping").await, vec!["OK".to_string()]);

    let mut silent = Client::connect(server.addr).await;
    assert_eq!(silent.read_line().await, None);

    let mut idling = Client::connect(server.addr).await;
    idling.send("idle player").await;
    assert_eq!(idling.read_line().await, None);
    wait_idle_count(&server.server, 0).await;

    server.stop().await;
}

struct SpyBackend {
    inner: InMemoryBackend,
    scan_calls: AtomicUsize,
    add_calls: Mutex<Vec<String>>,
    fail_scan: AtomicBool,
    fail_play: AtomicBool,
    add_returns_none: AtomicBool,
}

impl SpyBackend {
    fn new(state: MpdState) -> Self {
        Self {
            inner: InMemoryBackend::new(state),
            scan_calls: AtomicUsize::new(0),
            add_calls: Mutex::new(Vec::new()),
            fail_scan: AtomicBool::new(false),
            fail_play: AtomicBool::new(false),
            add_returns_none: AtomicBool::new(false),
        }
    }
}

#[async_trait]
impl MpdBackend for SpyBackend {
    async fn state(&self) -> MpdState {
        self.inner.state().await
    }

    async fn play_index(&self, pos: Option<usize>) -> MpdResult<()> {
        if self.fail_play.load(Ordering::SeqCst) {
            return Err(MpdError::Permission("playback locked".to_string()));
        }
        self.inner.play_index(pos).await
    }

    async fn play_id(&self, id: u64) -> MpdResult<()> {
        self.inner.play_id(id).await
    }

    async fn pause(&self, pause: Option<bool>) -> MpdResult<()> {
        self.inner.pause(pause).await
    }

    async fn stop(&self) -> MpdResult<()> {
        self.inner.stop().await
    }

    async fn next(&self) -> MpdResult<()> {
        self.inner.next().await
    }

    async fn previous(&self) -> MpdResult<()> {
        self.inner.previous().await
    }

    async fn seek(&self, index: usize, seconds: f64) -> MpdResult<()> {
        self.inner.seek(index, seconds).await
    }

    async fn seek_id(&self, id: u64, seconds: f64) -> MpdResult<()> {
        self.inner.seek_id(id, seconds).await
    }

    async fn set_volume(&self, volume: u8) -> MpdResult<()> {
        self.inner.set_volume(volume).await
    }

    async fn set_flags(
        &self,
        repeat: bool,
        random: bool,
        single: bool,
        consume: bool,
    ) -> MpdResult<()> {
        self.inner.set_flags(repeat, random, single, consume).await
    }

    async fn shuffle(&self) -> MpdResult<()> {
        self.inner.shuffle().await
    }

    async fn remove(&self, pos: usize) -> MpdResult<()> {
        self.inner.remove(pos).await
    }

    async fn remove_id(&self, id: u64) -> MpdResult<()> {
        self.inner.remove_id(id).await
    }

    async fn move_pos(&self, from: usize, to: usize) -> MpdResult<()> {
        self.inner.move_pos(from, to).await
    }

    async fn swap(&self, a: usize, b: usize) -> MpdResult<()> {
        self.inner.swap(a, b).await
    }

    async fn add(&self, uri: &str) -> MpdResult<Option<MpdTrack>> {
        if let Ok(mut calls) = self.add_calls.lock() {
            calls.push(uri.to_string());
        }
        if self.add_returns_none.load(Ordering::SeqCst) {
            Ok(None)
        } else {
            self.inner.add(uri).await
        }
    }

    async fn clear(&self) -> MpdResult<()> {
        self.inner.clear().await
    }

    async fn scan(&self) -> MpdResult<()> {
        self.scan_calls.fetch_add(1, Ordering::SeqCst);
        if self.fail_scan.load(Ordering::SeqCst) {
            return Err(MpdError::Backend("scan failed".to_string()));
        }
        self.inner.scan().await
    }
}

#[tokio::test]
async fn custom_backend_callbacks_and_errors_map_to_ack() {
    let spy = Arc::new(SpyBackend::new(MpdState::default()));
    let backend: Arc<dyn MpdBackend> = spy.clone();
    let server = Arc::new(
        MpdServer::bind("127.0.0.1", 0, backend)
            .await
            .expect("bind"),
    );
    let addr = server.local_addr();
    let runner = Arc::clone(&server);
    let run_task = tokio::spawn(async move {
        let _ = runner.run().await;
    });

    let mut client = Client::connect(addr).await;

    client.command_ok("update").await;
    assert_eq!(spy.scan_calls.load(Ordering::SeqCst), 1);

    spy.add_returns_none.store(true, Ordering::SeqCst);
    client.command_ok("add spy://none").await;
    assert_eq!(
        spy.add_calls.lock().expect("lock").as_slice(),
        &["spy://none".to_string()]
    );
    assert_eq!(
        field(&client.command_ok("status").await, "playlistlength"),
        Some("0")
    );

    spy.fail_scan.store(true, Ordering::SeqCst);
    assert_eq!(
        client.command_ack("update").await,
        "ACK [52@0] {update} scan failed"
    );
    assert_eq!(spy.scan_calls.load(Ordering::SeqCst), 2);

    spy.fail_play.store(true, Ordering::SeqCst);
    assert_eq!(
        client.command_ack("play 0").await,
        "ACK [3@0] {play} playback locked"
    );

    spy.fail_play.store(false, Ordering::SeqCst);
    spy.add_returns_none.store(false, Ordering::SeqCst);
    client.command_ok("add spy://real").await;
    let playlist = client.command_ok("playlistinfo").await;
    assert_eq!(playlist_entries(&playlist).len(), 1);
    client.command_ok("play 0").await;
    assert_eq!(
        field(&client.command_ok("status").await, "state"),
        Some("play")
    );
    assert_eq!(spy.add_calls.lock().expect("lock").len(), 2);

    server.stop();
    let joined = tokio::time::timeout(IO_TIMEOUT, run_task).await;
    assert!(joined.is_ok(), "server did not stop");
}

#[tokio::test]
async fn stop_before_run_and_graceful_shutdown() {
    let backend: Arc<dyn MpdBackend> = Arc::new(InMemoryBackend::empty());
    let stopped = MpdServer::bind("127.0.0.1", 0, backend)
        .await
        .expect("bind");
    let addr = stopped.local_addr();
    assert_ne!(addr.port(), 0);
    stopped.stop();
    let result = tokio::time::timeout(IO_TIMEOUT, stopped.run()).await;
    assert!(
        matches!(result, Ok(Ok(()))),
        "run after stop must end cleanly"
    );

    let server = TestServer::start(base_state(PlaybackState::Stop)).await;
    let mut client = Client::connect(server.addr).await;
    let mut idling = Client::connect(server.addr).await;
    idling.send("idle player").await;
    wait_idle_count(&server.server, 1).await;

    server.server.stop();
    let joined = tokio::time::timeout(IO_TIMEOUT, server.run_task).await;
    assert!(joined.is_ok(), "run() did not stop in time");
    assert!(joined.expect("join").is_ok(), "run() task panicked");
    assert_eq!(idling.read_line().await, None);
    assert_eq!(client.read_line().await, None);
}
