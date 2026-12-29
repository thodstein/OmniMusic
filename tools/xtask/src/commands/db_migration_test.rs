use std::collections::BTreeSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::Duration;

use anyhow::{bail, Context, Result};
use clap::Args;
use regex::Regex;
use rusqlite::{params, Connection};

#[derive(Args, Debug)]
pub struct DbMigrationTestArgs {
    /// Print SQL statements that are executed (debugging aid).
    #[arg(long)]
    pub verbose: bool,
}

#[derive(Debug, Clone)]
pub struct MigrationFile {
    pub version: u32,
    pub name: String,
    pub sql: String,
}

#[derive(Debug, Default)]
pub struct MigrationSummary {
    pub migrations: usize,
    pub snapshots: usize,
    pub issues: Vec<String>,
}

pub fn run(root: &Path, args: DbMigrationTestArgs) -> Result<()> {
    let summary = run_checks(root, args.verbose)?;
    println!(
        "db-migration-test: {} migration(s), {} snapshot(s), {} issue(s)",
        summary.migrations,
        summary.snapshots,
        summary.issues.len()
    );
    if !summary.issues.is_empty() {
        for issue in &summary.issues {
            eprintln!("  FAIL {issue}");
        }
        bail!(
            "database migration checks failed ({} issue(s))",
            summary.issues.len()
        );
    }
    println!("db-migration-test: OK");
    Ok(())
}

pub fn run_checks(root: &Path, verbose: bool) -> Result<MigrationSummary> {
    let mut summary = MigrationSummary::default();
    let dir = root.join("shared/db_migrations");
    let migrations = load_migrations(&dir, &mut summary.issues)?;
    summary.migrations = migrations.len();
    if migrations.is_empty() {
        summary
            .issues
            .push("no migrations found in shared/db_migrations".into());
        return Ok(summary);
    }

    for m in &migrations {
        for issue in destructive_sql_issues(&m.name, &m.sql) {
            summary.issues.push(issue);
        }
    }

    // Fresh database.
    let temp = tempfile::tempdir().context("create temp dir")?;
    let fresh = temp.path().join("fresh.sqlite");
    if let Err(err) = apply_and_verify(&fresh, None, &migrations, verbose) {
        summary.issues.push(format!("fresh database: {err:#}"));
    }

    // Old snapshots (v0, v1, ...).
    let snapshots_dir = dir.join("test_snapshots");
    let mut snapshots: Vec<PathBuf> = fs::read_dir(&snapshots_dir)
        .map(|it| {
            it.flatten()
                .map(|e| e.path())
                .filter(|p| p.extension().and_then(|e| e.to_str()) == Some("sql"))
                .collect()
        })
        .unwrap_or_default();
    snapshots.sort();
    for snapshot in snapshots {
        summary.snapshots += 1;
        let name = snapshot
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_default();
        let sql = fs::read_to_string(&snapshot)?;
        let db_path = temp
            .path()
            .join(format!("snapshot-{}.sqlite", summary.snapshots));
        if let Err(err) = apply_and_verify(&db_path, Some(&sql), &migrations, verbose) {
            summary.issues.push(format!("snapshot {name}: {err:#}"));
        }
    }
    Ok(summary)
}

pub fn load_migrations(dir: &Path, issues: &mut Vec<String>) -> Result<Vec<MigrationFile>> {
    let mut files: Vec<PathBuf> = fs::read_dir(dir)
        .with_context(|| format!("cannot read {}", dir.display()))?
        .flatten()
        .map(|e| e.path())
        .filter(|p| p.extension().and_then(|e| e.to_str()) == Some("sql"))
        .collect();
    files.sort();
    let name_re = Regex::new(r"^(\d{4})_([a-z0-9_]+)\.sql$").unwrap();
    let mut migrations = Vec::new();
    for (idx, path) in files.iter().enumerate() {
        let file_name = path
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_default();
        let Some(cap) = name_re.captures(&file_name) else {
            issues.push(format!(
                "migration file name must match NNNN_snake_case.sql: {file_name}"
            ));
            continue;
        };
        let version: u32 = cap[1].parse().unwrap_or(0);
        let expected = idx as u32 + 1;
        if version != expected {
            issues.push(format!(
                "migration version gap: {file_name} is version {version}, expected {expected:04}"
            ));
        }
        let sql = fs::read_to_string(path)?;
        migrations.push(MigrationFile {
            version,
            name: file_name,
            sql,
        });
    }
    Ok(migrations)
}

