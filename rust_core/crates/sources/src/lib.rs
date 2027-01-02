//! Concrete source adapters for OmniMusic.
//!
//! Level 1: local filesystem scanner with `.cue`. Level 2: configurable lossless relays. Level 3:
//! YouTube Music InnerTube. Level 4: YouTube video-to-audio + SponsorBlock fallback. Level 5:
//! SoundCloud and Bandcamp. Level 6: OpenSubsonic bridge.

pub mod audius;
pub mod bandcamp;
pub mod bridges;
pub mod charts;
pub mod cue;
pub mod jiosaavn;
pub mod local_fs;
pub mod monochrome;
pub mod muzofond;
pub mod playlist_import;
pub mod podcasts;
pub mod preview;
pub mod qobuz;
pub mod relay;
pub mod service_import;
pub mod soundcloud;
pub mod sponsorblock;
pub mod video_fallback;
pub mod youtube_rss;
pub mod ytm;
pub mod ytm_mirrors;

pub use audius::AudiusSource;
pub use bandcamp::BandcampSource;
pub use bridges::{parse_bridge_availability, OpenSubsonicSource};
pub use charts::{fetch_charts, parse_apple_charts, parse_deezer_chart, ChartProvider};
pub use jiosaavn::JioSaavnSource;
pub use local_fs::{is_audio_path, scan_directory};
pub use monochrome::{MonochromeConfig, MonochromeSource};
pub use muzofond::MuzofondSource;
pub use playlist_import::{
    export_csv, export_json, export_m3u, export_playlist, export_radio_m3u, parse_deep_link,
    parse_import_input, DeepLink,
};
pub use podcasts::{export_opml, parse_opml, parse_podcast_feed, PodcastClient};
pub use preview::PreviewSource;
pub use qobuz::{QobuzCredentials, QobuzSource};
pub use relay::{parse_relay_endpoints, LosslessRelaySource, RelayEndpoint};
pub use service_import::{
    detect_service_link, import_service_playlist, ImportService, ImportedServicePlaylist,
    ServiceLink,
};
pub use soundcloud::SoundCloudSource;
pub use sponsorblock::SponsorBlockClient;
pub use video_fallback::YoutubeVideoFallback;
pub use youtube_rss::{fetch_youtube_channel, parse_youtube_feed, YoutubeChannelInfo};
pub use ytm::{
    parse_player_response, parse_search_response, ytm_diagnostics, YtmDiagnostics, YtmSettings,
    YtmSource,
};
pub use ytm_mirrors::{resolve_via_mirrors, MirrorConfig};

/// Parasite-title filter used by fallback searches (subset of resolver's full filter to avoid a
/// dependency cycle between `sources` and `resolver`).
pub fn is_parasite_title(original_title: &str, candidate_title: &str) -> bool {
    let original = original_title.to_ascii_lowercase();
    let candidate = candidate_title.to_ascii_lowercase();
    [
        "cover",
        "tribute",
        "karaoke",
        "instrumental",
        "slowed",
        "reverb",
        "sped up",
        "nightcore",
        "parody",
        "lullaby",
        "lullabies",
        "originally performed",
        "in the style of",
        "made famous",
        "8-bit",
        "chiptune",
        "music box",
        "piano version",
    ]
    .iter()
    .any(|marker| {
        candidate.contains(marker)
            && !original.contains(marker)
            && (*marker != "cover"
                || candidate
                    .split(|c: char| !c.is_alphanumeric())
                    .any(|word| word == *marker))
    })
}

#[cfg(test)]
pub(crate) mod test_http {
    use std::collections::HashMap;
    use std::net::SocketAddr;
    use std::sync::{Arc, Mutex};

    use core_models::VpnMode;
    use network::{NetworkClient, SplitRouter};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::{TcpListener, TcpStream};

    #[derive(Debug, Clone)]
    pub struct RecordedRequest {
        pub method: String,
        pub path: String,
        pub query: String,
        pub headers: HashMap<String, String>,
        pub body: String,
    }

    impl RecordedRequest {
        pub fn header(&self, name: &str) -> Option<&str> {
            self.headers
                .get(&name.to_ascii_lowercase())
                .map(String::as_str)
        }

        pub fn query_param(&self, key: &str) -> Option<String> {
            url::form_urlencoded::parse(self.query.as_bytes())
                .find(|(k, _)| k == key)
                .map(|(_, v)| v.into_owned())
        }
    }

    #[derive(Debug, Clone)]
    pub struct MockResponse {
        pub status: u16,
        pub headers: Vec<(String, String)>,
        pub body: Vec<u8>,
    }

    impl MockResponse {
        pub fn json(status: u16, body: impl Into<String>) -> Self {
            Self::text(status, "application/json", body)
        }

        pub fn text(status: u16, content_type: &str, body: impl Into<String>) -> Self {
            Self {
                status,
                headers: vec![("Content-Type".into(), content_type.into())],
                body: body.into().into_bytes(),
            }
        }

