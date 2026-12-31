//! Offline benchmarks for the OmniMusic Rust core and the shared SQLite schema.
//!
//! Everything here is deterministic and network-free: synthetic libraries are generated from a
//! fixed LCG seed, so numbers are comparable between local runs and CI. The process exits with
//! status 1 when any metric exceeds its budget (defined in [`Metric::new`] call sites below).
//!
//! Run through `cargo xtask bench` (recommended) or directly:
//! `cargo run --release --manifest-path benches/Cargo.toml -- --out target/bench.json`

use std::collections::HashMap;
use std::hint::black_box;
use std::path::{Path, PathBuf};
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use clap::Parser;
use core_models::{
    now_ms, stream_cache, AudioCodec, AudioStreamResult, CanonicalTrack, PlaybackHistoryEvent,
    TasteProfile, VocalMode, VpnMode, WaveConfig, WaveMood,
};
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};

/// Synthetic library size used by wave/resolver/SQLite benchmarks.
pub const TRACKS: usize = 10_000;
/// Synthetic playback history events used by the taste and wave benchmarks.
pub const HISTORY_EVENTS: usize = 1_000;
/// Smart Replace candidate pool size.
pub const SMART_REPLACE_CANDIDATES: usize = 10_000;
/// SplitRouter::decide calls (latency reported per operation).
pub const ROUTER_CALLS: usize = 1_000_000;
/// stream_cache put/get operations.
pub const STREAM_CACHE_OPS: usize = 100_000;
/// Query iterations averaged for SQLite read metrics.
pub const SQLITE_QUERY_ITERATIONS: usize = 20;

/// Fixed seed for the synthetic LCG (keeps datasets identical across runs).
const SONG_SEED: u64 = 0x0BAD_5EED_0B1E_C0DE;

#[derive(Parser, Debug)]
#[command(
    name = "omnimusic-bench",
    version,
    about = "Offline OmniMusic performance benchmarks with CI-safe budgets"
)]
struct Cli {
    /// Write the JSON report to this path (in addition to the printed table).
    #[arg(long)]
    out: Option<PathBuf>,
    /// Print only the JSON report to stdout (no human-readable table).
    #[arg(long)]
    json: bool,
}

/// One measured metric with its budget.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Metric {
    pub id: String,
    pub label: String,
    pub value: f64,
    pub unit: String,
    pub budget: f64,
    pub passed: bool,
}

impl Metric {
    /// Creates a metric and evaluates it against a generous CI-safe budget.
    pub fn new(id: &str, label: &str, value: f64, unit: &str, budget: f64) -> Self {
        Self {
            id: id.to_string(),
            label: label.to_string(),
            value,
            unit: unit.to_string(),
            budget,
            passed: value.is_finite() && value <= budget,
        }
    }
}

/// Dataset sizes recorded alongside the measurements.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Dataset {
    pub tracks: usize,
    pub history_events: usize,
    pub smart_replace_candidates: usize,
    pub router_calls: usize,
    pub stream_cache_ops: usize,
    pub sqlite_query_iterations: usize,
}

impl Default for Dataset {
    fn default() -> Self {
        Self {
            tracks: TRACKS,
            history_events: HISTORY_EVENTS,
            smart_replace_candidates: SMART_REPLACE_CANDIDATES,
            router_calls: ROUTER_CALLS,
            stream_cache_ops: STREAM_CACHE_OPS,
            sqlite_query_iterations: SQLITE_QUERY_ITERATIONS,
        }
    }
}

/// Full benchmark report (stable JSON schema consumed by `cargo xtask bench`).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BenchReport {
    pub schema_version: u32,
    pub generated_at_ms: i64,
    pub profile: String,
    pub host_os: String,
    pub host_arch: String,
    pub cpu_threads: usize,
    pub dataset: Dataset,
    pub metrics: Vec<Metric>,
    pub passed: bool,
}

