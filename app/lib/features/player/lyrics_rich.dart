import 'dart:convert';
import 'dart:math' as math;

import '../../src/rust/api.dart' as rust;

/// Default OpenAI-compatible chat-completions endpoint offered in the AI translate dialog.
const String defaultAiEndpoint = 'https://api.openai.com/v1/chat/completions';

/// Default model for the opt-in AI lyrics translation.
const String defaultAiModel = 'gpt-4o-mini';

/// SecretStore key for the user-provided AI endpoint API key (never stored in SQLite/logs).
const String lyricsAiApiKeySecret = 'lyrics.ai_api_key';

/// A karaoke word with millisecond timestamps (explicit from TTML/YRC or synthesised from LRC).
class RichLyricsWord {
  const RichLyricsWord({
    required this.startMs,
    required this.endMs,
    required this.text,
  });

  /// Tolerant parser for the Rust rich-lyrics JSON (`start_ms` / camelCase `startMs`).
  factory RichLyricsWord.fromJson(Map<String, dynamic> json) {
    final start = math.max(0, _asInt(json['start_ms'] ?? json['startMs']));
    final rawEnd = _asInt(json['end_ms'] ?? json['endMs'], fallback: start);
    final end = rawEnd < start ? start : rawEnd;
    final text = (json['text'] ?? '').toString();
    return RichLyricsWord(startMs: start, endMs: end, text: text);
  }

  final int startMs;
  final int endMs;
  final String text;

  int get durationMs => endMs > startMs ? endMs - startMs : 0;

  /// Returns a copy shifted by [offsetMs] and clamped into `[minMs, maxMs]`.
  RichLyricsWord shifted(
    int offsetMs, {
    required int minMs,
    required int maxMs,
  }) {
    final lower = math.max(0, minMs);
    final upper = math.max(lower, maxMs);
    final start = (startMs + offsetMs).clamp(lower, upper);
    final rawEnd = endMs + offsetMs;
    final end = (rawEnd < start ? start : rawEnd).clamp(start, upper);
    return RichLyricsWord(startMs: start, endMs: end, text: text);
  }
}

/// A display line of rich lyrics with optional word-level timings.
class RichLyricsLine {
  const RichLyricsLine({
    required this.startMs,
    required this.endMs,
    required this.text,
    this.words = const [],
  });

  /// Tolerant parser for the Rust rich-lyrics line JSON.
  factory RichLyricsLine.fromJson(Map<String, dynamic> json) {
    final start = math.max(0, _asInt(json['start_ms'] ?? json['startMs']));
    final rawEnd = _asInt(json['end_ms'] ?? json['endMs'], fallback: start);
    final end = rawEnd < start ? start : rawEnd;
    final rawWords = json['words'];
    final words = <RichLyricsWord>[];
    if (rawWords is List) {
      for (final entry in rawWords) {
        if (entry is! Map) continue;
        final word = RichLyricsWord.fromJson(entry.cast<String, dynamic>());
        if (word.text.isEmpty) continue;
        words.add(word);
      }
    }
    final sortedWords = _sortedStable(words, (word) => word.startMs);
    final rawText = json['text'];
    final text = rawText is String
        ? rawText
        : sortedWords.map((word) => word.text).join().trim();
    return RichLyricsLine(
      startMs: start,
      endMs: end,
      text: text,
      words: List.unmodifiable(sortedWords),
    );
  }

  final int startMs;
  final int endMs;
  final String text;

  /// Word timings reported by the parser (empty for line-level LRC / plain text).
  final List<RichLyricsWord> words;

  /// Real word-level timings are usable only when at least two words carry a duration.
  bool get hasWordTimings =>
      words.length > 1 && words.any((word) => word.endMs > word.startMs);

  /// Karaoke tokens for this line: exact word timings when available, otherwise the line text
  /// split into words with timings distributed proportionally by character weight.
  List<RichLyricsWord> karaokeWords() =>
      hasWordTimings ? words : proportionalWords(this);

  RichLyricsLine shifted(int offsetMs) {
    final start = math.max(0, startMs + offsetMs);
    final rawEnd = endMs + offsetMs;
    final end = rawEnd < start ? start : rawEnd;
    return RichLyricsLine(
      startMs: start,
      endMs: end,
      text: text,
      words: List.unmodifiable([
        for (final word in words)
          word.shifted(offsetMs, minMs: start, maxMs: end),
      ]),
    );
  }
}

/// Karaoke highlight state of a single token at a given playback position.
class RichWordProgress {
  const RichWordProgress({
    required this.text,
    required this.progress,
    required this.active,
  });

  final String text;

  /// `0.0` (not started) … `1.0` (fully sung).
  final double progress;

  /// True for the word currently being sung (`0 <= progress < 1`).
  final bool active;

  bool get passed => progress >= 1.0;

