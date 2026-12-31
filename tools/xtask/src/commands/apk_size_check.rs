use std::collections::BTreeSet;
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

use anyhow::{bail, Context, Result};
use clap::Args;
use zip::ZipArchive;

/// Magic footer of the APK Signing Block (APK Signature Scheme v2/v3 container).
const APK_SIG_BLOCK_MAGIC: &[u8; 16] = b"APK Sig Block 42";
/// Block ID of the APK Signature Scheme v2 block.
const APK_SIG_SCHEME_V2_ID: u32 = 0x7109_871a;
/// Block ID of the APK Signature Scheme v3 block.
const APK_SIG_SCHEME_V3_ID: u32 = 0xf053_68c0;
/// Block ID of the APK Signature Scheme v3.1 block.
const APK_SIG_SCHEME_V3_1_ID: u32 = 0x1b93_ad61;
const ZIP_EOCD_SIGNATURE: u32 = 0x0605_4b50;
const ZIP_EOCD_MIN_LEN: usize = 22;
const ZIP_EOCD_MAX_COMMENT: usize = 65_535;
const APK_SIG_BLOCK_MIN_LEN: u64 = 8 + 24;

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

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ApkSignatures {
    /// JAR signing (v1): `META-INF/*.SF` plus `*.RSA`/`*.EC`/`*.DSA`.
    pub v1: bool,
    pub v2: bool,
    pub v3: bool,
    pub v3_1: bool,
}