impl BenchReport {
    fn finalize(dataset: Dataset, metrics: Vec<Metric>) -> Self {
        let passed = metrics.iter().all(|m| m.passed);
        Self {
            schema_version: 1,
            generated_at_ms: SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_millis() as i64)
                .unwrap_or(0),
            profile: "release".to_string(),
            host_os: std::env::consts::OS.to_string(),
            host_arch: std::env::consts::ARCH.to_string(),
            cpu_threads: std::thread::available_parallelism()
                .map(std::num::NonZeroUsize::get)
                .unwrap_or(0),
            dataset,
            metrics,
            passed,
        }
    }
}

/// Small deterministic LCG (no external RNG dependency; identical output on every host).
struct Lcg(u64);

impl Lcg {
    fn new(seed: u64) -> Self {
        Self(seed | 1)
    }

    fn next_u32(&mut self) -> u32 {
        self.0 = self
            .0
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        (self.0 >> 32) as u32
    }

    fn range(&mut self, max: usize) -> usize {
        if max == 0 {
            0
        } else {
            (self.next_u32() as usize) % max
        }
    }
}

fn millis(duration: std::time::Duration) -> f64 {
    duration.as_secs_f64() * 1000.0
}

fn synthetic_track(id: String, index: usize) -> CanonicalTrack {
    let mut track = CanonicalTrack::new(
        format!("Neon Track {index}"),
        vec![format!("Artist {}", index % 500)],
    );
    track.id = id;
    track.album = Some(format!("Album {}", index % 1_000));
    track.duration_ms = 180_000 + (index as u64 % 60) * 1_000;
    track.is_explicit = index % 7 == 0;
    track.added_at_ms = 1_700_000_000_000 + index as i64 * 1_000;
    track
}

fn library() -> Vec<CanonicalTrack> {
    (0..TRACKS)
        .map(|i| synthetic_track(format!("trk-{i:06}"), i))
        .collect()
}

fn history_events(tracks: &[CanonicalTrack], now: i64) -> Vec<PlaybackHistoryEvent> {
    let mut rng = Lcg::new(SONG_SEED ^ 0x51);
    (0..HISTORY_EVENTS)
        .map(|i| {
            let track = &tracks[rng.range(tracks.len())];
            let completed = i % 3 != 0;
            PlaybackHistoryEvent {
                track_id: track.id.clone(),
                started_at_ms: now - (i as i64 * 60_000),
                ms_played: if completed {
                    track.duration_ms * 9 / 10
                } else {
                    5_000
                },
                completed,
                skipped_early: !completed,
                context: if i % 5 == 0 {
                    "repeat".into()
                } else {
                    "library".into()
                },
            }
        })
        .collect()
}

/// Measures taste profile updates and wave planning on the synthetic 10k library.
fn bench_wave(tracks: &[CanonicalTrack]) -> Vec<Metric> {
    let now = 1_800_000_000_000i64;
    let history = history_events(tracks, now);

    let taste_started = Instant::now();
    let mut profile = TasteProfile::default();
    for event in &history {
        let artist = event
            .track_id
            .strip_prefix("trk-")
            .and_then(|rest| rest.parse::<usize>().ok())
            .map(|idx| format!("Artist {}", idx % 500));
        wave_engine::apply_playback_event(&mut profile, event, 200_000, artist.as_deref());
    }
    let taste_ms = millis(taste_started.elapsed());
    assert!(
        !profile.weights.is_empty(),
        "synthetic history must produce taste weights"
    );

    let config = WaveConfig {
        mood: WaveMood::Energetic,
        discovery_ratio: 0.3,
        vocal_mode: VocalMode::Any,
        exclude_artists: vec!["Excluded Artist".into()],
        history_window_hours: 72,
    };
    let banned = [
        "track:trk-000042".to_string(),
        "artist:artist 7".to_string(),
        "word:karaoke".to_string(),
    ];

    let plan_started = Instant::now();
    let plan = wave_engine::generate_wave(&config, tracks, &profile, &history, &banned, now);
    let plan_ms = millis(plan_started.elapsed());
    assert_eq!(plan.tracks.len(), plan.scores.len());
    assert!(!plan.tracks.is_empty(), "wave plan must not be empty");

    vec![
        Metric::new(
            "wave_taste_1000_events_ms",
            "wave_engine taste (1k history events)",
            taste_ms,
            "ms",
            500.0,
        ),
        Metric::new(
            "wave_plan_10k_tracks_ms",
            "wave_engine generate_wave (10k tracks)",
            plan_ms,
            "ms",
            5_000.0,
        ),
    ]
}

