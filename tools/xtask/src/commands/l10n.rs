//! Localization catalog validation and Dart embedding for the Flutter client.
//!
//! Source of truth: `app/lib/l10n/app_ru.arb` (identity map, Russian is the key language) and
//! `app/lib/l10n/app_en.arb` (English translations). `cargo xtask l10n` validates both catalogs
//! and regenerates `app/lib/l10n/l10n_catalog.g.dart`, which embeds the English catalog as a
//! const Dart map so the app switches locales synchronously (no asset I/O at startup or in
//! widget tests).

use std::collections::BTreeMap;
use std::fs;
use std::path::Path;

use anyhow::{anyhow, bail, Context, Result};
use clap::Args;
use regex::Regex;

pub const RU_ARB_REL: &str = "app/lib/l10n/app_ru.arb";
pub const EN_ARB_REL: &str = "app/lib/l10n/app_en.arb";
pub const EMBEDDED_DART_REL: &str = "app/lib/l10n/l10n_catalog.g.dart";

/// Source strings that intentionally stay identical in English (language autonyms).
const ALLOWED_CYRILLIC_IN_EN: &[&str] = &["Русский"];

#[derive(Args, Debug, Default)]
pub struct L10nArgs {
    /// Validate only: fail when a catalog is invalid or the embedded Dart catalog is stale.
    #[arg(long)]
    pub check: bool,
}

pub fn run(root: &Path, args: L10nArgs) -> Result<()> {
    let ru = load_arb(&root.join(RU_ARB_REL))?;
    let en = load_arb(&root.join(EN_ARB_REL))?;
    let issues = validate(&ru, &en);
    if !issues.is_empty() {
        for issue in &issues {
            eprintln!("  - {issue}");
        }
        bail!("l10n catalogs have {} issue(s)", issues.len());
    }
    let embedded = render_embedded(&en);
    let path = root.join(EMBEDDED_DART_REL);
    if args.check {
        let current = fs::read_to_string(&path).unwrap_or_default();
        if normalize_newlines(&current) != embedded {
            bail!(
                "{EMBEDDED_DART_REL} is out of sync with the ARB catalogs; run `cargo xtask l10n`"
            );
        }
        println!(
            "l10n: {} message(s) valid; embedded English catalog in sync",
            en.len()
        );
        return Ok(());
    }
    fs::write(&path, embedded).with_context(|| format!("write {}", path.display()))?;
    println!("l10n: wrote {EMBEDDED_DART_REL} ({} messages)", en.len());
    Ok(())
}

pub fn check(root: &Path) -> Result<()> {
    run(root, L10nArgs { check: true })
}

fn normalize_newlines(text: &str) -> String {
    text.replace("\r\n", "\n")
}

fn load_arb(path: &Path) -> Result<BTreeMap<String, String>> {
    let source = path.display().to_string();
    let raw = fs::read_to_string(path).with_context(|| format!("read {source}"))?;
    parse_arb(&raw, &source)
}

/// Parses one ARB catalog.
///
/// `@@`-prefixed entries (`@@locale` and other file attributes) are not messages and are
/// skipped. A single `@` prefix is ARB metadata syntax, not a message: because message keys
/// double as Russian source strings, such a key would be silently dropped from the embedded
/// catalog (leaving the English UI untranslated), so it is rejected as a hard error.
fn parse_arb(raw: &str, source: &str) -> Result<BTreeMap<String, String>> {
    let value: serde_json::Value =
        serde_json::from_str(raw).with_context(|| format!("parse {source}"))?;
    let object = value
        .as_object()
        .ok_or_else(|| anyhow!("{source}: ARB root must be a JSON object"))?;
    let mut out = BTreeMap::new();
    for (key, value) in object {
        if key.starts_with("@@") {
            continue;
        }
        if key.starts_with('@') {
            bail!("{source}: message key must not start with '@': \"{key}\"");
        }
        let text = value
            .as_str()
            .ok_or_else(|| anyhow!("{source}: \"{key}\" must be a string"))?;
        if text.trim().is_empty() {
            bail!("{source}: \"{key}\" has an empty value");
        }
        out.insert(key.clone(), text.to_string());
    }
    if out.is_empty() {
        bail!("{source}: catalog has no messages");
    }
    Ok(out)
}

fn validate(ru: &BTreeMap<String, String>, en: &BTreeMap<String, String>) -> Vec<String> {
    let mut issues = Vec::new();
    for key in ru.keys() {
        if !en.contains_key(key) {
            issues.push(format!("missing in app_en.arb: \"{key}\""));
        }
    }
    for key in en.keys() {
        if !ru.contains_key(key) {
            issues.push(format!("missing in app_ru.arb: \"{key}\""));
        }
    }
    for (key, value) in ru {
        if value != key {
            issues.push(format!(
                "app_ru.arb must map \"{key}\" to itself, got \"{value}\""
            ));
        }
    }
    let placeholder = Regex::new(r"\{\d+\}").expect("placeholder regex");
    let cyrillic = Regex::new(r"[А-Яа-яЁё]").expect("cyrillic regex");
    let placeholders = |text: &str| {
        let mut found: Vec<&str> = placeholder.find_iter(text).map(|m| m.as_str()).collect();
        found.sort_unstable();
        found.join(",")
    };
    for (key, value) in en {
        if placeholders(key) != placeholders(value) {
            issues.push(format!(
                "placeholder mismatch: \"{key}\" -> \"{value}\" (expected {})",
                placeholders(key)
            ));
        }
        if cyrillic.is_match(value) && !ALLOWED_CYRILLIC_IN_EN.contains(&key.as_str()) {
            issues.push(format!(
                "Cyrillic in English translation: \"{key}\" -> \"{value}\""
            ));
        }
    }
    issues
}

