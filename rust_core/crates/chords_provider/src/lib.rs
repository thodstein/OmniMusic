//! Chords and guitar tabs: ChordPro/plain-text parser, transposition, guitar fret diagrams and
//! optional AmDm public web fetch (no account).

use std::collections::HashMap;

use core_models::{ChordDiagram, ChordSheet};
use network::NetworkClient;
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};

const NOTES_SHARP: [&str; 12] = [
    "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B",
];

/// Parses ChordPro or plain chord-over-lyrics text into a `ChordSheet`.
pub fn parse_chord_sheet(input: &str, source: &str) -> ChordSheet {
    let mut title = String::new();
    let mut artist = String::new();
    let mut key: Option<String> = None;
    let mut capo: Option<u8> = None;
    let mut content_lines = Vec::new();
    for line in input.lines() {
        let trimmed = line.trim();
        if trimmed.starts_with('{') && trimmed.ends_with('}') {
            let inner = &trimmed[1..trimmed.len() - 1];
            if let Some((tag, value)) = inner.split_once(':') {
                let tag = tag.trim().to_ascii_lowercase();
                let value = value.trim().to_string();
                match tag.as_str() {
                    "title" | "t" => title = value,
                    "artist" | "st" | "subtitle" => artist = value,
                    "key" => key = Some(value),
                    "capo" => capo = value.parse().ok(),
                    "comment" | "c" => {}
                    _ => {}
                }
                continue;
            }
        }
        content_lines.push(line.to_string());
    }
    let mut content = content_lines.join("\n");
    if let Some(c) = capo {
        // Keep capo hint visible to the UI while transposition works on written chords.
        content = format!("{{capo:{c}}}\n{content}");
    }
    let diagrams = extract_chords(&content)
        .into_iter()
        .map(|name| guitar_diagram(&name))
        .collect();
    ChordSheet {
        title,
        artist,
        original_key: key,
        content,
        format: "chordpro".into(),
        source: source.to_string(),
        diagrams,
    }
}

/// Extracts unique chord names from `[Chord]` markers in order.
pub fn extract_chords(content: &str) -> Vec<String> {
    let mut chords = Vec::new();
    let mut rest = content;
    while let Some(start) = rest.find('[') {
        let after = &rest[start + 1..];
        let Some(end) = after.find(']') else { break };
        let token = after[..end].trim();
        if is_chord_token(token) && !chords.iter().any(|c: &String| c == token) {
            chords.push(token.to_string());
        }
        rest = &after[end + 1..];
    }
    chords
}

fn is_chord_token(token: &str) -> bool {
    !token.is_empty()
        && token.len() <= 12
        && token
            .chars()
            .next()
            .is_some_and(|c| ('A'..='G').contains(&c))
        && token.chars().all(|c| {
            c.is_ascii_alphanumeric() || matches!(c, '#' | 'b' | '/' | '+' | '-' | '(' | ')')
        })
}

/// Transposes a chord name by `semitones` (-12..+12), preserving quality and slash bass.
pub fn transpose_chord(chord: &str, semitones: i32) -> String {
    let semitones = semitones.rem_euclid(12);
    if semitones == 0 {
        return chord.to_string();
    }
    let (main, bass) = match chord.split_once('/') {
        Some((m, b)) => (m, Some(b)),
        None => (chord, None),
    };
    let shifted_main = transpose_single(main, semitones);
    match bass {
        Some(b) => format!("{shifted_main}/{}", transpose_single(b, semitones)),
        None => shifted_main,
    }
}

fn transpose_single(token: &str, semitones: i32) -> String {
    let mut chars = token.chars();
    let Some(letter) = chars.next() else {
        return token.to_string();
    };
    let mut root = letter.to_ascii_uppercase().to_string();
    let mut rest = chars.as_str();
    if rest.starts_with('#') || rest.starts_with('b') {
        root.push(rest.chars().next().unwrap());
        rest = &rest[1..];
    }
    let Some(index) = note_index(&root) else {
        return token.to_string();
    };
    let shifted = NOTES_SHARP[(index + semitones.rem_euclid(12) as usize) % 12];
    format!("{shifted}{rest}")
}