/// Measures Smart Replace ranking over a 10k candidate pool.
fn bench_smart_replace() -> Metric {
    let mut target = synthetic_track("trk-target".into(), 42);
    target.title = "Neon Track 42".into();
    target.artists = vec!["Artist 42".into()];
    target.duration_ms = 180_000;
    target.isrc = Some("USRC17607839".into());

    let candidates: Vec<CanonicalTrack> = (0..SMART_REPLACE_CANDIDATES)
        .map(|i| {
            let mut track = synthetic_track(format!("cand-{i:06}"), i);
            if i == SMART_REPLACE_CANDIDATES - 1 {
                track.title = target.title.clone();
                track.artists = target.artists.clone();
                track.isrc = target.isrc.clone();
                track.duration_ms = target.duration_ms;
            }
            track
        })
        .collect();

    let started = Instant::now();
    let ranked = resolver::rank_smart_replace(&target, &candidates);
    let elapsed_ms = millis(started.elapsed());
    assert_eq!(
        ranked.first().map(|(t, _)| t.id.as_str()),
        Some("cand-009999"),
        "exact ISRC/title match must rank first"
    );

    Metric::new(
        "smart_replace_rank_10k_ms",
        "resolver::rank_smart_replace (10k candidates)",
        elapsed_ms,
        "ms",
        3_000.0,
    )
}

/// Measures SplitRouter::decide latency over 1,000,000 mixed RF/EU/local URLs in Auto mode.
fn bench_router() -> Metric {
    let router = network::SplitRouter::new(
        vec![
            "ru".into(),
            "yandex.ru".into(),
            "vk.com".into(),
            "promodj.com".into(),
        ],
        vec![
            "youtube.com".into(),
            "googlevideo.com".into(),
            "deezer.com".into(),
            "lrclib.net".into(),
        ],
    );
    let samples = [
        "https://music.yandex.ru/track/1",
        "https://vk.com/audio",
        "https://radiorecord.hostingradio.ru/stream",
        "https://music.youtube.com/youtubei/v1/search",
        "https://rr1---sn.googlevideo.com/watch",
        "https://api.deezer.com/search",
        "https://lrclib.net/api/search",
        "https://example.org/unknown",
        "http://127.0.0.1:8080/status",
        "http://192.168.1.20:8787/",
    ];
    let started = Instant::now();
    let mut proxy_hits = 0usize;
    for i in 0..ROUTER_CALLS {
        let decision = black_box(router.decide(samples[i % samples.len()], VpnMode::Auto));
        proxy_hits += usize::from(decision.via_proxy);
        black_box(decision.host.len());
    }
    let elapsed = started.elapsed();
    let ns_per_op = elapsed.as_nanos() as f64 / ROUTER_CALLS as f64;
    assert!(
        proxy_hits > 0,
        "router must send foreign hosts through proxy"
    );
    assert!(
        !router
            .decide("https://vk.com/audio", VpnMode::Auto)
            .via_proxy
    );

    Metric::new(
        "split_router_decide_ns_per_op",
        "network::SplitRouter::decide (1M calls)",
        ns_per_op,
        "ns/op",
        20_000.0,
    )
}

/// Measures stream_cache put/get throughput over 100,000 operations (bounded cache evictions).
fn bench_stream_cache() -> Metric {
    stream_cache::clear();
    let stream = AudioStreamResult {
        url_or_path: "https://example.invalid/audio".into(),
        codec: AudioCodec::Aac,
        container: "mp4".into(),
        bitrate_kbps: 128,
        sample_rate_hz: 48_000,
        bit_depth: None,
        replay_gain_db: None,
        source_id: "youtube".into(),
        is_lossless: false,
        expires_at_ms: None,
        sponsorblock_skip_ranges: Vec::new(),
        headers: HashMap::from([("User-Agent".to_string(), "OmniMusic/bench".to_string())]),
    };
    let started = Instant::now();
    let mut hits = 0usize;
    for i in 0..STREAM_CACHE_OPS {
        let key = format!("cache-key-{}", (i / 2) % 256);
        if i % 2 == 0 {
            stream_cache::put(key, &stream);
        } else if stream_cache::get(&key).is_some() {
            hits += 1;
        }
    }
    let elapsed_ms = millis(started.elapsed());
    stream_cache::clear();
    assert!(hits > 0, "repeated stream_cache gets must hit");

    Metric::new(
        "stream_cache_100k_ops_ms",
        "core_models stream_cache put/get (100k ops)",
        elapsed_ms,
        "ms",
        10_000.0,
    )
}

