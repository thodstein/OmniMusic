//! Live playback probe: search -> resolve -> fetch the first bytes of the real audio stream.
//!
//! Invoked by `cargo xtask playback-smoke` (which builds and runs this example), or directly:
//! `cargo run --manifest-path rust_core/Cargo.toml -p core_api --example playback_probe -- "Daft Punk Get Lucky"`
//! Pass `--socks-port <port>` (or env `OMNIMUSIC_PROBE_SOCKS_PORT`) to route through the in-app
//! sing-box loopback proxy and exercise the VPN path end to end.

use std::time::{Duration, Instant};

use core_api::api;
use core_models::{AudioStreamResult, VpnMode};

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut query = "Daft Punk Get Lucky".to_string();
    let mut socks_port: Option<u16> = std::env::var("OMNIMUSIC_PROBE_SOCKS_PORT")
        .ok()
        .and_then(|v| v.parse().ok());
    let mut args = std::env::args().skip(1);
    let mut positional: Vec<String> = Vec::new();
    while let Some(arg) = args.next() {
        if arg == "--socks-port" {
            socks_port = args.next().and_then(|v| v.parse().ok());
        } else {
            positional.push(arg);
        }
    }
    if let Some(first) = positional.into_iter().next() {
        if !first.trim().is_empty() {
            query = first;
        }
    }
    let mode = if socks_port.is_some() {
        VpnMode::Auto
    } else {
        VpnMode::DirectOnly
    };

    // Stage 1: unified catalog -> cascade resolve -> first audio bytes. This is the primary
    // user path and must always return a full-length stream: when YouTube is blocked by the
    // network, Smart Replace resolves the track through SoundCloud HLS / JioSaavn / Bandcamp.
    // 30-second previews are rejected by the probe on purpose.
    let catalog = run_stage("Catalog->cascade->audio", async {
        cascade_stage(&query, mode, socks_port).await
    })
    .await;
    // Stage 2: direct YTM. BLOCKED on RF networks without a VPN node is reported, not fatal,
    // when the catalog fallback already delivered audio.
    let ytm = run_stage("YTM direct (optional)", async {
        ytm_stage(&query, mode, socks_port).await
    })
    .await;
    let radio = run_stage("Radio stream->audio", radio_stage()).await;

    let print_stage =
        |name: &str, result: &Result<String, String>, ms: u128, fatal: bool| match result {
            Ok(detail) => println!("[OK]    {name} ({ms} ms)\n        {detail}"),
            Err(err) if fatal => {
                println!("[FAIL]  {name} ({ms} ms)\n        {err}");
            }
            Err(err) => {
                println!("[BLOCK] {name} ({ms} ms)\n        {err}");
            }
        };
    print_stage(catalog.0, &catalog.1, catalog.2, true);
    print_stage(ytm.0, &ytm.1, ytm.2, false);
    print_stage(radio.0, &radio.1, radio.2, true);
    if catalog.1.is_err() || radio.1.is_err() {
        return Err("live playback check(s) failed".into());
    }
    if ytm.1.is_err() {
        println!(
            "playback-smoke: catalog full-track cascade + radio OK; YTM direct blocked (enable the \
             in-app VPN for YouTube Music)"
        );
    } else {
        println!("playback-smoke: search -> resolve -> audio bytes OK on every stage");
    }
    Ok(())
}

async fn run_stage<F: std::future::Future<Output = Result<String, String>>>(
    name: &'static str,
    future: F,
) -> (&'static str, Result<String, String>, u128) {
    let started = Instant::now();
    let result = future.await;
    (name, result, started.elapsed().as_millis())
}

async fn ytm_stage(query: &str, mode: VpnMode, socks_port: Option<u16>) -> Result<String, String> {
    let tracks = api::ytm_search(query.to_string(), 5, mode, socks_port).await?;
    let first = tracks.first().ok_or("search returned no tracks")?;
    let video_id = first
        .source_hints
        .get("youtube")
        .cloned()
        .ok_or("first track has no youtube video id")?;
    let stream = api::ytm_resolve(video_id.clone(), mode, socks_port, None).await?;
    let probe = fetch_audio_bytes(&stream, true).await?;
    Ok(format!(
        "{} - {} ({video_id}): codec={:?} {}kbps; {probe}",
        first.artists.join(", "),
        first.title,
        stream.codec,
        stream.bitrate_kbps,
    ))
}

async fn cascade_stage(
    query: &str,
    mode: VpnMode,
    socks_port: Option<u16>,
) -> Result<String, String> {
    let catalog = api::catalog_search(query.to_string(), 5, mode, socks_port, true).await?;
    // Resolve the top catalog hit exactly like the app does when the user taps the first result.
    let track = catalog
        .tracks
        .first()
        .ok_or("catalog returned no tracks")?
        .clone();
    let stream = api::resolve_track(track.clone(), mode, socks_port, true, None, true).await?;
    if stream.source_id == "preview" {
        return Err(format!(
            "30-second preview returned for {} - {}: full-track playback is required",
            track.artists.join(", "),
            track.title
        ));
    }
    let probe = fetch_audio_bytes(&stream, true).await?;
    Ok(format!(
        "{} - {} via {} ({:?}, {}kbps); {probe}",
        track.artists.join(", "),
        track.title,
        stream.source_id,
        stream.codec,
        stream.bitrate_kbps,
    ))
}