impl ApkSignatures {
    pub fn missing_required(&self) -> Vec<&'static str> {
        let mut missing = Vec::new();
        if !self.v1 {
            missing.push("v1 (JAR)");
        }
        if !self.v2 {
            missing.push("v2");
        }
        if !self.v3 {
            missing.push("v3");
        }
        missing
    }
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
    pub signatures: ApkSignatures,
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
    let mut has_v1_sf = false;
    let mut has_v1_block = false;
    for idx in 0..archive.len() {
        let entry = archive.by_index(idx)?;
        let name = entry.name().to_string();
        entry_count += 1;
        if name == "AndroidManifest.xml" {
            has_manifest = true;
        }
        if let Some(kind) = meta_inf_signature_kind(&name) {
            match kind {
                MetaInfSigningFile::SignatureFile => has_v1_sf = true,
                MetaInfSigningFile::BlockFile => has_v1_block = true,
            }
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
    let block_ids = apk_signing_block_ids(path)?;
    let signatures = ApkSignatures {
        v1: has_v1_sf && has_v1_block,
        v2: block_ids.contains(&APK_SIG_SCHEME_V2_ID),
        v3: block_ids.contains(&APK_SIG_SCHEME_V3_ID),
        v3_1: block_ids.contains(&APK_SIG_SCHEME_V3_1_ID),
    };
    let missing_schemes = signatures.missing_required();
    if !missing_schemes.is_empty() {
        bail!(
            "APK is missing required signature scheme(s): {} (found v1={} v2={} v3={} v3.1={}); \
             Huawei/HarmonyOS package analyzer reads the certificate from the JAR (v1) \
             signature, so release signing must enable V1 + V2 + V3",
            missing_schemes.join(", "),
            signatures.v1,
            signatures.v2,
            signatures.v3,
            signatures.v3_1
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
        signatures,
    })
}

enum MetaInfSigningFile {
    SignatureFile,
    BlockFile,
}

/// Classifies top-level `META-INF/<name>` entries that form the JAR (v1) signature.
fn meta_inf_signature_kind(name: &str) -> Option<MetaInfSigningFile> {
    let rest = name
        .strip_prefix("META-INF/")
        .or_else(|| name.strip_prefix("meta-inf/"))?;
    if rest.is_empty() || rest.contains('/') {
        return None;
    }
    let upper = rest.to_ascii_uppercase();
    if upper.ends_with(".SF") {
        Some(MetaInfSigningFile::SignatureFile)
    } else if upper.ends_with(".RSA") || upper.ends_with(".EC") || upper.ends_with(".DSA") {
        Some(MetaInfSigningFile::BlockFile)
    } else {
        None
    }
}

/// Returns the block IDs stored in the APK Signing Block (empty if the APK has no block).
fn apk_signing_block_ids(path: &Path) -> Result<Vec<u32>> {
    let mut file = File::open(path).with_context(|| format!("cannot open {}", path.display()))?;
    let file_len = file.metadata()?.len();
    if file_len < ZIP_EOCD_MIN_LEN as u64 {
        bail!("file is too small to be a ZIP/APK archive");
    }
    let tail_len = file_len.min((ZIP_EOCD_MIN_LEN + ZIP_EOCD_MAX_COMMENT) as u64) as usize;
    let mut tail = vec![0u8; tail_len];
    file.seek(SeekFrom::Start(file_len - tail_len as u64))?;
    file.read_exact(&mut tail)?;
    let eocd_rel = tail
        .windows(4)
        .rposition(|w| w == ZIP_EOCD_SIGNATURE.to_le_bytes())
        .context("ZIP end-of-central-directory record not found")?;
    let eocd_len = tail.len() - eocd_rel;
    if eocd_len < ZIP_EOCD_MIN_LEN {
        bail!("truncated ZIP end-of-central-directory record");
    }
    let eocd = &tail[eocd_rel..];
    let comment_len = u16::from_le_bytes([eocd[20], eocd[21]]) as usize;
    if eocd_len != ZIP_EOCD_MIN_LEN + comment_len {
        bail!("ZIP end-of-central-directory comment length does not match the file size");
    }
    let cd_size = u32::from_le_bytes([eocd[12], eocd[13], eocd[14], eocd[15]]) as u64;
    let cd_offset = u32::from_le_bytes([eocd[16], eocd[17], eocd[18], eocd[19]]) as u64;
    let eocd_offset = file_len - eocd_len as u64;
    if cd_offset + cd_size != eocd_offset {
        // ZIP64 or malformed central directory: cannot locate a signing block safely.
        return Ok(Vec::new());
    }
    if cd_offset < APK_SIG_BLOCK_MIN_LEN {
        return Ok(Vec::new());
    }
    let mut footer = [0u8; 24];
    file.seek(SeekFrom::Start(cd_offset - 24))?;
    file.read_exact(&mut footer)?;
    if &footer[8..24] != APK_SIG_BLOCK_MAGIC {
        return Ok(Vec::new());
    }
    let block_size = u64::from_le_bytes(footer[0..8].try_into().expect("8-byte slice"));
    let total_len = block_size
        .checked_add(8)
        .context("APK Signing Block size overflow")?;
    if total_len < APK_SIG_BLOCK_MIN_LEN || total_len > cd_offset {
        bail!("APK Signing Block has an invalid size: {block_size}");
    }
    let mut block = vec![0u8; total_len as usize];
    file.seek(SeekFrom::Start(cd_offset - total_len))?;
    file.read_exact(&mut block)?;
    signing_block_ids(&block)
}

/// Parses block IDs from a complete APK Signing Block (header size + pairs + footer).
fn signing_block_ids(block: &[u8]) -> Result<Vec<u32>> {
    if block.len() < APK_SIG_BLOCK_MIN_LEN as usize {
        bail!("APK Signing Block is truncated");
    }
    let header_size = u64::from_le_bytes(block[0..8].try_into().expect("8-byte slice"));
    let footer_size = u64::from_le_bytes(
        block[block.len() - 24..block.len() - 16]
            .try_into()
            .expect("8-byte slice"),
    );
    if header_size != footer_size || header_size + 8 != block.len() as u64 {
        bail!("APK Signing Block header/footer sizes are inconsistent");
    }
    if &block[block.len() - 16..] != APK_SIG_BLOCK_MAGIC {
        bail!("APK Signing Block magic is missing");
    }
    let pairs = &block[8..block.len() - 24];
    let mut ids = Vec::new();
    let mut cursor = 0usize;
    while cursor < pairs.len() {
        if pairs.len() - cursor < 12 {
            bail!("APK Signing Block entry is truncated");
        }
        let pair_len =
            u64::from_le_bytes(pairs[cursor..cursor + 8].try_into().expect("8-byte slice"));
        if pair_len < 4 || pair_len > (pairs.len() - cursor - 8) as u64 {
            bail!("APK Signing Block entry length is invalid");
        }
        let id = u32::from_le_bytes(
            pairs[cursor + 8..cursor + 12]
                .try_into()
                .expect("4-byte slice"),
        );
        ids.push(id);
        cursor += 8 + pair_len as usize;
    }
    Ok(ids)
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
        "  signature schemes: v1(JAR)={} v2={} v3={} v3.1={}",
        report.signatures.v1, report.signatures.v2, report.signatures.v3, report.signatures.v3_1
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

    fn signed_base_entries(v1: bool) -> Vec<(&'static str, &'static [u8])> {
        let mut entries: Vec<(&'static str, &'static [u8])> = vec![
            ("AndroidManifest.xml", b"m"),
            ("classes.dex", b"d"),
            ("lib/arm64-v8a/libcore_api.so", b"r"),
            ("lib/arm64-v8a/libsingbox.so", b"s"),
            ("lib/arm64-v8a/libflutter.so", b"f"),
        ];
        if v1 {
            entries.push(("META-INF/MANIFEST.MF", b"Manifest-Version: 1.0\n"));
            entries.push(("META-INF/CERT.SF", b"Signature-Version: 1.0\n"));
            entries.push(("META-INF/CERT.RSA", b"binary-pkcs7"));
        }
        entries
    }

    /// Builds an APK Signing Block holding the given block IDs with dummy payloads.
    fn build_signing_block(ids: &[u32]) -> Vec<u8> {
        let mut pairs = Vec::new();
        for id in ids {
            let value = [0xAAu8; 8];
            let pair_len = (4 + value.len()) as u64;
            pairs.extend_from_slice(&pair_len.to_le_bytes());
            pairs.extend_from_slice(&id.to_le_bytes());
            pairs.extend_from_slice(&value);
        }
        let block_size = (pairs.len() + 8 + 16) as u64;
        let mut block = Vec::new();
        block.extend_from_slice(&block_size.to_le_bytes());
        block.extend_from_slice(&pairs);
        block.extend_from_slice(&block_size.to_le_bytes());
        block.extend_from_slice(APK_SIG_BLOCK_MAGIC);
        block
    }

    /// Inserts an APK Signing Block right before the central directory (like apksigner does).
    fn insert_signing_block(path: &Path, ids: &[u32]) {
        let mut data = std::fs::read(path).unwrap();
        let eocd = data
            .windows(4)
            .rposition(|w| w == ZIP_EOCD_SIGNATURE.to_le_bytes())
            .expect("EOCD");
        let cd_offset = u32::from_le_bytes(data[eocd + 16..eocd + 20].try_into().unwrap()) as usize;
        let block = build_signing_block(ids);
        let new_cd_offset = (cd_offset + block.len()) as u32;
        data.splice(cd_offset..cd_offset, block);
        let eocd = eocd + (new_cd_offset as usize - cd_offset);
        data[eocd + 16..eocd + 20].copy_from_slice(&new_cd_offset.to_le_bytes());
        std::fs::write(path, data).unwrap();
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
    fn apk_check_rejects_unsigned_and_v2_only_apks() {
        let dir = tempfile::tempdir().unwrap();
        let unsigned = dir.path().join("unsigned.apk");
        write_zip(&unsigned, &signed_base_entries(false));
        let err = check_apk(&unsigned, 200, false).unwrap_err();
        assert!(err.to_string().contains("v1 (JAR)"), "{err}");

        // Reproduces the Huawei 0.5.0 failure: v2 only, no JAR signature.
        let v2_only = dir.path().join("v2-only.apk");
        write_zip(&v2_only, &signed_base_entries(false));
        insert_signing_block(&v2_only, &[APK_SIG_SCHEME_V2_ID]);
        let err = check_apk(&v2_only, 200, false).unwrap_err();
        let msg = err.to_string();
        assert!(msg.contains("v1 (JAR)") && msg.contains("v3"), "{msg}");
        assert!(!msg.contains("v2,"), "{msg}");

        // v1 + v2 without v3 is still incomplete for the release gate.
        let no_v3 = dir.path().join("no-v3.apk");
        write_zip(&no_v3, &signed_base_entries(true));
        insert_signing_block(&no_v3, &[APK_SIG_SCHEME_V2_ID]);
        let err = check_apk(&no_v3, 200, false).unwrap_err();
        assert!(err.to_string().contains("v3"), "{err}");
    }

    #[test]
    fn apk_check_accepts_arm64_only_archive() {
        let dir = tempfile::tempdir().unwrap();
        let apk = dir.path().join("good.apk");
        write_zip(&apk, &signed_base_entries(true));
        insert_signing_block(&apk, &[APK_SIG_SCHEME_V2_ID, APK_SIG_SCHEME_V3_ID]);
        let report = check_apk(&apk, 200, false).unwrap();
        assert_eq!(report.abis.len(), 1);
        assert!(report.required_libs_present);
        assert_eq!(
            report.signatures,
            ApkSignatures {
                v1: true,
                v2: true,
                v3: true,
                v3_1: false,
            }
        );
    }

    #[test]
    fn signing_block_parser_rejects_corrupt_input() {
        let block = build_signing_block(&[APK_SIG_SCHEME_V2_ID, APK_SIG_SCHEME_V3_ID]);
        assert_eq!(
            signing_block_ids(&block).unwrap(),
            vec![APK_SIG_SCHEME_V2_ID, APK_SIG_SCHEME_V3_ID]
        );
        let mut bad_magic = block.clone();
        let len = bad_magic.len();
        bad_magic[len - 1] ^= 0xFF;
        assert!(signing_block_ids(&bad_magic).is_err());
        let mut truncated = block.clone();
        truncated.truncate(block.len() - 4);
        assert!(signing_block_ids(&truncated).is_err());
    }

    #[test]
    fn meta_inf_classification_only_accepts_top_level_signatures() {
        assert!(matches!(
            meta_inf_signature_kind("META-INF/CERT.SF"),
            Some(MetaInfSigningFile::SignatureFile)
        ));
        assert!(matches!(
            meta_inf_signature_kind("META-INF/CERT.RSA"),
            Some(MetaInfSigningFile::BlockFile)
        ));
        assert!(matches!(
            meta_inf_signature_kind("meta-inf/cert.ec"),
            Some(MetaInfSigningFile::BlockFile)
        ));
        assert!(meta_inf_signature_kind("META-INF/MANIFEST.MF").is_none());
        assert!(meta_inf_signature_kind("META-INF/sub/CERT.SF").is_none());
        assert!(meta_inf_signature_kind("assets/CERT.SF").is_none());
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
