use std::collections::BTreeSet;
use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};

use anyhow::{bail, Context, Result};
use clap::Args;
use zip::ZipArchive;

const REQUIRED_ANDROID_LIBS: &[&str] = &[
    "lib/arm64-v8a/libcore_api.so",
    "lib/arm64-v8a/libsingbox.so",
    "lib/arm64-v8a/libflutter.so",
];

#[derive(Args, Debug)]
pub struct ApkSizeCheckArgs {
    /// APK path (defaults to dist/omnimusic-*-android-arm64-v8a.apk or Flutter output).
    #[arg(long)]
    pub apk: Option<PathBuf>,
    /// Windows portable ZIP path (defaults to dist/omnimusic-*-windows-x64.zip).
    #[arg(long)]
    pub windows_zip: Option<PathBuf>,
    /// Maximum APK size in MiB.
    #[arg(long, default_value_t = 220)]
    pub max_apk_mb: u64,
    /// Maximum Windows ZIP size in MiB.
    #[arg(long, default_value_t = 220)]
    pub max_windows_mb: u64,
    /// Skip Android APK verification.
    #[arg(long)]
    pub skip_android: bool,
    /// Skip Windows ZIP verification.
    #[arg(long)]
    pub skip_windows: bool,
    /// Do not require libsingbox.so inside the APK (only for early local debugging).
    #[arg(long)]
    pub allow_missing_singbox: bool,
}

#[derive(Debug, Clone)]
pub struct ApkReport {
    pub path: PathBuf,
    pub size_bytes: u64,
    pub abis: BTreeSet<String>,
    pub required_libs_present: bool,
    pub missing_libs: Vec<String>,
    pub entry_count: usize,
    pub largest_entries: Vec<(String, u64)>,
}

#[derive(Debug, Clone)]
pub struct WindowsZipReport {
    pub path: PathBuf,
    pub size_bytes: u64,
    pub has_exe: bool,
    pub has_singbox: bool,
    pub entry_count: usize,
}

pub fn run(root: &Path, args: ApkSizeCheckArgs) -> Result<()> {
    let mut failed = Vec::new();

    if !args.skip_android {
        let apk = match args.apk.clone() {
            Some(path) => resolve(root, &path),
            None => find_apk(root).context(
                "no APK found; pass --apk <path> or build with `cargo xtask build-release`",
            )?,
        };
        match check_apk(&apk, args.max_apk_mb, args.allow_missing_singbox) {
            Ok(report) => print_apk_report(&report, args.max_apk_mb),
            Err(err) => failed.push(format!("APK {}: {err:#}", apk.display())),
        }
    }

    if !args.skip_windows {
        let zip_path = match args.windows_zip.clone() {
            Some(path) => resolve(root, &path),
            None => match find_windows_zip(root) {
                Some(path) => path,
                None => {
                    failed.push(
                        "no Windows portable ZIP found; pass --windows-zip <path> or run build-release"
                            .into(),
                    );
                    PathBuf::new()
                }
            },
        };
        if !zip_path.as_os_str().is_empty() {
            match check_windows_zip(&zip_path, args.max_windows_mb) {
                Ok(report) => print_windows_report(&report, args.max_windows_mb),
                Err(err) => failed.push(format!("Windows ZIP {}: {err:#}", zip_path.display())),
            }
        }
    }

    if !failed.is_empty() {
        for failure in &failed {
            eprintln!("  FAIL {failure}");
        }
        bail!("apk-size-check failed ({} issue(s))", failed.len());
    }
    println!("apk-size-check: OK");
    Ok(())
}

fn resolve(root: &Path, path: &Path) -> PathBuf {
    if path.is_absolute() {
        path.to_path_buf()
    } else {
        root.join(path)
    }
}

fn newest_with_prefix(dir: &Path, prefix: &str, suffix: &str) -> Option<PathBuf> {
    let entries = std::fs::read_dir(dir).ok()?;
    let mut matches: Vec<PathBuf> = entries
        .flatten()
        .map(|e| e.path())
        .filter(|p| {
            p.file_name()
                .and_then(|n| n.to_str())
                .is_some_and(|n| n.starts_with(prefix) && n.ends_with(suffix))
        })
        .collect();
    matches.sort();
    matches.pop()
}

