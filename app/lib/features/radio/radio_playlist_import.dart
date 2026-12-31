// Pure parser for radio station playlists: extended M3U (.m3u/.m3u8), plain URL lists
// and PLS (.pls). Only http/https stream URLs are accepted; answers are deduplicated by URL.

class RadioPlaylistEntry {
  const RadioPlaylistEntry({required this.name, required this.url});
  final String name;
  final String url;

  @override
  String toString() => 'RadioPlaylistEntry($name -> $url)';
}

class RadioPlaylistParseResult {
  const RadioPlaylistParseResult({
    required this.entries,
    required this.rejected,
    this.playlistName,
  });

  final List<RadioPlaylistEntry> entries;

  /// Number of invalid lines/entries that were skipped (bad scheme, malformed URL, orphan EXTINF).
  final int rejected;

  /// Optional `#PLAYLIST:` header name for M3U files.
  final String? playlistName;

  bool get isEmpty => entries.isEmpty;
}

final RegExp _httpUrlPattern = RegExp(r'^https?://', caseSensitive: false);
final RegExp _plsEntryPattern = RegExp(
  r'^(file|title|length)(\d+)\s*=\s*(.*)$',
  caseSensitive: false,
);
final RegExp _plsMarkerPattern = RegExp(
  r'^\[playlist\]$',
  caseSensitive: false,
);

bool _isValidHttpUrl(String raw) {
  if (!_httpUrlPattern.hasMatch(raw)) return false;
  final uri = Uri.tryParse(raw);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

String _fallbackName(String url) {
  final uri = Uri.tryParse(url);
  if (uri != null) {
    final segments = uri.pathSegments
        .where((s) => s.trim().isNotEmpty)
        .toList();
    if (segments.isNotEmpty) {
      final last = segments.last;
      final dot = last.lastIndexOf('.');
      final stem = dot > 0 ? last.substring(0, dot) : last;
      if (stem.trim().isNotEmpty) return stem.trim();
    }
    if (uri.host.isNotEmpty) return uri.host;
  }
  return url;
}

/// Parses M3U/PLS playlist text into stream entries.
RadioPlaylistParseResult parseRadioPlaylistText(String text) {
  final rawLines = text.split(RegExp(r'\r?\n'));
  var looksLikePls = false;
  for (final raw in rawLines) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (_plsMarkerPattern.hasMatch(line) || _plsEntryPattern.hasMatch(line)) {
      looksLikePls = true;
      break;
    }
  }
  return looksLikePls ? _parsePls(rawLines) : _parseM3u(rawLines);
}

RadioPlaylistParseResult _parsePls(List<String> rawLines) {
  final files = <int, String>{};
  final titles = <int, String>{};
  var rejected = 0;
  for (final raw in rawLines) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (_plsMarkerPattern.hasMatch(line)) continue;
    final match = _plsEntryPattern.firstMatch(line);
    if (match == null) continue;
    final kind = match.group(1)!.toLowerCase();
    final index = int.tryParse(match.group(2)!) ?? -1;
    final value = match.group(3)!.trim();
    if (index < 0) continue;
    switch (kind) {
      case 'file':
        files[index] = value;
      case 'title':
        if (value.isNotEmpty) titles[index] = value;
      case 'length':
        break;
    }
  }
  final keys = files.keys.toList()..sort();
  final entries = <RadioPlaylistEntry>[];
  final seenUrls = <String>{};
  for (final index in keys) {
    final url = files[index]!.trim();
    if (!_isValidHttpUrl(url)) {
      rejected++;
      continue;
    }
    if (!seenUrls.add(url)) continue;
    final title = titles[index]?.trim() ?? '';
    entries.add(
      RadioPlaylistEntry(
        name: title.isEmpty ? _fallbackName(url) : title,
        url: url,
      ),
    );
  }
  return RadioPlaylistParseResult(entries: entries, rejected: rejected);
}

RadioPlaylistParseResult _parseM3u(List<String> rawLines) {
  final entries = <RadioPlaylistEntry>[];
  final seenUrls = <String>{};
  var rejected = 0;
  String? pendingName;
  String? playlistName;
  for (final raw in rawLines) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#')) {
      final upper = line.toUpperCase();
      if (upper.startsWith('#EXTINF:')) {
        if (pendingName != null) rejected++;
        final comma = line.indexOf(',');
        pendingName = comma >= 0
            ? line.substring(comma + 1).trim()
            : line.substring('#EXTINF:'.length).trim();
      } else if (upper.startsWith('#PLAYLIST:')) {
        final name = line.substring('#PLAYLIST:'.length).trim();
        if (name.isNotEmpty) playlistName = name;
      }
      continue;
    }
    if (!_isValidHttpUrl(line)) {
      rejected++;
      pendingName = null;
      continue;
    }
    final name = pendingName ?? '';
    pendingName = null;
    if (!seenUrls.add(line)) continue;
    entries.add(
      RadioPlaylistEntry(
        name: name.isEmpty ? _fallbackName(line) : name,
        url: line,
      ),
    );
  }
  if (pendingName != null) rejected++;
  return RadioPlaylistParseResult(
    entries: entries,
    rejected: rejected,
    playlistName: playlistName,
  );
}