/// Loads every `NNNN_*.sql` migration from the repository's `shared/db_migrations` directory.
fn load_migrations(root: &Path) -> Result<Vec<(String, String)>, String> {
    let dir = root.join("shared").join("db_migrations");
    let mut files: Vec<PathBuf> = std::fs::read_dir(&dir)
        .map_err(|e| format!("cannot read {}: {e}", dir.display()))?
        .filter_map(Result::ok)
        .map(|entry| entry.path())
        .filter(|path| path.extension().and_then(|e| e.to_str()) == Some("sql"))
        .collect();
    files.sort();
    if files.is_empty() {
        return Err(format!("no SQL migrations found in {}", dir.display()));
    }
    files
        .into_iter()
        .map(|path| {
            let name = path
                .file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_default();
            let sql = std::fs::read_to_string(&path)
                .map_err(|e| format!("cannot read {}: {e}", path.display()))?;
            Ok((name, sql))
        })
        .collect()
}

fn apply_migrations(conn: &Connection, migrations: &[(String, String)]) -> Result<(), String> {
    conn.execute_batch(
        "PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON; PRAGMA synchronous = NORMAL;",
    )
    .map_err(|e| format!("set pragmas: {e}"))?;
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS schema_migrations (\
         version INTEGER PRIMARY KEY, name TEXT NOT NULL, applied_at_ms INTEGER NOT NULL);",
    )
    .map_err(|e| format!("schema_migrations: {e}"))?;
    for (index, (name, sql)) in migrations.iter().enumerate() {
        let version = index as i64 + 1;
        conn.execute_batch(sql)
            .map_err(|e| format!("migration {name}: {e}"))?;
        conn.execute(
            "INSERT OR REPLACE INTO schema_migrations(version, name, applied_at_ms) VALUES (?1, ?2, ?3)",
            params![version, name, now_ms()],
        )
        .map_err(|e| format!("record migration {name}: {e}"))?;
    }
    Ok(())
}