fn note_index(note: &str) -> Option<usize> {
    let normalized = note.replace('♯', "#").replace('♭', "b");
    let idx = match normalized.as_str() {
        "C" | "B#" => 0,
        "C#" | "Db" => 1,
        "D" => 2,
        "D#" | "Eb" => 3,
        "E" | "Fb" => 4,
        "F" | "E#" => 5,
        "F#" | "Gb" => 6,
        "G" => 7,
        "G#" | "Ab" => 8,
        "A" => 9,
        "A#" | "Bb" => 10,
        "B" | "Cb" => 11,
        _ => return None,
    };
    Some(idx)
}

/// Transposes every `[Chord]` marker and optional `{key:...}` directive in a sheet.
pub fn transpose_sheet(sheet: &ChordSheet, semitones: i32) -> ChordSheet {
    let mut out = String::new();
    let mut rest = sheet.content.as_str();
    while let Some(start) = rest.find('[') {
        out.push_str(&rest[..start]);
        let after = &rest[start + 1..];
        let Some(end) = after.find(']') else {
            out.push('[');
            out.push_str(after);
            rest = "";
            break;
        };
        let token = &after[..end];
        if is_chord_token(token.trim()) {
            out.push('[');
            out.push_str(&transpose_chord(token.trim(), semitones));
            out.push(']');
        } else {
            out.push('[');
            out.push_str(token);
            out.push(']');
        }
        rest = &after[end + 1..];
    }
    out.push_str(rest);
    let original_key = sheet
        .original_key
        .as_deref()
        .map(|k| transpose_single(k, semitones.rem_euclid(12)));
    let diagrams = extract_chords(&out)
        .into_iter()
        .map(|name| guitar_diagram(&name))
        .collect();
    ChordSheet {
        title: sheet.title.clone(),
        artist: sheet.artist.clone(),
        original_key,
        content: out,
        format: sheet.format.clone(),
        source: sheet.source.clone(),
        diagrams,
    }
}

/// Computes a six-string guitar diagram (`-1` muted, `0` open, frets from low E to high E).
pub fn guitar_diagram(chord: &str) -> ChordDiagram {
    let main = chord.split('/').next().unwrap_or(chord).trim();
    let known: HashMap<&str, (Vec<i8>, u8)> = HashMap::from([
        ("C", (vec![-1, 3, 2, 0, 1, 0], 1)),
        ("G", (vec![3, 2, 0, 0, 0, 3], 1)),
        ("D", (vec![-1, -1, 0, 2, 3, 2], 1)),
        ("A", (vec![-1, 0, 2, 2, 2, 0], 1)),
        ("E", (vec![0, 2, 2, 1, 0, 0], 1)),
        ("Em", (vec![0, 2, 2, 0, 0, 0], 1)),
        ("Am", (vec![-1, 0, 2, 2, 1, 0], 1)),
        ("Dm", (vec![-1, -1, 0, 2, 3, 1], 1)),
        ("Cadd9", (vec![-1, 3, 2, 0, 3, 0], 1)),
        ("Asus2", (vec![-1, 0, 2, 2, 0, 0], 1)),
        ("Dsus4", (vec![-1, -1, 0, 2, 3, 3], 1)),
    ]);
    if let Some((frets, base)) = known.get(main) {
        return ChordDiagram {
            name: chord.to_string(),
            frets: frets.clone(),
            base_fret: *base,
        };
    }
    // Barre-chord fallback from the root note on the low E string (E-shape major/minor).
    let mut chars = main.chars();
    let letter = chars.next().unwrap_or('C').to_ascii_uppercase().to_string();
    let mut root = letter;
    let rest = chars.as_str();
    if rest.starts_with('#') || rest.starts_with('b') {
        root.push(rest.chars().next().unwrap());
    }
    let minor = main
        .trim_end_matches(|c: char| c.is_ascii_digit() || c == ' ')
        .ends_with('m')
        || main.chars().skip(1).collect::<String>().starts_with('m');
    let open_fret = note_index(&root).map(|idx| {
        // E-shape: root fret on low E string (E=0 -> open).
        let f = (idx as i32 - 4).rem_euclid(12) as u8;
        if f == 0 {
            12
        } else {
            f
        }
    });
    if let Some(base) = open_fret.filter(|f| *f >= 1 && *f <= 12) {
        let b = base as i8;
        let frets = if minor {
            vec![b, b + 2, b + 2, b, b, b]
        } else {
            vec![b, b + 2, b + 2, b + 1, b, b]
        };
        ChordDiagram {
            name: chord.to_string(),
            frets,
            base_fret: base,
        }
    } else {
        ChordDiagram {
            name: chord.to_string(),
            frets: vec![-1; 6],
            base_fret: 1,
        }
    }
}

