use std::collections::BTreeSet;
use std::fs;
use std::path::Path;
use std::time::{Duration, Instant};

use anyhow::{bail, Context, Result};
use clap::Args;
use serde_json::{json, Value};

#[derive(Args, Debug)]
pub struct HealthSmokeArgs {
    /// Only validate local JSON/config files; skip live network checks.
    #[arg(long)]
    pub skip_live: bool,
    /// Per-request timeout in seconds.
    #[arg(long, default_value_t = 35)]
    pub timeout: u64,
}

struct CheckResult {
    name: &'static str,
    ok: bool,
    /// Expected regional block (for example YouTube Music unreachable without VPN). Not a failure.
    blocked: bool,
    detail: String,
    latency_ms: u128,
}

pub fn run(root: &Path, args: HealthSmokeArgs) -> Result<()> {
    let mut issues = Vec::new();
    issues.extend(validate_endpoints(root));
    issues.extend(validate_radio_fallback(root));
    if !issues.is_empty() {
        for issue in &issues {
            eprintln!("validate FAIL: {issue}");
        }
        bail!("local health validation failed ({} issue(s))", issues.len());
    }
    println!("local validation: endpoints_override.json + radio_stations_fallback.json OK");

    if args.skip_live {
        println!("health-smoke: local validation OK (live checks skipped)");
        return Ok(());
    }

    let client = reqwest::blocking::Client::builder()
        .user_agent("OmniMusic/0.1 health-smoke (+https://github.com/thodstein/OmniMusic)")
        .timeout(Duration::from_secs(args.timeout))
        .connect_timeout(Duration::from_secs(args.timeout.min(8)))
        .build()
        .context("build HTTP client")?;

    let results = vec![
        check_deezer(&client),
        check_itunes(&client),
        check_lrclib(&client),
        check_radio_browser(&client),
        check_ytm(&client),
        check_jiosaavn(&client),
        check_monochrome(&client),
    ];

    println!("\n{:<28} {:<6} {:>8}  detail", "source", "state", "ms");
    println!("{}", "-".repeat(86));
    let mut failed = 0usize;
    let mut blocked = 0usize;
    for result in &results {
        let state = if result.ok {
            "OK"
        } else if result.blocked {
            "BLOCK"
        } else {
            "FAIL"
        };
        println!(
            "{:<28} {:<6} {:>8}  {}",
            result.name, state, result.latency_ms, result.detail
        );
        if !result.ok {
            if result.blocked {
                blocked += 1;
            } else {
                failed += 1;
            }
        }
    }
    if failed > 0 {
        bail!("{failed} live source check(s) failed ({blocked} blocked by current network)");
    }
    if blocked > 0 {
        println!(
            "health-smoke: live checks passed; {blocked} source(s) unreachable directly (expected behind regional block — route via the in-app VPN)"
        );
    } else {
        println!("health-smoke: all live checks OK");
    }
    Ok(())
}

