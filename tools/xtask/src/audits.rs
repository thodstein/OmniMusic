//! Pure-Rust project audits used by `check-all`, `gms-audit` and individual commands.

use std::collections::BTreeSet;
use std::fs;
use std::path::{Path, PathBuf};

use regex::Regex;
use walkdir::{DirEntry, WalkDir};

pub const REQUIRED_SKILLS: &[&str] = &[
    "rust-ffi-bridge-architect",
    "donor-porting-extractor",
    "audio-dsp-pipeline-specialist",
    "android-auto-media-compliance",
    "vpn-split-routing-guard",
    "self-hosted-release-ops",
    "drift-sqlite-migration-guardian",
    "ui-performance-sliver-guard",
];

const SKIPPED_DIRS: &[&str] = &[
    ".git",
    "target",
    "build",
    "node_modules",
    ".dart_tool",
    ".gradle",
    "ephemeral",
    ".plugin_symlinks",
    ".idea",
    ".vscode",
    "donors",
    "reference",
    "dist",
    "artifacts",
    "third_party",
];

const SKIPPED_FILES: &[&str] = &[
    "Cargo.lock",
    "pubspec.lock",
    "package-lock.json",
    ".flutter-plugins-dependencies",
];

const BINARY_EXTENSIONS: &[&str] = &[
    "exe", "dll", "so", "dylib", "a", "lib", "pdb", "png", "jpg", "jpeg", "webp", "ico", "gif",
    "zip", "gz", "tgz", "xz", "jks", "keystore", "sqlite", "db", "woff", "woff2", "ttf", "otf",
    "mp3", "flac", "mp4", "pdf", "docx", "bin",
];

/// Files under the project that are text-like and not build artifacts / donor checkouts.
pub fn project_files(root: &Path) -> Vec<PathBuf> {
    WalkDir::new(root)
        .follow_links(false)
        .into_iter()
        .filter_entry(|entry| !is_skipped_dir(entry))
        .filter_map(std::result::Result::ok)
        .filter(|entry| entry.file_type().is_file())
        .map(DirEntry::into_path)
        .collect()
}

fn is_skipped_dir(entry: &DirEntry) -> bool {
    if entry.depth() == 0 {
        return false;
    }
    if !entry.file_type().is_dir() {
        return false;
    }
    let name = entry.file_name().to_string_lossy();
    SKIPPED_DIRS.iter().any(|skip| *skip == name)
}

pub fn is_text_candidate(path: &Path) -> bool {
    let name = path
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or_default();
    if SKIPPED_FILES.contains(&name) {
        return false;
    }
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or_default()
        .to_ascii_lowercase();
    if BINARY_EXTENSIONS.contains(&ext.as_str()) {
        return false;
    }
    fs::metadata(path)
        .map(|m| m.len() <= 2_000_000)
        .unwrap_or(false)
}

fn strip_comment(line: &str) -> &str {
    // Conservative: treat # as a comment only when it starts a line or follows whitespace and is
    // not inside a quoted string. Good enough for workflow / script audits.
    let trimmed = line.trim_start();
    if trimmed.starts_with('#') {
        return "";
    }
    match line.find(" #") {
        Some(idx) => &line[..idx],
        None => line,
    }
}

/// Dart production code must not silently swallow errors with `catch (_) {}` (empty body).
pub fn audit_empty_catch(root: &Path) -> Vec<String> {
    let mut issues = Vec::new();
    let empty_catch_re = Regex::new(r"catch\s*\([^)]*\)\s*\{\s*\}").expect("valid regex");
    for path in project_files(root) {
        let rel = relative(root, &path);
        if !rel.starts_with("app/lib/") || !rel.ends_with(".dart") {
            continue;
        }
        if rel.starts_with("app/lib/src/rust/") {
            continue;
        }
        let Ok(text) = fs::read_to_string(&path) else {
            continue;
        };
        for matched in empty_catch_re.find_iter(&text) {
            let line = text[..matched.start()].matches('\n').count() + 1;
            issues.push(format!(
                "{rel}:{line}: empty catch block silently swallows errors (add a comment and log)"
            ));
        }
    }
    issues
}