fn render_embedded(en: &BTreeMap<String, String>) -> String {
    let mut out = String::new();
    out.push_str("// GENERATED FILE — do not edit by hand.\n");
    out.push_str("// Source: app/lib/l10n/app_en.arb; regenerate with `cargo xtask l10n`.\n\n");
    out.push_str("// dart format off\n");
    out.push_str("/// English message catalog keyed by the Russian source string.\n");
    out.push_str("const Map<String, String> kEnglishMessages = <String, String>{\n");
    for (key, value) in en {
        out.push_str(&format!(
            "  {}: {},\n",
            dart_string(key),
            dart_string(value)
        ));
    }
    out.push_str("};\n");
    out.push_str("// dart format on\n");
    out
}

fn dart_string(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 2);
    out.push('\'');
    for ch in text.chars() {
        match ch {
            '\\' => out.push_str("\\\\"),
            '\'' => out.push_str("\\'"),
            '$' => out.push_str("\\$"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            other => out.push(other),
        }
    }
    out.push('\'');
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dart_string_escapes_special_characters() {
        assert_eq!(dart_string("Простой"), "'Простой'");
        assert_eq!(dart_string("a'b\\c$d"), "'a\\'b\\\\c\\$d'");
        assert_eq!(dart_string("line1\nline2\t!"), "'line1\\nline2\\t!'");
    }

    #[test]
    fn validate_reports_missing_keys_and_cyrillic() {
        let mut ru = BTreeMap::new();
        ru.insert("Ключ {0}".to_string(), "Ключ {0}".to_string());
        ru.insert("Русский".to_string(), "Русский".to_string());
        ru.insert("Пропуск".to_string(), "Пропуск".to_string());
        let mut en = BTreeMap::new();
        en.insert("Ключ {0}".to_string(), "Key {1}".to_string());
        // Language autonyms intentionally stay identical in the English catalog.
        en.insert("Русский".to_string(), "Русский".to_string());
        let issues = validate(&ru, &en);
        assert!(issues.iter().any(|i| i.contains("placeholder mismatch")));
        assert!(issues
            .iter()
            .any(|i| i.contains("missing in app_en.arb") && i.contains("Пропуск")));
        assert!(!issues.iter().any(|i| i.contains("Cyrillic")));
    }

    #[test]
    fn validate_reports_cyrillic_in_english() {
        let mut ru = BTreeMap::new();
        ru.insert("Кнопка".to_string(), "Кнопка".to_string());
        let mut en = BTreeMap::new();
        en.insert("Кнопка".to_string(), "Кнопка".to_string());
        let issues = validate(&ru, &en);
        assert!(issues.iter().any(|i| i.contains("Cyrillic")));
    }

    #[test]
    fn russian_catalog_must_be_identity() {
        let mut ru = BTreeMap::new();
        ru.insert("Кнопка".to_string(), "Button".to_string());
        let mut en = BTreeMap::new();
        en.insert("Кнопка".to_string(), "Button".to_string());
        let issues = validate(&ru, &en);
        assert!(issues
            .iter()
            .any(|i| i.contains("must map") && i.contains("itself")));
    }

    #[test]
    fn parse_arb_rejects_message_keys_starting_with_at() {
        let raw = r#"{"@@locale": "en", "@handle hint": "@handle hint"}"#;
        let error = parse_arb(raw, "app_en.arb").expect_err("must reject @-prefixed keys");
        let text = error.to_string();
        assert!(
            text.contains("message key must not start with '@'"),
            "unexpected error: {text}"
        );
        assert!(text.contains("@handle hint"), "unexpected error: {text}");
        assert!(text.contains("app_en.arb"), "unexpected error: {text}");
    }

    #[test]
    fn parse_arb_keeps_locale_attribute_and_at_signs_inside_messages() {
        let raw = r#"{
            "@@locale": "en",
            "@@last_modified": "2026-01-01T00:00:00Z",
            "Кнопка": "Button",
            "Введите @handle или ссылку на канал": "Enter an @handle or channel link"
        }"#;
        let messages = parse_arb(raw, "app_en.arb").expect("valid catalog");
        assert_eq!(messages.len(), 2);
        assert_eq!(messages["Кнопка"], "Button");
        assert_eq!(
            messages["Введите @handle или ссылку на канал"],
            "Enter an @handle or channel link"
        );
        assert!(!messages.keys().any(|key| key.starts_with('@')));
    }

    #[test]
    fn parse_arb_still_rejects_empty_and_non_string_values() {
        assert!(parse_arb(r#"{"@@locale": "en"}"#, "app_en.arb").is_err());
        assert!(parse_arb(r#"{"Кнопка": "  "}"#, "app_en.arb").is_err());
        assert!(parse_arb(r#"{"Кнопка": 42}"#, "app_en.arb").is_err());
        assert!(parse_arb(r#"[]"#, "app_en.arb").is_err());
    }
}