fn validate_endpoints(root: &Path) -> Vec<String> {
    let mut issues = Vec::new();
    let path = root.join("config/endpoints_override.json");
    let Ok(raw) = fs::read_to_string(&path) else {
        return vec![format!("cannot read {}", path.display())];
    };
    let value: Value = match serde_json::from_str(&raw) {
        Ok(v) => v,
        Err(err) => {
            return vec![format!(
                "config/endpoints_override.json: invalid JSON: {err}"
            )]
        }
    };
    if value.get("schema_version").and_then(Value::as_u64) != Some(1) {
        issues.push("endpoints.schema_version must be 1".into());
    }
    let Some(meta) = value.get("meta").and_then(Value::as_object) else {
        issues.push("endpoints.meta must be an object".into());
        return issues;
    };
    for group in [
        "deezer",
        "deezer_media",
        "spotify",
        "apple_music",
        "apple_charts",
        "tidal",
        "amazon_music",
        "itunes",
        "musicbrainz",
        "ytm",
        "lrclib",
        "radio_browser",
        "sponsorblock",
        "jiosaavn",
        "monochrome",
        "qobuz",
    ] {
        let Some(entry) = meta.get(group).and_then(Value::as_object) else {
            issues.push(format!("endpoints.meta.{group} is missing"));
            continue;
        };
        let has_base = entry
            .get("base_url")
            .and_then(Value::as_str)
            .is_some_and(|s| s.starts_with("https://"));
        let has_mirrors = entry
            .get("mirrors")
            .and_then(Value::as_array)
            .is_some_and(|arr| {
                !arr.is_empty()
                    && arr
                        .iter()
                        .all(|m| m.as_str().is_some_and(|s| s.starts_with("https://")))
            });
        if !has_base && !has_mirrors {
            issues.push(format!(
                "endpoints.meta.{group} must define an https base_url or non-empty https mirrors"
            ));
        }
        if entry.get("route").and_then(Value::as_str).is_none() {
            issues.push(format!("endpoints.meta.{group}.route is required"));
        }
    }
    // Newer source/account groups must always declare an https base_url AND an https mirrors array.
    for group in [
        "jiosaavn",
        "monochrome",
        "qobuz",
        "deezer_media",
        "spotify",
        "apple_music",
        "apple_charts",
        "tidal",
        "amazon_music",
    ] {
        let Some(entry) = meta.get(group).and_then(Value::as_object) else {
            continue;
        };
        if !entry
            .get("base_url")
            .and_then(Value::as_str)
            .is_some_and(|s| s.starts_with("https://"))
        {
            issues.push(format!(
                "endpoints.meta.{group}.base_url must start with https://"
            ));
        }
        if !entry
            .get("mirrors")
            .and_then(Value::as_array)
            .is_some_and(|arr| {
                !arr.is_empty()
                    && arr
                        .iter()
                        .all(|m| m.as_str().is_some_and(|s| s.starts_with("https://")))
            })
        {
            issues.push(format!(
                "endpoints.meta.{group}.mirrors must be a non-empty array of https URLs"
            ));
        }
    }
    match value.get("audio").and_then(Value::as_object) {
        None => issues.push("endpoints.audio must be an object".into()),
        Some(audio) => {
            for source in ["deezer", "qobuz", "monochrome", "jiosaavn"] {
                let enabled = audio
                    .get(source)
                    .and_then(Value::as_object)
                    .and_then(|entry| entry.get("enabled"));
                if !enabled.is_some_and(Value::is_boolean) {
                    issues.push(format!(
                        "endpoints.audio.{source}.enabled must be a boolean"
                    ));
                }
            }
        }
    }
    let Some(vpn) = value.get("vpn").and_then(Value::as_object) else {
        issues.push("endpoints.vpn must be an object".into());
        return issues;
    };
    if vpn.get("listen_host").and_then(Value::as_str) != Some("127.0.0.1") {
        issues.push("endpoints.vpn.listen_host must be 127.0.0.1 (in-app proxy only)".into());
    }
    if !vpn
        .get("default_port")
        .and_then(Value::as_u64)
        .is_some_and(|p| (1024..=65535).contains(&p))
    {
        issues.push("endpoints.vpn.default_port must be in 1024..=65535".into());
    }
    let split = vpn.get("split_routing").and_then(Value::as_object);
    let Some(split) = split else {
        issues.push("endpoints.vpn.split_routing must be an object".into());
        return issues;
    };
    let rf: BTreeSet<String> = split
        .get("rf_direct_suffixes")
        .and_then(Value::as_array)
        .map(|a| {
            a.iter()
                .filter_map(Value::as_str)
                .map(|s| s.trim_start_matches('.').to_ascii_lowercase())
                .collect()
        })
        .unwrap_or_default();
    let eu: BTreeSet<String> = split
        .get("eu_proxy_suffixes")
        .and_then(Value::as_array)
        .map(|a| {
            a.iter()
                .filter_map(Value::as_str)
                .map(|s| s.trim_start_matches('.').to_ascii_lowercase())
                .collect()
        })
        .unwrap_or_default();
    if rf.is_empty() || eu.is_empty() {
        issues.push("split_routing suffix lists must be non-empty".into());
    }
    for overlap in rf.intersection(&eu) {
        issues.push(format!(
            "split_routing suffix `{overlap}` appears in both RF and EU lists"
        ));
    }
    for required_rf in ["yandex.ru", "vk.com", "ru"] {
        if !rf.contains(required_rf) {
            issues.push(format!(
                "split_routing.rf_direct_suffixes should contain `{required_rf}`"
            ));
        }
    }
    for required_eu in [
        "music.youtube.com",
        "googlevideo.com",
        "lrclib.net",
        "github.com",
    ] {
        if !eu.contains(required_eu) {
            issues.push(format!(
                "split_routing.eu_proxy_suffixes should contain `{required_eu}`"
            ));
        }
    }
    issues
}

