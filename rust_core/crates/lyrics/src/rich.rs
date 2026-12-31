//! Word-level lyrics parsing (TTML / YRC), offset adjustment and romanization.
//!
//! Supports Apple Music style TTML (`<p begin=... end=...><span begin=... end=...>word</span></p>`),
//! QQ Music YRC (`[start,duration](wordStart,wordDuration,word)...`) and LRC fallback.
//! All operations are deterministic and network-free.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LyricsWord {
    pub start_ms: u64,
    pub end_ms: u64,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LyricsRichLine {
    pub start_ms: u64,
    pub end_ms: u64,
    pub text: String,
    #[serde(default)]
    pub words: Vec<LyricsWord>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LyricsRich {
    /// `ttml`, `yrc`, `lrc` or `plain`.
    pub format: String,
    pub lines: Vec<LyricsRichLine>,
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub artist: Option<String>,
}

/// Parses a timestamp in TTML/YRC header formats (`HH:MM:SS.mmm`, `MM:SS.mmm`, `SS.mmm`, or
/// plain milliseconds when `bare_ms` is true) into milliseconds.
fn parse_clock(raw: &str, bare_ms: bool) -> Option<u64> {
    let text = raw.trim();
    if text.is_empty() {
        return None;
    }
    if bare_ms && !text.contains(':') && !text.contains('.') {
        return text.parse::<u64>().ok();
    }
    let parts: Vec<&str> = text.split(':').collect();
    match parts.as_slice() {
        [seconds] => parse_seconds(seconds),
        [minutes, seconds] => {
            let m: u64 = minutes.trim().parse().ok()?;
            Some(m.checked_mul(60_000)? + parse_seconds(seconds)?)
        }
        [hours, minutes, seconds] => {
            let h: u64 = hours.trim().parse().ok()?;
            let m: u64 = minutes.trim().parse().ok()?;
            Some(h.checked_mul(3_600_000)? + m.checked_mul(60_000)? + parse_seconds(seconds)?)
        }
        _ => None,
    }
}

fn parse_seconds(raw: &str) -> Option<u64> {
    let text = raw.trim().replace(',', ".");
    if text.is_empty() {
        return None;
    }
    let (sec, frac) = match text.split_once('.') {
        Some((sec, frac)) => (sec, Some(frac)),
        None => (text.as_str(), None),
    };
    let seconds: u64 = sec.trim().parse().ok()?;
    let millis = match frac {
        Some(frac) => {
            let digits: String = frac.chars().take(3).collect();
            let padded = format!("{digits:0<3}");
            padded.parse::<u64>().unwrap_or(0)
        }
        None => 0,
    };
    Some(seconds.checked_mul(1000)? + millis)
}

fn decode_entities(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(index) = rest.find('&') {
        out.push_str(&rest[..index]);
        let after = &rest[index..];
        let Some(end) = after.find(';') else {
            out.push_str(after);
            return out;
        };
        let entity = &after[1..end];
        let decoded = match entity {
            "amp" => Some('&'),
            "lt" => Some('<'),
            "gt" => Some('>'),
            "quot" => Some('"'),
            "apos" => Some('\''),
            "nbsp" => Some(' '),
            _ if entity.starts_with("#x") || entity.starts_with("#X") => {
                u32::from_str_radix(&entity[2..], 16)
                    .ok()
                    .and_then(char::from_u32)
            }
            _ if entity.starts_with('#') => {
                entity[1..].parse::<u32>().ok().and_then(char::from_u32)
            }
            _ => None,
        };
        match decoded {
            Some(ch) => out.push(ch),
            None => {
                out.push('&');
                out.push_str(entity);
                out.push(';');
            }
        }
        rest = &after[end + 1..];
    }
    out.push_str(rest);
    out
}

/// Extracts an XML attribute value from a tag body (attributes may be single- or double-quoted).
fn attr(tag: &str, name: &str) -> Option<String> {
    let bytes = tag.as_bytes();
    let needle = name.as_bytes();
    let mut i = 0;
    while i + needle.len() <= bytes.len() {
        if &bytes[i..i + needle.len()] == needle {
            let before_ok = i == 0 || matches!(bytes[i - 1], b' ' | b'\t' | b'\n' | b'\r');
            let after = i + needle.len();
            let after_ok =
                after < bytes.len() && matches!(bytes[after], b'=' | b' ' | b'\t' | b'\n' | b'\r');
            if before_ok && after_ok {
                let mut j = after;
                while j < bytes.len() && bytes[j].is_ascii_whitespace() {
                    j += 1;
                }
                if j < bytes.len() && bytes[j] == b'=' {
                    j += 1;
                    while j < bytes.len() && bytes[j].is_ascii_whitespace() {
                        j += 1;
                    }
                    if j < bytes.len() && (bytes[j] == b'"' || bytes[j] == b'\'') {
                        let quote = bytes[j] as char;
                        let start = j + 1;
                        let mut k = start;
                        while k < bytes.len() && bytes[k] as char != quote {
                            k += 1;
                        }
                        if k <= bytes.len() {
                            return Some(decode_entities(&tag[start..k]));
                        }
                    }
                }
            }
        }
        i += 1;
    }
    None
}

fn strip_tags(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut in_tag = false;
    for ch in text.chars() {
        match ch {
            '<' => in_tag = true,
            '>' => in_tag = false,
            _ if !in_tag => out.push(ch),
            _ => {}
        }
    }
    decode_entities(&out)
}

/// Parses TTML word-level lyrics. Tolerates namespaces, `<br/>`, nested spans and missing
/// `end` (falls back to `dur` or the next line start / a 2 second default).
pub fn parse_ttml(text: &str) -> Vec<LyricsRichLine> {
    let mut lines = Vec::new();
    let mut title = None;
    let mut artist = None;
    // Metadata elements can appear before/after the paragraphs.
    if let Some(start) = text.find("ttm:title") {
        if let Some(open_end) = text[start..].find('>') {
            let after = &text[start + open_end + 1..];
            if let Some(end) = after.find("</") {
                title = Some(strip_tags(&after[..end]).trim().to_string());
            }
        }
    }
    if let Some(start) = text.find("ttm:agent") {
        if let Some(open_end) = text[start..].find('>') {
            let after = &text[start + open_end + 1..];
            if let Some(end) = after.find("</") {
                let value = strip_tags(&after[..end]);
                if !value.trim().is_empty() {
                    artist = Some(value.trim().to_string());
                }
            }
        }
    }

    let mut cursor = 0usize;
    while let Some(rel) = text[cursor..].find("<p") {
        let tag_start = cursor + rel;
        let after_name = tag_start + 2;
        if after_name < text.len() {
            let next = text.as_bytes()[after_name];
            if !matches!(next, b' ' | b'\t' | b'\n' | b'\r' | b'>' | b'/') {
                cursor = after_name;
                continue;
            }
        }
        let Some(open_rel) = text[tag_start..].find('>') else {
            break;
        };
        let open_end = tag_start + open_rel;
        let open_tag = &text[tag_start..=open_end];
        let body_start = open_end + 1;
        let Some(close_rel) = text[body_start..].find("</p>") else {
            break;
        };
        let body_end = body_start + close_rel;
        let body = &text[body_start..body_end];
        cursor = body_end + 4;

        let line_start = attr(open_tag, "begin").and_then(|v| parse_clock(&v, false));
        let Some(start_ms) = line_start else {
            continue;
        };
        let mut end_ms = attr(open_tag, "end").and_then(|v| parse_clock(&v, false));
        if end_ms.is_none() {
            end_ms = attr(open_tag, "dur")
                .and_then(|v| parse_clock(&v, false))
                .map(|dur| start_ms.saturating_add(dur));
        }

        // Walk spans inside the paragraph; text outside spans is treated as one word.
        let mut words = Vec::new();
        let mut span_cursor = 0usize;
        while let Some(span_rel) = body[span_cursor..].find("<span") {
            let span_tag_start = span_cursor + span_rel;
            let Some(span_open_rel) = body[span_tag_start..].find('>') else {
                break;
            };
            let span_open_end = span_tag_start + span_open_rel;
            let span_tag = &body[span_tag_start..=span_open_end];
            let Some(span_close_rel) = body[span_open_end + 1..].find("</span>") else {
                break;
            };
            let span_body = &body[span_open_end + 1..span_open_end + 1 + span_close_rel];
            span_cursor = span_open_end + 1 + span_close_rel + 7;
            let word_text = strip_tags(span_body);
            if word_text.is_empty() {
                continue;
            }
            let w_start = attr(span_tag, "begin")
                .and_then(|v| parse_clock(&v, false))
                .unwrap_or(start_ms);
            let w_end = attr(span_tag, "end")
                .and_then(|v| parse_clock(&v, false))
                .or_else(|| {
                    attr(span_tag, "dur")
                        .and_then(|v| parse_clock(&v, false))
                        .map(|dur| w_start.saturating_add(dur))
                })
                .unwrap_or(w_start.saturating_add(500));
            words.push(LyricsWord {
                start_ms: w_start,
                end_ms: w_end.max(w_start),
                text: word_text,
            });
        }
        let line_text = strip_tags(body);
        if words.is_empty() {
            if line_text.trim().is_empty() {
                continue;
            }
            words.push(LyricsWord {
                start_ms,
                end_ms: end_ms.unwrap_or(start_ms + 2_000),
                text: line_text.trim().to_string(),
            });
        }
        let computed_end = end_ms.unwrap_or_else(|| {
            words
                .iter()
                .map(|w| w.end_ms)
                .max()
                .unwrap_or(start_ms + 2_000)
                .max(start_ms)
        });
        lines.push(LyricsRichLine {
            start_ms,
            end_ms: computed_end,
            text: line_text.trim().to_string(),
            words,
        });
    }
    // Fill missing line ends from the next line start.
    for i in 0..lines.len() {
        if lines[i].end_ms <= lines[i].start_ms {
            let next_start = lines.get(i + 1).map(|l| l.start_ms);
            lines[i].end_ms = next_start
                .filter(|next| *next > lines[i].start_ms)
                .unwrap_or(lines[i].start_ms + 2_000);
        }
    }
    let _ = (title, artist);
    lines
}

/// Parses QQ Music YRC word-level lyrics (`[lineStart,lineDuration](wStart,wDur,word)...`).
pub fn parse_yrc(text: &str) -> Vec<LyricsRichLine> {
    let mut lines = Vec::new();
    for raw in text.lines() {
        let line = raw.trim();
        if line.is_empty() || !line.starts_with('[') {
            continue;
        }
        let Some(header_end) = line.find(']') else {
            continue;
        };
        let header = &line[1..header_end];
        let Some((start_raw, dur_raw)) = header.split_once(',') else {
            continue;
        };
        let Ok(start_ms) = start_raw.trim().parse::<u64>() else {
            continue;
        };
        let Ok(dur_ms) = dur_raw.trim().parse::<u64>() else {
            continue;
        };
        let mut words = Vec::new();
        let mut rest = &line[header_end + 1..];
        while let Some(open) = rest.find('(') {
            let after_open = &rest[open + 1..];
            let Some(close) = after_open.find(')') else {
                break;
            };
            let inner = &after_open[..close];
            let mut parts = inner.split(',');
            let w_start = parts.next().and_then(|v| v.trim().parse::<u64>().ok());
            let w_dur = parts.next().and_then(|v| v.trim().parse::<u64>().ok());
            let word: String = parts.collect::<Vec<_>>().join(",");
            if let (Some(w_start), Some(w_dur)) = (w_start, w_dur) {
                let decoded = decode_entities(&word);
                if !decoded.is_empty() {
                    words.push(LyricsWord {
                        start_ms: w_start.max(start_ms),
                        end_ms: w_start.saturating_add(w_dur).max(w_start),
                        text: decoded,
                    });
                }
            }
            rest = &after_open[close + 1..];
        }
        if words.is_empty() {
            continue;
        }
        let text_line: String = words.iter().map(|w| w.text.as_str()).collect();
        let end_ms = words
            .iter()
            .map(|w| w.end_ms)
            .max()
            .unwrap_or(start_ms + dur_ms)
            .max(start_ms);
        lines.push(LyricsRichLine {
            start_ms,
            end_ms: if dur_ms > 0 {
                end_ms.max(start_ms + dur_ms)
            } else {
                end_ms
            },
            text: text_line.trim().to_string(),
            words,
        });
    }
    lines.sort_by_key(|l| l.start_ms);
    lines
}

fn parse_lrc_lines(text: &str) -> Vec<LyricsRichLine> {
    let mut lines = Vec::new();
    for raw in text.lines() {
        let trimmed = raw.trim();
        if !trimmed.starts_with('[') {
            continue;
        }
        let Some(end) = trimmed.find(']') else {
            continue;
        };
        let tag = &trimmed[1..end];
        let Some(ms) = crate::parse_lrc_time(tag) else {
            continue;
        };
        let body = trimmed[end + 1..].trim();
        if body.is_empty() {
            continue;
        }
        lines.push(LyricsRichLine {
            start_ms: ms,
            end_ms: ms,
            text: body.to_string(),
            words: Vec::new(),
        });
    }
    lines.sort_by_key(|l| l.start_ms);
    for i in 0..lines.len() {
        let next = lines.get(i + 1).map(|l| l.start_ms);
        let end = next
            .filter(|n| *n > lines[i].start_ms)
            .unwrap_or(lines[i].start_ms + 2_000);
        lines[i].end_ms = end;
    }
    lines
}

/// Auto-detects TTML / YRC / LRC / plain text and returns rich lines.
pub fn parse_rich_lyrics(text: &str) -> LyricsRich {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return LyricsRich {
            format: "plain".into(),
            lines: Vec::new(),
            title: None,
            artist: None,
        };
    }
    let looks_ttml = trimmed.contains("<tt")
        || trimmed.contains("<p begin")
        || (trimmed.contains("<p ") && trimmed.contains("</p>"));
    if looks_ttml {
        let lines = parse_ttml(trimmed);
        if !lines.is_empty() {
            return LyricsRich {
                format: "ttml".into(),
                lines,
                title: extract_meta(trimmed, "ttm:title"),
                artist: extract_meta(trimmed, "ttm:agent"),
            };
        }
    }
    let looks_yrc = trimmed
        .lines()
        .any(|line| line.trim().starts_with('[') && line.contains("(") && line.contains(")"));
    if looks_yrc {
        let lines = parse_yrc(trimmed);
        if !lines.is_empty() {
            return LyricsRich {
                format: "yrc".into(),
                lines,
                title: extract_bracket_meta(trimmed, "ti"),
                artist: extract_bracket_meta(trimmed, "ar"),
            };
        }
    }
    let lrc = parse_lrc_lines(trimmed);
    if !lrc.is_empty() {
        return LyricsRich {
            format: "lrc".into(),
            lines: lrc,
            title: extract_bracket_meta(trimmed, "ti"),
            artist: extract_bracket_meta(trimmed, "ar"),
        };
    }
    let lines = trimmed
        .lines()
        .filter(|l| !l.trim().is_empty())
        .enumerate()
        .map(|(i, l)| LyricsRichLine {
            start_ms: (i as u64) * 2_000,
            end_ms: (i as u64 + 1) * 2_000,
            text: l.trim().to_string(),
            words: Vec::new(),
        })
        .collect();
    LyricsRich {
        format: "plain".into(),
        lines,
        title: None,
        artist: None,
    }
}