fn find_apk(root: &Path) -> Option<PathBuf> {
    newest_with_prefix(&root.join("dist"), "omnimusic-", "-android-arm64-v8a.apk").or_else(|| {
        let flutter = root.join("app/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk");
        flutter.is_file().then_some(flutter)
    })
}

fn find_windows_zip(root: &Path) -> Option<PathBuf> {
    newest_with_prefix(&root.join("dist"), "omnimusic-", "-windows-x64.zip")
}

pub fn check_apk(path: &Path, max_mb: u64, allow_missing_singbox: bool) -> Result<ApkReport> {
    let meta =
        std::fs::metadata(path).with_context(|| format!("cannot stat {}", path.display()))?;
    let size_bytes = meta.len();
    let max_bytes = max_mb.saturating_mul(1024 * 1024);
    if size_bytes > max_bytes {
        bail!(
            "APK is {:.1} MiB, above the configured limit of {max_mb} MiB",
            size_bytes as f64 / 1_048_576.0
        );
    }
    let file = File::open(path).with_context(|| format!("cannot open {}", path.display()))?;
    let mut archive = ZipArchive::new(file).context("not a valid ZIP/APK archive")?;
    let mut abis = BTreeSet::new();
    let mut entry_count = 0usize;
    let mut entries: Vec<(String, u64)> = Vec::new();
    let mut required_libs_present = Vec::new();
    let mut has_manifest = false;
    let mut has_dex = false;
    for idx in 0..archive.len() {
        let entry = archive.by_index(idx)?;
        let name = entry.name().to_string();
        entry_count += 1;
        if name == "AndroidManifest.xml" {
            has_manifest = true;
        }
        if name.starts_with("classes") && name.ends_with(".dex") {
            has_dex = true;
        }
        if name.starts_with("lib/") {
            let parts: Vec<&str> = name.split('/').collect();
            if parts.len() >= 3 && !parts[1].is_empty() {
                abis.insert(parts[1].to_string());
            }
        }
        for required in REQUIRED_ANDROID_LIBS {
            if name == *required {
                required_libs_present.push((*required).to_string());
            }
        }
        entries.push((name, entry.size()));
    }
    if !has_manifest || !has_dex {
        bail!("archive does not look like an APK (AndroidManifest.xml / classes*.dex missing)");
    }
    if abis != BTreeSet::from(["arm64-v8a".to_string()]) {
        bail!(
            "APK must contain only arm64-v8a native libraries, found: {:?}",
            abis
        );
    }
    let mut missing_libs = Vec::new();
    for required in REQUIRED_ANDROID_LIBS {
        if *required == "lib/arm64-v8a/libsingbox.so" && allow_missing_singbox {
            continue;
        }
        if !required_libs_present.iter().any(|p| p == required) {
            missing_libs.push((*required).to_string());
        }
    }
    let required_ok = missing_libs.is_empty();
    if !required_ok {
        bail!(
            "APK is missing required arm64-v8a native libraries: {}",
            missing_libs.join(", ")
        );
    }
    entries.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
    entries.truncate(6);
    Ok(ApkReport {
        path: path.to_path_buf(),
        size_bytes,
        abis,
        required_libs_present: required_ok,
        missing_libs,
        entry_count,
        largest_entries: entries,
    })
}

pub fn check_windows_zip(path: &Path, max_mb: u64) -> Result<WindowsZipReport> {
    let meta =
        std::fs::metadata(path).with_context(|| format!("cannot stat {}", path.display()))?;
    let size_bytes = meta.len();
    let max_bytes = max_mb.saturating_mul(1024 * 1024);
    if size_bytes > max_bytes {
        bail!(
            "Windows ZIP is {:.1} MiB, above the configured limit of {max_mb} MiB",
            size_bytes as f64 / 1_048_576.0
        );
    }
    let file = File::open(path).with_context(|| format!("cannot open {}", path.display()))?;
    let mut archive = ZipArchive::new(file).context("not a valid ZIP archive")?;
    let mut has_exe = false;
    let mut has_singbox = false;
    let mut entry_count = 0usize;
    for idx in 0..archive.len() {
        let entry = archive.by_index(idx)?;
        entry_count += 1;
        let name = entry.name().replace('\\', "/");
        let base = name.rsplit('/').next().unwrap_or(&name);
        if base.eq_ignore_ascii_case("omnimusic.exe") {
            has_exe = true;
        }
        if base.eq_ignore_ascii_case("sing-box.exe") {
            has_singbox = true;
        }
    }
    if !has_exe {
        bail!("omnimusic.exe is missing from the portable ZIP");
    }
    if !has_singbox {
        bail!("sing-box.exe is missing from the portable ZIP");
    }
    // Touch the archive once more so unused import lints cannot creep in if Read is needed later.
    let mut probe = [0u8; 1];
    let _ = archive.by_index(0)?.read(&mut probe);
    Ok(WindowsZipReport {
        path: path.to_path_buf(),
        size_bytes,
        has_exe,
        has_singbox,
        entry_count,
    })
}