/// Searches AmDm public search HTML for chord pages, returning absolute URLs.
pub fn parse_amdm_search(html: &str, base_url: &str) -> Vec<String> {
    let base = base_url.trim_end_matches('/');
    let mut out = Vec::new();
    let mut rest = html;
    while let Some(idx) = rest.find("href=\"") {
        let after = &rest[idx + 6..];
        let Some(end) = after.find('"') else { break };
        let href = &after[..end];
        if href.contains("/chords/") && !href.contains("search") {
            let url = if href.starts_with("http") {
                href.to_string()
            } else {
                format!("{base}{href}")
            };
            let clean = url.split('#').next().unwrap_or(&url).to_string();
            if !out.contains(&clean) {
                out.push(clean);
            }
        }
        rest = &after[end + 1..];
    }
    out
}

/// Fetches a chord sheet from AmDm (search + first result page `<pre>` extraction).
pub async fn fetch_amdm(
    network: &NetworkClient,
    base_url: &str,
    query: &str,
) -> Result<ChordSheet, String> {
    let base = base_url.trim_end_matches('/');
    let search_url = format!(
        "{base}/search/?q={}",
        utf8_percent_encode(query.trim(), NON_ALPHANUMERIC)
    );
    let search_html = network
        .get_text(&search_url, &HashMap::new())
        .await
        .map_err(|e| e.to_string())?;
    let links = parse_amdm_search(&search_html, base);
    let first = links
        .into_iter()
        .next()
        .ok_or_else(|| "AmDm search returned no chord pages".to_string())?;
    let page = network
        .get_text(&first, &HashMap::new())
        .await
        .map_err(|e| e.to_string())?;
    let text = extract_pre_chords(&page)
        .ok_or_else(|| "AmDm page has no chord <pre> block".to_string())?;
    let mut sheet = parse_chord_sheet(&text, "amdm.ru");
    if sheet.title.is_empty() {
        if let Some(title) = extract_title(&page) {
            sheet.title = title;
        }
    }
    Ok(sheet)
}

/// Extracts and normalizes chord text from the first `<pre>` block of a page.
pub fn extract_pre_chords(html: &str) -> Option<String> {
    let lower = html.to_ascii_lowercase();
    let start = lower.find("<pre")?;
    let content_start = html[start..].find('>')? + start + 1;
    let end = lower[content_start..].find("</pre>")? + content_start;
    let raw = &html[content_start..end];
    let with_brackets = span_chords_to_brackets(raw);
    let cleaned = strip_html_tags(&with_brackets);
    let decoded = html_unescape(&cleaned);
    let trimmed = decoded.trim().to_string();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed)
    }
}

fn span_chords_to_brackets(input: &str) -> String {
    let mut out = String::new();
    let mut rest = input;
    while let Some(idx) = rest.find("<span") {
        out.push_str(&rest[..idx]);
        let after = &rest[idx..];
        let Some(tag_end) = after.find('>') else {
            out.push_str(after);
            rest = "";
            break;
        };
        let tag = &after[..tag_end];
        let is_chord = tag.to_ascii_lowercase().contains("chord");
        let body_start = tag_end + 1;
        let Some(close) = after[body_start..].find("</span>") else {
            out.push_str(&after[..body_start]);
            rest = &after[body_start..];
            continue;
        };
        let body = &after[body_start..body_start + close];
        if is_chord {
            let chord = strip_html_tags(body).trim().to_string();
            if !chord.is_empty() {
                if chord.starts_with('[') && chord.ends_with(']') {
                    out.push_str(&chord);
                } else {
                    out.push('[');
                    out.push_str(&chord);
                    out.push(']');
                }
            }
        } else {
            out.push_str(body);
        }
        rest = &after[body_start + close + 7..];
    }
    out.push_str(rest);
    out
}