fn extract_meta(text: &str, tag: &str) -> Option<String> {
    let start = text.find(tag)?;
    let open_end = text[start..].find('>')?;
    let after = &text[start + open_end + 1..];
    let end = after.find("</")?;
    let value = strip_tags(&after[..end]).trim().to_string();
    (!value.is_empty()).then_some(value)
}

fn extract_bracket_meta(text: &str, key: &str) -> Option<String> {
    let prefix = format!("[{key}:");
    for line in text.lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix(&prefix) {
            if let Some(value) = rest.strip_suffix(']') {
                let value = value.trim().to_string();
                if !value.is_empty() {
                    return Some(value);
                }
            }
        }
    }
    None
}

/// Shifts all line/word timestamps by `offset_ms` (positive delays, negative advances),
/// clamping at zero. Returns new lines.
pub fn apply_lyrics_offset(lines: &[LyricsRichLine], offset_ms: i64) -> Vec<LyricsRichLine> {
    let shift = |ms: u64| -> u64 {
        let shifted = ms as i64 + offset_ms;
        shifted.max(0) as u64
    };
    lines
        .iter()
        .map(|line| {
            let mut next = line.clone();
            next.start_ms = shift(line.start_ms);
            next.end_ms = shift(line.end_ms).max(next.start_ms);
            for word in &mut next.words {
                word.start_ms = shift(word.start_ms).clamp(next.start_ms, next.end_ms);
                word.end_ms = shift(word.end_ms).max(word.start_ms).min(next.end_ms);
            }
            next
        })
        .collect()
}