fn insert_library(conn: &Connection, tracks: &[CanonicalTrack]) -> Result<(), String> {
    conn.execute_batch("BEGIN IMMEDIATE")
        .map_err(|e| format!("begin: {e}"))?;
    {
        let mut track_stmt = conn
            .prepare(
                "INSERT INTO tracks(id, title, artists_json, artists_text, album, year, \
                 track_number, duration_ms, isrc, is_explicit, has_clean_version, cache_status, \
                 bitrate_kbps, container, codec, added_at_ms, updated_at_ms) \
                 VALUES (?1, ?2, ?3, ?4, ?5, NULL, NULL, ?6, ?7, ?8, 0, ?9, ?10, ?11, ?12, ?13, ?13) \
                 ON CONFLICT(id) DO UPDATE SET title = excluded.title, album = excluded.album, \
                 duration_ms = excluded.duration_ms, updated_at_ms = excluded.updated_at_ms",
            )
            .map_err(|e| format!("prepare track upsert: {e}"))?;
        let mut source_stmt = conn
            .prepare(
                "INSERT OR REPLACE INTO track_sources(track_id, source_id, remote_id, quality_hint) \
                 VALUES (?1, 'youtube', ?2, 'high')",
            )
            .map_err(|e| format!("prepare track_sources upsert: {e}"))?;
        let mut search_stmt = conn
            .prepare(
                "INSERT INTO track_search_cache(track_key, title, artist, updated_at_ms) \
                 VALUES (?1, ?2, ?3, ?4) \
                 ON CONFLICT(track_key) DO UPDATE SET title = excluded.title, \
                 artist = excluded.artist, updated_at_ms = excluded.updated_at_ms",
            )
            .map_err(|e| format!("prepare track_search_cache upsert: {e}"))?;
        for (i, track) in tracks.iter().enumerate() {
            let artists_json =
                serde_json::to_string(&track.artists).unwrap_or_else(|_| "[]".into());
            let artists_text = track.artists.join(" ");
            let explicit = i64::from(track.is_explicit);
            track_stmt
                .execute(params![
                    track.id,
                    track.title,
                    artists_json,
                    artists_text,
                    track.album,
                    track.duration_ms as i64,
                    format!("ISRC{i:010}"),
                    explicit,
                    "metadata",
                    320,
                    "m4a",
                    "aac",
                    track.added_at_ms,
                ])
                .map_err(|e| format!("insert track {}: {e}", track.id))?;
            source_stmt
                .execute(params![track.id, format!("vid-{i:08}")])
                .map_err(|e| format!("insert source {}: {e}", track.id))?;
            let artist = track.artists.first().cloned().unwrap_or_default();
            search_stmt
                .execute(params![
                    format!("{}|{}", artist.to_lowercase(), track.title.to_lowercase()),
                    track.title,
                    artist,
                    track.added_at_ms,
                ])
                .map_err(|e| format!("insert search cache {}: {e}", track.id))?;
        }
    }
    conn.execute_batch("COMMIT")
        .map_err(|e| format!("commit: {e}"))?;
    Ok(())
}

fn seed_taste(conn: &Connection, tracks: &[CanonicalTrack]) -> Result<(), String> {
    conn.execute_batch("BEGIN IMMEDIATE")
        .map_err(|e| format!("begin taste: {e}"))?;
    {
        let mut stmt = conn
            .prepare(
                "INSERT INTO taste_weights(entity_type, entity_key, weight, updated_at_ms) \
                 VALUES ('track', ?1, ?2, ?3)",
            )
            .map_err(|e| format!("prepare taste: {e}"))?;
        for (i, track) in tracks.iter().take(1_000).enumerate() {
            let weight = if i % 10 == 0 {
                -100.0
            } else {
                (i % 20) as f64 - 5.0
            };
            stmt.execute(params![
                format!("track:{}", track.id),
                weight,
                track.added_at_ms
            ])
            .map_err(|e| format!("insert taste: {e}"))?;
        }
    }
    conn.execute_batch("COMMIT")
        .map_err(|e| format!("commit taste: {e}"))?;
    Ok(())
}

fn query_recent_page(conn: &Connection) -> Result<usize, String> {
    let mut stmt = conn
        .prepare(
            "SELECT id, title, artists_json, artists_text, album, duration_ms, added_at_ms \
             FROM tracks ORDER BY added_at_ms DESC LIMIT 500",
        )
        .map_err(|e| format!("prepare recent: {e}"))?;
    let rows = stmt
        .query_map([], |row| {
            let _id: String = row.get(0)?;
            let _title: String = row.get(1)?;
            let _artists_json: String = row.get(2)?;
            let _artists_text: String = row.get(3)?;
            let _album: Option<String> = row.get(4)?;
            let _duration: i64 = row.get(5)?;
            let _added: i64 = row.get(6)?;
            Ok(())
        })
        .map_err(|e| format!("query recent: {e}"))?;
    let mut count = 0usize;
    for row in rows {
        row.map_err(|e| format!("read recent row: {e}"))?;
        count += 1;
    }
    Ok(count)
}

fn query_fts(conn: &Connection) -> Result<usize, String> {
    let mut stmt = conn
        .prepare(
            "SELECT t.id, t.title, t.artists_text, t.album FROM tracks t \
             JOIN tracks_fts f ON f.rowid = t.rowid \
             WHERE tracks_fts MATCH ?1 \
             ORDER BY t.added_at_ms DESC LIMIT 100",
        )
        .map_err(|e| format!("prepare fts: {e}"))?;
    let rows = stmt
        .query_map(params!["\"Neon Track 4242\""], |row| {
            let _id: String = row.get(0)?;
            let _title: String = row.get(1)?;
            let _artists: String = row.get(2)?;
            let _album: Option<String> = row.get(3)?;
            Ok(())
        })
        .map_err(|e| format!("query fts: {e}"))?;
    let mut count = 0usize;
    for row in rows {
        row.map_err(|e| format!("read fts row: {e}"))?;
        count += 1;
    }
    Ok(count)
}