  bool get upcoming => !active && progress <= 0.0;
}

/// Parsed rich lyrics document: lines with optional word timings plus helpers for active-line
/// detection, karaoke progress and timestamp offsets.
class RichLyrics {
  const RichLyrics({
    required this.format,
    required this.lines,
    this.title,
    this.artist,
  });

  /// Parses the Rust `lyrics_parse_rich` / `lyrics_load_sidecar` JSON.
  ///
  /// Tolerant of snake_case and camelCase keys, unsorted lines, missing ends and negative
  /// timestamps. Returns `null` for empty or malformed payloads.
  static RichLyrics? tryParse(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) return null;
    return RichLyrics.fromJson(decoded.cast<String, dynamic>());
  }

  factory RichLyrics.fromJson(Map<String, dynamic> json) {
    final parsed = <RichLyricsLine>[];
    final rawLines = json['lines'];
    if (rawLines is List) {
      for (final entry in rawLines) {
        if (entry is! Map) continue;
        parsed.add(RichLyricsLine.fromJson(entry.cast<String, dynamic>()));
      }
    }
    final sorted = _sortedStable(parsed, (line) => line.startMs);
    final lines = <RichLyricsLine>[];
    for (var i = 0; i < sorted.length; i++) {
      final line = sorted[i];
      final nextStart = i + 1 < sorted.length ? sorted[i + 1].startMs : null;
      var end = line.endMs;
      if (end <= line.startMs) {
        end = (nextStart != null && nextStart > line.startMs)
            ? nextStart
            : line.startMs + 2000;
      }
      lines.add(
        RichLyricsLine(
          startMs: line.startMs,
          endMs: end,
          text: line.text,
          words: line.words,
        ),
      );
    }
    final rawFormat = json['format'];
    final format = rawFormat is String && rawFormat.trim().isNotEmpty
        ? rawFormat.trim().toLowerCase()
        : 'plain';
    return RichLyrics(
      format: format,
      lines: List.unmodifiable(lines),
      title: _optionalText(json['title']),
      artist: _optionalText(json['artist']),
    );
  }

  /// Builds line-level rich lyrics from synced `LyricsBundle` lines (LRC fallback so karaoke
  /// highlighting and offset seeking work without a word-level sidecar).
  static RichLyrics? fromSyncedLines(List<rust.LyricsLine> synced) {
    if (synced.isEmpty) return null;
    final entries = <(int, String)>[
      for (final line in synced)
        (math.max(0, line.timestampMs.toInt()), line.text),
    ];
    final sorted = _sortedStable(entries, (entry) => entry.$1);
    final lines = <RichLyricsLine>[];
    for (var i = 0; i < sorted.length; i++) {
      final start = sorted[i].$1;
      var end = i + 1 < sorted.length ? sorted[i + 1].$1 : start + 2000;
      if (end <= start) end = start + 2000;
      lines.add(RichLyricsLine(startMs: start, endMs: end, text: sorted[i].$2));
    }
    return RichLyrics(format: 'lrc', lines: List.unmodifiable(lines));
  }

  /// `ttml`, `yrc`, `lrc` or `plain`.
  final String format;
  final List<RichLyricsLine> lines;
  final String? title;
  final String? artist;

  bool get isEmpty => lines.isEmpty;

  bool get isNotEmpty => lines.isNotEmpty;

  /// True for timed lyrics (LRC / TTML / YRC) as opposed to unsynced `plain` text.
  bool get isSynced => isNotEmpty && format != 'plain';

  /// Active line index at [positionMs] using the same rule as the Rust core: the last line
  /// starting at or before the position whose end has not passed, or `-1`.
  int activeLineIndex(int positionMs) {
    if (lines.isEmpty || positionMs < 0) return -1;
    var active = -1;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].startMs <= positionMs) {
        active = i;
      } else {
        break;
      }
    }
    if (active < 0) return -1;
    return positionMs <= lines[active].endMs ? active : -1;
  }

  /// UI highlight index: the last line that has started (keeps the final line highlighted
  /// through the outro instead of clearing it), or `-1` before the first line.
  int highlightLineIndex(int positionMs) {
    if (lines.isEmpty || positionMs < lines.first.startMs) return -1;
    var active = -1;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].startMs <= positionMs) {
        active = i;
      } else {
        break;
      }
    }
    return active;
  }

  /// Word-level karaoke states for line [lineIndex] at [positionMs].
  ///
  /// Uses exact word timings when present; otherwise falls back to proportional character
  /// progress across the line duration so LRC lyrics get a smooth karaoke fill.
  List<RichWordProgress> wordStates(int lineIndex, int positionMs) {
    if (lineIndex < 0 || lineIndex >= lines.length) return const [];
    final words = lines[lineIndex].karaokeWords();
    if (words.isEmpty) return const [];
    final states = <RichWordProgress>[];
    for (final word in words) {
      double progress;
      var active = false;
      if (word.endMs <= word.startMs) {
        progress = positionMs >= word.endMs ? 1.0 : 0.0;
      } else if (positionMs >= word.endMs) {
        progress = 1.0;
      } else if (positionMs < word.startMs) {
        progress = 0.0;
      } else {
        progress = (positionMs - word.startMs) / (word.endMs - word.startMs);
        active = true;
      }
      states.add(
        RichWordProgress(
          text: word.text,
          progress: progress.clamp(0.0, 1.0),
          active: active,
        ),
      );
    }
    return states;
  }

  /// Shifts all line and word timestamps by [offsetMs] (positive delays, negative advances),
  /// clamping at zero — mirrors the Rust `lyrics_apply_offset`.
  RichLyrics applyOffset(int offsetMs) {
    if (offsetMs == 0) return this;
    final shifted = <RichLyricsLine>[
      for (final line in lines) line.shifted(offsetMs),
    ];
    return RichLyrics(
      format: format,
      lines: List.unmodifiable(_sortedStable(shifted, (line) => line.startMs)),
      title: title,
      artist: artist,
    );
  }
}