fn validate_radio_fallback(root: &Path) -> Vec<String> {
    let mut issues = Vec::new();
    let path = root.join("assets/radio_stations_fallback.json");
    let Ok(raw) = fs::read_to_string(&path) else {
        return vec![format!("cannot read {}", path.display())];
    };
    let value: Value = match serde_json::from_str(&raw) {
        Ok(v) => v,
        Err(err) => return vec![format!("radio_stations_fallback.json: invalid JSON: {err}")],
    };
    let Some(stations) = value.get("stations").and_then(Value::as_array) else {
        return vec!["radio_stations_fallback.json: `stations` array is missing".into()];
    };
    if stations.len() < 8 {
        issues.push(format!(
            "radio_stations_fallback.json: expected at least 8 curated stations, found {}",
            stations.len()
        ));
    }
    let mut ids = BTreeSet::new();
    let mut has_ru = false;
    let mut has_non_ru = false;
    let mut has_flac = false;
    for (idx, station) in stations.iter().enumerate() {
        let label = format!("stations[{idx}]");
        let id = station
            .get("id")
            .and_then(Value::as_str)
            .unwrap_or_default();
        if id.is_empty() {
            issues.push(format!("{label}.id is required"));
        } else if !ids.insert(id.to_string()) {
            issues.push(format!("{label}: duplicate station id `{id}`"));
        }
        if station
            .get("name")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .is_empty()
        {
            issues.push(format!("{label}.name is required"));
        }
        let url = station
            .get("stream_url")
            .and_then(Value::as_str)
            .unwrap_or_default();
        if !(url.starts_with("https://") || url.starts_with("http://")) {
            issues.push(format!("{label}.stream_url must be http(s)"));
        }
        let country = station
            .get("country_code")
            .and_then(Value::as_str)
            .unwrap_or_default();
        if country.len() != 2 || !country.chars().all(|c| c.is_ascii_uppercase()) {
            issues.push(format!(
                "{label}.country_code must be a 2-letter uppercase code"
            ));
        }
        if country == "RU" {
            has_ru = true;
        } else if !country.is_empty() {
            has_non_ru = true;
        }
        let codec = station
            .get("codec")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_ascii_uppercase();
        if !matches!(codec.as_str(), "MP3" | "AAC" | "OGG" | "OPUS" | "FLAC") {
            issues.push(format!("{label}.codec `{codec}` is not supported"));
        }
        if codec == "FLAC" {
            has_flac = true;
        }
        if !station
            .get("bitrate_kbps")
            .and_then(Value::as_u64)
            .is_some_and(|b| b > 0)
        {
            issues.push(format!("{label}.bitrate_kbps must be > 0"));
        }
        if !matches!(
            station.get("region_route").and_then(Value::as_str),
            Some("DirectRF" | "ProxyEU" | "Auto")
        ) {
            issues.push(format!(
                "{label}.region_route must be DirectRF/ProxyEU/Auto"
            ));
        }
        if !station
            .get("tags")
            .and_then(Value::as_array)
            .is_some_and(|t| !t.is_empty())
        {
            issues.push(format!("{label}.tags must be a non-empty array"));
        }
        if country == "RU"
            && station.get("region_route").and_then(Value::as_str) != Some("DirectRF")
        {
            issues.push(format!("{label}: Russian stations must use DirectRF"));
        }
        if country != "RU"
            && country.len() == 2
            && station.get("region_route").and_then(Value::as_str) != Some("ProxyEU")
        {
            issues.push(format!("{label}: non-Russian stations must use ProxyEU"));
        }
    }
    if !has_ru {
        issues.push("radio_stations_fallback.json needs at least one RU station".into());
    }
    if !has_non_ru {
        issues.push("radio_stations_fallback.json needs at least one EU/world station".into());
    }
    if !has_flac {
        issues.push("radio_stations_fallback.json needs at least one lossless FLAC station".into());
    }
    issues
}