fn query_wave_candidates(conn: &Connection) -> Result<usize, String> {
    let mut stmt = conn
        .prepare(
            "SELECT t.id, t.title, t.album, COALESCE(w.weight, 0.0) AS taste \
             FROM tracks t \
             LEFT JOIN taste_weights w \
               ON w.entity_type = 'track' AND w.entity_key = ('track:' || t.id) \
             ORDER BY t.added_at_ms DESC LIMIT 2000",
        )
        .map_err(|e| format!("prepare wave: {e}"))?;
    let rows = stmt
        .query_map([], |row| {
            let _id: String = row.get(0)?;
            let _title: String = row.get(1)?;
            let _album: Option<String> = row.get(2)?;
            let _taste: f64 = row.get(3)?;
            Ok(())
        })
        .map_err(|e| format!("query wave: {e}"))?;
    let mut count = 0usize;
    for row in rows {
        row.map_err(|e| format!("read wave row: {e}"))?;
        count += 1;
    }
    Ok(count)
}

/// Measures SQLite migrations, 10k upsert, paginated recent query, FTS5 and wave candidate query.
fn bench_sqlite(root: &Path, tracks: &[CanonicalTrack]) -> Result<Vec<Metric>, String> {
    let migrations = load_migrations(root)?;
    let temp = tempfile::tempdir().map_err(|e| format!("tempdir: {e}"))?;
    let db_path = temp.path().join("bench.sqlite");

    let migrate_started = Instant::now();
    let conn = Connection::open(&db_path).map_err(|e| format!("open sqlite: {e}"))?;
    apply_migrations(&conn, &migrations)?;
    let migrate_ms = millis(migrate_started.elapsed());

    let insert_started = Instant::now();
    insert_library(&conn, tracks)?;
    let insert_ms = millis(insert_started.elapsed());

    let count: i64 = conn
        .query_row("SELECT COUNT(*) FROM tracks", [], |row| row.get(0))
        .map_err(|e| format!("count tracks: {e}"))?;
    if count as usize != tracks.len() {
        return Err(format!(
            "expected {} tracks after upsert, found {count}",
            tracks.len()
        ));
    }
    seed_taste(&conn, tracks)?;

    // Warm the page cache once so timings measure steady-state query execution.
    let _ = query_recent_page(&conn)?;
    let _ = query_fts(&conn)?;
    let _ = query_wave_candidates(&conn)?;

    let mut recent_total = 0.0;
    for _ in 0..SQLITE_QUERY_ITERATIONS {
        let started = Instant::now();
        let rows = query_recent_page(&conn)?;
        recent_total += millis(started.elapsed());
        if rows != 500 {
            return Err(format!("recent page expected 500 rows, got {rows}"));
        }
    }

    let mut fts_total = 0.0;
    for _ in 0..SQLITE_QUERY_ITERATIONS {
        let started = Instant::now();
        let rows = query_fts(&conn)?;
        fts_total += millis(started.elapsed());
        if rows == 0 {
            return Err("FTS5 search returned no rows for the synthetic title".into());
        }
    }

    let mut wave_total = 0.0;
    for _ in 0..SQLITE_QUERY_ITERATIONS {
        let started = Instant::now();
        let rows = query_wave_candidates(&conn)?;
        wave_total += millis(started.elapsed());
        if rows != 2_000 {
            return Err(format!(
                "wave candidate query expected 2000 rows, got {rows}"
            ));
        }
    }

    Ok(vec![
        Metric::new(
            "sqlite_migrate_fresh_db_ms",
            "SQLite apply shared migrations (fresh DB)",
            migrate_ms,
            "ms",
            10_000.0,
        ),
        Metric::new(
            "sqlite_upsert_10k_tracks_ms",
            "SQLite upsert 10k tracks + sources + search cache",
            insert_ms,
            "ms",
            30_000.0,
        ),
        Metric::new(
            "sqlite_recent_page_ms",
            "SQLite recent tracks page (limit 500)",
            recent_total / SQLITE_QUERY_ITERATIONS as f64,
            "ms",
            500.0,
        ),
        Metric::new(
            "sqlite_fts_search_ms",
            "SQLite FTS5 search (tracks_fts join, limit 100)",
            fts_total / SQLITE_QUERY_ITERATIONS as f64,
            "ms",
            500.0,
        ),
        Metric::new(
            "sqlite_wave_candidates_ms",
            "SQLite wave candidate query (limit 2000 + taste join)",
            wave_total / SQLITE_QUERY_ITERATIONS as f64,
            "ms",
            1_000.0,
        ),
    ])
}