/// Splits a line into karaoke tokens with timings distributed proportionally by character
/// weight over the line duration. The concatenated token texts equal `line.text`.
List<RichLyricsWord> proportionalWords(RichLyricsLine line) {
  final tokens = RegExp(r'\S+\s*')
      .allMatches(line.text)
      .map((match) => match.group(0)!)
      .toList();
  if (tokens.isEmpty) return const [];
  final weights = <int>[
    for (final token in tokens) math.max(1, token.trim().length),
  ];
  final total = weights.fold<int>(0, (sum, value) => sum + value);
  final span = line.endMs > line.startMs ? line.endMs - line.startMs : 0;
  final words = <RichLyricsWord>[];
  var consumed = 0;
  for (var i = 0; i < tokens.length; i++) {
    final startFraction = consumed / total;
    consumed += weights[i];
    final endFraction = consumed / total;
    final startMs = line.startMs + (span * startFraction).round();
    final rawEndMs = line.startMs + (span * endFraction).round();
    words.add(
      RichLyricsWord(
        startMs: startMs,
        endMs: rawEndMs < startMs ? startMs : rawEndMs,
        text: tokens[i],
      ),
    );
  }
  return List.unmodifiable(words);
}

/// Formats the numeric part of the lyric offset (`+0.5`, `-1.0`, `0.0`) without a unit, so
/// callers can append a localised unit suffix.
String formatLyricsOffsetValue(int offsetMs) {
  final seconds = offsetMs / 1000.0;
  final sign = offsetMs > 0 ? '+' : (offsetMs < 0 ? '-' : '');
  return '$sign${seconds.abs().toStringAsFixed(1)}';
}

/// Formats the lyric offset in seconds for the header control (`+0.5 с`, `-1.0 с`, `0.0 с`).
String formatLyricsOffset(int offsetMs) =>
    '${formatLyricsOffsetValue(offsetMs)} с';

/// Validates an OpenAI-compatible AI translation endpoint: `https://` is required, plain
/// `http://` is accepted only for loopback hosts (local models), matching the Rust core.
String? validateAiEndpointUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return 'Укажите URL эндпоинта';
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    return 'Некорректный URL эндпоинта';
  }
  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'https') return null;
  final host = uri.host.toLowerCase();
  final isLoopback =
      host == 'localhost' || host == '127.0.0.1' || host == '::1';
  if (scheme == 'http' && isLoopback) return null;
  return 'Нужен https:// (http:// допустим только для локального 127.0.0.1/localhost)';
}

/// Splits the AI translation response into display lines (normalises CRLF, trims trailing
/// blank lines) so it can be paired one-to-one with the lyric rows.
List<String> splitAiTranslation(String raw) {
  final lines = raw
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n')
      .map((line) => line.trimRight())
      .toList();
  while (lines.isNotEmpty && lines.last.trim().isEmpty) {
    lines.removeLast();
  }
  return lines;
}

int _asInt(Object? value, {int fallback = 0}) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? fallback;
  return fallback;
}

String? _optionalText(Object? value) {
  final text = value?.toString().trim();
  if (text == null || text.isEmpty) return null;
  return text;
}

List<T> _sortedStable<T>(List<T> items, int Function(T item) key) {
  final indexed = <(int, T)>[
    for (var i = 0; i < items.length; i++) (i, items[i]),
  ];
  indexed.sort((a, b) {
    final byKey = key(a.$2).compareTo(key(b.$2));
    return byKey != 0 ? byKey : a.$1.compareTo(b.$1);
  });
  return [for (final entry in indexed) entry.$2];
}