fn timed<F: FnOnce() -> Result<String>>(name: &'static str, f: F) -> CheckResult {
    let started = Instant::now();
    match f() {
        Ok(detail) => CheckResult {
            name,
            ok: true,
            blocked: false,
            detail,
            latency_ms: started.elapsed().as_millis(),
        },
        Err(err) => CheckResult {
            name,
            ok: false,
            blocked: false,
            detail: format!("{err:#}"),
            latency_ms: started.elapsed().as_millis(),
        },
    }
}

fn check_deezer(client: &reqwest::blocking::Client) -> CheckResult {
    timed("Deezer Public API", || {
        let value: Value = client
            .get("https://api.deezer.com/search?q=daft%20punk&limit=1")
            .send()?
            .error_for_status()?
            .json()?;
        let count = value
            .get("data")
            .and_then(Value::as_array)
            .map(Vec::len)
            .unwrap_or(0);
        if count == 0 {
            bail!("empty data[]");
        }
        Ok(format!("data items: {count}"))
    })
}

fn check_itunes(client: &reqwest::blocking::Client) -> CheckResult {
    timed("iTunes Search API", || {
        let value: Value = client
            .get("https://itunes.apple.com/search?term=daft+punk&entity=song&limit=1")
            .send()?
            .error_for_status()?
            .json()?;
        let count = value
            .get("resultCount")
            .and_then(Value::as_u64)
            .unwrap_or(0);
        if count == 0 {
            bail!("resultCount=0");
        }
        Ok(format!("resultCount: {count}"))
    })
}

fn check_lrclib(client: &reqwest::blocking::Client) -> CheckResult {
    timed("LRCLIB", || {
        // `/api/get` on a curated record is small and fast; `/api/search` may stream large bodies slowly.
        let value: Value = client
            .get("https://lrclib.net/api/get?artist_name=Daft%20Punk&track_name=One%20More%20Time&album_name=Discovery&duration=320")
            .send()?
            .error_for_status()?
            .json()?;
        let track = value
            .get("trackName")
            .and_then(Value::as_str)
            .unwrap_or_default();
        if track.is_empty() {
            bail!("LRCLIB response has no trackName");
        }
        let synced = value
            .get("syncedLyrics")
            .and_then(Value::as_str)
            .is_some_and(|s| !s.is_empty());
        Ok(format!("track: {track}; syncedLyrics: {synced}"))
    })
}

