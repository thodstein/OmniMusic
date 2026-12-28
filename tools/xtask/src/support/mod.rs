use std::ffi::OsStr;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitStatus};

use anyhow::{bail, Context, Result};

/// Resolves the repository root: explicit flag, `OMNIMUSIC_ROOT`, nearest ancestor containing
/// `rust_core/Cargo.toml`, or the compile-time workspace root.
pub fn resolve_root(explicit: Option<&Path>) -> Result<PathBuf> {
    if let Some(path) = explicit {
        return Ok(absolute(path));
    }
    if let Some(env) = std::env::var_os("OMNIMUSIC_ROOT") {
        return Ok(absolute(Path::new(&env)));
    }
    let cwd = std::env::current_dir().context("current dir")?;
    if let Some(found) = cwd.ancestors().find(|p| {
        p.join("rust_core/Cargo.toml").is_file()
            && p.join("config/endpoints_override.json").is_file()
    }) {
        return Ok(found.to_path_buf());
    }
    let compile_root = Path::new(env!("CARGO_MANIFEST_DIR"))
        .ancestors()
        .nth(2)
        .map(Path::to_path_buf)
        .context("xtask must live at <root>/tools/xtask")?;
    if compile_root.join("rust_core/Cargo.toml").is_file() {
        Ok(compile_root)
    } else {
        bail!("cannot resolve repository root (use --root or OMNIMUSIC_ROOT)")
    }
}

fn absolute(path: &Path) -> PathBuf {
    if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir()
            .map(|cwd| cwd.join(path))
            .unwrap_or_else(|_| path.to_path_buf())
    }
}

/// Finds an executable on PATH, respecting PATHEXT on Windows.
pub fn which(tool: &str) -> Option<PathBuf> {
    if let Some(path) = std::env::var_os("PATH") {
        let exts: Vec<String> = if cfg!(windows) {
            std::env::var("PATHEXT")
                .unwrap_or_else(|_| ".COM;.EXE;.BAT;.CMD".to_string())
                .split(';')
                .map(|s| s.to_ascii_lowercase())
                .collect()
        } else {
            vec![String::new()]
        };
        for dir in std::env::split_paths(&path) {
            let direct = dir.join(tool);
            if direct.is_file() && (direct.extension().is_some() || !cfg!(windows)) {
                return Some(direct);
            }
            if cfg!(windows) && Path::new(tool).extension().is_none() {
                for ext in &exts {
                    let candidate = dir.join(format!("{tool}{ext}"));
                    if candidate.is_file() {
                        return Some(candidate);
                    }
                }
            }
        }
    }
    None
}

/// Builds a `Command` that can execute `.exe`, `.cmd`/`.bat` (via `cmd /C`) and POSIX binaries.
pub fn tool_command(tool: &str) -> Command {
    if let Some(path) = which(tool) {
        #[cfg(windows)]
        {
            let ext = path
                .extension()
                .and_then(OsStr::to_str)
                .unwrap_or_default()
                .to_ascii_lowercase();
            if ext == "cmd" || ext == "bat" {
                let mut cmd = Command::new("cmd.exe");
                cmd.arg("/D").arg("/C").arg(&path);
                return cmd;
            }
        }
        return Command::new(path);
    }
    Command::new(tool)
}

/// Runs a tool and streams output. Returns an error with the exit status on failure.
pub fn run_tool(tool: &str, args: &[&str], cwd: &Path) -> Result<()> {
    run_tool_os(tool, args.iter().map(OsStr::new).collect(), cwd)
}

pub fn run_tool_os(tool: &str, args: Vec<&OsStr>, cwd: &Path) -> Result<()> {
    let display = format!(
        "{tool} {}",
        args.iter()
            .map(|a| a.to_string_lossy().to_string())
            .collect::<Vec<_>>()
            .join(" ")
    );
    println!("+ {display}  (cwd: {})", cwd.display());
    let mut cmd = tool_command(tool);
    cmd.args(&args).current_dir(cwd);
    let status = cmd.status().with_context(|| {
        format!("failed to spawn `{display}` (is `{tool}` installed and on PATH?)")
    })?;
    check_status(&display, status)
}

pub fn check_status(display: &str, status: ExitStatus) -> Result<()> {
    if status.success() {
        Ok(())
    } else {
        bail!("command failed ({status}): {display}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn which_finds_cargo_or_at_least_returns_none_cleanly() {
        let _ = which("definitely-not-a-real-tool-omnimusic");
        assert!(
            which("cargo").is_some(),
            "cargo must be on PATH for xtask tests"
        );
    }
}