async fn radio_stage() -> Result<String, String> {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../assets/radio_stations_fallback.json");
    let raw = std::fs::read_to_string(&path).map_err(|e| format!("{}: {e}", path.display()))?;
    let value: serde_json::Value =
        serde_json::from_str(&raw).map_err(|e| format!("radio fallback JSON: {e}"))?;
    let stations = value
        .get("stations")
        .and_then(|v| v.as_array())
        .ok_or("stations[] missing")?;
    let mut errors = Vec::new();
    for station in stations {
        let name = station
            .get("name")
            .and_then(|v| v.as_str())
            .unwrap_or("station");
        let Some(url) = station.get("stream_url").and_then(|v| v.as_str()) else {
            continue;
        };
        match fetch_radio_bytes(url).await {
            Ok(detail) => return Ok(format!("{name}: {detail}")),
            Err(err) => errors.push(format!("{name}: {err}")),
        }
    }
    Err(format!(
        "no radio station delivered audio bytes: {}",
        errors.join(" | ")
    ))
}

fn validate_audio_magic(bytes: &[u8]) -> Result<&'static str, String> {
    if bytes.len() < 16 {
        return Err(format!("stream returned only {} bytes", bytes.len()));
    }
    if bytes.starts_with(&[0x1A, 0x45, 0xDF, 0xA3]) {
        return Ok("webm/ebml");
    }
    if bytes.len() >= 8 && bytes[4..8] == *b"ftyp" {
        return Ok("mp4/aac");
    }
    if bytes.starts_with(b"ID3") || (bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0) {
        return Ok("mp3/aac-adts");
    }
    if bytes.starts_with(b"#EXTM3U") {
        return Ok("hls/m3u8 playlist");
    }
    if bytes.starts_with(b"OggS") {
        return Ok("ogg/opus");
    }
    if bytes.starts_with(b"fLaC") {
        return Ok("flac");
    }
    Err(format!(
        "unexpected audio magic: {:02x?}",
        &bytes[..bytes.len().min(16)]
    ))
}

fn stream_client() -> Result<reqwest::Client, String> {
    reqwest::Client::builder()
        .user_agent("OmniMusic/0.1 playback-smoke")
        .timeout(Duration::from_secs(30))
        .connect_timeout(Duration::from_secs(10))
        .build()
        .map_err(|e| format!("build stream HTTP client: {e}"))
}

async fn fetch_audio_bytes(stream: &AudioStreamResult, range: bool) -> Result<String, String> {
    if !stream.url_or_path.starts_with("http") {
        let meta = std::fs::metadata(&stream.url_or_path)
            .map_err(|e| format!("local file {}: {e}", stream.url_or_path))?;
        return Ok(format!("local file {} bytes", meta.len()));
    }
    let client = stream_client()?;
    let mut request = client.get(&stream.url_or_path);
    if range {
        request = request.header("Range", "bytes=0-65535");
    }
    for (name, value) in &stream.headers {
        request = request.header(name.as_str(), value.as_str());
    }
    let response = request
        .send()
        .await
        .map_err(|e| format!("stream GET: {e}"))?;
    let status = response.status();
    let content_type = response
        .headers()
        .get("content-type")
        .and_then(|v| v.to_str().ok())
        .unwrap_or("-")
        .to_string();
    let bytes = response
        .bytes()
        .await
        .map_err(|e| format!("read audio bytes: {e}"))?;
    if !status.is_success() {
        let preview = String::from_utf8_lossy(&bytes[..bytes.len().min(300)]);
        let host = reqwest::Url::parse(&stream.url_or_path)
            .ok()
            .and_then(|u| u.host_str().map(ToOwned::to_owned))
            .unwrap_or_else(|| "?".into());
        return Err(format!(
            "stream GET HTTP {} host={host} source={} headers={:?}: {}",
            status.as_u16(),
            stream.source_id,
            stream.headers.keys().collect::<Vec<_>>(),
            preview.trim().replace('\n', " ")
        ));
    }
    let magic = validate_audio_magic(&bytes)?;
    Ok(format!(
        "HTTP {} content-type={content_type} bytes={} magic={magic}",
        status.as_u16(),
        bytes.len()
    ))
}

async fn fetch_radio_bytes(url: &str) -> Result<String, String> {
    let client = stream_client()?;
    let mut response = client
        .get(url)
        .header("Icy-MetaData", "1")
        .header("Range", "bytes=0-16383")
        .send()
        .await
        .map_err(|e| format!("radio GET: {e}"))?;
    let status = response.status();
    if !status.is_success() {
        return Err(format!("HTTP {}", status.as_u16()));
    }
    let content_type = response
        .headers()
        .get("content-type")
        .and_then(|v| v.to_str().ok())
        .unwrap_or("-")
        .to_string();
    // Bounded read: live radio streams never end on their own, so stop after a few KiB or when
    // the stream stops sending data for several seconds.
    let mut bytes: Vec<u8> = Vec::new();
    while bytes.len() < 16_384 {
        match tokio::time::timeout(Duration::from_secs(8), response.chunk()).await {
            Ok(Ok(Some(chunk))) => bytes.extend_from_slice(&chunk),
            Ok(Ok(None)) => break,
            Ok(Err(err)) => return Err(format!("read radio bytes: {err}")),
            Err(_) => break,
        }
    }
    let magic = validate_audio_magic(&bytes)?;
    Ok(format!(
        "HTTP {} content-type={content_type} bytes={} magic={magic}",
        status.as_u16(),
        bytes.len()
    ))
}