        pub fn html(body: impl Into<String>) -> Self {
            Self::text(200, "text/html; charset=utf-8", body)
        }

        pub fn redirect(location: impl Into<String>) -> Self {
            Self {
                status: 302,
                headers: vec![("Location".into(), location.into())],
                body: Vec::new(),
            }
        }

        pub fn with_header(mut self, name: &str, value: impl Into<String>) -> Self {
            self.headers.push((name.into(), value.into()));
            self
        }
    }

    pub struct MockServer {
        addr: SocketAddr,
        requests: Arc<Mutex<Vec<RecordedRequest>>>,
    }

    impl MockServer {
        pub async fn start<F>(handler: F) -> Self
        where
            F: Fn(&RecordedRequest) -> MockResponse + Send + Sync + 'static,
        {
            let listener = TcpListener::bind("127.0.0.1:0")
                .await
                .expect("bind mock listener");
            let addr = listener.local_addr().expect("mock local_addr");
            let requests = Arc::new(Mutex::new(Vec::new()));
            let shared_requests = requests.clone();
            let handler = Arc::new(handler);
            tokio::spawn(async move {
                loop {
                    let Ok((mut stream, _)) = listener.accept().await else {
                        break;
                    };
                    let handler = handler.clone();
                    let requests = shared_requests.clone();
                    tokio::spawn(async move {
                        let Some(request) = read_request(&mut stream).await else {
                            return;
                        };
                        requests
                            .lock()
                            .expect("requests mutex")
                            .push(request.clone());
                        let response = handler(&request);
                        let _ = write_response(&mut stream, &response).await;
                    });
                }
            });
            Self { addr, requests }
        }

        pub fn base_url(&self) -> String {
            format!("http://{}", self.addr)
        }

        pub fn requests(&self) -> Vec<RecordedRequest> {
            self.requests.lock().expect("requests mutex").clone()
        }
    }

    async fn read_request(stream: &mut TcpStream) -> Option<RecordedRequest> {
        let mut buffer = Vec::new();
        let mut chunk = [0u8; 4096];
        let head_end;
        loop {
            let read = stream.read(&mut chunk).await.ok()?;
            if read == 0 {
                return None;
            }
            buffer.extend_from_slice(&chunk[..read]);
            if let Some(pos) = buffer.windows(4).position(|window| window == b"\r\n\r\n") {
                head_end = pos + 4;
                break;
            }
            if buffer.len() > 256 * 1024 {
                return None;
            }
        }
        let head = String::from_utf8_lossy(&buffer[..head_end]).to_string();
        let mut lines = head.split("\r\n");
        let request_line = lines.next()?;
        let mut parts = request_line.split_whitespace();
        let method = parts.next()?.to_string();
        let target = parts.next()?.to_string();
        let (path, query) = match target.split_once('?') {
            Some((path, query)) => (path.to_string(), query.to_string()),
            None => (target, String::new()),
        };
        let mut headers = HashMap::new();
        for line in lines {
            if let Some((name, value)) = line.split_once(':') {
                headers.insert(name.trim().to_ascii_lowercase(), value.trim().to_string());
            }
        }
        let content_length = headers
            .get("content-length")
            .and_then(|value| value.parse::<usize>().ok())
            .unwrap_or(0);
        while buffer.len() < head_end + content_length {
            let read = stream.read(&mut chunk).await.ok()?;
            if read == 0 {
                break;
            }
            buffer.extend_from_slice(&chunk[..read]);
        }
        let body_end = (head_end + content_length).min(buffer.len());
        let body = String::from_utf8_lossy(&buffer[head_end..body_end]).to_string();
        Some(RecordedRequest {
            method,
            path,
            query,
            headers,
            body,
        })
    }

    async fn write_response(
        stream: &mut TcpStream,
        response: &MockResponse,
    ) -> std::io::Result<()> {
        let reason = match response.status {
            200 => "OK",
            201 => "Created",
            204 => "No Content",
            302 => "Found",
            400 => "Bad Request",
            401 => "Unauthorized",
            403 => "Forbidden",
            404 => "Not Found",
            408 => "Request Timeout",
            429 => "Too Many Requests",
            500 => "Internal Server Error",
            502 => "Bad Gateway",
            503 => "Service Unavailable",
            504 => "Gateway Timeout",
            _ => "Status",
        };
        let mut head = format!(
            "HTTP/1.1 {} {}\r\nContent-Length: {}\r\nConnection: close\r\n",
            response.status,
            reason,
            response.body.len()
        );
        for (name, value) in &response.headers {
            head.push_str(&format!("{name}: {value}\r\n"));
        }
        head.push_str("\r\n");
        stream.write_all(head.as_bytes()).await?;
        stream.write_all(&response.body).await?;
        stream.flush().await?;
        Ok(())
    }

    pub fn network_client() -> NetworkClient {
        NetworkClient::new(
            VpnMode::DirectOnly,
            None,
            SplitRouter::new(vec![], vec![]),
            "OmniMusic/test",
        )
        .expect("network client")
    }
}
