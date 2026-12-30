//! Thin wrapper around the `core_api` `playback_probe` example.
//!
//! The probe lives inside the `rust_core` workspace so it can reuse the real core crates
//! (`sources`, `resolver`, `network`); running it through this command gives the standard
//! `cargo xtask playback-smoke` entry point.

use std::path::Path;
use std::process::Command;

use anyhow::{bail, Context, Result};
use clap::Args;

#[derive(Args, Debug)]
pub struct PlaybackSmokeArgs {
    /// Search query used for the YTM resolve + cascade checks.
    #[arg(long, default_value = "Daft Punk Get Lucky")]
    pub query: String,
    /// Route through an already running local loopback mixed proxy port (for example the
    /// in-app sing-box port) to verify the VPN path end to end.
    #[arg(long)]
    pub socks_port: Option<u16>,
}

pub fn run(root: &Path, args: PlaybackSmokeArgs) -> Result<()> {
    let manifest = root.join("rust_core").join("Cargo.toml");
    if !manifest.is_file() {
        bail!("rust_core/Cargo.toml not found at {}", manifest.display());
    }
    let mut command = Command::new("cargo");
    command
        .arg("run")
        .arg("--quiet")
        .arg("--manifest-path")
        .arg(&manifest)
        .arg("-p")
        .arg("core_api")
        .arg("--example")
        .arg("playback_probe")
        .arg("--")
        .arg(&args.query);
    if let Some(port) = args.socks_port {
        command.arg("--socks-port").arg(port.to_string());
    }
    let status = command
        .status()
        .context("spawn cargo to run the core_api playback_probe example")?;
    if !status.success() {
        bail!("playback-smoke failed (exit status {status})");
    }
    Ok(())
}