/// Rejects destructive statements inside a migration file.
pub fn destructive_sql_issues(name: &str, sql: &str) -> Vec<String> {
    let mut issues = Vec::new();
    // Strip line comments before splitting statements.
    let cleaned: String = sql
        .lines()
        .map(|line| line.split("--").next().unwrap_or(""))
        .collect::<Vec<_>>()
        .join("\n");
    for (idx, raw_stmt) in cleaned.split(';').enumerate() {
        let stmt = raw_stmt.trim();
        if stmt.is_empty() {
            continue;
        }
        let upper = stmt
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ")
            .to_ascii_uppercase();
        let forbidden = upper.starts_with("DROP TABLE")
            || upper.starts_with("TRUNCATE")
            || (upper.starts_with("DELETE FROM") && !upper.contains(" WHERE "))
            || (upper.starts_with("ALTER TABLE") && upper.contains(" DROP COLUMN"));
        if forbidden {
            issues.push(format!(
                "{name}: statement {} is destructive and forbidden in shared migrations: {}",
                idx + 1,
                stmt.chars().take(80).collect::<String>()
            ));
        }
    }
    issues
}

fn apply_and_verify(
    db_path: &Path,
    snapshot_sql: Option<&str>,
    migrations: &[MigrationFile],
    verbose: bool,
) -> Result<()> {
    if db_path.exists() {
        fs::remove_file(db_path)?;
    }
    {
        let conn = Connection::open(db_path)?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.pragma_update(None, "foreign_keys", "ON")?;
        if let Some(sql) = snapshot_sql {
            conn.execute_batch(sql)
                .context("applying old schema snapshot")?;
        }
    }

    // Back up the pre-migration database before applying anything (Local Crash Guard rule).
    let backup_path = db_path.with_extension("pre-migration.backup.sqlite");
    fs::copy(db_path, &backup_path).context("backup before migration")?;
    {
        let backup = Connection::open(&backup_path).context("open backup")?;
        let check: String = backup.query_row("PRAGMA integrity_check", [], |r| r.get(0))?;
        if check != "ok" {
            bail!("pre-migration backup failed integrity_check: {check}");
        }
    }

    let mut conn = Connection::open(db_path)?;
    conn.pragma_update(None, "journal_mode", "WAL")?;
    conn.pragma_update(None, "foreign_keys", "ON")?;
    let mut applied_versions = Vec::new();
    {
        let user_version: i64 = conn.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        for m in migrations {
            if (m.version as i64) <= user_version {
                continue;
            }
            if verbose {
                println!("apply {} ({} bytes)", m.name, m.sql.len());
            }
            let tx = conn.transaction()?;
            tx.execute_batch(&m.sql)
                .with_context(|| format!("applying {}", m.name))?;
            let table_exists: bool = tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='schema_migrations')",
                [],
                |r| r.get(0),
            )?;
            if table_exists {
                tx.execute(
                    "INSERT OR REPLACE INTO schema_migrations(version, name, applied_at_ms) VALUES (?1, ?2, ?3)",
                    params![m.version as i64, m.name, now_ms()],
                )?;
            }
            tx.pragma_update(None, "user_version", m.version as i64)?;
            tx.commit()?;
            applied_versions.push(m.version);
        }
    }

    // Post-migration invariants.
    let integrity: String = conn.query_row("PRAGMA integrity_check", [], |r| r.get(0))?;
    if integrity != "ok" {
        bail!("integrity_check failed: {integrity}");
    }
    let fk_issues: i64 =
        conn.query_row("SELECT COUNT(*) FROM pragma_foreign_key_check", [], |r| {
            r.get(0)
        })?;
    if fk_issues != 0 {
        bail!("foreign_key_check reported {fk_issues} violation(s)");
    }
    let journal: String = conn.query_row("PRAGMA journal_mode", [], |r| r.get(0))?;
    if !journal.eq_ignore_ascii_case("wal") {
        bail!("database is not in WAL mode: {journal}");
    }
    let user_version: i64 = conn.query_row("PRAGMA user_version", [], |r| r.get(0))?;
    let expected_version = migrations
        .iter()
        .map(|m| m.version as i64)
        .max()
        .unwrap_or(0);
    if user_version != expected_version {
        bail!("user_version is {user_version}, expected {expected_version}");
    }

    let expected_tables = [
        "schema_migrations",
        "tracks",
        "track_sources",
        "playlists",
        "playlist_tracks",
        "favorites",
        "play_history",
        "taste_weights",
        "eq_presets",
        "radio_stations",
        "settings",
        "offline_action_queue",
        "tracks_fts",
        "lyrics_cache",
        "lyrics_translations",
        "taste_time_weights",
        "ban_list",
        "tracked_artists",
        "release_radar",
        "playback_positions",
        "track_chapters",
        "downloads",
        "radio_history",
        "radio_recordings",
        "now_playing_log",
        "sync_documents",
        "sync_peers",
        "chords_cache",
        "alarms",
        "output_dsp_profiles",
        "auto_eq_cache",
        "import_jobs",
        "track_features",
        "podcast_subscriptions",
        "podcast_episode_state",
    ];
    let mut actual_tables = BTreeSet::new();
    {
        let mut stmt = conn.prepare("SELECT name FROM sqlite_master WHERE type='table'")?;
        for row in stmt.query_map([], |r| r.get::<_, String>(0))? {
            actual_tables.insert(row?);
        }
    }
    for table in expected_tables {
        if !actual_tables.contains(table) {
            bail!("expected table `{table}` is missing after migrations");
        }
    }

    // tracks must not have a stream_url column.
    {
        let mut stmt = conn.prepare("PRAGMA table_info(tracks)")?;
        let columns: Vec<String> = stmt
            .query_map([], |r| r.get::<_, String>(1))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        if columns.iter().any(|c| c == "stream_url") {
            bail!("tracks table must not contain a stream_url column");
        }
    }

    // FTS5 triggers and track_sources URL CHECK.
    conn.execute(
        "INSERT INTO tracks(id, title, artists_json, artists_text, album, added_at_ms, updated_at_ms)
         VALUES ('t1', 'Around The World', '[\"Daft Punk\"]', 'Daft Punk', 'Homework', 1, 1)",
        [],
    )?;
    let fts_hits: i64 = conn.query_row(
        "SELECT COUNT(*) FROM tracks_fts WHERE tracks_fts MATCH 'daft'",
        [],
        |r| r.get(0),
    )?;
    if fts_hits != 1 {
        bail!("FTS5 trigger did not index the inserted track (hits={fts_hits})");
    }
    conn.execute(
        "INSERT INTO track_sources(track_id, source_id, remote_id) VALUES ('t1', 'youtube', 'K0HSD_i2DvA')",
        [],
    )?;
    let url_hint = conn.execute(
        "INSERT INTO track_sources(track_id, source_id, remote_id) VALUES ('t1', 'bad', 'https://example.org/stream.mp3')",
        [],
    );
    if url_hint.is_ok() {
        bail!("track_sources.remote_id accepted a URL; CHECK constraint is missing");
    }
    conn.execute(
        "INSERT INTO radio_stations(id, name, stream_url, country_code, created_at_ms, updated_at_ms)
         VALUES ('ru-test', 'Test Radio', 'https://example.org/radio.aac', 'RU', 1, 1)",
        [],
    )?;
    conn.execute(
        "UPDATE tracks SET title = 'Veridis Quo', artists_text = 'Daft Punk' WHERE id = 't1'",
        [],
    )?;
    let fts_after_update: i64 = conn.query_row(
        "SELECT COUNT(*) FROM tracks_fts WHERE tracks_fts MATCH 'veridis'",
        [],
        |r| r.get(0),
    )?;
    if fts_after_update != 1 {
        bail!("FTS5 update trigger did not re-index the track");
    }
    conn.execute("DELETE FROM tracks WHERE id = 't1'", [])?;
    let fts_after_delete: i64 = conn.query_row(
        "SELECT COUNT(*) FROM tracks_fts WHERE tracks_fts MATCH 'veridis'",
        [],
        |r| r.get(0),
    )?;
    if fts_after_delete != 0 {
        bail!("FTS5 delete trigger did not remove the deleted track");
    }
    let _ = applied_versions;
    Ok(())
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