fn check_radio_browser(client: &reqwest::blocking::Client) -> CheckResult {
    timed("Radio Browser DNS SRV + API", || {
        let resolver = hickory_resolver::Resolver::from_system_conf()
            .map_err(|e| anyhow::anyhow!("system resolver config: {e}"))?;
        let lookup = resolver
            .srv_lookup("_api._tcp.radio-browser.info")
            .map_err(|e| anyhow::anyhow!("SRV lookup failed: {e}"))?;
        let mut targets: Vec<String> = lookup
            .iter()
            .map(|srv| format!("{}:{}", srv.target().to_ascii(), srv.port()))
            .collect();
        targets.sort();
        targets.dedup();
        if targets.is_empty() {
            bail!("SRV returned no records");
        }
        let stats: Value = client
            .get("https://all.api.radio-browser.info/json/stats")
            .send()?
            .error_for_status()?
            .json()?;
        let stations = stats.get("stations").and_then(Value::as_u64).unwrap_or(0);
        if stations == 0 {
            bail!("Radio Browser stats reported 0 stations");
        }
        Ok(format!(
            "SRV targets: {}; stations: {stations}",
            targets.len()
        ))
    })
}

fn check_ytm(client: &reqwest::blocking::Client) -> CheckResult {
    let started = Instant::now();
    // Public web client key (not a secret).
    let url = "https://music.youtube.com/youtubei/v1/search?prettyPrint=false&key=AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8"; // audit:allow-public-key
    let body = json!({
        "context": {"client": {
            "clientName": "WEB_REMIX",
            "clientVersion": "1.20241201.01.00",
            "hl": "en",
            "gl": "US"
        }},
        "query": "Daft Punk Around The World"
    });
    let response = match client
        .post(url)
        .header("Origin", "https://music.youtube.com")
        .header("Referer", "https://music.youtube.com/")
        .json(&body)
        .send()
    {
        Ok(response) => response,
        Err(err) => {
            // YouTube Music is region-blocked in some networks; the app is designed to route it
            // through the in-app VPN. Treat transport-level unreachability as BLOCKED, not FAIL.
            return CheckResult {
                name: "YouTube Music InnerTube",
                ok: false,
                blocked: true,
                detail: format!(
                    "недоступен напрямую в текущей сети (нужен встроенный VPN): {}",
                    summarize_error(&err)
                ),
                latency_ms: started.elapsed().as_millis(),
            };
        }
    };
    let finish = |ok: bool, detail: String| CheckResult {
        name: "YouTube Music InnerTube",
        ok,
        blocked: false,
        detail,
        latency_ms: started.elapsed().as_millis(),
    };
    let status = response.status();
    if !status.is_success() {
        return finish(false, format!("HTTP {}", status.as_u16()));
    }
    let value: Value = match response.json() {
        Ok(value) => value,
        Err(err) => return finish(false, format!("invalid JSON: {}", summarize_error(&err))),
    };
    let text = value.to_string();
    let has_results = text.contains("musicResponsiveListItemRenderer")
        || text.contains("videoRenderer")
        || text.contains("musicShelfRenderer");
    if !has_results {
        return finish(false, "response contains no search renderers".into());
    }
    finish(true, "search renderers present".into())
}

const BROWSER_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36";

fn check_jiosaavn(client: &reqwest::blocking::Client) -> CheckResult {
    timed("JioSaavn Search API", || {
        let url = "https://www.jiosaavn.com/api.php?__call=search.getResults&q=daft%20punk&_format=json&_marker=0&api_version=4&ctx=web6dot0&n=1";
        let value: Value = client
            .get(url)
            .header(reqwest::header::USER_AGENT, BROWSER_UA)
            .header(reqwest::header::ACCEPT, "application/json")
            .send()?
            .error_for_status()?
            .json()?;
        let count = value
            .get("results")
            .and_then(Value::as_array)
            .map(Vec::len)
            .unwrap_or(0);
        if count == 0 {
            bail!("empty results[]");
        }
        Ok(format!("results items: {count}"))
    })
}

fn check_monochrome(client: &reqwest::blocking::Client) -> CheckResult {
    timed("Monochrome Search API", || {
        let value: Value = client
            .get("https://tracks.monochrome.st/search/tracks?q=Daft%20Punk&limit=1")
            .header(reqwest::header::USER_AGENT, BROWSER_UA)
            .header(reqwest::header::ACCEPT, "application/json")
            .send()?
            .error_for_status()?
            .json()?;
        let count = value
            .get("tracks")
            .and_then(Value::as_array)
            .map(Vec::len)
            .unwrap_or(0);
        if count == 0 {
            bail!("empty tracks[]");
        }
        Ok(format!("tracks items: {count}"))
    })
}