/// Returns the index of the currently active line for `position_ms` (binary search).
pub fn active_line_at(lines: &[LyricsRichLine], position_ms: u64) -> Option<usize> {
    if lines.is_empty() {
        return None;
    }
    // Last line whose start_ms <= position_ms; offsets can make lines unsorted, so scan when needed.
    let mut active = None;
    let mut sorted = true;
    for (i, line) in lines.iter().enumerate() {
        if i > 0 && line.start_ms < lines[i - 1].start_ms {
            sorted = false;
            break;
        }
        if line.start_ms <= position_ms {
            active = Some(i);
        } else if sorted {
            break;
        }
    }
    if !sorted {
        active = lines
            .iter()
            .enumerate()
            .filter(|(_, l)| l.start_ms <= position_ms)
            .max_by_key(|(i, l)| (l.start_ms, *i))
            .map(|(i, _)| i);
    }
    active.filter(|idx| position_ms <= lines[*idx].end_ms)
}

// ---------------------------------------------------------------------------------------------
// Romanization
// ---------------------------------------------------------------------------------------------

fn romanize_cyrillic_char(ch: char, next: Option<char>) -> Option<String> {
    let lower = ch.to_lowercase().next().unwrap_or(ch);
    let upper = ch.is_uppercase();
    let mut out = match lower {
        'а' => "a".to_string(),
        'б' => "b".to_string(),
        'в' => "v".to_string(),
        'г' => "g".to_string(),
        'д' => "d".to_string(),
        'е' => {
            let starts = next.is_none()
                || matches!(next, Some(' ') | Some('\t') | Some('\n'))
                || next.is_none_or(|n| "аеёиоуыэюя".contains(n.to_ascii_lowercase()));
            if starts {
                "ye".into()
            } else {
                "e".into()
            }
        }
        'ё' => "yo".to_string(),
        'ж' => "zh".to_string(),
        'з' => "z".to_string(),
        'и' => "i".to_string(),
        'й' => "y".to_string(),
        'к' => "k".to_string(),
        'л' => "l".to_string(),
        'м' => "m".to_string(),
        'н' => "n".to_string(),
        'о' => "o".to_string(),
        'п' => "p".to_string(),
        'р' => "r".to_string(),
        'с' => "s".to_string(),
        'т' => "t".to_string(),
        'у' => "u".to_string(),
        'ф' => "f".to_string(),
        'х' => "kh".to_string(),
        'ц' => "ts".to_string(),
        'ч' => "ch".to_string(),
        'ш' => "sh".to_string(),
        'щ' => "shch".to_string(),
        'ъ' => String::new(),
        'ы' => "y".to_string(),
        'ь' => String::new(),
        'э' => "e".to_string(),
        'ю' => "yu".to_string(),
        'я' => "ya".to_string(),
        _ => return None,
    };
    if upper {
        let mut chars = out.chars();
        if let Some(first) = chars.next() {
            out = format!("{}{}", first.to_uppercase(), chars.as_str());
        }
    }
    Some(out)
}