// Keep Duration imported for future rusqlite busy-timeout configuration.
#[allow(dead_code)]
fn _busy_timeout(conn: &Connection) {
    let _ = conn.busy_timeout(Duration::from_secs(5));
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn destructive_statements_are_rejected() {
        assert!(destructive_sql_issues("x.sql", "CREATE TABLE a (id TEXT);").is_empty());
        assert!(destructive_sql_issues("x.sql", "DELETE FROM tracks WHERE id='1';").is_empty());
        assert_eq!(
            destructive_sql_issues("x.sql", "DROP TABLE tracks;").len(),
            1
        );
        assert_eq!(
            destructive_sql_issues("x.sql", "DELETE FROM tracks;").len(),
            1
        );
        assert_eq!(
            destructive_sql_issues("x.sql", "ALTER TABLE tracks DROP COLUMN title;").len(),
            1
        );
        assert_eq!(destructive_sql_issues("x.sql", "TRUNCATE tracks;").len(), 1);
    }

    #[test]
    fn repository_migrations_pass_all_checks() {
        let root = Path::new(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .unwrap()
            .parent()
            .unwrap();
        let summary = run_checks(root, false).unwrap();
        assert!(summary.issues.is_empty(), "{:?}", summary.issues);
        assert!(summary.migrations >= 1);
        assert!(summary.snapshots >= 1);
    }
}