fn summarize_error(err: &(dyn std::error::Error + 'static)) -> String {
    let mut current: Option<&(dyn std::error::Error + 'static)> = Some(err);
    let mut parts: Vec<String> = Vec::new();
    while let Some(e) = current {
        let text = e.to_string();
        if !parts.iter().any(|p| p == &text) {
            parts.push(text);
        }
        current = e.source();
    }
    parts.join(": ")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn repository_endpoint_and_radio_validation_passes() {
        let root = Path::new(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .unwrap()
            .parent()
            .unwrap();
        assert_eq!(validate_endpoints(root), Vec::<String>::new());
        assert_eq!(validate_radio_fallback(root), Vec::<String>::new());
    }

    #[test]
    fn broken_radio_fallback_is_rejected() {
        let dir = tempfile::tempdir().unwrap();
        fs::create_dir_all(dir.path().join("assets")).unwrap();
        fs::write(
            dir.path().join("assets/radio_stations_fallback.json"),
            r#"{"schema_version":1,"stations":[{"id":"x","name":"X","stream_url":"ftp://bad","country_code":"ru","tags":[],"codec":"WMA","bitrate_kbps":0,"region_route":"Auto"}]}"#,
        )
        .unwrap();
        let issues = validate_radio_fallback(dir.path());
        assert!(issues.len() >= 5, "{issues:?}");
    }

    #[test]
    fn new_source_groups_and_audio_toggles_are_validated() {
        let dir = tempfile::tempdir().unwrap();
        let root = Path::new(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .unwrap()
            .parent()
            .unwrap();
        let raw = fs::read_to_string(root.join("config/endpoints_override.json")).unwrap();
        let mut value: Value = serde_json::from_str(&raw).unwrap();
        value["meta"]["qobuz"]["base_url"] = json!("http://www.qobuz.com");
        value["meta"]["monochrome"]["mirrors"] = json!([]);
        value["audio"]["deezer"]["enabled"] = json!("yes");
        value["audio"].as_object_mut().unwrap().remove("jiosaavn");
        fs::create_dir_all(dir.path().join("config")).unwrap();
        fs::write(
            dir.path().join("config/endpoints_override.json"),
            serde_json::to_string_pretty(&value).unwrap(),
        )
        .unwrap();
        let issues = validate_endpoints(dir.path());
        assert!(
            issues.iter().any(|i| i.contains("meta.qobuz.base_url")),
            "{issues:?}"
        );
        assert!(
            issues.iter().any(|i| i.contains("meta.monochrome.mirrors")),
            "{issues:?}"
        );
        assert!(
            issues.iter().any(|i| i.contains("audio.deezer.enabled")),
            "{issues:?}"
        );
        assert!(
            issues.iter().any(|i| i.contains("audio.jiosaavn.enabled")),
            "{issues:?}"
        );
    }

    #[test]
    fn endpoints_with_tun_listen_host_are_rejected() {
        let dir = tempfile::tempdir().unwrap();
        let root = Path::new(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .unwrap()
            .parent()
            .unwrap();
        let raw = fs::read_to_string(root.join("config/endpoints_override.json")).unwrap();
        let mutated = raw.replace(
            "\"listen_host\": \"127.0.0.1\"",
            "\"listen_host\": \"0.0.0.0\"",
        );
        assert_ne!(raw, mutated);
        fs::create_dir_all(dir.path().join("config")).unwrap();
        fs::write(dir.path().join("config/endpoints_override.json"), mutated).unwrap();
        let issues = validate_endpoints(dir.path());
        assert!(issues.iter().any(|i| i.contains("127.0.0.1")));
    }
}
