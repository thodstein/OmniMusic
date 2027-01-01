//! OmniMusic build & verification CLI. Pure Rust, no Python.

mod audits;
mod commands;
mod support;

use std::path::PathBuf;

use clap::{Parser, Subcommand};

#[derive(Parser, Debug)]
#[command(
    name = "xtask",
    version,
    about = "OmniMusic automation CLI (no Python)"
)]
struct Cli {
    /// Repository root (defaults to auto-detected workspace root).
    #[arg(long, global = true)]
    root: Option<PathBuf>,

    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand, Debug)]
enum Commands {
    /// Regenerate flutter_rust_bridge, UniFFI bindings and drift code; sync shared assets.
    Codegen(commands::codegen::CodegenArgs),
    /// Full quality gate: audits + fmt + clippy + cargo test + flutter analyze/test + migrations.
    CheckAll(commands::check_all::CheckAllArgs),
    /// Live smoke of open sources + local validation of endpoints and radio fallback assets.
    HealthSmoke(commands::health_smoke::HealthSmokeArgs),
    /// Live playback smoke: search -> resolve -> download the first audio bytes of YTM, the
    /// cascade and a radio stream.
    PlaybackSmoke(commands::playback_smoke::PlaybackSmokeArgs),
    /// Scan Android manifests/Gradle files for unauthorized Google Play Services dependencies.
    GmsAudit(commands::gms_audit::GmsAuditArgs),
    /// Build release artifacts (Android arm64-v8a APK + Windows portable ZIP), SHA-256 and latest.json.
    BuildRelease(commands::build_release::BuildReleaseArgs),
    /// Validate and run shared SQLite migrations on fresh databases and old snapshots.
    DbMigrationTest(commands::db_migration_test::DbMigrationTestArgs),
    /// Check APK ABI set/size and Windows artifact contents.
    ApkSizeCheck(commands::apk_size_check::ApkSizeCheckArgs),
    /// Run offline benchmarks (10k wave/resolver/SQLite/stream_cache/router) with CI-safe budgets.
    Bench(commands::bench::BenchArgs),
    /// Validate Flutter ARB catalogs (ru/en parity, placeholders) and embed English into Dart.
    L10n(commands::l10n::L10nArgs),
}

fn main() {
    let cli = Cli::parse();
    let root = match support::resolve_root(cli.root.as_deref()) {
        Ok(root) => root,
        Err(err) => {
            eprintln!("xtask: cannot resolve repository root: {err:#}");
            std::process::exit(1);
        }
    };
    let result = match cli.command {
        Commands::Codegen(args) => commands::codegen::run(&root, args),
        Commands::CheckAll(args) => commands::check_all::run(&root, args),
        Commands::HealthSmoke(args) => commands::health_smoke::run(&root, args),
        Commands::PlaybackSmoke(args) => commands::playback_smoke::run(&root, args),
        Commands::GmsAudit(args) => commands::gms_audit::run(&root, args),
        Commands::BuildRelease(args) => commands::build_release::run(&root, args),
        Commands::DbMigrationTest(args) => commands::db_migration_test::run(&root, args),
        Commands::ApkSizeCheck(args) => commands::apk_size_check::run(&root, args),
        Commands::Bench(args) => commands::bench::run(&root, args),
        Commands::L10n(args) => commands::l10n::run(&root, args),
    };
    match result {
        Ok(()) => {}
        Err(err) => {
            eprintln!("\nxtask FAILED: {err:#}");
            std::process::exit(1);
        }
    }
}
