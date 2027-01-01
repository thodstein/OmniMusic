use std::path::Path;
use std::time::Instant;

use anyhow::{bail, Result};
use clap::Args;

use crate::audits;
use crate::commands::db_migration_test;
use crate::commands::health_smoke::{self, HealthSmokeArgs};
use crate::support::run_tool;

#[derive(Args, Debug)]
pub struct CheckAllArgs {}

struct StepOutcome {
    name: &'static str,
    ok: bool,
    duration_ms: u128,
}

pub fn run(root: &Path, _args: CheckAllArgs) -> Result<()> {
    let mut outcomes: Vec<StepOutcome> = Vec::new();

    println!("== OmniMusic check-all ==");
    println!("root: {}", root.display());
    println!("Note: live network checks are intentionally NOT part of check-all; run `cargo xtask health-smoke` separately.\n");

    macro_rules! step {
        ($name:expr, $body:expr) => {{
            let started = Instant::now();
            print!("[step] {:<32} ... ", $name);
            use std::io::Write;
            let _ = std::io::stdout().flush();
            let result: Result<()> = ($body)();
            let duration_ms = started.elapsed().as_millis();
            match result {
                Ok(()) => {
                    println!("OK ({duration_ms} ms)");
                    outcomes.push(StepOutcome {
                        name: $name,
                        ok: true,
                        duration_ms,
                    });
                }
                Err(err) => {
                    println!("FAIL ({duration_ms} ms)");
                    eprintln!("      {err:#}");
                    outcomes.push(StepOutcome {
                        name: $name,
                        ok: false,
                        duration_ms,
                    });
                }
            }
        }};
    }

    step!("audit:no-python", || {
        let issues = audits::audit_no_python(root);
        fail_on_issues(&issues, "Python usage found")
    });
    step!("audit:secrets", || {
        let issues = audits::audit_secrets(root);
        fail_on_issues(&issues, "possible hardcoded secrets found")
    });
    step!("audit:skills", || {
        let issues = audits::audit_skills(root);
        fail_on_issues(&issues, "agent skill contract failed")
    });
    step!("audit:url-policy", || {
        let issues = audits::audit_url_policy(root);
        fail_on_issues(&issues, "URL / canonical catalog policy violated")
    });
    step!("audit:structure", || {
        let issues = audits::audit_structure(root);
        fail_on_issues(&issues, "repository structure is incomplete")
    });
    step!("audit:gms-free", || {
        let issues = audits::audit_gms(root);
        fail_on_issues(
            &issues,
            "forbidden Google Play Services / Firebase reference",
        )
    });
    step!("audit:empty-catch", || {
        let issues = audits::audit_empty_catch(root);
        fail_on_issues(&issues, "empty catch blocks found")
    });
    step!("db:migrations", || {
        let summary = db_migration_test::run_checks(root, false)?;
        fail_on_issues(&summary.issues, "database migration checks failed")
    });
    step!("l10n:catalogs", || { crate::commands::l10n::check(root) });
    step!("validate:health-assets", || {
        health_smoke::run(
            root,
            HealthSmokeArgs {
                skip_live: true,
                timeout: 12,
            },
        )
    });

    step!("rust:fmt (xtask)", || {
        run_tool("cargo", &["fmt", "--all", "--", "--check"], root)
    });
    step!("rust:fmt (rust_core)", || {
        let manifest = manifest_str(&root.join("rust_core/Cargo.toml"));
        run_tool(
            "cargo",
            &[
                "fmt",
                "--manifest-path",
                &manifest,
                "--all",
                "--",
                "--check",
            ],
            root,
        )
    });
    step!("rust:clippy (xtask)", || {
        run_tool(
            "cargo",
            &["clippy", "--all-targets", "--", "-D", "warnings"],
            root,
        )
    });
    step!("rust:clippy (rust_core)", || {
        let manifest = manifest_str(&root.join("rust_core/Cargo.toml"));
        run_tool(
            "cargo",
            &[
                "clippy",
                "--manifest-path",
                &manifest,
                "--workspace",
                "--all-targets",
                "--",
                "-D",
                "warnings",
            ],
            root,
        )
    });
    step!("rust:test (xtask)", || {
        run_tool("cargo", &["test", "--quiet"], root)
    });
    step!("rust:test (rust_core)", || {
        let manifest = manifest_str(&root.join("rust_core/Cargo.toml"));
        run_tool(
            "cargo",
            &[
                "test",
                "--manifest-path",
                &manifest,
                "--workspace",
                "--quiet",
            ],
            root,
        )
    });
    step!("rust:fmt (sync_server)", || {
        let manifest = manifest_str(&root.join("sync_server/Cargo.toml"));
        run_tool(
            "cargo",
            &[
                "fmt",
                "--manifest-path",
                &manifest,
                "--all",
                "--",
                "--check",
            ],
            root,
        )
    });
    step!("rust:clippy (sync_server)", || {
        let manifest = manifest_str(&root.join("sync_server/Cargo.toml"));
        run_tool(
            "cargo",
            &[
                "clippy",
                "--manifest-path",
                &manifest,
                "--all-targets",
                "--",
                "-D",
                "warnings",
            ],
            root,
        )
    });
    step!("rust:test (sync_server)", || {
        let manifest = manifest_str(&root.join("sync_server/Cargo.toml"));
        run_tool(
            "cargo",
            &["test", "--manifest-path", &manifest, "--quiet"],
            root,
        )
    });
    step!("flutter:analyze", || {
        run_tool("flutter", &["analyze", "--no-pub"], &root.join("app"))
    });
    step!("flutter:test", || {
        run_tool("flutter", &["test", "--no-pub"], &root.join("app"))
    });

    println!("\n== check-all summary ==");
    let mut failed = 0usize;
    for outcome in &outcomes {
        println!(
            "  {:<6} {:<32} {:>7} ms",
            if outcome.ok { "PASS" } else { "FAIL" },
            outcome.name,
            outcome.duration_ms
        );
        if !outcome.ok {
            failed += 1;
        }
    }
    println!("\n{} step(s), {} failed", outcomes.len(), failed);
    if failed > 0 {
        bail!("check-all failed ({failed} failing step(s))");
    }
    println!("check-all: ALL PASSED");
    Ok(())
}

fn manifest_str(path: &Path) -> String {
    path.to_string_lossy().to_string()
}

fn fail_on_issues(issues: &[String], what: &str) -> Result<()> {
    if issues.is_empty() {
        return Ok(());
    }
    for issue in issues {
        eprintln!("  - {issue}");
    }
    bail!("{what} ({} issue(s))", issues.len())
}