const KANA_ROMAJI: &[(&str, &str)] = &[
    ("きゃ", "kya"),
    ("きゅ", "kyu"),
    ("きょ", "kyo"),
    ("しゃ", "sha"),
    ("しゅ", "shu"),
    ("しょ", "sho"),
    ("ちゃ", "cha"),
    ("ちゅ", "chu"),
    ("ちょ", "cho"),
    ("にゃ", "nya"),
    ("にゅ", "nyu"),
    ("にょ", "nyo"),
    ("ひゃ", "hya"),
    ("ひゅ", "hyu"),
    ("ひょ", "hyo"),
    ("みゃ", "mya"),
    ("みゅ", "myu"),
    ("みょ", "myo"),
    ("りゃ", "rya"),
    ("りゅ", "ryu"),
    ("りょ", "ryo"),
    ("ぎゃ", "gya"),
    ("ぎゅ", "gyu"),
    ("ぎょ", "gyo"),
    ("じゃ", "ja"),
    ("じゅ", "ju"),
    ("じょ", "jo"),
    ("びゃ", "bya"),
    ("びゅ", "byu"),
    ("びょ", "byo"),
    ("ぴゃ", "pya"),
    ("ぴゅ", "pyu"),
    ("ぴょ", "pyo"),
    ("あ", "a"),
    ("い", "i"),
    ("う", "u"),
    ("え", "e"),
    ("お", "o"),
    ("か", "ka"),
    ("き", "ki"),
    ("く", "ku"),
    ("け", "ke"),
    ("こ", "ko"),
    ("さ", "sa"),
    ("し", "shi"),
    ("す", "su"),
    ("せ", "se"),
    ("そ", "so"),
    ("た", "ta"),
    ("ち", "chi"),
    ("つ", "tsu"),
    ("て", "te"),
    ("と", "to"),
    ("な", "na"),
    ("に", "ni"),
    ("ぬ", "nu"),
    ("ね", "ne"),
    ("の", "no"),
    ("は", "ha"),
    ("ひ", "hi"),
    ("ふ", "fu"),
    ("へ", "he"),
    ("ほ", "ho"),
    ("ま", "ma"),
    ("み", "mi"),
    ("む", "mu"),
    ("め", "me"),
    ("も", "mo"),
    ("や", "ya"),
    ("ゆ", "yu"),
    ("よ", "yo"),
    ("ら", "ra"),
    ("り", "ri"),
    ("る", "ru"),
    ("れ", "re"),
    ("ろ", "ro"),
    ("わ", "wa"),
    ("を", "o"),
    ("ん", "n"),
    ("が", "ga"),
    ("ぎ", "gi"),
    ("ぐ", "gu"),
    ("げ", "ge"),
    ("ご", "go"),
    ("ざ", "za"),
    ("じ", "ji"),
    ("ず", "zu"),
    ("ぜ", "ze"),
    ("ぞ", "zo"),
    ("だ", "da"),
    ("ぢ", "ji"),
    ("づ", "zu"),
    ("で", "de"),
    ("ど", "do"),
    ("ば", "ba"),
    ("び", "bi"),
    ("ぶ", "bu"),
    ("べ", "be"),
    ("ぼ", "bo"),
    ("ぱ", "pa"),
    ("ぴ", "pi"),
    ("ぷ", "pu"),
    ("ぺ", "pe"),
    ("ぽ", "po"),
];