fn print_table(report: &BenchReport) {
    let label_width = report
        .metrics
        .iter()
        .map(|m| m.label.chars().count())
        .max()
        .unwrap_or(10)
        .max(40);
    println!(
        "OmniMusic benchmarks ({}): {} {} / {} threads",
        report.profile, report.host_os, report.host_arch, report.cpu_threads
    );
    let header_metric = "metric";
    let header_value = "value";
    let header_unit = "unit";
    let header_budget = "budget";
    let header_status = "status";
    println!(
        "{:<label_width$}  {:>14}  {:>7}  {:>14}  {header_status}",
        header_metric, header_value, header_unit, header_budget
    );
    println!("{}", "-".repeat(label_width + 52));
    for metric in &report.metrics {
        let status = if metric.passed { "ok" } else { "OVER BUDGET" };
        println!(
            "{:<label_width$}  {:>14.3}  {:>7}  {:>14.3}  {}",
            metric.label, metric.value, metric.unit, metric.budget, status
        );
    }
    let passed = report.metrics.iter().filter(|m| m.passed).count();
    println!(
        "Overall: {} ({}/{} metrics within budget)",
        if report.passed { "PASS" } else { "FAIL" },
        passed,
        report.metrics.len()
    );
}

fn main() {
    let cli = Cli::parse();
    // The benches crate lives at `<repo>/benches`; the repository root is its parent.
    let root = Path::new(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or_else(|| PathBuf::from("."));

    let tracks = library();
    let mut metrics = bench_wave(&tracks);
    metrics.push(bench_smart_replace());
    metrics.push(bench_router());
    metrics.push(bench_stream_cache());
    match bench_sqlite(&root, &tracks) {
        Ok(sqlite_metrics) => metrics.extend(sqlite_metrics),
        Err(err) => {
            eprintln!("omnimusic-bench: SQLite benchmark failed: {err}");
            std::process::exit(2);
        }
    }

    let report = BenchReport::finalize(Dataset::default(), metrics);

    if let Some(out) = &cli.out {
        if let Some(parent) = out.parent() {
            if !parent.as_os_str().is_empty() {
                if let Err(err) = std::fs::create_dir_all(parent) {
                    eprintln!("omnimusic-bench: cannot create {}: {err}", parent.display());
                    std::process::exit(2);
                }
            }
        }
        match serde_json::to_string_pretty(&report) {
            Ok(json) => {
                if let Err(err) = std::fs::write(out, format!("{json}\n")) {
                    eprintln!("omnimusic-bench: cannot write {}: {err}", out.display());
                    std::process::exit(2);
                }
            }
            Err(err) => {
                eprintln!("omnimusic-bench: serialize report: {err}");
                std::process::exit(2);
            }
        }
    }

    if cli.json {
        match serde_json::to_string_pretty(&report) {
            Ok(json) => println!("{json}"),
            Err(err) => {
                eprintln!("omnimusic-bench: serialize report: {err}");
                std::process::exit(2);
            }
        }
    } else {
        print_table(&report);
        if let Some(out) = &cli.out {
            println!("JSON report: {}", out.display());
        }
    }

    if !report.passed {
        for metric in report.metrics.iter().filter(|m| !m.passed) {
            eprintln!(
                "omnimusic-bench: budget exceeded for {}: {:.3} {} > {:.3} {}",
                metric.id, metric.value, metric.unit, metric.budget, metric.unit
            );
        }
        std::process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_root() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .expect("benches crate is under the repo root")
            .to_path_buf()
    }

    #[test]
    fn synthetic_library_is_deterministic_and_unique() {
        let a = library();
        let b = library();
        assert_eq!(a.len(), TRACKS);
        assert_eq!(a[0].id, "trk-000000");
        assert_eq!(a[TRACKS - 1].id, format!("trk-{:06}", TRACKS - 1));
        assert_eq!(a[42].title, b[42].title);
        assert_eq!(a[42].album, b[42].album);
        let unique: std::collections::BTreeSet<&str> = a.iter().map(|t| t.id.as_str()).collect();
        assert_eq!(unique.len(), TRACKS);
    }

    #[test]
    fn lcg_matches_every_call_and_stays_in_range() {
        let mut rng = Lcg::new(42);
        let mut seen = Vec::new();
        for _ in 0..100 {
            let value = rng.range(10);
            assert!(value < 10);
            seen.push(value);
        }
        assert!(seen.iter().any(|v| *v != seen[0]), "LCG must vary");
        assert_eq!(Lcg::new(42).range(7), Lcg::new(42).range(7));
        assert_eq!(Lcg::new(42).range(0), 0);
    }

    #[test]
    fn metric_flags_budget_violations() {
        let ok = Metric::new("ok", "ok", 1.0, "ms", 2.0);
        assert!(ok.passed);
        let over = Metric::new("over", "over", 2.5, "ms", 2.0);
        assert!(!over.passed);
        let nan = Metric::new("nan", "nan", f64::NAN, "ms", 2.0);
        assert!(!nan.passed);
        let report = BenchReport::finalize(Dataset::default(), vec![ok, over]);
        assert!(!report.passed);
        assert_eq!(report.schema_version, 1);
    }

    #[test]
    fn report_roundtrips_through_json() {
        let report = BenchReport::finalize(
            Dataset::default(),
            vec![Metric::new("m", "metric", 1.5, "ms", 2.0)],
        );
        let json = serde_json::to_string(&report).expect("serialize");
        let decoded: BenchReport = serde_json::from_str(&json).expect("deserialize");
        assert_eq!(decoded.metrics, report.metrics);
        assert_eq!(decoded.dataset, Dataset::default());
        assert!(decoded.passed);
        assert!(!decoded.host_os.is_empty());
    }

    #[test]
    fn migrations_load_in_ascending_order_and_apply_to_fresh_db() {
        let migrations = load_migrations(&test_root()).expect("migrations");
        assert!(migrations.len() >= 5);
        let names: Vec<&str> = migrations.iter().map(|(n, _)| n.as_str()).collect();
        let mut sorted = names.clone();
        sorted.sort();
        assert_eq!(names, sorted);
        assert_eq!(names[0], "0001_initial.sql");

        let temp = tempfile::tempdir().expect("tempdir");
        let conn = Connection::open(temp.path().join("m.sqlite")).expect("open");
        apply_migrations(&conn, &migrations).expect("apply");
        let tables: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM sqlite_master WHERE type IN ('table', 'index', 'trigger')",
                [],
                |row| row.get(0),
            )
            .expect("count schema");
        assert!(tables > 20, "schema objects must be created");
    }

    #[test]
    fn sqlite_queries_return_expected_rows_on_small_dataset() {
        let migrations = load_migrations(&test_root()).expect("migrations");
        let temp = tempfile::tempdir().expect("tempdir");
        let conn = Connection::open(temp.path().join("small.sqlite")).expect("open");
        apply_migrations(&conn, &migrations).expect("apply");
        let tracks = library();
        insert_library(&conn, &tracks).expect("insert");
        seed_taste(&conn, &tracks).expect("taste");
        assert_eq!(query_recent_page(&conn).expect("recent"), 500);
        assert_eq!(query_fts(&conn).expect("fts"), 1);
        assert_eq!(query_wave_candidates(&conn).expect("wave"), 2_000);
    }
}
