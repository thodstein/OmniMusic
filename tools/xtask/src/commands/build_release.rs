use std::fs::{self, File};
use std::io::{self, Read};
use std::path::{Path, PathBuf};

use anyhow::{bail, Context, Result};
use chrono::{SecondsFormat, Utc};
use clap::Args;
use regex::Regex;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use walkdir::WalkDir;
use zip::write::SimpleFileOptions;
use zip::ZipWriter;

use crate::commands::apk_size_check;
use crate::commands::codegen;
use crate::support::run_tool;

#[derive(Args, Debug)]
pub struct BuildReleaseArgs {
    /// Release version without leading `v` (defaults to GITHUB_REF_NAME / app pubspec version).
    #[arg(long)]
    pub version: Option<String>,
    /// Output directory for artifacts (relative to repo root).
    #[arg(long, default_value = "dist")]
    pub dist: String,
    /// Skip Android APK build/packaging.
    #[arg(long)]
    pub skip_android: bool,
    /// Skip Windows build/packaging.
    #[arg(long)]
    pub skip_windows: bool,
    /// Do not run Flutter builds: package already-built artifacts present in dist/.
    #[arg(long)]
    pub pack_only: bool,
    /// Base URL for artifact links in latest.json.
    #[arg(long)]
    pub base_url: Option<String>,
    /// GitHub repository `owner/name`.
    #[arg(long)]
    pub repo: Option<String>,
    /// Optional changelog/notes file.
    #[arg(long)]
    pub notes: Option<PathBuf>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ReleaseAsset {
    pub file: String,
    pub url: String,
    pub sha256: String,
    pub size: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub abi: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub min_android_api: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub contains_exe: Option<String>,
}

pub fn run(root: &Path, args: BuildReleaseArgs) -> Result<()> {
    let version = resolve_version(root, args.version.as_deref())?;
    let tag = std::env::var("GITHUB_REF_NAME")
        .ok()
        .filter(|r| r.starts_with('v'))
        .unwrap_or_else(|| format!("v{version}"));
    let repo = args
        .repo
        .clone()
        .or_else(|| {
            std::env::var("GITHUB_REPOSITORY")
                .ok()
                .filter(|s| !s.is_empty())
        })
        .unwrap_or_else(|| "thodstein/OmniMusic".to_string());
    let base_url = args
        .base_url
        .clone()
        .or_else(|| {
            std::env::var("RELEASE_BASE_URL")
                .ok()
                .filter(|s| !s.is_empty())
        })
        .unwrap_or_else(|| format!("https://github.com/{repo}/releases/download/{tag}"));
    let dist = if Path::new(&args.dist).is_absolute() {
        PathBuf::from(&args.dist)
    } else {
        root.join(&args.dist)
    };
    fs::create_dir_all(&dist).with_context(|| format!("create {}", dist.display()))?;

    let apk_name = format!("omnimusic-{version}-android-arm64-v8a.apk");
    let zip_name = format!("omnimusic-{version}-windows-x64.zip");

    if !args.pack_only {
        let synced = codegen::sync_generated_inputs(root)?;
        println!("synced {} generated input(s)", synced.len());

        if !args.skip_windows {
            build_windows(root, &dist, &zip_name)?;
        }
        if !args.skip_android {
            build_android(root, &dist, &apk_name)?;
        }
    }

    let mut assets = Vec::new();
    let expected_apk = dist.join(&apk_name);
    if !args.skip_android {
        if !expected_apk.is_file() {
            bail!("missing Android artifact: {}", expected_apk.display());
        }
        let report = apk_size_check::check_apk(&expected_apk, 220, false)
            .with_context(|| format!("APK verification failed for {}", expected_apk.display()))?;
        println!(
            "Android APK verified: {:.1} MiB, ABIs: {:?}",
            report.size_bytes as f64 / 1_048_576.0,
            report.abis
        );
        let size = fs::metadata(&expected_apk)?.len();
        assets.push(json_asset(
            &apk_name,
            &base_url,
            &expected_apk,
            size,
            Some("arm64-v8a".into()),
            Some(26),
            None,
        )?);
    }
    let expected_zip = dist.join(&zip_name);
    if !args.skip_windows {
        if !expected_zip.is_file() {
            bail!("missing Windows artifact: {}", expected_zip.display());
        }
        let report = apk_size_check::check_windows_zip(&expected_zip, 220).with_context(|| {
            format!(
                "Windows ZIP verification failed for {}",
                expected_zip.display()
            )
        })?;
        println!(
            "Windows ZIP verified: {:.1} MiB, entries: {}",
            report.size_bytes as f64 / 1_048_576.0,
            report.entry_count
        );
        let size = fs::metadata(&expected_zip)?.len();
        assets.push(json_asset(
            &zip_name,
            &base_url,
            &expected_zip,
            size,
            None,
            None,
            Some("omnimusic.exe".into()),
        )?);
    }
    if assets.is_empty() {
        bail!("no artifacts selected (both --skip-android and --skip-windows?)");
    }

    // SHA256SUMS
    let mut sums = String::new();
    for asset in &assets {
        sums.push_str(&format!("{}  {}\n", asset.sha256, asset.file));
    }
    let sums_path = dist.join("SHA256SUMS");
    fs::write(&sums_path, sums)?;

    let notes = read_notes(root, &args.notes, &version)?;
    let published_at = Utc::now().to_rfc3339_opts(SecondsFormat::Secs, true);
    let manifest = build_manifest(&version, &tag, &repo, &published_at, &notes, &assets);
    let latest_path = dist.join("latest.json");
    fs::write(
        &latest_path,
        serde_json::to_string_pretty(&manifest)? + "\n",
    )?;

    println!("release artifacts in {}:", dist.display());
    for asset in &assets {
        println!(
            "  {}  {:.1} MiB  sha256={}",
            asset.file,
            asset.size as f64 / 1_048_576.0,
            asset.sha256
        );
    }
    println!("  latest.json, SHA256SUMS");
    println!("build-release: OK (version {version}, tag {tag})");
    Ok(())
}

fn resolve_version(root: &Path, cli: Option<&str>) -> Result<String> {
    let raw = if let Some(v) = cli {
        v.trim().trim_start_matches('v').to_string()
    } else if let Ok(v) = std::env::var("GITHUB_REF_NAME") {
        v.trim().trim_start_matches('v').to_string()
    } else {
        pubspec_version(root)?
    };
    let re = Regex::new(r"^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$").unwrap();
    if !re.is_match(&raw) {
        bail!("invalid release version `{raw}` (expected SemVer like 0.1.0)");
    }
    Ok(raw)
}

fn pubspec_version(root: &Path) -> Result<String> {
    let text =
        fs::read_to_string(root.join("app/pubspec.yaml")).context("read app/pubspec.yaml")?;
    let line = text
        .lines()
        .find(|l| l.trim_start().starts_with("version:"))
        .context("app/pubspec.yaml has no version: line")?;
    let raw = line
        .split_once(':')
        .map(|(_, v)| v.trim())
        .unwrap_or_default();
    let version = raw.split('+').next().unwrap_or(raw).trim().to_string();
    if version.is_empty() {
        bail!("empty pubspec version");
    }
    Ok(version)
}

fn read_notes(root: &Path, notes_file: &Option<PathBuf>, version: &str) -> Result<String> {
    if let Some(path) = notes_file {
        let path = if path.is_absolute() {
            path.clone()
        } else {
            root.join(path)
        };
        return fs::read_to_string(&path).with_context(|| format!("read notes {}", path.display()));
    }
    if let Ok(notes) = std::env::var("RELEASE_NOTES") {
        if !notes.trim().is_empty() {
            return Ok(notes);
        }
    }
    let default_notes = root.join("docs/RELEASE_NOTES.md");
    if default_notes.is_file() {
        return fs::read_to_string(&default_notes)
            .with_context(|| format!("read notes {}", default_notes.display()));
    }
    Ok(format!(
        "OmniMusic {version}\n\n- Rust core (scanner, catalog, DSP, Wave, radio, sync, updater) + Flutter & native Android clients.\n- See docs/RELEASE_NOTES.md and docs/SPRINT_2_7_REPORT.md in the repository."
    ))
}

fn build_android(root: &Path, dist: &Path, apk_name: &str) -> Result<()> {
    let app = root.join("app");
    run_tool(
        "flutter",
        &[
            "build",
            "apk",
            "--release",
            "--target-platform",
            "android-arm64",
            "--split-per-abi",
        ],
        &app,
    )
    .context("flutter build apk failed")?;
    let produced = app.join("build/app/outputs/flutter-apk/app-arm64-v8a-release.apk");
    if !produced.is_file() {
        bail!("expected APK was not produced: {}", produced.display());
    }
    let target = dist.join(apk_name);
    fs::copy(&produced, &target)
        .with_context(|| format!("copy {} -> {}", produced.display(), target.display()))?;
    Ok(())
}

fn build_windows(root: &Path, dist: &Path, zip_name: &str) -> Result<()> {
    let app = root.join("app");
    run_tool("flutter", &["build", "windows", "--release"], &app)
        .context("flutter build windows failed")?;
    let release_dir = app.join("build/windows/x64/runner/Release");
    if !release_dir.join("omnimusic.exe").is_file() {
        bail!(
            "Windows release directory is incomplete (omnimusic.exe missing): {}",
            release_dir.display()
        );
    }
    // Bundle the prebuilt sing-box sidecar next to the executable.
    let singbox_src = root.join("third_party/sing-box/v1.14.11/windows-x64/sing-box.exe");
    if !singbox_src.is_file() {
        bail!("missing pinned sing-box binary: {}", singbox_src.display());
    }
    fs::copy(&singbox_src, release_dir.join("sing-box.exe"))
        .context("copy sing-box.exe into Windows release bundle")?;
    let zip_path = dist.join(zip_name);
    zip_directory(&release_dir, &zip_path)?;
    Ok(())
}

fn zip_directory(source_dir: &Path, zip_path: &Path) -> Result<()> {
    if zip_path.exists() {
        fs::remove_file(zip_path).ok();
    }
    let file = File::create(zip_path).with_context(|| format!("create {}", zip_path.display()))?;
    let mut zip = ZipWriter::new(file);
    let options = SimpleFileOptions::default()
        .compression_method(zip::CompressionMethod::Deflated)
        .unix_permissions(0o755);
    let mut count = 0usize;
    for entry in WalkDir::new(source_dir).follow_links(false) {
        let entry = entry?;
        if !entry.file_type().is_file() {
            continue;
        }
        let rel = entry
            .path()
            .strip_prefix(source_dir)
            .unwrap_or(entry.path())
            .to_string_lossy()
            .replace('\\', "/");
        zip.start_file(&rel, options)
            .with_context(|| format!("zip start_file {rel}"))?;
        let mut file = File::open(entry.path())?;
        io::copy(&mut file, &mut zip)?;
        count += 1;
    }
    zip.finish()?;
    println!("zipped {count} files -> {}", zip_path.display());
    Ok(())
}

fn json_asset(
    file: &str,
    base_url: &str,
    path: &Path,
    size: u64,
    abi: Option<String>,
    min_android_api: Option<u32>,
    contains_exe: Option<String>,
) -> Result<ReleaseAsset> {
    Ok(ReleaseAsset {
        file: file.to_string(),
        url: format!("{}/{}", base_url.trim_end_matches('/'), file),
        sha256: sha256_file(path)?,
        size,
        abi,
        min_android_api,
        contains_exe,
    })
}

pub fn sha256_file(path: &Path) -> Result<String> {
    let mut file = File::open(path).with_context(|| format!("open {}", path.display()))?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let read = file.read(&mut buf)?;
        if read == 0 {
            break;
        }
        hasher.update(&buf[..read]);
    }
    Ok(hex::encode(hasher.finalize()))
}

