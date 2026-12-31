//! Runs the offline performance benchmarks from the standalone `benches/` crate.
//!
//! The `benches` crate has its own Cargo workspace and path-depends on `rust_core` crates, so this
//! command builds it in release mode and streams its human-readable table. Budgets live inside the
//! benchmarks (generous, CI-safe); a budget violation makes the run fail with a non-zero exit code.

use std::fs;
use std::path::{Path, PathBuf};
use std::process::ExitStatus;

use anyhow::{bail, Context, Result};
use clap::Args;
use serde::Deserialize;

#[derive(Args, Debug)]
pub struct BenchArgs {
    /// Write the full JSON benchmark report to this path (for CI artifacts).
    #[arg(long)]
    pub out: Option<PathBuf>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct BenchMetric {
    pub id: String,
    pub value: f64,
    pub unit: String,
    pub budget: f64,
    pub passed: bool,
}

#[derive(Debug, Clone, Deserialize)]
pub struct BenchReport {
    pub schema_version: u32,
    pub profile: String,
    pub host_os: String,
    pub host_arch: String,
    pub cpu_threads: usize,
    pub metrics: Vec<BenchMetric>,
    pub passed: bool,
}

/// Parses the JSON report produced by `benches/` and validates its shape.
pub fn parse_report(json: &str) -> Result<BenchReport> {
    let report: BenchReport = serde_json::from_str(json).context("parse bench JSON report")?;
    if report.schema_version != 1 {
        bail!(
            "unsupported bench report schema_version {} (expected 1)",
            report.schema_version
        );
    }
    if report.metrics.is_empty() {
        bail!("bench report contains no metrics");
    }
    Ok(report)
}

/// One-line summary of the report for the xtask console output.
pub fn summary_line(report: &BenchReport) -> String {
    let passed = report.metrics.iter().filter(|m| m.passed).count();
    let failed: Vec<String> = report
        .metrics
        .iter()
        .filter(|m| !m.passed)
        .map(|m| format!("{}={:.3}{} (budget {:.3})", m.id, m.value, m.unit, m.budget))
        .collect();
    let verdict = if report.passed { "PASS" } else { "FAIL" };
    let mut line = format!(
        "bench: {verdict} — {passed}/{} metrics within budget on {}/{} ({} threads, {})",
        report.metrics.len(),
        report.host_os,
        report.host_arch,
        report.cpu_threads,
        report.profile
    );
    if !failed.is_empty() {
        line.push_str(&format!("; over budget: {}", failed.join(", ")));
    }
    line
}

fn run_benchmark_binary(root: &Path, json_path: &Path) -> Result<ExitStatus> {
    let manifest = root.join("benches").join("Cargo.toml");
    if !manifest.is_file() {
        bail!(
            "benches/Cargo.toml not found at {} (run from the repository root)",
            manifest.display()
        );
    }
    println!(
        "+ cargo run --release --manifest-path benches/Cargo.toml -- --out {}  (cwd: {})",
        json_path.display(),
        root.display()
    );
    let status = crate::support::tool_command("cargo")
        .arg("run")
        .arg("--quiet")
        .arg("--release")
        .arg("--manifest-path")
        .arg(&manifest)
        .arg("--")
        .arg("--out")
        .arg(json_path)
        .current_dir(root)
        .status()
        .context("spawn cargo to run benches/omnimusic-bench")?;
    Ok(status)
}

pub fn run(root: &Path, args: BenchArgs) -> Result<()> {
    if let Some(out) = &args.out {
        if out.extension().and_then(|e| e.to_str()) != Some("json") {
            eprintln!(
                "bench: warning: --out {} does not end with .json",
                out.display()
            );
        }
    }
    let temp = tempfile::tempdir().context("create temp dir for bench report")?;
    let json_path = temp.path().join("bench-report.json");
    let status = run_benchmark_binary(root, &json_path)?;

    let raw = fs::read_to_string(&json_path).ok();
    let parsed = match raw.as_deref() {
        Some(raw) => parse_report(raw),
        None => Err(anyhow::anyhow!("benchmark process produced no JSON report")),
    };

    if let Some(out) = &args.out {
        if let Some(raw) = &raw {
            if let Some(parent) = out.parent() {
                if !parent.as_os_str().is_empty() {
                    fs::create_dir_all(parent)
                        .with_context(|| format!("create {}", parent.display()))?;
                }
            }
            fs::write(out, raw).with_context(|| format!("write {}", out.display()))?;
            println!("bench: JSON report written to {}", out.display());
        } else {
            eprintln!(
                "bench: warning: no JSON report was produced; {} not written",
                out.display()
            );
        }
    }

    match parsed {
        Ok(report) => {
            println!("{}", summary_line(&report));
            if !status.success() || !report.passed {
                bail!("performance budget exceeded or benchmark process failed ({status})");
            }
            Ok(())
        }
        Err(err) => {
            if !status.success() {
                bail!(
                    "benchmark process failed ({status}) and report could not be parsed: {err:#}"
                );
            }
            Err(err).context("benchmark finished but its JSON report is missing or invalid")
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = r#"{
        "schema_version": 1,
        "generated_at_ms": 1,
        "profile": "release",
        "host_os": "windows",
        "host_arch": "x86_64",
        "cpu_threads": 8,
        "dataset": {"tracks": 10000},
        "metrics": [
            {"id": "a", "label": "A", "value": 1.5, "unit": "ms", "budget": 10.0, "passed": true},
            {"id": "b", "label": "B", "value": 25.0, "unit": "ms", "budget": 10.0, "passed": false}
        ],
        "passed": false
    }"#;

    #[test]
    fn parse_report_reads_metrics_and_summary_reports_failures() {
        let report = parse_report(SAMPLE).expect("sample report");
        assert_eq!(report.metrics.len(), 2);
        assert!(!report.passed);
        assert_eq!(report.metrics[1].id, "b");
        let line = summary_line(&report);
        assert!(line.contains("FAIL"));
        assert!(line.contains("1/2 metrics within budget"));
        assert!(line.contains("b=25.000ms"));
        assert!(line.contains("windows/x86_64"));
    }

    #[test]
    fn parse_report_rejects_unknown_schema_or_empty_metrics() {
        let wrong_schema = SAMPLE.replace("\"schema_version\": 1", "\"schema_version\": 2");
        assert!(parse_report(&wrong_schema).is_err());
        let empty = r#"{"schema_version":1,"profile":"release","host_os":"x","host_arch":"y","cpu_threads":1,"metrics":[],"passed":true}"#;
        let err = parse_report(empty).unwrap_err();
        assert!(err.to_string().contains("no metrics"));
    }
}