/// No `.py/.pyw/.pyc` files, no Python shebangs, no Python invocations in workflows or scripts.
pub fn audit_no_python(root: &Path) -> Vec<String> {
    let mut issues = Vec::new();
    let script_exts = ["ps1", "sh", "cmd", "bat", "mjs", "js", "zsh", "fish"];
    let script_re = Regex::new(r"(?i)\bpython[0-9.]*\b|\bpip[0-9.]*\s+install\b|\bsetup-python\b")
        .expect("valid regex");
    for path in project_files(root) {
        let rel = relative(root, &path);
        let ext = path
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or_default()
            .to_ascii_lowercase();
        if matches!(ext.as_str(), "py" | "pyw" | "pyc" | "pyo") {
            issues.push(format!("{rel}: Python file is forbidden"));
            continue;
        }
        let in_workflows = rel.starts_with(".github/workflows/");
        let is_script = script_exts.contains(&ext.as_str());
        if !(in_workflows || is_script) {
            continue;
        }
        if let Ok(text) = fs::read_to_string(&path) {
            for (idx, line) in text.lines().enumerate() {
                let code = strip_comment(line);
                if code.to_ascii_lowercase().contains("no python") {
                    continue;
                }
                if script_re.is_match(code) {
                    issues.push(format!(
                        "{rel}:{}: Python invocation is forbidden: {}",
                        idx + 1,
                        line.trim()
                    ));
                }
            }
        }
    }
    issues
}

