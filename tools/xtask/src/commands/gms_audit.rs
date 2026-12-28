use std::path::Path;

use anyhow::{bail, Result};
use clap::Args;

use crate::audits::audit_gms;

#[derive(Args, Debug)]
pub struct GmsAuditArgs {
    /// Emit findings as JSON.
    #[arg(long)]
    pub json: bool,
}

pub fn run(root: &Path, args: GmsAuditArgs) -> Result<()> {
    let issues = audit_gms(root);
    if args.json {
        println!("{}", serde_json::to_string_pretty(&issues)?);
    } else if issues.is_empty() {
        println!("gms-audit: OK — no unauthorized Google Play Services / Firebase references");
    } else {
        for issue in &issues {
            eprintln!("  FAIL {issue}");
        }
    }
    if !issues.is_empty() {
        bail!(
            "gms-audit found {} forbidden reference(s); only the Android Auto manifest declaration com.google.android.gms.car.application is allowed",
            issues.len()
        );
    }
    Ok(())
}
