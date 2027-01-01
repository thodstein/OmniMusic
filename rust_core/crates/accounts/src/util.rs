//! Small JSON / time helpers shared by the account adapters.

use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::Value;

/// Reads an integer that may be encoded as a number (integer or float) or a decimal string.
pub fn json_i64(value: Option<&Value>) -> Option<i64> {
    match value? {
        Value::Number(number) => number
            .as_i64()
            .or_else(|| {
                number
                    .as_u64()
                    .map(|raw| i64::try_from(raw).unwrap_or(i64::MAX))
            })
            .or_else(|| number.as_f64().map(|raw| raw as i64)),
        Value::String(text) => text.trim().parse::<i64>().ok(),
        _ => None,
    }
}

/// Reads a non-negative integer that may be encoded as a number or a decimal string.
pub fn json_u64(value: Option<&Value>) -> Option<u64> {
    match value? {
        Value::Number(number) => number.as_u64().or_else(|| {
            number
                .as_i64()
                .and_then(|raw| u64::try_from(raw).ok())
                .or_else(|| {
                    number
                        .as_f64()
                        .filter(|raw| *raw >= 0.0)
                        .map(|raw| raw as u64)
                })
        }),
        Value::String(text) => text.trim().parse::<u64>().ok(),
        _ => None,
    }
}

/// Returns a trimmed non-empty string field, or `None` when the field is absent, null or blank.
pub fn json_non_empty_str(value: Option<&Value>) -> Option<&str> {
    let text = value?.as_str()?.trim();
    if text.is_empty() {
        None
    } else {
        Some(text)
    }
}

/// Collapses whitespace and caps the text to `max_chars` characters (for short error snippets).
pub fn truncate_chars(text: &str, max_chars: usize) -> String {
    let mut out = String::new();
    let mut in_whitespace = false;
    let mut count = 0usize;
    for ch in text.chars() {
        if count >= max_chars {
            break;
        }
        if ch.is_whitespace() {
            if !in_whitespace && !out.is_empty() {
                out.push(' ');
                count += 1;
            }
            in_whitespace = true;
        } else {
            in_whitespace = false;
            out.push(ch);
            count += 1;
        }
    }
    out.trim().to_string()
}

/// Epoch milliseconds as used by `core_models::now_ms`.
pub fn now_ms() -> i64 {
    core_models::now_ms()
}

/// Current Unix time in whole seconds.
pub fn now_unix_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|elapsed| elapsed.as_secs())
        .unwrap_or(0)
}

/// Builds a URL from a base string, extra path segments and ordered query pairs.
pub fn build_url(base: &str, segments: &[&str], query: &[(&str, &str)]) -> Result<String, String> {
    let mut url = url::Url::parse(base).map_err(|err| {
        format!(
            "invalid endpoint URL {}: {err}",
            network::redacted_url(base)
        )
    })?;
    if !segments.is_empty() {
        let mut path = url
            .path_segments_mut()
            .map_err(|_| format!("invalid endpoint URL {}", network::redacted_url(base)))?;
        for segment in segments {
            path.push(segment);
        }
    }
    if !query.is_empty() {
        let mut pairs = url.query_pairs_mut();
        for (key, value) in query {
            pairs.append_pair(key, value);
        }
    }
    Ok(url.into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn json_i64_accepts_numbers_and_strings() {
        assert_eq!(json_i64(Some(&json!(1234))), Some(1234));
        assert_eq!(json_i64(Some(&json!(" 99 "))), Some(99));
        assert_eq!(json_i64(Some(&json!(12.5))), Some(12));
        assert_eq!(json_i64(Some(&json!(null))), None);
        assert_eq!(json_i64(None), None);
    }

    #[test]
    fn truncate_chars_collapses_whitespace_and_caps_length() {
        let text = format!("  hello \n world {}", "x".repeat(50));
        let short = truncate_chars(&text, 20);
        assert!(short.starts_with("hello world"));
        assert!(short.chars().count() <= 20);
    }

    #[test]
    fn build_url_appends_segments_and_query() {
        let url = build_url(
            "https://example.invalid/api/v1",
            &["track", "id1"],
            &[("format", "json"), ("limit", "5")],
        )
        .expect("valid url");
        assert_eq!(
            url,
            "https://example.invalid/api/v1/track/id1?format=json&limit=5"
        );
    }
}