/// Scans project text files for high-confidence credential patterns.
pub fn audit_secrets(root: &Path) -> Vec<String> {
    let patterns: Vec<(&str, Regex)> = vec![
        (
            "GitHub token",
            Regex::new(r"gh[pousr]_[A-Za-z0-9]{30,}").unwrap(),
        ),
        (
            "GitHub fine-grained token",
            Regex::new(r"github_pat_[A-Za-z0-9_]{40,}").unwrap(),
        ),
        ("AWS access key", Regex::new(r"AKIA[0-9A-Z]{16}").unwrap()),
        (
            "private key block",
            Regex::new(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----").unwrap(),
        ),
        (
            "Google API key",
            Regex::new(r"AIza[0-9A-Za-z_\-]{35}").unwrap(),
        ),
        (
            "Slack token",
            Regex::new(r"xox[baprs]-[0-9A-Za-z-]{10,}").unwrap(),
        ),
        (
            "Stripe live key",
            Regex::new(r"sk_live_[0-9A-Za-z]{16,}").unwrap(),
        ),
    ];
    let allow_public_re = Regex::new(r"audit:allow-public-key").unwrap();
    let mut issues = Vec::new();
    for path in project_files(root) {
        if !is_text_candidate(&path) {
            continue;
        }
        let rel = relative(root, &path);
        let Ok(text) = fs::read_to_string(&path) else {
            continue;
        };
        // JSON key catalogs cannot carry inline comments (and formatters split object fields
        // onto separate lines), so the allow marker is honoured for the whole file when the
        // marker is present anywhere in it. Only the Google API key pattern (public client
        // keys embedded in open-source apps) is relaxable; every other secret pattern stays
        // strictly per-line.
        let file_allows_google = allow_public_re.is_match(&text);
        for (idx, line) in text.lines().enumerate() {
            let allow_google = allow_public_re.is_match(line) || file_allows_google;
            for (name, re) in &patterns {
                if *name == "Google API key" && allow_google {
                    continue;
                }
                if re.is_match(line) {
                    issues.push(format!(
                        "{rel}:{}: possible hardcoded secret ({name})",
                        idx + 1
                    ));
                }
            }
        }
    }
    issues
}

fn relative(root: &Path, path: &Path) -> String {
    path.strip_prefix(root)
        .unwrap_or(path)
        .to_string_lossy()
        .replace('\\', "/")
}

/// Validates the 8 required agent skills (layout, frontmatter, name match, body length).
pub fn audit_skills(root: &Path) -> Vec<String> {
    let base = root.join(".agents").join("skills");
    let mut issues = Vec::new();
    if !base.is_dir() {
        return vec![".agents/skills directory is missing".into()];
    }
    let actual: BTreeSet<String> = fs::read_dir(&base)
        .into_iter()
        .flatten()
        .flatten()
        .filter(|e| e.file_type().map(|t| t.is_dir()).unwrap_or(false))
        .filter_map(|e| e.file_name().into_string().ok())
        .collect();
    let expected: BTreeSet<String> = REQUIRED_SKILLS.iter().map(ToString::to_string).collect();
    for missing in expected.difference(&actual) {
        issues.push(format!(
            ".agents/skills/{missing}: required skill directory is missing"
        ));
    }
    for extra in actual.difference(&expected) {
        issues.push(format!(
            ".agents/skills/{extra}: unexpected skill (exactly 8 specialized skills are required)"
        ));
    }
    for name in REQUIRED_SKILLS {
        let file = base.join(name).join("SKILL.md");
        if !file.is_file() {
            issues.push(format!(".agents/skills/{name}/SKILL.md is missing"));
            continue;
        }
        let Ok(text) = fs::read_to_string(&file) else {
            issues.push(format!(".agents/skills/{name}/SKILL.md is unreadable"));
            continue;
        };
        let normalized = text.replace("\r\n", "\n");
        if !normalized.starts_with("---\n") {
            issues.push(format!(
                ".agents/skills/{name}/SKILL.md: missing YAML frontmatter"
            ));
            continue;
        }
        let Some(end) = normalized[3..].find("\n---") else {
            issues.push(format!(
                ".agents/skills/{name}/SKILL.md: frontmatter is not closed"
            ));
            continue;
        };
        let front = &normalized[3..3 + end];
        let body = &normalized[3 + end + 4..];
        let has_name = front.lines().any(|l| {
            l.trim().strip_prefix("name:").is_some_and(|v| {
                v.trim()
                    .trim_matches('"')
                    .trim_matches('\'')
                    .eq_ignore_ascii_case(name)
            })
        });
        let has_desc = front.lines().any(|l| {
            l.trim().starts_with("description:") && l.trim().len() > "description:".len() + 20
        });
        if !has_name {
            issues.push(format!(
                ".agents/skills/{name}/SKILL.md: frontmatter name must equal `{name}`"
            ));
        }
        if !has_desc {
            issues.push(format!(
                ".agents/skills/{name}/SKILL.md: frontmatter description is missing or too short"
            ));
        }
        if body.trim().chars().count() < 300 {
            issues.push(format!(
                ".agents/skills/{name}/SKILL.md: skill body is too short"
            ));
        }
    }
    issues
}

/// SQL migrations must never store track stream URLs outside `radio_stations`, and source hints
/// must not be URLs. Also guards against direct googlevideo URLs in source code.
pub fn audit_url_policy(root: &Path) -> Vec<String> {
    let mut issues = Vec::new();
    let migrations = root.join("shared").join("db_migrations");
    let table_re = Regex::new(
        r"(?is)CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?([a-z_][a-z0-9_]*)\s*\((.*?)\)\s*;",
    )
    .unwrap();
    if let Ok(entries) = fs::read_dir(&migrations) {
        for entry in entries.flatten() {
            let path = entry.path();
            if path.extension().and_then(|e| e.to_str()) != Some("sql") {
                continue;
            }
            let rel = relative(root, &path);
            let text = fs::read_to_string(&path).unwrap_or_default();
            let lower = text.to_ascii_lowercase();
            for cap in table_re.captures_iter(&text) {
                let table = cap[1].to_ascii_lowercase();
                let body = cap[2].to_ascii_lowercase();
                if table != "radio_stations" && body.contains("stream_url") {
                    issues.push(format!(
                        "{rel}: table `{table}` must not contain a stream_url column (only radio_stations is allowed)"
                    ));
                }
            }
            if lower.contains("create table")
                && lower.contains("tracks")
                && !text.contains("instr(remote_id, '://') = 0")
            {
                // Only enforce on migrations that define track_sources.
                if lower.contains("track_sources") {
                    issues.push(format!(
                        "{rel}: track_sources.remote_id must reject URLs via CHECK (instr(remote_id, '://') = 0)"
                    ));
                }
            }
        }
    }

    let direct_re = Regex::new(r"googlevideo\.com/videoplayback").unwrap();
    for base in [
        root.join("rust_core").join("crates"),
        root.join("app").join("lib"),
    ] {
        for path in project_files(&base) {
            let rel = relative(root, &path);
            if rel.contains("/build/") || rel.contains("/.dart_tool/") {
                continue;
            }
            let ext = path
                .extension()
                .and_then(|e| e.to_str())
                .unwrap_or_default();
            if !matches!(ext, "rs" | "dart") {
                continue;
            }
            let rel_from_root = relative(root, &path);
            if rel_from_root.contains("/tests/fixtures/") {
                continue;
            }
            let Ok(text) = fs::read_to_string(&path) else {
                continue;
            };
            for (idx, line) in text.lines().enumerate() {
                if direct_re.is_match(line) && !line.contains("audit:allow-fixture-url") {
                    issues.push(format!(
                        "{rel}:{}: direct googlevideo stream URL literal is forbidden in source",
                        idx + 1
                    ));
                }
            }
        }
    }
    issues
}

/// Checks presence of mandatory Sprint 0/1 structure and that copied Flutter assets match sources.
pub fn audit_structure(root: &Path) -> Vec<String> {
    let required = [
        "README.md",
        "AGENTS.md",
        "PROGRESS.md",
        ".gitignore",
        ".cargo/config.toml",
        "rust_core/Cargo.toml",
        "rust_core/Cargo.lock",
        "Cargo.lock",
        "app/pubspec.yaml",
        "app/pubspec.lock",
        "app/lib/main.dart",
        "app/lib/src/rust/api.dart",
        "app/android/app/src/main/AndroidManifest.xml",
        "app_android_native/settings.gradle.kts",
        "tools/xtask/Cargo.toml",
        "shared/db_migrations/0001_initial.sql",
        "config/endpoints_override.json",
        "assets/radio_stations_fallback.json",
        "third_party/sing-box/manifest.json",
        ".github/workflows/release.yml",
        ".github/workflows/ci.yml",
        "docs/AUDIT_REPORT.md",
        "docs/SPRINT_0_1_REPORT.md",
        "docs/ARCHITECTURE.md",
        "sync_server/Cargo.toml",
        "sync_server/src/lib.rs",
        "shared/db_migrations/0002_sprints_2_7.sql",
        "docs/SPRINT_2_7_REPORT.md",
    ];
    let mut issues: Vec<String> = required
        .iter()
        .filter(|rel| !root.join(rel).exists())
        .map(|rel| format!("required path is missing: {rel}"))
        .collect();

    for crate_name in [
        "core_models",
        "plugin_traits",
        "network",
        "vpn_engine",
        "sources",
        "resolver",
        "meta_aggregator",
        "dsp",
        "downloader",
        "lyrics",
        "wave_engine",
        "radio_engine",
        "chords_provider",
        "sync_engine",
        "updater",
        "core_api",
        "uniffi_bridge",
    ] {
        let dir = root.join("rust_core").join("crates").join(crate_name);
        if !dir.join("Cargo.toml").is_file() || !dir.join("src").join("lib.rs").is_file() {
            issues.push(format!(
                "rust crate is incomplete: rust_core/crates/{crate_name}"
            ));
        }
    }

    // Verify synced copies of shared assets.
    let copies = [
        (
            "config/endpoints_override.json",
            "app/assets/endpoints_override.json",
        ),
        (
            "assets/radio_stations_fallback.json",
            "app/assets/radio_stations_fallback.json",
        ),
        (
            "assets/radio_stations_fallback.json",
            "app_android_native/app/src/main/assets/radio_stations_fallback.json",
        ),
    ];
    for (src, dst) in copies {
        let src_path = root.join(src);
        let dst_path = root.join(dst);
        match (fs::read(&src_path), fs::read(&dst_path)) {
            (Ok(a), Ok(b)) if a == b => {}
            (Ok(_), Ok(_)) => issues.push(format!(
                "{dst} is out of sync with {src}; run `cargo xtask codegen`"
            )),
            _ => issues.push(format!("missing synced asset pair {src} -> {dst}")),
        }
    }
    let migrations = root.join("shared").join("db_migrations");
    if let Ok(entries) = fs::read_dir(&migrations) {
        for entry in entries.flatten() {
            let path = entry.path();
            if path.extension().and_then(|e| e.to_str()) == Some("sql") {
                if let Some(name) = path.file_name() {
                    let target = root.join("app/assets/db_migrations").join(name);
                    if fs::read(&path).ok() != fs::read(&target).ok() {
                        issues.push(format!(
                            "app/assets/db_migrations/{} is out of sync with shared/db_migrations/{}; run `cargo xtask codegen`",
                            name.to_string_lossy(),
                            name.to_string_lossy()
                        ));
                    }
                }
            }
        }
    }
    issues
}

/// GMS-free audit. Allows only the Android Auto manifest declaration
/// `com.google.android.gms.car.application`; all Play Services / Firebase dependencies are denied.
pub fn audit_gms(root: &Path) -> Vec<String> {
    let mut issues = Vec::new();
    let forbidden = [
        (
            "Google Play Services",
            Regex::new(r"com\.google\.android\.gms").unwrap(),
        ),
        (
            "Google Play Core",
            Regex::new(r"com\.google\.android\.play").unwrap(),
        ),
        (
            "Firebase",
            Regex::new(r"(?i)com\.google\.firebase|firebase-").unwrap(),
        ),
        (
            "Google Services plugin",
            Regex::new(r"google-services|com\.google\.gms\.google-services").unwrap(),
        ),
    ];
    let allowed_auto = "com.google.android.gms.car.application";
    for base in [
        root.join("app").join("android"),
        root.join("app_android_native"),
    ] {
        if !base.exists() {
            continue;
        }
        for entry in WalkDir::new(&base)
            .follow_links(false)
            .into_iter()
            .filter_entry(|e| !is_skipped_dir(e))
            .filter_map(std::result::Result::ok)
            .filter(|e| e.file_type().is_file())
        {
            let path = entry.into_path();
            let ext = path
                .extension()
                .and_then(|e| e.to_str())
                .unwrap_or_default();
            if !matches!(ext, "xml" | "gradle" | "kts" | "toml" | "properties") {
                continue;
            }
            let rel = relative(root, &path);
            let Ok(text) = fs::read_to_string(&path) else {
                continue;
            };
            let is_manifest = path
                .file_name()
                .and_then(|n| n.to_str())
                .is_some_and(|n| n == "AndroidManifest.xml");
            for (idx, line) in text.lines().enumerate() {
                let trimmed = line.trim();
                if trimmed.starts_with("//")
                    || trimmed.starts_with('#')
                    || trimmed.starts_with("<!--")
                {
                    continue;
                }
                let allowed = is_manifest && trimmed.contains(allowed_auto);
                if allowed {
                    // Only the exact manifest meta-data declaration line is allowed.
                    continue;
                }
                for (label, re) in &forbidden {
                    if re.is_match(line) {
                        issues.push(format!(
                            "{rel}:{}: forbidden {label} reference: {}",
                            idx + 1,
                            trimmed
                        ));
                    }
                }
            }
        }
    }
    issues
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    #[test]
    fn no_python_flags_files_shebangs_and_workflows() {
        let dir = tempfile::tempdir().unwrap();
        fs::create_dir_all(dir.path().join(".github/workflows")).unwrap();
        fs::write(dir.path().join("tool.py"), "print(1)").unwrap();
        fs::write(dir.path().join("run.sh"), "#!/bin/sh\npython3 build.py\n").unwrap();
        fs::write(
            dir.path().join(".github/workflows/ci.yml"),
            "jobs:\n  x:\n    steps:\n      - uses: actions/setup-python@v5\n      # no python in comments\n",
        )
        .unwrap();
        let issues = audit_no_python(dir.path());
        assert!(issues.iter().any(|i| i.contains("tool.py")));
        assert!(issues.iter().any(|i| i.contains("run.sh")));
        assert!(issues.iter().any(|i| i.contains("setup-python")));
        assert!(!issues.iter().any(|i| i.contains("comments")));
    }

    #[test]
    fn secret_scan_flags_tokens_but_honours_public_key_allow_marker() {
        let dir = tempfile::tempdir().unwrap();
        let fake_github = format!("ghp_{}", "A".repeat(36));
        let fake_google = format!("AIza{}", "B".repeat(35));
        fs::write(dir.path().join("leak.txt"), &fake_github).unwrap();
        fs::write(
            dir.path().join("public.rs"),
            format!("const KEY: &str = \"{fake_google}\"; // audit:allow-public-key"),
        )
        .unwrap();
        // JSON key catalogs carry the marker on its own line (formatters split fields).
        fs::write(
            dir.path().join("public_keys.json"),
            format!(
                "{{\n  \"public_web_key\": \"{fake_google}\",\n  \"audit\": \"audit:allow-public-key\"\n}}\n"
            ),
        )
        .unwrap();
        let issues = audit_secrets(dir.path());
        assert_eq!(issues.len(), 1, "{issues:?}");
        assert!(issues[0].contains("GitHub token"));

        // Without the file-level marker the same Google-looking key is still reported.
        let unmarked = tempfile::tempdir().unwrap();
        fs::write(
            unmarked.path().join("keys.json"),
            format!("{{\n  \"public_web_key\": \"{fake_google}\"\n}}\n"),
        )
        .unwrap();
        let issues = audit_secrets(unmarked.path());
        assert_eq!(issues.len(), 1, "{issues:?}");
        assert!(issues[0].contains("Google API key"));
    }

    #[test]
    fn skills_audit_requires_exactly_eight_valid_skills() {
        let dir = tempfile::tempdir().unwrap();
        let skills = dir.path().join(".agents/skills");
        for name in REQUIRED_SKILLS {
            let skill_dir = skills.join(name);
            fs::create_dir_all(&skill_dir).unwrap();
            fs::write(
                skill_dir.join("SKILL.md"),
                format!("---\nname: {name}\ndescription: A sufficiently long description for testing the skill audit.\n---\n{}\n", "x".repeat(320)),
            )
            .unwrap();
        }
        assert!(audit_skills(dir.path()).is_empty());
        fs::create_dir_all(skills.join("extra-skill")).unwrap();
        let issues = audit_skills(dir.path());
        assert!(issues.iter().any(|i| i.contains("extra-skill")));
    }

    #[test]
    fn url_policy_rejects_stream_url_in_track_tables_only() {
        let dir = tempfile::tempdir().unwrap();
        let migrations = dir.path().join("shared/db_migrations");
        fs::create_dir_all(&migrations).unwrap();
        fs::write(
            migrations.join("0001_initial.sql"),
            "CREATE TABLE tracks (id TEXT, stream_url TEXT);\nCREATE TABLE radio_stations (id TEXT, stream_url TEXT);\n",
        )
        .unwrap();
        let issues = audit_url_policy(dir.path());
        assert_eq!(issues.len(), 1);
        assert!(issues[0].contains("tracks"));
    }

    #[test]
    fn gms_audit_allows_only_android_auto_manifest_declaration() {
        let dir = tempfile::tempdir().unwrap();
        let main = dir.path().join("app/android/app/src/main");
        fs::create_dir_all(&main).unwrap();
        fs::write(
            main.join("AndroidManifest.xml"),
            "<manifest><application><meta-data android:name=\"com.google.android.gms.car.application\" android:resource=\"@xml/automotive_app_desc\"/></application></manifest>",
        )
        .unwrap();
        assert!(audit_gms(dir.path()).is_empty());

        let mut manifest = fs::OpenOptions::new()
            .append(true)
            .open(main.join("AndroidManifest.xml"))
            .unwrap();
        writeln!(manifest, "<!-- x -->").unwrap();
        fs::write(
            dir.path().join("app/android/app/build.gradle.kts"),
            "dependencies { implementation(\"com.google.android.gms:play-services-auth:21.0.0\") }\n",
        )
        .unwrap();
        let issues = audit_gms(dir.path());
        assert_eq!(issues.len(), 1);
        assert!(issues[0].contains("build.gradle.kts"));
    }
}