fn print_apk_report(report: &ApkReport, max_mb: u64) {
    println!(
        "APK: {} ({:.1} MiB, limit {max_mb} MiB), {} entries, ABIs: {}",
        report.path.display(),
        report.size_bytes as f64 / 1_048_576.0,
        report.entry_count,
        report.abis.iter().cloned().collect::<Vec<_>>().join(", ")
    );
    println!(
        "  required arm64 libs: {}",
        if report.required_libs_present {
            "OK"
        } else {
            "MISSING"
        }
    );
    for missing in &report.missing_libs {
        println!("    missing: {missing}");
    }
    println!("  largest entries:");
    for (name, size) in &report.largest_entries {
        println!("    {:>8.2} MiB  {name}", *size as f64 / 1_048_576.0);
    }
}

fn print_windows_report(report: &WindowsZipReport, max_mb: u64) {
    println!(
        "Windows ZIP: {} ({:.1} MiB, limit {max_mb} MiB), {} entries, omnimusic.exe={} sing-box.exe={}",
        report.path.display(),
        report.size_bytes as f64 / 1_048_576.0,
        report.entry_count,
        report.has_exe,
        report.has_singbox
    );
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use zip::write::SimpleFileOptions;

    fn write_zip(path: &Path, entries: &[(&str, &[u8])]) {
        let file = File::create(path).unwrap();
        let mut writer = zip::ZipWriter::new(file);
        let options =
            SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
        for (name, data) in entries {
            writer.start_file(*name, options).unwrap();
            writer.write_all(data).unwrap();
        }
        writer.finish().unwrap();
    }

    #[test]
    fn apk_check_rejects_extra_abi_and_missing_libs() {
        let dir = tempfile::tempdir().unwrap();
        let apk = dir.path().join("bad.apk");
        write_zip(
            &apk,
            &[
                ("AndroidManifest.xml", b"m"),
                ("classes.dex", b"d"),
                ("lib/arm64-v8a/libcore_api.so", b"r"),
                ("lib/arm64-v8a/libsingbox.so", b"s"),
                ("lib/arm64-v8a/libflutter.so", b"f"),
                ("lib/x86_64/libflutter.so", b"f"),
            ],
        );
        let err = check_apk(&apk, 200, false).unwrap_err();
        assert!(err.to_string().contains("only arm64-v8a"), "{err}");
    }

    #[test]
    fn apk_check_accepts_arm64_only_archive() {
        let dir = tempfile::tempdir().unwrap();
        let apk = dir.path().join("good.apk");
        write_zip(
            &apk,
            &[
                ("AndroidManifest.xml", b"m"),
                ("classes.dex", b"d"),
                ("lib/arm64-v8a/libcore_api.so", b"r"),
                ("lib/arm64-v8a/libsingbox.so", b"s"),
                ("lib/arm64-v8a/libflutter.so", b"f"),
            ],
        );
        let report = check_apk(&apk, 200, false).unwrap();
        assert_eq!(report.abis.len(), 1);
        assert!(report.required_libs_present);
    }

    #[test]
    fn windows_zip_requires_exe_and_singbox() {
        let dir = tempfile::tempdir().unwrap();
        let zip_path = dir.path().join("win.zip");
        write_zip(
            &zip_path,
            &[("omnimusic.exe", b"exe"), ("sing-box.exe", b"sb")],
        );
        let report = check_windows_zip(&zip_path, 200).unwrap();
        assert!(report.has_exe && report.has_singbox);
        write_zip(&zip_path, &[("omnimusic.exe", b"exe")]);
        assert!(check_windows_zip(&zip_path, 200).is_err());
    }
}
