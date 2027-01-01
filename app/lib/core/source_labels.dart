/// Deterministic mapping from `CanonicalTrack.sourceHints` keys to source labels.
///
/// Hint maps come from Rust as unordered JSON maps, so the displayed source must not depend on
/// key iteration order. Known sources are matched by a fixed priority list; unknown hints fall
/// back to the alphabetically first key (or the caller-provided fallback).
library;

const String kCatalogSourceLabel = 'Каталог';
const String kLocalSourceLabel = 'Локально';

const List<String> _priorityLabels = [
  'YouTube Music',
  'JioSaavn',
  'Deezer',
  'Qobuz',
  'Monochrome',
  'SoundCloud',
  'Bandcamp',
  'iTunes',
  'MusicBrainz',
];

/// Prefix of the dynamic radio source badge built by `PlayerQueueItem.fromRadio`
/// (`Радио · RU`).
const String _radioBadgePrefix = 'Радио · ';

/// Translates a source badge on the display side through the caller-provided [tr] / [trArgs]
/// helpers. Plain badges are translated by their exact source text; the dynamic radio badge
/// keeps a localisable template (`Радио · {0}`) with the country code as its argument.
String localizedSourceBadge(
  String badge, {
  required String Function(String source) tr,
  required String Function(String template, List<Object?> args) trArgs,
}) {
  if (badge.startsWith(_radioBadgePrefix)) {
    return trArgs('Радио · {0}', [badge.substring(_radioBadgePrefix.length)]);
  }
  return tr(badge);
}

String? _matchLabel(String rawKey) {
  final key = rawKey.toLowerCase();
  if (key == 'youtube' || key == 'ytm' || key.contains('youtube')) {
    return 'YouTube Music';
  }
  if (key.contains('jiosaavn')) return 'JioSaavn';
  if (key.contains('deezer')) return 'Deezer';
  if (key.contains('qobuz')) return 'Qobuz';
  if (key.contains('monochrome')) return 'Monochrome';
  if (key.contains('soundcloud')) return 'SoundCloud';
  if (key.contains('bandcamp')) return 'Bandcamp';
  if (key.contains('itunes')) return 'iTunes';
  if (key.contains('musicbrainz')) return 'MusicBrainz';
  return null;
}

/// Returns the user-facing source label for [hints] deterministically.
///
/// Priority: YouTube/YouTube Music, JioSaavn, Deezer, Qobuz, Monochrome, SoundCloud,
/// Bandcamp, iTunes, MusicBrainz. If no hint matches, a local path wins, otherwise the
/// alphabetically first raw hint key, otherwise [fallback].
String sourceLabelForHints(
  Map<String, String> hints, {
  String? localPath,
  String fallback = kCatalogSourceLabel,
}) {
  final matched = <String>{};
  for (final raw in hints.keys) {
    final label = _matchLabel(raw);
    if (label != null) matched.add(label);
  }
  for (final label in _priorityLabels) {
    if (matched.contains(label)) return label;
  }
  if (localPath != null && localPath.isNotEmpty) return kLocalSourceLabel;
  if (hints.isNotEmpty) {
    final sorted = hints.keys.toList()..sort();
    return sorted.first;
  }
  return fallback;
}