fn katakana_romaji(c: char) -> Option<String> {
    let hira = match c as u32 {
        0x30A1..=0x30F6 => char::from_u32(c as u32 - 0x60).unwrap_or(c),
        _ => c,
    };
    for (kana, romaji) in KANA_ROMAJI {
        if kana.chars().count() == 1 && kana.starts_with(hira) {
            return Some((*romaji).to_string());
        }
    }
    if hira == 'ー' {
        return Some(String::new());
    }
    None
}

/// Romanizes Cyrillic, Japanese kana and Chinese (pinyin) text, keeping Latin/digits/punctuation
/// intact. Used for the romanized lyrics view.
pub fn romanize_text(text: &str) -> String {
    use pinyin::ToPinyin;
    let mut out = String::with_capacity(text.len() * 2);
    let chars: Vec<char> = text.chars().collect();
    let mut i = 0;
    while i < chars.len() {
        let ch = chars[i];
        let next = chars.get(i + 1).copied();
        if let Some(roma) = romanize_cyrillic_char(ch, next) {
            out.push_str(&roma);
            i += 1;
            continue;
        }
        // Two-character yōon kana first (hiragana or katakana).
        if i + 1 < chars.len() {
            let pair = format!("{}{}", ch, chars[i + 1]);
            let normalized = if (0x30A1..=0x30F6).contains(&(ch as u32))
                || (0x30A1..=0x30F6).contains(&(chars[i + 1] as u32))
            {
                pair.chars()
                    .map(|c| {
                        if (0x30A1..=0x30F6).contains(&(c as u32)) {
                            char::from_u32(c as u32 - 0x60).unwrap_or(c)
                        } else {
                            c
                        }
                    })
                    .collect::<String>()
            } else {
                pair
            };
            if let Some((_, romaji)) = KANA_ROMAJI
                .iter()
                .find(|(kana, _)| kana.chars().count() == 2 && *kana == normalized)
            {
                out.push_str(romaji);
                i += 2;
                continue;
            }
        }
        if let Some(roma) = katakana_romaji(ch) {
            out.push_str(&roma);
            i += 1;
            continue;
        }
        if let Some(pinyin) = ch.to_pinyin() {
            out.push_str(pinyin.plain());
            i += 1;
            continue;
        }
        out.push(ch);
        i += 1;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_ttml_words_and_metadata() {
        let ttml = r#"<?xml version="1.0" encoding="UTF-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
  <head>
    <metadata>
      <ttm:title>Test Song</ttm:title>
      <ttm:agent type="person">Test Artist</ttm:agent>
    </metadata>
  </head>
  <body><div>
    <p begin="00:00:01.000" end="00:00:03.500" ttm:agent="v1">
      <span begin="00:00:01.000" end="00:00:01.500">Hello</span>
      <span begin="00:00:01.500" end="00:00:02.200">world &amp; friends</span>
    </p>
    <p begin="00:00:04.000" dur="2.000">Second line</p>
  </div></body>
</tt>"#;
        let lines = parse_ttml(ttml);
        assert_eq!(lines.len(), 2);
        assert_eq!(lines[0].start_ms, 1000);
        assert_eq!(lines[0].end_ms, 3500);
        assert_eq!(lines[0].words.len(), 2);
        assert_eq!(lines[0].words[0].text, "Hello");
        assert_eq!(lines[0].words[1].text, "world & friends");
        assert_eq!(lines[0].words[1].end_ms, 2200);
        assert_eq!(lines[1].start_ms, 4000);
        assert_eq!(lines[1].end_ms, 6000);
        assert_eq!(lines[1].text, "Second line");
        let rich = parse_rich_lyrics(ttml);
        assert_eq!(rich.format, "ttml");
        assert_eq!(rich.title.as_deref(), Some("Test Song"));
    }

    #[test]
    fn parses_yrc_word_level() {
        let yrc = "[ti:Yrc Song]\n[ar:Yrc Artist]\n[1000,2500](1000,500,Hel)(1500,500,lo )(2000,1200,world)\n[4000,1000](4000,1000,Line2)\n";
        let rich = parse_rich_lyrics(yrc);
        assert_eq!(rich.format, "yrc");
        assert_eq!(rich.title.as_deref(), Some("Yrc Song"));
        assert_eq!(rich.lines.len(), 2);
        assert_eq!(rich.lines[0].words.len(), 3);
        assert_eq!(rich.lines[0].words[1].text, "lo ");
        assert_eq!(rich.lines[0].words[2].end_ms, 3200);
        assert_eq!(rich.lines[0].text, "Hello world");
        assert_eq!(rich.lines[1].start_ms, 4000);
        assert_eq!(rich.lines[1].end_ms, 5000);
    }

    #[test]
    fn falls_back_to_lrc_and_plain() {
        let lrc = "[00:01.00]First\n[00:03.50]Second\n";
        let rich = parse_rich_lyrics(lrc);
        assert_eq!(rich.format, "lrc");
        assert_eq!(rich.lines.len(), 2);
        assert_eq!(rich.lines[0].start_ms, 1000);
        assert_eq!(rich.lines[0].end_ms, 3500);
        assert_eq!(rich.lines[1].end_ms, 5500);
        let plain = parse_rich_lyrics("One\nTwo");
        assert_eq!(plain.format, "plain");
        assert_eq!(plain.lines.len(), 2);
    }

    #[test]
    fn applies_offset_and_finds_active_line() {
        let lines = parse_rich_lyrics("[00:01.00]A\n[00:03.00]B\n").lines;
        let shifted = apply_lyrics_offset(&lines, 500);
        assert_eq!(shifted[0].start_ms, 1500);
        assert_eq!(shifted[0].end_ms, 3500);
        assert_eq!(shifted[1].start_ms, 3500);
        let advanced = apply_lyrics_offset(&lines, -5000);
        assert_eq!(advanced[0].start_ms, 0);
        assert_eq!(advanced[0].end_ms, 0);
        assert_eq!(active_line_at(&shifted, 2000), Some(0));
        assert_eq!(active_line_at(&shifted, 4000), Some(1));
        assert_eq!(active_line_at(&shifted, 600), None);
    }

    #[test]
    fn romanizes_cyrillic_kana_and_chinese() {
        let ru = romanize_text("Привет, мир!");
        assert!(ru.starts_with("Privet, mir!"), "got {ru}");
        let ja = romanize_text("こんにちは");
        assert_eq!(ja, "konnichiha");
        let zh = romanize_text("你好");
        assert!(!zh.is_empty());
        assert!(zh.is_ascii(), "got {zh}");
        assert_eq!(romanize_text("Already Latin 123"), "Already Latin 123");
    }
}
