use std::fs;
use std::path::{Path, PathBuf};

use anyhow::{bail, Context, Result};
use clap::Args;

use crate::support::{run_tool, which};

pub const ANDROID_SINGBOX_REL: &str = "app/android/app/src/main/jniLibs/arm64-v8a/libsingbox.so";
pub const SINGBOX_ANDROID_REL: &str = "third_party/sing-box/v1.14.11/android-arm64/sing-box";

#[derive(Args, Debug)]
pub struct CodegenArgs {
    /// Skip flutter_rust_bridge generation.
    #[arg(long)]
    pub skip_frb: bool,
    /// Skip UniFFI Kotlin bindings.
    #[arg(long)]
    pub skip_uniffi: bool,
    /// Skip `dart run build_runner build` (Drift).
    #[arg(long)]
    pub skip_drift: bool,
    /// Skip copying shared assets / sing-box binaries into app directories.
    #[arg(long)]
    pub skip_sync: bool,
}

pub fn run(root: &Path, args: CodegenArgs) -> Result<()> {
    if !args.skip_sync {
        let synced = sync_generated_inputs(root)?;
        println!("synced {} generated input file(s)", synced.len());
        for file in synced {
            println!("  sync: {file}");
        }
    }

    if !args.skip_frb {
        if which("flutter_rust_bridge_codegen").is_none() {
            bail!(
                "flutter_rust_bridge_codegen 2.13.0 is not installed. Install: cargo install flutter_rust_bridge_codegen --version 2.13.0 --locked"
            );
        }
        run_tool(
            "flutter_rust_bridge_codegen",
            &["generate"],
            &root.join("app"),
        )
        .context("flutter_rust_bridge code generation failed")?;
        for generated in [
            "app/lib/src/rust/api.dart",
            "app/lib/src/rust/frb_generated.dart",
            "rust_core/crates/core_api/src/frb_generated.rs",
        ] {
            if !root.join(generated).is_file() {
                bail!("FRB codegen did not produce {generated}");
            }
        }
    }

    if !args.skip_drift {
        let app_dir = root.join("app");
        if !app_dir
            .join("lib/core/database/app_database.dart")
            .is_file()
        {
            println!("drift: app_database.dart not found yet, skipping build_runner");
        } else {
            run_tool("dart", &["run", "build_runner", "build"], &app_dir)
                .context("drift build_runner code generation failed")?;
        }
    }

    if !args.skip_uniffi {
        generate_uniffi(root)?;
    }

    println!("codegen: OK");
    Ok(())
}

/// Copies shared sources of truth into client asset directories and stages the prebuilt
/// sing-box Android binary as `libsingbox.so` (native executable payload, not compiled in Cargo).
pub fn sync_generated_inputs(root: &Path) -> Result<Vec<String>> {
    let mut written = Vec::new();
    let copies: &[(&str, &str)] = &[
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
        copy_if_changed(&src_path, &dst_path)?;
        written.push(format!("{src} -> {dst}"));
    }

    let migrations = root.join("shared/db_migrations");
    let app_migrations = root.join("app/assets/db_migrations");
    let native_migrations = root.join("app_android_native/app/src/main/assets/db_migrations");
    fs::create_dir_all(&app_migrations).ok();
    fs::create_dir_all(&native_migrations).ok();
    if let Ok(entries) = fs::read_dir(&migrations) {
        let mut files: Vec<PathBuf> = entries
            .flatten()
            .map(|e| e.path())
            .filter(|p| p.extension().and_then(|e| e.to_str()) == Some("sql"))
            .collect();
        files.sort();
        for file in files {
            let name = file
                .file_name()
                .context("migration without file name")?
                .to_string_lossy()
                .to_string();
            copy_if_changed(&file, &app_migrations.join(&name))?;
            copy_if_changed(&file, &native_migrations.join(&name))?;
            written.push(format!(
                "shared/db_migrations/{name} -> app assets + native assets"
            ));
        }
    }

    let android_singbox = root.join(SINGBOX_ANDROID_REL);
    let jni_target = root.join(ANDROID_SINGBOX_REL);
    if android_singbox.is_file() {
        copy_if_changed(&android_singbox, &jni_target)?;
        written.push(format!("{SINGBOX_ANDROID_REL} -> {ANDROID_SINGBOX_REL}"));
    } else {
        println!("warning: {SINGBOX_ANDROID_REL} not found; Android VPN bundle will be incomplete");
    }
    Ok(written)
}

fn copy_if_changed(src: &Path, dst: &Path) -> Result<()> {
    if !src.is_file() {
        bail!("missing shared input: {}", src.display());
    }
    if let Some(parent) = dst.parent() {
        fs::create_dir_all(parent)
            .with_context(|| format!("cannot create directory {}", parent.display()))?;
    }
    let same = match (fs::read(src), fs::read(dst)) {
        (Ok(a), Ok(b)) => a == b,
        _ => false,
    };
    if !same {
        fs::copy(src, dst)
            .with_context(|| format!("cannot copy {} -> {}", src.display(), dst.display()))?;
    }
    Ok(())
}

fn generate_uniffi(root: &Path) -> Result<()> {
    println!("+ cargo build --manifest-path rust_core/Cargo.toml -p uniffi_bridge --lib");
    let manifest = root.join("rust_core/Cargo.toml");
    run_tool(
        "cargo",
        &[
            "build",
            "--manifest-path",
            manifest.to_str().unwrap_or("rust_core/Cargo.toml"),
            "-p",
            "uniffi_bridge",
            "--lib",
        ],
        root,
    )
    .context("building uniffi_bridge library failed")?;

    let lib_name = if cfg!(target_os = "windows") {
        "omnimusic_uniffi.dll"
    } else if cfg!(target_os = "macos") {
        "libomnimusic_uniffi.dylib"
    } else {
        "libomnimusic_uniffi.so"
    };
    let library = root.join("rust_core/target/debug").join(lib_name);
    if !library.is_file() {
        bail!(
            "UniFFI library not found at {} (build uniffi_bridge first)",
            library.display()
        );
    }
    let out_dir = root.join("app_android_native/app/src/main/java");
    fs::create_dir_all(&out_dir).with_context(|| format!("cannot create {}", out_dir.display()))?;
    let config = root.join("tools/uniffi.toml");
    let mut args: Vec<String> = vec![
        "run".into(),
        "--manifest-path".into(),
        manifest.to_string_lossy().to_string(),
        "-p".into(),
        "uniffi_bridge".into(),
        "--bin".into(),
        "uniffi-bindgen".into(),
        "--".into(),
        "generate".into(),
        library.to_string_lossy().to_string(),
        "--language".into(),
        "kotlin".into(),
        "--out-dir".into(),
        out_dir.to_string_lossy().to_string(),
        "--no-format".into(),
    ];
    if config.is_file() {
        args.push("--config".into());
        args.push(config.to_string_lossy().to_string());
    }
    let arg_refs: Vec<&str> = args.iter().map(String::as_str).collect();
    run_tool("cargo", &arg_refs, root).context("UniFFI Kotlin bindgen failed")?;
    Ok(())
}