pub fn build_manifest(
    version: &str,
    tag: &str,
    repo: &str,
    published_at: &str,
    notes: &str,
    assets: &[ReleaseAsset],
) -> serde_json::Value {
    let mut map = serde_json::Map::new();
    for asset in assets {
        let key = if asset.file.ends_with(".apk") {
            "android_arm64"
        } else {
            "windows_x64"
        };
        map.insert(
            key.to_string(),
            serde_json::to_value(asset).unwrap_or_default(),
        );
    }
    serde_json::json!({
        "schema_version": 1,
        "version": version,
        "tag": tag,
        "repo": repo,
        "published_at": published_at,
        "changelog": notes,
        "assets": serde_json::Value::Object(map),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write as _;

    #[test]
    fn manifest_contains_assets_and_hashes() {
        let dir = tempfile::tempdir().unwrap();
        let apk = dir.path().join("a.apk");
        let zip_path = dir.path().join("w.zip");
        fs::write(&apk, b"apk-bytes").unwrap();
        fs::write(&zip_path, b"zip-bytes").unwrap();
        let assets = vec![
            json_asset(
                "a.apk",
                "https://example.test/v1",
                &apk,
                9,
                Some("arm64-v8a".into()),
                Some(26),
                None,
            )
            .unwrap(),
            json_asset(
                "w.zip",
                "https://example.test/v1",
                &zip_path,
                9,
                None,
                None,
                Some("omnimusic.exe".into()),
            )
            .unwrap(),
        ];
        let manifest = build_manifest(
            "0.1.0",
            "v0.1.0",
            "thodstein/OmniMusic",
            "2026-12-28T00:00:00Z",
            "notes",
            &assets,
        );
        assert_eq!(manifest["version"], "0.1.0");
        assert_eq!(manifest["tag"], "v0.1.0");
        assert_eq!(manifest["assets"]["android_arm64"]["abi"], "arm64-v8a");
        assert_eq!(
            manifest["assets"]["windows_x64"]["url"],
            "https://example.test/v1/w.zip"
        );
        assert_eq!(
            manifest["assets"]["android_arm64"]["sha256"]
                .as_str()
                .unwrap()
                .len(),
            64
        );
    }

    #[test]
    fn sha256_matches_known_vector() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("abc.txt");
        let mut f = File::create(&path).unwrap();
        f.write_all(b"abc").unwrap();
        assert_eq!(
            sha256_file(&path).unwrap(),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn version_validation_rejects_bad_semver() {
        let root = Path::new(env!("CARGO_MANIFEST_DIR"));
        assert!(resolve_version(root, Some("1.2.3")).is_ok());
        assert!(resolve_version(root, Some("v0.1.0-beta.1")).is_ok());
        assert!(resolve_version(root, Some("latest")).is_err());
    }
}