fn strip_html_tags(input: &str) -> String {
    let mut out = String::new();
    let mut in_tag = false;
    for ch in input.chars() {
        match ch {
            '<' => in_tag = true,
            '>' => in_tag = false,
            _ if !in_tag => out.push(ch),
            _ => {}
        }
    }
    out
}

fn html_unescape(input: &str) -> String {
    input
        .replace("&amp;", "&")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&nbsp;", " ")
}

fn extract_title(html: &str) -> Option<String> {
    let lower = html.to_ascii_lowercase();
    let start = lower.find("<h1")?;
    let body = html[start..].find('>')? + start + 1;
    let end = lower[body..].find("</h1>")? + body;
    let title = html_unescape(&strip_html_tags(&html[body..end]))
        .trim()
        .to_string();
    (!title.is_empty()).then_some(title)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_chordpro_metadata_and_diagrams() {
        let raw = "{title: Around The World}\n{artist: Daft Punk}\n{key: Am}\n[Am]Around [C]the [G]world\n[Am]";
        let sheet = parse_chord_sheet(raw, "local");
        assert_eq!(sheet.title, "Around The World");
        assert_eq!(sheet.artist, "Daft Punk");
        assert_eq!(sheet.original_key.as_deref(), Some("Am"));
        let names: Vec<&str> = sheet.diagrams.iter().map(|d| d.name.as_str()).collect();
        assert_eq!(names, vec!["Am", "C", "G"]);
        assert_eq!(sheet.diagrams[0].frets, vec![-1, 0, 2, 2, 1, 0]);
    }

    #[test]
    fn transposes_chords_sheet_and_slash_bass() {
        assert_eq!(transpose_chord("Am", 2), "Bm");
        assert_eq!(transpose_chord("C/G", 2), "D/A");
        assert_eq!(transpose_chord("F#m7", 1), "Gm7");
        assert_eq!(transpose_chord("Bb", -1), "A");
        let sheet = parse_chord_sheet("{key: C}\n[C]Hello [G/B]world", "test");
        let up = transpose_sheet(&sheet, 2);
        assert_eq!(up.original_key.as_deref(), Some("D"));
        assert!(up.content.contains("[D]Hello"));
        assert!(up.content.contains("[A/C#]world"));
        assert_eq!(up.content, "[D]Hello [A/C#]world");
    }

    #[test]
    fn generates_barre_diagram_for_unknown_chord_and_safe_fallback() {
        let bm = guitar_diagram("Bm");
        assert_eq!(bm.base_fret, 7);
        assert_eq!(bm.frets, vec![7, 9, 9, 7, 7, 7]);
        let weird = guitar_diagram("Hm");
        assert_eq!(weird.frets, vec![-1; 6]);
    }

    #[test]
    fn parses_amdm_search_and_pre_chords() {
        let html = r#"<a href="/chords/daft_punk/around_the_world">Around</a><a href="/chords/other/song">Other</a>"#;
        let links = parse_amdm_search(html, "https://amdm.ru");
        assert_eq!(
            links,
            vec![
                "https://amdm.ru/chords/daft_punk/around_the_world",
                "https://amdm.ru/chords/other/song"
            ]
        );
        let page = r#"<html><h1>Daft Punk - Around The World</h1><pre><span class="chord">[Am]</span>Around the <span class="chord">[C]</span>world<br>next line</pre></html>"#;
        let extracted = extract_pre_chords(page).unwrap();
        assert!(extracted.contains("[Am]Around the [C]world"));
        assert!(!extracted.contains("<span"));
        assert_eq!(
            extract_title(page).as_deref(),
            Some("Daft Punk - Around The World")
        );
    }
}
